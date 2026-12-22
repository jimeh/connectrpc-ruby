# frozen_string_literal: true

require_relative "support/served_client"

# However a connection ends, its client reads EOF without closing its own side
# first, and the host keeps no task and no socket of it.
RSpec.describe "An ended HTTP/2 server connection" do
  include ServedClient

  # A response body that waits in its second read until it is cancelled. With
  # `ends`, the cancelled read returns the end of the body instead. `closed`
  # resolves with the error that closes it.
  def held_body(reading, ends: false, closed: nil)
    reads = 0
    Protocol::HTTP::Body::Readable.new.tap do |body|
      body.define_singleton_method(:close) { |error = nil| closed.resolve(error) } if closed
      body.define_singleton_method(:read) do
        next "early" if (reads += 1) == 1

        begin
          reading.enqueue(true)
          Async::Queue.new.dequeue
        rescue Async::Cancel
          raise unless ends
        end
        nil
      end
    end
  end

  def goaway(peer, code)
    frame = Protocol::HTTP2::GoawayFrame.new
    frame.pack(0, code, "")
    peer.connection.write_frame(frame)
  end

  def unfinished(task)
    task.children.to_a.flat_map { |child| [*(child unless child.finished?), *unfinished(child)] }
  end

  # One response is open, held by a `body`, or none is. The block ends the
  # connection.
  def expect_nothing_left(body: nil)
    reactor do |task|
      reading = Async::Queue.new
      application = ->(_request) { Protocol::HTTP::Response[200, {}, body ? body.call(reading) : ["done!"]] }
      with_served_client(task, application) do |session, peer, socket|
        lifetime = session.instance_variable_get(:@lifetime)
        stream = send_get(peer, "/")
        task.with_timeout(2) { reading.dequeue } if body
        wait_until(task, "the response") { peer.wire.data_bytes[stream.id] == 5 }
        expect([unfinished(lifetime).empty?, socket.closed?, peer.eof?]).to eq([false, false, false])
        wait_until(task, "the response's end") { stream.closed? } unless body
        yield session.instance_variable_get(:@resources).first, peer, session
        wait_until(task, "EOF") { peer.eof? }
        wait_until(task, "the socket's close") { socket.closed? }
        wait_until(task, "no task") { unfinished(lifetime).empty? }
        [stream.id, peer.wire.goaways]
      end
    end
  end

  it "leaves nothing after an abort that cuts off a response" do
    expect_nothing_left(body: ->(reading) { held_body(reading) }) { |resource, _| resource.abort }
  end

  it "leaves nothing after an abort whose cancelled response body returns its end" do
    closed = Async::Promise.new
    reason = IOError.new("retired")
    expect_nothing_left(body: ->(reading) { held_body(reading, ends: true, closed: closed) }) do |resource, _|
      resource.abort(reason)
    end
    expect(closed.value).to be(reason)
  end

  # The session fails every socket before it aborts the first connection, so a
  # stream can close before its connection has the error to retire with.
  it "leaves nothing after a session's abort, and closes a response body with its connection's error" do
    closed = Async::Promise.new
    expect_nothing_left(body: ->(reading) { held_body(reading, ends: true, closed: closed) }) do |resource, _, session|
      resource.define_singleton_method(:abort) do |*args, **options|
        # Lets the engine's reader find the end first.
        3.times { Async::Task.current.yield }
        super(*args, **options)
      end
      session.abort
    end
    expect(closed.value).to be_an(IOError).and have_attributes(message: "HTTP/2 connection closed")
  end

  it "leaves nothing after a frame error of the peer that cuts off a response" do
    expect_nothing_left(body: ->(reading) { held_body(reading) }) { |_, peer| raw_data(peer, 0, "x") }
  end

  [0, 2].each do |code|
    it "closes at once, and leaves nothing, on a GOAWAY with code #{code} while no stream is open" do
      id, goaways = expect_nothing_left { |_, peer| goaway(peer, code) }
      expect(goaways).to eq(EngineProbe.selected::ANSWERS_GOAWAY ? [[id, 0, ""]] : [])
    end
  end
end
