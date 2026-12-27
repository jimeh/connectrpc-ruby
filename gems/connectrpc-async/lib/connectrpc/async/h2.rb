# frozen_string_literal: true

module ConnectRPC
  module Async
    module Internal
      # Selects the HTTP/2 engine of each role, and names the seam between an
      # engine and the host above it: ServerSession, ServerUpkeep, Resource,
      # KeepaliveMonitor, Application, Ingress and Falcon's RackGuard.
      #
      # What the host calls on a server connection, in order:
      #
      # - `H2.server(io, **)` builds it. The keywords are its whole
      #   configuration: `resource:`, `admission:` (the ServerSession),
      #   `stream_limit:`, `max_header_list_size:`, `windows:` (`stream:`,
      #   `connection:` and `limit:`, the ceiling of growth or nil), `clock:`,
      #   `control_timeout:` and `write_timeout:` (nil for none).
      # - `setup` exchanges prefaces and the first SETTINGS.
      # - `start_control(parent)` starts the tasks that write control frames.
      #   Frames may be queued before it. `start_reading` starts the reader.
      # - `each { |request| response or REFUSAL }` is the dispatch loop. REFUSAL
      #   resets the stream with REFUSED_STREAM, or CANCEL on the owned engine.
      #   HEADERS-time admission refuses first, so only a retiring connection or
      #   session answers with it.
      # - `goaway_notice(debug)`, `queue_ping(payload)` and
      #   `goaway(debug, code:)` queue a frame without yielding. Each returns a
      #   handle whose `wait` is true once that frame is written, or false if it
      #   was dropped. `goaway` freezes the cutoff, above which streams are
      #   refused, the first time. A connection ends after any other `code`.
      #
      # What it calls on a connection of either role: `send_ping(payload)`,
      # which returns once the PING is written or raises; `engine`, `resource`
      # and `retiring?`; and, to retire it, `open_streams?`, `busy?`,
      # `cancel_processing`, `output_tasks`, `writer_tasks`, `reader_task`,
      # `defer_close=`, `goaway_received?`, `await_reset`, `final_goaway`,
      # `close!`, `finish_close(error)` and `read_budget`. `await_reset` returns
      # once no reset of a server's own waits to be written, or never will be.
      # `open_stream_count` is for observers and probes, which need the number:
      # the host only asks whether any stream is open, and asks often.
      #
      # What it uses of a server request: `stream`, which only an HTTP/2 request
      # has, and `interim_response`. Of that stream, a ServerStream:
      # `connection`, `closed?`, `declared_length`, `exchange=`, `bound_input`,
      # `bound_output`, `processing_cancellation`, `detach_cancellation`,
      # `dispatch_finished?`, `reclaim_input`, `finish_input`,
      # `input_stalled`, `fail_response(error)`, and for the whole body's deadline:
      #
      # - `input_pending?`: whether the open stream has a request body whose
      #   END_STREAM has not arrived and that the application has not closed.
      #   A peer's reset ends that before any listener hears of it.
      # - `expire_input`: does nothing unless `input_pending?`. Otherwise it
      #   fails the body with RequestBodyTimeout, for a blocked read and every
      #   later one, and then resets the stream with CANCEL.
      #
      # `fail_response(error)` ends a response whose processing failed after its
      # head was published. It never yields and does nothing on a stream that has
      # ended or that its peer reset. Otherwise it makes `error` the exchange's
      # failure, and then resets the stream with `H2.failure_code` at once, also
      # while its output waits for credit. No other reset follows that one.
      #
      # What an engine calls back:
      #
      # - Resource: `track` for each dispatch worker and `maintain` for its own
      #   tasks; `stream_opened`, `changed`, `frame_read` (before the frame is
      #   applied) and `ping_acknowledged`; `reader_ended!` once the reader reads
      #   no more; `abort` when a write or the reader fails, unless
      #   `outlives_peer?` or `peer_departed?` leaves the end to a drain, when a
      #   failed reader calls `peer_departed!` instead; and the state it reads,
      #   such as `finished?`, `finishing?` and `retirement_error`.
      # - ServerUpkeep: `stream_written` before a HEADERS or DATA frame is
      #   encoded, and `answers_pings?`. For a PING, in this order:
      #   `ping_violation?`, which never yields, queueing the ACK, then
      #   `violate` if it was one. `violate` may yield, so an engine whose
      #   observers must not yield calls it from a task of its own.
      # - ServerSession: `reserve_admission(stream)`, which never yields,
      #   `refuse_admission(request, written)`, which may, and
      #   `complete_admission(stream)` as a dispatch worker ends. `written` is
      #   the refusal's handle, whose `value` is also what `wait` returned, or
      #   nil until then.
      module H2
        # Development tooling; see docs/development.md.
        VARIABLE = "CONNECTRPC_ASYNC_H2_ENGINE"
        # Each role's engine, by the requested name. A name that no role has an
        # engine for fails the require: a run that used upstream instead could
        # pass as evidence for the engine it asked for.
        SELECTIONS = {
          "upstream" => { client: :upstream, server: :upstream }.freeze,
          # The server role on the connectrpc-http2 engine (owned.rb); the
          # client role has no owned engine yet.
          "owned" => { client: :upstream, server: :owned }.freeze
        }.freeze

        # Returned by the session's dispatch instead of a response: the
        # stream is reset with REFUSED_STREAM, or with CANCEL on the owned
        # engine, which refuses no stream it has accepted. The connection is
        # aborting by then and its socket shut down, so the client reads EOF and
        # neither reset.
        REFUSAL = Object.new.freeze

        # Marks the stream of a server request as an engine's.
        module ServerStream; end

        # Today's engine: async-http's connection and protocol-http2 under the
        # wrappers in connection.rb, which implement the seam themselves.
        module Upstream
          def self.server(io, **) = ServerConnection.new(io).configure(**)
        end

        ENGINES = SELECTIONS.fetch(ENV.fetch(VARIABLE, "upstream")) do |name|
          raise ArgumentError, "#{VARIABLE} must be #{SELECTIONS.keys.join(' or ')}, not #{name.inspect}"
        end

        # The owned engine is a separate gem, which connectrpc-async does not
        # depend on, and is loaded only when it is selected.
        if ENGINES.value?(:owned)
          begin
            require "connectrpc/http2"
          rescue LoadError => e
            raise unless e.path == "connectrpc/http2"

            raise LoadError, "#{VARIABLE}=owned needs the connectrpc-http2 gem, which is not installed"
          end
          require_relative "owned"
        end

        # What builds a server connection of each engine.
        SERVERS = { upstream: Upstream, owned: (Owned if ENGINES.value?(:owned)) }.compact.freeze

        class << self
          # The engine of `role`, :client or :server, in this process.
          def engine(role) = ENGINES.fetch(role)

          # The code that resets a response whose processing failed with `error`.
          # As in grpc-go, a gRPC call that ran out of time or was cancelled ends
          # with CANCEL.
          def failure_code(error, grpc:, web:)
            codes = ::Protocol::HTTP2::Error
            code = error.code if error.is_a?(ConnectRPC::Error)
            return codes::ENHANCE_YOUR_CALM if (grpc || web) && code == "resource_exhausted"
            return codes::CANCEL if grpc && %w[deadline_exceeded canceled].include?(code)

            codes::INTERNAL_ERROR
          end

          # A server connection of the selected engine on `io`.
          def server(io, **) = SERVERS.fetch(engine(:server)).server(io, **)
        end
      end
    end
  end
end
