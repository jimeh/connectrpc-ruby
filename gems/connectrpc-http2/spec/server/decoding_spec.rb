# frozen_string_literal: true

# One field block can take tens of milliseconds to decode, so the reader lets
# other tasks run meanwhile. They find the connection as it was before the frame.
RSpec.describe ConnectRPC::HTTP2::ServerConnection, "while it decodes a field block" do
  http2 = ConnectRPC::HTTP2
  codes = http2::ErrorCode
  request = PeerFrames::REQUEST
  # 300 bytes in the dynamic table, and 2 KB of the block.
  list = [["x-indexed", "i" * 300], *Array.new(200) { |index| ["x-#{index}", "v"] }].freeze

  let(:admitted) { [] }
  let(:events) { RuntimeHelpers::Events.new }
  let(:decoding) { { running: false, pieces: 0 } }

  # Every look at the clock ends a turn, or none does.
  def turns_end(now)
    time = 0
    allow(ConnectRPC::HTTP2::Timing::Monotonic).to receive(:now) { now ? time += 1 : 0 }
  end

  # Only a pause sleeps on this clock.
  def begin_connection(**)
    connect(clock: ManualClock.new, limits: { frame_write_timeout: nil }, observer: events,
            admit: ->(stream) { admitted << stream.id }, **)
  end

  # Runs the block in another task while the next long block is decoded, which finds
  # its frame not applied yet.
  def meanwhile
    turn = Async::Condition.new
    watch_decoding { turn.signal }
    Async::Task.current.async(finished: false) do
      turn.wait
      expect(decoding[:running]).to be(true)
      yield
    end
  end

  # Runs the block at every callback of a decode, before the reader's.
  def watch_decoding
    allow(ConnectRPC::HTTP2::HeaderList).to receive(:decode).and_wrap_original do |original, *list, **limits, &progress|
      decoding[:running] = true
      original.call(*list, **limits) do
        decoding[:pieces] += 1
        yield
        progress.call
      end
    ensure
      decoding[:running] = false
    end
  end

  describe "lets another task run" do
    # The turns that another task has while the block of a request is decoded.
    def turns_within(block)
      reactor do |task|
        pair = begin_connection
        watch_decoding { nil }
        turns = 0
        other = task.async do
          until admitted.any?
            turns += 1 if decoding[:running]
            Async::Task.current.yield
          end
        end
        pair.peer.raw(0x1, 0x5, 1, pair.peer.block(PeerFrames::REQUEST) + block)
        other.wait
        turns
      end
    end

    blocks = {
      "many small fields" => "\x40\x01a\x00".b + ("\xbe".b * 1_800),
      # "&" has a code of eight bits: this is 8,192 of them, and the length less 127.
      "one long Huffman-coded string" => "\x00\x01a\xff\x81\x3f".b + Protocol::HPACK::Huffman.encode("&" * 8_192)
    }
    blocks.each do |name, block|
      it "after every 64 bytes of #{name}, if that takes long" do
        turns_end(true)
        expect(turns_within(block)).to be >= (block.bytesize / 64) - 2
      end

      it "only after #{name}, if that takes no time" do
        turns_end(false)
        expect(turns_within(block)).to eq(0)
      end
    end
  end

  it "applies no later frame of the connection, and keeps the order of the HPACK state" do
    turns_end(true)
    reactor do
      pair = begin_connection
      other = meanwhile do
        5.times { Async::Task.current.yield }
        expect([admitted, events.named(:ping_received)]).to eq([[], []])
      end
      pair.peer.together do
        pair.peer.headers(1, [*request, *list], end_stream: true)
        pair.peer.ping("12345678")
        pair.peer.headers(3, [*request, *list.last(30)], end_stream: true)
      end
      other.wait
      expect(Array.new(2) { pair.connection.accept.headers }).to eq([[*request, *list], [*request, *list.last(30)]])
      expect(events.seen.map(&:first) & %i[frame_received ping_received]).to eq(%i[frame_received ping_received])
      expect(pair.peer.take_one).to eq([:ping_ack, "12345678"])
    end
  end

  it "refuses the request if a drain fixed the last stream meanwhile" do
    turns_end(true)
    reactor do
      pair = begin_connection
      stream = open_stream(pair)
      drained = meanwhile { pair.connection.goaway }
      pair.peer.headers(3, [*request, *list])
      expect(drained.wait).to eq(1)
      expect(Array.new(2) { pair.peer.take_one }).to eq([[:goaway, 1, codes::NO_ERROR, ""],
                                                         [:rst_stream, 3, codes::REFUSED_STREAM]])
      stream.write("still served")
      expect(pair.peer.take_one).to eq([:data, 1, "still served", false])
      expect(admitted).to eq([1])
    end
  end

  it "ignores trailers of a stream that was reset meanwhile, but not their HPACK state" do
    turns_end(true)
    reactor do
      pair = begin_connection
      stream = open_stream(pair)
      stream.on_end { raise "The trailers were applied" }
      reset = meanwhile { stream.reset }
      pair.peer.headers(1, list, end_stream: true)
      expect(pair.peer.take_one).to eq([:rst_stream, 1, codes::CANCEL])
      reset.wait
      pair.peer.headers(3, [*request, *list.last(30)])
      expect(pair.connection.accept.headers).to eq([*request, *list.last(30)])
      expect([stream.outcome.result, pair.connection.error]).to eq([:local_reset, nil])
      expect { stream.trailers }.to raise_error(http2::StreamError)
    end
  end

  # What an observer raises ends the connection at the next step of any task.
  it "tells the peer what is wrong with the block, also if the observer raises for its frame" do
    turns_end(true)
    reactor do
      pair = begin_connection
      events.handlers[:frame_received] = ->(type, *) { raise "observer" if type == 1 }
      pinged = meanwhile { pair.connection.ping("12345678") }
      pair.peer.raw(0x1, 0x5, 1, pair.peer.block([*request, *list]) + "\x80".b)
      expect(pair.peer.take(:goaway).last.first(3)).to eq([:goaway, 0, codes::COMPRESSION_ERROR])
      pinged.wait
    end
  end

  describe "ends soon" do
    endings = {
      "stop" => [1, ->(pair) { pair.connection.stop }],
      # Its GOAWAY says that the server did nothing with the stream.
      "an error" => [0, ->(pair) { pair.connection.abort(codes::INTERNAL_ERROR) }],
      "a cancel of the reader" => [1, ->(pair) { pair.connection.reader.cancel }],
      "a cancel of the reader, and one that the observer raises" =>
        [1, ->(pair) { pair.connection.reader.cancel }, Async::Cancel]
    }
    endings.each do |name, (last_id, ending, raised)|
      it "with #{name}, and admits nothing" do
        turns_end(true)
        reactor do
          pair = begin_connection
          reader = pair.connection.reader
          before = reported = nil
          events.handlers[:ended] = lambda do |*|
            reported = pair.connection.goaway
            raise raised if raised
          end
          ended = meanwhile do
            before = decoding[:pieces]
            ending.call(pair)
          end
          pair.peer.headers(1, [*request, *list])
          ended.wait
          pair.peer.leave
          eventually("the reader's end") { reader.finished? }
          expect(decoding[:pieces] - before).to be <= 2
          expect([admitted, pair.connection.open?]).to eq([[], false])
          # A host sees by the difference that a stream was lost.
          expect([reported, pair.connection.goaway]).to eq([0, last_id])
        end
      end
    end

    it "with a graceful close, which then sees the peer leave" do
      turns_end(true)
      reactor do
        pair = begin_connection
        closed = meanwhile { pair.connection.close }
        pair.peer.headers(1, [*request, *list])
        expect(pair.peer.take(:goaway).last).to eq([:goaway, 0, codes::NO_ERROR, ""])
        pair.peer.leave
        closed.wait
        expect([admitted, pair.io.closed?, pair.connection.tasks]).to eq([[], true, []])
      end
    end
  end
end
