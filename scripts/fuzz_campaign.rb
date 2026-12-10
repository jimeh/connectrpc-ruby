# frozen_string_literal: true

require "fileutils"
require "json"
require "rbconfig"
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
# running and how to replay it. Arguments go to RSpec.
#   ruby scripts/fuzz_campaign.rb [RSPEC ARGS...]
module FuzzCampaign
  ROOT = File.expand_path("..", __dir__)
  OPTIONS = "spec/support/fuzz/campaign.rspec"
  # The campaign's defaults; .github/workflows/fuzz.yml uses them as they are.
  CASES = 100
  DEADLINE = 1200
  # Above the in-process case deadline plus its kill bound (5 s + 2 s in
  # spec/support/fuzz.rb), so a case the worker can still report on is never
  # ended here.
  STALL = 30
  POLL = 0.2
  TEE_BOUND = 5

  # The run's seed, case multiplier, run deadline and stall deadline.
  Settings = Struct.new(:seed, :cases, :deadline, :stall, keyword_init: true) do
    def self.from(env)
      seed = Integer(env.fetch("CONNECTRPC_FUZZ_SEED") { Random.new_seed % 1_000_000_000 }.to_s, 10)
      new(seed: seed, cases: Float(env.fetch("CONNECTRPC_FUZZ_CASES", CASES)),
          deadline: Float(env.fetch("CONNECTRPC_FUZZ_DEADLINE", DEADLINE)),
          stall: Float(env.fetch("CONNECTRPC_FUZZ_STALL", STALL)))
    end

    # Integral values print as integers, so a recorded 40.0 reads as 40.
    def fields = to_h.transform_values { |value| value.is_a?(Float) && value == value.floor ? value.to_i : value }
  end

  # Tracks the progress file: the case that started and has not finished,
  # and whether any case started at all.
  class Progress
    attr_reader :open, :started

    def initialize(path)
      @path = path
      @offset = 0
      @buffer = +""
      @open = nil
      @started = false
    end

    # Reads the records appended since the last call. Returns how many cases
    # started since then; any restarts the stall clock.
    def poll
      return 0 unless File.exist?(@path)

      lines.count { |record| apply(record) }
    end

    private

    def apply(record)
      case record["event"]
      when "start"
        @open = record
        @started = true
      when "finish"
        @open = nil if @open && same?(@open, record)
        false
      end
    end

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

    # Whether the worker recorded its end, with the coverage helper unloaded
    # at start and at end.
    def clean?(records)
      checks = records.select { |record| record["type"] == "coverage" }
      checks.map { |record| record["stage"] }.sort == %w[end start] && checks.none? { |record| record["loaded"] } &&
        records.any? { |record| record["type"] == "finished" }
    end
  end

  # Copies the worker's output to this process's stdout and to output.log.
  class Tee
    def initialize(reader, path)
      @reader = reader
      @thread = Thread.new do
        File.open(path, "wb") { |log| copy(log) }
      rescue IOError
        nil
      end
    end

    # A descendant that left the process group can hold the pipe open, so
    # the copy gets a bound before the reader is closed under it.
    def finish
      @thread.join(TEE_BOUND)
      @reader.close
      @thread.join
    end

    private

    def copy(log)
      while (chunk = @reader.readpartial(16_384))
        $stdout.write(chunk)
        $stdout.flush
        log.write(chunk)
      end
    rescue EOFError
      nil
    end
  end

  # Runs one worker under the deadlines and writes the report.
  class Supervisor
    Outcome = Struct.new(:status, :process, :elapsed, :case, :phase, keyword_init: true)

    def self.monotonic = Process.clock_gettime(Process::CLOCK_MONOTONIC)

    def initialize(directory:, settings:, command:)
      @directory = directory
      @settings = settings
      @command = command
    end

    # Returns "passed", "failed", "stalled" or "deadline".
    def run
      FileUtils.rm_rf(@directory)
      FileUtils.mkdir_p(File.join(@directory, "failures"))
      outcome = supervise
      outcome.status = "failed" if outcome.status == "passed" && !Records.clean?(Records.read(@directory))
      Records.append(@directory, record(outcome))
      Summary.new(@directory).write
      outcome.status
    end

    def summary_path = File.join(@directory, "summary.md")

    private

    def environment
      { "CONNECTRPC_FUZZ_SEED" => @settings.seed.to_s, "CONNECTRPC_FUZZ_CASES" => @settings.fields[:cases].to_s,
        "CONNECTRPC_FUZZ_REPORT" => @directory,
        "CONNECTRPC_FUZZ_PROGRESS" => File.join(@directory, "progress.jsonl"),
        "CONNECTRPC_FUZZ_FAILURES" => File.join(@directory, "failures") }
    end

    def supervise
      progress = Progress.new(File.join(@directory, "progress.jsonl"))
      started = self.class.monotonic
      pid, tee = spawn_worker
      waiter = Process.detach(pid)
      outcome(watch(waiter, progress, started + @settings.deadline), waiter, progress, started)
    ensure
      kill(pid) if pid
      tee&.finish
    end

    def outcome(status, waiter, progress, started)
      killed = %w[stalled deadline].include?(status)
      Outcome.new(status: status, process: waiter.value, elapsed: self.class.monotonic - started,
                  case: (progress.open if killed), phase: progress.started ? "cases" : "setup")
    end

    def spawn_worker
      reader, writer = IO.pipe
      pid = Process.spawn(environment, *@command, pgroup: true, in: File::NULL, out: writer, err: writer, chdir: ROOT)
      [pid, Tee.new(reader, File.join(@directory, "output.log"))]
    ensure
      writer&.close
    end

    # Waits for the worker, ending it at the stall or run deadline, and
    # returns the status.
    def watch(waiter, progress, deadline)
      opened = nil
      loop do
        exited = waiter.join(POLL)
        now = self.class.monotonic
        opened = now if progress.poll.positive?
        return waiter.value.success? ? "passed" : "failed" if exited
        return stop(waiter, progress, "deadline") if now >= deadline
        return stop(waiter, progress, "stalled") if progress.open && now - opened >= @settings.stall
      end
    end

    # Kills the worker, then reads the records it wrote before dying, so the
    # case named is the one running at the kill.
    def stop(waiter, progress, status)
      warn(stop_message(status, progress.open))
      kill(waiter.pid)
      waiter.join
      progress.poll
      status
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
      fields = { type: "supervisor", status: outcome.status, exit_status: outcome.process.exitstatus,
                 signal: outcome.process.termsig, elapsed: outcome.elapsed.round(3), **@settings.fields }
      return fields.merge(case: outcome.case.slice("property", "case", "attempt", "seed")) if outcome.case

      outcome.status == "deadline" ? fields.merge(phase: outcome.phase) : fields
    end
  end

  # Markdown summary of one campaign's records.
  class Summary
    PHASES = { "setup" => "in setup, before any case started", "cases" => "between cases" }.freeze

    def initialize(directory)
      @directory = directory
      @records = Records.read(directory)
    end

    def write
      path = File.join(@directory, "summary.md")
      File.write(path, [header, interrupted, properties, failures].compact.join("\n\n") << "\n")
      path
    end

    private

    def of(type) = @records.select { |record| record["type"] == type }
    def last(type) = of(type).last || {}

    def header
      run = last("supervisor")
      env = last("environment")
      exit = run["signal"] ? "signal #{run['signal']}" : "exit #{run['exit_status']}"
      "# Fuzz campaign on Ruby #{RUBY_VERSION}\n\n" \
        "Result: **#{run['status']}** (#{exit}) after #{run['elapsed']} s. Seed #{run['seed']}, " \
        "case multiplier #{run['cases']}, run deadline #{run['deadline']} s, stall deadline #{run['stall']} s. " \
        "#{"Ruby: #{env['ruby']}; zlib #{env['zlib']}. " unless env.empty?}" \
        "Reproduce with `CONNECTRPC_FUZZ_SEED=#{run['seed']} CONNECTRPC_FUZZ_CASES=#{run['cases']} " \
        "mise run fuzz:campaign`."
    end

    # The case a kill interrupted, or where the run deadline found the worker.
    def interrupted
      run = last("supervisor")
      open = run["case"]
      return "The run deadline expired #{PHASES.fetch(run['phase'])}; no case was running." if run["phase"]
      return unless open

      verb = run["status"] == "stalled" ? "stalled and was killed" : "was incomplete when the run deadline expired"
      "## Interrupted case\n\nCase `#{open['case']}`#{" (shrink attempt #{open['attempt']})" if open['attempt']} " \
        "of `#{open['property']}` #{verb}. Seed #{open['seed']}. #{replay(open)}"
    end

    def replay(open)
      file = property_files[open["property"]]
      target = file ? " -- #{file}" : ""
      if open["case"].is_a?(Integer)
        "Replay with `CONNECTRPC_FUZZ_SEED=#{open['seed']} CONNECTRPC_FUZZ_ONLY=#{open['property']} " \
          "CONNECTRPC_FUZZ_CASE=#{open['case']} mise run fuzz#{target}`."
      else
        "Replay its corpus case with `CONNECTRPC_FUZZ_ONLY=#{open['property']} mise run fuzz#{target}`."
      end
    end

    def property_files = of("property").to_h { |record| [record["property"], record["file"]] }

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

      lines = files.map { |file| "- `#{file.delete_prefix("#{ROOT}/")}`" }
      "## Failure files\n\n#{lines.join("\n")}\n\n" \
        "Replay one with `CONNECTRPC_FUZZ_REPLAY=<file> CONNECTRPC_FUZZ_ONLY=<property> mise run fuzz -- <spec file>`."
    end
  end

  module_function

  def main(arguments)
    settings = Settings.from(ENV)
    directory = File.join(ROOT, "vendor/fuzz/campaign", RUBY_VERSION)
    command = [RbConfig.ruby, "-S", "bundle", "_4.0.23_", "exec", "rspec", "--options", OPTIONS, *arguments]
    supervisor = Supervisor.new(directory: directory, settings: settings, command: command)
    status = supervisor.run
    puts "Fuzz campaign #{status}; report #{supervisor.summary_path}"
    exit(status == "passed" ? 0 : 1)
  end
end

FuzzCampaign.main(ARGV) if $PROGRAM_NAME == __FILE__
