# frozen_string_literal: true

module ConnectRPC
  module Async
    module Internal
      # The HTTP/2 engine's observation points, for local measurement such as
      # the load soak. Nothing in the gem implements them or reads their
      # result, and no RPC, retirement or instrumentation path depends on them.
      #
      # An observer includes this module and is assigned to
      # `Internal.engine_observer` before any connection is built. A connection
      # keeps the observer it was built with; without one, each point costs a
      # nil check. No point is on the path of a DATA frame. Every call runs on
      # the fiber that reached the point, the reader's included, so an
      # observer must neither yield nor raise.
      #
      # A `stream` or `connection` argument is the engine's own object. Use
      # only what every engine has to offer: a connection's `resource` and
      # `open_stream_count`, and a stream's `id`, `connection`, `closed?`,
      # `response_headers?` (client) and `end_stream_sent?` (server).
      module EngineObserver
        # A client is about to write `request`'s head on `stream`.
        def request_started(_stream, _request) = nil

        # A client read response HEADERS, interim ones included, before
        # applying them. `during_head` says whether the stream's own request
        # head is still being written.
        def response_head_received(_stream, _during_head) = nil

        # The peer's RST_STREAM with `code`, before it is applied. `stream` is
        # nil when the connection no longer has it.
        def reset_received(_connection, _stream, _code, _during_head) = nil

        # The server's GOAWAY naming `last_stream_id`, before it is applied.
        # `head` is the stream whose request head is being written, if any.
        def goaway_received(_connection, _last_stream_id, _head) = nil

        # The GOAWAY being applied refused `head` while its request head was
        # being written, and the connection now waits for that write.
        def refused_head_draining(_head) = nil

        # A client stream is about to close, with `error` or nil.
        def stream_closed(_stream, _error) = nil

        # A request or response body is about to wait for flow-control credit.
        def credit_wait(_stream) = nil
      end

      class << self
        # An EngineObserver for connections built from now on, or nil.
        attr_accessor :engine_observer
      end
    end
  end
end
