# frozen_string_literal: true

module Fuzz
  # Model of header normalization, the header field parsers and the server
  # entry points' header handling (D3 item 6). Host strings keep their
  # encoding tag: a config string is a JSON string (UTF-8 text) or
  # {"hex" => bytes, "tag" => "utf-8" | "binary" | "utf-16le"}. Normalization
  # lower-cases the ASCII letters of every name's bytes and merges repeated
  # names in order. The library reads a string that is invalid in its
  # encoding, or whose encoding is not ASCII-compatible, as bytes (D9), and
  # ASCII folding of a valid ASCII-compatible string changes the same bytes.
  # The model then reads every name and value as bytes, with ASCII
  # case-insensitive comparisons for media types and codings (RFC 9110
  # sections 5.1 and 8.3.1). Ruby's String#strip trims HTTP whitespace plus
  # NUL, LF, VT, FF and CR; the repository's list parsers use it, so the
  # model accepts that widening, like the zero grpc-timeout one.
  module HeaderModel # rubocop:disable Metrics/ModuleLength
    # https://connectrpc.com/docs/protocol/#error-codes
    STATUS = { "invalid_argument" => 400, "deadline_exceeded" => 504, "resource_exhausted" => 429,
               "unimplemented" => 501, "internal" => 500 }.freeze
    # Connect's reserved metadata names (docs/support.md, Metadata::RESERVED's
    # documented list) and prefixes; anything else outside a token name and
    # printable ASCII values is omitted from request metadata.
    RESERVED = %w[accept accept-encoding accept-post allow connection content-encoding content-length content-type
                  expect host keep-alive proxy-authenticate proxy-authorization proxy-connection te trailer
                  transfer-encoding upgrade].freeze
    RESERVED_PREFIXES = %w[connect- trailer- grpc-].freeze
    TOKEN = /\A[!#$%&'*+.^_`|~0-9A-Za-z-]+\z/n
    # PROTOCOL-HTTP2.md (grpc v1.76.0): TimeoutUnit.
    UNITS = { "H" => 3600r, "M" => 60r, "S" => 1r, "m" => 1/1000r, "u" => 1/1_000_000r,
              "n" => 1/1_000_000_000r }.freeze
    FIELD_LIMIT = 65_536
    ACCEPT_LIMIT = 8192
    ACCEPT_ENTRIES = 32
    ORIGIN = "https://a.example"
    # The host response the CORS cases may supply, and its fields as given.
    SUPPLIED_FIELDS = { "X-App" => ["1"], "Vary" => ["Accept-Encoding"] }.freeze
    PREFLIGHT_VARY = %w[Origin Access-Control-Request-Method Access-Control-Request-Headers].freeze
    DEFAULT_POLICY = { "credentials" => false, "max_age" => 0, "expose" => [] }.freeze
    TAGS = { "utf-8" => Encoding::UTF_8, "binary" => Encoding::BINARY, "utf-16le" => Encoding::UTF_16LE }.freeze
    # Every public message the header targets generate locally (D4).
    MESSAGES = ["Invalid Connect timeout", "Invalid grpc-timeout", "Duplicate grpc-status",
                "Invalid gRPC status details", "Message exceeds byte limit", "Invalid Content-Length",
                "Invalid grpc-encoding", "Unsupported grpc-encoding", "Unsupported Connect protocol version",
                "Supported content encodings: identity", "Deadline exceeded", "gRPC field block exceeds byte limit",
                "Web requires identity HTTP encoding", "Truncated Web request", "Expected exactly one request",
                "Internal error"].freeze

    module_function

    def check_message!(message)
      return if MESSAGES.include?(message)

      raise Failure.new("unsafe-message", "local error message is outside the fixed set: #{message.inspect}")
    end

    # A config string as a host string with its encoding tag.
    def string(value)
      return value.dup.force_encoding(Encoding::UTF_8) if value.is_a?(String)

      bytes = [value.fetch("hex")].pack("H*")
      bytes.force_encoding(TAGS.fetch(value.fetch("tag")))
    end

    # [[name, [values]]] as host strings, in order.
    def fields(list) = list.map { |name, values| [string(name), values.map { |value| string(value) }] }

    # A header map as the host passes it; repeated names stay separate keys.
    def host(list) = fields(list).each_with_object({}) { |(name, values), map| (map[name] ||= []).concat(values) }

    def lower(name) = name.b.downcase

    def normalize(fields)
      fields.each_with_object({}) do |(name, values), result|
        (result[lower(name).b] ||= []).concat(values.map(&:b))
      end
    end

    def single(headers, name) = headers[name]&.then { |values| values.size == 1 ? values.first : nil }
    def ci(value) = value&.b&.downcase

    def metadata(headers) # rubocop:disable Metrics/CyclomaticComplexity
      headers.each_with_object({}) do |(name, values), result|
        next if RESERVED.include?(name) || name.start_with?(*RESERVED_PREFIXES)
        next unless /\A[0-9A-Za-z_.-]+\z/n.match?(name)
        next unless values.all? { |value| /\A[\x20-\x7e]*\z/n.match?(value) }

        result[name.dup.force_encoding(Encoding::UTF_8)] = values.map { |value| value.dup.force_encoding("UTF-8") }
      end
    end

    def field_size(headers) = headers.sum { |name, values| values.sum { |value| name.bytesize + value.bytesize + 32 } }

    # RFC 9110 section 8.6: one decimal value; the repository allows 20 digits.
    def content_length?(values) = values.size == 1 && /\A[0-9]{1,20}\z/n.match?(values.first)

    def connect_timeout(values)
      value = values.size == 1 ? values.first : nil
      return :invalid unless value && /\A[0-9]{1,10}\z/n.match?(value) && value.to_i.positive?

      Rational(value.to_i, 1000)
    end

    # The exact duration, :expired for a zero amount (the repository's
    # widening), or :invalid.
    def grpc_timeout(values)
      value = values.size == 1 ? values.first : nil
      match = value && /\A([0-9]{1,8})([HMSmun])\z/n.match(value)
      return :invalid unless match
      return :expired if match[1].to_i.zero?

      match[1].to_i * UNITS.fetch(match[2])
    end

    # A parsed Float from a monotonic clock stubbed at zero may differ from
    # the exact duration by a few ulps; any of them matches.
    def float_near(exact, ulps: 4)
      nearest = exact.to_f
      below = [nearest]
      above = []
      ulps.times do
        below << below.last.prev_float
        above << (above.last || nearest).next_float
      end
      (below.reverse + above).uniq.map { |value| { "remaining" => value.to_s } }
    end

    # grpc-encoding: one token; "identity", or "gzip" when enabled, compared
    # exactly as grpc-go v1.85.0 does.
    def grpc_encoding(headers, enabled)
      values = headers["grpc-encoding"]
      return "identity" unless values
      return ["internal", "Invalid grpc-encoding"] unless values.size == 1 && TOKEN.match?(values.first)
      return "identity" if values.first == "identity"
      return "gzip" if values.first == "gzip" && enabled == "gzip"

      ["unimplemented", "Unsupported grpc-encoding"]
    end

    # RFC 9110 section 12.5.3: only an explicit zero weight refuses gzip.
    def accept_encoding(values)
      gzip = values.join(",").split(",").any? do |token|
        name, *parameters = token.split(";")
        name&.strip&.downcase == "gzip" &&
          parameters.none? { |parameter| /\Aq=0(?:\.0{0,3})?\z/in.match?(parameter.strip) }
      end
      gzip ? "gzip" : "identity"
    end

    # gRPC-Web Accept: at most 8 KiB summed over values, then at most 32 raw
    # comma-separated elements (an empty value is one element), then every
    # non-blank element must be a media range with at most one valid weight
    # (RFC 9110 section 12.5.1). The request's representation wins a tie, and
    # a zero weight is unacceptable.
    def representation(values, request) # rubocop:disable Metrics/CyclomaticComplexity, Metrics/PerceivedComplexity
      return if values.sum(&:bytesize) > ACCEPT_LIMIT
      return request if values.empty?

      elements = values.flat_map { |value| value.empty? ? [value] : value.split(",", -1) }
      return if elements.size > ACCEPT_ENTRIES

      entries = elements.reject { |element| element.strip.empty? }
      return request if entries.empty?

      ranges = entries.map { |entry| media_range(entry) }
      return if ranges.include?(nil)

      other = request == "text" ? "binary" : "text"
      scores = { request => quality(ranges, request), other => quality(ranges, other) }
      selected = scores[request] >= scores[other] ? request : other
      selected if scores[selected].positive?
    end

    def media_range(entry) # rubocop:disable Metrics/CyclomaticComplexity, Metrics/PerceivedComplexity
      token, *parameters = entry.strip.b.downcase.split(/\s*;\s*/n, -1)
      return unless token && %r{\A[!#$%&'*+.^_`|~0-9a-z-]+/[!#$%&'*+.^_`|~0-9a-z-]+\z}n.match?(token)
      return [token, 0] unless web_media(token) || %w[application/* */*].include?(token)

      weights = parameters.grep(/\Aq(?:=|\s|\z)/n)
      return if weights.size > 1
      return if weights.any? && !/\Aq=(?:0(?:\.[0-9]{0,3})?|1(?:\.0{0,3})?)\z/n.match?(weights.first)
      return ["", 0] unless parameters.size == weights.size

      [token, weights.empty? ? 1000 : (weights.first.delete_prefix("q=").to_r * 1000).round]
    end

    def quality(ranges, candidate)
      ranges.filter_map do |token, weight|
        specificity = { "application/*" => 1, "*/*" => 0 }[token]
        specificity = 2 if web_media(token) == candidate
        [specificity, weight] if specificity
      end.max&.last || 0
    end

    def web_media(value)
      case ci(value)
      when %r{\Aapplication/grpc-web(?:\+proto)?\z}n then "binary"
      when %r{\Aapplication/grpc-web-text(?:\+proto)?\z}n then "text"
      end
    end

    def connect_codec(value)
      case ci(value)
      when %r{\Aapplication/proto\z}n then "proto"
      when %r{\Aapplication/json(?:\s*;\s*charset=(?:utf-8|"utf-8"))?\z}n then "json"
      end
    end

    def stream_codec(value) = ci(value)&.then { |text| %r{\Aapplication/connect\+(?:proto|json)\z}n.match?(text) }
    def grpc_media?(value) = %r{\Aapplication/grpc(?:\+proto)?\z}n.match?(ci(value).to_s)
    def intent?(headers, prefix) = (headers["content-type"] || []).any? { |value| ci(value).start_with?(prefix) }

    def classify(headers, http_method)
      return "connect" if http_method == "GET"
      return "grpc_web" if intent?(headers, "application/grpc-web")

      intent?(headers, "application/grpc") ? "grpc" : "connect"
    end

    # Content-Encoding for Connect: absent or identity, or gzip when enabled
    # (the servers here enable only identity).
    def connect_encoding_error(values)
      return if values.nil? || (values.size == 1 && ci(values.first) == "identity")

      ["unimplemented", "Supported content encodings: identity"]
    end

    def version_error(values)
      return if values.nil? || single({ "v" => values }, "v") == "1"

      ["invalid_argument", "Unsupported Connect protocol version"]
    end

    # Outcomes of a server entry point. Each is {"status", "result",
    # "metadata", "reported"}: the HTTP status the host sends, "ok" or the
    # RPC [code, message] (nil for a bare rejection), the request metadata
    # the handler saw (nil when it was not invoked) and the on_error causes.
    def outcome(status, result = nil, metadata = nil)
      { "status" => status, "result" => result, "metadata" => metadata, "reported" => [] }
    end

    def failed(code, message, status: STATUS.fetch(code)) = outcome(status, [code, message])

    def entry(kase) # rubocop:disable Metrics/CyclomaticComplexity
      cfg = kase.config
      headers = normalize(host(cfg.fetch("headers")))
      case cfg.fetch("entry")
      when "connect_post" then connect_post(headers, kase.input)
      when "connect_get" then connect_get(headers)
      when "connect_other" then outcome(405)
      when "request_protocol" then { "protocol" => classify(headers, cfg.fetch("method")) }
      when "call_stream" then call_stream(headers)
      when "call_grpc" then call_grpc(headers)
      when "call_grpc_web", "web_call" then call_grpc_web(headers, kase)
      when "cors_preflight" then cors_preflight(headers, cfg)
      else cors_post(headers, cfg)
      end
    end

    def connect_post(headers, body) # rubocop:disable Metrics/CyclomaticComplexity, Metrics/PerceivedComplexity
      return outcome(415) unless connect_codec(single(headers, "content-type"))

      error = version_error(headers["connect-protocol-version"]) ||
              connect_encoding_error(headers["content-encoding"])
      return failed(*error) if error

      timeout = headers["connect-timeout-ms"]
      return failed("invalid_argument", "Invalid Connect timeout") if timeout && connect_timeout(timeout) == :invalid

      length = headers["content-length"]
      return failed("invalid_argument", "Invalid Content-Length") if length && !content_length?(length)
      return :undecidable if length && length.first.to_i != body.bytesize

      outcome(200, "ok", metadata(headers))
    end

    # The fixed query "encoding=proto&message=q" and no body: only the
    # Content-Length checks and the deferred timeout can reject it.
    def connect_get(headers)
      length = headers["content-length"]
      if length
        return failed("invalid_argument", "Invalid Content-Length") unless content_length?(length)
        return outcome(415) if length.first.to_i.positive?
      end
      timeout = headers["connect-timeout-ms"]
      return failed("invalid_argument", "Invalid Connect timeout") if timeout && connect_timeout(timeout) == :invalid

      outcome(200, "ok", metadata(headers))
    end

    # Connect streaming: codec, then the coding fields (connect-content-
    # encoding stands in for content-encoding), then the timeout; errors
    # after the 200 head travel in the end-stream message.
    def call_stream(headers)
      return outcome(415) unless stream_codec(single(headers, "content-type"))

      error = version_error(headers["connect-protocol-version"]) ||
              connect_encoding_error(headers["connect-content-encoding"])
      return outcome(200, error) if error

      timeout = headers["connect-timeout-ms"]
      if timeout && connect_timeout(timeout) == :invalid
        return outcome(200, ["invalid_argument", "Invalid Connect timeout"])
      end

      outcome(200, "ok", metadata(headers))
    end

    # gRPC counts every field, valid or not, against the field block before
    # anything else (grpc_server.rb), then the request coding, then the
    # timeout; a zero timeout expires the call before the handler.
    def call_grpc(headers)
      return outcome(415) unless grpc_media?(single(headers, "content-type"))
      if field_size(headers) > FIELD_LIMIT
        return outcome(200, ["resource_exhausted", "gRPC field block exceeds byte limit"])
      end

      coding = grpc_encoding(headers, "identity")
      return outcome(200, coding) if coding.is_a?(Array)

      timeout = headers["grpc-timeout"] && grpc_timeout(headers["grpc-timeout"])
      return outcome(200, ["internal", "Invalid grpc-timeout"]) if timeout == :invalid
      return outcome(200, ["deadline_exceeded", "Deadline exceeded"]) if timeout == :expired

      outcome(200, "ok", metadata(headers))
    end

    # gRPC-Web: the CORS decision, then negotiation (405, 415 and 406 bare),
    # then the field block, the codings and the timeout as for gRPC, then
    # the request body's Content-Length. Once the call context exists, an
    # expired deadline wins over any later error.
    def call_grpc_web(headers, kase) # rubocop:disable Metrics/CyclomaticComplexity, Metrics/PerceivedComplexity
      denied = cors_denied?(headers)
      return outcome(403) if denied

      request = web_media(single(headers, "content-type"))
      return outcome(415) unless request
      return outcome(406) unless representation(headers.fetch("accept", []), request)
      if field_size(headers) > FIELD_LIMIT
        return outcome(200, ["resource_exhausted", "gRPC field block exceeds byte limit"])
      end

      coding = grpc_encoding(headers, "identity")
      return outcome(200, coding) if coding.is_a?(Array)
      if connect_encoding_error(headers["content-encoding"])
        return outcome(200, ["unimplemented", "Web requires identity HTTP encoding"])
      end

      timeout = headers["grpc-timeout"] && grpc_timeout(headers["grpc-timeout"])
      return outcome(200, ["internal", "Invalid grpc-timeout"]) if timeout == :invalid
      return outcome(200, ["deadline_exceeded", "Deadline exceeded"]) if timeout == :expired

      length = headers["content-length"]
      return outcome(200, ["invalid_argument", "Invalid Content-Length"]) if length && !content_length?(length)

      if length && length.first.to_i != kase.input.bytesize
        return :undecidable if length.first.to_i > 4 * (5 + (4 * 1024 * 1024))

        return outcome(200, ["invalid_argument", "Truncated Web request"])
      end

      outcome(200, "ok", metadata(headers))
    end

    # A Web request from a disallowed origin is refused before negotiation.
    def cors_denied?(headers)
      intent?(headers, "application/grpc-web") && headers.key?("origin") && single(headers, "origin") != ORIGIN.b
    end

    # A preflight: the request-control fields within 8 KiB, at most 32
    # requested field names, each a token the policy allows, an allowed
    # origin and POST. Allowed: 204 with the vary and CORS fields, or the
    # supplied response decorated with them; otherwise 403 with only vary. A
    # request that is not a preflight returns the supplied response as is.
    def cors_preflight(headers, cfg) # rubocop:disable Metrics/CyclomaticComplexity, Metrics/PerceivedComplexity
      return supplied(cfg) unless headers.key?("origin") || headers.key?("access-control-request-method")

      controls = headers.select { |name, _| name == "origin" || name.start_with?("access-control-request-") }
      return response(403, { "vary" => PREFLIGHT_VARY }, "") if field_size(controls) > 8192

      requested = headers.fetch("access-control-request-headers", []).flat_map do |value|
        value.split(",", -1).map(&:strip)
      end
      permitted = requested.size <= 32 && requested.all? { |name| TOKEN.match?(name) } &&
                  single(headers, "origin") == ORIGIN.b && single(headers, "access-control-request-method") == "POST" &&
                  requested.all? { |name| cors_request_headers.include?(name.downcase) }
      return response(403, { "vary" => PREFLIGHT_VARY }, "") unless permitted

      fields = cors_fields(cfg).merge("access-control-allow-methods" => ["POST"],
                                      "access-control-allow-headers" => [cors_request_headers.join(", ")],
                                      "access-control-max-age" => [policy(cfg).fetch("max_age").to_s])
      cfg["supplied"] ? decorate(fields, PREFLIGHT_VARY) : response(204, { "vary" => PREFLIGHT_VARY }.merge(fields), "")
    end

    # A Web POST through the CORS evaluation: a disallowed origin is 403,
    # otherwise the supplied response (or nil) is decorated with vary and,
    # when the origin is allowed, the CORS fields. A request without Web
    # intent returns the supplied response as is.
    def cors_post(headers, cfg)
      return supplied(cfg) unless intent?(headers, "application/grpc-web")
      return response(403, { "vary" => %w[Origin Accept] }, "") if cors_denied?(headers)
      return unless cfg["supplied"]

      decorate(headers.key?("origin") ? cors_fields(cfg) : {}, %w[Origin Accept])
    end

    def policy(cfg) = cfg["policy"] || DEFAULT_POLICY
    def response(status, fields, body) = { "status" => status, "headers" => fields, "body" => body }
    def supplied(cfg) = cfg["supplied"] ? response(299, SUPPLIED_FIELDS, "app") : nil

    def cors_fields(cfg)
      exposed = %w[grpc-status grpc-message grpc-status-details-bin] + policy(cfg).fetch("expose")
      fields = { "access-control-allow-origin" => [ORIGIN], "access-control-expose-headers" => [exposed.join(", ")] }
      fields["access-control-allow-credentials"] = ["true"] if policy(cfg).fetch("credentials")
      fields
    end

    # The supplied response with lower-cased names, the CORS fields added and
    # each vary token appended unless already listed (RFC 9110 section 12.5.5).
    def decorate(fields, vary)
      decorated = SUPPLIED_FIELDS.to_h { |name, values| [name.downcase, values] }.merge(fields)
      tokens = decorated["vary"].flat_map { |value| value.split(",").map(&:strip) }
      vary.each { |name| tokens << name unless tokens.any? { |token| token.casecmp?(name) } }
      response(299, decorated.merge("vary" => tokens), "app")
    end

    def cors_request_headers = %w[content-type x-grpc-web x-user-agent grpc-timeout accept x-custom]
  end
end
