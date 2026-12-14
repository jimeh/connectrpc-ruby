# frozen_string_literal: true

module Bench
  # The call checker every Ruby side in a group runs (docs/plans/benchmarks.md,
  # D2). Each method returns nil on success or a failure description. Real
  # Ruby clients enforce the protocol's success rule themselves and raise
  # ConnectRPC::Error, which #classify maps; stub sides, which see raw
  # responses, apply #wire. Encodings a real Ruby client cannot see are
  # checked from the Go server's ledger by the supervisor.
  module Check
    # The Async transports' admission rejection message
    # (gems/connectrpc-async/lib/connectrpc/async/threaded_transport.rb and
    # connection_manager.rb); any other unavailable error is reported apart.
    ADMISSION_FULL = "HTTP/2 transport admission is full"
    # Every scenario in phase 1 sends and accepts identity only (D1).
    ENCODINGS = { "send" => "identity", "accept" => ["identity"] }.freeze

    module_function

    # Contract R8: a Ruby client's configured encodings (its adapter's
    # #encodings) must be the scenario's identity; the server's ledger
    # checks what crossed the wire.
    def encodings(configured)
      return if configured == ENCODINGS

      "the client is configured with #{configured.inspect}, the scenario expects #{ENCODINGS.inspect}"
    end

    def payload(pattern, call_id, message, got, expected = nil)
      return "response carried no payload" unless got.is_a?(String)

      pattern.check(call_id, message, got, expected)
    end

    def stream(pattern, call_id, expected_count, messages)
      return "stream carried #{messages.size} messages, expected #{expected_count}" if messages.size != expected_count

      messages.each_with_index do |message, index|
        failure = pattern.check(call_id, index, message)
        return "message #{index}: #{failure}" if failure
      end
      nil
    end

    # D2's success rule for one response as it crossed the wire: HTTP 200 for
    # Connect unary, an end-of-stream message without an error for Connect
    # streams, grpc-status 0 in the HTTP trailers for native gRPC (`trailer`)
    # and in the body's final trailer frame for gRPC-Web, plus the scenario's
    # encoding.
    def wire(protocol:, http_status:, encoding: "identity", expected_encoding: "identity", trailer: nil,
             end_stream: nil)
      return "HTTP status #{http_status}, expected 200" unless http_status == 200
      unless (encoding || "identity") == expected_encoding
        return "response encoding #{encoding}, scenario expects #{expected_encoding}"
      end

      case protocol
      when "connect" then nil
      when "connect_stream" then end_stream == "ok" ? nil : "stream ended without a successful end-of-stream message"
      when "grpc", "grpc_web"
        return "missing grpc-status trailer" if trailer.nil?

        trailer == "0" ? nil : "grpc-status #{trailer}, expected 0"
      else "unknown protocol #{protocol}"
      end
    end

    # Maps a call's exception to its outcome: [:rejected, :timed_out,
    # :unavailable or :failed, description]. ConnectRPC::Error#code is a
    # String ("deadline_exceeded"); a Symbol is accepted too.
    def classify(error)
      code = error.respond_to?(:code) ? error.code&.to_s : nil
      message = error.message.to_s
      case code
      when "deadline_exceeded" then [:timed_out, message]
      when "unavailable" then [message == ADMISSION_FULL ? :rejected : :unavailable, message]
      else [:failed, "#{error.class}#{" (#{code})" if code}: #{message}"]
      end
    end
  end
end
