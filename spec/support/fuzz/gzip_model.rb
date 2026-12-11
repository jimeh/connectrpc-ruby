# frozen_string_literal: true

module Fuzz
  # The bounded gzip reference for Compression.decode (D2 item 3, D3 item 4).
  # Members are decided in order with Ruby's Zlib::GzipReader under one
  # cumulative output limit. GzipReader rejects every FHCRC member as
  # "multi-part", so the model checks an FHCRC header itself, as RFC 1952
  # section 2.3.1 defines it (the low 16 bits of the CRC-32 of the header bytes
  # before the CRC), and hands a matching member to the reader with the flag
  # cleared and the two CRC bytes removed. Returns [:ok, bytes], [:over_limit],
  # [:malformed, origin] or [:either, origin], the last for a member that
  # fails validation after its output may already have crossed the limit:
  # zlib may report the error before Ruby delivers the crossing output
  # callback. Ruby's inflate delivers output in pieces of 16 KiB and can hold
  # back one piece plus zlib's pending match output (observed: 16,772 bytes of
  # a truncated member, none delivered), so a failing member whose output
  # passed the limit by more than a piece and SLACK has delivered the crossing
  # piece and is over the limit. Output is never delivered beyond what the
  # member's bytes decode to, so one whose output never reached the limit is
  # malformed. The origin says whether zlib itself rejects the member
  # (:native: corrupt data, a bad method, reserved flags, a header CRC, data
  # CRC or length check), the input ends inside it (:truncated: zlib waits for
  # more input and the decoder detects the end), or the reader's error does
  # not tell (:unknown: a short or foreign header, or a short trailer whose
  # data CRC zlib may already have checked).
  module GzipModel
    FHCRC = 0x02
    FEXTRA = 0x04
    FNAME = 0x08
    FCOMMENT = 0x10
    # The most one input byte can inflate to is under 1.3 KiB (four
    # 258-byte matches of two bits each, plus a match straddling the byte), so
    # output decoded before corrupt deflate data is known to within this many
    # bytes. A header, trailer or truncation error comes after all the output
    # the member's bytes can produce, so that output is exact. SLACK also
    # covers zlib's pending match output on the held-back side.
    SLACK = 2048
    # The method (deflate) and reserved flag bits zlib checks first
    # (RFC 1952 section 2.3.1).
    DEFLATE = 8
    RESERVED = 0xe0

    # The members' decoded bytes, retained up to the limit, and a running total.
    class Output
      attr_reader :bytes, :total

      def initialize(limit)
        @limit = limit
        @bytes = +"".b
        @total = 0
      end

      def <<(piece)
        @total += piece.bytesize
        @bytes << piece if @total <= @limit
        self
      end

      def over?(limit) = @total > limit
    end

    # An IO that returns one byte per read, so GzipReader hands out the output
    # it decoded before an error instead of discarding a whole read's worth.
    class Trickle
      def initialize(bytes)
        @bytes = bytes
        @position = 0
      end

      def read(_length = nil, _buffer = nil)
        return if @position >= @bytes.bytesize

        @position += 1
        @bytes.byteslice(@position - 1, 1)
      end

      def readpartial(length, buffer = nil)
        read(length, buffer) || raise(EOFError)
      end
    end

    module_function

    def decode(bytes, limit)
      bytes = bytes.b
      output = Output.new(limit)
      offset = 0
      while offset < bytes.bytesize
        offset = member(bytes, offset, output, limit)
        return offset if offset.is_a?(Array)
        return [:over_limit] if output.over?(limit)
      end
      [:ok, output.bytes]
    end

    # Decides one member and returns the offset of the next, or the verdict
    # for a member that fails.
    def member(bytes, offset, output, limit)
      return fhcrc_member(bytes, offset, output, limit) if fhcrc?(bytes, offset)

      result = read_member(bytes, offset, output, limit)
      result.is_a?(Integer) ? offset + result : result
    end

    # An FHCRC member: zlib checks the method and reserved flags first, then
    # the header CRC, before handing the member to the reader.
    def fhcrc_member(bytes, offset, output, limit)
      method, flags = bytes.byteslice(offset + 2, 2).unpack("CC")
      return %i[malformed native] if method != DEFLATE || flags.anybits?(RESERVED)

      finish = header_end(bytes, offset)
      return %i[malformed truncated] unless finish && finish + 2 <= bytes.bytesize

      header = bytes.byteslice(offset, finish - offset)
      return %i[malformed native] unless bytes.byteslice(finish, 2).unpack1("v") == (Zlib.crc32(header) & 0xffff)

      header.setbyte(3, header.getbyte(3) & ~FHCRC)
      copy = header + bytes.byteslice((finish + 2)..)
      result = read_member(copy, 0, output, limit)
      result.is_a?(Integer) ? offset + result + 2 : result
    end

    def fhcrc?(bytes, offset)
      bytes.byteslice(offset, 2) == "\x1f\x8b".b && bytes.getbyte(offset + 3).to_i.anybits?(FHCRC)
    end

    # The offset where the header CRC starts: after the 10 fixed bytes and the
    # optional extra field, name and comment. nil when the input ends first.
    def header_end(bytes, offset) # rubocop:disable Metrics/CyclomaticComplexity
      flags = bytes.getbyte(offset + 3)
      position = offset + 10
      position = extra_end(bytes, position) if flags.anybits?(FEXTRA)
      [FNAME, FCOMMENT].select { |flag| flags.anybits?(flag) }.each do
        position &&= bytes.index("\0".b, position)&.succ
      end
      position if position && position <= bytes.bytesize
    end

    # The offset after the extra field (two length bytes, then that many).
    def extra_end(bytes, position)
      length = bytes.byteslice(position, 2)&.unpack1("v")
      length && (position + 2 + length)
    end

    def read_member(bytes, offset, output, limit)
      before = output.total
      io = StringIO.new(bytes.byteslice(offset..))
      reader = Zlib::GzipReader.new(io)
      loop { output << reader.readpartial(MAX_READ) }
    rescue EOFError
      unused = reader.unused
      reader.finish
      io.pos - (unused&.bytesize || 0)
    rescue Zlib::Error => e
      decoded = before + decoded_before_error(bytes.byteslice(offset..))
      return [:malformed, origin(e)] if decoded + (e.is_a?(Zlib::GzipFile::Error) ? 0 : SLACK) <= limit
      return [:over_limit] if decoded - SLACK - MAX_READ > limit

      [:either, origin(e)]
    end

    NATIVE = [Zlib::GzipFile::CRCError, Zlib::GzipFile::LengthError, Zlib::DataError, Zlib::BufError].freeze

    # GzipReader's "unexpected end of file" is deflate data cut short. A
    # missing footer (NoFooter) stays unknown: zlib checks the data CRC as soon
    # as its four bytes arrive, before the length.
    def origin(error)
      return :native if NATIVE.any? { |kind| error.is_a?(kind) }

      error.message.include?("unexpected end of file") ? :truncated : :unknown
    end

    # The output GzipReader decodes before it reports the member's error, read
    # one input byte at a time.
    def decoded_before_error(bytes)
      total = 0
      reader = Zlib::GzipReader.new(Trickle.new(bytes))
      loop { total += reader.readpartial(MAX_READ).bytesize }
    rescue Zlib::Error, EOFError
      total
    end
  end

  # Records each native inflate output while the current fiber opts in
  # (Thread#[] storage is fiber-local), as spec/gzip_spec.rb:361-380 does with
  # a stub: a call with a block records each chunk it yields, and one without a
  # block records its return value.
  module InflateTap
    def inflate(*, **, &block)
      log = Thread.current[:fuzz_inflate_log]
      return super unless log
      return super.tap { |output| log << output.bytesize if output && !output.empty? } unless block

      super do |chunk|
        log << chunk.bytesize
        block.call(chunk)
      end
    end
  end

  # Records each native error inflate raises while the current fiber opts in,
  # so a case can tell zlib's own exception objects from substitutes.
  module InflateErrors
    def inflate(*, **, &)
      super
    rescue Zlib::Error => e
      Thread.current[:fuzz_inflate_errors]&.push(e)
      raise
    end
  end
  Zlib::Inflate.prepend(InflateTap)
  Zlib::Inflate.prepend(InflateErrors)
end
