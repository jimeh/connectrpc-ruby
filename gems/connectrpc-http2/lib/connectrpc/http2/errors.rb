# frozen_string_literal: true

module ConnectRPC
  module HTTP2
    # Every error this gem raises or records, except ArgumentError for an
    # argument that is never valid.
    class Error < StandardError; end

    # An error with an HTTP/2 error code (see ErrorCode).
    class CodedError < Error
      # The code sent to or received from the peer. nil when the transport
      # ended the connection without one.
      attr_reader :code

      def initialize(message, code: nil, remote: false)
        super(message)
        @code = code
        @remote = remote
      end

      # Whether the peer decided the error, rather than this side.
      def remote? = @remote
    end
    private_constant :CodedError

    # The connection failed, or its transport was lost.
    class ConnectionError < CodedError; end

    # One stream was reset or refused. The connection is not affected.
    class StreamError < CodedError; end

    # The peer's content ended short of its content-length. The stream was
    # not reset, as in Go, so a response can still follow. Content past the
    # length is a StreamError instead.
    class ContentLengthError < Error
      # The content-length, and the bytes of content that arrived.
      attr_reader :declared, :received

      def initialize(declared:, received:)
        super("Content ended after #{received} bytes, short of its content-length of #{declared}")
        @declared = declared
        @received = received
      end
    end

    # The connection cannot take this new stream, now or ever. Nothing was sent.
    class UnavailableError < Error; end

    # The state of the stream does not allow the call. Nothing changed.
    class StateError < Error; end

    # A wait reached its deadline.
    class TimeoutError < Error; end
  end
end
