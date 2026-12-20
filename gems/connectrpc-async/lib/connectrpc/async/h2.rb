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
      #   resets the stream with REFUSED_STREAM. HEADERS-time admission refuses
      #   first, so only a retiring connection or session answers with it.
      # - `goaway_notice(debug)`, `queue_ping(payload)` and
      #   `goaway(debug, code:)` queue a frame without yielding. Each returns a
      #   handle whose `wait` is true once that frame is written, or false if it
      #   was dropped. `goaway` freezes the cutoff, above which streams are
      #   refused, the first time. A connection ends after any other `code`.
      #
      # What it calls on a connection of either role: `send_ping(payload)`,
      # which returns once the PING is written or raises; `engine`, `resource`
      # and `retiring?`; and, to retire it, `open_stream_count`, `busy?`,
      # `cancel_processing`, `output_tasks`, `writer_tasks`, `reader_task`,
      # `defer_close=`, `goaway_received?`, `final_goaway`, `close!`,
      # `finish_close(error)` and `read_budget`.
      #
      # What it uses of a server request: `stream`, which only an HTTP/2 request
      # has, and `interim_response`. Of that stream, a ServerStream:
      # `connection`, `closed?`, `declared_length`, `exchange=`, `bound_input`,
      # `bound_output`, `processing_cancellation`, `detach_cancellation`,
      # `dispatch_finished?`, `reclaim_input`, `finish_input` and
      # `input_stalled`.
      #
      # What an engine calls back:
      #
      # - Resource: `track` for each dispatch worker and `maintain` for its own
      #   tasks; `stream_opened`, `changed`, `frame_read` (before the frame is
      #   applied) and `ping_acknowledged`; `abort` when a write or the reader
      #   fails, unless `outlives_peer?` or `peer_departed?` leaves the end to a
      #   drain, when a failed reader calls `peer_departed!` instead; and the
      #   state it reads, such as `finished?`, `finishing?` and
      #   `retirement_error`.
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
        # The roles each accepted engine name implements. A role without an
        # engine of the requested name uses upstream.
        IMPLEMENTED = { "upstream" => %i[client server], "owned" => [] }.freeze

        # Returned by the session's dispatch instead of a response: the
        # stream is reset with REFUSED_STREAM, which a client may retry.
        REFUSAL = Object.new.freeze

        # Marks the stream of a server request as an engine's.
        module ServerStream; end

        # Today's engine: async-http's connection and protocol-http2 under the
        # wrappers in connection.rb, which implement the seam themselves.
        module Upstream
          def self.server(io, **) = ServerConnection.new(io).configure(**)
        end

        # What builds a server connection of each engine.
        SERVERS = { upstream: Upstream }.freeze

        class << self
          # Each role's engine when `name` is requested.
          def select(name)
            implemented = IMPLEMENTED.fetch(name) do
              raise ArgumentError, "#{VARIABLE} must be #{IMPLEMENTED.keys.join(' or ')}, not #{name.inspect}"
            end
            IMPLEMENTED.fetch("upstream").to_h { |role| [role, implemented.include?(role) ? name.to_sym : :upstream] }
          end

          # Why `engines` are not all the requested `name`, or nil.
          def fallback(name, engines)
            roles = engines.filter_map { |role, engine| role unless engine.name == name }
            "#{VARIABLE}=#{name}: no #{name} engine for #{roles.join(' and ')}, using upstream" if roles.any?
          end

          # The engine of `role`, :client or :server, in this process.
          def engine(role) = ENGINES.fetch(role)

          # A server connection of the selected engine on `io`.
          def server(io, **) = SERVERS.fetch(engine(:server)).server(io, **)
        end

        requested = ENV.fetch(VARIABLE, "upstream")
        ENGINES = select(requested).freeze
        fallback(requested, ENGINES)&.then { |problem| warn "connectrpc-async: #{problem}" }
      end
    end
  end
end
