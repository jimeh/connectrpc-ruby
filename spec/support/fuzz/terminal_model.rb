# frozen_string_literal: true

module Fuzz
  # Model of terminals and end of input (D3 item 2). It sorts a response into
  # a valid OK completion, a valid remote failure or a malformed stream, from
  # the Connect end-stream message and gRPC status grammars, the envelope
  # model and the repository's documented order: frame checks, the terminal
  # parse, the response count, Connect's tail read, and transport finish last.
  # Outcomes hold the delivered messages, the result, the bytes consumed and
  # how the call's first recorded failure relates to the raised error.
  module TerminalModel # rubocop:disable Metrics/ModuleLength
    # https://connectrpc.com/docs/protocol/#error-codes; gRPC numbers them in
    # this order from 1 (https://grpc.github.io/grpc/core/md_doc_statuscodes.html).
    CODES = %w[canceled unknown invalid_argument deadline_exceeded not_found already_exists permission_denied
               resource_exhausted failed_precondition aborted out_of_range unimplemented internal unavailable
               data_loss unauthenticated].freeze
    # https://github.com/grpc/grpc/blob/v1.76.0/doc/http-grpc-status-mapping.md
    HTTP_CODES = { 400 => "internal", 401 => "unauthenticated", 403 => "permission_denied", 404 => "unimplemented",
                   429 => "unavailable", 502 => "unavailable", 503 => "unavailable", 504 => "unavailable" }.freeze
    UINT32_MAX = 4_294_967_295
    FINISH = ["unavailable", "Scripted transport finish failed"].freeze

    # Ends the modelled call with a result and the first-failure category.
    class Done < StandardError
      attr_reader :result, :failure

      def initialize(result, failure)
        super("model done")
        @result = result
        @failure = failure
      end
    end

    module_function

    def local(code, message, failure = "public")
      raise ArgumentError, "model message outside the fixed set: #{message}" unless LOCAL_MESSAGES.include?(message)

      raise Done.new([code, message], failure)
    end

    # The Connect end-stream message: a JSON object whose optional "error"
    # holds a string code and message; unknown codes read as "unknown".
    # Returns :malformed, [:ok] or [:error, code, message]. Error details are
    # rank 7's model, so a terminal that carries any is undecidable here.
    def connect_terminal(bytes) # rubocop:disable Metrics/CyclomaticComplexity, Metrics/PerceivedComplexity
      object = JSON.parse(bytes, max_nesting: 64)
      return :malformed unless object.is_a?(Hash)
      return :malformed if object.key?("metadata") && !object["metadata"].is_a?(Hash)

      error = object["error"]
      return [:ok] if error.nil?
      return :malformed unless error.is_a?(Hash) && text?(error["code"]) && text?(error["message"])

      details = error["details"]
      return :malformed unless details.nil? || details.is_a?(Array)
      raise EnvelopeModel::Undecidable unless details.nil? || details.empty?

      [:error, CODES.include?(error["code"]) ? error["code"] : "unknown", error["message"] || ""]
    rescue EnvelopeModel::Undecidable
      raise
    rescue StandardError
      :malformed
    end

    def text?(value) = value.nil? || (value.is_a?(String) && value.valid_encoding?)

    # grpc-status is 1*DIGIT within uint32 (PROTOCOL-HTTP2.md).
    def status_number(value)
      return unless /\A[0-9]+\z/.match?(value)

      number = value.to_i
      number if number <= UINT32_MAX
    end

    # Percent-decoding of grpc-message. PROTOCOL-HTTP2.md (grpc v1.76.0,
    # "Responses") says a decoder must not error or drop the message on an
    # invalid value, so a malformed escape stays as written and invalid UTF-8
    # becomes U+FFFD.
    def decode_message(value)
      value.b.gsub(/%([0-9a-fA-F]{2})/n) { [Regexp.last_match(1).to_i(16)].pack("C") }
           .force_encoding(Encoding::UTF_8).scrub
    end

    # The final status from its field block, in the documented order: block
    # size, grpc-status cardinality, a missing status (HTTP fallback),
    # grpc-message cardinality, status details, then code and message. The
    # HTTP status decides only the missing-status fallback: a non-200 head
    # whose trailers carry a status takes that status, as grpc-go v1.85.0 does
    # for a gRPC content type (internal/transport/http2_client.go) and as
    # spec/grpc_spec.rb pins; connect-go v1.21.1 rejects non-200 instead.
    def grpc_status(fields, cfg, http_status) # rubocop:disable Metrics/CyclomaticComplexity, Metrics/PerceivedComplexity
      size = fields.sum { |name, values| values.sum { |value| name.bytesize + value.bytesize + 32 } }
      local("resource_exhausted", "gRPC field block exceeds byte limit") if size > cfg["grpc_status_wire_limit"]
      statuses = fields["grpc-status"]
      local("internal", "Duplicate grpc-status") if statuses && statuses.size != 1
      return [:error, HTTP_CODES.fetch(http_status, "unknown"), "Missing grpc-status"] unless statuses

      messages = fields["grpc-message"] || []
      local("internal", "Duplicate grpc-message") if messages.size > 1
      number = status_number(statuses.first)
      rich = rich_message(fields["grpc-status-details-bin"], number, cfg) if fields.key?("grpc-status-details-bin")
      return [:ok] if number&.zero?

      [:error, (number && CODES[number - 1]) || "unknown", rich || decode_message(messages.first || "")]
    end

    # The generator records what each details value holds in cfg["details"].
    def rich_message(values, number, cfg) # rubocop:disable Metrics/CyclomaticComplexity
      local("internal", "Invalid gRPC status details") unless number&.positive? && values.size == 1
      details = cfg.fetch("details")
      local("internal", "Invalid gRPC status details", "cause:status") if details["kind"] == "garbage"
      local("resource_exhausted", "Message exceeds byte limit") if details["size"] > cfg["grpc_status_limit"]
      unless details["kind"] == "rich" && details["code"] == number
        local("internal", "Invalid gRPC status details", "cause:status")
      end
      details["message"]
    end

    def framing(cfg, variant, encoding, request: false)
      { "variant" => variant, "request" => request, "encoding" => encoding, "eof" => cfg["eof"],
        "wire_limit" => cfg.fetch(request ? "request_wire_limit" : "response_wire_limit"),
        "limit" => cfg.fetch(request ? "request_limit" : "response_limit"),
        "terminal_wire_limit" => cfg.fetch("terminal_wire_limit", 65_536),
        "terminal_limit" => cfg.fetch("terminal_limit", 65_536) }
    end

    def single?(cfg) = %w[unary client_stream].include?(cfg["kind"])

    # Runs a modelled call and builds its outcome; an envelope error ends it
    # with that error, and an ambiguous gzip payload yields both outcomes.
    def outcome(model, messages, single)
      result, failure = begin
        yield
      rescue Done => e
        [e.result, e.failure]
      rescue EnvelopeModel::Stop => e
        return envelope_end(model, messages, single, e.result)
      end
      delivered = single && result != "ok" ? [] : messages
      { "messages" => delivered, "result" => result, "consumed" => model.consumed, "first_failure" => failure }
    rescue EnvelopeModel::Undecidable
      :undecidable
    end

    def envelope_end(model, messages, single, result)
      delivered = single ? [] : messages
      outcomes = (result.is_a?(Hash) ? result["any"] : [result]).map do |error|
        failure = error.last == "Malformed compressed envelope" ? "cause:gzip" : "public"
        { "messages" => delivered, "result" => error, "consumed" => model.consumed, "first_failure" => failure }
      end
      outcomes.size == 1 ? outcomes.first : { "any" => outcomes }
    end

    def connect_client(kase)
      cfg = kase.config
      model = EnvelopeModel.new(kase.input, chunks: kase.chunks, config: framing(cfg, "connect", cfg["encoding"]))
      messages = []
      outcome(model, messages, single?(cfg)) do
        while (frame = model.next_frame)
          break if frame[0].anybits?(2)

          local("unimplemented", "Expected exactly one response") if single?(cfg) && messages.size == 1
          messages << frame[1]
        end
        local("internal", "Missing streaming terminal") unless frame
        connect_completion(model, cfg, [frame[1]].pack("H*"), messages)
      end
    end

    def connect_completion(model, cfg, bytes, messages) # rubocop:disable Metrics/CyclomaticComplexity
      terminal = connect_terminal(bytes)
      local("internal", "Malformed streaming terminal", "cause:terminal") if terminal == :malformed
      local("unimplemented", "Expected exactly one response") if terminal == [:ok] && single?(cfg) && messages.size != 1
      local("internal", "Body bytes after streaming terminal") if model.tail(1).positive?
      local(*FINISH) if cfg["finish"] == "fail"
      terminal == [:ok] ? ["ok", nil] : [terminal.drop(1), "public"]
    end

    def grpc_client(kase)
      cfg = kase.config
      head = cfg["head"]
      encoding = head["fields"]["grpc-encoding"] == ["gzip"] ? "gzip" : "identity"
      model = EnvelopeModel.new(kase.input, chunks: kase.chunks, config: framing(cfg, "grpc", encoding))
      messages = []
      outcome(model, messages, single?(cfg)) do
        grpc_head(head)
        received = 0
        while (frame = model.next_frame(skip: single?(cfg) && received >= 1))
          received += 1
          messages << frame[1] unless single?(cfg) && received > 1
        end
        grpc_completion(cfg, head, received)
      end
    end

    def grpc_head(head)
      fields = head["fields"]
      return if head["end_stream"] || !fields.key?("grpc-status")

      local("internal", "Duplicate grpc-status") unless fields["grpc-status"].size == 1
      local("unknown", "Malformed initial grpc-status") unless status_number(fields["grpc-status"].first)
    end

    def grpc_completion(cfg, head, received) # rubocop:disable Metrics/CyclomaticComplexity, Metrics/PerceivedComplexity
      fields = head["end_stream"] ? head["fields"] : cfg["trailers"] || {}
      status = grpc_status(fields, cfg, cfg.fetch("http_status"))
      local("unimplemented", "Expected exactly one response") if status == [:ok] && single?(cfg) && received != 1
      local(*FINISH) if cfg["finish"] == "fail"
      local("internal", "Missing final gRPC HEADERS") unless head["end_stream"] || cfg["trailers"]
      status == [:ok] ? ["ok", nil] : [status.drop(1), "public"]
    end

    # Server single-request methods: one data envelope, then a clean end of
    # input. Connect and gRPC reject a surplus envelope from its prefix; the
    # Web server reads one more byte.
    def server(kase)
      cfg = kase.config
      variant = cfg["protocol"]
      settings = framing(cfg, variant, "identity", request: true)
      settings["encoded_limit"] = 5 + cfg["request_wire_limit"] if variant == "web"
      model = EnvelopeModel.new(kase.input, chunks: kase.chunks, config: settings)
      request = nil
      result = outcome(model, [], true) do
        frame = model.next_frame
        local("unimplemented", "Expected exactly one request") unless frame
        surplus = variant == "web" ? model.tail(1).positive? : model.surplus?
        local("unimplemented", "Expected exactly one request") if surplus
        request = frame[1]
        ["ok", nil]
      end
      server_outcome(result, request)
    end

    def server_outcome(result, request)
      return result if result == :undecidable
      return { "any" => result["any"].map { |option| server_outcome(option, request) } } if result.key?("any")

      { "request" => request, "result" => result["result"], "consumed" => result["consumed"], "reported" => [] }
    end
  end
end
