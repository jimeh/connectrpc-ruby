# frozen_string_literal: true

# Private observations for the local soak and its isolated socket controls.
# A single reactor owns all counters. Reader callbacks only inspect state
# and update fixed counters, never emit events or wait for another task.
module Bench
  module LoadSoak
    module Probes
      Internal = ConnectRPC::Async.const_get(:Internal)
      class << self
        attr_accessor :current, :control

        def install
          targets = {
            Internal::ClientConnection => Client, Internal::ResponseStream => Response,
            Internal::ServerConnection => Server, Internal::RequestStream => Request,
            Internal::ClientOutput => Credit, Internal::ResponseOutput => Credit,
            Internal::Resource => Retirement, ConnectRPC::Async::Transport => Transport,
            ConnectRPC::Async.const_get(:ServerSession) => Session
          }
          validate(targets)
          targets.each { |target, hook| target.prepend(hook) }
        end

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
            resource.is_a?(Internal::Resource) ? (resource.connection&.streams&.size || 0) : 0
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

        def reset(counts, frame)
          counts["resets"] += 1
          counts["reset.#{frame.unpack}"] += 1
        end
      end

      module Client
        def write_request(response, request)
          stream = response.stream
          stream.instance_variable_set(:@soak, Probes.current)
          stream.instance_variable_set(:@soak_size, request.headers["bench-size"]&.first || "control")
          stream.instance_variable_set(:@soak_stream, request.path.end_with?("/ClientStream") ||
            (Probes.control && request.headers["content-type"].to_s.include?("application/connect+")))
          super
        end

        # Count every peer reset, including late ones. Only the first reset
        # before response HEADERS can still find the writing head in streams.
        def receive_reset_stream(frame)
          stream = streams[frame.stream_id]
          counts = stream&.instance_variable_get(:@soak) || Probes.current
          Probes.reset(counts, frame)
          counts["held_reset"] += 1 if stream && @head.equal?(stream) && !stream.response_headers?
          super
        end

        def receive_goaway(frame)
          c = Probes.current
          c["goaways"] += 1
          c["goaway_overlap"] += 1 if @head
          # A previous reset may already have removed the writing head.
          @soak_head = @head if @head && streams.key?(@head.id)
          super
        ensure
          @soak_head = nil
        end

        # The capture precedes stream close callbacks, which can yield to
        # the writer. Exclude drains that only waited for an accepted write.
        def close!
          super.tap do
            next unless @soak_head && @soak_head.id > goaway_stream_id
            next unless @writer && @drained_writer.equal?(@writer)

            @soak_head.instance_variable_get(:@soak)["writer_registered"] += 1
          end
        end
      end

      module Response
        def send_headers(headers, flags = 0)
          if state == :idle
            @soak["heads"] += 1
            @soak["retry_heads"] += 1 if Thread.current[:soak_retry]
            @soak["output.#{@soak_size}"] += 1
            @soak["stream_attempts"] += 1 if @soak_stream
          end
          super
        end

        def receive_initial_headers(headers, end_stream)
          @soak["responses"] += 1
          @soak["response_overlap"] += 1 if connection.instance_variable_get(:@head).equal?(self)
          super
        end

        def closed(error)
          if error.is_a?(::Protocol::HTTP::RefusedError)
            @soak["refused"] += 1
            @soak["stream_refused"] += 1 if @soak_stream
            if connection.goaway_received? && id > connection.goaway_stream_id
              @soak["goaway_refused"] += 1
              @soak["last_refused_id"] = id
              @soak["last_cutoff"] = connection.goaway_stream_id
              @soak["head_refused"] += 1 if connection.instance_variable_get(:@soak_head).equal?(self)
            end
          end
          super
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
          response.stream.instance_variable_get(:@soak)["retry_decisions"] += 1
          operation[:soak_retiring] = true
          super.tap { operation[:soak_retry] = true }
        ensure
          operation.delete(:soak_retiring)
        end
      end

      module Credit
        private

        def await_credit(stream)
          c = stream.instance_variable_get(:@soak) || Probes.current
          size = stream.instance_variable_get(:@soak_size) || "control"
          c["credit.#{size}"] += 1
          c[is_a?(Internal::ClientOutput) ? "client_wait" : "server_wait"] += 1 if Probes.control
          super
        end
      end

      module Server
        def receive_reset_stream(frame)
          Probes.reset(resource.instance_variable_get(:@soak) || Probes.current, frame)
          super
        end
      end

      module Request
        def receive_reset_stream(frame)
          if @soak_fallback && !end_stream_sent? && !@soak_reset
            @soak_reset = true
            @soak["fallback_reset"] += 1
            @soak["after_eof"] += 1 if @soak_eof
          end
          super
        end
      end

      class Body < ::Protocol::HTTP::Body::Wrapper
        def initialize(body, stream, counts)
          super(body)
          @stream = stream
          @counts = counts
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
              @stream.instance_variable_set(:@soak_eof, true)
              @counts["eof"] += 1
            end
          end
        end

        def close(error = nil)
          @resource.instance_variable_set(:@soak_closing, closing + 1)
          @counts["closing"] += 1
          @counts["other_close_error"] += 1 if error && !@stream.instance_variable_get(:@soak_reset)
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
          stream = request.stream
          stream.instance_variable_set(:@soak, c)
          size = request.headers["bench-size"]&.first || "control"
          stream.instance_variable_set(:@soak_size, size)
          fallback = Probes.control || request.path == "/soak"
          stream.instance_variable_set(:@soak_fallback, fallback)
          c["fallback_requests"] += 1 if fallback
          super.tap do |response|
            next unless response.respond_to?(:body) && response.body

            c["output.#{size}"] += 1
            response.body = Body.new(response.body, stream, c) if fallback
          end
        end
      end

      module Retirement
        def drain(parent, expires, reason: "graceful_stop")
          if @soak
            @soak["drains"] += 1
            @soak["active_at_drain"] += connection&.streams&.size || 0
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
            @soak["active_at_expiry"] += connection&.streams&.size || 0
            @soak["pending_at_expiry"] += @soak_pending.to_i
            @soak["closing_at_expiry"] += @soak_closing.to_i
          end
          super
        end
      end
    end
  end
end
