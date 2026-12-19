# frozen_string_literal: true

require_relative "fleet_client_side"

module Bench
  # The measured Ruby client of the memory runs that live in one reactor
  # (docs/plans/benchmarks.md, D10): idle connections, or held server streams.
  # The whole side runs inside the adapter's reactor, on its one thread, with
  # only the meter on another. Connections and streams open one after another
  # before the schedule, so a burst of opening fibers adds nothing to the
  # memory that is left to measure.
  #
  # Beside FleetClientSide's adapter methods, a connection set has:
  #
  #   hold(server, id, buffer, stream) -> opens one server stream and reports to
  #     the Stream below. Returns once the stream has a message or has ended.
  #   cancel -> cancels every stream and waits until they have ended, or long
  #     enough to know that one does not
  class FleetReactorSide < FleetClientSide
    # One held stream as its client saw it.
    class Stream
      def initialize(index, pattern)
        @index = index
        @pattern = pattern
        @messages = 0
        @ended = 0
      end

      def message(payload)
        @invalid ||= Check.payload(@pattern, @index + 1, @messages, payload)
        @messages += 1
      end

      def ended(outcome, detail = nil)
        @outcome = outcome
        @detail = detail
        @ended = Bench.now
      end

      def open? = @messages.positive? && @ended.zero?

      def to_h
        { "stream" => @index, "messages" => @messages, "ended" => @ended, "outcome" => @outcome,
          "detail" => @detail, "invalid" => @invalid }.compact
      end
    end

    private

    def start_threads(_count)
      @records = [+"".b]
      @threads = []
      @streams = []
    end

    def prime = @state == "streams" ? open_streams : super

    def broadcast(number, connections, servers)
      buffer = @pattern.buffer
      started = Bench.now
      servers.each { |server| perform(@records.first, buffer, connections, number, server, started) }
    end

    def open_streams
      buffer = @pattern.buffer
      stream_indexes.each do |index|
        @streams << stream(index)
        id = index + 1
        @connections.hold(server(index), id, @pattern.fill(buffer, id), @streams.last)
      end
    end

    def stream_indexes = (@plant == "miss" ? 1 : 0)...@config.fetch("streams")
    def stream(index) = Stream.new(index, @pattern)
    def server(index) = Fleet.stream_server(index, @config)

    def gauges = @state == "streams" ? super.merge("streams" => @streams.count(&:open?)) : super

    def finish
      @meter.join
      if @state == "streams"
        @connections.cancel
        File.write(@config.fetch("streams_path"), JSON.generate(@streams.map(&:to_h)))
      end
      super
    end
  end
end
