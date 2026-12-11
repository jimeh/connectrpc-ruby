# frozen_string_literal: true

module ConnectRPC
  module Streaming
    def self.parse_terminal(bytes, metadata: Metadata.new, on_error: nil)
      object = JSON.parse(bytes, max_nesting: 64)
      raise ArgumentError unless object.is_a?(Hash)

      trailers = terminal_metadata(object)
      [terminal_error(object["error"], metadata, trailers), trailers]
    rescue JSON::ParserError, ArgumentError, TypeError, EncodingError => e
      on_error&.call(e)
      raise Error.new(:internal, "Malformed streaming terminal"), cause: nil
    end

    def self.terminal_metadata(object)
      empty = {} #: headers
      trailers = object.fetch("metadata", empty)
      raise ArgumentError unless trailers.is_a?(Hash)

      # A field whose value is not a list is invalid and omitted; Metadata#[]=
      # would otherwise wrap a lone string, null or object as a value list.
      Protocol.metadata(trailers.select { |_, entries| entries.is_a?(Array) }).freeze
    end

    def self.terminal_error(error, metadata, trailers)
      return if error.nil?

      wire = Protocol.wire_error_fields(error, fallback: "unknown")
      Error.new(wire.fetch(:code), wire.fetch(:message), details: wire.fetch(:details), metadata: metadata,
                                                         trailers: trailers)
    end

    def self.terminal_bytes(error, trailers, wire_limit:, limit:)
      # @type var object: Hash[String, headers | Hash[String, String | Array[Hash[String, String]]]]
      object = { "metadata" => trailers.to_h }
      object["error"] = error.to_h if error
      bytes = JSON.generate(object, max_nesting: 64)
      return [bytes, error] if bytes.bytesize <= wire_limit && bytes.bytesize <= limit

      minimal_terminal(wire_limit, limit)
    end

    def self.minimal_terminal(wire_limit, limit)
      replacement = Error.new(:resource_exhausted, "Terminal exceeds byte limit")
      bytes = JSON.generate({ "error" => { "code" => replacement.code } })
      raise replacement if bytes.bytesize > wire_limit || bytes.bytesize > limit

      [bytes, replacement]
    end
  end
end
