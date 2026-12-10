# frozen_string_literal: true

module Fuzz
  # Every public message the envelope and terminal targets generate locally
  # (D4). A local error whose message is not listed here, such as one that
  # interpolates peer bytes, fails its property whatever the model expects.
  LOCAL_MESSAGES = [
    "Invalid envelope flags", "Invalid gRPC envelope flags", "Invalid Web envelope flags",
    "Request terminal is forbidden", "Envelope after terminal", "Unnegotiated compression",
    "Envelope exceeds wire byte limit", "Truncated envelope", "Input exceeded requested fragment",
    "Empty compressed envelope", "Malformed compressed envelope", "Message exceeds byte limit",
    "Encoded request exceeds byte limit", "Missing streaming terminal", "Malformed streaming terminal",
    "Expected exactly one response", "Body bytes after streaming terminal", "Expected exactly one request",
    "Duplicate grpc-status", "Duplicate grpc-message", "Missing grpc-status", "Invalid gRPC status details",
    "gRPC field block exceeds byte limit", "Malformed initial grpc-status", "Missing final gRPC HEADERS",
    "Scripted transport finish failed"
  ].freeze

  module_function

  def check_local_message!(message)
    return if LOCAL_MESSAGES.include?(message)

    raise Failure.new("unsafe-message", "local error message is outside the fixed set: #{message.inspect}")
  end
end
