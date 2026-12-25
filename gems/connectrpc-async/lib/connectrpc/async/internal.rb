# frozen_string_literal: true

require_relative "completion_join"
require_relative "teardown"
require_relative "cancel_relay"

module ConnectRPC
  module Async
    module Internal # rubocop:disable Metrics/ModuleLength
      CLEANUP_SECONDS = 1.0 # Spans several 100 ms GVL time slices; see the README (#187).
      MAX_WAIT = 86_400
      # The shortest repeated wait for a deadline on a custom clock, so a clock
      # that stopped or runs slowly is polled instead of spun on.
      DEADLINE_RECHECK = 0.01

      # Retained by the host through response output, independent of handler tasks.
      class Exchange
        attr_accessor :decision, :http_status
        # What failed processing after the response's head. It is why the exchange
        # ends, whatever the output that this stops ends with.
        attr_writer :failure

        def initialize(lifecycle)
          @lifecycle = lifecycle
          @decision = :processed
        end

        def finish(completed, error = nil)
          @lifecycle.finish(delivery: completed ? :completed : :aborted, error: @failure || error,
                            decision: @lifecycle.host_rejected? ? :host_rejected : @decision,
                            http_status: @http_status)
        end
      end

      class WaitTimeout < ::Async::TimeoutError; end
      private_constant :WaitTimeout

      # Every internal expiry. It is an Async::TimeoutError, so existing rescues
      # still match, while client waits can tell a caller's own enclosing
      # `with_timeout`, which they re-raise unchanged, from their own expiry.
      class Expired < ::Async::TimeoutError; end

      # A caller's own Async timeout, raised into the waiting fiber by the
      # caller's timer. `owned`, the failure a joined task or worker delivered,
      # is a transport failure whatever its class.
      def self.foreign_timeout?(error, owned = nil)
        error.is_a?(::Async::TimeoutError) && !error.is_a?(Expired) && !error.equal?(owned)
      end

      # Waits for a promise until `expires`, like `wait` does for a task.
      def self.wait_event(event, expires, &) = wait(event, expires, &)

      # Negotiated a protocol other than the one the client requires.
      class ALPNError < OpenSSL::SSL::SSLError; end

      # Fixed, non-secret phrases for client transport failures. They name
      # what failed, never the origin, address, path or certificate details.
      module ClientFailure
        CONNECTION_CLOSED = [EOFError, Errno::ECONNRESET, Errno::EPIPE, Errno::ECONNABORTED].freeze
        TLS_VERIFICATION = ["certificate verify failed", "does not match the server certificate"].freeze

        def self.reason(error)
          case error
          when Errno::ECONNREFUSED then "connection refused"
          when SocketError then "name resolution failed"
          when Errno::EHOSTUNREACH, Errno::ENETUNREACH then "host unreachable"
          when ::Async::TimeoutError, Errno::ETIMEDOUT, ::IO::TimeoutError then "timed out"
          when ALPNError then "ALPN negotiation failed"
          when ProxyFailure then error.message
          when OpenSSL::SSL::SSLError
            TLS_VERIFICATION.any? { |text| error.message.include?(text) } ? "TLS verification failed" : "TLS error"
          when *CONNECTION_CLOSED then "connection closed"
          when ::Protocol::HTTP2::Error then "HTTP/2 protocol error"
          when HTTP1ResponseError then "malformed response"
          end
        end

        def self.message(prefix, error)
          reason = reason(error)
          reason ? "#{prefix} transport failed: #{reason}" : "#{prefix} transport failed"
        end

        def self.connection_closed?(error) = CONNECTION_CLOSED.any? { |closed| error.is_a?(closed) }

        # The ConnectionEvent outcome of a failed connection attempt.
        def self.attempt_outcome(error)
          case error
          when Errno::ECONNREFUSED then :refused
          when ::Async::TimeoutError, Errno::ETIMEDOUT then :timeout
          when OpenSSL::SSL::SSLError then :tls
          when ::Protocol::HTTP2::Error then :protocol
          when EOFError, Errno::ECONNRESET, Errno::EPIPE, IOError then :closed
          else :other
          end
        end
      end

      # Connect's error for a peer RST_STREAM that cut a response short, as
      # connect-go 1.21.1 reports it (wrapIfRSTError and its callers).
      module ConnectReset
        # REFUSED_STREAM keeps the transport's own `unavailable` error, as any
        # code absent here does before the final response head.
        CODES = { 0 => :internal, 1 => :internal, 2 => :internal, 3 => :internal, 4 => :internal, 6 => :internal,
                  7 => nil, 8 => :canceled, 9 => :internal, 10 => :internal, 11 => :resource_exhausted,
                  12 => :permission_denied }.freeze

        # `status` is the final response head's, nil before it; `absent` is the
        # code after that head for a reset not in CODES. Returns nil when the
        # transport's own error stands.
        def self.error(reset, status:, absent:)
          return Error.new(Error::HTTP_FALLBACK.fetch(status, "unknown"), "HTTP #{status}") if status && status != 200

          code = CODES.fetch(reset) { absent if status }
          Error.new(code, "HTTP/2 stream reset") if code
        end
      end

      def self.now = Process.clock_gettime(Process::CLOCK_MONOTONIC)

      def self.positive_integer(value, name)
        raise ArgumentError, "#{name} must be a positive integer" unless value.is_a?(Integer) && value.positive?

        value
      end

      def self.seconds(value, name, zero: false)
        unless value.is_a?(Numeric) && value.real? && value.finite? && (zero ? value >= 0 : value.positive?)
          raise ArgumentError, "#{name} must be finite #{zero ? 'nonnegative' : 'positive'} seconds"
        end

        value
      end

      def self.finite(value, name, requirement)
        unless value.is_a?(Numeric) && value.real? && value.finite? && yield(value)
          raise ArgumentError, "#{name} must be a finite number #{requirement}"
        end

        value
      end

      # Monotonic time and scheduler-aware sleep. Specs replace a manager's
      # clock to control backoff timing.
      module MonotonicClock
        def self.now = Internal.now

        def self.sleep(seconds)
          expires = now + seconds
          while (remaining = expires - now).positive?
            ::Kernel.sleep([remaining, MAX_WAIT].min)
          end
        end
      end

      # Timeouts are injected only into a supervisor waiting on a private task.
      # Once `expires` has passed, the block may return a later end to go on
      # waiting. The task's own failure, whatever its class, never reaches it.
      def self.wait(task, expires = nil)
        return task.wait unless expires

        while true # rubocop:disable Style/InfiniteLoop -- Kernel.loop would return an application clock's StopIteration as the result.
          remaining = expires - now
          if remaining <= 0
            later = yield if block_given?
            raise Expired unless later

            expires = later
            next
          end

          begin
            return ::Async::Task.current.with_timeout([remaining, MAX_WAIT].min, WaitTimeout) { task.wait }
          rescue WaitTimeout
            # Never mistake a child's timeout for this supervisor's timer, or
            # expose our sentinel to a surrounding wait on this task.
            next
          end
        end
      end

      # When a wait of this call ends: at its own bound `expires`, which may be
      # nil, or at the call's deadline if that is earlier. A custom clock's
      # deadline is placed at least `least` seconds from now by its remaining
      # time, read before our clock: a pause between the two reads can then
      # only place it later, never before the deadline.
      def self.call_expiry(request, expires, least = 0)
        deadline = request.deadline
        return expires unless deadline

        bound = deadline.monotonic_expiry
        unless bound
          remaining = [deadline.remaining, least].max
          bound = now + remaining
        end
        expires ? [expires, bound].min : bound
      end

      # The later end of a wait that `call_expiry` bounded, or nil when the
      # wait is over: its own bound `expires` has passed, or the call has
      # ended. Only a custom clock, which can run slower than ours, can leave
      # the deadline ahead once its placed end has passed.
      def self.extend_expiry(request, expires)
        deadline = request.deadline
        return if deadline.nil? || deadline.monotonic_expiry || (expires && expires <= now)

        # Asked as the transports' check_request! asks, so both agree.
        cancellation = request.cancellation
        return if cancellation ? cancellation.cancelled? : deadline.expired?

        call_expiry(request, expires, DEADLINE_RECHECK)
      end

      def self.join(task)
        task&.wait unless task&.current?
      rescue StandardError
        # The owner/supervisor reports the original failure.
        nil
      end

      # Client cleanup waits in a caller's fiber. The caller's own Async
      # timeout landing there does not abandon the wait; the caller re-raises
      # it once its disposition is complete.
      module Retaining
        # Returns an interruption of the joiner. The joined task's own failure
        # is reported by its owner.
        def self.join(task)
          interruption = nil
          begin
            task&.wait unless task&.current?
          rescue StandardError => e
            unless task.failed? && task.result.equal?(e)
              interruption ||= e
              retry
            end
          end
          interruption
        end

        # Like Internal.wait, adding a caller's own timeout to `retained`. The
        # task's own failure is raised whatever its class.
        def self.wait(task, expires, retained)
          Internal.wait(task, expires)
        rescue ::Async::TimeoutError => e
          raise unless Internal.foreign_timeout?(e, (task.result if task.failed?))

          retained << e
          retry
        end
      end

      def self.join_complete(...) = CompletionJoin.call(...)

      def self.cancel(task)
        return unless task && !task.current? && !task.finished?

        task.cancel
        task.cancel if task.cancel_deferred?
      end

      # Also ends the tasks below it, however it ends.
      def self.cancel_tree(task) = CancelRelay.follow(task) { cancel(task) }

      def self.raw_close(raw)
        raw.close if raw && !raw.closed?
      rescue IOError, SystemCallError
        nil
      end

      module Affinity
        def initialize_affinity
          @owner = ::Async::Task.current?
          raise LifecycleError, "An application-owned Async task is required" unless @owner

          @thread = Thread.current
          @reactor = Fiber.scheduler
          @progress = ::Async::Condition.new
          @resources = []
          @state = :new
        end

        def check_affinity!
          return if Thread.current.equal?(@thread) && Fiber.scheduler.equal?(@reactor) && ::Async::Task.current?

          raise LifecycleError, "Use the owning Async reactor and thread"
        end

        # The guard lives as long as the owner's block and every other task
        # under the owner, then aborts an unclosed transport so the owner can
        # finish. Owner cancellation still cancels it directly. A registered
        # watcher beside it waits for the owner and signals the guard, which
        # itself waits only on a condition: when the guard waited on the owner
        # task instead, an owner cancellation on Ruby 4 changed how its abort
        # interleaved with native socket close.
        def install_owner_guard
          exited = ::Async::Condition.new
          @lifetime = @owner.async do |guard|
            OwnerGuard.register(guard)
            exited.wait
          ensure
            begin
              abort_owned unless @state == :closed
            ensure
              Internal.cancel(@owner_watcher)
            end
          end
          @owner_watcher = @owner.async do |watcher|
            OwnerGuard.register(watcher)
            OwnerGuard.await(@owner)
            exited.signal
          end
        end

        def close(grace: 5)
          check_affinity!
          Internal.seconds(grace, "grace", zero: true)
          return @close_outcome if @state == :closed

          if @state == :closing
            @progress.wait while @state == :closing
            return @close_outcome
          end

          @state = :closing
          # A failed close step is reported and the abort that follows forces
          # the outcome to false. A cancelled closer returns no outcome.
          @closer = @owner.async(finished: false) do
            escapes = [Internal::Teardown.capture { close_owned(Internal.now + grace) }]
            escapes << Internal::Teardown.capture { abort_owned }
            Internal::Teardown.finish(escapes)
            @close_outcome
          end
          @closer.wait
        end

        def finish_closed(outcome)
          @close_outcome = outcome
          @state = :closed
          @progress.signal
        end

        private :initialize_affinity, :check_affinity!, :install_owner_guard, :finish_closed
      end

      # Client transport lifetime guards. Every guard skips every guard
      # subtree, its own and other transports' on the same owner, so guards
      # never wait on each other.
      module OwnerGuard
        GUARDS = ObjectSpace::WeakKeyMap.new

        def self.register(task)
          GUARDS[task] = true
        end

        def self.await(owner)
          join(owner)
          while (task = pending(owner))
            join(task)
          end
        end

        # The first non-transient task under `node`, outside a guard subtree,
        # whose block is still running, descending through tasks whose block
        # has ended but whose children remain. A cancelled task resolves
        # before it stops its children, so its fiber can stay alive while
        # their cleanup yields; waiting on it would return at once and spin.
        def self.pending(node)
          node.children&.each do |child|
            next if child.transient? || GUARDS.key?(child)
            return child if child.alive? && !(child.completed? || child.failed? || child.cancelled?)

            found = pending(child)
            return found if found
          end
          nil
        end

        def self.join(task)
          task.wait
        rescue StandardError
          # The task's owner reports its failure.
          nil
        end
      end

      # Core reads at most n bytes. Keep only the remainder of the current
      # backend chunk, including when a request crosses an exact chunk boundary.
      class Input
        def initialize(body, resource: nil)
          @body = body
          @resource = resource
          @remainder = nil
        end

        def read(length, timeout: nil)
          return read_fragment(length) unless timeout

          # The bytes leave through a local, so the finished task's result
          # holds no payload.
          fragment = nil
          task = ::Async::Task.current.async(finished: false) do
            fragment = read_fragment(length)
            nil
          end
          Internal.wait(task, Internal.now + timeout)
          fragment
        ensure
          if task && !task.finished?
            cleanup = ::Async::Task.current.async(finished: false) do
              task.cancel
              Internal.join(task)
            end
            begin
              Internal.wait(cleanup, Internal.now + CLEANUP_SECONDS)
            rescue StandardError
              @resource&.abort
              Internal.cancel(cleanup)
              Internal.join(cleanup)
            end
          end
        end

        def release_remainder
          size = @remainder&.bytesize || 0
          @remainder = nil
          size
        end

        private

        def read_fragment(length)
          @remainder = @body&.read if @remainder.nil? || @remainder.empty?
          return unless @remainder

          result = @remainder.byteslice(0, length)
          @remainder = @remainder.byteslice(result.bytesize..)
          result
        end
      end

      # HTTP/1 has no stream object retaining admission through body output.
      # Release only after wire writing and response-finished callbacks close
      # the body, including empty responses and cancellation during callbacks.
      class AdmissionBody < ::Protocol::HTTP::Body::Wrapper
        def initialize(body, &completion)
          super(body || ::Protocol::HTTP::Body::Buffered.wrap([]))
          @completion = completion
        end

        def close(error = nil)
          completion = @completion
          return unless completion

          @completion = nil
          begin
            super
          ensure
            completion.call
          end
        end
      end

      def self.headers(message)
        # H1 chunked parsing appends trailers to the mutable native headers.
        # Every later processing/observation phase must use the leading carrier.
        if !message.respond_to?(:stream) && (leading = message.instance_variable_get(:@connectrpc_leading_headers))
          return leading
        end

        result = {}
        message.headers.header.each { |key, value| (result[key.downcase] ||= []) << value.dup.freeze }
        length = message.body&.length
        length ||= message.stream.declared_length if message.respond_to?(:stream)
        length = 0 if length.nil? && message.body.nil?
        result["content-length"] = [length.to_s] if length
        unless message.respond_to?(:stream)
          result.each_value(&:freeze)
          message.instance_variable_set(:@connectrpc_leading_headers, result.freeze)
        end
        result
      end

      def self.fields(headers)
        headers.flat_map { |key, values| values.map { |value| [key, value] } }
      end

      def self.close_consumed_http1(request)
        return if request.respond_to?(:stream) || !request.body.respond_to?(:body)

        request.body.close if http1_input_complete?(request)
      end

      # Framing completion never relies on empty?, which also becomes true
      # when an upload ends early.
      def self.http1_input_complete?(request)
        return !request.body || request.body.empty? unless request.body.respond_to?(:body)

        framed = request.body.body
        framed.nil? || (framed.is_a?(::Protocol::HTTP1::Body::Fixed) && framed.remaining.zero?) ||
          (framed.is_a?(::Protocol::HTTP1::Body::Chunked) && !framed.length.nil?)
      end
    end
    private_constant :Internal
  end
end
