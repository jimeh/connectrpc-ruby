# frozen_string_literal: true

require "fileutils"
require "json"
require "rbconfig"
require "shellwords"
require "time"

# Supervises the core property-test campaign (docs/plans/fuzzing.md D4 and
# D8). The worker is RSpec over every spec/fuzz_*_spec.rb with
# spec/support/fuzz/campaign.rspec, run in its own process group with a
# recorded seed and a large case count. The worker appends a start and a
# finish record around every case to progress.jsonl; the supervisor reads
# them as they arrive. A case that started without finishing within the stall
# deadline is ended by killing the group, and the run deadline kills the group
# whatever the worker is doing. Either way the supervisor appends its own
# record to campaign.jsonl and renders summary.md, naming the case that was
# running and how to replay it. A worker that exits 0 still fails when its
# records show a failed or aborted property, no property that executed a case
# or, unfiltered, a declared property that did not. Console output never
# blocks the worker or the report. Arguments go to RSpec.
#   ruby scripts/fuzz_campaign.rb [RSPEC ARGS...]
#
# With --lane hyper it runs connectrpc-hyper's Rust properties instead; see
# scripts/fuzz_campaign_hyper.rb.
#   ruby scripts/fuzz_campaign.rb --lane hyper [TEST BINARY ARGS...]
#
# With --lane async it runs the Async package's property specs under the
# Async bundle; see scripts/fuzz_campaign_async.rb.
#   ruby scripts/fuzz_campaign.rb --lane async [RSPEC ARGS...]
module FuzzCampaign
  ROOT = File.expand_path("..", __dir__)
  OPTIONS = "spec/support/fuzz/campaign.rspec"
  # The campaign's defaults; .github/workflows/fuzz.yml uses them as they are.
  CASES = 100
  DEADLINE = 1200
  # The worker's in-process case deadline plus its kill bound,
  # Fuzz::CASE_DEADLINE + Fuzz::KILL_BOUND in spec/support/fuzz.rb (5 s + 2 s);
  # spec/campaign_supervisor_spec.rb checks that they agree. The stall
  # deadline must exceed it, so a case the worker can still report on is never
  # ended here.
  CASE_BOUND = 7.0
  STALL = 30
  POLL = 0.2
  TEE_BOUND = 5
  TEE_CLOSE_BOUND = 1
  # Chunks of up to 16 KiB the console may fall behind by before the tee
  # drops them from the console; output.log keeps every chunk.
  TEE_QUEUE = 64
  CONSOLE_BOUND = 1

  # The run's seed, case multiplier, run deadline and stall deadline.
  Settings = Struct.new(:seed, :cases, :deadline, :stall, keyword_init: true) do
    # Reads the settings from the environment and rejects values that would
    # run no generated case, end the run at once or kill cases the worker can
    # still report on. Settings.new takes any values.
    def self.from(env, cases = CASES)
      seed = env.fetch("CONNECTRPC_FUZZ_SEED") { Random.new_seed % 1_000_000_000 }.to_s
      new(seed: Integer(seed, 10, exception: false) || raise(ArgumentError, "CONNECTRPC_FUZZ_SEED must be an integer"),
          cases: above(env, "CONNECTRPC_FUZZ_CASES", cases, 0),
          deadline: above(env, "CONNECTRPC_FUZZ_DEADLINE", DEADLINE, 0),
          stall: above(env, "CONNECTRPC_FUZZ_STALL", STALL, CASE_BOUND,
                       " (the worker's case deadline plus its kill bound)"))
    end

    def self.above(env, name, default, floor, reason = "")
      value = Float(env.fetch(name, default).to_s, exception: false)
      return value if value&.finite? && value > floor

      raise ArgumentError, "#{name} must be a number greater than #{floor.to_i}#{reason}, not #{env[name].inspect}"
    end

    # Whether the supervisor kills the worker at now, with the case open
    # since opened: the run deadline wins over a stall due at the same moment.
    # Returns the status and, for a stall, the stalled case.
    def verdict(open, opened, deadline, now)
      return ["deadline"] if now >= deadline

      ["stalled", open] if open && now - opened >= stall
    end

    # Integral values print as integers, so a recorded 40.0 reads as 40.
    def fields = to_h.transform_values { |value| value.is_a?(Float) && value == value.floor ? value.to_i : value }

    # The worker's environment for a run reporting to directory.
    def environment(directory)
      { "CONNECTRPC_FUZZ_SEED" => seed.to_s, "CONNECTRPC_FUZZ_CASES" => fields[:cases].to_s,
        "CONNECTRPC_FUZZ_REPORT" => directory,
        "CONNECTRPC_FUZZ_PROGRESS" => File.join(directory, "progress.jsonl"),
        "CONNECTRPC_FUZZ_FAILURES" => File.join(directory, "failures") }
    end
  end

  # Tracks the progress file: the case that started last and has not
  # finished, every start without a matching finish, and whether any case
  # started at all.
  class Progress
    attr_reader :open, :started

    def initialize(path)
      @path = path
      @offset = 0
      @buffer = +""
      @open = nil
      @started = false
      @unmatched = {}
    end

    # Reads the records appended since the last call. Returns how many cases
    # started since then; any restarts the stall clock.
    def poll
      return 0 unless File.exist?(@path)

      lines.count { |record| apply(record) }
    end

    # The start records no finish matched, in the order they started.
    def unfinished = @unmatched.values.flatten

    private

    def apply(record)
      case record["event"]
      when "start"
        @open = record
        (@unmatched[key(record)] ||= []) << record
        @started = true
      when "finish"
        @open = nil if @open && same?(@open, record)
        match(record)
        false
      end
    end

    # Matches a finish with the latest unmatched start of its case or attempt.
    def match(finish)
      starts = @unmatched[key(finish)]
      return unless starts

      starts.pop
      @unmatched.delete(key(finish)) if starts.empty?
    end

    def key(record) = record.values_at("property", "case", "attempt")

    def lines
      chunk = File.open(@path, "rb") do |file|
        file.seek(@offset)
        file.read
      end
      @offset += chunk.bytesize
      @buffer << chunk
      complete, _, @buffer = @buffer.rpartition("\n")
      complete.split("\n").filter_map { |line| Records.parse(line) }
    end

    def same?(start, finish) = %w[property case attempt].all? { |key| start[key] == finish[key] }
  end

  # campaign.jsonl, which the worker's helper and the supervisor append to.
  module Records
    module_function

    def path(directory) = File.join(directory, "campaign.jsonl")

    def parse(line)
      JSON.parse(line)
    rescue JSON::ParserError
      nil
    end

    def read(directory)
      File.exist?(path(directory)) ? File.readlines(path(directory)).filter_map { |line| parse(line) } : []
    end

    # Appends on a line of its own, even when a killed worker left its last
    # record unterminated.
    def append(directory, fields)
      File.open(path(directory), "a+") do |file|
        file.puts if file.size.positive? && file.pread(1, file.size - 1) != "\n"
        file.puts(JSON.generate({ **fields, at: Time.now.utc.iso8601(3) }))
      end
    end

    # Why a worker that exited on its own did not run a clean campaign: the
    # problems the worker recorded, the coverage helper loaded or unchecked at
    # start or end, no recorded end, a failed or aborted property, whatever
    # the exit status, no property that executed a case or, in an unfiltered
    # run, a declared property that did not. A run is filtered by RSpec
    # arguments or by CONNECTRPC_FUZZ_ONLY, _CASE or _REPLAY.
    def problems(records, filtered:)
      of = records.group_by { |record| record["type"] }
      of.fetch("problem", []).map { |record| record["message"] } + coverage_problems(of.fetch("coverage", [])) +
        (of.key?("finished") ? [] : ["the suite never recorded its end"]) +
        property_problems(of.fetch("environment", []).last || {}, of.fetch("property", []), filtered)
    end

    def coverage_problems(checks)
      return ["the coverage helper was loaded"] if checks.any? { |record| record["loaded"] }
      return [] if checks.map { |record| record["stage"] }.sort == %w[end start]

      ["the coverage helper was not checked at start and at end"]
    end

    def property_problems(environment, properties, filtered)
      broken(properties) + run_problems(environment, properties, filtered)
    end

    def broken(properties)
      properties.filter_map do |record|
        "property #{record['property']} #{record['status']}" if %w[failed aborted].include?(record["status"])
      end
    end

    def run_problems(environment, properties, filtered)
      ran = properties.select { |record| executed?(record) }.map { |record| record["property"] }
      return ["no property ran"] if ran.empty?
      return [] if filtered || environment.values_at("only", "case", "replay").any?

      missing = Array(environment["properties"]) - ran
      missing.empty? ? [] : ["declared properties that did not run: #{missing.join(', ')}"]
    end

    # A property ran only when it executed a case; a hook that skips its
    # example records no case.
    def executed?(record)
      record["status"] != "skipped" &&
        %w[corpus pending generated discarded].sum { |key| record[key].to_i }.positive?
    end
  end

  # A campaign lane: what its worker is, what its report names and what a
  # clean exit requires. scripts/fuzz_campaign_hyper.rb adds the hyper lane.
  module Lanes
    # RSpec over spec/fuzz_*_spec.rb, checked by the campaign helper's
    # records (Records.problems). Its command is the one the supervisor gets.
    class Core
      def prepare(_directory, command) = [command, nil]
      def title = "Fuzz campaign on Ruby #{RUBY_VERSION}"
      def reproduce_task = "fuzz:campaign"
      def replay_task = "fuzz"
      def replay_hint = "mise run fuzz -- <spec file>"
      # A spec file as the replay task takes it.
      def spec_path(file) = file
      def runtime(env) = ("Ruby: #{env['ruby']}; zlib #{env['zlib']}. " unless env.empty?)
      def problems(records, filtered:, **) = Records.problems(records, filtered: filtered)
    end

    CORE = Core.new.freeze
  end

  # What a console write can raise: a closed console, or one whose encoding
  # cannot take the output.
  CONSOLE_ERRORS = [IOError, SystemCallError, EncodingError].freeze

  # Bounds a console write: a failing console raises, which is ignored, and
  # a full one blocks, so the write runs in a thread killed after
  # CONSOLE_BOUND.
  def self.console(&)
    writer = Thread.new do
      Thread.current.report_on_exception = false
      yield
    rescue *CONSOLE_ERRORS
      nil
    end
    writer.kill unless writer.join(CONSOLE_BOUND)
  end

  # Copies the worker's output to output.log and to this process's stdout.
  # One thread drains the pipe into the log and hands each chunk to a
  # forwarding thread through a bounded queue, so a slow, full or failed
  # console never stops the drain: chunks the console has no room for, or
  # that arrive after it failed, are dropped from the console only.
  class Tee
    def initialize(reader, path)
      @reader = reader
      @console = $stdout
      @log = File.open(path, "wb")
      @log.sync = true
      @chunks = SizedQueue.new(TEE_QUEUE)
      @forwarder = Thread.new { forward }
      @copier = Thread.new { copy }
    end

    # A descendant that left the process group can hold the pipe open, so
    # the copy gets a bound before the reader is closed under it and a short
    # one before it is killed. The forwarder then gets a short bound to
    # drain the queue, since a full console can block its write.
    def finish
      @copier.join(TEE_BOUND)
      @reader.close
      @copier.kill unless @copier.join(TEE_CLOSE_BOUND)
      @copier.join(TEE_CLOSE_BOUND)
      @log.close
      @chunks.close
      @forwarder.kill unless @forwarder.join(TEE_CLOSE_BOUND)
    end

    private

    def copy
      while (chunk = @reader.readpartial(16_384))
        @log.write(chunk)
        hand_off(chunk)
      end
    # EOFError at the end of the output, IOError once finish closes the reader.
    rescue IOError
      nil
    end

    def hand_off(chunk)
      @chunks.push(chunk, true) unless @failed
    rescue ThreadError, ClosedQueueError
      nil
    end

    def forward
      while (chunk = @chunks.pop)
        @console.write(chunk)
        @console.flush
      end
    rescue *CONSOLE_ERRORS
      @failed = true
    end
  end

  # Runs one worker under the deadlines and writes the report.
  class Supervisor
    Outcome = Struct.new(:status, :process, :elapsed, :case, :phase, :problems, :unfinished, keyword_init: true)

    def self.monotonic = Process.clock_gettime(Process::CLOCK_MONOTONIC)

    # filtered says whether RSpec arguments narrow the run, which excuses
    # declared properties that did not run. The lane prepares the worker's
    # command before the run deadline starts.
    def initialize(directory:, settings:, command:, filtered: false, lane: Lanes::CORE)
      @directory = directory
      @settings = settings
      @command = command
      @filtered = filtered
      @lane = lane
    end

    # Returns "passed", "failed", "stalled" or "deadline". A kill's warning
    # goes to the console only once the report is written.
    def run
      FileUtils.rm_rf(@directory)
      FileUtils.mkdir_p(File.join(@directory, "failures"))
      @notice = nil
      outcome = supervise(*@lane.prepare(@directory, @command))
      check(outcome)
      Records.append(@directory, record(outcome))
      Summary.new(@directory, @lane).write
      outcome.status
    ensure
      FuzzCampaign.console { warn(@notice) } if @notice
    end

    def summary_path = File.join(@directory, "summary.md")

    private

    # A worker that exited on its own fails on any problem its records show.
    def check(outcome)
      return unless outcome.process && %w[passed failed].include?(outcome.status)

      outcome.problems = @lane.problems(Records.read(@directory), filtered: @filtered, unfinished: outcome.unfinished)
      outcome.status = "failed" unless outcome.problems.empty?
    end

    # A lane that could not prepare its worker fails without starting one.
    def supervise(command, problem)
      return Outcome.new(status: "failed", elapsed: 0, problems: [problem]) if problem

      progress = Progress.new(File.join(@directory, "progress.jsonl"))
      started = self.class.monotonic
      pid, tee = spawn_worker(command)
      waiter = Process.detach(pid)
      status, stalled = watch(waiter, progress, started + @settings.deadline)
      outcome(status, stalled, waiter, progress, started)
    ensure
      kill(pid) if pid
      tee&.finish
    end

    # Reads the records the worker wrote before it ended. The case named is
    # the one the stall decision found open, the one open when the run
    # deadline's kill landed, or, after a non-zero exit, the one left open:
    # every exit path in Ruby finishes its case first, so an open case there
    # means the worker crashed.
    def outcome(status, stalled, waiter, progress, started)
      process = waiter.value
      progress.poll
      kase = case status
             when "stalled" then stalled
             when "deadline" then progress.open
             else progress.open unless process.success?
             end
      Outcome.new(status: status, process: process, elapsed: self.class.monotonic - started, case: kase,
                  phase: progress.started ? "cases" : "setup", unfinished: progress.unfinished)
    end

    def spawn_worker(command)
      reader, writer = IO.pipe
      pid = Process.spawn(@settings.environment(@directory), *command, pgroup: true, in: File::NULL,
                                                                       out: writer, err: writer, chdir: ROOT)
      [pid, Tee.new(reader, File.join(@directory, "output.log"))]
    ensure
      writer&.close
    end

    # Waits for the worker, ending it at the stall or run deadline, and
    # returns the status and, for a stall, the case that stalled. Each wait
    # ends by the run deadline. An exit counts, passed or failed, only when a
    # wait that ended before the deadline observed it; otherwise the deadline
    # wins, also when it passes while the records are read. A deadline already
    # due when a wait ends kills before the records are read; one that passes
    # during a read kills once that read returns.
    def watch(waiter, progress, deadline)
      opened = nil
      loop do
        exited = wait(waiter, deadline)
        return stop(waiter, "deadline") if expired?(deadline)
        return [exit_status(waiter)] if exited

        opened = self.class.monotonic if progress.poll.positive?
        verdict = @settings.verdict(progress.open, opened, deadline, self.class.monotonic)
        return stop(waiter, *verdict) if verdict
      end
    end

    def wait(waiter, deadline) = waiter.join((deadline - self.class.monotonic).clamp(0, POLL))
    def expired?(deadline) = self.class.monotonic >= deadline
    def exit_status(waiter) = waiter.value.success? ? "passed" : "failed"

    # Kills the worker and waits for it, so the records read afterwards name
    # the case running at the kill. The warning waits for the report, since
    # the console may be closed or full.
    def stop(waiter, status, stalled = nil)
      kill(waiter.pid)
      @notice = stop_message(status, stalled)
      waiter.join
      [status, stalled]
    end

    def stop_message(status, open)
      limits = @settings.fields
      return "Fuzz campaign passed its #{limits[:deadline]} s run deadline; killing the worker" if status == "deadline"

      "Fuzz campaign case #{open['property']} #{open['case']}#{" attempt #{open['attempt']}" if open['attempt']} " \
        "did not finish within #{limits[:stall]} s; killing the worker"
    end

    def kill(pid)
      Process.kill("KILL", -pid)
    rescue Errno::ESRCH, Errno::EPERM
      nil
    end

    def record(outcome)
      process = outcome.process
      { type: "supervisor", status: outcome.status, exit_status: process&.exitstatus, signal: process&.termsig,
        elapsed: outcome.elapsed.round(3), **@settings.fields, **details(outcome) }
    end

    # Any problems, then the interrupted case, or the phase a deadline found
    # with no case running.
    def details(outcome)
      fields = outcome.problems&.any? ? { problems: outcome.problems } : {}
      return fields.merge(case: outcome.case.slice("property", "case", "attempt", "seed")) if outcome.case

      outcome.status == "deadline" ? fields.merge(phase: outcome.phase) : fields
    end
  end

  # Markdown summary of one campaign's records.
  class Summary
    PHASES = { "setup" => "in setup, before any case started", "cases" => "between cases" }.freeze

    def initialize(directory, lane = Lanes::CORE)
      @directory = directory
      @lane = lane
      @records = Records.read(directory)
    end

    def write
      path = File.join(@directory, "summary.md")
      File.write(path, [header, problems, interrupted, properties, failures].compact.join("\n\n") << "\n")
      path
    end

    private

    def of(type) = @records.select { |record| record["type"] == type }
    def last(type) = of(type).last || {}

    def ending(run)
      return "signal #{run['signal']}" if run["signal"]

      run["exit_status"] ? "exit #{run['exit_status']}" : "no worker started"
    end

    def header
      run = last("supervisor")
      env = last("environment")
      "# #{@lane.title}\n\n" \
        "Result: **#{run['status']}** (#{ending(run)}) after #{run['elapsed']} s. Seed #{run['seed']}, " \
        "case multiplier #{run['cases']}, run deadline #{run['deadline']} s, stall deadline #{run['stall']} s. " \
        "#{@lane.runtime(env)}" \
        "Reproduce with `CONNECTRPC_FUZZ_SEED=#{run['seed']} CONNECTRPC_FUZZ_CASES=#{run['cases']} " \
        "mise run #{@lane.reproduce_task}`."
    end

    # Why a worker that exited on its own failed although no property did.
    def problems
      list = last("supervisor")["problems"]
      "## Problems\n\n#{list.map { |problem| "- #{problem}" }.join("\n")}" if list
    end

    # The case a kill or a crash interrupted, or where the run deadline found
    # the worker.
    def interrupted
      run = last("supervisor")
      open = run["case"]
      return "The run deadline expired #{PHASES.fetch(run['phase'])}; no case was running." if run["phase"]
      return unless open

      "## Interrupted case\n\nCase #{code(open['case'])}#{" (shrink attempt #{open['attempt']})" if open['attempt']} " \
        "of #{code(open['property'])} #{verb(run)}. Seed #{open['seed']}. #{replay(open)}"
    end

    def verb(run)
      case run["status"]
      when "stalled" then "stalled and was killed"
      when "deadline" then "was incomplete when the run deadline expired"
      else "was running when the worker crashed (#{ending(run)})"
      end
    end

    # The worker's environment record maps each property to its spec file
    # and names a CONNECTRPC_FUZZ_REPLAY file, whose rows a corpus label
    # points into.
    def replay(open)
      env = last("environment")
      only = "CONNECTRPC_FUZZ_ONLY=#{shell(open['property'])}"
      task = replay_task(env, open["property"])
      if open["case"].is_a?(Integer)
        command = "CONNECTRPC_FUZZ_SEED=#{shell(open['seed'])} #{only} CONNECTRPC_FUZZ_CASE=#{open['case']}"
        return "Replay with #{code("#{command} #{task}")}."
      end

      source = "CONNECTRPC_FUZZ_REPLAY=#{shell(env['replay'])} " if env["replay"]
      "Replay its corpus case with #{code("#{source}#{only} #{task}")}."
    end

    def replay_task(env, property) = "mise run #{@lane.replay_task}#{spec_target(env, property)}"
    def spec_target(env, property) = env.dig("files", property)&.then { |file| " -- #{shell(@lane.spec_path(file))}" }
    def shell(value) = Shellwords.escape(value.to_s)

    # A Markdown code span that holds text whatever backticks it contains:
    # its fence is longer than any backtick run inside, and a backtick at
    # either end gets a space between it and the fence.
    def code(text)
      text = text.to_s
      fence = "`" * ((text.scan(/`+/).map(&:size).max || 0) + 1)
      pad = text.start_with?("`") || text.end_with?("`") ? " " : ""
      "#{fence}#{pad}#{text}#{pad}#{fence}"
    end

    def properties
      rows = of("property").map do |record|
        outcomes = record["outcomes"].map { |name, count| "#{name} #{count}" }.join(", ")
        "| #{record['property']} | #{record['status']} | #{record['corpus']} | #{record['pending']} | " \
          "#{record['generated']} | #{record['discarded']} | #{targeted(record)} | #{record['elapsed']} | #{outcomes} |"
      end
      return "No property finished." if rows.empty?

      "## Properties\n\n| Property | Status | Corpus | Pending | Generated | Discarded | Targeted (floor) | " \
        "Elapsed (s) | Outcomes |\n| --- | --- | --- | --- | --- | --- | --- | --- | --- |\n#{rows.join("\n")}"
    end

    # The share of generated cases that reached the property's targeted
    # outcome class, beside the floor below which the property fails.
    def targeted(record)
      floor = record["floor"]
      generated = record["generated"].to_i
      return "n/a" unless floor && generated.positive?

      format("%<share>.1f%% (%<floor>g%%)", share: 100.0 * record["targeted"] / generated, floor: floor * 100)
    end

    def failures
      files = Dir.glob(File.join(@directory, "failures/**/*.jsonl"))
      return if files.empty?

      lines = files.map { |file| "- #{code(file.delete_prefix("#{ROOT}/"))}" }
      "## Failure files\n\n#{lines.join("\n")}\n\n" \
        "Replay one with `CONNECTRPC_FUZZ_REPLAY=<file> CONNECTRPC_FUZZ_ONLY=<property> #{@lane.replay_hint}`."
    end
  end

  module_function

  # stdout is synchronous so that a full console only ever blocks a bounded
  # write, never the flush at exit. --lane hyper selects the hyper lane and
  # --lane async the Async one.
  def main(arguments, env = ENV)
    $stdout.sync = true
    return Hyper.main(arguments.drop(2), env) if arguments.first(2) == %w[--lane hyper]
    return Async.main(arguments.drop(2), env) if arguments.first(2) == %w[--lane async]

    settings = read_settings(env)
    directory = File.join(ROOT, "vendor/fuzz/campaign", RUBY_VERSION)
    command = [RbConfig.ruby, "-S", "bundle", "_4.0.23_", "exec", "rspec", "--options", OPTIONS, *arguments]
    finish(Supervisor.new(directory: directory, settings: settings, command: command, filtered: !arguments.empty?))
  end

  def finish(supervisor)
    status = supervisor.run
    console { puts "Fuzz campaign #{status}; report #{supervisor.summary_path}" }
    exit(status == "passed" ? 0 : 1)
  end

  # An invalid setting ends the run before a worker starts.
  def read_settings(env, cases: CASES)
    Settings.from(env, cases)
  rescue ArgumentError => e
    console { warn("Fuzz campaign: #{e.message}") }
    exit(1)
  end
end

require_relative "fuzz_campaign_hyper"
require_relative "fuzz_campaign_async"

FuzzCampaign.main(ARGV) if $PROGRAM_NAME == __FILE__
