# frozen_string_literal: true

module ConnectRPC
  module Hyper
    module Native
      # Raised by the extension. `kind` classifies the failure; `reset_code` is
      # the HTTP/2 error code, if any, of a stream reset or connection error,
      # the peer's or h2's own, and `remote` whether the peer sent it; `errno`
      # is the OS error, if any. `status` is the final response head's HTTP
      # status when the response's body failed. Messages never carry paths or
      # key material.
      class Failure < StandardError
        attr_reader :kind, :reset_code, :errno, :status, :remote

        def initialize(message, kind, reset_code, errno, status = nil, remote = nil) # rubocop:disable Metrics/ParameterLists
          super(message)
          @kind = kind
          @reset_code = reset_code
          @errno = errno
          @status = status
          @remote = remote
        end
      end
    end

    # Fixed, non-secret phrases naming what failed (core's transport phrases).
    # Local failures keep the native failure as their cause.
    module Errors
      CLOSED = "HTTP transport admission is closed"
      PHRASES = {
        dns: "name resolution failed", refused: "connection refused", unreachable: "host unreachable",
        connect: "connection failed", connect_timeout: "timed out", timeout: "timed out",
        tls_verify: "TLS verification failed", tls: "TLS error", closed: "connection closed",
        goaway: "connection closed", shutdown: "connection closed", protocol: "malformed response",
        alpn: "ALPN negotiation failed", reset: "stream reset", ended: "stream closed",
        # Core NetHTTP's proxy phrases. Proxy reply bytes never reach them.
        proxy_auth: "proxy authentication failed", proxy_refused: "proxy tunnel refused",
        proxy_failed: "proxy tunnel failed", proxy_timeout: "proxy tunnel timed out",
        proxy_scheme: "unsupported proxy scheme", proxy_address: "invalid proxy address",
        proxy_cgi: "proxy refused in CGI environment"
      }.freeze
      # The Async transport's mapping of server RST_STREAM codes for gRPC;
      # any other code is internal.
      GRPC_RESET = Hash.new(:internal).merge!(3 => :resource_exhausted, 7 => :unavailable, 8 => :canceled,
                                              11 => :resource_exhausted, 12 => :permission_denied).freeze
      # connect-go 1.21.1's mapping of server RST_STREAM codes for Connect
      # (wrapIfRSTError). REFUSED_STREAM keeps the transport's own `stream
      # reset`, as any code absent here does before the final response head.
      CONNECT_RESET = { 0 => :internal, 1 => :internal, 2 => :internal, 3 => :internal, 4 => :internal, 6 => :internal,
                        7 => nil, 8 => :canceled, 9 => :internal, 10 => :internal, 11 => :resource_exhausted,
                        12 => :permission_denied }.freeze

      # A proxy the call must not use, raised before any socket opens.
      def self.proxy(kind) = Native::Failure.new(PHRASES.fetch(kind), kind, nil, nil)

      def self.transport(kind)
        reason = PHRASES[kind]
        Error.new(:unavailable, reason ? "HTTP transport failed: #{reason}" : "HTTP transport failed")
      end

      # Maps a native failure; deadline and cancellation are the caller's
      # arbiter's to raise first.
      def self.translate(failure, grpc:, unary: false)
        case failure.kind
        when :admission then raise Error.new(:unavailable, CLOSED), cause: nil
        when :response_limit then raise Error.new(:resource_exhausted, "Response exceeds byte limit"), cause: nil
        when :field_limit then raise Error.new(:resource_exhausted, "gRPC field block exceeds byte limit"), cause: nil
        when :reset
          error = grpc ? reset(GRPC_RESET[failure.reset_code]) : connect_reset(failure, unary: unary)
          raise error, cause: failure if error
        end
        raise transport(failure.kind), cause: failure
      end

      # A reset before the response's end, or nil when the transport's own error
      # stands. A reset h2 made itself, as for a malformed response, is no
      # server's code, except that NO_ERROR always means the response was cut
      # short.
      def self.connect_reset(failure, unary:)
        return server_reset(failure.reset_code, failure.status, unary ? :unknown : :internal) if failure.remote

        reset(:internal) if failure.reset_code.zero?
      end

      # `status` is the final response head's, nil before it, and outranks the
      # reset unless it is 200; `absent` is the code after that head for a reset
      # not in CONNECT_RESET.
      def self.server_reset(reset_code, status, absent)
        return Error.new(Error::HTTP_FALLBACK.fetch(status, "unknown"), "HTTP #{status}") if status && status != 200

        code = CONNECT_RESET.fetch(reset_code) { absent if status }
        reset(code) if code
      end

      def self.reset(code) = Error.new(code, "HTTP/2 stream reset")
      private_class_method :connect_reset, :server_reset, :reset

      # Runs one native operation for a request: cancellation and deadline
      # first, then lifecycle failure recording (a per-wait timeout included,
      # as the Async transport records it), then the fixed phrase. A write's
      # timeout keeps the native failure as its cause, so a call that forgives
      # the write also drops the failure recorded here.
      def self.native(request, grpc:, unary: false, write: false)
        yield
      rescue Native::Failure => e
        request.cancellation ? request.cancellation.check! : request.deadline&.check!
        request.lifecycle&.record_failure(e)
        if e.kind == :timeout
          raise Error.new(:unavailable, "HTTP transport failed: timed out"), cause: (e if write)
        end

        translate(e, grpc: grpc, unary: unary)
      end
    end
  end
end
