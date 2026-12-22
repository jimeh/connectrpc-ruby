# frozen_string_literal: true

RSpec.describe ConnectRPC::HTTP2::ServerConnection, "shutdown" do
  http2 = ConnectRPC::HTTP2
  codes = http2::ErrorCode

  # Each returns a pair in that state.
  states = {
    "before the handshake" => -> { connect(handshake: false) },
    "after a failed handshake" => lambda do
      connect(handshake: false).tap do |pair|
        pair.peer.bytes("GET / HTTP/1.1\r\n\r\n#{' ' * 20}")
        expect { pair.connection.handshake }.to raise_error(http2::ConnectionError)
      end
    end,
    "before start" => lambda do
      connect(handshake: false).tap do |pair|
        client = Async::Task.current.async { pair.peer.handshake }
        pair.connection.handshake
        client.wait
      end
    end,
    "when idle" => -> { connect },
    "with an open stream" => -> { connect.tap { |pair| open_stream(pair) } },
    "with a blocked writer" => lambda do
      connect(peer_settings: { 4 => 1_000_000 }, buffer: 16_384, limits: { frame_write_timeout: nil }).tap do |pair|
        open_windows(pair)
        block_writer(pair, open_stream(pair))
      end
    end,
    "once the peer vanished" => lambda do
      connect.tap do |pair|
        open_stream(pair)
        pair.peer.abort
        eventually("the loss") { pair.connection.error }
      end
    end
  }

  def expect_closed(pair)
    expect([pair.io.to_io.closed?, pair.connection.tasks, pair.connection.writers]).to eq([true, [], []])
    expect(pair.connection).not_to be_open
  end

  states.each do |name, state|
    it "closes completely #{name}, also twice, at once and after every other call" do
      calls = {
        close: ->(_) {},
        stop: :stop.to_proc,
        abort: ->(connection) { connection.abort(codes::INTERNAL_ERROR) },
        goaway: :goaway.to_proc,
        goaway_notice: :goaway_notice.to_proc,
        ping: ->(connection) { connection.ping("12345678") },
        flush: ->(connection) { connection.flush(timeout: 0.01) },
        drain: ->(connection) { connection.drain(timeout: 0.01) }
      }
      calls.each_value do |call|
        reactor do |task|
          pair = instance_exec(&state)
          begin
            call.call(pair.connection)
          rescue http2::TimeoutError
            nil
          end
          closers = Array.new(2) { task.async { pair.connection.close(timeout: 0.05) } }
          closers.each(&:wait)
          pair.connection.close
          expect_closed(pair)
        end
      end
    end
  end

  # Async::Cancel and other exceptions than a StandardError leave the engine, as
  # does a `throw` on the caller's own fiber.
  describe "a callback that leaves with more than a StandardError" do
    fatal = Class.new(Exception) # rubocop:disable Lint/InheritException -- the point of it
    exits = { "a cancel" => -> { raise Async::Cancel }, "another exception" => -> { raise fatal },
              "a throw" => -> { throw :halt } }

    def contained(fatal, &block)
      catch(:halt) { block.call }
    rescue Async::Cancel, fatal
      nil
    end

    # Both of two streams leave that way, and a third callback still runs.
    def leave_twice(pair, exit)
      log = []
      [1, 3].each do |id|
        open_stream(pair, id).on_close do
          log << id
          exit.call
        end
      end
      open_stream(pair, 5).on_close { log << 5 }
      log
    end

    exits.each do |name, exit|
      it "does not keep #stop or #close from ending everything, with #{name}" do
        pair = log = nil
        calls = [:stop.to_proc, ->(connection) { connection.abort(codes::NO_ERROR) },
                 ->(connection) { connection.close(timeout: 0.01) }]
        calls.each_with_index do |call, index|
          contained(fatal) do
            reactor do
              pair = connect
              log = leave_twice(pair, exit)
              contained(fatal) { call.call(pair.connection) }
              eventually("the tasks to end") { pair.connection.tasks.empty? } if index.zero?
              pair.peer.leave
              contained(fatal) { pair.connection.close }
            end
          end
          expect(log).to eq([1, 3, 5])
          expect_closed(pair)
        end
      end
    end

    # The connection's own tasks run these.
    it "does not keep the reader, the watchdog or the handshake from ending the connection" do
      clock = ManualClock.new
      cancelling = RuntimeHelpers::Events.new
      cancelling.handlers[:ended] = ->(*) { raise Async::Cancel }
      reactor do |task|
        pair = connect
        open_stream(pair).on_close { raise Async::Cancel }
        pair.peer.rst_stream(1)
        eventually("the loss") { pair.connection.error }

        # One frame that is larger than the sockets hold.
        pair = connect(peer_settings: { 5 => 1_000_000 }, buffer: 16_384, clock: clock, observer: cancelling)
        stream = open_stream(pair)
        writer = task.async(finished: false) { stream.write_trailers([["x-large", "x" * 400_000]]) }
        await_blocked_write(pair)
        eventually("the write to time out") do
          clock.advance(30)
          writer.finished?
        end

        pair = connect(handshake: false, clock: clock, observer: cancelling)
        handshake = task.async(finished: false) { pair.connection.handshake(timeout: 3) }
        eventually("the handshake's timer") { clock.pending.include?(3) }
        clock.advance(3)
        eventually("the handshake") { handshake.finished? }
        expect(pair.connection.tasks).to eq([])
      end
    end
  end

  it "ends when one of its own tasks is cancelled" do
    3.times do |index|
      reactor do
        pair = connect
        stream = open_stream(pair)
        expect(pair.connection.tasks.size).to eq(3)
        pair.connection.tasks[index].cancel
        eventually("the loss") { pair.connection.error }
        expect(stream.outcome.result).to eq(:connection_lost)
      end
    end
  end

  describe "#close" do
    it "sends a GOAWAY, and gives the peer a second to leave" do
      clock = ManualClock.new
      reactor do |task|
        pair = connect(clock: clock, limits: { frame_write_timeout: nil })
        stream = open_stream(pair)
        reason = RuntimeError.new("shutting down")
        closing = task.async { pair.connection.close(reason, timeout: 9) }
        expect(pair.peer.take_one).to eq([:goaway, 1, codes::NO_ERROR, ""])
        eventually("the second that the peer has") { clock.pending == [1] }
        expect(pair.io).not_to be_closed
        clock.advance(1)
        closing.wait
        expect_closed(pair)
        expect(pair.connection.error).to have_attributes(code: nil, cause: reason)
        expect { stream.write("late") }.to raise_error(pair.connection.error)
      end
    end

    it "does not wait once the peer left, and has no error without one" do
      reactor do |task|
        pair = connect
        reading = task.async { pair.peer.rest.tap { pair.peer.close } }
        pair.connection.close(timeout: nil)
        expect(reading.wait).to eq([[:goaway, 0, codes::NO_ERROR, ""]])
        expect(pair.connection.error).to be_nil
      end
    end

    it "discards what the peer still sends, so that the GOAWAY is not lost" do
      reactor do |task|
        pair = connect
        sending = task.async do
          100.times { pair.peer.data(1, "x" * 16_384) }
          pair.peer.leave
        end
        eventually("the error") { pair.connection.error }
        pair.connection.close
        sending.wait
        expect(pair.peer.rest).to eq([[:goaway, 0, codes::PROTOCOL_ERROR, ""]])
      end
    end

    it "finishes although its caller is cancelled" do
      clock = ManualClock.new
      reactor do |task|
        pair = connect(clock: clock, limits: { frame_write_timeout: nil })
        closing = task.async(finished: false) { pair.connection.close }
        pair.peer.take(:goaway)
        closing.cancel
        eventually("the second that the peer has") { clock.pending == [1] }
        expect(closing).to be_running
        clock.advance(1)
        closing.wait
        expect_closed(pair)
        expect(closing).to be_stopped
      end
    end

    it "ends a handshake that is in progress" do
      reactor do |task|
        pair = connect(handshake: false)
        handshake = task.async(finished: false) { pair.connection.handshake }
        pair.connection.close
        expect { handshake.wait }.to raise_error(http2::ConnectionError)
        expect_closed(pair)
        pair.connection.start
        expect(pair.connection.tasks).to eq([])
      end
    end

    it "closes the socket only once a caller that was writing is done with it" do
      reactor do |task|
        pair = connect(peer_settings: { 4 => 1_000_000 }, buffer: 16_384, limits: { frame_write_timeout: nil })
        open_windows(pair)
        stream = open_stream(pair)
        closed = nil
        writer = task.async(finished: false) do
          stream.write("x" * 400_000)
        ensure
          closed = pair.io.closed?
        end
        await_blocked_write(pair)
        pair.connection.close(timeout: 0)
        expect { writer.wait }.to raise_error(pair.connection.error)
        expect(closed).to be(false)
        expect_closed(pair)
      end
    end

    it "cancels each of the connection's tasks, although the closing task is cancelled while it does" do
      reactor do |task|
        closer = nil
        ended = Async::Condition.new
        events = RuntimeHelpers::Events.new
        # The closing task ends the connection, and then cancels the tasks.
        events.handlers[:ended] = lambda do |*|
          closer = Async::Task.current
          ended.signal
        end
        pair = connect(observer: events)
        expect(pair.connection.tasks.size).to eq(3)
        # Wakes up at the first task cancel, which yields.
        task.async do
          ended.wait
          closer.cancel
        end
        closing = task.async(finished: false) { pair.connection.close(timeout: 0) }
        eventually("the close") { closing.finished? }
        expect_closed(pair)
      ensure
        # So that a failure does not leave the closing task waiting for the others.
        pair&.connection&.stop
      end
    end

    it "closes the socket only once a caller that was writing is done, although the closing task is cancelled" do
      reactor do |task|
        hold = Async::Condition.new
        events = RuntimeHelpers::Events.new
        pair = connect(observer: events, limits: { frame_write_timeout: nil })
        stream = open_stream(pair)
        # Callbacks must not yield, but this one does: it keeps the caller in its
        # write after the socket is shut down, which would wake it.
        events.handlers[:stream_writing] = ->(*) { hold.wait }
        writer = task.async(finished: false) { stream.write("x") }
        reading = task.async { pair.peer.rest }
        closing = task.async(finished: false) { pair.connection.close(timeout: 0) }
        # The socket is shut down, and the closing task waits for the writer.
        reading.wait
        closing.children.to_a => [closer]
        closer.cancel
        expect([closer.running?, pair.io.closed?]).to eq([true, false])
        hold.signal
        closing.wait
        expect { writer.wait }.to raise_error(http2::ConnectionError)
        expect_closed(pair)
      ensure
        hold.signal
      end
    end

    it "ends at once when the connection is stopped meanwhile, whenever that is" do
      6.times do |turns|
        reactor do |task|
          pair = instance_exec(&states["before start"])
          stopping = task.async do
            turns.times { Async::Task.current.yield }
            pair.connection.stop
          end
          pair.connection.close(timeout: nil)
          stopping.wait
          expect_closed(pair)
        end
      end
    end

    it "stops a start that is in progress, whenever it comes" do
      6.times do |turns|
        reactor do |task|
          pair = connect(handshake: false)
          client = task.async { pair.peer.handshake }
          pair.connection.handshake
          client.wait
          closing = task.async do
            turns.times { Async::Task.current.yield }
            pair.connection.close(timeout: 0.01)
          end
          pair.connection.start
          closing.wait
          expect_closed(pair)
        end
      end
    end
  end

  describe "#stop" do
    it "ends every stream and the engine's tasks, and leaves the socket to the caller" do
      reactor do
        pair = connect
        stream = open_stream(pair)
        outcome = nil
        stream.on_close { |value| outcome = value }
        reason = IOError.new("raw close")
        pair.connection.stop(reason)
        expect(outcome).to have_attributes(result: :connection_lost, error: pair.connection.error)
        expect(pair.connection.error.cause).to be(reason)
        eventually("the tasks to end") { pair.connection.tasks.empty? }
        expect(pair.io).not_to be_closed
        pair.io.close
        expect(pair.peer.rest).to eq([])
      end
    end

    it "lets a caller that closed the socket join what used it" do
      reactor do
        pair = connect(peer_settings: { 4 => 1_000_000 }, buffer: 16_384)
        open_windows(pair)
        block_writer(pair, open_stream(pair))
        running = pair.connection.tasks + pair.connection.writers
        pair.io.shutdown(:RDWR)
        pair.connection.stop
        running.each { |task| eventually("the task to end") { task.finished? } }
        expect([running.size, pair.connection.writers]).to eq([4, []])
      end
    end
  end

  describe "#handshake" do
    it "raises the protocol error of a wrong preface, and tells the peer" do
      reactor do
        pair = connect(handshake: false)
        pair.peer.bytes(SocketPeer::PREFACE)
        pair.peer.ping("12345678")
        expect { pair.connection.handshake }.to raise_error(http2::ConnectionError) { |error|
          expect([error, error.code]).to eq([pair.connection.error, codes::PROTOCOL_ERROR])
        }
        expect(Array.new(2) { pair.peer.take_one.first(3) }).to match([[:settings, Hash], [:goaway, 0, 1]])
        pair.connection.start
        expect(pair.connection.tasks).to eq([])
      end
    end

    it "cannot be repeated, and has to come before start" do
      reactor do
        pair = connect(handshake: false)
        expect { pair.connection.start }.to raise_error(http2::StateError)
        pair = connect
        expect { pair.connection.handshake }.to raise_error(http2::StateError)
        expect { pair.connection.start }.to raise_error(http2::StateError)
      end
    end

    it "fails when its time is over, and when the peer says nothing" do
      clock = ManualClock.new
      reactor do |task|
        pair = connect(handshake: false, clock: clock)
        handshake = task.async(finished: false) { pair.connection.handshake(timeout: 3) }
        pair.peer.bytes(SocketPeer::PREFACE)
        expect(pair.peer.take_one.first).to eq(:settings)
        clock.advance(3)
        expect { handshake.wait }.to raise_error(http2::ConnectionError) { |error|
          expect(error.cause).to be_a(http2::TimeoutError)
        }
        silent = connect(handshake: false)
        silent.peer.close
        expect { silent.connection.handshake }.to raise_error(http2::ConnectionError) { |error|
          expect(error.cause).to be_a(EOFError)
        }
      end
    end

    it "leaves nothing behind when its caller is cancelled" do
      reactor do |task|
        pair = connect(handshake: false)
        handshake = task.async(finished: false) { pair.connection.handshake }
        handshake.cancel
        eventually("the cancel") { handshake.finished? }
        expect([pair.connection.tasks, pair.connection.error.class]).to eq([[], http2::ConnectionError])
      end
    end
  end

  describe "#flush" do
    it "returns true once the frames queued before it are written, whatever follows" do
      reactor do |task|
        pair = connect(peer_settings: { 4 => 1_000_000 }, buffer: 16_384, limits: { frame_write_timeout: nil })
        open_windows(pair)
        block_writer(pair, open_stream(pair))
        pair.connection.ping("11111111")
        first = task.async { pair.connection.flush }
        pair.connection.ping("22222222")
        second = task.async { pair.connection.flush }
        expect { pair.connection.flush(timeout: 0) }.to raise_error(http2::TimeoutError)
        order = []
        [first, second].each_with_index { |flush, index| task.async { order << [index, flush.wait] } }
        expect(pair.peer.take(:ping).last).to eq([:ping, "11111111"])
        expect(pair.peer.take(:ping).last).to eq([:ping, "22222222"])
        eventually("both flushes") { order.size == 2 }
        expect(order).to eq([[0, true], [1, true]])
      end
    end

    it "returns true when a frame was no longer needed, and false when the connection ended first" do
      reactor do |task|
        pair = connect(peer_settings: { 4 => 1_000_000 }, buffer: 16_384, limits: { frame_write_timeout: nil })
        open_windows(pair)
        block_writer(pair, open_stream(pair))
        pair.peer.headers(3)
        second = pair.connection.accept
        pair.peer.data(3, "x" * 16_384)
        second.read
        unnecessary = task.async { pair.connection.flush }
        # The stream no longer needs its window update.
        pair.peer.data(3, "", end_stream: true)
        await_end(second)
        pair.peer.take_one until unnecessary.finished?
        expect(unnecessary.wait).to be(true)

        pair.connection.ping("12345678")
        lost = task.async { pair.connection.flush }
        pair.connection.stop
        expect(lost.wait).to be(false)
        pair.connection.ping("12345678")
        expect(pair.connection.flush).to be(false)
      end
    end

    it "returns true when a frame was no longer needed, although the write of the next one blocks" do
      # Larger than the sockets hold.
      reply = [*PeerFrames::OK, ["x-large", "x" * 400_000]]
      reactor do |task|
        events = RuntimeHelpers::Events.new
        pair = connect(peer_settings: { 4 => 1_000_000, 5 => 1_000_000 }, buffer: 16_384, observer: events,
                       limits: { frame_write_timeout: nil }, reject: ->(_) { reply })
        open_windows(pair)
        stream = open_stream(pair)
        refused = open_stream(pair, 3)
        writer = block_writer(pair, stream, size: 250_000)
        refused.reset
        flush = task.async { pair.connection.flush }
        # The peer's reset makes ours unnecessary. The reply comes after it.
        pair.peer.rst_stream(3)
        pair.peer.headers(5, [%w[:method GET]], end_stream: true)
        eventually("the request") { events.named(:frame_received).any? { |_, _, id| id == 5 } }
        expect(flush).to be_running
        expect(pair.peer.take_one).to match([:data, 1, anything, false])
        writer.wait
        eventually("the flush", seconds: 2) { flush.finished? }
        expect(flush.wait).to be(true)
        await_blocked_write(pair)
      end
    end

    it "covers exactly one GOAWAY when called in a task started right after it" do
      reactor do |task|
        pair = connect(peer_settings: { 4 => 1_000_000 }, buffer: 16_384,
                       limits: { frame_write_timeout: nil, control_frames: 10_001 })
        open_windows(pair)
        block_writer(pair, open_stream(pair))
        pair.connection.goaway
        written = task.async { pair.connection.flush }
        # More than the sockets hold.
        10_000.times { pair.connection.ping("12345678") }
        others = task.async { pair.connection.flush }
        expect(pair.peer.take(:goaway).last).to eq([:goaway, 1, codes::NO_ERROR, ""])
        expect([written.wait, others.finished?]).to eq([true, false])
      end
    end
  end

  describe "#drain" do
    it "announces the GOAWAY, takes what comes within a round trip, then refuses and waits" do
      reactor do |task|
        pair = connect
        first = open_stream(pair)
        draining = task.async { pair.connection.drain(timeout: 5, debug: "bye") }
        notice, (_, payload) = Array.new(2) { pair.peer.take_one }
        expect(notice).to eq([:goaway, 0x7fff_ffff, codes::NO_ERROR, "bye"])
        pair.peer.headers(3, end_stream: true)
        pair.peer.ping("not this", ack: true)
        pair.peer.ping(payload, ack: true)
        expect(pair.peer.take_one).to eq([:goaway, 3, codes::NO_ERROR, "bye"])
        pair.peer.headers(5)
        expect(pair.peer.take_one).to eq([:rst_stream, 5, codes::REFUSED_STREAM])
        second = pair.connection.accept
        expect([second.id, pair.connection.accept]).to eq([3, nil])
        second.write_headers(PeerFrames::OK, end_stream: true)
        expect(draining).to be_running
        first.reset
        expect(draining.wait).to be_nil
        expect(pair.connection).to be_open
      end
    end

    it "waits for the reset that ended a stream to be written" do
      reactor do |task|
        pair = connect(buffer: 4_096, limits: { frame_write_timeout: nil, control_frames: 10_001 })
        stream = open_stream(pair)
        written = task.async do
          pair.connection.drain(timeout: 5)
          stream.outcome.reset_written?
        end
        pair.peer.ping(pair.peer.take(:ping).last.last, ack: true)
        pair.peer.take(:goaway)
        # More than the sockets hold.
        10_000.times { pair.connection.ping("12345678") }
        stream.reset
        pair.peer.take(:rst_stream)
        expect(written.wait).to be(true)
      end
    end

    it "waits 5 seconds for the answer, and its own timeout for the streams" do
      clock = ManualClock.new
      reactor do |task|
        pair = connect(clock: clock, limits: { frame_write_timeout: nil })
        open_stream(pair)
        draining = task.async(finished: false) { pair.connection.drain(timeout: 8) }
        pair.peer.take(:ping)
        eventually("the wait for the answer") { clock.pending == [5] }
        clock.advance(5)
        expect(pair.peer.take_one).to eq([:goaway, 1, codes::NO_ERROR, ""])
        eventually("the wait for the streams") { clock.pending == [3] }
        clock.advance(3)
        expect { draining.wait }.to raise_error(http2::TimeoutError)
      end
    end
  end

  describe "the last frame of a stream" do
    large = [["x-large", "x" * 400_000]]
    last_frames = {
      "DATA" => ->(stream) { stream.write("x" * 16_384, end_stream: true) },
      "a header block" => ->(stream) { stream.write_trailers(large) }
    }
    # One frame that is larger than the sockets hold.
    peer_settings = { 4 => 1_000_000, 5 => 1_000_000 }

    last_frames.each do |name, write|
      it "is delivered before #drain returns, when it is #{name}" do
        %i[read timeout].each do |ending|
          clock = ManualClock.new
          reactor do |task|
            pair = connect(peer_settings: peer_settings, buffer: 4_096, clock: clock,
                           limits: { frame_write_timeout: nil })
            open_windows(pair)
            stream = open_stream(pair, end_stream: true)
            draining = task.async(finished: false) { pair.connection.drain(timeout: 8) }
            pair.peer.ping(pair.peer.take(:ping).last.last, ack: true)
            pair.peer.take(:goaway)
            writer = task.async(finished: false) { write.call(stream) }
            await_blocked_write(pair)
            expect([pair.connection.stream_count, draining.running?, clock.pending]).to eq([0, true, [8]])
            if ending == :timeout
              clock.advance(8)
              next expect { draining.wait }.to raise_error(http2::TimeoutError)
            end

            expect(pair.peer.take_one).to match([name == "DATA" ? :data : :headers, 1, anything, true])
            expect([draining.wait, writer.wait, pair.connection.open?]).to match([nil, anything, true])
          end
        end
      end
    end

    # As in x/net: no more input means that the peer is gone, although it could
    # have ended only its own side.
    response = [*PeerFrames::OK, *large]
    malformed = [%w[:method GET]]
    crowded = { frame_write_timeout: nil, control_frames: 10_001 }
    {
      "a response" => [PeerFrames::REQUEST, {}],
      "the reply to a rejected request" => [malformed, { reject: ->(_) { response } }]
    }.each do |name, (request, options)|
      it "is lost, and #run says so, when the peer ends its side of the socket before #{name} is written" do
        reactor do
          pair = connect(peer_settings: peer_settings, buffer: 4_096, **options) do |stream|
            stream.write_headers(response, end_stream: true)
          end
          pair.peer.headers(1, request, end_stream: true)
          await_blocked_write(pair)
          pair.peer.leave
          expect(pair.running.wait).to have_attributes(class: http2::ConnectionError, cause: an_instance_of(EOFError))
          expect_closed(pair)
        end
      end
    end

    { "the reset of a rejected request" => [malformed, {}],
      "the reset of a refused request" => [PeerFrames::REQUEST, { admit: ->(_) { false } }],
      "a reply that the peer's own reset made unnecessary" =>
        [malformed, { reject: ->(_) { PeerFrames::OK } }, true] }.each do |name, (request, options, cancel)|
      it "is no loss for #run when the peer leaves before it, if it is #{name}" do
        reactor do
          pair = connect(buffer: 4_096, limits: crowded, **options) { nil }
          # More than the sockets hold, so nothing after them is written.
          10_000.times { pair.connection.ping("12345678") }
          pair.peer.together do
            pair.peer.headers(1, request, end_stream: !cancel)
            pair.peer.rst_stream(1) if cancel
          end
          pair.peer.leave
          expect(pair.running.wait).to be_nil
        end
      end
    end

    it "is no loss for #run when it only stops the upload after a complete response" do
      reactor do
        release = Async::Condition.new
        pair = connect(buffer: 4_096, limits: crowded) do |stream|
          stream.write_headers(PeerFrames::OK, end_stream: true)
          release.wait
        end
        pair.peer.headers(1)
        expect(pair.peer.take_one).to eq([:headers, 1, PeerFrames::OK, true])
        # More than the sockets hold, so the reset waits behind them.
        10_000.times { pair.connection.ping("12345678") }
        release.signal
        eventually("the end of the stream") { pair.connection.stream_count.zero? }
        pair.peer.leave
        expect(pair.running.wait).to be_nil
      end
    end

    it "is waited for by #drain when the connection is aborted meanwhile" do
      reactor do |task|
        pair = connect(peer_settings: peer_settings, buffer: 4_096, limits: { frame_write_timeout: nil })
        first, second = [1, 3].map { |id| open_stream(pair, id, end_stream: true) }
        written = task.async do
          pair.connection.drain(timeout: 5)
          [first.outcome.end_written?, second.outcome.reset_written?]
        end
        pair.peer.ping(pair.peer.take(:ping).last.last, ack: true)
        pair.peer.take(:goaway)
        task.async { first.write_trailers(large) }
        await_blocked_write(pair)
        second.reset
        pair.connection.abort(codes::INTERNAL_ERROR)
        expect(pair.peer.take(:goaway).map(&:first)).to eq(%i[headers rst_stream goaway])
        expect(written.wait).to eq([true, true])
      end
    end

    it "is delivered before #run closes, also when the block left it to another task" do
      clock = ManualClock.new
      reactor do
        pair = connect(peer_settings: peer_settings, buffer: 4_096, clock: clock,
                       limits: { frame_write_timeout: nil }) do |stream|
          stream.write_headers(PeerFrames::OK)
          Async::Task.current.async { stream.write_trailers(large) }
        end
        pair.peer.headers(1, end_stream: true)
        pair.peer.goaway(0)
        await_blocked_write(pair)
        # The second that closing would take.
        clock.advance(1)
        expect(pair.peer.rest).to eq([[:headers, 1, PeerFrames::OK, false], [:headers, 1, large, true],
                                      [:goaway, 1, codes::NO_ERROR, ""]])
        expect(pair.running.wait).to be_nil
      end
    end
  end

  # Ended by us without an error, before or after our SETTINGS were sent.
  %i[close stop].product([false, true]).each do |call, sent|
    it "is no error for #run, but one for #handshake, to #{call} #{sent ? 'after' : 'before'} our SETTINGS" do
      reactor do |task|
        begin_handshake = lambda do |&block|
          pair = connect(handshake: false, &block)
          pair.running ||= task.async(finished: false) { pair.connection.handshake }
          if sent
            pair.peer.bytes(SocketPeer::PREFACE)
            pair.peer.take(:settings)
          end
          pair
        end
        pair = begin_handshake.call { nil }
        pair.connection.public_send(call)
        expect([pair.running.wait, pair.connection.error]).to eq([nil, nil])
        expect_closed(pair)

        pair = begin_handshake.call { nil }
        pair.connection.public_send(call, reason = RuntimeError.new("shutting down"))
        expect(pair.running.wait).to be(pair.connection.error).and have_attributes(cause: reason)

        pair = begin_handshake.call
        pair.connection.public_send(call)
        expect { pair.running.wait }.to raise_error(http2::ConnectionError)
      end
    end
  end

  describe "#run" do
    it "lets the blocks finish once the peer opens no more streams" do
      reactor do
        release = Async::Condition.new
        pair = connect do |stream|
          release.wait if stream.id == 1
          stream.write_headers(PeerFrames::OK, end_stream: true)
        end
        pair.peer.headers(1, end_stream: true)
        pair.peer.goaway(0)
        # x/net also takes a stream after the client's GOAWAY.
        pair.peer.headers(3, end_stream: true)
        expect(pair.peer.take_one).to eq([:headers, 3, PeerFrames::OK, true])
        expect(pair.running).to be_running
        release.signal
        expect(pair.peer.rest).to eq([[:headers, 1, PeerFrames::OK, true], [:goaway, 3, codes::NO_ERROR, ""]])
        expect(pair.running.wait).to be_nil
      end
    end

    it "refuses a stream that comes after it retired the connection" do
      reactor do
        pair = connect
        pair.peer.goaway(0)
        expect(pair.connection.accept).to be_nil
        pair.peer.headers(1)
        expect(pair.peer.take(:rst_stream)).to eq([[:goaway, 0, codes::NO_ERROR, ""],
                                                   [:rst_stream, 1, codes::REFUSED_STREAM]])
        expect(pair.connection.goaway_received).to eq([0, codes::NO_ERROR, ""])
      end
    end

    it "resets the stream of a block that raises, and lets the exception surface in its task" do
      reactor do
        tasks = []
        pair = connect do |_stream|
          tasks << Async::Task.current
          Async::Task.current.instance_variable_set(:@finished, nil) # Expected, so not logged.
          raise ArgumentError, "a bug"
        end
        pair.peer.headers(1)
        expect(pair.peer.take_one).to eq([:rst_stream, 1, codes::INTERNAL_ERROR])
        expect { tasks.first.wait }.to raise_error(ArgumentError, "a bug")
        expect(pair.running).to be_running
      end
    end

    it "swallows only the errors of the block's own stream" do
      reactor do
        tasks = []
        foreign = http2::StreamError.new("of another connection", code: 8)
        pair = connect do |stream|
          tasks << Async::Task.current
          Async::Task.current.instance_variable_set(:@finished, nil) # Expected, so not logged.
          stream.id == 1 ? raise(foreign) : stream.read
        end
        pair.peer.headers(1)
        pair.peer.headers(3)
        expect(pair.peer.take_one).to eq([:rst_stream, 1, codes::INTERNAL_ERROR])
        pair.peer.rst_stream(3)
        expect { tasks.first.wait }.to raise_error(foreign)
        expect(tasks.last.wait).to be_nil
      end
    end

    it "swallows the error of its own content that ended short, which the peer caused" do
      reactor do
        tasks = []
        raised = nil
        pair = connect do |stream|
          tasks << Async::Task.current
          stream.read
        rescue http2::ContentLengthError => e
          raise raised = e
        end
        # No content at all, then an empty DATA frame ends it.
        pair.peer.headers(1, [*PeerFrames::REQUEST, %w[content-length 1]])
        pair.peer.data(1, "", end_stream: true)
        expect(pair.peer.take_one).to eq([:rst_stream, 1, codes::CANCEL])
        expect(tasks.first.wait).to be_nil
        expect(raised&.message).to eq("Content ended after 0 bytes, short of its content-length of 1")
      end
    end

    it "returns the error that ended the connection, after it cancelled the blocks" do
      reactor do
        log = []
        pair = connect do |_stream|
          Async::Condition.new.wait
        ensure
          log << :cancelled
        end
        pair.peer.headers(1)
        pair.peer.ping("12345678")
        pair.peer.take(:ping_ack)
        pair.peer.data(0, "x")
        expect(pair.peer.rest).to eq([[:goaway, 1, codes::PROTOCOL_ERROR, ""]])
        expect(pair.running.wait).to have_attributes(code: codes::PROTOCOL_ERROR)
        expect([log, pair.connection.error]).to eq([[:cancelled], pair.running.wait])
        expect_closed(pair)
      end
    end

    it "returns a handshake's error" do
      reactor do
        pair = connect(handshake: false) { nil }
        pair.peer.bytes("x" * 24)
        expect(pair.peer.rest.last).to eq([:goaway, 0, codes::PROTOCOL_ERROR, ""])
        expect(pair.running.wait).to have_attributes(class: http2::ConnectionError, code: codes::PROTOCOL_ERROR)
        expect_closed(pair)
      end
    end

    it "can be closed from a block" do
      reactor do |task|
        log = []
        pair = connect do |stream|
          pair.connection.close
        ensure
          log << pair.io.closed?
          log << stream.outcome.result
        end
        pair.peer.headers(1)
        reading = task.async { pair.peer.rest }
        expect([pair.running.wait, log]).to eq([nil, [true, :connection_lost]])
        expect(reading.wait).to eq([[:goaway, 1, codes::NO_ERROR, ""]])
      end
    end

    it "ends every block and task, however often and whenever it is cancelled" do
      [[1, 3, 0], [20, 3, 1], [20, 3, 2]].each do |streams, cancels, turns|
        reactor do
          blocks = []
          pair = connect do |_stream|
            blocks << Async::Task.current
            Async::Condition.new.wait
          end
          streams.times { |index| pair.peer.headers((2 * index) + 1) }
          eventually("the blocks") { blocks.size == streams }
          pair.running.cancel
          turns.times { Async::Task.current.yield }
          (cancels - 1).times { pair.running.cancel }
          pair.peer.rest
          eventually("the end of run") { pair.running.finished? }
          expect(blocks).to all(be_finished)
          expect_closed(pair)
        end
      end
    end

    it "ends blocks that defer their first cancel, also when it and the closing task are cancelled on every turn" do
      [1, 100].product([false, true]) do |turns, closing|
        reactor do |task|
          blocks = []
          never = Async::Condition.new
          # Every other one defers, as only cancelling the rest yields.
          pair = connect do |stream|
            blocks << Async::Task.current
            (stream.id % 4) == 1 ? never.wait : blocks.last.defer_cancel { never.wait }
          end
          20.times { |index| pair.peer.headers((2 * index) + 1) }
          eventually("the blocks") { blocks.size == 20 }
          own = pair.connection.tasks
          task.async(finished: false) { pair.connection.close } if closing
          turns.times do
            # Cancelling a task that is over would cancel its children.
            [pair.running, *(pair.connection.tasks - own)].select(&:running?).each(&:cancel)
            task.yield
          end
          pair.peer.rest
          eventually("every task") { [pair.running, *own, *blocks].all?(&:finished?) }
          expect_closed(pair)
        ensure
          never.signal
        end
      end
    end

    # Serves stream 1 with a block that waits and stream 3 with one that defers
    # its cancel, in a task of the spec's own. `cancelled` runs in the first
    # block's task when that is cancelled. Returns the task, and whether the
    # second block still ran when `run` returned.
    def serve_deferring(pair, never, &cancelled)
      deferring = left = nil
      running = Async::Task.current.async(finished: false) do
        pair.connection.run do |stream|
          if stream.id == 1
            begin
              never.wait
            rescue Async::Cancel
              cancelled&.call
              raise
            end
          else
            deferring = Async::Task.current
            deferring.defer_cancel { never.wait }
          end
        end
      ensure
        left = !deferring&.finished?
      end
      pair.peer.handshake
      pair.peer.headers(1)
      pair.peer.headers(3)
      eventually("the blocks") { deferring }
      [running, -> { left }]
    end

    it "gives each block both cancels before it returns, also when it is cancelled again while it closes" do
      clock = ManualClock.new
      never = Async::Condition.new
      reactor do
        pair = connect(handshake: false, clock: clock, limits: { frame_write_timeout: nil })
        running, left = serve_deferring(pair, never)
        running.cancel
        eventually("the second that the peer has") { clock.pending == [1] }
        # The first cancel is deferred, the second raised.
        2.times { running.cancel }
        clock.advance(1)
        running.wait
        expect(left.call).to be(false)
      end
    ensure
      never.signal
    end

    it "makes every first cancel although it is cancelled while it makes them for another caller's close" do
      clock = ManualClock.new
      never = Async::Condition.new
      reactor do |task|
        pair = connect(handshake: false, clock: clock, limits: { frame_write_timeout: nil })
        running, left = serve_deferring(pair, never) { 2.times { running.cancel } }
        task.async(finished: false) { pair.connection.close }
        eventually("the second that the peer has") { clock.pending == [1] }
        running.cancel
        clock.advance(1)
        running.wait
        expect(left.call).to be(false)
      end
    ensure
      never.signal
    end

    it "makes every first cancel although its closing task is cancelled while it makes them" do
      never = Async::Condition.new
      reactor do
        pair = connect(handshake: false, limits: { frame_write_timeout: nil })
        own = nil
        running, left = serve_deferring(pair, never) do
          # The closing task, which makes the first cancels before it starts others.
          (pair.connection.tasks - own) => [closer]
          closer.cancel
        end
        own = pair.connection.tasks
        running.cancel
        pair.peer.rest
        eventually("the close") { pair.io.closed? }
        2.times { running.cancel }
        running.wait
        expect(left.call).to be(false)
      end
    ensure
      never.signal
    end

    it "cuts short a close without a timeout once it is cancelled twice while it closes" do
      reactor do |task|
        writer = returned = nil
        pair = connect(handshake: false, buffer: 16_384, limits: { frame_write_timeout: nil })
        running = task.async(finished: false) do
          pair.connection.run do |stream|
            writer = Async::Task.current
            # One header block, which holds the guard until all of it is written.
            stream.write_headers([*PeerFrames::OK, ["x", "x" * 400_000]])
          end
        ensure
          returned = true
        end
        pair.peer.handshake
        pair.peer.headers(1)
        await_blocked_write(pair)
        # Waits for as long as the write does, which no timeout bounds.
        closing = task.async(finished: false) { pair.connection.close(timeout: nil) }
        running.cancel
        eventually("the first cancel") { writer.cancel_deferred? }
        2.times { running.cancel }
        eventually("run") { returned }
        expect(running).to be_cancelled
        closing.wait
        expect(writer).to be_finished
        expect_closed(pair)
      ensure
        # Ends the write, should it still wait.
        pair&.peer&.close
      end
    end

    it "returns once it is cancelled twice while it closes, although a block ignores its cancels" do
      clock = ManualClock.new
      never = Async::Condition.new
      released = false
      stubborn = nil
      reactor do |task|
        returned = nil
        pair = connect(handshake: false, clock: clock, limits: { frame_write_timeout: nil })
        running = task.async(finished: false) do
          pair.connection.run do
            stubborn = Async::Task.current
            begin
              never.wait
            rescue Async::Cancel
              retry unless released
            end
          end
        ensure
          returned = true
        end
        pair.peer.handshake
        pair.peer.headers(1)
        eventually("the block") { stubborn }
        running.cancel
        eventually("the second that the peer has") { clock.pending == [1] }
        2.times { running.cancel }
        clock.advance(1)
        eventually("run") { returned }
        expect([running.cancelled?, stubborn.running?]).to eq([true, true])
      ensure
        released = true
        stubborn&.cancel
      end
    end

    it "ends after a GOAWAY although the client goes on opening streams" do
      clock = ManualClock.new
      served = 0
      reactor do
        pair = connect(clock: clock, buffer: 16_384) { served += 1 }
        requests = String.new.b
        pair.peer.define_singleton_method(:bytes) { |string| requests << string }
        60_000.times { |index| pair.peer.headers((2 * index) + 1, end_stream: true) }
        # In threads, so that the server always has input.
        raw = pair.peer.io
        flood = [Thread.new { raw.write(requests) }, Thread.new { nil while raw.readpartial(65_536) }]
        flood.each { |thread| thread.report_on_exception = false }
        eventually("a stream") { served.positive? }
        pair.connection.goaway
        # It is closing once it waits for the client to leave.
        eventually("the close") { clock.pending.include?(1) }
        expect(flood.first).to be_alive
        clock.advance(1)
        expect(pair.running.wait).to be_nil
        expect_closed(pair)
      ensure
        flood&.each(&:kill)
        # So that a failure does not leave the closing task waiting.
        clock.advance(60)
      end
    end

    it "ends although a block is stuck in a socket write without a timeout" do
      endings = [->(pair) { pair.connection.abort(codes::NO_ERROR) }, ->(pair) { pair.running.cancel }]
      endings.each do |ending|
        clock = ManualClock.new
        reactor do
          blocks = []
          pair = connect(peer_settings: { 4 => 1_000_000 }, buffer: 16_384, clock: clock,
                         limits: { frame_write_timeout: nil }) do |stream|
            blocks << Async::Task.current
            stream.write_headers(PeerFrames::OK)
            stream.write("x" * 400_000)
          end
          open_windows(pair)
          pair.peer.headers(1)
          pair.peer.take(:headers)
          await_blocked_write(pair)
          ending.call(pair)
          eventually("the close timeout") { clock.pending.include?(1) }
          expect([pair.running.running?, blocks.first.running?]).to eq([true, true])
          clock.advance(1)
          pair.running.wait
          expect(blocks.first).to be_finished
          expect_closed(pair)
        end
      end
    end
  end
end
