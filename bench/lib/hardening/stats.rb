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
        if ControlQueue.installed
          @control_queue_max = 0
          @control_queue_full_ports = []
        end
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

      def control_queue_full(port) = @control_queue_full_ports += [port]

      def write
        late
        File.write("#{@path}.new", JSON.generate(
                                     "at" => Bench.now, "h2_engine" => Engine.observed,
                                     "handler_calls" => @handler_calls, "fallback_calls" => @fallback_calls,
                                     "reactor_lag_max_ms" => @lag.round(1),
                                     "control_queue_max" => @control_queue_max,
                                     "control_queue_full_ports" => @control_queue_full_ports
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

    # Records the control writer's queue depth after each write, and the peer's
    # port of each connection whose writer refused a frame because its queue was
    # full. A revision or engine without these exact methods is reported as not
    # observed.
    module ControlQueue
      class << self
        attr_reader :installed

        def install
          internal = ::ConnectRPC::Async.const_get(:Internal)
          return unless internal.const_defined?(:ControlWriter, false)

          writer = internal.const_get(:ControlWriter)
          return unless %i[write stopped?].all? { |name| writer.public_method_defined?(name) } &&
                        writer.instance_method(:write).arity == instance_method(:write).arity &&
                        internal.const_get(:Resource).public_method_defined?(:raw)

          writer.prepend(self)
          @installed = true
        end
      end

      # A running writer answers false at once only when its queue is full.
      # That also ends its connection, so a writer counts one time, and its
      # port is read before.
      def write(frame)
        running = !stopped?
        @peer_port ||= peer_port
        written = super
        stats = Stats.current
        return written unless stats

        stats.control_queue(@queue.size)
        if running && !@refused_when_full && written.resolved? && !written.value
          @refused_when_full = true
          stats.control_queue_full(@peer_port)
        end
        written
      end

      private

      def peer_port
        @resource.raw.remote_address.ip_port
      rescue SystemCallError, IOError
        nil # the peer is gone already
      end
    end
  end
end
