# frozen_string_literal: true

module ConnectRPC
  module HTTP2
    # Copied from connectrpc-async's header_list.rb (#369); phases 5 and 8
    # of docs/plans/http2-engine.md delete the original.
    #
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
    # offset and checks each fragment as the decoder enters it, following
    # x/net/http2's CVE-2023-45288 guard. Once the list is exceeded, any
    # later fragment fails the connection, so decoding past the limit
    # reaches at most the end of the current fragment, plus one field that
    # crosses out of it, whose literals the decompressor bounds.
    #
    # A block that is allowed can still take tens of milliseconds, so the caller
    # can have a block called as decoding goes on, between two fields and within
    # a Huffman-coded string.
    module HeaderList
      FIELD_OVERHEAD = 32

      # The fields kept within the limit, in block order, and facts about
      # every field of the block, kept or dropped.
      class Fields < Array
        # The first content-type value in the block.
        attr_reader :content_type
        # What every field counts together, as the limit does.
        attr_reader :list_size

        def initialize
          super
          @list_size = 0
        end

        def exceeded? = !!@exceeded
        def exceeded! = @exceeded = true

        # Whether any field name starts with ":".
        def pseudo_header? = !!@pseudo_header

        # Names are opaque bytes: casecmp? would raise on invalid UTF-8.
        def note(name, value, size)
          @list_size += size
          @pseudo_header ||= name.start_with?(":")
          @content_type ||= value if name.casecmp("content-type")&.zero?
        end
      end

      # protocol-hpack's decompressor with input bounds. Each violation is a
      # CompressionError, which protocol-http2 answers with
      # GOAWAY(COMPRESSION_ERROR). It overrides the public read_integer,
      # read_bytes, read_string and read_header, relying on read_header
      # reading integers through read_integer and literals through
      # read_string, and on read_string reading its length through
      # read_integer and slicing the literal through read_bytes. It reads no
      # instance variables of its superclass, and replaces its decode, and its
      # Huffman decoding with one that can be interrupted.
      class Decompressor < ::Protocol::HPACK::Decompressor
        # x/net/http2's readVarInt fails once its shift reaches 63, after
        # nine continuation bytes, which still admits every 32-bit value
        # with room to spare. protocol-hpack's own loop is unbounded and
        # shifts an ever larger Integer for each byte.
        INTEGER_CONTINUATIONS = 9

        # Every valid index, string length and table size fits in 32 bits,
        # as the header list limit does. A larger index would raise
        # RangeError instead of CompressionError in protocol-hpack.
        INTEGER_MAX = 0xffff_ffff

        # RFC 7541 section 4.2: dynamic table size updates come only at the
        # start of a block, at most two from an encoder. Uncounted, a block
        # of 147 KB of one-byte updates decoded in about 95 ms locally.
        TABLE_SIZE_UPDATES = 2

        # The bytes of a block that are decoded between two calls of `progress`:
        # under 1 ms as fields of one or two bytes, about 0.02 ms of a Huffman code.
        PROGRESS = 64

        def initialize(buffer, context, string_limit:, table_size_limit:)
          super(buffer, context, table_size_limit: table_size_limit)
          @string_limit = string_limit
          @table_size_updates = 0
          @field = false
        end

        # protocol-hpack returns the value read so far when the block ends
        # inside an integer; that is a truncated block here.
        def read_integer(bits)
          mask = (1 << bits) - 1
          value = bits.zero? ? 0 : integer_byte & mask
          return value unless value == mask

          INTEGER_CONTINUATIONS.times do |index|
            byte = integer_byte
            value += (byte & 0x7f) << (7 * index)
            next unless byte < 0x80
            raise ::Protocol::HPACK::CompressionError, "HPACK integer too large" if value > INTEGER_MAX

            return value
          end
          raise ::Protocol::HPACK::CompressionError, "HPACK integer too long"
        end

        # read_string slices each literal here once its length is read. As
        # in x/net/http2, a literal longer than the header list limit is
        # rejected before it is sliced or Huffman-decoded.
        def read_bytes(length)
          if length > @string_limit
            raise ::Protocol::HPACK::CompressionError, "HPACK string exceeds the header list limit"
          end

          super
        end

        # As in x/net/http2, a Huffman-coded literal's decoded string is
        # held to the limit too; it is at most 8/5 of the encoded length, so
        # decoding it stays bounded. protocol-hpack reads the Huffman flag
        # with peek_byte, which fails on a block that ends before the
        # literal, so that is checked first.
        def read_string
          raise ::Protocol::HPACK::CompressionError, "Truncated HPACK string" if end?

          string = peek_byte < 0x80 ? super : read_huffman
          if string.bytesize > @string_limit
            raise ::Protocol::HPACK::CompressionError, "HPACK string exceeds the header list limit"
          end

          string
        end

        # RFC 7541 allows a block with only table size updates, which the
        # superclass rejects. read_header rejects one after a field.
        #
        # Calls the block, if any, whenever about PROGRESS more bytes are
        # decoded. It may leave with `throw`, `return` or an exception, after
        # which the context is unusable.
        def decode(list, &progress)
          # A usual block is short, or not much longer, and does without the Proc.
          @progress = progress if buffer.bytesize > PROGRESS
          due = PROGRESS
          until end?
            field = context.decode(read_header)
            list << field if field
            next if offset < due

            @progress&.call
            due = offset + PROGRESS
          end
          list
        end

        def read_header
          header = super
          if header[:type] == :change_table_size
            raise ::Protocol::HPACK::CompressionError, "HPACK table size update after a field" if @field
            if (@table_size_updates += 1) > TABLE_SIZE_UPDATES
              raise ::Protocol::HPACK::CompressionError, "Too many HPACK table size updates"
            end
          else
            @field = true
          end
          header
        end

        private

        # As the superclass's read_string for a Huffman-coded literal.
        def read_huffman
          length = read_integer(7)
          encoded = read_bytes(length)
          raise ::Protocol::HPACK::CompressionError, "Truncated HPACK string" if encoded.bytesize < length

          Huffman.decode(encoded, PROGRESS, &@progress).force_encoding(Encoding::UTF_8)
        end

        def integer_byte = read_byte || raise(::Protocol::HPACK::CompressionError, "Truncated HPACK integer")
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

        # x/net/http2 fails a fragment larger than twice the header and
        # trailer budgets left. This server counts no `trailer`
        # declarations, so the trailer budget stays the whole limit until
        # the list is exceeded, when both budgets are 0.
        def check(size)
          bound = @fields.exceeded? ? 0 : 2 * (@limit - @size + @limit)
          return if size <= bound

          raise ::Protocol::HTTP2::ProtocolError, "Header block fragment exceeds the remaining header list size"
        end

        def count(field)
          name, value = field
          size = name.bytesize + value.bytesize + FIELD_OVERHEAD
          @fields.note(name, value, size)
          return if @fields.exceeded?

          if @size + size > @limit
            @fields.exceeded!
          else
            @size += size
            # The HPACK dynamic table holds the same strings.
            @fields << field.each(&:freeze).freeze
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
      # and returns its Fields. A `limit` of Float::INFINITY decodes without
      # a header list limit, keeping the decompressor's other bounds. `progress`
      # is Decompressor#decode's.
      def self.decode(block, context, limit:, table_size_limit:, fragments: [block.bytesize], &)
        decompressor = Decompressor.new(block, context, string_limit: limit, table_size_limit: table_size_limit)
        collector = Collector.new(decompressor, fragments, limit)
        decompressor.decode(collector, &)
        collector.fields
      end
    end
  end
end
