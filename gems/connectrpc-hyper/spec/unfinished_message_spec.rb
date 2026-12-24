# frozen_string_literal: true

# How a server ends a response that fails inside a message: with no status after
# the part it sent. docs/streaming.md lists these codes.
RSpec.describe "Responses cut ten bytes short of their message's end" do
  # The call's error code and the messages it delivered.
  def outcome(origin, protocol, transport: hyper, metadata: {})
    received = []
    error = error_of do
      core(origin, transport: transport, protocol: protocol)
        .server_stream(HyperHelpers::RAW_SERVER_STREAM, MSG.new, metadata: metadata, timeout: 5) do |reader|
        reader.each { |message| received << message }
      end
    end
    [error&.code, received]
  end

  it "gives a Connect call over HTTP/1.1 an error and no message" do
    server = TinyHTTP.new do |_request, socket|
      message = MSG.encode(MSG.new(value: "x" * 100))
      part = ([0, message.bytesize].pack("CN") + message).byteslice(0..-11)
      socket.write("HTTP/1.1 200 OK\r\ncontent-type: application/connect+proto\r\ntransfer-encoding: chunked\r\n\r\n" \
                   "#{part.bytesize.to_s(16)}\r\n#{part}\r\n")
      socket.shutdown(Socket::SHUT_WR)
    end
    expect(outcome(server.origin, :connect, transport: hyper(http2: false))).to eq(["unavailable", []])
  ensure
    server&.close
  end

  { [:connect, 2] => "internal", [:grpc, 8] => "canceled", [:grpc, 11] => "resource_exhausted",
    [:grpc, 2] => "internal" }.each do |(protocol, reset), code|
    it "gives a #{protocol} call over HTTP/2 whose stream was reset with code #{reset} #{code} and no message",
       :interop do
      tag = "cut-#{protocol}-#{reset}"
      from = peer.mark
      metadata = { "x-scenario" => "script:#{tag}:head,cut=10,reset=#{reset}" }
      expect(outcome(peer["raw"], protocol, metadata: metadata)).to eq([code, []])
      peer.wait_event(/\Araw script #{tag} cut=10\z/, from: from)
    end
  end
end
