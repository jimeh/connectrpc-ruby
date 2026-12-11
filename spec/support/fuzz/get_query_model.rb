# frozen_string_literal: true

module Fuzz
  # Model of Connect GET query parsing (D3 item 5), written from the
  # application/x-www-form-urlencoded grammar (fields split on "&", the name
  # before the first "=", "+" for space, "%XY" escapes) and the plan's stated
  # rules rather than from get_query.rb: the five Connect controls are kept,
  # truncated to 16 decoded bytes (names to 12) with no error, unknown values
  # are validated and dropped, a repeated control is invalid, and "message"
  # fails resource_exhausted past 4 * ceil(wire_limit / 3) decoded bytes.
  # Faults surface in byte order. Every deadline check precedes the bytes it
  # covers, so at most 1,024 bytes are read between two checks (D9's cadence
  # fix): the field scan checks before reading each 1,024-byte run up to and
  # including its "&", then decoding the name and the value checks at the
  # first byte and before any token that could end more than 1,024 bytes
  # after the last check (an escape, 3 bytes, is the widest), and one check
  # follows the last field.
  module GetQueryModel # rubocop:disable Metrics/ModuleLength
    # https://connectrpc.com/docs/protocol/#unary-get-request
    KEYS = %w[connect base64 compression encoding message].freeze
    CADENCE = 1024
    CONTROL_CAP = 16
    NAME_CAP = 12
    # https://connectrpc.com/docs/protocol/#error-codes
    STATUS = { "invalid_argument" => 400, "deadline_exceeded" => 504, "resource_exhausted" => 429,
               "unimplemented" => 501, "internal" => 500 }.freeze
    # Every public message the GET targets generate locally (D4).
    MESSAGES = ["Malformed GET percent encoding", "Repeated GET parameter", "Message exceeds byte limit",
                "Deadline exceeded", "Invalid GET base64", "Invalid GET message UTF-8", "Missing GET message",
                "Invalid Connect timeout", "Invalid Content-Length", "Unsupported Connect protocol version",
                "Supported content encodings: identity", "Supported content encodings: gzip, identity",
                "Unknown method", "Cannot decompress request"].freeze

    module_function

    def check_message!(message)
      return if MESSAGES.include?(message)

      raise Failure.new("unsafe-message", "local error message is outside the fixed set: #{message.inspect}")
    end

    def message_cap(wire_limit) = 4 * (wire_limit/3r).ceil

    # Fields in query order; a trailing "&" ends the last field rather than
    # starting an empty one.
    def fields(query)
      pieces = query.b.split("&", -1)
      pieces.pop if query.end_with?("&")
      pieces
    end

    # Parses query with a deadline that expires after expire_after checks
    # (nil: never). Returns {"result" => controls or [code, message],
    # "checks" => checks made, the failing one included}.
    def parse(query, wire_limit:, expire_after: nil)
      clock = { checks: 0, limit: expire_after }
      result = catch(:fail) do
        values = {}
        pieces = fields(query)
        pieces.each_with_index do |field, index|
          terminated = index < pieces.size - 1 || query.end_with?("&")
          parse_field(field, terminated, values, wire_limit, clock)
        end
        check(clock)
        values.transform_values { |value| value.unpack1("H*") }
      end
      { "result" => result, "checks" => clock[:checks] }
    end

    def parse_field(field, terminated, values, wire_limit, clock)
      scanned = field.bytesize + (terminated ? 1 : 0)
      ((scanned + CADENCE - 1) / CADENCE).times { check(clock) }
      raw_name, _, raw_value = field.partition("=")
      name = decode(raw_name, NAME_CAP, clock)
      known = KEYS.include?(name)
      fail!("invalid_argument", "Repeated GET parameter") if known && values.key?(name)
      cap = if name == "message" then message_cap(wire_limit)
            elsif known then CONTROL_CAP
            else 0
            end
      value = decode(raw_value, cap, clock, payload: name == "message")
      values[name] = value if known
    end

    # Decodes one name or value in byte order: the cadence check before a
    # token whose widest form could pass the cadence, then its escape, then
    # the cap for the byte it yields.
    def decode(bytes, cap, clock, payload: false) # rubocop:disable Metrics/CyclomaticComplexity, Metrics/PerceivedComplexity
      output = +"".b
      offset = 0
      checked = nil
      while offset < bytes.bytesize
        if checked.nil? || offset + 3 - checked > CADENCE
          check(clock)
          checked = offset
        end
        escape = bytes.getbyte(offset) == 0x25
        width = escape ? 3 : 1
        if escape
          digits = bytes.byteslice(offset + 1, 2)
          fail!("invalid_argument", "Malformed GET percent encoding") unless /\A\h\h\z/n.match?(digits)
          byte = digits.to_i(16)
        else
          byte = bytes.getbyte(offset)
          byte = 0x20 if byte == 0x2b
        end
        offset += width
        if output.bytesize < cap then output << byte
        elsif payload then fail!("resource_exhausted", "Message exceeds byte limit")
        end
      end
      output
    end

    def check(clock)
      clock[:checks] += 1
      fail!("deadline_exceeded", "Deadline exceeded") if clock[:limit] && clock[:checks] > clock[:limit]
    end

    def fail!(code, message) = throw(:fail, [code, message])

    # The "message" control as payload bytes under a decoded limit: URL-safe
    # base64 (RFC 4648 section 5, padding optional, canonical only) when
    # base64 is "1", else UTF-8 text. For base64 the alphabet and the group
    # shape come first, then the decoded size, then the unused bits, so an
    # over-limit noncanonical value is resource_exhausted. Returns hex bytes
    # or [code, message]; causes collects "cause:base64" when the final
    # group's unused bits fail after every earlier check passed (the decoder's
    # own ArgumentError is the internal cause, D4).
    def payload(values, limit:, causes: []) # rubocop:disable Metrics/CyclomaticComplexity, Metrics/PerceivedComplexity
      message = values.fetch("message").b
      if values["base64"] == "1"
        return ["invalid_argument", "Invalid GET base64"] unless /\A[A-Za-z0-9_-]*={0,2}\z/n.match?(message)

        digits = message.sub(/=+\z/n, "")
        padded = message.bytesize != digits.bytesize
        if digits.bytesize % 4 == 1 || (padded && message.bytesize % 4 != 0)
          return ["invalid_argument", "Invalid GET base64"]
        end
        return ["resource_exhausted", "Message exceeds byte limit"] if digits.bytesize * 3 / 4 > limit

        bytes = base64_decode(digits)
        unless bytes
          causes << "cause:base64"
          return ["invalid_argument", "Invalid GET base64"]
        end

        return bytes.unpack1("H*")
      end
      unless message.dup.force_encoding("UTF-8").valid_encoding?
        return ["invalid_argument",
                "Invalid GET message UTF-8"]
      end
      return ["resource_exhausted", "Message exceeds byte limit"] if message.bytesize > limit

      message.unpack1("H*")
    end

    ALPHABET = [*"A".."Z", *"a".."z", *"0".."9", "-", "_"].join.b.freeze

    # Decodes unpadded URL-safe base64 six bits at a time; nil when the final
    # group's unused bits are not zero (RFC 4648 section 3.5).
    def base64_decode(digits)
      bits = digits.each_char.sum("") { |char| format("%06b", ALPHABET.index(char)) }
      used = bits.bytesize / 8 * 8
      return unless bits.byteslice(used..).delete("0").empty?

      [bits.byteslice(0, used)].pack("B*")
    end

    # The Connect GET check order through Server#call (D2): the query size,
    # header normalization, deadline setup with an invalid timeout deferred,
    # parse faults, the codec 415, the body checks, the compression and
    # connect controls, the missing message, the deferred timeout, the
    # unknown method, then the payload, inflation and the request limit.
    # Returns {"status", "error", "body", "reported", "reads"}: "reads" holds
    # the length of each body read, none for a positive Content-Length and one
    # 1-byte read otherwise once the body check is reached. An instrumented
    # server's outcome adds "first_failure", its lifecycle's first recorded
    # failure (D4): nil without an RPC error, the internal cause when there is
    # one, else "public".
    def server(kase)
      state = { reads: [], causes: [] }
      result = server_result(kase, state)
      return result if result == :undecidable

      result = result.merge("reads" => state[:reads])
      return result unless kase.config["server"] == "instrumented"

      failure = state[:causes].first || "public" if result["error"]
      result.merge("first_failure" => failure)
    end

    def server_result(kase, state) # rubocop:disable Metrics/CyclomaticComplexity, Metrics/PerceivedComplexity
      cfg = kase.config
      query = kase.input
      wire_limit = cfg.fetch("wire_limit")
      query_limit = cfg["query_limit"] || ((3 * message_cap(wire_limit)) + 1024)
      return error("resource_exhausted", "Message exceeds byte limit") if query.bytesize > query_limit

      headers = HeaderModel.normalize(HeaderModel.fields(cfg.fetch("headers")))
      timeout = headers["connect-timeout-ms"]
      invalid_timeout = timeout && !(timeout.size == 1 && /\A[0-9]{1,10}\z/n.match?(timeout.first) &&
                                     timeout.first.to_i.positive?)
      parsed = parse(query, wire_limit: wire_limit)["result"]
      return error(*parsed) if parsed.is_a?(Array)

      values = parsed.transform_values { |value| [value].pack("H*") }
      return bare(415) unless %w[proto json].include?(values["encoding"])

      length = headers["content-length"]
      if length
        return error("invalid_argument", "Invalid Content-Length") unless HeaderModel.content_length?(length)
        return bare(415) if length.first.to_i.positive?
      end
      state[:reads] << 1 if cfg["body"]
      return bare(415) unless cfg["body"].to_s.empty?

      coding = values["compression"].to_s.downcase
      gzip = coding == "gzip" && cfg["encoding"] == "gzip"
      unless coding.empty? || coding == "identity" || gzip
        supported = cfg["encoding"] == "gzip" ? "gzip, identity" : "identity"
        return error("unimplemented", "Supported content encodings: #{supported}")
      end
      version = values["connect"].to_s
      return error("invalid_argument", "Unsupported Connect protocol version") unless version.empty? || version == "v1"
      return error("invalid_argument", "Missing GET message") unless values.key?("message")
      return error("invalid_argument", "Invalid Connect timeout") if invalid_timeout
      return error("unimplemented", "Unknown method") unless cfg["path"] == "known"

      bytes = payload(values, limit: wire_limit, causes: state[:causes])
      return error(*bytes) if bytes.is_a?(Array)

      bytes = [bytes].pack("H*")
      if gzip && !bytes.empty?
        decoded = GzipReference.decode(bytes, cfg.fetch("request_limit"))
        case decoded
        when :undecidable, [:either] then return :undecidable
        when [:over_limit] then return error("resource_exhausted", "Message exceeds byte limit")
        when [:malformed]
          state[:causes] << "cause:gzip"
          return error("invalid_argument", "Cannot decompress request")
        end
        bytes = decoded.last
      end
      return error("resource_exhausted", "Message exceeds byte limit") if bytes.bytesize > cfg.fetch("request_limit")

      { "status" => 200, "error" => nil, "body" => bytes.unpack1("H*"), "reported" => [] }
    end

    def error(code, message)
      { "status" => STATUS.fetch(code), "error" => [code, message], "body" => nil,
        "reported" => [] }
    end

    def bare(status) = { "status" => status, "error" => nil, "body" => "", "reported" => [] }
  end

  # A deadline stub that counts checks and expires after a set number.
  class CountingDeadline
    attr_reader :checks

    def initialize(expire_after = nil, &on_check)
      @limit = expire_after
      @checks = 0
      @on_check = on_check
    end

    def check!
      @checks += 1
      @on_check&.call
      raise ConnectRPC::Error.new(:deadline_exceeded, "Deadline exceeded") if @limit && @checks > @limit
    end
  end

  # A query that records which bytes the parser reads between deadline
  # checks. It answers bytesize and getbyte, all GetQuery#parse uses. A gap
  # counts the distinct offsets read, delimiters included, between two
  # consecutive checks (or the start or end of the parse); a byte read again
  # after a check counts again.
  class QueryRecorder
    attr_reader :max_gap

    def initialize(bytes)
      @bytes = bytes.b
      @interval = {}
      @max_gap = 0
    end

    def bytesize = @bytes.bytesize

    def getbyte(index)
      byte = @bytes.getbyte(index)
      @interval[index] = true if byte
      byte
    end

    def checked! = close

    def close
      @max_gap = [@max_gap, @interval.size].max
      @interval = {}
    end
  end
end
