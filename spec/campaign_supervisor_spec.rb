# frozen_string_literal: true

require "json"
require "rbconfig"
require "stringio"
require "tmpdir"
require_relative "../scripts/fuzz_campaign"
require_relative "support/fuzz"

# scripts/fuzz_campaign.rb against scripted workers: each worker appends the
# records the real campaign helper and runner write, then exits, hangs or
# stops itself, so most supervisor outcomes are reached in about a second.
# Two examples run the real worker on a selection that runs no property.
RSpec.describe FuzzCampaign::Supervisor do
  around do |example|
    Dir.mktmpdir("connectrpc-fuzz-campaign-") do |directory|
      @directory = File.join(directory, "report")
      example.run
    end
  end

  # Runs a worker whose Ruby source is body, after worker_helpers. Yields the
  # supervisor before the run. Returns the status, the supervisor's record and
  # the summary.
  def supervise(body, deadline: 20, stall: 20, filtered: false, command: nil)
    settings = FuzzCampaign::Settings.new(seed: 42, cases: 3.0, deadline: deadline, stall: stall)
    command ||= [RbConfig.ruby, "-rjson", "-e", "#{worker_helpers}\n#{body}"]
    supervisor = described_class.new(directory: @directory, settings: settings, command: command, filtered: filtered)
    allow(supervisor).to receive(:warn)
    yield supervisor if block_given?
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

    FILES = { "envelope.skip" => "spec/fuzz_envelope_spec.rb", "envelope.direction" => "spec/fuzz_envelope_spec.rb",
              "terminal.grpc_client" => "spec/fuzz_terminal_spec.rb" }.freeze

    def environment(properties: ["envelope.skip"], replay: nil)
      record("environment", ruby: "ruby", zlib: "1", seed: 42, cases: 3, properties: properties,
                            files: FILES.slice(*properties), replay: replay)
      record("coverage", stage: "start", loaded: false)
    end

    def property(name)
      progress("start", name, 0)
      progress("finish", name, 0, outcome: "pass")
      record("property", property: name, file: FILES[name], status: "passed", elapsed: 0.1, floor: 0.15, corpus: 4,
                         pending: 0, generated: 3, discarded: 0, targeted: 1, outcomes: { "eof" => 3 })
    end

    def clean_suite(finished: true, loaded: false, declared: ["envelope.skip"], ran: declared)
      environment(properties: declared)
      ran.each { |name| property(name) }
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

  it "fails a clean exit that ran no property, or not every declared property in an unfiltered run" do
    status, run, summary = supervise("clean_suite(ran: [])")
    expect([status, run["problems"]]).to eq(["failed", ["no property ran"]])
    expect(summary).to include("Result: **failed**", "- no property ran")

    status, run, summary = supervise('clean_suite(declared: ["envelope.skip", "envelope.direction"], ' \
                                     'ran: ["envelope.skip"])')
    expect([status, run["problems"]]).to eq(["failed", ["declared properties that did not run: envelope.direction"]])
    expect(summary).to include("- declared properties that did not run: envelope.direction")

    expect(supervise('clean_suite(declared: ["envelope.skip", "envelope.direction"], ran: ["envelope.skip"])',
                     filtered: true).first).to eq("passed")
  end

  context "with the real worker" do
    # The supervisor forwards the worker's RSpec output, whose expected
    # errors would otherwise read as failures in this suite's output.
    around do |example|
      original = $stdout
      $stdout = StringIO.new
      example.run
    ensure
      $stdout = original
    end

    def real_worker(*arguments)
      [RbConfig.ruby, "-S", "bundle", "_4.0.23_", "exec", "rspec", "--options", FuzzCampaign::OPTIONS, *arguments]
    end

    it "fails an RSpec selection that matches no property" do
      status, run, summary = supervise(nil, filtered: true,
                                            command: real_worker("--example", "no property has this name"))
      expect([status, run["exit_status"], run["problems"]]).to eq(["failed", 0, ["no property ran"]])
      expect(summary).to include("- no property ran")
    end

    it "fails a CONNECTRPC_FUZZ_ONLY that names no declared property before any case runs" do
      original = ENV.fetch("CONNECTRPC_FUZZ_ONLY", nil)
      ENV["CONNECTRPC_FUZZ_ONLY"] = "envelope.nope"
      status, run, summary = supervise(nil, command: real_worker)
      expect([status, run["exit_status"]]).to eq(["failed", 1])
      expect(summary).to include("CONNECTRPC_FUZZ_ONLY names no declared property: envelope.nope")
      expect(File.exist?(File.join(@directory, "progress.jsonl"))).to be(false)
    ensure
      ENV["CONNECTRPC_FUZZ_ONLY"] = original
    end
  end

  it "kills a stopped worker's process group, before warning, and names the case that started without finishing" do
    calls = []
    status, run, summary = supervise(<<~RUBY, stall: 0.5) do |supervisor|
      environment(properties: ["envelope.direction"])
      progress("start", "envelope.direction", 6)
      progress("finish", "envelope.direction", 6, outcome: "pass")
      progress("start", "envelope.direction", 7)
      File.write(File.join(ENV.fetch("CONNECTRPC_FUZZ_REPORT"), "child.pid"), spawn("sleep", "600").to_s)
      Process.kill("STOP", Process.pid)
    RUBY
      allow(supervisor).to receive(:kill).and_wrap_original do |kill, pid|
        calls << :kill
        kill.call(pid)
      end
      allow(supervisor).to receive(:warn) { calls << :warn }
    end
    expect(status).to eq("stalled")
    expect(calls.first(2)).to eq(%i[kill warn])
    expect(run).to include("signal" => 9, "case" => { "property" => "envelope.direction", "case" => 7, "seed" => 42 })
    expect(summary).to include("Case `7` of `envelope.direction` stalled and was killed. Seed 42.",
                               "CONNECTRPC_FUZZ_SEED=42 CONNECTRPC_FUZZ_ONLY=envelope.direction " \
                               "CONNECTRPC_FUZZ_CASE=7 mise run fuzz -- spec/fuzz_envelope_spec.rb`")
    expect(gone?(Integer(File.read(File.join(@directory, "child.pid"))))).to be(true)
  end

  # The kill wrapper writes records as a worker would between the stall
  # decision and the kill, so the race is deterministic.
  it "names the case open at the stall decision even when records change before the kill" do
    [[%w[finish 7], %w[start 8]], [%w[finish 7]]].each do |late|
      status, run, = supervise(<<~RUBY, stall: 0.5) do |supervisor|
        progress("start", "envelope.direction", 7)
        Process.kill("STOP", Process.pid)
      RUBY
        written = false
        allow(supervisor).to receive(:kill).and_wrap_original do |kill, pid|
          late.each { |(event, index)| append_progress(event, Integer(index)) } unless written
          written = true
          kill.call(pid)
        end
      end
      expect([status, run.dig("case", "case")]).to eq(["stalled", 7])
    end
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

  it "names the case a worker was running when it died on its own" do
    status, run, summary = supervise(<<~RUBY)
      environment(properties: ["envelope.direction"])
      progress("start", "envelope.direction", 9)
      exit!(3)
    RUBY
    expect([status, run["exit_status"], run.dig("case", "case")]).to eq(["failed", 3, 9])
    expect(summary).to include("Case `9` of `envelope.direction` was running when the worker crashed (exit 3).",
                               "CONNECTRPC_FUZZ_CASE=9 mise run fuzz -- spec/fuzz_envelope_spec.rb`")
  end

  # In the deadline examples elapsed time is the behaviour under test: the run
  # deadline is a wall-clock bound on a real child process, so each worker has
  # about 2 seconds to write its records first.
  it "ends the run at its deadline and marks the running case incomplete, not stalled" do
    status, run, summary = supervise(<<~RUBY, deadline: 2, stall: 20)
      environment(properties: ["terminal.grpc_client"], replay: "vendor/fuzz/rows.jsonl")
      progress("start", "terminal.grpc_client", "rows.jsonl:4")
      sleep
    RUBY
    expect(status).to eq("deadline")
    expect(run).to include("signal" => 9, "case" => include("case" => "rows.jsonl:4"))
    expect(run).not_to include("phase")
    expect(summary).to include("`terminal.grpc_client` was incomplete when the run deadline expired",
                               "Replay its corpus case with `CONNECTRPC_FUZZ_REPLAY=vendor/fuzz/rows.jsonl " \
                               "CONNECTRPC_FUZZ_ONLY=terminal.grpc_client mise run fuzz -- spec/fuzz_terminal_spec.rb`")
  end

  it "reports a deadline in setup or between cases without a case" do
    status, run, summary = supervise("sleep", deadline: 2)
    expect([status, run["phase"], run.key?("case")]).to eq(["deadline", "setup", false])
    expect(summary).to include("The run deadline expired in setup, before any case started; no case was running.")

    _, run, summary = supervise(<<~RUBY, deadline: 2)
      progress("start", "envelope.skip", 0)
      progress("finish", "envelope.skip", 0, outcome: "fail")
      sleep
    RUBY
    expect([run["phase"], run.key?("case")]).to eq(["cases", false])
    expect(summary).to include("expired between cases; no case was running")
  end

  # The poll interval is stubbed past the worker's exit, so only a wait
  # bounded by the run deadline reports it.
  it "does not pass a worker that exits successfully after the run deadline" do
    stub_const("FuzzCampaign::POLL", 10)
    status, run, = supervise("clean_suite\nsleep 3", deadline: 1)
    expect([status, run["elapsed"]]).to match(["deadline", be < 3])
  end

  context "with a console that fails" do
    before { stub_const("FuzzCampaign::TEE_BOUND", 0.5) }

    # Runs the supervisor with $stdout replaced by console, in a thread
    # joined under a bound, and returns the status or nil on timeout.
    def supervise_with_console(console)
      original = $stdout
      $stdout = console
      runner = Thread.new { supervise("clean_suite\n$stdout.write('x' * 81_920)").first }
      runner.join(10)&.value
    ensure
      $stdout = original
    end

    it "keeps logging and reports when stdout is closed" do
      reader, writer = IO.pipe
      reader.close
      expect(supervise_with_console(writer)).to eq("passed")
      expect(File.size(File.join(@directory, "output.log"))).to eq(81_920)
      expect(File.exist?(File.join(@directory, "summary.md"))).to be(true)
    ensure
      writer&.close
    end

    it "bounds the copy and reports when stdout is full" do
      reader, writer = IO.pipe
      expect(supervise_with_console(writer)).to eq("passed")
      expect(File.size(File.join(@directory, "output.log"))).to be >= 65_536
      expect(File.exist?(File.join(@directory, "summary.md"))).to be(true)
    ensure
      reader&.close
      writer&.close
    end
  end

  def append_progress(event, index)
    record = { event: event, property: "envelope.direction", seed: 42, case: index }
    record[:outcome] = "pass" if event == "finish"
    File.write(File.join(@directory, "progress.jsonl"), "#{JSON.generate(record)}\n", mode: "a")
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

RSpec.describe FuzzCampaign::Settings do
  it "ties the stall floor to the in-process case deadline and kill bound" do
    expect(FuzzCampaign::CASE_BOUND).to eq(Fuzz::CASE_DEADLINE + Fuzz::KILL_BOUND)
  end

  it "rejects a stall deadline at or below that floor and a nonpositive case count or run deadline" do
    expect(described_class.from("CONNECTRPC_FUZZ_SEED" => "1", "CONNECTRPC_FUZZ_STALL" => "7.5").stall).to eq(7.5)
    { "CONNECTRPC_FUZZ_STALL" => "7", "CONNECTRPC_FUZZ_CASES" => "0", "CONNECTRPC_FUZZ_DEADLINE" => "-1" }
      .each do |name, value|
        expect { described_class.from(name => value) }.to raise_error(ArgumentError, /#{name}/)
      end
  end

  it "makes main exit non-zero without starting a worker" do
    expect(Process).not_to receive(:spawn)
    expect { FuzzCampaign.main([], { "CONNECTRPC_FUZZ_CASES" => "0" }) }
      .to raise_error(SystemExit) { |error| expect(error.status).not_to eq(0) }
      .and output(/CONNECTRPC_FUZZ_CASES/).to_stderr
  end
end
