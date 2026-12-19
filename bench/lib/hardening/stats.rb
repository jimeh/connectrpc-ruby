# frozen_string_literal: true

require "json"
require_relative "../control"
require_relative "../engine"

module Bench
  module Hardening
    # One server process's counters and the HTTP/2 engines it runs. A side
    # thread rewrites its file every 200 ms, so a busy reactor delays the
    # numbers at most by the GVL.
    class Stats
      INTERVAL = 0.2
      LAG_TIMER = 0.05

      class << self
        attr_accessor :current
      end

      attr_accessor :handler_calls, :fallback_calls

      def initialize(directory)
        @path = File.join(directory, "#{Process.pid}.json")
        @handler_calls = @fallback_calls = 0
        @lag = 0.0
        @due = Bench.now
        @control_queue_max = @control_queue_full_writers = 0 if ControlQueue.installed
        Stats.current = self
      end

      # Call in the server's reactor.
      def start
        @due = Bench.now + (LAG_TIMER * 1e9)
        ::Async::Task.current.async(transient: true) { |task| tick(task) }
        Thread.new { loop { write && sleep(INTERVAL) } }
      end

      def control_queue(depth)
        @control_queue_max = depth if depth > @control_queue_max
      end

      def control_queue_full = @control_queue_full_writers += 1

      def write
        late
        File.write("#{@path}.new", JSON.generate(
                                     "at" => Bench.now, "h2_engine" => Engine.observed,
                                     "handler_calls" => @handler_calls, "fallback_calls" => @fallback_calls,
                                     "reactor_lag_max_ms" => @lag.round(1),
                                     "control_queue_max" => @control_queue_max,
                                     "control_queue_full_writers" => @control_queue_full_writers
                                   ))
        File.rename("#{@path}.new", @path)
      end

      private

      def tick(task)
        loop do
          task.sleep(LAG_TIMER)
          late
          @due = Bench.now + (LAG_TIMER * 1e9)
        end
      end

      # Also called off the reactor, to see a stall that has not ended.
      def late = @lag = [@lag, (Bench.now - @due) / 1e6].max
    end

    # Records the control writer's queue depth after each write, and how many
    # writers refused a frame because their queue was full. A revision or
    # engine without these exact methods is reported as not observed.
    module ControlQueue
      class << self
        attr_reader :installed

        def install
          internal = ::ConnectRPC::Async.const_get(:Internal)
          return unless internal.const_defined?(:ControlWriter, false)

          writer = internal.const_get(:ControlWriter)
          return unless %i[write stopped?].all? { |name| writer.public_method_defined?(name) } &&
                        writer.instance_method(:write).arity == instance_method(:write).arity

          writer.prepend(self)
          @installed = true
        end
      end

      # A running writer answers false at once only when its queue is full.
      # That also ends its connection, so a writer counts one time.
      def write(frame)
        running = !stopped?
        written = super
        stats = Stats.current
        return written unless stats

        stats.control_queue(@queue.size)
        if running && !@refused_when_full && written.resolved? && !written.value
          @refused_when_full = true
          stats.control_queue_full
        end
        written
      end
    end
  end
end
