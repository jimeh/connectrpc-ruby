# frozen_string_literal: true

module Bench
  # The open streams of a held fleet run (docs/plans/benchmarks.md, D10),
  # keyed by client and generation. A handler registers its stream, waits on
  # the stream's queue and removes its own registration when it ends, so a
  # late cleanup never drops the stream that replaced it.
  class FleetHub
    # One open stream. opened is when its handler registered it.
    Registration = Data.define(:client, :generation, :queue, :opened) do
      def push(message)
        queue << message
        true
      rescue ClosedQueueError
        false
      end

      def pop = queue.pop
      def close = queue.close
    end

    # Every registration so far, as [client, generation, opened].
    attr_reader :log

    def initialize
      @lock = Mutex.new
      @streams = {}.compare_by_identity
      @current = {}
      @log = []
    end

    def register(client, generation)
      registration = Registration.new(client, generation, Thread::Queue.new, Bench.now)
      @lock.synchronize do
        @streams[registration] = true
        @current[[client, generation]] = registration
        @log << [client, generation, registration.opened]
      end
      registration
    end

    def remove(registration)
      @lock.synchronize do
        @streams.delete(registration)
        key = [registration.client, registration.generation]
        @current.delete(key) if @current[key].equal?(registration)
        @emptied << true if @emptied && stale_locked.zero?
      end
    end

    def find(client, generation) = @lock.synchronize { @current[[client, generation]] }

    # One registration per client of the generation, in client order.
    def all(generation)
      @lock.synchronize { @current.values.select { |entry| entry.generation == generation }.sort_by(&:client) }
    end

    # Clients with a stream, and open streams.
    def counts
      @lock.synchronize { [@streams.each_key.map(&:client).uniq.size, @streams.size] }
    end

    # Waits until no stream of another generation is open, for at most
    # timeout seconds. Returns how many still are.
    def wait_for_only(generation, timeout)
      emptied = @lock.synchronize do
        @only = generation
        return 0 if stale_locked.zero?

        @emptied = Thread::Queue.new
      end
      emptied.pop(timeout: timeout)
      @lock.synchronize do
        @emptied = nil
        stale_locked
      end
    end

    # Ends every stream: its handler sends what is queued and returns.
    def close = @lock.synchronize { @streams.each_key(&:close) }

    private

    def stale_locked = @streams.each_key.count { |entry| entry.generation != @only }
  end
end
