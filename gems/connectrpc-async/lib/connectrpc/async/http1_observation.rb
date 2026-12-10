# frozen_string_literal: true

module ConnectRPC
  module Async
    module Internal
      # Publishes an HTTP1Transport's ConnectionEvent values on its owner
      # reactor. Transport paths stage discrete events without calling the
      # observer, then flush. One fiber delivers at a time, so staging never
      # waits on observer code. Each delivery takes a fresh snapshot of the
      # transport's state and counts, so a delivery that yields never
      # publishes stale counts, and the last delivery carries the state the
      # transport reached.
      class HTTP1Observation
        # Discrete events staged beyond this while an observer is stalled
        # are dropped. State and counts still converge on the next flush.
        LIMIT = 1024

        # `snapshot` returns the current [state, active, draining, pending_calls].
        def initialize(observer, snapshot)
          @observer = observer
          @snapshot = snapshot
          @state = :idle
          @counts = [0, 0, 0]
          @staged = []
          @delivering = nil
        end

        def check_reentry!
          return unless @delivering.equal?(Fiber.current)

          raise LifecycleError, "Transport calls and close are not allowed from a connection observer"
        end

        def stage(type, outcome: nil, duration: nil)
          @staged << [type, outcome, duration] if @staged.size < LIMIT
          nil
        end

        # Delivers a state change first, then staged events in order, then a
        # count change, until nothing differs from the last delivered event.
        # Returns false at once while another fiber delivers; that fiber
        # delivers what was staged. Returns whether it delivered anything.
        #
        # The last delivered state and counts change only once the observer
        # returns. An interruption, including an Async::TimeoutError, leaves
        # them, so the next flush delivers the interrupted state and counts
        # again; a staged event it interrupted is not delivered again, and
        # the rest stay staged.
        def flush
          return false if @delivering

          @delivering = Fiber.current
          delivered = false
          begin
            loop do
              state, *counts = @snapshot.call
              if state != @state
                deliver(:state_changed, state, counts, previous_state: @state)
                @state = state
              elsif (staged = @staged.shift)
                type, outcome, duration = staged
                deliver(type, state, counts, outcome: outcome, duration: duration)
              elsif counts != @counts
                deliver(:counts_changed, state, counts)
              else
                break
              end
              @counts = counts
              delivered = true
            end
          ensure
            @delivering = nil
          end
          delivered
        end

        private

        # Ignores the observer's StandardError, except an Async::TimeoutError:
        # that can be the delivering caller's own timeout, an interruption.
        def deliver(type, state, counts, previous_state: nil, outcome: nil, duration: nil)
          active, draining, pending_calls = counts
          event = ConnectionEvent.new(
            type: type, state: state, previous_state: previous_state, outcome: outcome, duration: duration,
            active: active, draining: draining, pending_calls: pending_calls, pending_bytes: 0
          )
          begin
            @observer.call(event)
          rescue ::Async::TimeoutError
            raise
          rescue StandardError
            nil
          end
        end
      end
    end
  end
end
