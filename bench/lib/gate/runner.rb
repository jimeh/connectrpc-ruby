# frozen_string_literal: true

require "time"
require_relative "../environment"
require_relative "evidence"
require_relative "store"

module Bench
  module Gate
    # Measures the blocks that are not complete, one at a time and in order. A
    # block's passes count only together, so one that fails ends the block's
    # attempt, and the next attempt measures all of them. It does not stop the
    # next block. An Interrupt stops the running tool, records its unit as
    # interrupted and goes on to the caller.
    class Runner
      # A tool stops its own sides on SIGTERM, and renders what it has.
      STOP_S = 60
      # How often the runner looks whether a tool has begun its results.
      NOTICE_S = 0.5

      # command: unit and results directory => [command, environment].
      # problem: unit and evidence file => why it does not count, or nil.
      # source: the checkout's current state, as Store.source gives it.
      def initialize(store, command: store.plan.method(:command), problem: nil, source: Store.method(:source),
                     log: $stderr)
        @store = store
        @plan = store.plan
        @command = command
        @problem = problem || method(:refusal)
        @source = source
        @log = log
      end

      # True when every block is complete.
      def run
        pending = @plan.blocks.reject { |block| @store.current(block) }
        say("#{@plan.blocks.size - pending.size} of #{@plan.blocks.size} blocks are complete")
        pending.each_with_index do |block, index|
          say("[#{index + 1}/#{pending.size}] #{block.id}")
          attempt = @store.start(block)
          block.units.all? { |unit| measure(attempt, unit) }
        end
        @plan.blocks.all? { |block| @store.current(block) }
      end

      private

      def say(message) = @log&.puts(message)
      def now = Time.now.utc.iso8601

      def refusal(unit, path)
        Evidence.new(unit, path, source: @store.data["source"], cpus: @plan.cpus(unit)).problem
      end

      # True when the unit passed.
      def measure(attempt, unit)
        @store.check_source(@source.call)
        @store.update(attempt, unit, status: "running", engine: unit.engine, started_at: now,
                                     load_start: Environment.load_average)
        outcome = { status: "interrupted" }
        outcome = supervise(attempt, unit)
        say("#{unit.id} (#{unit.engine}): #{outcome.values_at(:status, :problem).compact.join(', ')}")
        outcome[:status] == "passed"
      ensure
        Thread.handle_interrupt(Object => :never) do
          if outcome
            @store.seal(attempt, unit)
            @store.update(attempt, unit, **outcome, ended_at: now, load_end: Environment.load_average)
          end
        end
      end

      def supervise(attempt, unit)
        file = @store.evidence(attempt, unit)
        status = execute(unit, *@command.call(unit, @store.results(attempt, unit))) do
          @store.update(attempt, unit, results: true) if !attempt.state(unit)["results"] && File.exist?(file)
        end
        problem = rejected(unit, status, file)
        problem ? { status: "failed", problem: problem } : { status: "passed" }
      end

      # Why the unit does not count, or nil.
      def rejected(unit, status, file)
        return status.exited? ? "exit #{status.exitstatus}" : "signal #{status.termsig}" unless status.success?
        return "no results" unless File.exist?(file)

        changed = @store.changes(@source.call)
        changed ? "the source changed while it ran (#{changed})" : @problem.call(unit, file)
      end

      # Yields while the tool runs. What the block records then holds even if
      # this process is killed.
      def execute(unit, command, environment)
        waiter = nil
        Thread.handle_interrupt(Object => :never) do
          pid = Process.spawn(environment, *command, chdir: ROOT, in: File::NULL, pgroup: true,
                                                     @store.lock => @store.lock)
          waiter = Process.detach(pid)
        end
        yield until waiter.join(NOTICE_S)
        waiter.value
      ensure
        Thread.handle_interrupt(Object => :never) { stop(unit, waiter) } if waiter&.alive?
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
