# frozen_string_literal: true

RSpec.describe ConnectRPC::HTTP2::ServerConnection do
  codes = ConnectRPC::HTTP2::ErrorCode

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
