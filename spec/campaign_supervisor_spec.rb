# frozen_string_literal: true

require "json"
require "rbconfig"
require "tmpdir"
require_relative "../scripts/fuzz_campaign"

# scripts/fuzz_campaign.rb against scripted workers: each worker appends the
# records the real campaign helper and runner write, then exits, hangs or
# stops itself, so every supervisor outcome is reached in about a second.
RSpec.describe FuzzCampaign::Supervisor do
  around do |example|
    Dir.mktmpdir("connectrpc-fuzz-campaign-") do |directory|
      @directory = File.join(directory, "report")
      example.run
    end
  end

  # Runs a worker whose Ruby source is body, after worker_helpers. Returns the
  # status, the supervisor's record and the summary.
  def supervise(body, deadline: 20, stall: 20)
    settings = FuzzCampaign::Settings.new(seed: 42, cases: 3.0, deadline: deadline, stall: stall)
    command = [RbConfig.ruby, "-rjson", "-e", "#{worker_helpers}\n#{body}"]
    supervisor = described_class.new(directory: @directory, settings: settings, command: command)
    allow(supervisor).to receive(:warn)
    status = supervisor.run
    [status, records.last, File.read(supervisor.summary_path)]
  end

  # The records the campaign helper (campaign.jsonl) and the runner
  # (progress.jsonl) write.
  def worker_helpers = <<~RUBY
    def record(type, **fields)
      File.open(File.join(ENV.fetch("CONNECTRPC_FUZZ_REPORT"), "campaign.jsonl"), "a") do |file|
        file.puts(JSON.generate({ type: type, **fields }))
      end
    end

    def progress(event, name, index, **fields)
      File.open(ENV.fetch("CONNECTRPC_FUZZ_PROGRESS"), "a") do |file|
        file.puts(JSON.generate({ event: event, property: name, seed: Integer(ENV.fetch("CONNECTRPC_FUZZ_SEED")),
                                  case: index, **fields }))
      end
    end

    def clean_suite(finished: true, loaded: false)
      record("coverage", stage: "start", loaded: false)
      progress("start", "envelope.skip", 0)
      progress("finish", "envelope.skip", 0, outcome: "pass")
      record("property", property: "envelope.skip", file: "spec/fuzz_envelope_spec.rb", status: "passed",
                         elapsed: 0.1, floor: 0.15, corpus: 4, pending: 0, generated: 3, discarded: 0, targeted: 1,
                         outcomes: { "eof" => 3 })
      record("coverage", stage: "end", loaded: loaded)
      record("finished") if finished
    end
  RUBY

  def records = File.readlines(File.join(@directory, "campaign.jsonl")).map { |line| JSON.parse(line) }

  it "passes a worker that exits cleanly with the coverage helper unloaded, and passes its settings" do
    status, run, summary = supervise(<<~RUBY)
      clean_suite
      abort "settings" unless ENV.values_at("CONNECTRPC_FUZZ_SEED", "CONNECTRPC_FUZZ_CASES") == %w[42 3]
      abort "failures" unless ENV.fetch("CONNECTRPC_FUZZ_FAILURES") == File.join(ENV.fetch("CONNECTRPC_FUZZ_REPORT"), "failures")
    RUBY
    expect(status).to eq("passed")
    expect(run).to include("type" => "supervisor", "status" => "passed", "exit_status" => 0, "seed" => 42,
                           "cases" => 3, "deadline" => 20, "stall" => 20)
    expect(summary).to include("Result: **passed** (exit 0)",
                               "CONNECTRPC_FUZZ_SEED=42 CONNECTRPC_FUZZ_CASES=3 mise run fuzz:campaign",
                               "| envelope.skip | passed | 4 | 0 | 3 | 0 | 33.3% (15%) | 0.1 | eof 3 |")
  end

  it "fails a clean exit when the coverage helper loaded or the suite never recorded its end" do
    expect(supervise("clean_suite(loaded: true)").first).to eq("failed")
    expect(supervise("clean_suite(finished: false)").first).to eq("failed")
    status, run, = supervise("clean_suite\nexit 1")
    expect([status, run["exit_status"]]).to eq(["failed", 1])
  end

  it "kills a stopped worker's process group and names the case that started without finishing" do
    status, run, summary = supervise(<<~RUBY, stall: 0.5)
      progress("start", "envelope.direction", 6)
      progress("finish", "envelope.direction", 6, outcome: "pass")
      progress("start", "envelope.direction", 7)
      File.write(File.join(ENV.fetch("CONNECTRPC_FUZZ_REPORT"), "child.pid"), spawn("sleep", "600").to_s)
      Process.kill("STOP", Process.pid)
    RUBY
    expect(status).to eq("stalled")
    expect(run).to include("signal" => 9, "case" => { "property" => "envelope.direction", "case" => 7, "seed" => 42 })
    expect(summary).to include("Case `7` of `envelope.direction` stalled and was killed. Seed 42.",
                               "CONNECTRPC_FUZZ_SEED=42 CONNECTRPC_FUZZ_ONLY=envelope.direction " \
                               "CONNECTRPC_FUZZ_CASE=7 mise run fuzz`")
    expect(gone?(Integer(File.read(File.join(@directory, "child.pid"))))).to be(true)
  end

  it "names a stalled shrink attempt by its attempt number" do
    status, run, summary = supervise(<<~RUBY, stall: 0.5)
      progress("start", "envelope.direction", 7, attempt: 3)
      sleep
    RUBY
    expect(status).to eq("stalled")
    expect(run.fetch("case")).to include("case" => 7, "attempt" => 3)
    expect(summary).to include("Case `7` (shrink attempt 3) of `envelope.direction` stalled")
  end

  it "ends the run at its deadline and marks the running case incomplete, not stalled" do
    status, run, summary = supervise(<<~RUBY, deadline: 1, stall: 20)
      progress("start", "terminal.grpc_client", "terminal.jsonl:4")
      sleep
    RUBY
    expect(status).to eq("deadline")
    expect(run).to include("signal" => 9, "case" => include("case" => "terminal.jsonl:4"))
    expect(run).not_to include("phase")
    expect(summary).to include("`terminal.grpc_client` was incomplete when the run deadline expired",
                               "Replay its corpus case with `CONNECTRPC_FUZZ_ONLY=terminal.grpc_client mise run fuzz`")
  end

  it "reports a deadline in setup or between cases without a case" do
    status, run, summary = supervise("sleep", deadline: 0.5)
    expect([status, run["phase"], run.key?("case")]).to eq(["deadline", "setup", false])
    expect(summary).to include("The run deadline expired in setup, before any case started; no case was running.")

    _, run, summary = supervise(<<~RUBY, deadline: 1)
      progress("start", "envelope.skip", 0)
      progress("finish", "envelope.skip", 0, outcome: "fail")
      sleep
    RUBY
    expect([run["phase"], run.key?("case")]).to eq(["cases", false])
    expect(summary).to include("expired between cases; no case was running")
  end

  # Polls until the process is reaped or a zombie, for at most 5 seconds.
  def gone?(pid)
    limit = FuzzCampaign::Supervisor.monotonic + 5
    until dead?(pid)
      return false if FuzzCampaign::Supervisor.monotonic > limit

      Thread.pass
    end
    true
  end

  def dead?(pid)
    return File.read("/proc/#{pid}/stat")[/\) (\S)/, 1] == "Z" if File.directory?("/proc/self")

    Process.kill(0, pid)
    false
  rescue Errno::ENOENT, Errno::ESRCH
    true
  end
end
