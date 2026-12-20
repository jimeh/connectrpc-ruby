# frozen_string_literal: true

# A peer's frames. They go out through the includer's `bytes`, and what arrives
# becomes short arrays, with field blocks decoded by protocol-hpack's own
# Decompressor. Uses the includer's `encoder` and `decoder`.
module PeerFrames
  REQUEST = [%w[:method POST], %w[:scheme https], %w[:path /], %w[:authority example.test]].freeze
  CONNECT = [%w[:method CONNECT], %w[:authority example.test:443]].freeze
  OK = [%w[:status 200]].freeze

  def raw(type, flags, id, payload = "")
    bytes([payload.bytesize >> 16, payload.bytesize & 0xffff, type, flags, id].pack("CnCCN") + payload.b)
  end

  def block(fields) = Protocol::HPACK::Compressor.new(String.new.b, encoder).encode(fields)

  def headers(id, fields = REQUEST, end_stream: false)
    raw(0x1, 0x4 | (end_stream ? 0x1 : 0), id, block(fields))
  end

  def data(id, content = "", end_stream: false, padding: nil)
    flags = (end_stream ? 0x1 : 0) | (padding ? 0x8 : 0)
    content = [padding].pack("C") + content + ("\0" * padding) if padding
    raw(0x0, flags, id, content)
  end

  def rst_stream(id, code = 0x8) = raw(0x3, 0, id, [code].pack("N"))
  def window_update(id, increment) = raw(0x8, 0, id, [increment].pack("N"))
  def settings(pairs = {}) = raw(0x4, 0, 0, pairs.to_a.flatten.pack("nN" * pairs.size))
  def settings_ack = raw(0x4, 0x1, 0)
  def ping(payload, ack: false) = raw(0x6, ack ? 1 : 0, 0, payload)
  def goaway(last_id, code = 0, debug = "") = raw(0x7, 0, 0, [last_id, code].pack("NN") + debug)

  def describe(frame)
    case frame
    when Protocol::HTTP2::SettingsFrame then frame.acknowledgement? ? [:settings_ack] : [:settings, frame.unpack.to_h]
    when Protocol::HTTP2::WindowUpdateFrame then [:window_update, frame.stream_id, frame.unpack]
    when Protocol::HTTP2::ResetStreamFrame then [:rst_stream, frame.stream_id, frame.unpack]
    when Protocol::HTTP2::GoawayFrame then [:goaway, *frame.unpack]
    when Protocol::HTTP2::PingFrame then [frame.acknowledgement? ? :ping_ack : :ping, frame.unpack]
    when Protocol::HTTP2::HeadersFrame then [:headers, frame.stream_id, decode(frame), frame.end_stream?]
    when Protocol::HTTP2::DataFrame then [:data, frame.stream_id, frame.payload, frame.end_stream?]
    end
  end

  def decode(frame) = Protocol::HPACK::Decompressor.new(frame.unpack, decoder, table_size_limit: 4_096).decode([])
end
