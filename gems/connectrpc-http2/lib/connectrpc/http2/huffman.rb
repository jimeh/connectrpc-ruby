# frozen_string_literal: true

module ConnectRPC
  module HTTP2
    # Decodes HPACK's Huffman code (RFC 7541 section 5.2) in pieces. Internal.
    #
    # protocol-hpack decodes a string in one go, and one of 64 KiB takes many
    # milliseconds. This walks the same table, and lets the caller do something
    # in between.
    module Huffman
      # By state and then by the next four bits: the byte that they complete, if
      # any, and the next state.
      TABLE = ::Protocol::HPACK::Huffman::MACHINE
      # Up to this state, what is left over is at most seven bits, all ones.
      LAST_FINAL_STATE = ::Protocol::HPACK::Huffman::MAX_FINAL_STATE
      EOS = ::Protocol::HPACK::Huffman::EOS
      private_constant :TABLE, :LAST_FINAL_STATE, :EOS

      # Returns a binary String. Calls the block, if any, between two pieces of
      # `size` encoded bytes. Raises a CompressionError for a code with EOS in it,
      # or with padding that is longer than seven bits or not all ones.
      def self.decode(encoded, size)
        decoded = String.new(encoding: Encoding::BINARY)
        state = index = 0
        while index < encoded.bytesize
          yield if block_given? && index.positive?
          stop = [index + size, encoded.bytesize].min
          state = decode_piece(encoded, index, stop, state, decoded)
          index = stop
        end
        return decoded if state <= LAST_FINAL_STATE

        raise ::Protocol::HPACK::CompressionError, "Invalid HPACK Huffman padding"
      end

      # Returns the next state.
      def self.decode_piece(encoded, index, stop, state, decoded)
        while index < stop
          byte = encoded.getbyte(index)
          first, state = TABLE[state][byte >> 4]
          second, state = TABLE[state][byte & 0xf]
          raise ::Protocol::HPACK::CompressionError, "EOS in an HPACK string" if first == EOS || second == EOS

          decoded << first if first
          decoded << second if second
          index += 1
        end
        state
      end
      private_class_method :decode_piece
    end
  end
end
