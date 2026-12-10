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
          # The delivery in progress, kept if the observer does not return.
          @uncertain = nil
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
        # returns. An interrupted delivery may still have reached the
        # observer, so the next flush repeats the current state, from the
        # interrupted one, or the current counts, even when they equal the
        # last delivered ones. A repeated state that the observer already
        # saw counts as one more state change in ConnectRPC::Metrics. A
        # staged event that was interrupted is not delivered again, and the
        # rest stay staged.
        def flush
          return false if @delivering

          @delivering = Fiber.current
          delivered = false
          begin
            loop do
              state, *counts = @snapshot.call
              repeat, repeat_state = @uncertain
              if state != @state || repeat == :state_changed
                previous = repeat == :state_changed ? repeat_state : @state
                @uncertain = [:state_changed, state]
                deliver(:state_changed, state, counts, previous_state: previous)
                @state = state
              elsif (staged = @staged.shift)
                type, outcome, duration = staged
                @uncertain = [type]
                deliver(type, state, counts, outcome: outcome, duration: duration)
              elsif counts != @counts || repeat
                @uncertain = [:counts_changed]
                deliver(:counts_changed, state, counts)
              else
                break
              end
              @uncertain = nil
              @counts = counts
              delivered = true
            end
          ensure
            @delivering = nil
          end
          delivered
        end

        private

        # Ignores every StandardError the observer raises, including an
        # Async::TimeoutError, as ConnectionManager#emit does.
        def deliver(type, state, counts, previous_state: nil, outcome: nil, duration: nil)
          active, draining, pending_calls = counts
          event = ConnectionEvent.new(
            type: type, state: state, previous_state: previous_state, outcome: outcome, duration: duration,
            active: active, draining: draining, pending_calls: pending_calls, pending_bytes: 0
          )
          begin
            @observer.call(event)
          rescue StandardError
            nil
          end
        end
      end
    end
  end
end
