# frozen_string_literal: true

module Bench
  # Payloads match bench/peer/pattern.go: a 12-byte header (the call id as a
  # little-endian uint64, then the message index as a little-endian uint32)
  # followed by a fixed per-position byte pattern, generated once per size
  # before the warm-up. A check compares content as well as length.
  class Pattern
    HEADER = 12
    HEADER_FORMAT = "Q<L<"

    attr_reader :size, :body

    def initialize(size)
      raise ArgumentError, "payload size #{size} is below the #{HEADER}-byte header" if size < HEADER

      @size = size
      @body = Array.new(size) { |position| position < HEADER ? 0 : ((position * 131) + 17) & 0xff }.pack("C*").freeze
    end

    # A writable copy for one worker; #fill rewrites only its header.
    def buffer = @body.dup

    def fill(buffer, call_id, message = 0)
      buffer.bytesplice(0, HEADER, [call_id, message].pack(HEADER_FORMAT))
      buffer
    end

    # Nil when `got` is this pattern for the call and message, otherwise what
    # differs. The common path is one byte comparison against `expected`, the
    # buffer the call sent.
    def check(call_id, message, got, expected = nil)
      return nil if expected && got.bytesize == expected.bytesize && got == expected

      describe(call_id, message, got)
    end

    def describe(call_id, message, got)
      return "payload length #{got.bytesize}, expected #{@size}" unless got.bytesize == @size

      id, index = got.unpack(HEADER_FORMAT)
      return "payload carries call #{id}, expected #{call_id}" unless id == call_id
      return "payload carries message #{index}, expected #{message}" unless index == message

      position = (HEADER...@size).find { |offset| got.getbyte(offset) != @body.getbyte(offset) }
      position && "payload byte #{position} differs from the pattern"
    end
  end
end
