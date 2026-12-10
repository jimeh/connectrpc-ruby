# frozen_string_literal: true

module ConnectRPC
  module Hyper
    # A connection observation, as Async's ConnectionEvent without
    # pending_bytes. It carries counts and classifications only: no
    # addresses, certificates, payloads, URLs or exception text.
    ConnectionEvent = Data.define(:type, :state, :previous_state, :outcome, :duration, :active, :draining,
                                  :pending_calls)

    # Delivers one driver's connection observations to the observer on its
    # own thread. It holds the native feed and the observer, never the
    # transport or its driver, so a transport whose observer does not
    # reference it can still be garbage collected.
    class Observation
      NAME = "connectrpc-hyper observer"
      ZERO = [0, 0, 0].freeze

      # A thread publishing `feed` to `observer`. `previous` is the
      # observation this one replaces. After `fork`, it is the parent's (or
      # nil), and the thread first publishes the child's reset to `idle`
      # with zero counts; a nil `feed` then publishes `closed` and ends,
      # for a child closed before it built a driver. Otherwise `previous` is
      # a killed thread's: the thread first republishes the current state,
      # then the events that thread had not delivered.
      def self.start(feed, observer, previous, fork:)
        observation = new(feed, observer, previous, fork)
        thread = Thread.new do
          Thread.current.report_on_exception = false
          # A fresh fiber, so the observer never sees (or keeps alive) the
          # fiber storage of the call that started the thread.
          Fiber.new(storage: {}) do
            # A thread started by close inherits its deferred interrupts.
            Thread.handle_interrupt(Object => :immediate) { observation.run }
          end.resume
        end
        thread.name = NAME
        [observation, thread]
      end

      # The last published state: nil before a forked child's reset when
      # the parent published none.
      attr_reader :state

      # Events taken from the feed and not yet handed to the observer. A
      # restart takes them over from the killed thread.
      attr_reader :undelivered

      def initialize(feed, observer, previous, fork)
        @feed = feed
        @observer = observer
        @counts = nil
        @finished = false
        @republish = !fork && !previous.nil?
        @reset = fork || (@republish && previous.resetting?)
        @state = previous ? previous.state : (:idle unless fork)
        @undelivered = @republish ? previous.undelivered : []
      end

      # True once the final `closed` state was published.
      def finished? = @finished

      # True until a forked child's reset was handed to the observer.
      def resetting? = @reset

      def run
        reset
        return finish(:closed) unless @feed

        wait = !@republish
        wait = true until deliver(wait)
      end

      private

      def reset
        return unless @reset

        @reset = false
        transition(:idle, ZERO)
      end

      # Takes one batch and publishes it; true once it published the final
      # state. No branch or return separates the take from storing its
      # events, so CRuby checks no interrupt between them: a killed thread
      # leaves them undelivered, not lost.
      def deliver(wait)
        events, snapshot, last = @feed.take(wait)
        @undelivered.concat(events)
        publish(snapshot, republish: !wait)
        @finished = last
      end

      # The undelivered events first, with the last published state, then
      # the state or the counts when they moved. A republication leads with
      # the state.
      def publish(snapshot, republish:)
        state, *counts = snapshot
        transition(state, counts) if republish
        emit_undelivered(counts)
        if state != @state
          transition(state, counts)
        elsif counts != @counts
          emit(:counts_changed, counts)
        end
      end

      # Each event leaves the queue before the observer gets it, so a thread
      # killed in the observer delivers it at most once.
      def emit_undelivered(counts)
        while (event = @undelivered.shift)
          type, outcome, duration = event
          emit(type, counts, outcome: outcome, duration: duration)
        end
      end

      def finish(state)
        transition(state, ZERO)
        @finished = true
      end

      def transition(state, counts)
        previous = @state
        @state = state
        emit(:state_changed, counts, previous_state: previous)
      end

      # An event in the last published state with `counts`.
      def emit(type, counts, previous_state: nil, outcome: nil, duration: nil)
        @counts = counts
        active, draining, pending_calls = counts
        @observer.call(ConnectionEvent.new(type: type, state: @state, previous_state: previous_state, outcome: outcome,
                                           duration: duration, active: active, draining: draining,
                                           pending_calls: pending_calls))
      rescue StandardError
        nil
      end
    end
  end
end
