# frozen_string_literal: true

require_relative "support/served_client"

# REFUSED_STREAM tells a client that nothing of its request was processed, so it
# may send it again (RFC 9113 section 8.7). A stock client reads the wire here.
RSpec.describe "Refused HTTP/2 requests" do
  include ServedClient

  # `entered` gets the path of each request that the application saw, which goes
  # on once `release` gets an item.
  def with_session(task, **)
    entered = Async::Queue.new
    release = Async::Queue.new
    application = lambda do |request|
      entered.enqueue(request.path)
      release.dequeue
      raise "failed" if request.path == "/fails"

      Protocol::HTTP::Response[200, {}, ["ok"]]
    end
    with_served_client(task, application, **) do |session, peer|
      yield session, peer, entered, release
    ensure
      release.enqueue(true)
    end
  end

  def resource_of(session) = session.instance_variable_get(:@resources).first

  it "refuses a request that the application never saw, and answers the one that it saw" do
    reactor do |task|
      with_session(task, max_requests: 1) do |_session, peer, entered, release|
        seen = send_get(peer, "/seen")
        expect(task.with_timeout(2) { entered.dequeue }).to eq("/seen")
        refused = send_get(peer, "/refused")
        wait_until(task, "the refusal") { peer.wire.resets.any? }
        expect(peer.wire.resets).to eq(refused.id => KeepaliveClient::REFUSED_STREAM)
        release.enqueue(true)
        wait_until(task, "the response") { peer.wire.data_bytes[seen.id] == 2 }
        expect([entered.empty?, peer.wire.resets.keys]).to eq([true, [refused.id]])
      end
    end
  end

  # Only an abort refuses a request that the engine already handed over. Its
  # socket is shut down by then, so the client gets no reset, whatever the code.
  { "session" => ->(session, _) { session.abort }, "connection" => ->(_, resource) { resource.abort } }
    .each do |what, abort|
    it "gives a request that the abort of its #{what} refuses an EOF, and no reset" do
      reactor do |task|
        held = Async::Queue.new
        resume = Async::Queue.new
        factory = lambda do |_request|
          held.enqueue(true)
          resume.dequeue
          nil
        end
        with_session(task, lifecycle_factory: factory) do |session, peer, entered, _release|
          send_get(peer, "/held")
          task.with_timeout(2) { held.dequeue }
          # The dispatch goes on only once the abort has started.
          resume.enqueue(true)
          task.with_timeout(2) { abort.call(session, resource_of(session)) }
          wait_until(task, "EOF") { peer.eof? }
          expect([peer.wire.resets, peer.wire.headers, entered.empty?]).to eq([{}, {}, true])
        ensure
          resume.enqueue(true)
        end
      end
    end
  end

  it "never refuses a request that the application saw, whether it fails or its connection drains" do
    reactor do |task|
      with_session(task) do |session, peer, entered, release|
        fails = send_get(peer, "/fails")
        task.with_timeout(2) { entered.dequeue }
        release.enqueue(true)
        wait_until(task, "the failed request's reset") { peer.wire.resets.any? }
        expect(peer.wire.resets).to eq(fails.id => Protocol::HTTP2::Error::INTERNAL_ERROR)
        send_get(peer, "/drained")
        task.with_timeout(2) { entered.dequeue }
        expect(task.with_timeout(2) { session.close(grace: 0) }).to be(false)
        wait_until(task, "EOF") { peer.eof? }
        expect(peer.wire.resets.keys).to eq([fails.id])
      end
    end
  end
end
