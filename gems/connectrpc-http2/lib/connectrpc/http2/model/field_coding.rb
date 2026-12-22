# frozen_string_literal: true

module ConnectRPC
  module HTTP2
    module Model
      # Encodes the field blocks of one connection, in wire order.
      class FieldEncoder
        # Never use a larger table, whatever the peer allows.
        TABLE_SIZE = 4_096

        def initialize
          @context = ::Protocol::HPACK::Context.new
          @smallest = @final = nil
        end

        # The peer's SETTINGS allow a table of `size` bytes.
        def resize(size)
          @final = [size, TABLE_SIZE].min
          @smallest = [@smallest || @final, @final].min
        end

        # The dynamic table keeps what it is given, so the caller's strings are
        # copied unless they cannot change.
        def encode(fields)
          compressor = ::Protocol::HPACK::Compressor.new(String.new(encoding: Encoding::BINARY), @context)
          update_table(compressor) if @final
          compressor.encode(fields.map do |name, value|
            [name.frozen? ? name : name.dup.freeze, value.frozen? ? value : value.dup.freeze]
          end)
        end

        private

        # RFC 7541 section 4.2: the first block after changes starts with the
        # smallest size passed through, then the final one.
        # Compressor#encode itself writes at most one.
        def update_table(compressor)
          sizes = [@smallest, @final].uniq
          sizes = [] if sizes == [@context.table_size]
          sizes.each { |size| compressor.write_header(@context.change_table_size(size)) }
          @smallest = @final = nil
        end
      end

      # Decodes the peer's field blocks, in wire order.
      class FieldDecoder
        def initialize
          @context = ::Protocol::HPACK::Context.new
          @reduced = nil
        end

        # The peer acknowledged our SETTINGS_HEADER_TABLE_SIZE of `size`. If
        # its table was larger, its next block must start by shrinking it
        # (RFC 9113 section 4.3.1).
        def acknowledge(size)
          @reduced = [@reduced || size, size].min if size < @context.table_size
        end

        # The fields of a HEADERS frame and its CONTINUATIONs. Raises
        # Protocol::HPACK::Error or Protocol::HTTP2::ProtocolError, after
        # which the context is unusable.
        def decode(frame, limit:, table_size_limit:)
          block = frame.unpack
          check_reduced(block) if @reduced
          HeaderList.decode(block, @context, limit: limit || Float::INFINITY, table_size_limit: table_size_limit,
                                             fragments: HeaderList.fragments(block.bytesize, frame))
        end

        private

        def check_reduced(block)
          first = block.getbyte(0)
          if first && (first & 0xe0) == 0x20
            size = HeaderList::Decompressor.new(block, @context, string_limit: 0, table_size_limit: nil).read_integer(5)
            return @reduced = nil if size <= @reduced
          end

          raise ::Protocol::HPACK::CompressionError, "Field block does not start by reducing the table"
        end
      end
    end
  end
end
