# frozen_string_literal: true

RSpec.describe ConnectRPC::HTTP2::ServerConnection, "writing" do
  http2 = ConnectRPC::HTTP2

  def blocked(frame_size: 16_384, **)
    pair = connect(peer_settings: { 4 => 0x7fff_ffff, 5 => frame_size }, buffer: 16_384, **)
    open_windows(pair)
    stream = open_stream(pair)
    [pair, stream, block_writer(pair, stream)]
  end

  describe "a peer that stops reading the socket" do
    it "does not stop the reader" do
      reactor do
        events = RuntimeHelpers::Events.new
        pair, stream, writer = blocked(observer: events)
        # The first of these ends a read that began before the write. Only the
        # next ones begin during it.
        pair.peer.ping("12345678")
        eventually("the first frame") { events.named(:ping_received).any? }
        2.times do
          pair.peer.data(1, "still read")
          expect(stream.read).to eq("still read")
        end
        expect(writer).to be_running
        expect(pair.peer.take(:ping_ack).last).to eq([:ping_ack, "12345678"])
      end
    end

    it "ends the connection at the frame write timeout" do
      clock = ManualClock.new
      reactor do
        pair, stream, writer = blocked(clock: clock, limits: { frame_write_timeout: 5 })
        eventually("the watchdog") { clock.pending == [5] }
        2.times { clock.advance(5) && pair.connection.reader.yield }
        expect { writer.wait }.to raise_error(http2::ConnectionError) { |error|
          expect([error, error.cause.class]).to eq([pair.connection.error, http2::TimeoutError])
        }
        expect(stream.outcome).to have_attributes(result: :connection_lost, end_written?: false)
        eventually("the engine's tasks to end") { pair.connection.tasks.empty? }
      end
    end

    it "gets as long again while it still takes bytes" do
      clock = ManualClock.new
      reactor do
        pair, _, writer = blocked(clock: clock, limits: { frame_write_timeout: 5 })
        4.times do
          eventually("the watchdog") { clock.pending == [5] }
          before = transport_progress(pair)
          pair.peer.io.readpartial(8_192) until transport_progress(pair).first > before.first
          await_blocked_write(pair)
          clock.advance(5)
        end
        eventually("the watchdog") { clock.pending == [5] }
        expect([pair.connection.error, writer.running?]).to eq([nil, true])
        clock.advance(5)
        expect { writer.wait }.to raise_error(http2::ConnectionError)
      end
    end

    it "ends the connection for a control frame's own write sooner" do
      clock = ManualClock.new
      reactor do
        limits = { control_frames: 200_000, control_write_timeout: 1, control_timeout: 20 }
        pair = connect(clock: clock, buffer: 4_096, limits: limits)
        stream = open_stream(pair)
        # Answers that nobody reads, until one no longer fits.
        pair.peer.together { 30_000.times { pair.peer.ping("12345678") } }
        await_blocked_write(pair)
        eventually("both deadlines") { clock.pending == [1, 20] }
        # The peer took bytes until the socket was full, so the first of these renews it.
        2.times { clock.advance(1) && pair.connection.reader.yield }
        eventually("the loss") { stream.outcome.result == :connection_lost }
        expect(pair.connection.error.cause).to be_a(http2::TimeoutError)
        pair.connection.close
        expect(pair.connection.tasks).to eq([])
      end
    end

    it "ends the connection for a control frame that waits longer than its bound for a caller without one" do
      clock = ManualClock.new
      reactor do
        pair, _, writer = blocked(clock: clock, limits: { frame_write_timeout: nil, control_timeout: 3 })
        expect(clock.pending).to eq([])
        pair.peer.ping("12345678")
        eventually("the frame's deadline") { clock.pending == [3] }
        clock.advance(3)
        expect { writer.wait }.to raise_error(http2::ConnectionError, &:cause)
        expect(pair.connection.error.cause.message).to match(/control timeout/)
      end
    end

    # The largest DATA frame holds the guard for longer than any other write of
    # a stream, so it is what a control frame can wait for the longest.
    it "gives a control frame that waits for the largest DATA frame the time of that frame" do
      clock = ManualClock.new
      reactor do
        pair, _, writer = blocked(clock: clock, frame_size: 1_000_000,
                                  limits: { frame_write_timeout: 5, control_write_timeout: 1, control_timeout: 2 })
        pair.peer.ping("12345678")
        eventually("the frame's deadline") { clock.pending.include?(2) }
        # Twice the control frame's bound, with a peer that goes on reading.
        2.times do
          clock.advance(2)
          pair.connection.reader.yield
          before = transport_progress(pair)
          pair.peer.io.readpartial(8_192) until transport_progress(pair).first > before.first
          await_blocked_write(pair)
        end
        clock.advance(2)
        pair.connection.reader.yield
        expect([pair.connection.error, writer.running?]).to eq([nil, true])
        # Then it stops, and only the DATA frame's own bound ends the connection.
        2.times { clock.advance(5) && pair.connection.reader.yield }
        expect { writer.wait }.to raise_error(http2::ConnectionError)
        expect(pair.connection.error.cause.message).to match(/frame write timeout/)
      end
    end

    it "leaves no timer behind for a control frame that is written at once" do
      clock = ManualClock.new
      reactor do
        pair = connect(clock: clock, limits: { control_timeout: 3, control_write_timeout: 1 })
        3.times do
          pair.peer.ping("12345678")
          expect(pair.peer.take_one).to eq([:ping_ack, "12345678"])
          expect(clock.pending).to eq([])
        end
      end
    end

    it "is waited for without a frame write timeout" do
      reactor do
        pair, = blocked(limits: { frame_write_timeout: nil })
        expect(pair.connection.tasks.size).to eq(2)
      end
    end
  end

  describe "the write guard" do
    it "is free while a stream waits for credit" do
      reactor do |task|
        pair = connect(peer_settings: { 4 => 10 })
        first = open_stream(pair)
        second = open_stream(pair, 3)
        writer = task.async { first.write("x" * 100, end_stream: true) }
        expect(pair.peer.take_one).to eq([:data, 1, "x" * 10, false])
        expect(pair.connection.writers).to eq([])
        pair.peer.ping("12345678")
        expect(pair.peer.take_one).to eq([:ping_ack, "12345678"])
        second.write("y" * 10, end_stream: true)
        expect(pair.peer.take_one).to eq([:data, 3, "y" * 10, true])
        pair.peer.window_update(1, 90)
        expect(pair.peer.take_one).to eq([:data, 1, "x" * 90, true])
        writer.wait
      end
    end

    it "sends the content that it was given, whatever the caller does with the string meanwhile" do
      reactor do |task|
        pair = connect(peer_settings: { 4 => 10 })
        stream = open_stream(pair)
        content = +"0123456789abcde"
        writer = task.async { stream.write(content, end_stream: true) }
        expect(pair.peer.take_one).to eq([:data, 1, "0123456789", false])
        content.clear
        pair.peer.window_update(1, 100)
        expect(pair.peer.take_one).to eq([:data, 1, "abcde", true])
        writer.wait
      end
    end

    it "runs no method of the caller's string, which could wait between reading credit and spending it" do
      own = Module.new do
        %i[byteslice bytesize empty?].each { |name| define_method(name) { |*| raise "ran #{name}" } }
      end
      string = Class.new(String) { prepend own }
      reactor do
        pair = connect
        stream = open_stream(pair)
        stream.write(string.new("changeable"))
        stream.write(string.new("frozen").freeze)
        stream.write((+"extended").extend(own).freeze, end_stream: true)
        expect(pair.peer.take_one).to eq([:data, 1, "changeable", false])
        expect(pair.peer.take_one).to eq([:data, 1, "frozen", false])
        expect(pair.peer.take_one).to eq([:data, 1, "extended", true])
      end
    end

    it "lists the tasks that write or wait for it, and gives them turns in order" do
      reactor do |task|
        pair, _, writer = blocked
        pair.peer.headers(3)
        second = pair.connection.accept
        other = task.async do
          second.write_headers(PeerFrames::OK)
          second.write("y" * 40_000)
        end
        expect(pair.connection.writers).to eq([writer, other])
        expect(pair.peer.take(:headers).map { |frame| frame[1] }.uniq).to eq([1, 3])
        sizes = Hash.new(0)
        while sizes[3] < 40_000
          _, id, bytes = pair.peer.take_one
          sizes[id] += bytes.bytesize
        end
        expect(writer).to be_running
      end
    end
  end

  describe "a peer that allows large frames" do
    it "gets other frames after each 256 KiB of content" do
      reactor do
        events = RuntimeHelpers::Events.new
        pair, _, writer = blocked(frame_size: 1_000_000, observer: events)
        pair.peer.ping("12345678")
        eventually("the PING") { events.named(:ping_received).any? }
        frames = pair.peer.take(:ping_ack)
        expect(frames.map { |name, _, bytes| [name, bytes&.bytesize] }).to eq([[:data, 262_144], [:ping_ack, nil]])
        expect(pair.peer.take_one[2].bytesize).to eq(400_000 - 262_144)
        writer.wait
      end
    end

    it "gets none over a smaller size once that is acknowledged" do
      reactor do
        pair, _, writer = blocked(frame_size: 1_000_000)
        pair.peer.settings(5 => 16_384)
        eventually("the settings") { pair.connection.peer_settings.max_frame_size == 16_384 }
        frames = pair.peer.take(:settings_ack)
        expect(frames.map { |name, _, bytes| [name, bytes&.bytesize] }).to eq([[:data, 262_144], [:settings_ack, nil]])
        sizes = []
        sizes << pair.peer.take_one[2].bytesize until sizes.sum == 400_000 - 262_144
        expect(sizes).to all(be <= 16_384)
        writer.wait
      end
    end
  end

  describe "cancelling a writer" do
    it "that waits for credit leaves the stream, its credit and the connection as they were" do
      reactor do |task|
        pair = connect(peer_settings: { 4 => 10 })
        stream = open_stream(pair)
        writer = task.async(finished: false) { stream.write("x" * 100) }
        pair.peer.take(:data)
        writer.cancel
        eventually("the cancel") { writer.finished? }
        second = open_stream(pair, 3)
        pair.peer.window_update(3, 100_000)
        second.write("y" * 65_525)
        expect { second.write("y", timeout: 0) }.to raise_error(http2::TimeoutError)
        pair.peer.window_update(0, 1)
        pair.peer.window_update(1, 1)
        stream.write("z")
        expect(pair.connection).to be_open
      end
    end

    it "that waits for its turn sends nothing and leaks no credit" do
      reactor do |task|
        pair, _, writer = blocked
        pair.peer.headers(3)
        second = pair.connection.accept
        waiting = task.async(finished: false) { second.write_headers([%w[:status 500]]) }
        waiting.cancel
        expect([waiting.finished?, pair.connection.writers]).to eq([true, [writer]])
        reading = task.async { [pair.peer.take(:headers).last, pair.peer.take_one] }
        second.write_headers(PeerFrames::OK)
        second.write("after", end_stream: true)
        expect(reading.wait.first).to eq([:headers, 3, PeerFrames::OK, false])
      end
    end

    it "that is writing takes effect once the frame is complete, and the next writer goes on" do
      reactor do |task|
        pair, stream, writer = blocked
        pair.peer.headers(3)
        second = pair.connection.accept
        other = task.async { second.write_headers(PeerFrames::OK, end_stream: true) }
        writer.cancel
        expect(writer).to be_running
        frames = pair.peer.take(:headers)
        other.wait
        eventually("the cancel") { writer.finished? }
        expect(frames.last).to eq([:headers, 3, PeerFrames::OK, true])
        expect(frames[...-1].map { |_, id, bytes| [id, bytes.bytesize] }.uniq).to eq([[1, 16_384]])
        stream.write("next", end_stream: true)
        expect(pair.peer.take(:data).last).to eq([:data, 1, "next", true])
        expect([pair.connection.error, stream.outcome.error]).to eq([nil, nil])
      end
    end

    it "that is writing cuts the frame when cancelled twice, or when an exception is raised into it" do
      cuts = [
        ->(writer) { 2.times { writer.cancel } },
        ->(writer) { Fiber.scheduler.raise(writer.fiber, IOError, "cut") }
      ]
      cuts.each do |cut|
        reactor do
          pair, _, writer = blocked
          cut.call(writer)
          eventually("the write to end") { writer.finished? }
          expect(pair.connection.error).to be_a(http2::ConnectionError)
          pair.connection.close
          expect(pair.io).to be_closed
          expect(pair.peer.io.read.bytesize % 16_393).not_to eq(0)
        end
      end
    end
  end

  describe "an observer that leaves with `throw` before a frame is written" do
    frames = {
      "a head" => ->(stream) { stream.write_headers(PeerFrames::OK, end_stream: true) },
      "content" => ->(stream) { stream.write("x", end_stream: true) },
      "trailers" => ->(stream) { stream.write_trailers([%w[x-sum 1]]) },
      "the end" => :close_write.to_proc
    }
    frames.each do |name, write|
      it "ends the connection, whose HPACK state already has #{name}" do
        reactor do
          events = RuntimeHelpers::Events.new
          pair = connect(observer: events)
          [1, 3].each { |id| pair.peer.headers(id, end_stream: true) }
          stream, other = Array.new(2) { pair.connection.accept }
          stream.write_headers(PeerFrames::OK) unless name == "a head"
          events.handlers[:stream_writing] = ->(*) { throw :halt, :caught }
          expect(catch(:halt) { write.call(stream) }).to eq(:caught)
          expect(pair.connection.error&.cause).to be_an(IOError)
          expect(stream.wait(timeout: 0)).to have_attributes(result: :complete, end_written?: false)
          expect { other.write_headers(PeerFrames::OK) }.to raise_error(pair.connection.error)
        end
      end
    end
  end

  describe "the stream's last frame" do
    # One header block that does not fit into the socket.
    def blocked_last_frame(task)
      pair = connect(buffer: 16_384)
      pair.peer.headers(1, end_stream: true)
      stream = pair.connection.accept
      stream.on_close { @released = stream.close.nil? }
      last = task.async(finished: false) do
        stream.write_headers([*PeerFrames::OK, ["x-large", "x" * 400_000]], end_stream: true)
      end
      await_blocked_write(pair)
      waiting = task.async(finished: false) { stream.wait }
      # The reader's fiber runs on_close, as the writer's is blocked.
      pair.peer.ping("12345678")
      eventually("the stream to be released") { @released }
      expect([stream.outcome.result, stream.outcome.end_written?, waiting.running?]).to eq([:complete, false, true])
      [pair, last, waiting]
    end

    it "counts as written although on_close closed the stream while it was blocked" do
      reactor do |task|
        pair, last, waiting = blocked_last_frame(task)
        pair.peer.io.readpartial(65_536) while last.running?
        expect(waiting.wait).to have_attributes(result: :complete, error: nil, end_written?: true)
      end
    end

    it "counts as lost when that write fails" do
      reactor do |task|
        pair, last, waiting = blocked_last_frame(task)
        pair.peer.abort
        expect { last.wait }.to raise_error(http2::ConnectionError)
        expect(waiting.wait).to have_attributes(result: :complete, end_written?: false,
                                                error: an_instance_of(http2::ConnectionError))
      end
    end
  end
end
