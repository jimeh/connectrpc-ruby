# frozen_string_literal: true

module Fuzz
  # The bounded gzip reference for Compression.decode (D2 item 3, D3 item 4).
  # Members are decided in order with Ruby's Zlib::GzipReader under one
  # cumulative output limit. GzipReader rejects every FHCRC member as
  # "multi-part", so the model checks an FHCRC header itself, as RFC 1952
  # section 2.3.1 defines it (the low 16 bits of the CRC-32 of the header bytes
  # before the CRC), and hands a matching member to the reader with the flag
  # cleared and the two CRC bytes removed. Returns [:ok, bytes], [:over_limit],
  # [:malformed, origin] or [:either, origin], the last for a member that fails validation
  # after its output may already have crossed the limit: zlib may report the
  # error before Ruby delivers the crossing output callback. Ruby's inflate
  # delivers output in pieces of at most 16 KiB, so it holds back at most one
  # piece: a failing member whose output passed the limit by more than that
  # has delivered the crossing piece and is over the limit, and one whose
  # output never reached the limit is malformed. The origin says whether zlib
  # itself rejects the member (:native: corrupt data, a header CRC, data CRC
  # or length check), the input ends inside it (:truncated: zlib waits for
  # more input and the decoder detects the end), or the reader's error does
  # not tell (:unknown, such as a short or foreign header).
  module GzipModel
    FHCRC = 0x02
    FEXTRA = 0x04
    FNAME = 0x08
    FCOMMENT = 0x10
    # The most one input byte can inflate to is under 1.3 KiB (four
    # 258-byte matches of two bits each, plus a match straddling the byte), so
    # output decoded before corrupt deflate data is known to within this many
    # bytes. A header, trailer or truncation error comes after all the output
    # the member's bytes can produce, so that output is exact.
    SLACK = 2048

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
      unless fhcrc?(bytes, offset)
        result = read_member(bytes, offset, output, limit)
        return result.is_a?(Integer) ? offset + result : result
      end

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
      slack = e.is_a?(Zlib::GzipFile::Error) ? 0 : SLACK
      return [:malformed, origin(e)] if decoded + slack <= limit
      return [:over_limit] if decoded - slack - MAX_READ > limit

      [:either, origin(e)]
    end

    def origin(error)
      case error
      when Zlib::GzipFile::NoFooter then :truncated
      when Zlib::GzipFile::CRCError, Zlib::GzipFile::LengthError, Zlib::DataError, Zlib::BufError then :native
      when Zlib::GzipFile::Error then error.message.include?("unexpected end of file") ? :truncated : :unknown
      else :unknown
      end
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
  Zlib::Inflate.prepend(InflateTap)
end
