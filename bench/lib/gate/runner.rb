# frozen_string_literal: true

require "time"
require_relative "../environment"
require_relative "store"

module Bench
  module Gate
    # Runs the units that are not complete, one at a time and in order. A
    # failed unit does not stop the next one. An Interrupt stops the running
    # tool, records its unit as interrupted and goes on to the caller.
    class Runner
      # A tool stops its own sides on SIGTERM, and renders what it has.
      STOP_S = 60

      # command: unit and results directory => [command, environment].
      # source: the repository's current revision and state.
      def initialize(store, units, command:, source: -> { Environment.git }, log: $stderr)
        @store = store
        @units = units
        @command = command
        @source = source
        @log = log
      end

      # True when every unit is complete.
      def run
        @store.locked do |lock|
          pending = @units.reject { |unit| @store.complete?(unit) }
          say("#{@units.size - pending.size} of #{@units.size} units are complete")
          pending.each_with_index do |unit, index|
            @store.check_source(@source.call)
            say("[#{index + 1}/#{pending.size}] #{unit.id} (#{unit.engine})")
            say("#{unit.id}: #{measure(unit, lock)}")
          end
        end
        @units.all? { |unit| @store.complete?(unit) }
      end

      private

      def say(message) = @log&.puts(message)
      def now = Time.now.utc.iso8601

      def measure(unit, lock)
        @store.clear(unit)
        @store.update(unit, status: "running", engine: unit.engine, started_at: now, ended_at: nil, exit_status: nil,
                            load_start: Environment.load_average, load_end: nil)
        outcome = { status: "interrupted" }
        outcome = supervise(unit, lock)
        outcome[:status]
      ensure
        Thread.handle_interrupt(Object => :never) do
          @store.update(unit, **outcome, ended_at: now, load_end: Environment.load_average) if outcome
        end
      end

      def supervise(unit, lock)
        command, environment = @command.call(unit, @store.results(unit))
        waiter = nil
        begin
          Thread.handle_interrupt(Object => :never) do
            pid = Process.spawn(environment, *command, chdir: ROOT, in: File::NULL, pgroup: true, lock => lock)
            waiter = Process.detach(pid)
          end
          status = waiter.value
        ensure
          Thread.handle_interrupt(Object => :never) { stop(unit, waiter) } if waiter&.alive?
        end
        passed = status.success? && File.exist?(@store.evidence(unit))
        { status: passed ? "passed" : "failed", exit_status: status.exitstatus || "signal #{status.termsig}" }
      end

      def stop(unit, waiter)
        say("Stopping #{unit.id}")
        Process.kill("TERM", -waiter.pid)
        return if waiter.join(STOP_S)

        say("#{unit.id} did not stop within #{STOP_S} s; killing it")
        Process.kill("KILL", -waiter.pid)
        waiter.join
      rescue Errno::ESRCH
        nil
      end
    end
  end
end
