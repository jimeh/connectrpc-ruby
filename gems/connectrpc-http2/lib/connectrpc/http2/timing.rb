# frozen_string_literal: true

module ConnectRPC
  module HTTP2
    # Time, and waiting for it. Internal, except that a connection accepts any
    # object with `now` and `sleep` in place of Monotonic.
    module Timing
      # Seconds that never go back.
      module Monotonic
        def self.now = ::Process.clock_gettime(::Process::CLOCK_MONOTONIC)
        def self.sleep(seconds) = ::Kernel.sleep(seconds)
      end

      # Seconds of CPU time that the current thread used.
      module ThreadCPU
        def self.now = ::Process.clock_gettime(::Process::CLOCK_THREAD_CPUTIME_ID)
      end

      def self.check(seconds, name)
        return seconds if seconds.nil?
        return seconds if seconds.is_a?(Numeric) && seconds.real? && seconds.finite? && !seconds.negative?

        raise ArgumentError, "#{name} must be a finite number of seconds from 0, or nil"
      end

      # Fibers blocked until something is true.
      #
      # A deadline is a flag and a wake-up, never an exception raised into a
      # fiber: that could land after the fiber left the wait. So what it waits
      # for always wins over an expired deadline.
      class Waits
        def initialize(clock)
          @clock = clock
          @waiting = {}.compare_by_identity
        end

        # When a wait of `seconds` that starts now ends.
        def deadline(seconds) = seconds && (@clock.now + seconds)

        # Returns the first true value of the block, or nil once `deadline`
        # passed without one. Whoever else makes the block true can signal
        # `condition`, if the caller gives one, instead of calling `wake`.
        def wait(deadline = nil, condition: nil, &ready) # rubocop:disable Metrics -- one loop with its timer
          value = ready.call and return value
          return if expired?(deadline)

          condition ||= ::Async::Condition.new
          @waiting[condition] = ready
          timer = new_timer(deadline, condition) if deadline
          timer&.run
          # Starting the timer yielded, so look again before waiting.
          until (value = ready.call)
            return if expired?(deadline)

            condition.wait
          end
          value
        ensure
          @waiting.delete(condition) if condition
          timer.cancel if timer && !timer.finished?
        end

        # Resumes, later, the fibers whose condition holds. Never yields.
        def wake
          @waiting.each { |condition, ready| condition.signal if ready.call } unless @waiting.empty?
        end

        private

        def expired?(deadline) = deadline && @clock.now >= deadline

        def new_timer(deadline, condition)
          ::Async::Task.new(::Async::Task.current, transient: true, finished: false) do
            while (left = deadline - @clock.now).positive?
              @clock.sleep(left)
            end
            condition.signal
          end
        end
      end

      # Bounds how long the current fiber waits for credit for one frame: a single
      # sleep, whatever wakes the fiber meanwhile. What the block says the fiber is
      # ready for wins over an expired bound.
      #
      # Unlike a deadline of Waits, this can raise into the fiber, but only while
      # that waits for its turn to write, which no condition can end. It has no
      # frame then, so none is cut. `queued` is true only in that wait, and as a
      # reactor runs one fiber at a time, it cannot end between the look at
      # `queued` and the raise.
      class Bound
        # What the fiber waits on for credit, as others do not wait for this.
        attr_reader :condition
        attr_writer :queued

        def initialize(clock, seconds, &ready)
          @clock = clock
          @seconds = seconds
          @ready = ready
          @fiber = ::Fiber.current
          @condition = ::Async::Condition.new
          @queued = @expired = false
        end

        # Yields, and can be cancelled there, so `stop` has to follow in any case.
        def start
          @timer = ::Async::Task.new(::Async::Task.current, transient: true, finished: false) do
            @clock.sleep(@seconds)
            expire
          end
          @timer.run
        end

        def expired? = @expired
        def error = TimeoutError.new("The peer did not take more content in time")

        def stop
          @timer.cancel if @timer && !@timer.finished?
        end

        private

        def expire
          @expired = true
          @condition.signal
          return if !@queued || @ready.call

          # This task is still in the raise when the fiber calls `stop`, which
          # must not cancel it there.
          @timer = nil
          ::Fiber.scheduler.raise(@fiber, error)
        end
      end
    end
  end
end
