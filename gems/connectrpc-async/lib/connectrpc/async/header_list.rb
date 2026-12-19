# frozen_string_literal: true

module ConnectRPC
  module Async
    module Internal
      # Bounded HPACK decoding of one header block against the advertised
      # SETTINGS_MAX_HEADER_LIST_SIZE. Each field counts its name and value
      # bytes plus 32 (RFC 9113 section 6.5.2). The first field that would
      # take the total over the limit marks the list exceeded: it and every
      # later field are dropped, while the rest of the block is still decoded
      # so the connection's HPACK context stays in sync, as x/net/http2's
      # `readMetaFrame` does.
      #
      # protocol-http2 concatenates the HEADERS and CONTINUATION fragments
      # before decoding, so the fragment rule watches the decompressor's
      # offset: a fragment larger than twice the budget left when the decoder
      # enters it fails the connection with PROTOCOL_ERROR (x/net/http2's
      # CVE-2023-45288 guard). Once the list is exceeded the budget is 0, so
      # decoding past the limit stops within the current fragment, or at the
      # end of one field that crosses out of it.
      module HeaderList
        FIELD_OVERHEAD = 32

        # An exceeded list on a stream that resets instead of answering, such
        # as a gRPC request or a request's trailers.
        class Exceeded < ::Protocol::HTTP2::HeaderError
          def initialize(message = "Header list exceeds SETTINGS_MAX_HEADER_LIST_SIZE")
            super
            @code = ::Protocol::HTTP2::Error::ENHANCE_YOUR_CALM
          end
        end

        # The fields kept within the limit, in block order.
        class Fields < Array
          def exceeded? = !!@exceeded
          def exceeded! = @exceeded = true
        end

        # Receives each decoded field from the decompressor.
        class Collector
          attr_reader :fields

          def initialize(decompressor, fragments, limit)
            @decompressor = decompressor
            @fragments = fragments
            @limit = limit
            @size = 0
            @fields = Fields.new
            @fragment = 0
            @fragment_end = fragments.first
            check(@fragment_end)
          end

          # Checks each fragment the decoder entered while reading this field
          # against the budget before the field, then counts the field.
          def <<(field)
            offset = @decompressor.offset
            while offset > @fragment_end
              size = @fragments.fetch(@fragment += 1)
              check(size)
              @fragment_end += size
            end
            count(field)
            self
          end

          private

          def remaining = @fields.exceeded? ? 0 : @limit - @size

          def check(size)
            return unless size > 2 * remaining

            raise ::Protocol::HTTP2::ProtocolError, "Header block fragment exceeds twice the remaining header list size"
          end

          def count(field)
            return if @fields.exceeded?

            name, value = field
            size = name.bytesize + value.bytesize + FIELD_OVERHEAD
            if @size + size > @limit
              @fields.exceeded!
            else
              @size += size
              @fields << field
            end
          end
        end

        def self.limit(value)
          unless value.is_a?(Integer) && value.between?(1, 0xffff_ffff)
            raise ArgumentError, "max_header_list_size must be an integer from 1 to 4294967295"
          end

          value
        end

        # The fragment sizes of a header block of `block_size` bytes that
        # arrived as `frame` and its CONTINUATION frames. The first fragment is
        # what remains once the HEADERS frame's padding and priority fields are
        # stripped; CONTINUATION frames carry neither.
        def self.fragments(block_size, frame)
          continued = []
          continued << frame.length while (frame = frame.continuation)
          [block_size - continued.sum, *continued]
        end

        # Decodes `block` with `context`, the connection's HPACK decoder state,
        # and returns its Fields.
        def self.decode(block, context, limit:, table_size_limit:, fragments: [block.bytesize])
          decompressor = ::Protocol::HPACK::Decompressor.new(block, context, table_size_limit: table_size_limit)
          collector = Collector.new(decompressor, fragments, limit)
          decompressor.decode(collector)
          collector.fields
        end
      end
    end
  end
end
