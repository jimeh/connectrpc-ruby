# frozen_string_literal: true

require "connectrpc/metrics"

# A connection observer for specs: it forwards every event to core's
# ConnectionObserver with a Recorder, then records it. `gate`, if given,
# runs first on the observer thread.
class ObservedLog
  # A metrics recorder that keeps the last value of every series
  # ConnectionObserver sets, its counter totals and its samples.
  class Recorder
    def initialize
      @lock = Mutex.new
      @series = {}
      @totals = Hash.new(0)
      @samples = []
    end

    def increment(key, labels, by) = @lock.synchronize { @totals[[key, labels]] += by }
    def observe(key, labels, value) = @lock.synchronize { @samples << [key, labels, value] }
    def set(key, labels, value) = @lock.synchronize { @series[[key, labels]] = value }

    # [states whose gauge is 1, active, draining, pending calls].
    def gauges
      @lock.synchronize do
        states = @series.filter_map do |(key, labels), value|
          labels.fetch(:state).to_sym if key == :client_connection_state && value == 1
        end
        [states, series(:client_connections, "active"), series(:client_connections, "draining"),
         series(:client_pending_calls)]
      end
    end

    # Attempt totals by outcome label.
    def attempts
      @lock.synchronize do
        @totals.filter_map do |(key, labels), total|
          [labels.fetch(:outcome), total] if key == :client_connection_attempts_total
        end.to_h
      end
    end

    private

    def series(key, state = nil)
      @series.find { |(name, labels), _| name == key && (state.nil? || labels[:state] == state) }&.last
    end
  end

  attr_reader :recorder

  def initialize(gate: nil)
    @recorder = Recorder.new
    @metrics = ConnectRPC::Metrics::ConnectionObserver.new(
      recorder: @recorder, definitions: ConnectRPC::Metrics::Definitions.new, transport: "hyper"
    )
    @metrics.publish_state
    @gate = gate
    @events = []
    @lock = Mutex.new
    @changed = ConditionVariable.new
  end

  def call(event)
    @gate&.call(event)
    @metrics.call(event)
    @lock.synchronize do
      @events << event
      @changed.broadcast
    end
  end

  def events = @lock.synchronize { @events.dup }
  def of(type) = events.select { |event| event.type == type }
  def outcomes(type) = of(type).map(&:outcome)

  # Waits until the block, given the events so far, is truthy; returns the
  # events. Reports the label and the last events on timeout.
  def wait(label, timeout: 10)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
    @lock.synchronize do
      loop do
        return @events.dup if yield(@events)

        remaining = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
        raise "Timed out waiting for #{label}; last events: #{@events.last(6).map(&:to_h)}" if remaining <= 0

        @changed.wait(@lock, remaining)
      end
    end
  end

  # Waits until the last event shows `state` and the counts
  # [active, draining, pending calls].
  def settle(state, counts = [0, 0, 0], timeout: 10)
    wait("#{state} with counts #{counts}", timeout: timeout) do |events|
      last = events.last
      last && [last.state, last.active, last.draining, last.pending_calls] == [state, *counts]
    end
  end
end
