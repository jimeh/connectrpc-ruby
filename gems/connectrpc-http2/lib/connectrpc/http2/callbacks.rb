# frozen_string_literal: true

module ConnectRPC
  module HTTP2
    # Runs a connection's application callbacks, in the order of their events.
    # Internal.
    #
    # A callback must not run while the protocol model is inside a step, nor
    # between committing a frame and writing it: it may call back into the
    # model, or raise. So events are queued, and run when the step is over.
    # What a callback raises never reaches the code that caused the event.
    class Callbacks
      # `failed` gets each exception, once the other callbacks ran.
      def initialize(&failed)
        @failed = failed
        @queue = []
        @failures = []
        @fatals = {}.compare_by_identity
        @last = @writer = @runner = nil
        @steps = 0
      end

      # The fiber that holds the write guard, from before it commits a frame
      # until that is written. It runs no queued callbacks meanwhile.
      attr_accessor :writer

      def push(callable, *arguments) = @queue << [callable, arguments]

      # The one to run when there is nothing else left.
      def last(callable, *arguments) = @last = [callable, arguments]

      # Runs the block, which changes the model, and then the callbacks.
      def step
        @steps += 1
        begin
          yield
        ensure
          @steps -= 1
        end
      ensure
        run
      end

      # Runs what is queued, unless another caller does so. Then raises what a
      # callback that this fiber ran raised, unless a caller further up does.
      def run
        return if idle?

        fiber = ::Fiber.current
        return if @steps.positive? || fiber.equal?(@writer) || fiber.equal?(@runner)

        begin
          drain unless @runner
        ensure
          fatal = @fatals.delete(fiber)
          raise fatal if fatal
        end
      end

      # Calls back now. Returns nil if that raised.
      def isolate
        yield
      rescue StandardError, ScriptError => e
        @failures << e
        nil
      rescue Exception => e # rubocop:disable Lint/RescueException -- raised again by `run`
        @fatals[::Fiber.current] ||= e
        nil
      end

      private

      # Most steps cause nothing.
      def idle? = @queue.empty? && @failures.empty? && @last.nil? && @fatals.empty?

      def drain
        @runner = ::Fiber.current
        while (callable, arguments = take)
          isolate { callable.call(*arguments) }
        end
        done = true
      ensure
        # A callback can also leave with `throw`, which waits for the others.
        done ? @runner = nil : drain
      end

      def take
        return @queue.shift unless @queue.empty?

        if (failure = @failures.shift)
          @failed.call(failure)
          return take
        end

        last = @last
        @last = nil
        last
      end
    end
  end
end
