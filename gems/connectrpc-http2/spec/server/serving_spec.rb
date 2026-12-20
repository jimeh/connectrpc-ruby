# frozen_string_literal: true

RSpec.describe ConnectRPC::HTTP2::ServerConnection do
  codes = ConnectRPC::HTTP2::ErrorCode

  describe "the number of blocks at once" do
    # Serves with blocks that go on after the client reset their streams, until
    # `release` is signalled with an id.
    def serve_resets(limit, ids)
      started = []
      release = Hash.new { |conditions, id| conditions[id] = Async::Condition.new }
      pair = connect(settings: { max_concurrent_streams: limit }) do |stream|
        started << stream.id
        release[stream.id].wait
      end
      ids.each do |id|
        pair.peer.headers(id, end_stream: true)
        eventually("stream #{id}") { started.include?(id) }
        pair.peer.rst_stream(id)
      end
      [pair, started, release]
    end

    def settle(pair)
      pair.peer.ping("12345678")
      pair.peer.take(:ping_ack)
    end

    it "is at most the stream limit, also when the client resets every stream" do
      reactor do
        pair, started, release = serve_resets(2, [1, 3])
        pair.peer.headers(5, end_stream: true)
        pair.peer.headers(7, end_stream: true)
        settle(pair)
        expect([started, pair.connection.stream_count]).to eq([[1, 3], 2])
        # The waiting streams hold their slots, and lose them when they close.
        pair.peer.headers(9)
        expect(pair.peer.take_one).to eq([:rst_stream, 9, codes::REFUSED_STREAM])
        pair.peer.rst_stream(5)
        settle(pair)
        release[1].signal
        eventually("the next stream") { started.size == 3 }
        expect([started, pair.connection.stream_count]).to eq([[1, 3, 7], 1])
      end
    end

    it "has no limit without a stream limit" do
      reactor do
        _, started, = serve_resets(nil, (1..241).step(2).to_a)
        expect(started.size).to eq(121)
      end
    end

    it "does not keep `run` from seeing the end of the connection, or the client's GOAWAY" do
      reactor do
        pair, started, = serve_resets(1, [1])
        pair.peer.headers(3)
        settle(pair)
        pair.peer.abort
        expect(pair.running.wait).to be_a(ConnectRPC::HTTP2::ConnectionError)
        expect(started).to eq([1])

        pair, started, release = serve_resets(1, [1])
        pair.peer.headers(3, end_stream: true)
        pair.peer.goaway(0)
        settle(pair)
        pair.peer.rst_stream(3)
        expect(pair.peer.take_one).to eq([:goaway, 3, codes::NO_ERROR, ""])
        expect([started, pair.running.running?]).to eq([[1], true])
        release[1].signal
        pair.peer.leave
        expect(pair.running.wait).to be_nil
      end
    end

    it "still serves the streams that wait when the connection stops taking more" do
      reactor do
        pair, started, release = serve_resets(1, [1])
        pair.peer.headers(3, end_stream: true)
        settle(pair)
        pair.connection.goaway
        pair.peer.take(:goaway)
        release[1].signal
        eventually("the stream that waited") { started == [1, 3] }
        release[3].signal
        pair.peer.take(:rst_stream)
        pair.peer.leave
        expect(pair.running.wait).to be_nil
      end
    end
  end

  %i[tcp tls].each do |transport|
    describe "serving over #{transport}" do
      it "carries content and trailers both ways at once, and several streams" do
        reactor do
          pair = connect(transport) do |stream|
            stream.write_headers([%w[:status 103], %w[link </a>]])
            stream.write_headers(PeerFrames::OK)
            while (bytes = stream.read)
              stream.write(bytes)
            end
            stream.write_trailers([["x-trailers", stream.trailers.to_h.fetch("x-sent", "none")]])
          end
          peer = pair.peer
          peer.headers(1)
          peer.headers(3)
          expect(peer.take(:headers)).to eq([[:headers, 1, [%w[:status 103], %w[link </a>]], false]])
          expect(Array.new(3) { peer.take_one }).to contain_exactly(
            [:headers, 1, PeerFrames::OK, false], [:headers, 3, [%w[:status 103], %w[link </a>]], false],
            [:headers, 3, PeerFrames::OK, false]
          )
          peer.data(1, "ping")
          expect(peer.take_one).to eq([:data, 1, "ping", false])
          peer.data(3, "other", end_stream: true)
          expect(peer.body(3)).to eq(["other", [%w[x-trailers none]]])
          peer.raw(0x1, 0x5, 1, peer.block([%w[x-sent yes]]))
          expect(peer.body(1)).to eq(["", [%w[x-trailers yes]]])
          peer.goaway(0)
          expect(peer.rest).to eq([[:goaway, 3, codes::NO_ERROR, ""]])
          expect(pair.running.wait).to be_nil
          expect([pair.io.closed?, pair.connection.tasks]).to eq([true, []])
        end
      end

      it "moves more than every window and buffer" do
        content = Random.new(1).bytes(300_000)
        reactor do
          pair = connect(transport) do |stream|
            received = String.new.b
            while (bytes = stream.read)
              received << bytes
            end
            stream.write_headers(PeerFrames::OK)
            stream.write(received, end_stream: true)
          end
          pair.peer.headers(1)
          pair.peer.upload(1, content)
          expect(pair.peer.take_last(:headers)).to eq([:headers, 1, PeerFrames::OK, false])
          expect(pair.peer.body(1)).to eq([content, nil])
        end
      end
    end
  end
end
