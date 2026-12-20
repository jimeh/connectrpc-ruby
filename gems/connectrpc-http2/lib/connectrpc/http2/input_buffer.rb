# frozen_string_literal: true

module ConnectRPC
  module HTTP2
    # Content a stream received and the application did not read yet. Internal.
    #
    # Content is copied into chunks, so what it occupies follows its size. One
    # string per DATA frame would let one-byte frames cost the stream's window
    # many times over, and a received payload can share the memory of the whole
    # socket read it came in.
    class InputBuffer
      CHUNK = 16_384

      def initialize
        @chunks = []
      end

      def empty? = @chunks.empty?
      def clear = @chunks.clear
      def shift = @chunks.shift

      def <<(bytes)
        offset = 0
        while offset < bytes.bytesize
          tail = @chunks.last
          @chunks << (tail = String.new) if tail.nil? || tail.bytesize == CHUNK
          part = bytes.byteslice(offset, CHUNK - tail.bytesize)
          tail << part
          offset += part.bytesize
        end
        self
      end
    end
  end
end
