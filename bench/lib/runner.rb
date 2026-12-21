# frozen_string_literal: true

require "fileutils"
require "json"
require_relative "environment"
require_relative "fleet_executor"
require_relative "histogram"
require_relative "ledger"
require_relative "matrix"
require_relative "order"
require_relative "reconcile"
require_relative "supervisor"

module Bench
  # Runs selected groups round by round (docs/plans/benchmarks.md, D6) and
  # writes every record to results.jsonl: the run environment, then per run
  # its run, side and process environment records, per group a group record,
  # each open-loop calibration, and a final supervisor record. Each group
  # runs all of its rounds before the next group starts. With several Rubies,
  # every group runs on the first Ruby, then on the next; each record names
  # its Ruby, and nothing (calibrations included) carries across Rubies.
  #
  # Per-call records, ledgers, connection and dial lists and raw stderr stay
  # in a work directory beside the results directory, never inside it, and
  # are removed once reconciled; results.jsonl carries their counts and the
  # reconciliation's aggregates, so a record's size never grows with the
  # call count, and an abrupt kill leaves nothing unsanitized in a directory
  # someone may commit.
  class Runner
    FIRST_CALL_PROCESSES = 20
    OPEN_RATES_FROM = :slowest

    attr_reader :status

    # Side record keys whose values grow with the call count; their lists
    # stay in the work directory and the record keeps a count.
    LISTS = %w[connections dials held].freeze
    # D3: the entry declares its evidence. A Go reference pairs ports, a
    # Ruby client has only the server's ledger, and the Falcon host's and
    # the phase 2 hosts' runs use the Go driver's dials (hosts add their
    # lifetime request totals).
    EVIDENCE = { reference: "port-paired", client: "server-side", server: "driver-side",
                 host: "driver-side" }.freeze

    # sides: a Sides (or a stub factory with #run, #first_call and
    # #with_yjit) for this Ruby, or { Ruby version => sides } in run order.
    # settings: the run-level settings record. work_root: where per-run work
    # directories go, by default vendor/bench/.work/<results directory name>
    # beside the results directory.
    # fleet_timing: the warm-up and window to use in every fleet group (D10)
    # in place of its own.
    # SIGTERM interrupts a run like SIGINT. The trap queues the Interrupt on
    # the main thread rather than raising from the handler, so it waits out
    # the supervisor's Thread.handle_interrupt sections (spawn through
    # registration, cleanup) like the default signal handlers do.
    def self.trap_term
      trap("TERM") { Thread.main.raise(Interrupt, "SIGTERM") }
    end

    def initialize(groups:, sides:, out:, settings:, timing: Timing.default, seed: 1, rounds: 3, primary_rounds: 5,
                   first_call_processes: FIRST_CALL_PROCESSES, log: $stderr, environment: nil, work_root: nil,
                   fleet_timing: {})
      @groups = order_groups(groups)
      @rubies = sides.is_a?(Hash) ? sides : { RUBY_VERSION => sides }
      @out = out
      @work_root = work_root || File.join(File.dirname(out), ".work", File.basename(out))
      @settings = settings
      @timing = timing
      @fleet_timing = fleet_timing
      @seed = seed
      @rounds = rounds
      @primary_rounds = primary_rounds
      @first_call_processes = first_call_processes
      @log = log
      @environment = environment
      @status = "passed"
      @ruby_records = []
    end

    def results_path = File.join(@out, "results.jsonl")

    # A signal (SIGINT, SIGTERM) reaching the runner marks the run
    # interrupted, and any other exception marks it aborted, with the reason;
    # the supervisor record is written either way and the exception goes on.
    def run
      started = Bench.now
      FileUtils.mkdir_p(@out)
      @file = File.open(results_path, "w")
      write(@environment || Environment.run(machine: @settings["machine"], settings: @settings))
      @rubies.each { |ruby, sides| run_ruby(ruby, sides) }
    rescue SignalException => e
      stopped("interrupted", e)
      raise
    rescue Exception => e # rubocop:disable Lint/RescueException
      stopped("aborted", e)
      raise
    ensure
      Thread.handle_interrupt(Object => :never) do
        if @file
          record = { "type" => "supervisor", "status" => @status, "groups" => @groups.size, "rubies" => @ruby_records,
                     "elapsed_s" => elapsed(started) }
          record["reason"] = @reason if @reason
          write(record)
          @file.close
        end
        FileUtils.rm_rf(@work_root)
      end
    end

    private

    def elapsed(started) = ((Bench.now - started) / 1e9).round(3)

    def stopped(status, error)
      @status = status
      @reason = error.is_a?(SignalException) ? error.message : "#{error.class}: #{error.message}"
      @ruby_records.last["status"] = status if @ruby_records.last
    end

    # Every group on one Ruby, with its own calibrations and first rounds.
    def run_ruby(ruby, sides)
      @ruby = ruby
      @sides = sides
      @calibrations = {}
      @first_rounds = Hash.new { |hash, key| hash[key] = [] }
      record = { "ruby" => ruby, "status" => "passed", "groups" => @groups.size }
      @ruby_records << record
      started = Bench.now
      @groups.each { |group| record["status"] = "failed" if run_group(group) != "passed" }
    ensure
      record["elapsed_s"] = elapsed(started) if started
    end

    # Calibration groups run before the open-loop groups they calibrate.
    def order_groups(groups)
      open, closed = groups.partition { |group| group.loop == :open }
      closed + open
    end

    def write(record)
      @file.write("#{JSON.generate(Sanitize.deep(record))}\n")
      @file.flush
    end

    def say(message) = @log&.puts(message)

    def run_group(group)
      started = Bench.now
      rounds = group.primary ? @primary_rounds : @rounds
      ids = group.entries.map(&:id)
      order = Order.rounds(ids, rounds: rounds, seed: @seed, pairs: group.pairs, salt: group.id)
      record = { "type" => "group", "ruby" => @ruby, "group" => group.id, "kind" => group.kind.to_s, "rounds" => rounds,
                 "order" => order, "primary" => group.primary, "pairs" => group.pairs, "demo" => group.demo,
                 **references(group) }
      loop_config = group.loop == :open ? open_config(group) : {}
      if loop_config.nil?
        record.merge!("status" => "failed",
                      "failure" => "calibration from #{group.calibration} failed: " \
                                   "#{@calibrations.dig(group.calibration, 'failure')}")
      else
        statuses = order.each_with_index.flat_map do |row, round|
          row.each_with_index.map do |id, position|
            run_entry(group, group.entries.find { |entry| entry.id == id }, round + 1, position + 1, loop_config)
          end
        end
        record["status"] = statuses.all?("passed") ? "passed" : "failed"
      end
      @status = "failed" if record["status"] != "passed"
      write(record.merge("elapsed_s" => elapsed(started)))
      record["status"]
    end

    # D5: a group's own Go references, or for a YJIT group those of the
    # YJIT-off group it shares them with, for the topologies it uses.
    def references(group)
      if group.references.any?
        { "references" => group.references.map(&:id), "reference_source" => group.id }
      elsif group.reference_from
        { "references" => Matrix.references_for(group.ruby_entries).map(&:id),
          "reference_source" => group.reference_from }
      else
        { "references" => [] }
      end
    end

    def sides_for(group) = group.yjit ? @sides.with_yjit : @sides

    def run_entry(group, entry, round, position, loop_config, purpose: nil)
      work = File.join(@work_root, "#{group.id}-r#{round}-#{entry.id.tr(':+', '__')}")
      FileUtils.mkdir_p(work)
      result = guarded_execute(group, entry, work, loop_config)
      records(group, entry, round, position, result, loop_config, purpose)
      @first_rounds[group.id] << [entry, result] if round == 1
      say(progress(group, entry, round, position, result))
      result["status"]
    ensure
      FileUtils.rm_rf(work)
    end

    # A StandardError outside the executor (building the sides, say) fails
    # this run, naming the supervisor, and the next run goes ahead.
    def guarded_execute(group, entry, work, loop_config)
      started = Bench.now
      execute(group, entry, work, loop_config)
    rescue StandardError => e
      { "status" => "failed", "failure" => { "side" => "supervisor", "kind" => "error",
                                             "message" => "#{e.class}: #{e.message}" },
        "elapsed_s" => elapsed(started) }
    end

    def execute(group, entry, work, loop_config)
      sides = sides_for(group)
      reconcile = ->(schedule, dir) { reconcile(group, entry, schedule, dir) }
      id = "#{group.id} #{entry.id}"
      executor = if group.loop == :first_call
                   server, client = sides.first_call(group, entry, work)
                   FirstCallExecutor.new(processes: @first_call_processes, id: id, work: work, server: server,
                                         client: client, timing: @timing, reconcile: reconcile)
                 elsif group.fleet
                   server, client = sides.run(group, entry, work: work, loop_config: loop_config)
                   FleetExecutor.new(parameters: Fleet.parameters(group.fleet, entry), id: id, work: work,
                                     server: server, client: client, timing: timing_for(group))
                 else
                   server, client = sides.run(group, entry, work: work, loop_config: loop_config)
                   RunExecutor.new(id: id, work: work, server: server, client: client, timing: @timing,
                                   reconcile: reconcile)
                 end
      executor.execute
      executor.result
    end

    # A fleet group has its own warm-up and window (D10).
    def timing_for(group)
      @timing.with(**group.fleet.to_h.slice(:warmup, :window), **@fleet_timing)
    end

    def reconcile(group, entry, schedule, work)
      Reconcile.for_run(schedule: schedule, work: work, connections_model: entry.connections, rule: group.rule,
                        http: entry.http == "1.1" ? 1 : 2, evidence: EVIDENCE.fetch(entry.kind),
                        host_totals: entry.kind == :host)
    end

    def records(group, entry, round, position, result, loop_config, purpose)
      common = { "ruby" => @ruby, "group" => group.id, "entry" => entry.id, "round" => round, "position" => position }
      common["purpose"] = purpose if purpose
      run = common.merge("type" => "run", "kind" => entry.kind.to_s, "variant" => entry.variant, "tls" => entry.tls,
                         "http" => entry.http, "connections" => entry.connections.to_s, "patched" => entry.patched,
                         "group_kind" => group.kind.to_s, "protocol" => group.protocol, "payload" => group.payload,
                         "concurrency" => group.concurrency, "loop" => group.loop.to_s, "rule" => group.rule.to_s,
                         "yjit" => group.yjit, "timeslice" => group.timeslice, "loop_config" => loop_config)
      run["engine"] = result["engine"]
      run["engine_role"] = result["engine_role"] if result["engine_role"]
      run["fleet"] = Fleet.parameters(group.fleet, entry) if group.fleet
      run.merge!(result.slice("status", "failure", "failures", "schedule", "reconcile", "elapsed_s", "survivors"))
      run["prepared"] = result.select { |key, _| key.start_with?("prepared_") }
      run["quiescent_rss_kb"] = result.select { |key, _| key.start_with?("quiescent_rss_kb_") }
      run["logs"] = result["logs"] if result["status"] != "passed"
      write(run)
      result.fetch("sides", {}).each do |role, side|
        write(common.merge("type" => "side", "role" => role, **counted(side.except("samples")),
                           "samples" => side["samples"]))
      end
      result.fetch("environments", {}).each do |role, environment|
        write(common.merge("type" => "process_environment", "role" => role, "environment" => environment))
      end
    end

    def counted(side) = side.to_h { |key, value| [key, LISTS.include?(key) && value.is_a?(Array) ? value.size : value] }

    def progress(group, entry, round, position, result)
      detail = result["failure"] ? " #{result['failure']['side']}: #{result['failure']['message']}" : ""
      throughput = result.dig("sides", "client", "throughput")
      rate = throughput ? format(" %.0f calls/s", throughput) : fleet_progress(result)
      "Ruby #{@ruby} #{group.id} round #{round} position #{position} #{entry.id}: #{result['status']}#{rate}#{detail}"
    end

    def fleet_progress(result)
      figures = result.dig("reconcile", "figures") || {}
      name = %w[completion reconnect].find { |key| figures[key] }
      name ? format(" #{name} %.1f ms", figures[name]["median"] / 1e6) : ""
    end

    # Open loop runs at a fraction of the slowest plaintext Ruby variant's
    # first-round throughput in the calibration group, with each call's
    # deadline max(1 s, 10 x the largest calibration latency) and the worker
    # pool Matrix.open_pool sets. Nil when the calibration failed.
    def open_config(group)
      calibration = @calibrations[group.calibration] ||= calibrate(Matrix.find(group.calibration), group)
      return nil unless calibration["status"] == "passed"

      { "rate" => (calibration["slowest"] * group.rate).round(3), "deadline_s" => calibration["deadline_s"],
        "rate_fraction" => group.rate, **Matrix.open_pool(group) }
    end

    # A calibration entry counts only when its run passed, completed calls
    # in the window and recorded a latency; otherwise the calibration fails
    # with the first failing entry and its reason, and so do the open-loop
    # groups it calibrates.
    def calibrate(source, group)
      entries = source.ruby_entries.reject(&:tls).select do |entry|
        group.ruby_entries.any? { |open| open.variant == entry.variant }
      end
      results = calibration_results(source, entries)
      record = { "type" => "calibration", "ruby" => @ruby, "group" => source.id, "for" => group.id, "entries" => {} }
      results.each do |entry, result|
        record["entries"][entry.id] = { "status" => result["status"],
                                        "completed" => result.dig("sides", "client", "completed"),
                                        "throughput" => result.dig("sides", "client", "throughput"),
                                        "max_latency_ns" => result.dig("sides", "client", "histogram", "max") }
      end
      failure = calibration_failure(entries, results, record["entries"])
      if failure
        record.merge!("status" => "failed", "failure" => failure)
      else
        slowest = record["entries"].values.map { |entry| entry["throughput"] }.min
        longest = record["entries"].values.map { |entry| entry["max_latency_ns"] }.max
        record.merge!("status" => "passed", "slowest" => slowest, "deadline_s" => [1.0, longest * 10 / 1e9].max)
      end
      write(record)
      record
    end

    def calibration_failure(entries, results, figures)
      return "no plaintext Ruby entry to calibrate from" if entries.empty?

      missing = entries.map(&:id) - figures.keys
      return "#{missing.first} has no calibration run" unless missing.empty?

      results.each do |entry, result|
        figure = figures.fetch(entry.id)
        if result["status"] != "passed"
          detail = result["failure"] && "#{result['failure']['side']}: #{result['failure']['message']}"
          return "#{entry.id} #{result['status']}#{" (#{detail})" if detail}"
        end
        return "#{entry.id} completed no calls in the window" unless figure["completed"].to_i.positive?
        return "#{entry.id} recorded no latency" unless figure["max_latency_ns"]
      end
      nil
    end

    # The calibration group's first round when it already ran here, else one
    # calibration run of each plaintext Ruby entry.
    def calibration_results(source, entries)
      done = @first_rounds[source.id].to_h.slice(*entries).to_a
      return done if done.size == entries.size

      entries.each_with_index.map do |entry, index|
        work = File.join(@work_root, "calibration-#{source.id}-#{entry.id}")
        FileUtils.mkdir_p(work)
        result = guarded_execute(source, entry, work, {})
        records(source, entry, 1, index + 1, result, {}, "calibration")
        say("calibration #{progress(source, entry, 1, index + 1, result)}")
        FileUtils.rm_rf(work)
        [entry, result]
      end
    end
  end
end
