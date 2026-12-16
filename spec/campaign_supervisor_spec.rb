# frozen_string_literal: true

require "fileutils"
require "json"
require "open3"
require "rbconfig"
require "shellwords"
require "stringio"
require "tmpdir"
require_relative "../scripts/fuzz_campaign"
require_relative "support/fuzz"

# scripts/fuzz_campaign.rb against scripted workers: each worker appends the
# records the real campaign helper and runner write, then exits, hangs or
# stops itself, so most supervisor outcomes are reached in about a second.
# Four examples run the real worker: on selections that run no property, and
# on probe properties that fail or abort.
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

    # A property record; without executed cases, every count is zero.
    def property(name, status: "passed", executed: true)
      progress("start", name, 0)
      progress("finish", name, 0, outcome: "pass")
      counts = executed ? { corpus: 4, generated: 3, targeted: 1 } : { corpus: 0, generated: 0, targeted: 0 }
      record("property", property: name, file: FILES[name], status: status, elapsed: 0.1, floor: 0.15,
                         pending: 0, discarded: 0, **counts, outcomes: executed ? { "eof" => 3 } : {})
    end

    def clean_suite(finished: true, loaded: false, declared: ["envelope.skip"], ran: declared, **property)
      environment(properties: declared)
      ran.each { |name| property(name, **property) }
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

  it "does not count a property record without executed cases as a property that ran" do
    status, run, = supervise("clean_suite(executed: false)")
    expect([status, run["problems"]]).to eq(["failed", ["no property ran"]])
    status, run, = supervise("clean_suite(executed: false)", filtered: true)
    expect([status, run["problems"]]).to eq(["failed", ["no property ran"]])

    status, run, = supervise(<<~RUBY)
      environment(properties: ["envelope.skip", "envelope.direction"])
      property("envelope.skip")
      property("envelope.direction", executed: false)
      record("coverage", stage: "end", loaded: false)
      record("finished")
    RUBY
    expect([status, run["problems"]]).to eq(["failed", ["declared properties that did not run: envelope.direction"]])
  end

  it "fails a worker that exits 0 with a failed or aborted property record" do
    %w[failed aborted].each do |property_status|
      status, run, summary = supervise("clean_suite(status: #{property_status.inspect})")
      expect([status, run["exit_status"], run["problems"]])
        .to eq(["failed", 0, ["property envelope.skip #{property_status}"]])
      expect(summary).to include("- property envelope.skip #{property_status}")
    end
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

    # A spec file beside the report that declares one probe property whose
    # generator, model and run block are body's.
    def probe_spec(name, body)
      path = File.join(File.dirname(@directory), "fuzz_probe_spec.rb")
      File.write(path, <<~RUBY)
        RSpec.describe "Campaign probe", :fuzz do
          extend Fuzz::DSL
          property #{name.inspect}, target: "probe", cases: 1, #{body}
        end
      RUBY
      path
    end

    it "fails a worker that exits 0 after a property failed" do
      file = probe_spec("probe.fails", 'generate: ->(_) { Fuzz::Case.new(config: {}, input: "x", chunks: []) },
                                         model: ->(_) { { "end" => "ok" } }, run: ->(_) { { "end" => "other" } }')
      status, run, summary = supervise(nil, filtered: true, command: real_worker("--failure-exit-code", "0", file))
      expect([status, run["exit_status"], run["problems"]]).to eq(["failed", 0, ["property probe.fails failed"]])
      expect(summary).to include("| probe.fails | failed |")
    end

    it "records a property whose example ends by SystemExit as aborted" do
      file = probe_spec("probe.aborts", 'generate: ->(_) { abort("probe aborts") }, model: ->(_) { {} },
                                          run: ->(_) { {} }')
      status, run, = supervise(nil, filtered: true, command: real_worker(file))
      property = records.find { |record| record["type"] == "property" }
      expect([status, run["exit_status"], property["status"]]).to eq(["failed", 1, "aborted"])
      expect(run["problems"]).to include("property probe.aborts aborted")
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
      allow(supervisor).to receive(:warn) { calls << [:warn, File.exist?(supervisor.summary_path)] }
    end
    expect(status).to eq("stalled")
    expect(calls.first).to eq(:kill)
    expect(calls.grep(Array)).to eq([[:warn, true]])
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

  context "with a run clock the example moves past the deadline" do
    before do
      offset = 0
      real = FuzzCampaign::Supervisor.method(:monotonic)
      allow(FuzzCampaign::Supervisor).to receive(:monotonic) { real.call + offset }
      @expire = -> { offset += 3600 }
      allow(Process).to receive(:detach).and_wrap_original do |detach, pid|
        @waiter = detach.call(pid)
      end
    end

    def expect_incomplete(code, status, run, summary)
      expect([status, run["exit_status"], run.dig("case", "case")]).to eq(["deadline", code, 5])
      expect(summary).to include("Case `5` of `envelope.direction` was incomplete when the run deadline expired")
    end

    it "counts neither a zero nor a non-zero exit that a wait observed only after the deadline" do
      [0, 3].each do |code|
        status, run, summary = supervise(<<~RUBY) do
          environment(properties: ["envelope.direction"])
          progress("start", "envelope.direction", 5)
          exit!(#{code})
        RUBY
          allow(Process).to receive(:detach).and_wrap_original do |detach, pid|
            detach.call(pid).tap do |waiter|
              allow(waiter).to receive(:join).and_wrap_original do |join, *arguments|
                join.call(*arguments).tap { |exited| @expire.call if exited }
              end
            end
          end
        end
        expect_incomplete(code, status, run, summary)
      end
    end

    # The wrapped wait moves the clock past the deadline once the worker has
    # written its start record; reading the records then must wait for the
    # kill.
    it "kills a live worker at a due deadline before reading its records" do
      polls = []
      expired = false
      status, run, = supervise(<<~RUBY) do
        environment(properties: ["envelope.direction"])
        progress("start", "envelope.direction", 5)
        sleep
      RUBY
        progress_path = File.join(@directory, "progress.jsonl")
        allow(Process).to receive(:detach).and_wrap_original do |detach, pid|
          @waiter = detach.call(pid).tap do |waiter|
            allow(waiter).to receive(:join).and_wrap_original do |join, *arguments|
              join.call(*arguments).tap do
                next if expired || !File.size?(progress_path)

                expired = true
                @expire.call
              end
            end
          end
        end
        allow(FuzzCampaign::Progress).to receive(:new).and_wrap_original do |new, *arguments|
          new.call(*arguments).tap do |progress|
            allow(progress).to receive(:poll).and_wrap_original do |poll|
              poll.call.tap { polls << [expired, @waiter.alive?] }
            end
          end
        end
      end
      expect([status, run.dig("case", "case")]).to eq(["deadline", 5])
      expect(polls.select(&:first)).to eq([[true, false]])
    end

    # The worker exits on a signal the wrapped poll sends once it has read
    # the start record, after moving the clock past the deadline, and the
    # poll returns only once the worker is reaped.
    it "ends the run at the deadline when it passes while the records are read and the worker exits" do
      [0, 3].each do |code|
        released = false
        status, run, summary = supervise(<<~RUBY) do
          trap("USR1") { exit!(#{code}) }
          environment(properties: ["envelope.direction"])
          progress("start", "envelope.direction", 5)
          sleep
        RUBY
          allow(FuzzCampaign::Progress).to receive(:new).and_wrap_original do |new, *arguments|
            new.call(*arguments).tap do |progress|
              allow(progress).to receive(:poll).and_wrap_original do |poll|
                poll.call.tap do |started|
                  next if released || started.zero?

                  released = true
                  @expire.call
                  Process.kill("USR1", @waiter.pid)
                  expect(@waiter.join(5)).not_to be_nil
                end
              end
            end
          end
        end
        expect_incomplete(code, status, run, summary)
      end
    end
  end

  it "renders an interrupted case's replay paths as single shell words" do
    FileUtils.mkdir_p(@directory)
    FuzzCampaign::Records.append(@directory, type: "environment", replay: "vendor/fuzz/my rows.jsonl",
                                             files: { "terminal.grpc_client" => "spec/fuzz terminal_spec.rb" })
    FuzzCampaign::Records.append(@directory, type: "supervisor", status: "deadline", signal: 9, elapsed: 1, seed: 42,
                                             case: { property: "terminal.grpc_client", case: "rows.jsonl:4", seed: 42 })
    summary = File.read(FuzzCampaign::Summary.new(@directory).write)
    command = summary[/Replay its corpus case with `([^`]+)`/, 1]
    expect(Shellwords.split(command)).to eq(["CONNECTRPC_FUZZ_REPLAY=vendor/fuzz/my rows.jsonl",
                                             "CONNECTRPC_FUZZ_ONLY=terminal.grpc_client", "mise", "run", "fuzz",
                                             "--", "spec/fuzz terminal_spec.rb"])
  end

  it "fences an interrupted case's replay command so a backtick in a path cannot end it" do
    FileUtils.mkdir_p(@directory)
    FuzzCampaign::Records.append(@directory, type: "environment", replay: "vendor/fuzz/my`rows.jsonl",
                                             files: { "terminal.grpc_client" => "spec/fuzz_terminal_spec.rb" })
    FuzzCampaign::Records.append(@directory, type: "supervisor", status: "deadline", signal: 9, elapsed: 1, seed: 42,
                                             case: { property: "terminal.grpc_client", case: "rows.jsonl:4", seed: 42 })
    summary = File.read(FuzzCampaign::Summary.new(@directory).write)
    fence, command = summary.match(/Replay its corpus case with (`+) ?(.+?) ?\1\./).captures
    expect(command.scan(/`+/).map(&:size).max).to be < fence.size
    expect(Shellwords.split(command).first).to eq("CONNECTRPC_FUZZ_REPLAY=vendor/fuzz/my`rows.jsonl")
  end

  it "names an interrupted Async case with async:fuzz and a spec path relative to the gem" do
    FileUtils.mkdir_p(@directory)
    FuzzCampaign::Records.append(@directory, type: "environment",
                                             files: { "connect_head.async" =>
                                                      "gems/connectrpc-async/spec/connect_head_fuzz_spec.rb" })
    FuzzCampaign::Records.append(@directory, type: "supervisor", status: "deadline", signal: 9, elapsed: 1, seed: 42,
                                             cases: 150, case: { property: "connect_head.async", case: 7, seed: 42 })
    summary = File.read(FuzzCampaign::Summary.new(@directory, FuzzCampaign::Async::LANE).write)
    expect(summary).to include("# Async fuzz campaign on Ruby #{RUBY_VERSION}",
                               "CONNECTRPC_FUZZ_SEED=42 CONNECTRPC_FUZZ_CASES=150 mise run async:fuzz:campaign")
    command = summary[/Replay with `([^`]+)`/, 1]
    expect(Shellwords.split(command)).to eq(["CONNECTRPC_FUZZ_SEED=42", "CONNECTRPC_FUZZ_ONLY=connect_head.async",
                                             "CONNECTRPC_FUZZ_CASE=7", "mise", "run", "async:fuzz", "--",
                                             "spec/connect_head_fuzz_spec.rb"])
  end

  context "with a console that fails" do
    # Runs the supervisor with $stdout or $stderr replaced by console, in a
    # thread joined under a bound, and returns the status, the supervisor's
    # record and the summary, the class name of an error the run raised, or
    # nil on timeout. The thread does not report its error: reporting it to a
    # broken $stderr would never return.
    def supervise_with_console(console, body:, stream: :stdout, **, &)
      original = { stdout: $stdout, stderr: $stderr }
      stream == :stdout ? $stdout = console : $stderr = console
      runner = Thread.new do
        Thread.current.report_on_exception = false
        supervise(body, **, &)
      rescue StandardError => e
        [e.class.name]
      end
      runner.join(15)&.value
    ensure
      $stdout, $stderr = original.values_at(:stdout, :stderr)
    end

    # A pipe whose reader is closed, one whose buffer is full and never
    # read, and a console whose encoding cannot take the output.
    def consoles
      closed_reader, closed = IO.pipe
      closed_reader.close
      full_reader, full = IO.pipe
      loop { full.write_nonblock("x" * 65_536) }
    rescue IO::WaitWritable
      @pipes = [closed, full_reader, full]
      { "closed" => closed, "full" => full, "unencodable" => unencodable }
    end

    def unencodable
      Object.new.tap do |console|
        def console.write(*) = raise(Encoding::UndefinedConversionError, "unencodable console")
        def console.flush = nil
      end
    end

    after { @pipes&.each(&:close) }

    it "keeps logging and reports when stdout is closed or never drains, without stalling the worker" do
      consoles.each do |kind, console|
        result = supervise_with_console(console, body: "clean_suite\n$stdout.write('x' * 524_288)")
        expect([kind, result&.first, result&.dig(1, "elapsed")]).to match([kind, "passed", be < 10])
        expect(File.size(File.join(@directory, "output.log"))).to eq(524_288)
      end
    end

    it "writes the report on a stall kill when stderr is closed or full" do
      consoles.each do |kind, console|
        result = supervise_with_console(console, stream: :stderr, stall: 0.5, body: <<~RUBY) do |supervisor|
          progress("start", "envelope.direction", 7)
          sleep
        RUBY
          allow(supervisor).to receive(:warn).and_call_original
        end
        expect([kind, result&.first, result&.dig(1, "case", "case")]).to eq([kind, "stalled", 7])
        expect(result.last).to include("Case `7` of `envelope.direction` stalled and was killed.")
      end
    end

    it "makes main exit non-zero on an invalid setting when stderr is full" do
      original = $stderr
      $stderr = consoles.fetch("full")
      runner = Thread.new do
        Thread.current.report_on_exception = false
        FuzzCampaign.main([], { "CONNECTRPC_FUZZ_STALL" => "7" })
      rescue SystemExit => e
        e.status
      end
      expect(runner.join(10)&.value).to eq(1)
    ensure
      $stderr = original
      runner&.kill
    end

    it "makes main exit with the campaign status when stdout is closed" do
      supervisor = instance_double(described_class, run: "passed", summary_path: "summary.md")
      allow(described_class).to receive(:new).and_return(supervisor)
      original = $stdout
      $stdout = consoles.fetch("closed")
      expect { FuzzCampaign.main([], { "CONNECTRPC_FUZZ_SEED" => "1" }) }
        .to raise_error(SystemExit) { |error| expect(error.status).to eq(0) }
    ensure
      $stdout = original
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

# The hyper lane against scripted test binaries run through the real launcher,
# gems/connectrpc-hyper/scripts/fuzz.rb, which appends the `finished` record
# only after the binary exits 0. Each binary appends the records the Rust
# harness (ext/connectrpc_hyper/src/fuzz/mod.rs) writes.
RSpec.describe FuzzCampaign::Hyper do
  around do |example|
    Dir.mktmpdir("connectrpc-fuzz-hyper-") do |directory|
      @directory = File.join(directory, "report")
      @binary = File.join(directory, "fuzz-binary")
      example.run
    end
  end

  # Runs a scripted binary whose Ruby source is body, after binary_helpers,
  # or a build that returns problem. Returns the status, the supervisor's
  # record and the summary.
  def supervise(body, selection: {}, stall: 20, filtered: false, problem: nil, cases: 3.0)
    File.write(@binary, "#!#{RbConfig.ruby}\nrequire \"json\"\n#{binary_helpers}\n#{body}\n")
    File.chmod(0o755, @binary)
    build = ->(_directory) { problem ? [nil, problem] : [@binary, nil] }
    selection = { "seed" => 42, "cases" => cases, "only" => nil, "case" => nil, "replay" => nil }.merge(selection)
    lane = described_class::Lane.new(selection, [], build: build)
    settings = FuzzCampaign::Settings.new(seed: 42, cases: cases, deadline: 20, stall: stall)
    supervisor = FuzzCampaign::Supervisor.new(directory: @directory, settings: settings, command: nil,
                                              filtered: filtered, lane: lane)
    allow(supervisor).to receive(:warn)
    status = supervisor.run
    [status, records.last, File.read(supervisor.summary_path)]
  end

  def binary_helpers = <<~RUBY
    def record(type, **fields)
      return unless ENV.key?("CONNECTRPC_FUZZ_REPORT")

      File.open(File.join(ENV.fetch("CONNECTRPC_FUZZ_REPORT"), "campaign.jsonl"), "a") do |file|
        file.puts(JSON.generate({ type: type, **fields }))
      end
    end

    def progress(event, name, index, **fields)
      return unless ENV.key?("CONNECTRPC_FUZZ_PROGRESS")

      File.open(ENV.fetch("CONNECTRPC_FUZZ_PROGRESS"), "a") do |file|
        file.puts(JSON.generate({ event: event, property: name, seed: 42, case: index, **fields }))
      end
    end

    PROPERTIES = ["frame_tap.read", "frame_tap.write"].freeze

    def environment(seed: 42, only: nil, replay: nil, cases: 3.0, index: nil)
      record("environment", lane: "hyper", seed: seed, cases: cases, only: only, case: index, replay: replay,
                            properties: PROPERTIES, replay_task: "hyper:fuzz")
    end

    def property(name, status: "passed", base: 1, planned: 3, generated: 3, discarded: 0, corpus: 2)
      progress("start", name, 0)
      progress("finish", name, 0, outcome: "pass")
      record("property", property: name, file: "ext/connectrpc_hyper/src/wire/fuzz.rs", status: status,
                         elapsed: 0.1, floor: 0.25, corpus: corpus, pending: 0, generated: generated,
                         discarded: discarded, targeted: generated, base: base, planned: planned,
                         outcomes: { "started" => generated })
    end

    def clean_run(ran: PROPERTIES, only: nil, cases: 3.0, index: nil, **fields)
      environment(only: only, cases: cases, index: index)
      ran.each { |name| property(name, **fields) }
    end
  RUBY

  def records = File.readlines(File.join(@directory, "campaign.jsonl")).map { |line| JSON.parse(line) }

  it "passes a clean run once the launcher records the binary's end, and runs the binary serially" do
    status, run, summary = supervise(<<~RUBY)
      abort "arguments" unless ARGV == ["fuzz_", "--test-threads=1", "--nocapture"]
      clean_run
    RUBY
    expect(status).to eq("passed")
    expect(records.map { |record| record["type"] }.last(2)).to eq(%w[finished supervisor])
    expect(run).to include("status" => "passed", "exit_status" => 0)
    expect(summary).to start_with("# Hyper fuzz campaign\n\nResult: **passed** (exit 0)")
    expect(summary).to include("CONNECTRPC_FUZZ_SEED=42 CONNECTRPC_FUZZ_CASES=3 mise run hyper:fuzz:campaign`.",
                               "| frame_tap.read | passed | 2 | 0 | 3 | 0 | 100.0% (25%) | 0.1 | started 3 |")
  end

  it "fails a clean exit without the environment record, or one that ran with another selection" do
    status, run, = supervise('property("frame_tap.read")')
    expect([status, run["problems"]]).to eq(["failed", ["the worker never recorded its environment"]])

    status, run, = supervise("environment(seed: 41)\nPROPERTIES.each { |name| property(name) }")
    expect([status, run["problems"]]).to eq(["failed", ["the worker ran with seed 41, not 42"]])
  end

  it "fails a clean exit that skipped a selected property or recorded one twice" do
    status, run, = supervise('clean_run(ran: ["frame_tap.read"])')
    expect([status, run["problems"]]).to eq(["failed", ["declared property frame_tap.write did not run"]])
    expect(supervise('clean_run(ran: ["frame_tap.read"], only: ["frame_tap.read"])',
                     selection: { "only" => ["frame_tap.read"] }).first).to eq("passed")
    expect(supervise('clean_run(ran: ["frame_tap.read"])', filtered: true).first).to eq("passed")

    status, run, = supervise('clean_run(ran: ["frame_tap.read", "frame_tap.read", "frame_tap.write"])')
    expect([status, run["problems"]]).to eq(["failed", ["property frame_tap.read recorded 2 results"]])
  end

  it "fails a short run and a run whose generated cases were all discarded" do
    status, run, summary = supervise("clean_run(generated: 2)")
    expect([status, run["problems"]]).to eq(["failed", ["property frame_tap.read ran 2 of 3 planned generated cases",
                                                        "property frame_tap.write ran 2 of 3 planned generated cases"]])
    expect(summary).to include("- property frame_tap.read ran 2 of 3 planned generated cases")

    status, run, = supervise("clean_run(generated: 0, discarded: 3)")
    expect([status, run["problems"]]).to eq(["failed", %w[frame_tap.read frame_tap.write].map do |name|
      "property #{name} executed 0 of 3 planned generated cases; the rest were discarded"
    end])
  end

  it "fails a run whose records plan other than each base case count at the run's multiplier" do
    [0, 1].each do |planned|
      status, run, = supervise("clean_run(cases: 300.0, base: 1000, planned: #{planned}, generated: #{planned})",
                               cases: 300.0)
      expect([status, run["problems"]]).to eq(["failed", %w[frame_tap.read frame_tap.write].map do |name|
        "property #{name} planned #{planned} generated cases, not 300000 (1000 at multiplier 300)"
      end])
    end
    expect(supervise("clean_run(cases: 300.0, base: 1000, planned: 300_000, generated: 300_000)",
                     cases: 300.0).first).to eq("passed")

    status, run, = supervise("clean_run(base: 0, planned: 0, generated: 0)")
    expect([status, run["problems"]]).to eq(["failed", %w[frame_tap.read frame_tap.write].map do |name|
      "property #{name} recorded base case count 0, not a positive integer"
    end])
  end

  it "plans one generated case for a CONNECTRPC_FUZZ_CASE run" do
    body = "clean_run(index: 9, base: 1000, planned: %<planned>d, generated: %<planned>d)"
    expect(supervise(format(body, planned: 1), selection: { "case" => 9 }).first).to eq("passed")

    status, run, = supervise(format(body, planned: 3), selection: { "case" => 9 })
    expect([status, run["problems"]]).to eq(["failed", %w[frame_tap.read frame_tap.write].map do |name|
      "property #{name} planned 3 generated cases, not 1 (CONNECTRPC_FUZZ_CASE)"
    end])
  end

  it "fails an exit 0 that left an earlier case or attempt open behind later ones that finished" do
    status, run, summary = supervise(<<~RUBY)
      clean_run
      progress("start", "frame_tap.read", 7)
      progress("start", "frame_tap.read", 8)
      progress("finish", "frame_tap.read", 8, outcome: "pass")
      progress("start", "frame_tap.write", 4, attempt: 1)
      progress("start", "frame_tap.write", 4, attempt: 2)
      progress("finish", "frame_tap.write", 4, attempt: 2, outcome: "pass")
    RUBY
    expect([status, run["exit_status"], run["problems"]])
      .to eq(["failed", 0, ["case 7 of frame_tap.read started without finishing",
                            "case 4 attempt 1 of frame_tap.write started without finishing"]])
    expect(summary).to include("- case 7 of frame_tap.read started without finishing")
  end

  it "fails an exit 0 that left a case open" do
    status, run, summary = supervise("clean_run\nprogress(\"start\", \"frame_tap.write\", 2)")
    expect([status, run["exit_status"], run["problems"]])
      .to eq(["failed", 0, ["case 2 of frame_tap.write started without finishing"]])
    expect(summary).to include("- case 2 of frame_tap.write started without finishing")
  end

  it "fails a replay that skipped rows or ran none" do
    replay = File.join(File.dirname(@directory), "replay.jsonl")
    File.write(replay, "#{JSON.generate(property: 'frame_tap.read')}\n" * 2)
    selection = { "replay" => replay, "only" => ["frame_tap.read"] }
    body = "environment(only: [\"frame_tap.read\"], replay: #{replay.inspect})\n" \
           "property(\"frame_tap.read\", planned: 0, generated: 0, corpus: %d)"
    expect(supervise(format(body, 2), selection: selection).first).to eq("passed")

    status, run, = supervise(format(body, 1), selection: selection)
    expect([status, run["problems"]]).to eq(["failed", ["property frame_tap.read replayed 1 of 2 rows in #{replay}"]])

    File.write(replay, "")
    status, run, = supervise(format(body, 0), selection: selection)
    expect([status, run["problems"]]).to eq(["failed", ["the replay ran no row"]])
  end

  it "records no end when the binary fails, and names a stalled case with the hyper replay command" do
    status, run, = supervise("clean_run\nexit 3")
    expect([status, run["exit_status"]]).to eq(["failed", 3])
    expect(records.map { |record| record["type"] }).not_to include("finished")

    status, run, summary = supervise(<<~RUBY, stall: 0.5)
      environment
      progress("start", "frame_tap.read", 5)
      Process.kill("STOP", Process.pid)
    RUBY
    expect([status, run.dig("case", "case")]).to eq(["stalled", 5])
    expect(summary).to include("Case `5` of `frame_tap.read` stalled and was killed. Seed 42. Replay with " \
                               "`CONNECTRPC_FUZZ_SEED=42 CONNECTRPC_FUZZ_ONLY=frame_tap.read " \
                               "CONNECTRPC_FUZZ_CASE=5 mise run hyper:fuzz`.")
  end

  it "fails without starting a worker when the test binary does not build" do
    expect(Process).not_to receive(:spawn)
    status, run, summary = supervise("", problem: "the test binary did not build (exit 101); see build.log")
    expect([status, run["exit_status"], run["problems"]])
      .to eq(["failed", nil, ["the test binary did not build (exit 101); see build.log"]])
    expect(summary).to include("Result: **failed** (no worker started)",
                               "- the test binary did not build (exit 101); see build.log")
  end

  # The focused `mise run hyper:fuzz` path of the launcher, with a scripted
  # `cargo` on PATH in place of the build: by default it prints the JSON
  # message naming a scripted test binary, which gets the launcher's
  # arguments and writes the records the Rust harness writes. build replaces
  # the scripted build's Ruby source. Returns the PATH directory.
  def scripted(body, build: nil)
    bin = File.join(File.dirname(@directory), "bin")
    binary = File.join(bin, "test-binary")
    FileUtils.mkdir_p(bin)
    File.write(binary, "#!#{RbConfig.ruby}\nrequire \"json\"\n#{binary_helpers}\n#{body}\n")
    build ||= <<~RUBY
      abort "arguments" unless ARGV == %w[test --locked --lib --no-run --message-format=json-render-diagnostics]
      puts JSON.generate(reason: "compiler-artifact", profile: { test: false }, executable: nil)
      puts JSON.generate(reason: "compiler-artifact", profile: { test: true }, executable: #{binary.inspect})
    RUBY
    File.write(File.join(bin, "cargo"), "#!#{RbConfig.ruby}\nrequire \"json\"\n#{build}\n")
    [binary, File.join(bin, "cargo")].each { |file| File.chmod(0o755, file) }
    bin
  end

  def launcher_environment(bin)
    variables = %w[SEED CASES ONLY CASE REPLAY REPORT PROGRESS].to_h { |name| ["CONNECTRPC_FUZZ_#{name}", nil] }
    variables.merge("PATH" => "#{bin}:#{ENV.fetch('PATH')}")
  end

  # Runs the launcher on scripted; returns the exit status and stderr.
  def launch(body, *, env: {}, build: nil)
    _, errors, status = Open3.capture3(launcher_environment(scripted(body, build: build)).merge(env), RbConfig.ruby,
                                       File.join(FuzzCampaign::ROOT, "gems/connectrpc-hyper/scripts/fuzz.rb"),
                                       *)
    [status.exitstatus, errors]
  end

  # A child that records the signal it gets, and whether the report
  # directory still existed then, before it dies by that signal.
  def stopper(signal, started, received) = <<~RUBY
    Signal.trap(#{signal.inspect}) do
      report = ENV.fetch("CONNECTRPC_FUZZ_REPORT", nil)
      File.write(#{received.inspect}, JSON.generate([#{signal.inspect}, report, report && File.directory?(report)]))
      Signal.trap(#{signal.inspect}, "SYSTEM_DEFAULT")
      Process.kill(#{signal.inspect}, Process.pid)
    end
    File.write(#{started.inspect}, Process.pid.to_s)
    sleep
  RUBY

  describe "the focused launcher" do
    it "builds the test binary, then runs it from the crate with the fuzz_ filter" do
      status, errors = launch(<<~RUBY)
        abort "arguments" unless ARGV == %w[fuzz_ --nocapture]
        abort "directory \#{Dir.pwd}" unless Dir.pwd.end_with?("/gems/connectrpc-hyper/ext/connectrpc_hyper")
        clean_run(cases: 1.0, base: 3)
      RUBY
      expect([status, errors]).to eq([0, ""])
    end

    it "keeps a failing test binary's exit status" do
      expect(launch("clean_run(cases: 1.0, base: 3)\nexit 3")).to eq([3, ""])
    end

    it "exits with a failed build's status without running the test binary" do
      ran = File.join(File.dirname(@directory), "ran")
      status, errors = launch("File.write(#{ran.inspect}, '')", build: "warn 'error: could not compile'\nexit 101")
      expect([status, errors, File.exist?(ran)]).to eq([101, "error: could not compile\n", false])
    end

    it "fails a build that names no test binary" do
      status, errors = launch("", build: "puts JSON.generate(reason: 'build-finished', success: true)")
      expect([status, errors]).to eq([1, "hyper:fuzz: cargo built no test binary\n"])
    end

    it "fails an exit 0 whose test binary arguments selected no property test" do
      status, errors = launch("", "--exact", "fuzz_frame_tap_read", env: { "CONNECTRPC_FUZZ_ONLY" => "nope" })
      expect([status, errors]).to eq([1, "hyper:fuzz: no property test ran; no fuzz_ test matched the test " \
                                         "binary arguments\n"])
    end

    it "fails an exit 0 whose replay ran no row or skipped rows of a property that ran" do
      replay = File.join(File.dirname(@directory), "replay.jsonl")
      File.write(replay, "#{JSON.generate(property: 'frame_tap.write')}\n" * 2)
      body = "environment(cases: 1.0, replay: #{replay.inspect})\nproperty(\"frame_tap.%s\", planned: 0, " \
             "generated: 0, corpus: %d)"
      status, errors = launch(format(body, "read", 0), "--skip", "fuzz_frame_tap_write",
                              env: { "CONNECTRPC_FUZZ_REPLAY" => replay })
      expect([status, errors]).to eq([1, "hyper:fuzz: the replay ran no row\n"])

      status, errors = launch(format(body, "write", 1), "--skip", "fuzz_frame_tap_read",
                              env: { "CONNECTRPC_FUZZ_REPLAY" => replay })
      expect([status, errors]).to eq([1, "hyper:fuzz: property frame_tap.write replayed 1 of 2 rows in #{replay}\n"])
      expect(launch(format(body, "write", 2), "--skip", "fuzz_frame_tap_read",
                    env: { "CONNECTRPC_FUZZ_REPLAY" => replay })).to eq([0, ""])
    end

    it "exits by the signal that ended the build or the test binary" do
      interrupt = "Process.kill(\"INT\", Process.pid)\nsleep"
      [{ build: interrupt }, {}].each do |options|
        _, status = Open3.capture2e(launcher_environment(scripted(interrupt, **options)), RbConfig.ruby,
                                    File.join(FuzzCampaign::ROOT, "gems/connectrpc-hyper/scripts/fuzz.rb"))
        expect(status.termsig).to eq(Signal.list.fetch("INT")), options.inspect
      end
    end

    # A signal sent to the launcher alone, as mise forwards TERM to its task,
    # must reach the running child rather than leave it running without its
    # report directory: cargo would not pass it on to the test binary.
    [["TERM", :build], ["TERM", :binary], ["HUP", :binary], ["QUIT", :binary]].each do |signal, phase|
      it "forwards #{signal} to the #{phase == :build ? 'build' : 'test binary'} and exits by it" do
        base = File.dirname(@directory)
        started = File.join(base, "child.pid")
        received = File.join(base, "child.signal")
        script = stopper(signal, started, received)
        bin = phase == :build ? scripted("", build: script) : scripted(script)
        launcher = Process.spawn(launcher_environment(bin), RbConfig.ruby,
                                 File.join(FuzzCampaign::ROOT, "gems/connectrpc-hyper/scripts/fuzz.rb"),
                                 out: File::NULL, err: File::NULL, pgroup: true)
        begin
          deadline = Fuzz.now + 10
          sleep(0.01) until File.size?(started) || Fuzz.now > deadline
          expect(File.size?(started)).to be_truthy, "the #{phase} never started"
          Process.kill(signal, launcher)
          deadline = Fuzz.now + 10
          sleep(0.01) until (status = Process.wait2(launcher, Process::WNOHANG)&.last) || Fuzz.now > deadline
          expect(status).to be_truthy, "the launcher did not exit after #{signal}"
          seen, report, existed = File.exist?(received) ? JSON.parse(File.read(received)) : []
          expect([status.termsig, seen]).to eq([Signal.list.fetch(signal), signal])
          expect([existed, File.exist?(report)]).to eq([true, false]) if phase == :binary
        ensure
          begin
            Process.kill("KILL", -launcher)
          rescue Errno::ESRCH
            nil
          end
          begin
            Process.wait(launcher)
          rescue Errno::ECHILD
            nil
          end
        end
      end
    end

    it "fails an exit 0 that planned other than each property's base case count" do
      status, errors = launch("clean_run(cases: 2.0, base: 3, planned: 3, generated: 3)",
                              env: { "CONNECTRPC_FUZZ_CASES" => "2" })
      expect([status, errors]).to eq([1, %w[read write].map do |name|
        "hyper:fuzz: property frame_tap.#{name} planned 3 generated cases, not 6 (3 at multiplier 2)\n"
      end.join])
    end
  end
end
