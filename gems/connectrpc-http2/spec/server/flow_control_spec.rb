# frozen_string_literal: true

RSpec.describe ConnectRPC::HTTP2::ServerStream, "flow control" do
  http2 = ConnectRPC::HTTP2

  describe "sending" do
    it "shares the connection's credit between streams" do
      reactor do |task|
        pair = connect(peer_settings: { 4 => 1_000_000 })
        streams = [open_stream(pair), open_stream(pair, 3)]
        writers = streams.map { |stream| task.async { stream.write("x" * 50_000, end_stream: true) } }
        sizes = Hash.new(0)
        receive = lambda do |total|
          while sizes.values.sum < total
            _, id, bytes = pair.peer.take_one
            sizes[id] += bytes.bytesize
          end
        end
        receive.call(65_535)
        expect(writers.map(&:running?)).to include(true)
        pair.peer.window_update(0, 34_465)
        receive.call(100_000)
        writers.each(&:wait)
        expect(sizes).to eq(1 => 50_000, 3 => 50_000)
      end
    end

    it "does not restart the timer when a sibling takes the credit" do
      clock = ManualClock.new
      reactor do |task|
        pair = connect(peer_settings: { 4 => 1_000_000 }, clock: clock, limits: { frame_write_timeout: nil })
        first = open_stream(pair)
        second = open_stream(pair, 3)
        first.write("x" * 65_535)
        sibling = task.async(finished: false) { first.write("s" * 100) }
        writer = task.async(finished: false) { second.write("w" * 100, timeout: 5) }
        clock.advance(4)
        pair.peer.window_update(0, 1)
        expect(pair.peer.take(:data).last).to eq([:data, 1, "x" * 16_384, false])
        expect(pair.peer.take(:data)[2]).to be_nil
        eventually("the sibling to take the credit") { pair.peer.take(:data).last == [:data, 1, "s", false] }
        expect([writer.running?, clock.pending]).to eq([true, [1]])
        clock.advance(1)
        expect { writer.wait }.to raise_error(http2::TimeoutError)
        sibling.cancel
        expect(second.outcome.result).to be_nil
      end
    end

    it "keeps the timer when a sibling takes the credit while both wait for their turn" do
      clock = ManualClock.new
      reactor do |task|
        pair = connect(peer_settings: { 4 => 0 }, clock: clock, buffer: 16_384, limits: { frame_write_timeout: nil })
        open_windows(pair)
        stream = open_stream(pair)
        blocking = open_stream(pair, 3)
        pair.peer.window_update(3, 400_000)
        sibling = task.async(finished: false) { stream.write("s" * 100) }
        writer = task.async(finished: false) { stream.write("w" * 100, timeout: 5) }
        blocked = block_writer(pair, blocking)
        clock.advance(4)
        pair.peer.window_update(1, 1)
        eventually("both to wait for their turn") { pair.connection.writers.size == 3 }
        pair.peer.take_one while blocked.running?
        eventually("the sibling to take the credit") { pair.connection.writers.empty? }
        expect(clock.pending).to eq([1])
        clock.advance(1)
        expect { writer.wait }.to raise_error(http2::TimeoutError)
        sibling.cancel
      end
    end

    it "starts the timer again after each admitted frame, and runs it only while there is no credit" do
      clock = ManualClock.new
      reactor do |task|
        pair = connect(peer_settings: { 4 => 1 }, clock: clock, limits: { frame_write_timeout: nil })
        stream = open_stream(pair)
        stream.write("a", timeout: 0)
        pair.peer.take(:data)
        writer = task.async { stream.write("bcd", timeout: 5) }
        3.times do
          expect(clock.pending).to eq([5])
          clock.advance(4)
          pair.peer.window_update(1, 1)
          pair.peer.take(:data)
        end
        writer.wait
        expect(clock.pending).to eq([])
      end
    end

    it "does not count the time that a frame is blocked in the socket" do
      clock = ManualClock.new
      reactor do
        pair = connect(peer_settings: { 4 => 1_000_000 }, clock: clock, buffer: 16_384,
                       limits: { frame_write_timeout: nil })
        open_windows(pair)
        stream = open_stream(pair)
        writer = block_writer(pair, stream, timeout: 1, size: 300_000)
        clock.advance(100)
        pair.peer.take_one while writer.running?
        expect { writer.wait }.not_to raise_error
      end
    end

    it "wakes a writer without credit when another task ends or resets the stream" do
      ends = { http2::StateError => :close_write.to_proc, http2::StreamError => :reset.to_proc }
      ends.each do |error, ending|
        reactor do |task|
          pair = connect(peer_settings: { 4 => 1 })
          stream = open_stream(pair)
          writer = task.async(finished: false) { stream.write("xyz") }
          pair.peer.take(:data)
          ending.call(stream)
          expect { writer.wait }.to raise_error(error)
        end
      end
    end

    it "refuses content that does not match its content-length before it sends any" do
      reactor do
        pair = connect
        pair.peer.headers(1)
        stream = pair.connection.accept
        stream.write_headers([*PeerFrames::OK, %w[content-length 3]])
        expect { stream.write("four") }.to raise_error(http2::StateError)
        expect { stream.write("ab", end_stream: true) }.to raise_error(http2::StateError)
        stream.write("abc", end_stream: true)
        expect(pair.peer.take(:data)).to eq([[:headers, 1, [*PeerFrames::OK, %w[content-length 3]], false],
                                             [:data, 1, "abc", true]])
      end
    end
  end

  describe "receiving" do
    # The quarter of a window that credit returns at.
    quarter = 65_535 / 4

    it "returns the connection's credit on receipt and the stream's as it is read" do
      reactor do
        pair = connect
        stream = open_stream(pair)
        pair.peer.data(1, "x" * quarter)
        expect(pair.peer.take_one).to eq([:window_update, 0, quarter])
        pair.peer.ping("unread__")
        expect(pair.peer.take_one).to eq([:ping_ack, "unread__"])
        expect(stream.read.bytesize).to eq(quarter)
        expect(pair.peer.take_one).to eq([:window_update, 1, quarter])
      end
    end

    it "returns none for what the stream no longer needs" do
      reactor do
        pair = connect
        stream = open_stream(pair)
        pair.peer.data(1, "x" * (quarter - 1))
        pair.peer.data(1, "y" * quarter, end_stream: true)
        await_end(stream)
        content = [stream.read, stream.read, stream.read, stream.read]
        expect(content.map { |bytes| bytes&.bytesize }).to eq([16_384, 16_381, nil, nil])
        pair.peer.ping("12345678")
        expect(pair.peer.take(:ping_ack)).to eq([[:window_update, 0, (2 * quarter) - 1], [:ping_ack, "12345678"]])
      end
    end

    it "returns the credit of unread content, and wakes a blocked reader, on close_read" do
      reactor do |task|
        pair = connect
        stream = open_stream(pair)
        reader = task.async(finished: false) { stream.read }
        stream.close_read
        expect { reader.wait }.to raise_error(http2::StateError)
        pair.peer.data(1, "x" * quarter)
        expect(pair.peer.take(:window_update) + [pair.peer.take_one]).to contain_exactly(
          [:window_update, 0, quarter], [:window_update, 1, quarter]
        )
        expect { stream.read }.to raise_error(http2::StateError)

        second = open_stream(pair, 3)
        pair.peer.data(3, "x" * 100)
        pair.peer.ping("12345678")
        pair.peer.take(:ping_ack)
        second.close_read
        pair.peer.data(3, "x" * (quarter - 100))
        expect(pair.peer.take(:window_update) + [pair.peer.take_one]).to include([:window_update, 3, quarter])
      end
    end

    it "copies small frames together, and keeps no reference to the socket's reads" do
      reactor do
        pair = connect
        stream = open_stream(pair)
        pair.peer.together { 1_000.times { pair.peer.data(1, "x") } }
        pair.peer.data(1, "y" * 16_000, padding: 5)
        pair.peer.ping("12345678")
        pair.peer.take(:ping_ack)
        expect([stream.read, stream.read]).to eq([("x" * 1_000) + ("y" * 15_384), "y" * 616])
      end
    end

    it "goes on waiting, with the same timer, when another reader takes the content" do
      { "more" => ->(pair, _) { pair.peer.data(1, "more") }, http2::TimeoutError => ->(_, clock) { clock.advance(2) },
        http2::StreamError => ->(pair, _) { pair.peer.rst_stream(1) } }.each do |expected, ending|
        clock = ManualClock.new
        reactor do |task|
          pair = connect(clock: clock, limits: { frame_write_timeout: nil })
          stream = open_stream(pair)
          readers = Array.new(2) { task.async(finished: false) { stream.read(timeout: 5) } }
          clock.advance(3)
          pair.peer.data(1, "one")
          eventually("the first reader") { readers.any?(&:finished?) }
          eventually("the second reader") { clock.pending == [2] }
          first, second = readers.sort_by { |reader| reader.finished? ? 0 : 1 }
          expect([first.wait, second.running?]).to eq(["one", true])
          ending.call(pair, clock)
          next expect(second.wait).to eq(expected) if expected.is_a?(String)

          expect { second.wait }.to raise_error(expected)
        end
      end
    end

    it "leaves no timer behind when it is cancelled, whenever that is" do
      clock = ManualClock.new
      reactor do |task|
        pair = connect(clock: clock, limits: { frame_write_timeout: nil })
        stream = open_stream(pair)
        3.times do |turns|
          reader = task.async { stream.read(timeout: 5) }
          turns.times { task.yield }
          reader.cancel
          eventually("the reader") { reader.finished? }
        end
        eventually("the timers") { clock.pending.empty? }
      end
    end

    it "times a read that has no content, and only that" do
      clock = ManualClock.new
      reactor do |task|
        pair = connect(clock: clock, limits: { frame_write_timeout: nil })
        stream = open_stream(pair)
        reader = task.async(finished: false) { stream.read(timeout: 5) }
        expect(clock.pending).to eq([5])
        clock.advance(5)
        expect { reader.wait }.to raise_error(http2::TimeoutError)
        expect { stream.read(timeout: 0) }.to raise_error(http2::TimeoutError)
        pair.peer.data(1, "late")
        expect(stream.read).to eq("late")
        pair.peer.data(1, "more", end_stream: true)
        await_end(stream)
        expect([stream.read(timeout: 0), stream.read(timeout: 0)]).to eq(["more", nil])
        expect { stream.wait(timeout: 0) }.to raise_error(http2::TimeoutError)
        stream.close_write
        expect(stream.wait(timeout: 0)).to have_attributes(result: :complete, early?: false)
      end
    end
  end
end
