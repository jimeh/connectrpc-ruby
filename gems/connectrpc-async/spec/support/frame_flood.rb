# frozen_string_literal: true

# A raw h2c client, run as its own process by reader_fairness_spec.rb, that
# floods one connection until it is killed. Its blocking writes keep the
# server's socket buffer full, so the server reader always finds buffered
# input. Killing it resets the connection, so the server never reads a
# backlog after the flood.
# Usage: ruby frame_flood.rb PORT priority|rapid_reset|large_headers
require "socket"

def frame(type, flags, stream_id, payload = "")
  [payload.bytesize >> 16, payload.bytesize & 0xffff, type, flags, stream_id].pack("CnCCN") + payload
end

PRIORITY = 0x2
HEADERS = 0x1
RST_STREAM = 0x3
SETTINGS = 0x4
END_STREAM_HEADERS = 0x5
CANCEL = 0x8
# :method POST, :scheme http, :path / from the HPACK static table, and
# :authority "a" as a literal without indexing, so the decoder keeps no state.
HEADER_BLOCK = [0x83, 0x86, 0x84, 0x01, 0x01, 0x61].pack("C*")
PAIRS_PER_WRITE = 2048
# 2,000 copies of accept-encoding: gzip, deflate (static index 16), one byte
# each: about 2 KiB on the wire and 120 KB of decoded header list, which takes
# the server milliseconds to apply.
LARGE_BLOCK = HEADER_BLOCK + ([0x90].pack("C") * 2_000)

port, variant = ARGV
socket = TCPSocket.new("127.0.0.1", Integer(port))
socket.setsockopt(Socket::SOL_SOCKET, Socket::SO_LINGER, [1, 0].pack("ii"))
socket.write("PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n", frame(SETTINGS, 0, 0))
# Discard the server's frames, so its writes never wait on this client.
Thread.new { loop { socket.readpartial(65_536) } }

case variant
when "priority"
  # Stream 1 depends on stream 0 with the default weight.
  chunk = frame(PRIORITY, 0, 1, [0, 15].pack("NC")) * 4096
  loop { socket.write(chunk) }
when "rapid_reset"
  stream_id = 1
  loop do
    chunk = +""
    PAIRS_PER_WRITE.times do
      chunk << frame(HEADERS, END_STREAM_HEADERS, stream_id, HEADER_BLOCK)
      chunk << frame(RST_STREAM, 0, stream_id, [CANCEL].pack("N"))
      stream_id += 2
    end
    socket.write(chunk)
  end
when "large_headers"
  stream_id = 1
  loop do
    socket.write(frame(HEADERS, END_STREAM_HEADERS, stream_id, LARGE_BLOCK))
    stream_id += 2
  end
else
  abort "unknown variant #{variant.inspect}"
end
