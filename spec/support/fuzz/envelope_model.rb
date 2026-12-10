# frozen_string_literal: true

module Fuzz
  # Decides a gzip payload with Ruby's Zlib::GzipReader, a different
  # implementation from the decoder under test (D2 item 3). Members are read
  # in order under one cumulative output limit, and the next member starts at
  # the reader's input position minus the bytes it reports as unused.
  # Returns [:ok, bytes], [:over_limit], [:malformed], [:either] when a member
  # both crosses the limit and fails validation (D3 item 4: zlib may report
  # either first), or :undecidable for an FHCRC member, which GzipReader
  # rejects as "multi-part" although RFC 1952 allows it.
  module GzipReference
    CAP = 8 * 1024 * 1024

    module_function

    def decode(bytes, limit)
      output = +"".b
      offset = 0
      while offset < bytes.bytesize
        return :undecidable if header_crc?(bytes, offset)

        offset += member(bytes, offset, output)
        return [:over_limit] if output.bytesize > limit
      end
      [:ok, output]
    rescue Zlib::Error
      output.bytesize > limit ? [:either] : [:malformed]
    end

    def header_crc?(bytes, offset)
      bytes.byteslice(offset, 2) == "\x1f\x8b".b && bytes.getbyte(offset + 3).to_i.anybits?(0x02)
    end

    def member(bytes, offset, output)
      io = StringIO.new(bytes.byteslice(offset..))
      reader = Zlib::GzipReader.new(io)
      loop do
        output << reader.readpartial(MAX_READ)
        raise Zlib::DataError, "reference output cap" if output.bytesize > CAP
      end
    rescue EOFError
      unused = reader.unused
      reader.finish
      io.pos - (unused&.bytesize || 0)
    end
  end

  # Whole-buffer model of envelope framing (D2 item 1), written from the
  # Connect envelope grammar and the repository's documented limits, check
  # order (flags, then the length against the wire bound, then the payload)
  # and error table. It takes the case's read boundaries as input, because the
  # first error depends on them: a read that returns more than the reader
  # still needs is a protocol error, and so is end of input inside a prefix or
  # payload.
  class EnvelopeModel # rubocop:disable Metrics/ClassLength
    # The end of a stream: [code, message] or {"any" => [...]}.
    class Stop < StandardError
      attr_reader :result

      def initialize(result)
        super("model stop")
        @result = result
      end
    end

    class Undecidable < StandardError; end

    PREFIX = 5
    FLAG_MESSAGES = { "connect" => "Invalid envelope flags", "grpc" => "Invalid gRPC envelope flags",
                      "web" => "Invalid Web envelope flags" }.freeze

    attr_reader :consumed, :reported

    def either? = @either

    # Reads frames until a clean end or the first error, as Framing#read_frame
    # callers do. Returns the outcome Hash or :undecidable.
    def self.outcome(kase, skip: kase.config.fetch("skip", false))
      model = new(kase.input, chunks: kase.chunks, config: kase.config)
      frames = []
      finish = begin
        while (frame = model.next_frame(skip: skip))
          frames << frame
        end
        "eof"
      rescue Stop => e
        e.result
      end
      base = { "frames" => frames, "consumed" => model.consumed }
      return base.merge("end" => finish, "reported" => model.reported) unless model.either?

      # A gzip payload that may fail either way: each alternative pairs its
      # error with its report, and only the malformed side reports a cause.
      { "any" => finish["any"].map do |result|
        cause = result.last == "Malformed compressed envelope" ? ["gzip"] : []
        base.merge("end" => result, "reported" => model.reported + cause)
      end }
    rescue Undecidable
      :undecidable
    end

    def initialize(input, chunks:, config:)
      @input = input
      @chunks = chunks
      @config = config
      @variant = config.fetch("variant")
      @request = config.fetch("request")
      @gzip = config.fetch("encoding") == "gzip"
      @overlong = config.fetch("overlong", [])
      @encoded_limit = config["encoded_limit"]
      @consumed = @reads = 0
      @terminal = false
      @reported = []
    end

    # Returns [flags, payload hex, length], or nil at a clean end of input.
    # A skipped data payload reads as empty.
    def next_frame(skip: false)
      prefix = exact(PREFIX, eof: true)
      return unless prefix

      flags, length = prefix.unpack("CN")
      validate(flags, length)
      terminal = flags.anybits?(2) && @variant == "connect"
      payload = skip && !terminal ? skip_payload(length) : payload(flags, length, terminal)
      @terminal ||= terminal
      [flags, payload.unpack1("H*"), length]
    end

    # Server single-request completion: true at a clean end of input, false
    # once a valid surplus prefix has been read.
    def surplus?
      prefix = exact(PREFIX, eof: true)
      return false unless prefix

      validate(*prefix.unpack("CN"))
      true
    end

    # One direct read of up to length bytes outside the framing, as
    # verify_tail and the Web tail check make. Returns the bytes read.
    def tail(length)
      read(length)
    end

    def remaining = @input.bytesize - @consumed

    private

    def validate(flags, length)
      validate_flags(flags)
      bound = terminal?(flags) ? limit("terminal_wire_limit") : limit("wire_limit")
      stop("resource_exhausted", "Envelope exceeds wire byte limit") if length > bound
    end

    def validate_flags(flags) # rubocop:disable Metrics/CyclomaticComplexity, Metrics/PerceivedComplexity
      case @variant
      when "connect"
        malformed(FLAG_MESSAGES["connect"]) unless flags.between?(0, 3)
        malformed("Request terminal is forbidden") if flags.anybits?(2) && @request
        malformed("Envelope after terminal") if @terminal
        stop("internal", "Unnegotiated compression") if flags.anybits?(1) && !@gzip
      when "grpc"
        malformed(FLAG_MESSAGES["grpc"]) unless [0, 1].include?(flags)
        malformed("Unnegotiated compression") if flags == 1 && !@gzip
      else
        malformed(FLAG_MESSAGES["web"]) unless [0, 1].include?(flags)
        stop("internal", "Unnegotiated compression") if flags == 1
      end
    end

    def terminal?(flags) = @variant == "connect" && flags.anybits?(2)

    def payload(flags, length, terminal)
      bytes = exact(length)
      bound = terminal ? limit("terminal_limit") : limit("limit")
      bytes = inflate(bytes, bound) if flags.anybits?(1)
      stop("resource_exhausted", "Message exceeds byte limit") if bytes.bytesize > bound
      bytes
    end

    def inflate(bytes, bound)
      malformed("Empty compressed envelope") if bytes.empty?
      result = GzipReference.decode(bytes, bound)
      raise Undecidable if result == :undecidable

      case result.first
      when :ok then result.last
      when :over_limit then stop("resource_exhausted", "Message exceeds byte limit")
      when :malformed then malformed_gzip
      else
        @either = true
        raise Stop, { "any" => [["resource_exhausted", "Message exceeds byte limit"], malformed_result] }
      end
    end

    def malformed_gzip
      @reported << "gzip"
      raise Stop, malformed_result
    end

    def malformed_result = [protocol_code, "Malformed compressed envelope"]

    def skip_payload(length)
      remaining = length
      while remaining.positive?
        piece = exact([remaining, MAX_READ].min)
        remaining -= piece.bytesize
      end
      "".b
    end

    # Framing#exact: loop until length bytes; end of input is clean only
    # before the first byte of a prefix.
    def exact(length, eof: false)
      start = @consumed
      while @consumed - start < length
        need = length - (@consumed - start)
        count = read(need)
        if count.zero?
          return if eof && @consumed == start

          malformed("Truncated envelope")
        end
        malformed("Input exceeded requested fragment") if count > need
      end
      @input.byteslice(start, length)
    end

    # One read: the reader asks for at most 16 KiB of what it needs, and the
    # Web input clamps that to its encoded room plus one.
    def read(need)
      index = @reads
      @reads += 1
      request = [need, MAX_READ].min
      request = [request, @encoded_limit - @consumed + 1].min if @encoded_limit
      count = [Chunking.cap(@chunks, index), remaining].min
      count = [count, request].min unless @overlong.include?(index)
      @consumed += count
      stop("resource_exhausted", "Encoded request exceeds byte limit") if @encoded_limit && @consumed > @encoded_limit
      count
    end

    def limit(name) = @config.fetch(name)

    def protocol_code
      return "internal" if @variant == "grpc"

      @request ? "invalid_argument" : "internal"
    end

    def malformed(message) = stop(protocol_code, message)
    def stop(code, message) = raise(Stop, [code, message])
  end
end
