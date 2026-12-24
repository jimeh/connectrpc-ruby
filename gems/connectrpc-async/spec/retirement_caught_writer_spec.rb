# frozen_string_literal: true

require "protocol/http/body/writable"
require_relative "support/caught_writer"
require_relative "support/per_call_helpers"

# A connection can fail while a call writes a frame. The call then leaves the
# frame guard and waits for its response, which only the end of the
# connection's retirement fails, so retirement must not wait for the call.
RSpec.describe "A client call caught by its connection's retirement" do
  include CaughtWriter
  include PerCallHelpers

  # Answers only later calls.
  def respond(incoming)
    incoming.send_response(Protocol::HTTP::Response[200, {}, ["ok"]]) if incoming.path == "/later"
  end

  def with_peer(handler = method(:respond), **)
    reactor do |task|
      bound = IO::Endpoint.tcp("127.0.0.1", 0).bound
      peer = ConnectionPeer::RecordingServer.new(task, bound.sockets.first, &handler)
      origin = "http://127.0.0.1:#{bound.sockets.first.local_address.ip_port}"
      transport = ConnectRPC::Async::Transport.new(origin: origin, **)
      @calls = []
      yield task, transport, origin, peer
    ensure
      # A call that still waits would keep the transport from closing.
      @calls.each { |call| AsyncHelpers::INTERNAL.cancel(call) }
      transport&.close(grace: 0)
      peer&.stop
      bound&.close
    end
  end

  def outcome
    response = yield
    response.is_a?(ConnectRPC::TransportResponse) ? response.body : response
  rescue ConnectRPC::Error => e
    e.code
  end

  def start(task, transport, url, **)
    task.async(finished: false) { outcome { transport.call(request(url, **)) } }.tap { |call| @calls << call }
  end

  def settle(task, waiting)
    task.with_timeout(CaughtWriter::WITHIN) { waiting.wait }
  rescue Async::TimeoutError
    :still_waiting
  end

  { "POST" => CaughtWriter::BODY, "GET" => CaughtWriter::HEAD }.each do |method, frame|
    it "ends while it waits for the response to a #{method} without a deadline" do
      failures = fail_caught_writer(frame: frame)
      with_peer do |task, transport, origin|
        call = start(task, transport, "#{origin}/caught", method: method)
        expect(settle(task, call)).to eq("unavailable")
        expect(failures.pop(timeout: 0)).to have_attributes(writer: true)
      end
    end
  end

  it "ends while it waits for more of the response body" do
    failures = fail_caught_writer(frame: CaughtWriter::STREAM_CREDIT)
    body = Protocol::HTTP::Body::Writable.new
    respond = lambda do |incoming|
      incoming.send_response(Protocol::HTTP::Response[200, {}, body])
      body.write("x" * 40_000)
    end
    with_peer(respond, stream_receive_window: 65_536) do |task, transport, origin|
      call = start(task, transport, "#{origin}/caught")
      expect(settle(task, call)).to eq("unavailable")
      expect(failures.pop(timeout: 0)).to have_attributes(writer: true)
    end
  end

  # The request is not sent again: the server may have it.
  it "leaves a closed connection behind and is not sent again" do
    failures = fail_caught_writer
    with_peer do |task, transport, origin|
      settle(task, start(task, transport, "#{origin}/caught"))
      resource = failures.pop(timeout: 0).resource
      expect(resource.send(:retirement_completed?)).to be(true)
      expect(resource.raw).to be_closed
      expect(settle(task, start(task, transport, "#{origin}/later"))).to eq("ok")
      expect(caught_requests).to eq(1)
    end
  end

  it "keeps a response that was complete before the connection failed" do
    complete = lambda do |stream|
      deadline = Async::Clock.now + CaughtWriter::WITHIN
      Async::Task.current.yield until stream.outcome.complete? || Async::Clock.now > deadline
    end
    failures = fail_caught_writer(frame: CaughtWriter::HEAD, before: complete)
    respond = ->(incoming) { incoming.send_response(Protocol::HTTP::Response[200, {}, ["complete"]]) }
    with_peer(respond) do |task, transport, origin|
      call = start(task, transport, "#{origin}/caught", method: "GET")
      expect(settle(task, call)).to eq("complete")
      expect(failures.pop(timeout: 0)).to have_attributes(writer: true)
    end
  end

  it "does not hold up another call on the connection" do
    fail_caught_writer
    with_peer do |task, transport, origin, peer|
      sibling = start(task, transport, "#{origin}/sibling")
      peer.requests.dequeue
      start(task, transport, "#{origin}/caught")
      expect(settle(task, sibling)).to eq("unavailable")
    end
  end

  it "gives up the connection's place in connection_limit" do
    failures = fail_caught_writer
    with_peer(connection_limit: 1) do |task, transport, origin, peer|
      start(task, transport, "#{origin}/caught")
      failures.pop(timeout: CaughtWriter::WITHIN)
      expect(settle(task, start(task, transport, "#{origin}/later"))).to eq("ok")
      expect(peer.accepted).to eq(2)
    end
  end

  it "gives up its place in max_requests" do
    fail_caught_writer
    with_peer(max_requests: 1, connection_limit: 2) do |task, transport, origin|
      settle(task, start(task, transport, "#{origin}/caught"))
      expect(settle(task, start(task, transport, "#{origin}/later"))).to eq("ok")
    end
  end

  it "lets the transport close within its grace" do
    failures = fail_caught_writer
    with_peer do |task, transport, origin|
      start(task, transport, "#{origin}/caught")
      failures.pop(timeout: CaughtWriter::WITHIN)
      closing = task.async(finished: false) { transport.close(grace: 0.1) }
      expect(settle(task, closing)).to be(true)
    end
  end

  # A stream leaves the connection before the reader closes it, so finish_close
  # cannot end its call. Each upload is larger than the peer's window, so it
  # still runs then.
  it "ends when retirement cancels the reader that is closing the call's stream" do
    failures = fail_closing_reader
    reset = ->(incoming) { incoming.stream.send_reset_stream(Protocol::HTTP2::Error::INTERNAL_ERROR) }
    with_peer(reset) do |task, transport, origin|
      call = start(task, transport, "#{origin}/caught", body: "x" * 100_000)
      expect(settle(task, call)).to eq("internal")
      expect(failures.size).to eq(1)
    end
  end

  { "a graceful" => Protocol::HTTP2::Error::NO_ERROR,
    "an error" => Protocol::HTTP2::Error::INTERNAL_ERROR }.each do |kind, code|
    it "ends every call that #{kind} GOAWAY refuses when retirement cancels the reader" do
      failures = fail_closing_reader
      refusing = nil
      # Answers only on the connection after the refusing one.
      later = lambda do |incoming|
        refusing ||= incoming.stream.connection
        respond(incoming) unless incoming.stream.connection.equal?(refusing)
      end
      with_peer(later) do |task, transport, origin, peer|
        calls = %w[POST GET POST].map do |method|
          start(task, transport, "#{origin}/later", method: method, body: method == "GET" ? "" : "x" * 100_000)
        end
        3.times { peer.requests.dequeue }
        # The server processed none of them, so each is safe to send again.
        goaway = Protocol::HTTP2::GoawayFrame.new
        goaway.pack(0, code, "")
        refusing.write_frame(goaway)
        expect(calls.map { |call| settle(task, call) }).to eq(%w[ok ok ok])
        expect(failures.size).to eq(1)
        expect(peer.accepted).to eq(2)
      end
    end
  end

  # Unlike a call, a drain still uses the socket after its last frame.
  it "closes the socket only after a drain that was writing its GOAWAY has ended" do
    with_peer do |task, transport, origin|
      expect(settle(task, start(task, transport, "#{origin}/later"))).to eq("ok")
      resource = transport.instance_variable_get(:@resources).first
      drain = -> { resource.instance_variable_get(:@drain_task) }
      writer = drain_ended = nil
      engine_probe(resource.connection).after_flush do |flushed|
        next unless flushed.is_a?(Protocol::HTTP2::GoawayFrame) && !resource.finished?

        writer = resource.connection.writer_tasks.include?(drain.call)
        CaughtWriter.abort(resource)
      end
      close = resource.raw.method(:close)
      resource.raw.define_singleton_method(:close) do
        drain_ended = drain.call.completed? unless closed?
        close.call
      end
      expect(settle(task, task.async(finished: false) { transport.close(grace: 1) })).to be(true)
      expect(writer).to be(true)
      expect(drain_ended).to be(true)
    end
  end

  it "ends without a deadline on a ThreadedTransport, which then closes" do
    failures = fail_caught_writer
    peer = threaded_recording_peer { |incoming| respond(incoming) }
    origin = "http://127.0.0.1:#{peer.peer.port}"
    transport = threaded(origin: origin, max_requests: 1)
    call = Thread.new { outcome { transport.call(request("#{origin}/caught")) } }
    expect(call.join(CaughtWriter::WITHIN)&.value).to eq("unavailable")
    expect(failures.pop(timeout: 0)).to have_attributes(writer: true)
    later = Thread.new { outcome { transport.call(request("#{origin}/later")) } }
    expect(later.join(CaughtWriter::WITHIN)&.value).to eq("ok")
    closing = Thread.new { transport.close(grace: 0.1) }
    expect(closing.join(CaughtWriter::WITHIN)&.value).to be(true)
  ensure
    transport&.close(grace: 0)
    [call, later].compact.each { |thread| thread.join(CaughtWriter::WITHIN) }
    peer&.stop
  end

  PerCallHelpers::PATHS.each do |path|
    it "ends before its deadline on a PerCallTransport (#{path})" do
      failures = fail_caught_writer
      peer = threaded_recording_peer { |incoming| respond(incoming) }
      origin = "http://127.0.0.1:#{peer.peer.port}"
      deadline = ConnectRPC::Deadline.new(CaughtWriter::WITHIN)
      code = on_path(path) { outcome { per_call.call(request("#{origin}/caught", deadline: deadline)) } }
      expect(code).to eq("unavailable")
      expect(failures.pop(timeout: 0)).to have_attributes(writer: true)
    ensure
      peer&.stop
    end
  end
end
