# frozen_string_literal: true

module Fuzz
  # Model of Connect JSON error objects (D3 item 7): the streaming end-stream
  # message and the unary error body. Shapes follow the Connect protocol
  # (https://connectrpc.com/docs/protocol/#error-end-stream) widened to what
  # connect-go v1.21.1's connectWireError and connectWireDetail tolerate: a
  # null code, message, details or detail value, and a type URL whose name
  # follows its last slash. The repository is deliberately stricter on detail
  # types (a protobuf full name) and reads detail values as standard base64,
  # padded or not. Metadata keeps each well-formed field, a list of printable
  # ASCII strings under a valid name, and omits any other field, as
  # docs/streaming.md documents. connect-go decodes it as http.Header instead:
  # a string or object value fails the whole terminal, and null yields no
  # values. The JSON grammar itself
  # is the installed json gem's (an upstream parser), at nesting 64 for
  # terminals and the gem's default 100 for error bodies; duplicate keys
  # follow its default (json 3.0 rejects them, json 2.x keeps the last).
  module JSONModel
    STD_ALPHABET = [*"A".."Z", *"a".."z", *"0".."9", "+", "/"].join.b.freeze
    QUALIFIED_NAME = /\A[A-Za-z_][A-Za-z_0-9]*(?:\.[A-Za-z_][A-Za-z_0-9]*)*\z/
    MALFORMED = ["internal", "Malformed streaming terminal", []].freeze
    # The fixed response headers error-body cases carry, and what they give.
    HEADERS = { "x-head" => ["h"], "trailer-x-tail" => ["t"] }.freeze
    METADATA = { "x-head" => ["h"] }.freeze
    TRAILERS = { "x-tail" => ["t"] }.freeze

    module_function

    def parse(bytes, nesting)
      JSON.parse(bytes, max_nesting: nesting)
    rescue StandardError
      :malformed
    end

    def text?(value) = value.nil? || (value.is_a?(String) && value.valid_encoding?)

    # [code, message, [[type, hex value]]] or :malformed; an unknown or
    # absent code reads as fallback.
    def wire_error(object, fallback) # rubocop:disable Metrics/CyclomaticComplexity
      return :malformed unless object.is_a?(Hash) && text?(object["code"]) && text?(object["message"])

      details = object["details"].nil? ? [] : details(object["details"])
      return :malformed if details == :malformed

      code = TerminalModel::CODES.include?(object["code"]) ? object["code"] : fallback
      [code, object["message"] || "", details]
    end

    def details(list) # rubocop:disable Metrics/CyclomaticComplexity, Metrics/PerceivedComplexity
      return :malformed unless list.is_a?(Array)

      list.each_with_object([]) do |detail, result|
        return :malformed unless detail.is_a?(Hash) && detail["type"].is_a?(String) && detail["type"].valid_encoding?

        name = detail["type"].sub(%r{\A.*/}m, "")
        value = detail["value"].nil? ? "".b : binary(detail["value"])
        return :malformed unless QUALIFIED_NAME.match?(name) && value

        result << [name, value.unpack1("H*")]
      end
    end

    # Standard base64 (RFC 4648 section 4), padding optional but complete
    # when present, canonical only; nil otherwise.
    def binary(value) # rubocop:disable Metrics/CyclomaticComplexity
      return unless value.is_a?(String) && %r{\A[A-Za-z0-9+/]*={0,2}\z}n.match?(value.b)

      digits = value.sub(/=+\z/, "")
      return if digits.bytesize % 4 == 1 || (digits.bytesize != value.bytesize && value.bytesize % 4 != 0)

      bits = digits.each_char.sum("") { |char| format("%06b", STD_ALPHABET.index(char)) }
      used = bits.bytesize / 8 * 8
      [bits.byteslice(0, used)].pack("B*") if bits.byteslice(used..).delete("0").empty?
    end

    def metadata(object) # rubocop:disable Metrics/CyclomaticComplexity, Metrics/PerceivedComplexity
      object.each_with_object({}) do |(key, entries), result|
        next unless key.valid_encoding? && /\A[0-9A-Za-z_.-]+\z/.match?(key)

        name = key.downcase
        next if reserved?(name)

        next unless entries.is_a?(Array)
        next unless entries.all? { |value| value.is_a?(String) && /\A[\x20-\x7e]*\z/n.match?(value.b) }

        result[name] = entries
      end
    end

    def reserved?(name) = HeaderModel::RESERVED.include?(name) || name.start_with?(*HeaderModel::RESERVED_PREFIXES)

    # Streaming.parse_terminal: a JSON object with an optional metadata
    # object and an optional error. Anything else is internal "Malformed
    # streaming terminal" with its cause reported once.
    def terminal(bytes)
      object = parse(bytes, 64)
      return malformed unless object.is_a?(Hash)

      trailers = object.fetch("metadata", {})
      return malformed unless trailers.is_a?(Hash)

      result = object["error"].nil? ? "ok" : wire_error(object["error"], "unknown")
      return malformed if result == :malformed

      { "result" => result, "metadata" => metadata(trailers), "reported" => 0 }
    end

    def malformed = { "result" => MALFORMED, "metadata" => nil, "reported" => 1 }

    # Protocol.parse_error: a JSON content type with a valid error object
    # gives the peer's error; anything else the HTTP fallback.
    def error_body(kase)
      cfg = kase.config
      status = cfg.fetch("status")
      fallback = TerminalModel::HTTP_CODES.fetch(status, "unknown")
      result = HeaderModel.connect_codec(cfg.fetch("content_type")) == "json" ? body(kase.input, fallback) : nil
      { "result" => result || [fallback, "HTTP #{status}", []], "metadata" => METADATA, "trailers" => TRAILERS }
    end

    def body(bytes, fallback)
      object = parse(bytes, 100)
      return if object == :malformed

      wire = wire_error(object, fallback)
      wire unless wire == :malformed
    end
  end
end
