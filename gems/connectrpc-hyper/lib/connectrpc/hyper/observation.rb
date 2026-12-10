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

      # A thread publishing `feed` to `observer`. `previous` is the
      # dispatcher this one replaces (a killed thread, or the parent's after
      # fork): the new one first republishes the current state.
      def self.start(feed, observer, previous)
        observation = new(feed, observer, previous&.state || :idle)
        republish = !previous.nil?
        thread = Thread.new do
          Thread.current.report_on_exception = false
          # A thread started by close inherits its deferred interrupts.
          Thread.handle_interrupt(Object => :immediate) { observation.run(republish: republish) }
        end
        thread.name = NAME
        [observation, thread]
      end

      # The last published state.
      attr_reader :state

      def initialize(feed, observer, state)
        @feed = feed
        @observer = observer
        @state = state
        @counts = nil
        @finished = false
      end

      # True once the final `closed` state was published.
      def finished? = @finished

      def run(republish:)
        batch = @feed.take(false) if republish
        loop do
          events, snapshot, last = batch || @feed.take(true)
          batch = nil
          publish(events, snapshot, republish: republish)
          republish = false
          next unless last

          @finished = true
          break
        end
      end

      private

      # FIFO events first, with the last published state, then the state or
      # the counts when they moved. A republication leads with the state.
      def publish(events, snapshot, republish:)
        state, *counts = snapshot
        transition(state, counts) if republish
        events.each { |type, outcome, duration| emit(type, counts, outcome: outcome, duration: duration) }
        if state != @state
          transition(state, counts)
        elsif counts != @counts
          emit(:counts_changed, counts)
        end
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
