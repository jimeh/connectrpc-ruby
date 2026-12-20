# frozen_string_literal: true

# Private observations for the local soak and its isolated socket controls.
# A single reactor owns all counters. Reader callbacks only inspect state
# and update fixed counters, never emit events or wait for another task.
# What only the HTTP/2 engine knows comes from its observation points; the
# prepended hooks sit on the layers above it, which serve every engine.
module Bench
  module LoadSoak
    module Probes
      Internal = ConnectRPC::Async.const_get(:Internal)
      class << self
        attr_accessor :current, :control

        def install
          targets = {
            Internal::Resource => Retirement, ConnectRPC::Async::Transport => Transport,
            ConnectRPC::Async.const_get(:ServerSession) => Session
          }
          validate(targets)
          targets.each { |target, hook| target.prepend(hook) }
          Internal.engine_observer = Engine.new
        end

        # What this soak knows about a stream. Weak keys, so the soak's memory
        # samples never include a stream only the probes still hold.
        def streams = @streams ||= ObjectSpace::WeakKeyMap.new

        def validate(targets)
          targets.each do |target, hook|
            (hook.instance_methods(false) + hook.private_instance_methods(false)).each do |name|
              original = target.instance_method(name)
              next if original.arity == hook.instance_method(name).arity &&
                      target.private_method_defined?(name) == hook.private_method_defined?(name)

              raise "soak probe mismatch at #{target}##{name}"
            end
          end
        end

        def attach(host, counters)
          session = host.instance_variable_get(:@session)
          session.instance_variable_set(:@soak, counters)
          session
        end

        def active(session)
          session.instance_variable_get(:@resources).sum do |resource|
            resource.is_a?(Internal::Resource) ? (resource.connection&.open_stream_count || 0) : 0
          end
        end

        # A canceled call can leave server tasks running after the client joins.
        # Even an empty stream table can still have a body in close.
        def reset_warmup(session, counts)
          resources = session.instance_variable_get(:@resources)
          task = ::Async::Task.current
          task.with_timeout(4) do
            task.yield until counts["pending"].zero? && resources.all?(&:empty?)
          end
          counts.clear
        rescue ::Async::TimeoutError
          raise "warm-up still has #{resources.count { |r| !r.empty? }} busy resources and " \
                "#{counts['pending']} pending bodies (#{counts['closing']} closing)"
        end
      end

      # One HTTP/2 stream's counters and payload size label, with the facts later
      # observations of it need. `streaming` marks a client-stream attempt.
      StreamRecord = Struct.new(:counts, :label, :client, :streaming, :fallback, :reset, :eof, keyword_init: true)

      # The engine's observation points, for client and server connections.
      class Engine
        include Internal::EngineObserver

        # A client connection's GOAWAY: its effective cutoff, and the id of
        # the stream whose request head was being written when the last one
        # arrived. An id, so the value never retains its connection.
        Goaway = Struct.new(:cutoff, :head_id)

        def initialize
          @goaways = ObjectSpace::WeakKeyMap.new
        end

        def request_started(stream, request)
          counts = Probes.current
          size = request.headers["bench-size"]&.first || "control"
          streaming = request.path.end_with?("/ClientStream") ||
                      (Probes.control && request.headers["content-type"].to_s.include?("application/connect+"))
          Probes.streams[stream] = StreamRecord.new(counts: counts, label: size, client: true, streaming: streaming)
          counts["heads"] += 1
          counts["retry_heads"] += 1 if Thread.current[:soak_retry]
          counts["output.#{size}"] += 1
          counts["stream_attempts"] += 1 if streaming
        end

        def response_head_received(stream, during_head)
          counts = Probes.streams[stream].counts
          counts["responses"] += 1
          counts["response_overlap"] += 1 if during_head
        end

        # Count every peer reset, including late ones. Only the first reset
        # before response HEADERS can still find the writing head in streams.
        def reset_received(connection, stream, code, during_head)
          record = stream && Probes.streams[stream]
          counts = connection.resource&.instance_variable_get(:@soak) || record&.counts || Probes.current
          counts["resets"] += 1
          counts["reset.#{code}"] += 1
          counts["held_reset"] += 1 if during_head && !stream.response_headers?
          fallback_reset(stream, record) if record&.fallback
        end

        def goaway_received(connection, last_stream_id, head)
          counts = Probes.current
          counts["goaways"] += 1
          counts["goaway_overlap"] += 1 if head
          goaway = @goaways[connection] ||= Goaway.new
          goaway.cutoff = [goaway.cutoff, last_stream_id].compact.min
          # A previous reset may already have closed the writing head.
          goaway.head_id = head&.closed? ? nil : head&.id
        end

        # Counts only a head still open when the GOAWAY arrived.
        def refused_head_draining(head)
          Probes.streams[head].counts["writer_registered"] += 1 if @goaways[head.connection].head_id == head.id
        end

        def stream_closed(stream, error)
          return unless error.is_a?(::Protocol::HTTP::RefusedError)

          record = Probes.streams[stream]
          counts = record.counts
          counts["refused"] += 1
          counts["stream_refused"] += 1 if record.streaming
          goaway = @goaways[stream.connection]
          return unless goaway && stream.id > goaway.cutoff

          counts["goaway_refused"] += 1
          counts["last_refused_id"] = stream.id
          counts["last_cutoff"] = goaway.cutoff
          counts["head_refused"] += 1 if goaway.head_id == stream.id
        end

        def credit_wait(stream)
          record = Probes.streams[stream]
          counts = record&.counts || Probes.current
          counts["credit.#{record&.label || 'control'}"] += 1
          counts[record&.client ? "client_wait" : "server_wait"] += 1 if Probes.control
        end

        private

        def fallback_reset(stream, record)
          return if record.reset || stream.end_stream_sent?

          record.reset = true
          record.counts["fallback_reset"] += 1
          record.counts["after_eof"] += 1 if record.eof
        end
      end

      module Transport
        private

        # The transport uses reroute both for an unused lease and inside
        # retire_refused. Only the former is unsent. Mark the retry on the
        # dispatch fiber until it actually enters send_headers.
        def dispatch(operation)
          Thread.current[:soak_retry] = operation[:soak_retry]
          super
        ensure
          Thread.current[:soak_retry] = nil
        end

        def reroute(operation)
          Probes.current["unsent_reroutes"] += 1 unless operation[:soak_retiring]
          super
        end

        def retire_refused(operation, response)
          Probes.streams[response.stream].counts["retry_decisions"] += 1
          operation[:soak_retiring] = true
          super.tap { operation[:soak_retry] = true }
        ensure
          operation.delete(:soak_retiring)
        end
      end

      class Body < ::Protocol::HTTP::Body::Wrapper
        def initialize(body, stream, record)
          super(body)
          @record = record
          @counts = record.counts
          @resource = stream.connection.resource
          @resource.instance_variable_set(:@soak_pending, pending + 1)
          @counts["pending"] += 1
          @counts["bodies"] += 1
        end

        def closing = @resource.instance_variable_get(:@soak_closing).to_i
        def pending = @resource.instance_variable_get(:@soak_pending).to_i

        def read
          super.tap do |chunk|
            unless chunk
              @record.eof = true
              @counts["eof"] += 1
            end
          end
        end

        def close(error = nil)
          @resource.instance_variable_set(:@soak_closing, closing + 1)
          @counts["closing"] += 1
          @counts["other_close_error"] += 1 if error && !@record.reset
          super
        ensure
          @resource.instance_variable_set(:@soak_closing, closing - 1)
          @counts["closing"] -= 1
          @resource.instance_variable_set(:@soak_pending, pending - 1)
          @counts["pending"] -= 1
          @counts["closed"] += 1
        end
      end

      module Session
        private

        def dispatch(resource, request)
          return super unless request.respond_to?(:stream)

          c = @soak || Probes.current
          resource.instance_variable_set(:@soak, c)
          size = request.headers["bench-size"]&.first || "control"
          fallback = Probes.control || request.path == "/soak"
          record = StreamRecord.new(counts: c, label: size, fallback: fallback)
          Probes.streams[request.stream] = record
          c["fallback_requests"] += 1 if fallback
          super.tap do |response|
            next unless response.respond_to?(:body) && response.body

            c["output.#{size}"] += 1
            response.body = Body.new(response.body, request.stream, record) if fallback
          end
        end
      end

      module Retirement
        def drain(parent, expires, reason: "graceful_stop")
          if @soak
            @soak["drains"] += 1
            @soak["active_at_drain"] += connection&.open_stream_count || 0
            @soak["pending_at_drain"] += @soak_pending.to_i
            @soak["closing_at_drain"] += @soak_closing.to_i
          end
          super
        end

        private

        # Resource#drain calls this at timeout before abort empties it.
        def streams_finished_by?(expires)
          if @soak
            @soak["expired"] += 1
            @soak["active_at_expiry"] += connection&.open_stream_count || 0
            @soak["pending_at_expiry"] += @soak_pending.to_i
            @soak["closing_at_expiry"] += @soak_closing.to_i
          end
          super
        end
      end
    end
  end
end
