# frozen_string_literal: true

require "tmpdir"
require_relative "../scripts/support/readme"

RSpec.describe "The README's server" do
  it "runs as written: content, trailers, CONNECT and a header list over the limit" do
    codes = ConnectRPC::HTTP2::ErrorCode
    Dir.mktmpdir do |directory|
      ReadmeServer.run(directory) do |port|
        reactor do
          peer = SocketPeer.new(TCPSocket.new("127.0.0.1", port))
          peer.handshake
          peer.headers(1)
          expect(peer.take_one).to eq([:headers, 1, PeerFrames::OK, false])
          peer.data(1, "hello")
          expect(peer.take_one).to eq([:data, 1, "hello", false])
          peer.headers(3, PeerFrames::CONNECT)
          expect(peer.take_one).to eq([:rst_stream, 3, codes::CONNECT_ERROR])
          peer.headers(5, [*PeerFrames::REQUEST, *([["x-large", "x" * 1_000]] * 70)], end_stream: true)
          expect(peer.take_one).to eq([:headers, 5, [%w[:status 431]], true])
          peer.data(1, "", end_stream: true)
          expect(peer.take_one).to eq([:headers, 1, [%w[x-checksum 1]], true])
          peer.goaway(0)
          expect(peer.rest).to eq([[:goaway, 5, codes::NO_ERROR, ""]])
        end
      end
    end
  end
end
