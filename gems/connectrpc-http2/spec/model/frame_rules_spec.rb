# frozen_string_literal: true

# The checks that protocol-http2's frame classes leave to their user.
RSpec.describe ConnectRPC::HTTP2::Model::Connection, "frame rules" do
  codes = ConnectRPC::HTTP2::ErrorCode
  block = ->(peer) { peer.block(ModelPeer::REQUEST) }

  # Each runs on a server with stream 1 open.
  {
    "DATA on stream 0" => [codes::PROTOCOL_ERROR, ->(peer) { peer.raw(0x0, 0, 0, "x") }],
    "HEADERS on stream 0" => [codes::PROTOCOL_ERROR, ->(peer) { peer.raw(0x1, 0x4, 0, block[peer]) }],
    "PRIORITY on stream 0" => [codes::PROTOCOL_ERROR, ->(peer) { peer.raw(0x2, 0, 0, "\0" * 5) }],
    "RST_STREAM on stream 0" => [codes::PROTOCOL_ERROR, ->(peer) { peer.rst_stream(0) }],
    "SETTINGS on a stream" => [codes::PROTOCOL_ERROR, ->(peer) { peer.raw(0x4, 0, 1) }],
    "PING on a stream" => [codes::PROTOCOL_ERROR, ->(peer) { peer.raw(0x6, 0, 1, "12345678") }],
    "GOAWAY on a stream" => [codes::PROTOCOL_ERROR, ->(peer) { peer.raw(0x7, 0, 1, "\0" * 8) }],
    "a CONTINUATION of its own" => [codes::PROTOCOL_ERROR, ->(peer) { peer.raw(0x9, 0x4, 1, block[peer]) }],
    "PRIORITY_UPDATE on a stream" => [codes::PROTOCOL_ERROR, ->(peer) { peer.raw(0x10, 0, 1, "\0\0\0\1u=1") }],
    "PRIORITY_UPDATE for stream 0" => [codes::PROTOCOL_ERROR, ->(peer) { peer.raw(0x10, 0, 0, "\0" * 4) }],
    "a short PRIORITY_UPDATE" => [codes::FRAME_SIZE_ERROR, ->(peer) { peer.raw(0x10, 0, 0, "\0" * 3) }],
    "padded DATA without its pad length" => [codes::FRAME_SIZE_ERROR, ->(peer) { peer.raw(0x0, 0x8, 1) }],
    "DATA with padding as long as its payload" => [codes::PROTOCOL_ERROR, ->(peer) { peer.raw(0x0, 0x8, 1, "\3ab") }],
    "padded HEADERS without its pad length" => [codes::FRAME_SIZE_ERROR, ->(peer) { peer.raw(0x1, 0xc, 3) }],
    "HEADERS with a truncated priority" => [codes::FRAME_SIZE_ERROR, ->(peer) { peer.raw(0x1, 0x24, 3, "\0" * 4) }],
    "padded HEADERS with a truncated priority" => [codes::FRAME_SIZE_ERROR, lambda do |peer|
      peer.raw(0x1, 0x2c, 3, "\0" * 5)
    end],
    "HEADERS with padding into its priority" => [codes::PROTOCOL_ERROR, lambda do |peer|
      peer.raw(0x1, 0x2c, 3, "\2#{"\0" * 6}")
    end],
    "GOAWAY under 8 bytes" => [codes::FRAME_SIZE_ERROR, ->(peer) { peer.raw(0x7, 0, 0, "\0" * 7) }],
    "RST_STREAM not of 4 bytes" => [codes::FRAME_SIZE_ERROR, ->(peer) { peer.raw(0x3, 0, 1, "\0" * 5) }],
    "WINDOW_UPDATE not of 4 bytes" => [codes::FRAME_SIZE_ERROR, ->(peer) { peer.raw(0x8, 0, 1, "\0" * 3) }],
    "PING not of 8 bytes" => [codes::FRAME_SIZE_ERROR, ->(peer) { peer.ping("1234567") }],
    "SETTINGS not of 6-byte entries" => [codes::FRAME_SIZE_ERROR, ->(peer) { peer.raw(0x4, 0, 0, "\0" * 5) }],
    "SETTINGS ACK with a payload" => [codes::FRAME_SIZE_ERROR, ->(peer) { peer.raw(0x4, 1, 0, "\0" * 6) }],
    "a frame over our maximum size" => [codes::FRAME_SIZE_ERROR, ->(peer) { peer.raw(0x0, 0, 1, "x" * 16_385) }],
    "a frame between HEADERS and CONTINUATION" => [codes::PROTOCOL_ERROR, lambda do |peer|
      peer.bytes("#{[0, 1, 0x1, 0, 3].pack('CnCCN')}#{"\x82".b}#{[0, 1, 0x0, 0, 3].pack('CnCCN')}x")
    end],
    "a WINDOW_UPDATE of 0 for the connection" => [codes::PROTOCOL_ERROR, ->(peer) { peer.window_update(0, 0) }],
    "a connection window over 2^31-1" => [codes::FLOW_CONTROL_ERROR, lambda do |peer|
      peer.window_update(0, 0x7fff_ffff - 65_535)
      expect(peer.model.state).to eq(:open)
      peer.window_update(0, 1)
    end],
    "SETTINGS that overflow a stream window" => [codes::FLOW_CONTROL_ERROR, lambda do |peer|
      peer.window_update(1, 1)
      peer.settings(4 => 0x7fff_fffe)
      expect(peer.model.state).to eq(:open)
      peer.settings(4 => 0x7fff_ffff)
    end],
    "SETTINGS_ENABLE_PUSH of 2" => [codes::PROTOCOL_ERROR, ->(peer) { peer.settings(2 => 2) }],
    "SETTINGS_INITIAL_WINDOW_SIZE over 2^31-1" => [codes::FLOW_CONTROL_ERROR, lambda do |peer|
      peer.settings(4 => 0x8000_0000)
    end],
    "SETTINGS_MAX_FRAME_SIZE under 16384" => [codes::PROTOCOL_ERROR, ->(peer) { peer.settings(5 => 16_383) }],
    "SETTINGS_MAX_FRAME_SIZE over 2^24-1" => [codes::PROTOCOL_ERROR, ->(peer) { peer.settings(5 => 16_777_216) }],
    "an invalid field block" => [codes::COMPRESSION_ERROR, ->(peer) { peer.raw(0x1, 0x4, 3, "\xff\xff\xff\xff\x7f") }],
    "an HPACK table over our limit" => [codes::COMPRESSION_ERROR, lambda { |peer|
      peer.raw(0x1, 0x4, 3, "\x3f\xe2\x1f\x82")
    }]
  }.each do |name, (code, send)|
    it "ends the connection for #{name}" do
      peer = server
      stream = peer.headers(1)
      instance_exec(peer, &send)
      expect_connection_error(peer, code)
      expect(stream.outcome.error).to equal(peer.model.error)
    end
  end

  # x/net's guard against floods of CONTINUATIONs. Stopping there, unlike
  # dropping fields, leaves the HPACK state behind.
  it "ends the connection for a CONTINUATION after the header list exceeded our limit" do
    peer = server(settings: local(max_header_list_size: 100))
    first = peer.block([["x-a", "v" * 90]])
    second = peer.block([%w[x-b v]])
    peer.bytes([0, first.bytesize, 0x1, 0, 1].pack("CnCCN") + first +
               [0, second.bytesize, 0x9, 0x4, 1].pack("CnCCN") + second)
    expect_connection_error(peer, codes::PROTOCOL_ERROR, last_id: 0)
  end

  it "keeps the framer's and the decoder's exception as the cause" do
    peer = server
    peer.ping("short")
    expect(peer.model.error.cause).to be_a(Protocol::HTTP2::FrameSizeError)
    peer = server
    peer.raw(0x1, 0x4, 1, "\xff")
    expect(peer.model.error.cause).to be_a(Protocol::HPACK::CompressionError)
    expect(peer.model.error).not_to be_remote
  end

  {
    "a PRIORITY not of 5 bytes" => [codes::FRAME_SIZE_ERROR, ->(peer) { peer.raw(0x2, 0, 1, "\0" * 4) }],
    "a WINDOW_UPDATE of 0" => [codes::PROTOCOL_ERROR, ->(peer) { peer.window_update(1, 0) }],
    "a WINDOW_UPDATE of only the reserved bit" => [codes::PROTOCOL_ERROR, ->(peer) { peer.window_update(1, 1 << 31) }],
    "a stream window over 2^31-1" => [codes::FLOW_CONTROL_ERROR, ->(peer) { peer.window_update(1, 0x7fff_0001) }]
  }.each do |name, (code, send)|
    it "resets the stream for #{name}" do
      peer = server
      stream = peer.headers(1)
      send.call(peer)
      expect([stream.state, stream.outcome.code]).to eq([:closed, code])
      expect_resets(peer, [1, code])
      expect_open(peer)
    end
  end

  it "treats a wrong PRIORITY size as a connection error on an idle stream, and ignores it on a closed one" do
    peer = server
    peer.headers(1)
    peer.rst_stream(1)
    peer.raw(0x2, 0, 1, "\0" * 4)
    expect_open(peer)
    peer.raw(0x2, 0, 3, "\0" * 4)
    expect_connection_error(peer, codes::FRAME_SIZE_ERROR)
  end

  it "masks the reserved bit of a WINDOW_UPDATE" do
    peer = server
    stream = peer.headers(1)
    peer.window_update(1, (1 << 31) | 5)
    expect(stream.send_window).to eq(65_540)
  end

  it "ignores unknown frames, PRIORITY and PRIORITY_UPDATE" do
    peer = server
    peer.headers(1)
    peer.take_events
    peer.raw(0xfa, 0xff, 1, "anything")
    peer.raw(0xfa, 0, 0)
    peer.raw(0x2, 0, 1, "\0" * 5)
    peer.raw(0x10, 0, 0, "\0\0\0\1u=1")
    expect([peer.take_events, peer.drain]).to eq([[], []])
    expect_open(peer)
  end

  it "strips padding and priority from HEADERS" do
    peer = server
    peer.raw(0x1, 0x2c, 1, "\x03#{[0x8000_0000, 16].pack('NC')}#{peer.block(ModelPeer::REQUEST)}\0\0\0".b)
    expect(peer.streams[1].headers).to eq(ModelPeer::REQUEST)
  end

  describe "the preface" do
    { "a frame other than SETTINGS" => ->(peer) { peer.ping("12345678") },
      "a SETTINGS ACK" => lambda(&:settings_ack),
      "a bad connection preface" => lambda do |peer|
        Protocol::HTTP2::Framer.new(StringIO.new("GET / HTTP/1.1\r\n\r\n      ")).read_connection_preface
      rescue Protocol::HTTP2::HandshakeError => e
        peer.model.receive_error(e)
      end }.each do |name, send|
      it "ends the connection in either role for #{name}" do
        [server(handshake: false), client(handshake: false)].each do |peer|
          expect(peer.model.state).to eq(:preface)
          send.call(peer)
          expect_connection_error(peer, codes::PROTOCOL_ERROR)
        end
      end
    end
  end

  it "ends a client connection when the server enables push, but accepts 0" do
    peer = client
    peer.settings(2 => 0)
    expect(peer.model.peer_settings.enable_push).to be(false)
    peer.settings(2 => 1)
    expect_connection_error(peer, codes::PROTOCOL_ERROR)
    peer = server
    peer.settings(2 => 1)
    expect_open(peer)
  end

  it "ignores unknown settings and applies repeated ones in order" do
    peer = server
    peer.raw(0x4, 0, 0, [3, 5, 0xff, 1, 3, 7].pack("nN" * 3))
    expect(peer.model.peer_settings).to eq(ConnectRPC::HTTP2::Settings.new(max_concurrent_streams: 7))
  end
end
