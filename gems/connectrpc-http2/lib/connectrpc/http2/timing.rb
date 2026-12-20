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
        # passed without one.
        def wait(deadline = nil, &ready) # rubocop:disable Metrics -- one loop with its timer
          value = ready.call and return value
          return if expired?(deadline)

          condition = ::Async::Condition.new
          @waiting[condition] = ready
          timer = start_timer(deadline, condition) if deadline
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

        def start_timer(deadline, condition)
          timer = ::Async::Task.new(::Async::Task.current, transient: true, finished: false) do
            while (left = deadline - @clock.now).positive?
              @clock.sleep(left)
            end
            condition.signal
          end
          timer.run
          timer
        end
      end
    end
  end
end
