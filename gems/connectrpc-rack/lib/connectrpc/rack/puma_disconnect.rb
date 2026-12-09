# frozen_string_literal: true

module ConnectRPC
  class Rack
    # Opt-in disconnect detection for Puma 8.1 or a later 8.x release. Place it
    # before ConnectRPC::Rack, or at index 0 of a Rails middleware stack. For
    # each request that carries env["puma.connection_closed?"] and no
    # env["connectrpc.cancellation"], it injects a token whose first listener
    # enrols the request in a per-process poller thread. The poller calls the
    # Puma predicate every interval seconds and cancels the token once it
    # reports the connection closed. Puma has read the whole request body
    # before the app runs, so polling can start at once.
    #
    # The predicate reads TCP_INFO: it sees TCP sockets only, where
    # Socket::TCP_INFO exists, and never a TLS close_notify sent without a FIN.
    # Listeners may run on the poller thread and must stay short and
    # nonblocking.
    class PumaDisconnect
      def initialize(app, interval: 0.1)
        unless (interval.is_a?(Integer) || interval.is_a?(Float)) && interval >= 0.001 && interval <= 3600
          # Outside these bounds the timer misbehaves: a denormal busy-loops and
          # ConditionVariable#wait raises RangeError for huge values.
          raise ArgumentError, "interval must be an Integer or Float from 0.001 to 3600 seconds"
        end

        @app = app
        @poller = Poller.for(interval.to_f)
      end

      # Unenrolment completes before this returns to Puma, even when Puma's
      # force shutdown raises into the request thread: no predicate runs
      # after that, so none runs on a socket Puma has closed, which would turn
      # Puma's closed-socket checks off for the whole server. Interrupts are
      # deferred from before the token is published until unenrolment ends,
      # except while the app runs, so a published token is always unenrolled.
      def call(env) # rubocop:disable Metrics/MethodLength -- publication, the app and unenrolment share one mask
        predicate = env["puma.connection_closed?"]
        return @app.call(env) unless predicate.respond_to?(:call) && env["connectrpc.cancellation"].nil?

        Thread.handle_interrupt(Object => :never) do
          token = Token.new(@poller, predicate)
          begin
            env["connectrpc.cancellation"] = token
            Thread.handle_interrupt(Object => :immediate) { @app.call(env) }
          ensure
            @poller.unenrol(token)
          end
        end
      end

      private

      # Test seam: one synchronous sweep on the caller's thread. Returns the
      # number of predicates it called.
      def poll = @poller.poll

      # A request's _Cancellation. Its enrolment state and predicate are read
      # and written only under its poller's mutex. Enrolment is one-shot:
      # :idle -> :enrolled -> :retired. Only the first listener registration
      # enrols; a token the poller closed or the middleware finished never
      # enrols again. Unlike Falcon's fallback, a registration from any thread
      # counts: the poller is a plain thread, not a task on the request's
      # reactor.
      class Token
        attr_accessor :enrolment
        attr_reader :predicate

        def initialize(poller, predicate)
          @poller = poller
          @predicate = predicate
          @enrolment = :idle
          @source = CancellationSource.new
        end

        def cancelled? = @source.token.cancelled?
        def reason = @source.token.reason
        def check! = @source.token.check!

        def on_cancel(&)
          registration = @source.token.on_cancel(&)
          @poller.enrol(self)
          registration
        end

        def cancel = @source.cancel

        # Drops the predicate so a retained token keeps no reference to Puma's
        # socket.
        def retire
          @enrolment = :retired
          @predicate = nil
        end
      end
      private_constant :Token

      # One poller per process for each distinct interval. Its thread starts on
      # the first enrolment, parks on a condition variable without a timer
      # while nothing is enrolled, lives for the process, and is started again
      # in a forked child. Listeners run after the sweep releases the mutex, so
      # a slow listener delays later polls but never blocks unenrolment.
      class Poller
        @registry = {}
        @registry_mutex = Mutex.new

        def self.for(interval)
          @registry_mutex.synchronize { @registry[interval] ||= new(interval) }
        end

        def initialize(interval)
          @interval = interval
          @mutex = Mutex.new
          @wake = ConditionVariable.new
          @enrolled = {}
          @thread = nil
          @pid = Process.pid
        end

        def enrol(token)
          @mutex.synchronize do
            forked
            next unless token.enrolment == :idle

            @enrolled[token] = token.predicate
            token.enrolment = :enrolled
            @wake.signal if @enrolled.size == 1
            start unless @thread&.alive?
          end
          nil
        end

        def unenrol(token)
          @mutex.synchronize { unenrol_locked(token) }
          nil
        end

        # Calls each predicate under the mutex, so unenrolment waits for a
        # running predicate. Entries that report closed or raise are retired;
        # only the closed ones are cancelled, after the mutex is released. A
        # cancel can therefore land after that request's call returned, but
        # only once this sweep saw it closed; core has stopped observing the
        # token by then, so the call's outcome cannot change.
        def poll # rubocop:disable Metrics/MethodLength
          called = 0
          closed = []
          @mutex.synchronize do
            forked
            retired = []
            @enrolled.each do |token, predicate|
              called += 1
              begin
                next unless predicate.call

                closed << token
              rescue StandardError
                # An unexpected predicate failure drops the request unsignalled.
                nil
              end
              retired << token
            end
            retired.each { |token| unenrol_locked(token) }
          end
          closed.each { |token| cancel(token) }
          called
        end

        private

        # Wakes the thread when the set empties, so it parks without a timer.
        def unenrol_locked(token)
          @wake.signal if @enrolled.delete(token) && @enrolled.empty?
          token.retire
        end

        # Core isolates only a listener's StandardError. This thread is shared
        # by every enrolled request, so any other listener exception stays with
        # its own token: the other closed tokens still cancel and polling goes
        # on. SystemExit propagates, because Kernel#exit on this thread must
        # still end the process.
        def cancel(token)
          token.cancel
        rescue SystemExit
          raise
        rescue Exception # rubocop:disable Lint/RescueException
          nil
        end

        # A forked child inherits enrolments it must never poll, a dead thread
        # and possibly a hash the parent's sweep was iterating. Called under the
        # mutex, which Ruby releases in the child.
        def forked
          return if @pid == Process.pid

          inherited = @enrolled
          @enrolled = {}
          @wake = ConditionVariable.new
          @thread = nil
          @pid = Process.pid
          inherited.each_key(&:retire)
        end

        def start
          @thread = Thread.new { Thread.handle_interrupt(Object => :immediate) { run } }
          @thread.name = "connectrpc-puma-disconnect"
        end

        # Waits an interval after the set becomes nonempty, whatever wakes the
        # condition variable, then sweeps. A set that empties during the wait
        # sends the thread back to its untimed park. One that empties and
        # refills before the thread wakes keeps the earlier deadline, so a new
        # entry can be swept sooner than a full interval after it enrolled.
        def run
          loop do
            @mutex.synchronize { wait_for_sweep }
            poll
          end
        end

        def wait_for_sweep
          loop do
            @wake.wait(@mutex) while @enrolled.empty?
            due = Process.clock_gettime(Process::CLOCK_MONOTONIC) + @interval
            until @enrolled.empty? || (remaining = due - Process.clock_gettime(Process::CLOCK_MONOTONIC)) <= 0
              @wake.wait(@mutex, remaining)
            end
            return unless @enrolled.empty?
          end
        end
      end
      private_constant :Poller
    end
  end
end
