# frozen_string_literal: true

require "json"
require "open3"
require "rbconfig"
require "socket"
require "tmpdir"
require_relative "../bench/lib/check"
require_relative "../bench/lib/control"
require_relative "../bench/lib/environment"
require_relative "../bench/lib/histogram"
require_relative "../bench/lib/host_check"
require_relative "../bench/lib/host_hook"
require_relative "../bench/lib/host_side"
require_relative "../bench/lib/ledger"
require_relative "../bench/lib/matrix"
require_relative "../bench/lib/order"
require_relative "../bench/lib/reconcile"
require_relative "../bench/lib/runner"
require_relative "../bench/lib/side"
require_relative "../bench/lib/sides"
require_relative "../bench/lib/summary"
require_relative "../bench/lib/supervisor"
require_relative "../bench/ruby/falcon_watcher"

# The benchmark harness self-test (docs/plans/benchmarks.md, "Verification
# map"). Stub sides (bench/stubs/) run as real processes under the real
# supervisor and control protocol, with stdlib and the dependency-free core
# library only, so no package bundle is needed.
module BenchHarnessSpec
  ROOT = File.expand_path("..", __dir__)
  # Stub sides need no bundle; this keeps the child from loading Bundler.
  ENV_CLEAN = { "RUBYOPT" => nil, "BUNDLE_GEMFILE" => nil, "BUNDLER_SETUP" => nil, "RUBYLIB" => nil }.freeze
  # A side that works ends well within these budgets, so only a broken one or a
  # stalled CI runner spends them. An example about a deadline shortens its own.
  TIMING = Bench::Timing.new(warmup: 0.3, window: 0.6, drain: 30.0, lead: 0.5, prepare: 20.0, cleanup: 10.0)

  module_function

  def server_spec(work, config = {})
    Bench::SideSpec.new(name: "stub server", role: :server, command: [RbConfig.ruby, "bench/stubs/server.rb"],
                        env: ENV_CLEAN, chdir: ROOT,
                        config: { "ledger_path" => File.join(work, Bench::Reconcile::LEDGER_FILE),
                                  "connections_path" => File.join(work, Bench::Reconcile::CONNECTIONS_FILE),
                                  "http" => 2 }.merge(config))
  end

  def client_spec(work, config = {}, mode: "client")
    Bench::SideSpec.new(name: "stub client", role: :client, command: [RbConfig.ruby, "bench/stubs/client.rb", mode],
                        env: ENV_CLEAN, chdir: ROOT,
                        config: { "payload" => 64, "loop" => "closed", "concurrency" => 1, "protocol" => "connect",
                                  "connections" => "pooled", "call_timeout_s" => 5,
                                  "records_path" => File.join(work, "client.calls") }.merge(config))
  end

  # The stub Ruby host (bench/stubs/host.rb) around the real HostSide.
  def host_spec(work, config = {})
    Bench::SideSpec.new(name: "stub host", role: :server, command: [RbConfig.ruby, "bench/stubs/host.rb"],
                        env: ENV_CLEAN, chdir: ROOT,
                        config: { "payload" => 64,
                                  "totals_path" => File.join(work, Bench::Reconcile::TOTALS_FILE) }.merge(config))
  end

  # The stub server and client, or the stub host and a client recording its
  # dials.
  def specs(work, server, client, host)
    return [server_spec(work, server), client_spec(work, client)] unless host

    dials = File.join(work, Bench::Reconcile::DIALS_FILE)
    [host_spec(work, host), client_spec(work, client.merge("dials_path" => dials))]
  end

  # Runs one stub run; returns the result, the work directory's call records
  # and the schedule, read before the work directory goes. host: the stub
  # host's config, which replaces the stub server and makes the stub client
  # record dials for driver-side evidence with host totals.
  def run(server: {}, client: {}, rule: :full_reuse, timing: TIMING, evidence: "port-paired", host: nil)
    Dir.mktmpdir("bench-harness-") do |work|
      model = client.fetch("connections", "pooled").to_sym
      evidence = "driver-side" if host
      reconcile = lambda do |schedule, dir|
        Bench::Reconcile.for_run(schedule: schedule, work: dir, connections_model: model, rule: rule, http: 2,
                                 evidence: evidence, host_totals: !host.nil?)
      end
      server_side, client_side = specs(work, server, client, host)
      executor = Bench::RunExecutor.new(id: "stub", work: work, server: server_side, client: client_side,
                                        timing: timing, reconcile: reconcile)
      executor.execute
      calls_path = File.join(work, "client.calls")
      calls = begin
        File.exist?(calls_path) ? Bench::Ledger.read_calls(calls_path) : []
      rescue ArgumentError
        []
      end
      schedule = executor.result["schedule"] && Bench::Schedule.from(executor.result["schedule"].transform_keys(&:to_s))
      return [executor.result, calls, schedule]
    end
  end

  def group_alive?(pid)
    Process.kill(0, -pid)
    true
  rescue Errno::ESRCH
    false
  end

  # Processes whose environment carries the marker.
  def marked(marker)
    Dir.glob("/proc/[0-9]*/environ").filter_map do |path|
      File.binread(path).split("\0").include?("BENCH_STUB_MARKER=#{marker}") ? Integer(path[%r{/proc/(\d+)/}, 1]) : nil
    rescue SystemCallError
      nil
    end
  end

  # Polls a condition until it holds or the deadline passes; returns its
  # last value.
  def poll(seconds)
    deadline = Bench.now + (seconds * 1e9)
    loop do
      value = yield
      return value if value || Bench.now > deadline

      Thread.pass
      sleep(0.01)
    end
  end

  # Stub sides for the runner: each entry's stub client against the stub
  # server. server: a config hash, or a callable taking the group. hook: a
  # callable taking the group and entry before the sides are built.
  class StubSides
    attr_reader :works

    # engine: the HTTP/2 engine the stub client must report, which it does
    # only when its config has "h2_engine".
    def initialize(server: {}, client: {}, hook: nil, engine: nil)
      @server = server
      @client = client
      @engine = engine && { "client" => engine }
      @hook = hook
      @works = []
    end

    def run(group, entry, work:, loop_config:)
      @works << work
      @hook&.call(group, entry)
      client = { "concurrency" => 1 }.merge(@client).merge(loop_config)
      client["connections"] = "per_call" if entry.connections == :per_call
      server = @server.respond_to?(:call) ? @server.call(group) : @server
      [BenchHarnessSpec.server_spec(work, server), BenchHarnessSpec.client_spec(work, client).with(engine: @engine)]
    end

    def with_yjit = self
  end

  # A side's control channel in-process: yields commands (a callable is
  # called as it is reached) and keeps every event.
  class FakeControl
    attr_reader :events

    def initialize(commands)
      @commands = commands
      @events = []
    end

    def each_command
      @commands.each { |command| yield(command.respond_to?(:call) ? command.call : command) }
    end

    def emit(event) = @events << event
  end

  # An in-process client adapter that echoes each payload and keeps the
  # expiry each call received.
  class EchoAdapter
    attr_reader :expiries

    def initialize = @expiries = Thread::Queue.new
    def admission_budget = nil
    def load(_config) = {}
    def build(_config) = nil
    def encodings = Bench::ClientSide::ENCODINGS
    def gauges = nil
    def close = nil

    def call(id, buffer, timeout_s:, expiry_ns:)
      @expiries << [id, expiry_ns, timeout_s]
      buffer.dup
    end
  end

  # Runs an open-loop ClientSide in this process; returns its events and
  # call records.
  def open_in_process(adapter, rate:, deadline_s:, pool: 2, window_ms: 300)
    Dir.mktmpdir("bench-inprocess-") do |dir|
      path = File.join(dir, "client.calls")
      config = { "payload" => 64, "loop" => "open", "pool" => pool, "rate" => rate, "deadline_s" => deadline_s,
                 "records_path" => path }
      schedule = lambda do
        warmup = Bench.now + 50_000_000
        { "cmd" => "schedule", "warmup_start" => warmup, "window_start" => warmup + 100_000_000,
          "window_end" => warmup + 100_000_000 + (window_ms * 1_000_000) }
      end
      control = FakeControl.new([{ "cmd" => "prepare", "config" => config }, schedule, { "cmd" => "finish" }])
      Bench::ClientSide.new(adapter, control: control).run
      [control.events, Bench::Ledger.read_calls(path)]
    end
  end

  # Arrivals at a constant rate from the warm-up's start whose intended
  # start falls in the window: the open-loop cohort by definition (D2).
  def expected_cohort(schedule, rate)
    interval = 1e9 / rate
    (0..).lazy.map { |arrival| schedule.warmup_start + (arrival * interval).round }
         .take_while { |intended| intended < schedule.window_end }.count { |intended| schedule.in_window?(intended) }
  end
end

RSpec.describe "Benchmark harness" do
  let(:root) { BenchHarnessSpec::ROOT }

  def stub(**) = BenchHarnessSpec.run(**)

  def failure_of(result) = result.fetch("failure", {})

  # A run's result without the sides' records, which grow with the calls.
  def explain(result) = result.except("sides").inspect

  describe "a broken side fails the run" do
    it "passes the unplanted stubs, with reconciled port-paired connection evidence" do
      result, calls, = stub(client: { "concurrency" => 2 })
      expect(result["status"]).to eq("passed"), result.inspect
      expect(result.dig("reconcile", "evidence")).to eq("port-paired")
      expect(result.dig("reconcile", "status")).to eq("passed")
      expect(result.dig("sides", "client", "encodings")).to eq(Bench::ClientSide::ENCODINGS)
      expect(calls.size).to be > 2
    end

    {
      "corrupt" => [{}, "payload byte"],
      "status" => [{}, "HTTP status 500"],
      "no_trailer" => [{ "protocol" => "grpc" }, "missing grpc-status trailer"],
      "gzip" => [{}, "response encoding gzip"],
      "short_stream" => [{ "messages" => 3 }, "stream carried 2 messages, expected 3"]
    }.each do |plant, (client, message)|
      it "fails a run whose server plants #{plant}, naming the client that checked it" do
        server = { "plant" => plant }
        server["messages"] = client["messages"] if client["messages"]
        result, = stub(server: server, client: client)
        expect(result["status"]).to eq("failed"), explain(result)
        expect(failure_of(result)).to include("side" => "stub client")
        expect(failure_of(result)["message"]).to include(message)
      end
    end

    it "passes a three-message stream when nothing is planted" do
      result, = stub(server: { "messages" => 3 }, client: { "messages" => 3 })
      expect(result["status"]).to eq("passed"), result.inspect
    end

    it "fails a client configured with an encoding other than the scenario's identity" do
      result, = stub(client: { "send_encoding" => "gzip" })
      expect(result["status"]).to eq("failed")
      expect(failure_of(result)).to include("side" => "stub client", "kind" => "check")
      expect(failure_of(result)["message"]).to include("encoding check failed", '"send" => "gzip"')
    end

    it "fails a run whose call records end mid-record, naming the client" do
      result, = stub(client: { "plant" => "truncated_calls" })
      expect(result["status"]).to eq("failed")
      expect(failure_of(result)).to include("side" => "stub client", "kind" => "records")
      expect(failure_of(result)["message"]).to include("not whole records")
    end
  end

  describe "the control protocol" do
    {
      "premature_eof" => ["protocol", "output ended before prepared"],
      "malformed" => ["protocol", "malformed output while waiting for scheduled"],
      "delayed_ack" => ["late", "did not send scheduled before the warm-up started"],
      "unexpected_output" => ["protocol", "sent unexpected output"],
      "truncated" => ["protocol", "truncated output"],
      "nonzero_exit" => ["exit", "exit status 3 after its record"]
    }.each do |fault, (kind, message)|
      %w[client server].each do |role|
        it "fails the run naming the #{role} when it plants #{fault}" do
          result, = stub(**{ role.to_sym => { "fault" => fault } })
          expect(result["status"]).to eq("failed")
          expect(failure_of(result)).to include("side" => "stub #{role}", "kind" => kind)
          expect(failure_of(result)["message"]).to include(message)
        end
      end
    end

    it "kills a hung side at the run deadline, names it, and leaves no process of its group" do
      pids = []
      allow(Process).to receive(:spawn).and_wrap_original do |original, *args, **options|
        original.call(*args, **options).tap { |pid| pids << pid }
      end
      result, = stub(client: { "fault" => "hang" }, timing: BenchHarnessSpec::TIMING.with(drain: 3.0))
      expect(result["status"]).to eq("hung")
      expect(failure_of(result)).to include("side" => "stub client")
      expect(failure_of(result)["message"]).to include("did not send record by its deadline")
      expect(result["survivors"]).to be_nil
      expect(pids.size).to eq(2)
      expect(pids.none? { |pid| BenchHarnessSpec.group_alive?(pid) }).to be(true)
    end

    describe "an interrupt that arrives while a side is spawning" do
      # Raises Interrupt in the spawning thread right after the nth spawn
      # returns, the moment between the spawn and the side's registration.
      def interrupt_spawn(nth, pids)
        allow(Process).to receive(:spawn).and_wrap_original do |original, *args, **options|
          original.call(*args, **options).tap do |pid|
            pids << pid
            Thread.current.raise(Interrupt, "during spawn") if pids.size == nth
          end
        end
      end

      def expect_stopped(executor, pids)
        thread = Thread.new do
          Thread.current.report_on_exception = false
          executor.execute
        end
        expect { thread.join }.to raise_error(Interrupt, "during spawn")
        expect(pids).not_to be_empty
        expect(pids.select { |pid| BenchHarnessSpec.group_alive?(pid) }).to eq([])
      ensure
        pids.each { |pid| Process.kill("KILL", -pid) if BenchHarnessSpec.group_alive?(pid) }
      end

      it "still stops the side it spawned" do
        pids = []
        interrupt_spawn(1, pids)
        Dir.mktmpdir("bench-spawn-") do |work|
          executor = Bench::RunExecutor.new(id: "spawn", work: work, server: BenchHarnessSpec.server_spec(work),
                                            client: BenchHarnessSpec.client_spec(work),
                                            timing: BenchHarnessSpec::TIMING, reconcile: ->(*) {})
          expect_stopped(executor, pids)
        end
      end

      it "still stops a first-call process it spawned" do
        pids = []
        interrupt_spawn(2, pids)
        Dir.mktmpdir("bench-spawn-") do |work|
          executor = Bench::FirstCallExecutor.new(
            processes: 3, id: "spawn", work: work, server: BenchHarnessSpec.server_spec(work),
            client: BenchHarnessSpec.client_spec(work, {}, mode: "first_call"), timing: BenchHarnessSpec::TIMING,
            reconcile: ->(*) {}
          )
          expect_stopped(executor, pids)
          expect(pids.size).to eq(2)
        end
      end
    end
  end

  describe "the supervisor's own status" do
    let(:dir) { Dir.mktmpdir("bench-signal-") }
    let(:out) { File.join(dir, "results") }
    let(:marker) { "spec-#{Process.pid}-#{rand(1 << 30)}" }

    after do
      BenchHarnessSpec.marked(marker).each do |pid|
        Process.kill("KILL", pid)
      rescue Errno::ESRCH
        nil
      end
      FileUtils.rm_rf(dir)
    end

    # Starts the stub supervisor and waits until both of its sides run.
    def start_supervisor
      pid = Process.spawn(BenchHarnessSpec::ENV_CLEAN, RbConfig.ruby, "bench/stubs/runner.rb", out, marker,
                          chdir: root, err: File.join(dir, "supervisor.stderr"), out: File::NULL)
      sides = BenchHarnessSpec.poll(20) { (found = BenchHarnessSpec.marked(marker)).size >= 2 && found }
      expect(sides).to be_truthy, "the stub supervisor's sides never started"
      pid
    end

    def supervisor_record = File.readlines(File.join(out, "results.jsonl")).map { |line| JSON.parse(line) }.last

    it "records a SIGTERM as interrupted and leaves no side process behind" do
      pid = start_supervisor
      Process.kill("TERM", pid)
      _, status = Process.wait2(pid)
      expect(supervisor_record).to include("type" => "supervisor", "status" => "interrupted", "reason" => "SIGTERM")
      expect(status.exitstatus).to eq(1)
      expect(BenchHarnessSpec.marked(marker)).to eq([])
      expect(Dir.exist?(File.join(dir, ".work"))).to be(true)
      expect(Dir.children(File.join(dir, ".work"))).to eq([])
    end

    it "leaves raw stderr outside the results directory when the supervisor is killed outright" do
      pid = start_supervisor
      logs = BenchHarnessSpec.poll(20) do
        (found = Dir.glob(File.join(dir, "**", "*.stderr"), File::FNM_DOTMATCH)).size >= 2 && found
      end
      expect(logs).to be_truthy, "no side wrote its stderr file"
      Process.kill("KILL", pid)
      Process.wait(pid)
      expect(Dir.children(out)).to eq(["results.jsonl"])
      expect(logs.none? { |path| path.start_with?("#{out}/") }).to be(true)
    end

    it "records an unexpected exception as aborted, with its reason" do
      log = Object.new
      log.define_singleton_method(:puts) { |_message| raise "the log is gone" }
      group = Bench::Matrix.group(id: "stub-group", kind: :warm, protocol: "connect", payload: "16b", concurrency: 1,
                                  entries: [Bench::Matrix.ruby_entry("threaded", false)])
      runner = Bench::Runner.new(groups: [group], sides: BenchHarnessSpec::StubSides.new, out: out, settings: {},
                                 timing: BenchHarnessSpec::TIMING, rounds: 1, log: log)
      expect { runner.run }.to raise_error(RuntimeError, "the log is gone")
      expect(supervisor_record).to include("status" => "aborted", "reason" => "RuntimeError: the log is gone")
      expect(supervisor_record["rubies"].map { |ruby| ruby["status"] }).to eq(["aborted"])
    end

    it "fails a run whose sides cannot be built, naming the supervisor, and goes on to the next run" do
      hook = ->(_group, entry) { raise ArgumentError, "no sides for #{entry.id}" if entry.id == "hyper-pooled" }
      group = Bench::Matrix.group(id: "stub-group", kind: :warm, protocol: "connect", payload: "16b", concurrency: 1,
                                  entries: [Bench::Matrix.ruby_entry("hyper-pooled", false),
                                            Bench::Matrix.ruby_entry("threaded", false)])
      runner = Bench::Runner.new(groups: [group], sides: BenchHarnessSpec::StubSides.new(hook: hook), out: out,
                                 settings: {}, timing: BenchHarnessSpec::TIMING, rounds: 1, log: nil)
      expect { runner.run }.not_to raise_error
      records = File.readlines(runner.results_path).map { |line| JSON.parse(line) }
      runs = records.select { |record| record["type"] == "run" }.to_h { |run| [run["entry"], run] }
      expect(runs["hyper-pooled"]).to include("status" => "failed")
      expect(runs["hyper-pooled"]["failure"])
        .to eq("side" => "supervisor", "kind" => "error", "message" => "ArgumentError: no sides for hyper-pooled")
      expect(runs["threaded"]).to include("status" => "passed")
      expect(records.last).to include("type" => "supervisor", "status" => "failed")
    end
  end

  describe "latency figures" do
    it "match the shared fixture's buckets and percentiles" do
      fixture = JSON.parse(File.read(File.join(root, "bench/fixtures/histogram.json")))
      histogram = Bench::Histogram.new
      fixture.fetch("samples").each { |sample| histogram.record(sample) }
      expect(histogram.to_h["counts"]).to eq(fixture.fetch("buckets"))
      fixture.fetch("percentiles").each do |quantile, value|
        expect(histogram.percentile(Float(quantile))).to eq(value)
      end
    end

    it "report percentiles within one bucket of the sorted samples" do
      random = Random.new(7)
      samples = Array.new(5000) { random.rand(1..50_000_000) }
      histogram = Bench::Histogram.new
      samples.each { |sample| histogram.record(sample) }
      sorted = samples.sort
      [0.5, 0.9, 0.99, 0.999].each do |quantile|
        exact = sorted[(quantile * sorted.size).ceil - 1]
        reported = histogram.percentile(quantile)
        expect(reported).to be >= exact
        expect((reported - exact).fdiv(exact)).to be < (1.0 / Bench::Histogram::SUB)
      end
    end

    # The stub server reports the calls it held; every assertion below is
    # relative to those calls and the pause it signalled, not to a fixed
    # latency margin.
    it "shows a paused response once per closed-loop worker in flight" do
      result, calls, schedule = stub(server: { "pause_at_s" => 0.1, "pause_s" => 0.3 })
      expect(result["status"]).to eq("passed"), result.inspect
      pause_start = schedule.window_start + 100_000_000
      pause_end = schedule.window_start + 400_000_000
      held = result.dig("sides", "server", "held")
      expect(held.size).to eq(1)
      paused = calls.find { |call| call.id == held.first }
      expect(paused.finish).to be >= pause_end
      # With one worker no other call can start during the pause, and none
      # but the held one runs until its end.
      others = calls.reject { |call| call.id == held.first }
      expect(others).to all(satisfy { |call| call.start < pause_start || call.start >= pause_end })
      expect(others).to all(satisfy { |call| call.finish < pause_end || call.start >= pause_end })
    end

    it "shows a paused response in every open-loop call scheduled during the pause" do
      result, calls, schedule = stub(server: { "pause_at_s" => 0.1, "pause_s" => 0.3 },
                                     client: { "loop" => "open", "pool" => 8, "rate" => 100, "deadline_s" => 2 },
                                     rule: :open)
      expect(result["status"]).to eq("passed"), result.inspect
      pause_start = schedule.window_start + 100_000_000
      pause_end = schedule.window_start + 400_000_000
      during = calls.select { |call| call.intended >= pause_start && call.intended < pause_end - 10_000_000 }
      arrivals = (0..).lazy.map { |arrival| schedule.warmup_start + (arrival * 1e7).round }
                      .take_while { |intended| intended < pause_end - 10_000_000 }
                      .count { |intended| intended >= pause_start }
      expect(during.size).to eq(arrivals)
      expect(during.map(&:finish)).to all(be >= pause_end)
      # The server holds one call per worker; the rest wait in the queue.
      held = result.dig("sides", "server", "held")
      expect(held.size).to eq(8)
      expect(calls.select { |call| held.include?(call.id) }.map(&:finish)).to all(be >= pause_end)
      before = calls.select { |call| call.intended >= schedule.window_start && call.finish < pause_start }
      expect(before).not_to be_empty
      expect(before.map(&:id) & held).to eq([])
    end
  end

  describe "open-loop accounting" do
    def open_loop(server: {}, client: {})
      stub(server: server, client: { "loop" => "open", "pool" => 4, "rate" => 100, "deadline_s" => 0.1 }.merge(client),
           rule: :open)
    end

    it "times out calls a pause outlasts and shows ranks they reach as no success by the deadline" do
      result, calls, schedule = open_loop(server: { "pause_at_s" => 0.1, "pause_s" => 0.4 })
      expect(result["status"]).to eq("passed"), result.inspect
      record = result.dig("sides", "client")
      expect(record["cohort"]).to eq(BenchHarnessSpec.expected_cohort(schedule, 100))
      expect(record["outcomes"]["timed_out"]).to be > 10
      histogram = Bench::Histogram.from_h(record["histogram"])
      expect(histogram.percentile(0.99, record["cohort"])).to be_nil
      expect(histogram.percentile(0.1, record["cohort"])).not_to be_nil
      timed_out = calls.select { |call| call.outcome == :timed_out }
      expect(timed_out).not_to be_empty
      expect(result.dig("reconcile", "status")).to eq("passed")
    end

    it "counts immediate rejections as outcomes without connections and passes the connection check" do
      result, calls, schedule = open_loop(client: { "reject_every" => 3 })
      expect(result["status"]).to eq("passed"), result.inspect
      record = result.dig("sides", "client")
      cohort = calls.select { |call| schedule.in_window?(call.intended) }
      expect(record["cohort"]).to eq(BenchHarnessSpec.expected_cohort(schedule, 100))
      expect(record["outcomes"]["rejected"]).to eq(cohort.count { |call| call.outcome == :rejected })
      expect(record["outcomes"]["rejected"]).to be > 5
      histogram = Bench::Histogram.from_h(record["histogram"])
      expect(histogram.percentile(0.999, record["cohort"])).to be_nil
      expect(histogram.percentile(0.5, record["cohort"])).not_to be_nil
      expect(result.dig("reconcile", "not_on_wire")).to eq(calls.count { |call| call.outcome == :rejected })
    end

    it "counts late starts on their exact delays, and only those" do
      result, calls, schedule = open_loop(server: { "pause_at_s" => 0.1, "pause_s" => 0.2 },
                                          client: { "deadline_s" => 5, "pool" => 2 })
      expect(result["status"]).to eq("passed"), result.inspect
      late = calls.select do |call|
        schedule.in_window?(call.intended) && call.outcome != :expired_in_queue &&
          call.start - call.intended > Bench::ClientSide::LATE_NS
      end
      expect(late.size).to be > 5
      record = result.dig("sides", "client", "late_starts")
      expect(record["count"]).to eq(late.size)
      histogram = Bench::Histogram.from_h(record["histogram"])
      expect(histogram.count).to eq(late.size)
      expect(histogram.min).to be > Bench::ClientSide::LATE_NS
      expect(histogram.max).to eq(late.map { |call| call.start - call.intended }.max)
    end

    # The run and side records the runner would write for one open-loop
    # stub run, rendered into a summary.
    def open_summary(result)
      Dir.mktmpdir("bench-open-") do |dir|
        common = { "group" => "open-stub", "entry" => "threaded", "round" => 1, "position" => 1 }
        records = [{ "type" => "run_environment", "dirty" => false, "settings" => {} },
                   { "type" => "group", "group" => "open-stub", "kind" => "open", "rounds" => 1, "status" => "passed",
                     "elapsed_s" => 1.0, "references" => [] },
                   common.merge("type" => "run", "kind" => "client", "status" => result["status"],
                                "schedule" => result["schedule"].transform_keys(&:to_s), "elapsed_s" => 1.0),
                   common.merge("type" => "side", "role" => "client", **result.dig("sides", "client"))]
        path = File.join(dir, "results.jsonl")
        File.write(path, records.map { |record| "#{JSON.generate(record)}\n" }.join)
        Bench::Summary.render(path)
      end
    end

    it "reports a stub that falls behind as facts: achieved below offered and a nonzero backlog" do
      result, calls, schedule = open_loop(server: { "delay_ms" => 25 }, client: { "rate" => 300, "deadline_s" => 5 })
      expect(result["status"]).to eq("passed"), result.inspect
      record = result.dig("sides", "client")
      expect(record["outcomes"].keys).to eq(["completed"])
      expect(record["cohort"]).to eq(BenchHarnessSpec.expected_cohort(schedule, 300))
      expect(record["throughput"]).to be < record["offered_rate"] * 0.8
      # Latency counts from each call's intended start.
      expected = Bench::Histogram.new
      calls.each do |call|
        expected.record(call.finish - call.intended) if schedule.in_window?(call.intended) && call.outcome == :completed
      end
      expect(record["histogram"]["counts"]).to eq(expected.to_h["counts"])
      expect(record.dig("histogram", "max")).to eq(expected.max)
      backlog = record["backlog"]
      ending = schedule.window_end
      due = calls.select { |call| call.intended < ending }
      expect(backlog).to include("due" => due.size, "ended" => due.count { |call| call.finish < ending },
                                 "queued" => due.count { |call| call.start >= ending },
                                 "in_flight" => due.count { |call| call.start < ending && call.finish >= ending })
      expect(backlog["queued"] + backlog["in_flight"]).to be > 10
      summary = open_summary(result)
      row = summary.lines.find { |text| text.start_with?("| threaded | 1 |") }
      expect(row).to include(format("%.1f/s", record["offered_rate"]), "#{backlog['queued']} queued",
                             "#{backlog['in_flight']} in flight", format("%.1f us", expected.max / 1e3))
      expect(summary).not_to match(/sustained/i)
    end

    it "sizes the worker pool to the smallest admission budget in the group, else the calibration concurrency" do
      group = Bench::Matrix.find("open-connect-1k-r50")
      hyper = group.with(entries: group.entries.reject { |entry| entry.variant == "threaded" })
      runner = Bench::Runner.new(groups: [], sides: nil, out: Dir.tmpdir, settings: {}, log: nil)
      calibration = { "status" => "passed", "slowest" => 400.0, "deadline_s" => 1.0 }
      runner.instance_variable_set(:@calibrations, group.calibration => calibration)
      expect(runner.send(:open_config, group))
        .to include("pool" => 128, "pool_source" => "smallest admission budget in the group (threaded)",
                    "rate" => 200.0)
      expect(runner.send(:open_config, hyper))
        .to include("pool" => 64,
                    "pool_source" => "no variant has an admission budget; warm-connect-1k-c64's concurrency")
    end

    it "fails the pool check when the admission budget is below the worker pool" do
      result, = open_loop(client: { "admission_budget" => 2 })
      expect(result["status"]).to eq("failed")
      expect(failure_of(result)).to include("side" => "stub client")
      expect(failure_of(result)["message"]).to include("pool check failed", "below the open-loop worker pool")
    end

    it "creates the dispatcher's queue before any worker thread runs" do
      # Each new thread runs until it blocks or ends before the caller goes
      # on, so a worker that started before the queue existed would fail.
      allow(Thread).to receive(:new).and_wrap_original do |original, *args, &block|
        original.call(*args, &block).tap do |thread|
          BenchHarnessSpec.poll(5) { thread.stop? }
        end
      end
      events = nil
      expect { events, = BenchHarnessSpec.open_in_process(BenchHarnessSpec::EchoAdapter.new, rate: 200, deadline_s: 1) }
        .not_to raise_error
      record = events.last
      expect(record["outcomes"]).to eq("completed" => record["cohort"])
      expect(record["cohort"]).to be > 10
    end

    it "hands each open-loop call its absolute expiry, intended start plus the deadline" do
      adapter = BenchHarnessSpec::EchoAdapter.new
      _events, calls = BenchHarnessSpec.open_in_process(adapter, rate: 200, deadline_s: 0.5)
      received = Array.new(adapter.expiries.size) { adapter.expiries.pop }
                      .to_h { |id, expiry, timeout| [id, [expiry, timeout]] }
      expect(calls.size).to be > 10
      calls.each { |call| expect(received.fetch(call.id)).to eq([call.intended + 500_000_000, nil]) }
    end
  end

  describe "the Ruby client adapter" do
    before do
      require_relative "../bench/ruby/adapter"
    end

    it "gives its call deadline exactly the call's absolute expiry, whatever the delay before it is built" do
      client = Bench::RubyClient.new("net-http")
      client.load({})
      message = Connectrpc::Grpcinterop::V1::Message
      body = ConnectRPC::Bindings::GoogleProtobuf.new.encode(message.new(payload: "x" * 16), type: message,
                                                                                             codec: :proto)
      seen = nil
      transport = Object.new
      transport.define_singleton_method(:call) do |request|
        seen = request.deadline
        ConnectRPC::TransportResponse.new(status: 200, headers: { "content-type" => ["application/proto"] },
                                          body: body)
      end
      client.build({ "origin" => "http://127.0.0.1:1", "protocol" => "connect" }, transport: transport)
      expiry = Bench.now + 2_000_000_000
      # Every harness clock read in the call returns a time 50 ms old, as if
      # the thread was descheduled for 50 ms between a read and its use, so a
      # budget computed from a read would grow by that much.
      allow(Bench).to receive(:now).and_wrap_original do |original|
        original.call - 50_000_000
      end
      expect(client.call(1, "x" * 16, timeout_s: nil, expiry_ns: expiry)).to eq("x" * 16)
      expect(seen.monotonic_expiry).to eq(expiry / 1e9)
      expect(client.encodings).to eq(Bench::ClientSide::ENCODINGS)
    end
  end

  describe "window counters" do
    it "count only the calls that complete inside the window" do
      # The pause holds every worker's call across the window end, so calls
      # that start inside the window and finish after it exist in every run.
      result, calls, schedule = stub(server: { "pause_at_s" => 0.55, "pause_s" => 0.2 },
                                     client: { "concurrency" => 8 })
      expect(result["status"]).to eq("passed"), result.inspect
      inside = calls.select { |call| call.outcome == :completed && schedule.in_window?(call.finish) }
      held_ids = result.dig("sides", "server", "held")
      straddling = calls.select { |call| schedule.in_window?(call.start) && call.finish >= schedule.window_end }
      expect(straddling.size).to eq(8)
      expect(straddling.map(&:id) - held_ids).to eq([])
      expect(result.dig("sides", "client", "completed")).to eq(inside.size)
      # The histogram holds exactly the calls that completed in the window:
      # counting by start would also take in the held calls.
      histogram = result.dig("sides", "client", "histogram")
      expect(histogram["count"]).to eq(inside.size)
      expect(histogram["max"]).to eq(inside.map { |call| call.finish - call.start }.max)
    end

    it "divide resource counters by the calls completed between the reads, even when a read runs late" do
      # The server's first /proc/self/stat read in the window waits until 50
      # more requests are served, so any read after it runs later than the
      # window's start. Its counter rises once per served request, so a
      # counter delta divided by the calls of the same interval is exactly 1.
      result, = stub(server: { "hold_cpu_read" => 50 }, client: { "concurrency" => 2 })
      expect(result["status"]).to eq("passed"), result.inspect
      server = result.dig("sides", "server")
      counter = server["counter"]
      expect(counter["delta"]).to eq(counter["calls"])
      expect(counter["calls"]).to be > 50
      expect(server["resource_interval"]).to include("completed" => counter["calls"], "start_skew_ns" => Integer)
    end

    it "classify the boundaries on half-open intervals" do
      schedule = Bench::Schedule.new(warmup_start: 10, window_start: 20, window_end: 30)
      expect([9, 10, 19, 20, 29, 30].map { |at| schedule.phase(at) })
        .to eq(%i[before warmup warmup window window after])
      expect(schedule.in_window?(20)).to be(true)
      expect(schedule.in_window?(30)).to be(false)
    end
  end

  describe "connections" do
    it "fails a full-reuse pooled stub that opens a connection in the window" do
      result, = stub(client: { "plant" => "reconnect_in_window" })
      expect(result["status"]).to eq("failed")
      expect(failure_of(result)["message"]).to include("opened during the window of a full-reuse cell")
    end

    {
      "reuse" => "carried",
      "preopened" => "accepted outside the call",
      "swap" => "reported local port"
    }.each do |plant, message|
      it "fails a per-call stub that plants #{plant}" do
        result, = stub(client: { "connections" => "per_call", "concurrency" => 3, "plant" => plant })
        expect(result["status"]).to eq("failed")
        expect(failure_of(result)).to include("side" => "stub client", "kind" => "connections")
        expect(result.dig("reconcile", "failures").join("\n")).to include(message)
      end
    end

    it "passes an unplanted per-call stub" do
      result, = stub(client: { "connections" => "per_call", "concurrency" => 3 })
      expect(result["status"]).to eq("passed"), result.inspect
      expect(result.dig("reconcile", "accepted")).to eq(result.dig("reconcile", "on_wire"))
    end

    it "fails an on-wire call without a connection record, naming the server" do
      result, = stub(server: { "plant" => "no_conn_record" },
                     client: { "loop" => "open", "pool" => 4, "rate" => 50, "deadline_s" => 1 }, rule: :open)
      expect(result["status"]).to eq("failed")
      expect(failure_of(result)).to include("side" => "stub server", "kind" => "connections")
      expect(failure_of(result)["message"]).to include("without a connection record")
    end

    it "fails a completed call the server ledger never saw" do
      result, = stub(server: { "plant" => "drop_ledger" })
      expect(result["status"]).to eq("failed")
      expect(failure_of(result)["message"]).to include("server ledger has no entry")
    end

    {
      "ledger_gzip" => ["stub server", "got a gzip response, scenario expects identity"],
      "ledger_http1" => ["stub client", "used HTTP/1, the scenario declares HTTP/2"],
      "duplicate" => ["stub client", "2 times; no variant resends a received request"]
    }.each do |plant, (side, message)|
      it "fails a run whose server ledger plants #{plant} while the wire stays clean" do
        result, = stub(server: { "plant" => plant })
        expect(result["status"]).to eq("failed")
        expect(failure_of(result)).to include("side" => side, "kind" => "connections")
        expect(failure_of(result)["message"]).to include(message)
      end
    end

    it "fails port-paired evidence when an on-wire call reports no local port" do
      result, = stub(client: { "report_ports" => false })
      expect(result["status"]).to eq("failed")
      expect(failure_of(result)["message"]).to include("reported no local port (port-paired evidence)")
    end

    describe "with server-side evidence (no local ports)" do
      let(:portless) { { "report_ports" => false } }

      it "passes the full-reuse and per-call rules" do
        pooled, = stub(client: portless, evidence: "server-side")
        per_call, = stub(client: portless.merge("connections" => "per_call", "concurrency" => 3),
                         evidence: "server-side")
        [pooled, per_call].each do |result|
          expect(result["status"]).to eq("passed"), explain(result)
          expect(result.dig("reconcile", "evidence")).to eq("server-side")
        end
      end

      it "fails a full-reuse stub that opens a connection in the window" do
        result, = stub(client: portless.merge("plant" => "reconnect_in_window"), evidence: "server-side")
        expect(result["status"]).to eq("failed")
        expect(failure_of(result)["message"]).to include("opened during the window of a full-reuse cell")
      end

      it "fails a per-call stub that reuses its connection" do
        result, = stub(client: portless.merge("connections" => "per_call", "concurrency" => 3, "plant" => "reuse"),
                       evidence: "server-side")
        expect(result["status"]).to eq("failed")
        expect(failure_of(result)["message"]).to include("carried")
      end
    end

    describe "the ledger rules" do
      let(:schedule) { Bench::Schedule.new(warmup_start: 0, window_start: 100, window_end: 200) }

      def call(id, outcome, port: 0, start: 150, finish: 160)
        Bench::Ledger::Call.new(id, start, start, finish, port, outcome)
      end

      def entry(id, conn) = Bench::Ledger::Entry.new(id, conn, 151, 159, 2, :ok, "identity", "identity")

      def reconcile(calls, entries, connections, model: :per_call)
        Bench::Reconcile.new(calls: calls, schedule: schedule, connections_model: model, rule: :open, http: 2,
                             evidence: "server-side", entries: entries, connections: connections).call
      end

      it "counts a call that reached the server and then timed out as on the wire" do
        result = reconcile([call(1, :timed_out)], [entry(1, 1)],
                           [{ "id" => 1, "accepted" => 151, "remote_port" => 5000, "calls" => 1 }])
        expect(result).to include("status" => "passed", "on_wire" => 1, "not_on_wire" => 0)
      end

      it "counts a call that timed out before dispatch by its outcome, with no connection" do
        result = reconcile([call(1, :expired_in_queue)], [], [])
        expect(result).to include("status" => "passed", "on_wire" => 0, "not_on_wire" => 1)
      end

      it "fails a ledger entry for a call the client never recorded" do
        result = reconcile([], [entry(9, 1)], [{ "id" => 1, "accepted" => 151, "remote_port" => 1, "calls" => 1 }])
        expect(result["failures"].first).to include("which the client never recorded")
      end

      it "fails a connection whose request total differs from the ledger entries naming it" do
        result = reconcile([call(1, :completed)], [entry(1, 1)],
                           [{ "id" => 1, "accepted" => 151, "remote_port" => 1, "calls" => 2 }])
        expect(result["failures"])
          .to include("server side: connection 1 counted 2 request(s), the ledger names it 1 times")
      end

      it "keeps an unfinished request on the wire and fails it only for a completed call" do
        unfinished = entry(1, 1).with(outcome: :unfinished)
        connections = [{ "id" => 1, "accepted" => 151, "remote_port" => 1, "calls" => 1 }]
        expect(reconcile([call(1, :timed_out)], [unfinished], connections))
          .to include("status" => "passed", "on_wire" => 1, "unfinished" => 1)
        expect(reconcile([call(1, :completed)], [unfinished], connections)["failures"])
          .to include("call 1 completed but the server recorded unfinished")
      end

      # The supervisor names the server for a first failure that starts
      # "server side", and the client for any other.
      let(:one_connection) { [{ "id" => 1, "accepted" => 151, "remote_port" => 1, "calls" => 1 }] }

      it "fails two client records with one call id, naming the client" do
        result = reconcile([call(1, :completed), call(1, :timed_out)], [entry(1, 1)], one_connection)
        expect(result["status"]).to eq("failed")
        expect(result["failures"].first).to eq("client side: call 1 has 2 call records")
      end

      it "fails a call that expired in the queue but reached the server, naming the client" do
        result = reconcile([call(1, :expired_in_queue)], [entry(1, 1)], one_connection)
        expect(result["status"]).to eq("failed")
        expect(result["failures"].first)
          .to eq("client side: call 1 expired in the queue before dispatch, but the server received it")
      end

      it "fails an unsuccessful call whose request failed the server's check, naming the server" do
        rejected = entry(1, 1).with(outcome: :bad_request)
        result = reconcile([call(1, :timed_out)], [rejected], one_connection)
        expect(result["status"]).to eq("failed")
        expect(result["failures"].first).to eq("server side: call 1 failed the server's request check (bad_request)")
      end
    end
  end

  describe "first calls" do
    # Runs first-call processes; yields the result and the work directory
    # before it goes. client "steps" => true records the stub's load and
    # build brackets.
    def first_calls(processes, client = {})
      Dir.mktmpdir("bench-first-") do |work|
        client = client.merge("steps_path" => File.join(work, "steps.json")) if client.delete("steps")
        reconcile = lambda do |schedule, dir|
          Bench::Reconcile.for_run(schedule: schedule, work: dir, connections_model: :pooled, rule: :exempt, http: 2,
                                   evidence: "port-paired")
        end
        executor = Bench::FirstCallExecutor.new(
          processes: processes, id: "first", work: work, server: BenchHarnessSpec.server_spec(work),
          client: BenchHarnessSpec.client_spec(work, client, mode: "first_call"),
          timing: BenchHarnessSpec::TIMING, reconcile: reconcile
        )
        executor.execute
        yield executor.result, work if block_given?
        executor.result
      end
    end

    it "records one timing at the boundary from each of 20 fresh processes" do
      result = first_calls(20)
      expect(result["status"]).to eq("passed"), result.inspect
      timings = result.dig("sides", "client", "first_calls")
      expect(timings.size).to eq(20)
      expect(timings.map { |timing| timing["call_id"] }).to eq((1..20).to_a)
      expect(timings).to all(include("outcome" => "completed", "elapsed_ns" => be_positive))
      expect(result.dig("reconcile", "on_wire")).to eq(20)
      clients = result["environments"].select { |role, _| role.start_with?("client") }
      expect(clients.values.sum { |environment| environment["processes"] }).to eq(20)
    end

    it "times the client's construction and first call, and not its requires" do
      first_calls(1, "step_delay_ms" => 30, "steps" => true) do |result, work|
        expect(result["status"]).to eq("passed"), result.inspect
        steps = JSON.parse(File.read(File.join(work, "steps.json")))
        load_start, load_end = steps.fetch("load")
        build_start, build_end = steps.fetch("build")
        call = Bench::Ledger.read_calls(File.join(work, "first-0.calls")).first
        timing = result.dig("sides", "client", "first_calls").first
        expect(call.start).to be_between(load_end, build_start)
        expect(call.finish).to be > build_end
        expect(timing["elapsed_ns"]).to eq(call.finish - call.start)
        expect(timing["require_ns"]).to be >= load_end - load_start
      end
    end

    it "fails the run when a process fails before its first call" do
      result = first_calls(3, "plant" => "fail_before_call")
      expect(result["status"]).to eq("failed")
      expect(failure_of(result)["side"]).to eq("stub client process 1")
      expect(failure_of(result)["message"]).to include("during build", "planted failure while building")
    end

    it "fails the run when the processes loaded different versions, keeping each environment" do
      result = first_calls(3, "plant" => "version_drift")
      expect(result["status"]).to eq("failed")
      expect(failure_of(result)).to include("side" => "stub client", "kind" => "versions")
      expect(failure_of(result)["message"]).to include("gems stub-drift")
      expect(result["environments"].keys).to include("client", "client_2")
      expect(result["environments"].values_at("client", "client_2").map { |env| env["processes"] }.sort).to eq([1, 2])
    end

    it "fails the run when a first-call process's group survives its stop, and stops it again at cleanup" do
      stops = Hash.new(0)
      # Process 2's first stop reports a survivor after really stopping it,
      # as a group that outlived its cleanup budget would.
      allow(Bench::SideProcess).to receive(:new).and_wrap_original do |build, *args|
        build.call(*args).tap do |side|
          allow(side).to receive(:stop).and_wrap_original do |stop, *budget|
            stops[side.name] += 1
            stopped = stop.call(*budget)
            side.name.end_with?("process 2") && stops[side.name] == 1 ? false : stopped
          end
        end
      end
      result = first_calls(3)
      expect(result["status"]).to eq("failed")
      expect(failure_of(result)).to include("side" => "stub client process 2", "kind" => "cleanup")
      expect(result["survivors"]).to eq(["stub client process 2"])
      expect(stops).to include("stub client process 2" => 2, "stub client process 1" => 1,
                               "stub client process 3" => 1)
    end

    it "fails the run when a first-call process reports an encoding other than the scenario's identity" do
      result = first_calls(2, "send_encoding" => "gzip")
      expect(result["status"]).to eq("failed")
      expect(failure_of(result)).to include("side" => "stub client process 1", "kind" => "check")
      expect(failure_of(result)["message"]).to include("encoding check failed", '"send" => "gzip"')
    end
  end

  describe "order" do
    let(:group) { Bench::Matrix.find("warm-connect-1k-c8") }

    def order(seed)
      Bench::Order.rounds(group.entries.map(&:id), rounds: 5, seed: seed, pairs: group.pairs,
                                                   salt: group.id)
    end

    it "counterbalances the warm 1 KiB group over five rounds and repeats with the same seed" do
      expect(group.entries.size).to eq(6)
      # A single draw often balances a pair by chance; twenty seeds do not.
      (1..20).each do |seed|
        rows = order(seed)
        group.entries.map(&:id).each do |id|
          positions = rows.map { |row| row.index(id) }
          expect(positions.tally.values.max).to eq(1)
        end
        group.pairs.each do |first, second|
          before = rows.count { |row| row.index(first) < row.index(second) }
          expect([2, 3]).to include(before), "seed #{seed}: #{first} before #{second} in #{before} of 5 rounds"
        end
      end
      rows = order(1)
      expect(order(1)).to eq(rows)
      expect(order(2)).not_to eq(rows)
    end
  end

  describe "results" do
    let(:work) { Dir.mktmpdir("bench-results-") }
    let(:out) { File.join(work, "results") }
    let(:sides) { BenchHarnessSpec::StubSides.new }

    after { FileUtils.rm_rf(work) }

    def records_of(runner) = File.readlines(runner.results_path).map { |line| JSON.parse(line) }

    it "writes ordered, positioned, sanitized records with every D6 field" do
      group = Bench::Matrix.group(id: "stub-group", kind: :warm, protocol: "connect", payload: "16b", concurrency: 1,
                                  entries: [Bench::Matrix.ruby_entry("hyper-pooled", false),
                                            Bench::Matrix.ruby_entry("threaded", false)],
                                  primary: true, pairs: [%w[hyper-pooled threaded]])
      settings = { "label" => "self-test", "machine" => "stub", "seed" => 3, "rounds" => 2 }
      runner = Bench::Runner.new(groups: [group], sides: sides, out: out, settings: settings,
                                 timing: BenchHarnessSpec::TIMING, seed: 3, rounds: 2, primary_rounds: 2, log: nil)
      runner.run
      text = File.read(runner.results_path)
      records = text.lines.map { |line| JSON.parse(line) }
      environment = records.first
      expect(environment).to include("type" => "run_environment", "machine" => "stub", "revision" => be_a(String))
      expect(environment.keys).to include("dirty", "cpu_model", "logical_cpus", "physical_cores", "smt", "governor",
                                          "memory_kb", "kernel", "load_average", "settings")
      runs = records.select { |record| record["type"] == "run" }
      expected = Bench::Order.rounds(%w[hyper-pooled threaded], rounds: 2, seed: 3, pairs: group.pairs,
                                                                salt: "stub-group")
      expect(runs.map { |run| [run["round"], run["position"], run["entry"]] })
        .to eq(expected.each_with_index.flat_map do |row, round|
          row.each_with_index.map { |id, index| [round + 1, index + 1, id] }
        end)
      expect(runs.map { |run| run["status"] }).to all(eq("passed"))
      expect(runs.map { |run| run.dig("reconcile", "evidence") }).to all(eq("server-side"))
      processes = records.select { |record| record["type"] == "process_environment" }
      expect(processes.size).to eq(8)
      expect(processes.map { |record| record["role"] }.uniq).to contain_exactly("client", "server")
      client = processes.find { |record| record["role"] == "client" }["environment"]
      expect(client.keys).to include("ruby", "yjit", "variables", "affinity", "gems")
      expect(records.last).to include("type" => "supervisor", "status" => "passed")
      expect(records.last).not_to have_key("reason")
      [root, Dir.home, Socket.gethostname].each { |secret| expect(text).not_to include(secret) }
      summary = Bench::Summary.render(runner.results_path)
      expect(summary).to include("## Primary comparisons", "This run made 1 primary comparison(s)",
                                 "## Go references", "## Elapsed time")
    end

    it "keeps per-run work beside the results directory, never inside it, and removes it" do
      group = Bench::Matrix.group(id: "stub-group", kind: :warm, protocol: "connect", payload: "16b", concurrency: 1,
                                  entries: [Bench::Matrix.ruby_entry("threaded", false)])
      runner = Bench::Runner.new(groups: [group], sides: sides, out: out, settings: {},
                                 timing: BenchHarnessSpec::TIMING, rounds: 1, log: nil)
      runner.run
      expect(sides.works.size).to eq(1)
      expect(sides.works).to all(start_with("#{File.join(work, '.work', 'results')}/"))
      expect(sides.works.none? { |dir| Dir.exist?(dir) }).to be(true)
      expect(Dir.children(out)).to eq(["results.jsonl"])
    end

    it "keeps each record's size independent of the call count" do
      group = Bench::Matrix.group(id: "stub-group", kind: :fresh, protocol: "connect", payload: "16b",
                                  concurrency: 4, entries: [Bench::Matrix.ruby_entry("per-call", false)])
      stub_sides = BenchHarnessSpec::StubSides.new(client: { "concurrency" => 4 })
      runner = Bench::Runner.new(groups: [group], sides: stub_sides, out: out, settings: {},
                                 timing: BenchHarnessSpec::TIMING, rounds: 1, log: nil)
      runner.run
      lines = File.readlines(runner.results_path)
      server = lines.map { |line| JSON.parse(line) }
                    .find { |record| record["type"] == "side" && record["role"] == "server" }
      # Each connection's entry in a list would take about 80 bytes, so this
      # many would exceed the bound by itself.
      expect(server["connections"]).to be_an(Integer).and be > 500
      expect(server["held"]).to eq(0)
      expect(lines.map(&:bytesize).max).to be < 32 * 1024
    end

    it "checks a pooled entry in a fresh-connection group as pooled" do
      fresh = Bench::Matrix.find("fresh-connect-1k-c1")
      pooled = fresh.with(entries: fresh.entries.select { |entry| entry.id == "hyper-pooled" })
      expect(pooled.entries.map(&:connections)).to eq([:pooled])
      runner = Bench::Runner.new(groups: [pooled], sides: sides, out: out, settings: {},
                                 timing: BenchHarnessSpec::TIMING, rounds: 1, log: nil)
      runner.run
      run = records_of(runner).find { |record| record["type"] == "run" }
      expect(run).to include("group" => "fresh-connect-1k-c1", "connections" => "pooled", "rule" => "full_reuse",
                             "status" => "passed")
      expect(run["reconcile"]).to include("opened_in_window" => 0, "accepted" => 1)
      planted = Bench::Runner.new(groups: [pooled], out: File.join(work, "planted"), settings: {},
                                  sides: BenchHarnessSpec::StubSides.new(client: { "plant" => "reconnect_in_window" }),
                                  timing: BenchHarnessSpec::TIMING, rounds: 1, log: nil)
      planted.run
      run = records_of(planted).find { |record| record["type"] == "run" }
      expect(run["failure"]["message"]).to include("opened during the window of a full-reuse cell")
    end

    it "fails a calibration that completes no calls, and the open-loop group with its reason" do
      open = Bench::Matrix.find("open-connect-1k-r50")
      open = open.with(entries: open.entries.select { |entry| entry.variant == "threaded" })
      # The calibration's closed-loop server holds every response from
      # 0.2 s before the window until after it, so the window completes none
      # and reconciliation fails the calibration run (contract R5).
      paused = ->(group) { group.loop == :closed ? { "pause_at_s" => -0.2, "pause_s" => 1.0 } : {} }
      runner = Bench::Runner.new(groups: [open], sides: BenchHarnessSpec::StubSides.new(server: paused), out: out,
                                 settings: {}, timing: BenchHarnessSpec::TIMING, rounds: 1, log: nil)
      runner.run
      records = records_of(runner)
      calibration = records.find { |record| record["type"] == "calibration" }
      reason = "threaded failed (stub client: connection evidence (server-side): no call completed inside the " \
               "measurement window)"
      expect(calibration).to include("status" => "failed", "failure" => reason)
      expect(calibration.dig("entries", "threaded")).to include("status" => "failed", "completed" => 0)
      group = records.find { |record| record["type"] == "group" }
      expect(group)
        .to include("status" => "failed", "failure" => "calibration from warm-connect-1k-c64 failed: #{reason}")
      expect(records.none? { |record| record["type"] == "run" && record["purpose"].nil? }).to be(true)
      summary = Bench::Summary.render(runner.results_path)
      expect(summary).to include("calibration from warm-connect-1k-c64 for open-connect-1k-r50: #{reason}",
                                 "Calibration from warm-connect-1k-c64 failed: #{reason}")
    end

    it "runs every group on each Ruby in turn into one results file, never merging them" do
      group = Bench::Matrix.group(id: "stub-group", kind: :warm, protocol: "connect", payload: "16b", concurrency: 1,
                                  entries: [Bench::Matrix.ruby_entry("hyper-pooled", false),
                                            Bench::Matrix.ruby_entry("threaded", false)],
                                  primary: true, pairs: [%w[hyper-pooled threaded]])
      settings = { "label" => "self-test", "rubies" => %w[first second] }
      runner = Bench::Runner.new(groups: [group], sides: { "first" => sides, "second" => sides }, out: out,
                                 settings: settings, timing: BenchHarnessSpec::TIMING, rounds: 1, primary_rounds: 1,
                                 log: nil)
      runner.run
      records = records_of(runner)
      groups = records.select { |record| record["type"] == "group" }
      expect(groups.map { |record| [record["ruby"], record["group"], record["status"]] })
        .to eq([%w[first stub-group passed], %w[second stub-group passed]])
      runs = records.select { |record| %w[run side process_environment].include?(record["type"]) }
      expect(runs.map { |record| record["ruby"] }.chunk_while { |a, b| a == b }.map(&:first)).to eq(%w[first second])
      supervisor = records.last
      expect(supervisor["rubies"].map { |ruby| ruby.slice("ruby", "status") })
        .to eq([{ "ruby" => "first", "status" => "passed" }, { "ruby" => "second", "status" => "passed" }])
      expect(supervisor["rubies"].map { |ruby| ruby["elapsed_s"] }).to all(be_positive)
      expect(supervisor["elapsed_s"]).to be >= supervisor["rubies"].sum { |ruby| ruby["elapsed_s"] }
      summary = Bench::Summary.render(runner.results_path)
      expect(summary).to include("This run made 2 primary comparison(s) across 2 Ruby version(s) (first: 1; second: 1)")
      first = summary[/^## Ruby first$.*?(?=^## Ruby second$)/m]
      second = summary[/^## Ruby second$.*?(?=^## Elapsed time$)/m]
      [first, second].each do |section|
        expect(section).to include("1 primary comparison(s) on this Ruby")
        expect(section.scan(%r{^\| (?:hyper-pooled|threaded) \| 1/1 \|}).size).to eq(2)
      end
      expect(summary).to include("Ruby first elapsed:", "Ruby second elapsed:")
    end

    it "summarizes a group whose sides cannot be built for any entry, listing each failure" do
      hook = ->(_group, entry) { raise ArgumentError, "no sides for #{entry.id}" }
      group = Bench::Matrix.group(id: "stub-group", kind: :warm, protocol: "connect", payload: "16b", concurrency: 1,
                                  entries: [Bench::Matrix.ruby_entry("hyper-pooled", false),
                                            Bench::Matrix.ruby_entry("threaded", false)])
      runner = Bench::Runner.new(groups: [group], sides: BenchHarnessSpec::StubSides.new(hook: hook), out: out,
                                 settings: {}, timing: BenchHarnessSpec::TIMING, rounds: 1, log: nil)
      runner.run
      runs = records_of(runner).select { |record| record["type"] == "run" }
      expect(runs.map { |run| run["status"] }).to eq(%w[failed failed])
      expect(runs.map { |run| run["elapsed_s"] }).to all(be_a(Float))
      summary = Bench::Summary.render(runner.results_path)
      %w[hyper-pooled threaded].each do |id|
        expect(summary).to include("- stub-group #{id} round 1: failed; supervisor (error): ArgumentError: no sides " \
                                   "for #{id}")
      end
      expect(summary).to match(/^\| \S+ \| stub-group \| [\d.]+ s \| [\d.]+ s \|$/)
      # A run record without timing renders as missing rather than failing.
      untimed = File.join(work, "untimed.jsonl")
      File.write(untimed, records_of(runner).map { |record| "#{JSON.generate(record.except('elapsed_s'))}\n" }.join)
      expect(Bench::Summary.render(untimed)).to match(/^\| \S+ \| stub-group \| [\d.]+ s \| - \|$/)
    end

    it "keeps the GC and Go version fields when the user name is gc or go, redacting it from values" do
      record = { "gc" => { "deltas" => { "count" => 3 } }, "go" => "go1.25.3", "gomaxprocs" => 2,
                 "logs" => { "client" => "panic in gc/main.go by go" } }
      token = ->(name) { /(?<![[:alnum:]_])#{name}(?![[:alnum:]_])/ }
      %w[gc go].each do |name|
        allow(Bench::Sanitize).to receive(:secrets).and_return([name])
        cleaned = Bench::Sanitize.deep(record)
        expect(cleaned.except("logs")).to eq(record.except("logs")), name
        expect(cleaned["logs"].keys).to eq(["client"])
        expect(cleaned.dig("logs", "client")).not_to match(token.call(name))
        expect(cleaned.dig("logs", "client")).to include("<redacted>")
      end
    end

    it "rewrites the repository, home, host and user names out of text" do
      text = "#{root}/bench/x.rb #{Dir.home}/y /opt/a/b/c #{Socket.gethostname}"
      cleaned = Bench::Sanitize.text(text)
      expect(cleaned).to include("bench/x.rb", "~/y", "<path>/b/c")
      [root, Dir.home, Socket.gethostname].each { |secret| expect(cleaned).not_to include(secret) }
    end

    it "redacts a short user or host name as a whole token in Ruby backtraces and Go panics" do
      allow(Bench::Sanitize).to receive(:secrets).and_return(["jm"])
      token = /(?<![[:alnum:]_])jm(?![[:alnum:]_])/
      script = File.join(work, "jm", "boom.rb")
      FileUtils.mkdir_p(File.dirname(script))
      File.write(script, "def jmp = raise('boom at jm@box')\njmp\n")
      backtrace, status = Open3.capture2e(BenchHarnessSpec::ENV_CLEAN, RbConfig.ruby, script)
      expect(status.success?).to be(false)
      expect(backtrace).to match(token)
      cleaned = Bench::Sanitize.text(backtrace)
      expect(cleaned).not_to match(token)
      expect(cleaned).to include("<path>/<redacted>/boom.rb", "<redacted>@box", "jmp")
      panic = File.read(File.join(root, "bench/fixtures/go_panic.txt"))
      expect(panic).to match(token)
      cleaned = Bench::Sanitize.text(panic)
      expect(cleaned).not_to match(token)
      expect(cleaned).to include("<path>/<redacted>/main.go:3", "goroutine 1 [running]")
    end
  end

  describe "the summary" do
    let(:dir) { Dir.mktmpdir("bench-summary-") }

    after { FileUtils.rm_rf(dir) }

    def schedule = { "warmup_start" => 0, "window_start" => 1_000_000_000, "window_end" => 11_000_000_000 }

    def histogram(value, count)
      histogram = Bench::Histogram.new
      count.times { histogram.record(value) }
      histogram.to_h
    end

    def run_records(group, entry, round, completed, kind: "client", status: "passed", latency: 1_000_000)
      common = { "group" => group, "entry" => entry, "round" => round, "position" => 1 }
      [common.merge("type" => "run", "kind" => kind, "status" => status, "schedule" => schedule, "elapsed_s" => 12.0),
       common.merge("type" => "side", "role" => "client", "completed" => completed,
                    "histogram" => histogram(latency, completed), "cpu" => { "per_1000_calls_s" => 0.5 })]
    end

    def render(records, baseline: nil)
      path = File.join(dir, "results.jsonl")
      File.write(path, "#{records.map { |record| JSON.generate(record) }.join("\n")}\n")
      Bench::Summary.render(path, baseline: baseline)
    end

    def environment(dirty: false) = { "type" => "run_environment", "dirty" => dirty, "settings" => {} }

    def group_record(id, kind: "warm", rounds: 3, status: "passed", **extra)
      { "type" => "group", "group" => id, "kind" => kind, "rounds" => rounds, "status" => status,
        "elapsed_s" => 40.0, "references" => [] }.merge(extra.transform_keys(&:to_s))
    end

    it "treats a Ruby result above, at or below its Go reference alike, with no verdict" do
      [3_000, 10_000, 30_000].each do |completed|
        records = [environment, group_record("g", references: ["go:h2-plain-pooled"])]
        (1..3).each do |round|
          records.concat(run_records("g", "hyper-pooled", round, completed))
          records.concat(run_records("g", "go:h2-plain-pooled", round, 10_000, kind: "reference"))
        end
        summary = render(records)
        results = summary[/## Results.*?## Go references/m]
        references = summary[/## Go references.*?## Attribution/m]
        expect(results).not_to include("go:h2-plain-pooled")
        expect(references).to include("go:h2-plain-pooled", "1000/s")
        expect(summary).not_to match(/faster|slower|limited|bottleneck|times as|verdict:/i)
      end
    end

    it "marks a missing reference as missing" do
      records = [environment, group_record("g", references: ["go:h2-tls-pooled"]),
                 *run_records("g", "hyper-pooled", 1, 100)]
      expect(render(records)[/## Go references.*?## Attribution/m]).to include("go:h2-tls-pooled | 0 | missing")
    end

    it "renders attribution only for declared pairs that pass the range rule and the round minimums" do
      records = [environment, group_record("fresh-connect-1k-c1", kind: "fresh", rounds: 3)]
      (1..3).each do |round|
        records.concat(run_records("fresh-connect-1k-c1", "per-call", round, 1_000 + round))
        records.concat(run_records("fresh-connect-1k-c1", "net-http", round, 9_000 + round))
        records.concat(run_records("fresh-connect-1k-c1", "hyper-per-call", round, 2_000 + round))
        records.concat(run_records("fresh-connect-1k-c1", "hyper-pooled", round, 8_000 + round))
      end
      attribution = render(records)[/## Attribution.*?## Connection evidence/m]
      expect(attribution).not_to include("net-http")
      expect(attribution).not_to match(/^\| fresh-connect-1k-c1 \| \w+ \| per-call /)
      expect(attribution).to include("connection mode", "connection mode difference: ranges do not overlap")
      primary = records.map { |record| record["type"] == "group" ? record.merge("primary" => true) : record }
      attribution = render(primary)[/## Attribution.*?## Connection evidence/m]
      expect(attribution).to include("exploratory (3 rounds; a primary comparison needs 5): no finding")
      expect(attribution).not_to include("ranges do not overlap")
      two_rounds = records.reject { |record| record["round"] == 3 }
                          .map { |record| record["type"] == "group" ? record.merge("rounds" => 2) : record }
      attribution = render(two_rounds)[/## Attribution.*?## Connection evidence/m]
      expect(attribution).to include("no claim: fewer than 3 rounds")
      expect(attribution).not_to include("ranges do not overlap")
      one_group = records.reject { |record| record["entry"] == "hyper-per-call" }
      expect(render(one_group)[/## Attribution.*?## Connection evidence/m]).to include("(none)")
    end

    it "renders no attribution for a first-call group, which D4 reports as a whole" do
      records = [environment, group_record("first-call-connect", kind: "first_call", rounds: 3)]
      first_calls = Array.new(20) { { "elapsed_ns" => 5_000_000, "require_ns" => 1_000_000 } }
      (1..3).each do |round|
        %w[threaded threaded+tls].each do |entry|
          run, side = run_records("first-call-connect", entry, round, 20)
          records << run << side.merge("first_calls" => first_calls)
        end
      end
      attribution = render(records)[/## Attribution.*?## Connection evidence/m]
      expect(attribution).not_to include("first-call-connect")
      expect(attribution).to include("(none)")
    end

    it "claims a primary difference only from five complete, non-overlapping rounds" do
      pair = [%w[hyper-pooled threaded]]
      cases = {
        "no claim: fewer than 3 rounds" => [2, "passed", [100, 200]],
        "exploratory (3 rounds; a primary comparison needs 5): no finding" => [3, "passed", [100, 200]],
        "exploratory (4 rounds; a primary comparison needs 5): no finding" => [4, "passed", [100, 200]],
        "no claim: the group failed" => [5, "failed", [100, 200]],
        "within the observed spread" => [5, "passed", [100, 101]],
        "ranges do not overlap" => [5, "passed", [100, 200]]
      }
      cases.each do |verdict, (rounds, status, (a, b))|
        records = [environment, group_record("p", rounds: rounds, status: status, primary: true, pairs: pair)]
        (1..rounds).each do |round|
          records.concat(run_records("p", "hyper-pooled", round, (a * 10) + (round * (a == 100 && b == 101 ? 5 : 0))))
          records.concat(run_records("p", "threaded", round, b * 10))
        end
        primary = render(records)[/## Primary comparisons.*?## Results/m]
        expect(primary).to include(verdict)
        expect(primary).not_to include("ranges do not overlap") unless verdict == "ranges do not overlap"
      end
    end

    it "gates p99 and p99.9 on call counts, shows each run's maximum latency and contention groups at p50 only" do
      records = [environment, group_record("c", kind: "contention"), *run_records("c", "threaded", 1, 500)]
      row = render(records).lines.find { |line| line.start_with?("| threaded |") }
      cells = row.split("|").map(&:strip).reject(&:empty?)
      expect(cells.size).to eq(10)
      expect(cells[8]).to eq("-")
      expect(row).not_to include("CPU")
      records = [environment, group_record("w", references: ["go:h2-plain-pooled"]),
                 *run_records("w", "threaded", 1, 999, latency: 2_000_000),
                 *run_records("w", "threaded", 2, 999, latency: 3_000_000),
                 *run_records("w", "go:h2-plain-pooled", 1, 999, kind: "reference", latency: 500_000)]
      summary = render(records)
      row = summary.lines.find { |line| line.start_with?("| threaded |") }
      cells = row.split("|").map(&:strip)
      expect(cells[7..8]).to eq(%w[- -])
      expect(cells[9]).to eq("2500.0 us [2000.0-3000.0] (n=2)")
      reference = summary.lines.find { |line| line.start_with?("| w | go:h2-plain-pooled |") }
      expect(reference.split("|").map(&:strip).reject(&:empty?).last).to eq("500.0 us [500.0-500.0] (n=1)")
    end

    it "refuses to mark a dirty tree committable and lists version drift by Ruby and package" do
      baseline = File.join(dir, "baseline.jsonl")
      process = lambda do |ruby, version|
        { "type" => "process_environment", "ruby" => ruby,
          "environment" => { "package" => "async", "gems" => { "async" => version } } }
      end
      File.write(baseline, [process.call("3.4.12", "2.0.0"), process.call("4.0.9", "2.0.0")]
                             .map { |record| "#{JSON.generate(record)}\n" }.join)
      records = [environment(dirty: true), process.call("3.4.12", "2.1.0"), process.call("3.4.12", "2.2.0"),
                 process.call("4.0.9", "2.0.0")]
      summary = render(records, baseline: baseline)
      expect(summary).to include("Not committable as a baseline")
      expect(summary).to include("| 3.4.12 | async | gem async | 2.0.0 | 2.1.0, 2.2.0 |")
      expect(summary).not_to include("| 4.0.9 | async |")
    end

    it "lists a changed Ruby runtime description under the same requested Ruby as drift" do
      baseline = File.join(dir, "baseline.jsonl")
      process = lambda do |description|
        { "type" => "process_environment", "ruby" => "3.4.12",
          "environment" => { "package" => "async", "ruby" => description, "gems" => { "async" => "2.0.0" } } }
      end
      before = "ruby 3.4.12 (2026-01-01 revision aaaaaaaaaa) +PRISM [x86_64-linux]"
      after = "ruby 3.4.12 (2026-03-01 revision bbbbbbbbbb) +PRISM [x86_64-linux]"
      File.write(baseline, "#{JSON.generate(process.call(before))}\n")
      summary = render([environment, process.call(after)], baseline: baseline)
      expect(summary).to include("| 3.4.12 | async | ruby | #{before} | #{after} |")
      expect(summary).not_to include("| gem async |")
    end

    it "lists failed calibration runs and the reason with the failures" do
      records = [environment, group_record("o", kind: "open", status: "failed",
                                                failure: "calibration from w failed: threaded failed"),
                 { "type" => "calibration", "group" => "w", "for" => "o", "status" => "failed",
                   "failure" => "threaded failed (stub client: boom)" },
                 run_records("w", "threaded", 1, 0, status: "failed").first.merge(
                   "purpose" => "calibration",
                   "failure" => { "side" => "stub client", "kind" => "check", "message" => "boom" }
                 )]
      failures = render(records)[/### Failures.*/m]
      expect(failures).to include("- w threaded round 1 (calibration): failed; stub client (check): boom",
                                  "- calibration from w for o: threaded failed (stub client: boom)")
    end
  end

  describe "checks" do
    it "classifies the ConnectRPC errors transports raise by their codes" do
      error = ->(code, message) { ConnectRPC::Error.new(code, message) }
      expect(error.call(:unavailable, "x").code).to be_a(String)
      expect(Bench::Check.classify(error.call(:unavailable, Bench::Check::ADMISSION_FULL)).first).to eq(:rejected)
      expect(Bench::Check.classify(error.call(:unavailable, "connection refused")).first).to eq(:unavailable)
      closed = error.call(:unavailable, "HTTP/2 transport admission is closed")
      expect(Bench::Check.classify(closed).first).to eq(:unavailable)
      expect(Bench::Check.classify(error.call(:deadline_exceeded, "late")).first).to eq(:timed_out)
      expect(Bench::Check.classify(error.call(:internal, "boom")))
        .to eq([:failed, "ConnectRPC::Error (internal): boom"])
      expect(Bench::Check.classify(RuntimeError.new("socket gone"))).to eq([:failed, "RuntimeError: socket gone"])
    end

    it "names the Async admission rejection message the transports raise" do
      sources = %w[threaded_transport connection_manager].map do |name|
        File.read(File.join(root, "gems/connectrpc-async/lib/connectrpc/async/#{name}.rb"))
      end
      expect(sources.join).to include(Bench::Check::ADMISSION_FULL.inspect)
    end

    it "accepts the watcher totals only when they match the Falcon variant exactly" do
      watcher = Bench::FalconWatcher
      watcher.instance_variable_set(:@installed, "patched")
      expect(watcher.check(starts: 0, requests: 40)).to be_nil
      expect(watcher.check(starts: 2, requests: 40)).to include("expected 0")
      watcher.instance_variable_set(:@installed, "unpatched")
      expect(watcher.check(starts: 40, requests: 40)).to be_nil
      expect(watcher.check(starts: 39, requests: 40)).to include("started 39 HTTP/1.1 watchers for 40 requests")
      expect(watcher.check(starts: 41, requests: 40)).to include("expected one each")
      expect(watcher.check(starts: 0, requests: 0)).to include("served no request")
    ensure
      watcher.instance_variable_set(:@installed, nil)
    end
  end

  describe "real sides" do
    def sides(cpus) = Bench::Sides.new(ruby: RUBY_VERSION, cpus: cpus)

    let(:warm) { Bench::Matrix.find("warm-connect-16b-c1") }
    let(:falcon) { Bench::Matrix.find("falcon-h1-16b-c1") }

    def pinning(spec) = [spec.command.take(3), spec.env["GOMAXPROCS"]]

    it "pins a Go reference like the Ruby client it replaces and the Falcon group's Go drivers to the driver set" do
      pinned = sides(client: "0-1", server: "2", driver: "3,5")
      server, reference = pinned.run(warm, warm.references.first, work: "/w")
      expect(pinning(reference)).to eq([%w[taskset -c 0-1], "2"])
      expect(pinning(server)).to eq([%w[taskset -c 2], "1"])
      _host, driver = pinned.run(falcon, falcon.ruby_entries.first, work: "/w")
      expect(pinning(driver)).to eq([%w[taskset -c 3,5], "2"])
      _server, falcon_reference = pinned.run(falcon, falcon.references.first, work: "/w")
      expect(pinning(falcon_reference)).to eq([%w[taskset -c 3,5], "2"])
      _host, fallback = sides(client: "0-1", server: "2").run(falcon, falcon.ruby_entries.first, work: "/w")
      expect(pinning(fallback)).to eq([%w[taskset -c 0-1], "2"])
    end

    it "counts unique CPUs for GOMAXPROCS and rejects overlapping or malformed sets" do
      _server, reference = sides(client: "0-2,1,2-3", server: "4").run(warm, warm.references.first, work: "/w")
      expect(pinning(reference)).to eq([%w[taskset -c 0-2,1,2-3], "4"])
      expect { sides(client: "0-2", server: "2") }.to raise_error(ArgumentError, "CPU sets client and server overlap")
      expect { sides(client: "1-x") }.to raise_error(ArgumentError, 'malformed CPU list "1-x"')
      expect { sides(client: "3-1") }.to raise_error(ArgumentError, 'malformed CPU list "3-1"')
    end

    it "points the Go server and driver at connection and dial lists in the work directory" do
      server, driver = sides({}).run(warm, warm.references.first, work: "/w")
      expect(server.config).to include("ledger_path" => "/w/server.ledger",
                                       "connections_path" => "/w/server.connections.json")
      expect(driver.config).to include("dials_path" => "/w/client.dials.json")
    end

    it "reports a Ruby that does not run and a bundle that does not load, naming the setup task" do
      bin = Dir.mktmpdir("bench-ruby-")
      ruby = File.join(bin, "ruby")
      File.write(ruby, <<~SH)
        #!/bin/sh
        if [ "$1" = "-v" ]; then echo "ruby #{RUBY_VERSION} (stub)"; exit 0; fi
        echo "Could not find gem 'connectrpc-missing' in locally installed gems." >&2
        exit 7
      SH
      File.chmod(0o755, ruby)
      checked = sides({})
      allow(checked).to receive(:ruby_bin).and_return(bin)
      group = Bench::Matrix.find("fresh-connect-1k-c1")
      group = group.with(entries: group.entries.select { |entry| entry.id == "net-http" })
      expect(checked.missing([group]))
        .to include("the core bundle for Ruby #{RUBY_VERSION} does not load (Could not find gem " \
                    "'connectrpc-missing' in locally installed gems.); run `#{checked.setup_command(:core)}`")
      File.write(ruby, "#!/bin/sh\necho 'ruby 0.0.1'\n")
      problems = checked.missing([group])
      expect(problems).to include("Ruby #{RUBY_VERSION} does not run (ruby 0.0.1); run `mise run setup:tools`")
      expect(problems.grep(/bundle/)).to eq([])
    ensure
      FileUtils.rm_rf(bin)
    end
  end

  describe "the HTTP/2 engine" do
    let(:work) { Dir.mktmpdir("bench-engine-") }
    let(:certificates) { { ca_file: "/certs/ca.pem", cert_file: "/certs/cert.pem", key_file: "/certs/key.pem" } }

    after { FileUtils.rm_rf(work) }

    # Owned has no client engine: its client sides run, and must report, upstream.
    it "sets the engine on every Ruby side and expects each role's engine where connectrpc-async's HTTP/2 runs" do
      sides = Bench::Sides.new(ruby: RUBY_VERSION, certificates: certificates, engine: "owned")
      expected = Hash.new { |hash, key| hash[key] = [] }
      Bench::Matrix.all.each do |group|
        group.entries.each do |entry|
          [sides, sides.with_yjit].each do |launcher|
            launcher.run(group, entry, work: "/w").each do |side|
              ruby = side.env.key?("RUBYOPT")
              expect(side.env[Bench::Engine::VARIABLE]).to eq(ruby ? "owned" : nil)
              expected[side.engine] |= [entry.variant] if ruby
            end
          end
        end
      end
      expect(expected).to match(
        { "client" => "upstream" } => contain_exactly("threaded", "per-call", "threaded-observed", "async-transport"),
        { "server" => "owned" } => contain_exactly("async-host", "falcon-h2"),
        nil => contain_exactly("hyper-pooled", "hyper-per-call", "hyper-pooled-observed", "net-http", "falcon",
                               "falcon-h1", "falcon-h1-rack")
      )
      expect { Bench::Sides.new(ruby: RUBY_VERSION, engine: "other") }.to raise_error(ArgumentError, /"other"/)
    end

    it "reports the engine of each role that a process loaded" do
      expect(Bench::Environment.ruby_process).to include("h2_engine" => nil)
      stub_const("ConnectRPC::Async::Internal", Module.new)
      expect(Bench::Engine.observed).to eq("client" => "upstream", "server" => "upstream")
      selector = Module.new { def self.engine(role) = { client: :upstream, server: :owned }.fetch(role) }
      stub_const("ConnectRPC::Async::Internal::H2", selector)
      expect(Bench::Engine.observed).to eq("client" => "upstream", "server" => "owned")
    end

    it "records the engine with a run and fails a side that runs another, naming it" do
      group = Bench::Matrix.group(id: "engine", kind: :warm, protocol: "connect", payload: "16b", concurrency: 1,
                                  entries: [Bench::Matrix.ruby_entry("threaded", false)])
      runs = [nil, "upstream"].map do |engine|
        runner = Bench::Runner.new(groups: [group], sides: BenchHarnessSpec::StubSides.new(engine: engine),
                                   out: File.join(work, engine.to_s, "results"), settings: {}, log: nil, rounds: 1,
                                   timing: BenchHarnessSpec::TIMING, seed: 1, primary_rounds: 1)
        runner.run
        File.readlines(runner.results_path).map { |line| JSON.parse(line) }.find { |record| record["type"] == "run" }
      end
      expect(runs.first).to include("engine" => nil, "status" => "passed")
      # The side never reported its engine, so the run records none.
      expect(runs.last).not_to have_key("engine_role")
      expect(runs.last).to include("engine" => nil, "status" => "failed", "failure" => include(
        "side" => "stub client", "kind" => "engine",
        "message" => "its HTTP/2 client role uses the unreported engine, not the requested upstream"
      ))
    end

    it "refuses in the preflight a package that does not run the requested engine in a measured role" do
      File.write(File.join(work, "ruby"), <<~SH)
        #!/bin/sh
        if [ "$1" = "-v" ]; then echo "ruby #{RUBY_VERSION} (stub)"; exit 0; fi
        echo 'h2_engine {"client":"upstream","server":"upstream"}'
      SH
      File.chmod(0o755, File.join(work, "ruby"))
      sides = Bench::Sides.new(ruby: RUBY_VERSION, engine: "owned")
      allow(sides).to receive(:ruby_bin).and_return(work)
      refusal = "the core package on Ruby #{RUBY_VERSION}: its HTTP/2 server role uses the upstream engine, " \
                "not the requested owned"
      expect(sides.unready({ core: %w[client server] })).to include(refusal)
      expect(sides.unready({ core: %w[client] }).grep(/engine/)).to eq([])
      expect(sides.unready({ falcon: %w[server] })).to include(
        "the falcon package does not run the owned engine, which serves the Async host only; " \
        "leave out the Falcon entries or request upstream"
      )
    end

    it "records the measured role with the engine of a run" do
      group = Bench::Matrix.group(id: "engine", kind: :warm, protocol: "connect", payload: "16b", concurrency: 1,
                                  entries: [Bench::Matrix.ruby_entry("threaded", false)])
      reported = { "h2_engine" => { "client" => "upstream", "server" => "upstream" } }
      sides = BenchHarnessSpec::StubSides.new(engine: "upstream", client: reported)
      runner = Bench::Runner.new(groups: [group], sides: sides, out: File.join(work, "results"), settings: {},
                                 log: nil, rounds: 1, timing: BenchHarnessSpec::TIMING, seed: 1, primary_rounds: 1)
      runner.run
      records = File.readlines(runner.results_path).map { |line| JSON.parse(line) }
      run = records.find { |record| record["type"] == "run" }
      expect(run).to include("status" => "passed", "engine" => "upstream", "engine_role" => "client")
    end

    # Under owned the client role stays on upstream, so the summary names
    # each measured role's engine, never the requested name for every side.
    it "names the requested engine and each measured role's engine in the summary" do
      path = File.join(work, "results.jsonl")
      runs = [%w[server owned], %w[client upstream], %w[server owned]].map do |role, engine|
        { "type" => "run", "engine_role" => role, "engine" => engine }
      end
      summaries = [[{}, []], [{ "engine" => "upstream" }, []], [{ "engine" => "owned" }, runs]].map do |settings, rows|
        records = [{ "type" => "run_environment", "settings" => settings }, *rows]
        File.write(path, records.map { |record| "#{JSON.generate(record)}\n" }.join)
        Bench::Summary.render(path)
      end
      expect(summaries.first).not_to include("HTTP/2 engine")
      expect(summaries[1]).to include("- HTTP/2 engine requested: upstream; measured: none reported")
      expect(summaries.last).to include("- HTTP/2 engine requested: owned; measured: client upstream, server owned")
    end
  end

  describe "the peer and the matrix" do
    def requirements(path)
      File.read(File.join(root, path)).scan(%r{^\s*(?:require\s+)?(connectrpc\.com/connect|google\.golang\.org/grpc|
        google\.golang\.org/protobuf)\s+(v[\w.-]+)}x).to_h
    end

    it "requires the interop modules' Go, connect-go, grpc-go and protobuf versions" do
      bench = requirements("bench/peer/go.mod")
      interop = requirements("interop/go.mod").merge(requirements("interop/grpc/go.mod"))
      expect(bench.keys).to contain_exactly("connectrpc.com/connect", "google.golang.org/grpc",
                                            "google.golang.org/protobuf")
      bench.each { |name, version| expect(interop.fetch(name)).to eq(version), name }
      go = ->(path) { File.read(File.join(root, path))[/^go (\S+)/, 1] }
      expect(go.call("bench/peer/go.mod")).to eq(go.call("interop/go.mod"))
    end

    # The phase 1 matrix as docs/plans/benchmarks.md D1 and D6 state it:
    # group => [kind, Ruby entries, Go references, primary pairs, references
    # from].
    def pooled = %w[hyper-pooled threaded]

    def with_tls(variants) = variants.flat_map { |variant| [variant, "#{variant}+tls"] }

    def warm_inventory(protocol)
      cells = %w[16b 1k 64k].product([1, 8, 64]) + [["1m", 1], ["1m", 8]]
      cells.to_h do |payload, concurrency|
        id = "warm-#{protocol}-#{payload}-c#{concurrency}"
        next [id, [:warm, pooled, %w[go:h2-plain-pooled], [], nil]] unless payload == "1k"

        [id, [:warm, with_tls(pooled), %w[go:h2-plain-pooled go:h2-tls-pooled],
              [%w[hyper-pooled threaded], %w[hyper-pooled+tls threaded+tls]], nil]]
      end
    end

    def cold_inventory(protocol)
      net_http = protocol == "connect" ? %w[net-http] : []
      references = %w[go:h2-plain-per-call go:h2-tls-per-call go:h2-plain-pooled go:h2-tls-pooled]
      references += %w[go:h1-plain-per-call go:h1-tls-per-call] unless net_http.empty?
      groups = { "first-call-#{protocol}" => [:first_call,
                                              with_tls(%w[hyper-pooled threaded hyper-per-call per-call] + net_http),
                                              [], [], nil] }
      [1, 8].each do |concurrency|
        groups["fresh-#{protocol}-1k-c#{concurrency}"] =
          [:fresh, with_tls(%w[hyper-per-call per-call hyper-pooled] + net_http), references, [], nil]
      end
      groups
    end

    def plan_inventory
      groups = {}
      %w[connect grpc].each do |protocol|
        groups.merge!(warm_inventory(protocol), cold_inventory(protocol))
        [25, 50, 75].each { |rate| groups["open-#{protocol}-1k-r#{rate}"] = [:open, pooled, [], [], nil] }
        [1, 8].each do |concurrency|
          groups["yjit-#{protocol}-1k-c#{concurrency}"] =
            [:yjit, pooled, [], [], "warm-#{protocol}-1k-c#{concurrency}"]
        end
      end
      [1, 8].product(%w[tsdefault ts10]).each do |concurrency, slice|
        groups["contention-connect-16b-c#{concurrency}-#{slice}"] = [:contention, pooled, [], [], nil]
      end
      [1, 8].each do |concurrency|
        groups["falcon-h1-16b-c#{concurrency}"] = [:falcon, %w[falcon-native falcon-native-no-watcher],
                                                   %w[go:h1-plain-pooled], [%w[falcon-native falcon-native-no-watcher]],
                                                   nil]
      end
      groups
    end

    it "lists the exact phase 1 inventory" do
      matrix = Bench::Matrix.phase1.to_h do |group|
        [group.id, [group.kind, group.ruby_entries.map(&:id).sort, group.references.map(&:id).sort, group.pairs,
                    group.reference_from]]
      end
      expected = plan_inventory.transform_values do |kind, ruby, references, pairs, from|
        [kind, ruby.sort, references.sort, pairs, from]
      end
      expect(matrix.keys).to match_array(expected.keys)
      expected.each { |id, value| expect(matrix.fetch(id)).to eq(value), id }
      primary = Bench::Matrix.phase1.select(&:primary).map(&:id)
      expect(primary).to match_array(%w[connect grpc].product([1, 8, 64]).map { |p, c| "warm-#{p}-1k-c#{c}" } +
                                     %w[falcon-h1-16b-c1 falcon-h1-16b-c8])
      expect(Bench::Matrix.phase1.reject(&:primary).map(&:pairs)).to all(eq([]))
      inventory = Bench::Matrix.inventory
      planned = expected.values.sum { |_, ruby, references, _, _| ruby.size + references.size }
      per_kind = expected.values.group_by(&:first).transform_values do |groups|
        [groups.size, groups.sum { |group| group[1].size }, groups.sum { |group| group[2].size }]
      end
      expect(per_kind).to eq(warm: [22, 56, 28], open: [6, 12, 0], contention: [4, 8, 0], yjit: [4, 8, 0],
                             falcon: [2, 4, 2], first_call: [2, 18, 0], fresh: [4, 28, 20])
      expect(inventory["kinds"].transform_values { |kind| kind.values_at("groups", "runs", "references") })
        .to eq(per_kind)
      expect(inventory["runs_per_round"]).to eq(planned)
      expect(inventory["runs_per_round"]).to eq(184)
      expect(inventory["references"]).to eq(50)
      expect(inventory).to include("primary_groups" => 8, "primary_runs_per_round" => 42,
                                   "primary_comparisons_per_ruby" => 14)
      output, status = Open3.capture2e(BenchHarnessSpec::ENV_CLEAN, RbConfig.ruby, "scripts/bench.rb", "--list",
                                       chdir: root)
      expect(status.success?).to be(true), output
      expect(output).to include("184 runs per round (50 of them Go references).",
                                "Primary: 8 groups, 42 runs a round, 5 rounds",
                                "28 primary comparisons across 2 Rubies")
    end
  end

  describe "phase 2 hosts" do
    def host(**) = BenchHarnessSpec.run(**)

    describe "the host request check" do
      let(:pattern) { Bench::Pattern.new(64) }

      def check(call_id, size, payload) = Bench::HostCheck.request(pattern, pattern.buffer, call_id, size, payload)

      it "passes the call's own pattern and fails a same-length corruption, another call's payload and bad headers" do
        payload = pattern.fill(pattern.buffer, 7)
        expect(check("7", "64", payload)).to be_nil
        corrupt = payload.dup
        corrupt.setbyte(40, corrupt.getbyte(40) ^ 1)
        expect(check("7", "64", corrupt)).to be_a(String)
        expect(check("8", "64", payload)).to be_a(String)
        expect(check(nil, "64", payload)).to eq("request without a call id")
        expect(check("7", "65", payload)).to eq("request declares 65 bytes, scenario sends 64")
        expect(check("7x", "64", payload)).to include("malformed call id or size")
      end

      it "fails a call id outside the uint64 range instead of truncating it to the payload's id" do
        payload = pattern.fill(pattern.buffer, 7)
        [(2**64) + 7, 7 - (2**64), -7, "+7", "0_7"].each do |id|
          expect(check(id.to_s, "64", payload)).to include("malformed call id or size"), id.to_s
        end
        largest = (2**64) - 1
        expect(check(largest.to_s, "64", pattern.fill(pattern.buffer, largest))).to be_nil
      end

      it "reads a non-identity encoding from the Connect, gRPC and streaming headers" do
        expect(Bench::HostCheck.encoding({ "content-encoding" => ["identity"] })).to eq("identity")
        expect(Bench::HostCheck.encoding({ "content-encoding" => ["gzip"] })).to eq("gzip")
        expect(Bench::HostCheck.encoding({ "grpc-encoding" => ["gzip"] })).to eq("gzip")
        expect(Bench::HostCheck.encoding({ "connect-content-encoding" => ["br"] })).to eq("br")
      end
    end

    it "times the host checker component without allocations the host's own check does not make" do
      interop = File.join(root, "interop/grpc/ruby")
      $LOAD_PATH.unshift(interop) unless $LOAD_PATH.include?(interop)
      require_relative "../bench/ruby/components"
      pattern = Bench::Pattern.new(64)
      payload = pattern.fill(pattern.buffer, 1)
      scratch = pattern.buffer
      call_id = "1"
      size = "64"
      check = Bench::Components.measure("check", 64, 2000) do
        Bench::HostCheck.request(pattern, scratch, call_id, size, payload)
      end
      row = Bench::Components.host_checker(pattern, payload, 2000)
      expect(row).to include("component" => "host checker", "payload" => 64, "iterations" => 2000)
      expect(row["allocations_per_op"]).to be_within(0.2).of(check["allocations_per_op"])
    end

    describe "the entry hook on a real core Server" do
      before do
        interop = File.join(root, "interop/grpc/ruby")
        $LOAD_PATH.unshift(interop) unless $LOAD_PATH.include?(interop)
        require "connectrpc/bindings/google_protobuf"
        require "peer_connect"
      end

      let(:peer) { Connectrpc::Grpcinterop::V1::Peer }
      let(:message) { Connectrpc::Grpcinterop::V1::Message }
      let(:binding) { ConnectRPC::Bindings::GoogleProtobuf.new }
      let(:hooked) { [] }
      let(:handled) { [] }
      let(:server) do
        observer = Object.new
        seen = hooked
        observer.define_singleton_method(:hooked) { |headers| seen << Bench::HostCheck.encoding(headers) }
        impl = Object.new
        calls = handled
        type = message
        impl.define_singleton_method(:unary) do |request, _context|
          calls << 1
          type.new(payload: request.payload)
        end
        Bench::HookedServer.new(observer: observer, services: [peer::SERVICE], binding: binding,
                                protocol: %i[connect grpc], handlers: peer.handlers_for(impl))
      end

      def input(bytes)
        io = StringIO.new(bytes)
        io.define_singleton_method(:read) { |length = nil, **| super(length) }
        io
      end

      def proto = binding.encode(message.new(payload: "abc"), type: message, codec: :proto)

      it "records each Connect and gRPC request once, and a gzip request before core rejects it" do
        response = server.call(path: peer::UNARY.path, http_method: "POST",
                               headers: { "content-type" => ["application/proto"] }, input: input(proto))
        expect(response.status).to eq(200)
        gzip = server.call(path: peer::UNARY.path, http_method: "POST",
                           headers: { "content-type" => ["application/proto"], "content-encoding" => ["gzip"] },
                           input: input(proto))
        expect(gzip.status).not_to eq(200)
        output = Object.new
        trailers = []
        output.define_singleton_method(:write) { |*, **| nil }
        output.define_singleton_method(:finish) { |headers:| trailers << headers }
        output.define_singleton_method(:abort) { |*| nil }
        server.call_grpc(path: peer::UNARY.path, http_method: "POST",
                         headers: { "content-type" => ["application/grpc"] },
                         input: input([0, proto.bytesize].pack("CN") + proto), output: output, publish: ->(_) {},
                         http2: true)
        expect(trailers.map { |headers| headers["grpc-status"] }).to eq([["0"]])
        expect(hooked).to eq(%w[identity gzip identity])
        expect(handled.size).to eq(2)
      end
    end

    describe "stub host runs" do
      it "passes pooled and per-call stub hosts on driver dials and host totals" do
        pooled, pooled_calls, = host(host: {}, client: { "concurrency" => 2 })
        per_call, per_call_calls, = host(host: {}, client: { "connections" => "per_call", "concurrency" => 3 })
        [[pooled, pooled_calls], [per_call, per_call_calls]].each do |result, calls|
          expect(result["status"]).to eq("passed"), result.inspect
          expect(result.dig("reconcile", "evidence")).to eq("driver-side")
          on_wire = calls.count { |call| call.port.positive? }
          expect(result.dig("sides", "server")).to include("hooked" => on_wire, "handled" => on_wire)
          expect(result.dig("reconcile", "on_wire")).to eq(on_wire)
        end
        expect(per_call.dig("reconcile", "accepted")).to eq(per_call.dig("reconcile", "on_wire"))
      end

      {
        "a corrupt response" => [{ "plant" => "corrupt" }, {}, "stub client", "call"],
        "an error status" => [{ "plant" => "status" }, {}, "stub client", "call"],
        "a corrupt request" => [{}, { "plant" => "corrupt_request" }, "stub host", "request"],
        "a gzip request" => [{}, { "plant" => "gzip_request" }, "stub host", "sent a gzip request"],
        "requests that bypass the entry hook" => [{ "stub_plant" => "skip_hook" }, {}, "stub host", "hook check"],
        "a call the host handled twice" => [{ "stub_plant" => "handle_twice" }, {}, "stub host",
                                            /request check failed: call \d+ reached the host's handler 2 times/]
      }.each do |plant, (host_config, client, side, message)|
        it "names #{side} for #{plant}" do
          result, = host(host: host_config, client: client)
          expect(result["status"]).to eq("failed")
          expect(failure_of(result)["side"]).to eq(side), result.inspect
          expect(failure_of(result)["message"]).to match(message)
        end
      end

      it "keeps the driver's call failure beside the host's request-check failure it caused" do
        result, = host(host: {}, client: { "plant" => "corrupt_request" })
        expect(result["failures"].map { |failure| failure["side"] }).to contain_exactly("stub client", "stub host")
        expect(failure_of(result)).to include("side" => "stub host", "kind" => "check")
      end

      {
        "a swap between overlapping per-call calls" => [{ "connections" => "per_call", "concurrency" => 3,
                                                          "plant" => "swap" }, {}, "but its own dial came from port"],
        "an extra unused per-call dial" => [{ "connections" => "per_call", "concurrency" => 3,
                                              "plant" => "extra_dial" }, {}, "dialed 2 connections"],
        "an empty call list" => [{ "plant" => "no_calls" }, {}, "no call was recorded"],
        "host totals one short of the driver's" => [{}, { "stub_plant" => "bypass_one" },
                                                    "server side: the host's entry hook saw"],
        "a pooled dial in the window" => [{ "plant" => "reconnect_in_window" }, {},
                                          "opened during the window of a full-reuse cell"]
      }.each do |plant, (client, host_config, message)|
        it "fails driver-side evidence for #{plant}" do
          result, = host(host: host_config, client: client)
          expect(result["status"]).to eq("failed")
          expect(failure_of(result)["kind"]).to eq("connections"), result.inspect
          expect(result.dig("reconcile", "failures").join("\n")).to include(message)
        end
      end

      it "names the host for a totals shortfall and the driver for an unmatched completed call" do
        result, = host(host: { "stub_plant" => "bypass_one" })
        expect(failure_of(result)["side"]).to eq("stub host")
        schedule = Bench::Schedule.new(warmup_start: 0, window_start: 100, window_end: 200)
        calls = [Bench::Ledger::Call.new(1, 150, 150, 160, 5555, :completed)]
        reconciled = Bench::Reconcile.new(calls: calls, schedule: schedule, connections_model: :pooled, rule: :open,
                                          http: 2, evidence: "driver-side",
                                          dials: [{ "id" => 1, "port" => 4444, "at" => 50 }]).call
        expect(reconciled["failures"]).to include("call 1 completed but no driver dial matches its local port")
      end

      it "names the driver when the host's entry hook saw more requests than the driver put on the wire" do
        schedule = Bench::Schedule.new(warmup_start: 0, window_start: 100, window_end: 200)
        calls = [Bench::Ledger::Call.new(1, 150, 150, 160, 4444, :completed)]
        failures = [1, 2].map do |hooked|
          Bench::Reconcile.new(calls: calls, schedule: schedule, connections_model: :pooled, rule: :open, http: 2,
                               evidence: "driver-side", dials: [{ "id" => 1, "port" => 4444, "at" => 50 }],
                               totals: { "hooked" => hooked }).call["failures"]
        end
        expect(failures).to eq([[], ["client side: the host's entry hook saw 2 request(s), the Go driver put " \
                                     "1 call(s) on the wire"]])
      end

      ["null", "false", "{}", "[]", "3", '{"hooked":null}', '{"hooked":-1}', '{"hooked":1.5}',
       '{"hooked":"1"}'].each do |totals|
        it "fails a run whose host totals are #{totals}, naming the server" do
          Dir.mktmpdir("bench-totals-") do |work|
            schedule = Bench::Schedule.new(warmup_start: 0, window_start: 100, window_end: 200)
            buffer = +"".b
            Bench::Ledger.pack_call(buffer, 1, 150, 150, 160, 4444, :completed)
            File.binwrite(File.join(work, "client.calls"), buffer)
            File.write(File.join(work, Bench::Reconcile::DIALS_FILE), '[{"id":1,"port":4444,"at":50}]')
            path = File.join(work, Bench::Reconcile::TOTALS_FILE)
            reconcile = lambda do |text|
              File.write(path, text)
              Bench::Reconcile.for_run(schedule: schedule, work: work, connections_model: :pooled, rule: :open,
                                       http: 2, evidence: "driver-side", host_totals: true)
            end
            expect(reconcile.call('{"hooked":1}')["status"]).to eq("passed")
            expect { reconcile.call(totals) }.to raise_error(Bench::Reconcile::BadRecord, /host totals/) { |error|
              expect(error.role).to eq(:server)
            }
          end
        end
      end
    end

    describe "the host side's counts" do
      let(:pattern) { Bench::Pattern.new(64) }

      # Runs a HostSide in this process through a 100 ms warm-up and a 300 ms
      # window. The block gets the side and the schedule once the warm-up has
      # started and plays the host's requests. Returns the side's record and
      # its totals file.
      def host_record
        Dir.mktmpdir("bench-host-") do |dir|
          adapter = Object.new
          adapter.define_singleton_method(:load) { |_config| {} }
          adapter.define_singleton_method(:start) { |_config, _side| "fake://host" }
          adapter.define_singleton_method(:stop) { nil }
          totals = File.join(dir, "totals.json")
          side = nil
          schedule = nil
          commands = [
            { "cmd" => "prepare", "config" => { "payload" => 64, "totals_path" => totals } },
            lambda do
              warmup = Bench.now + 50_000_000
              schedule = Bench::Schedule.new(warmup_start: warmup, window_start: warmup + 100_000_000,
                                             window_end: warmup + 400_000_000)
              { "cmd" => "schedule", **schedule.to_h.transform_keys(&:to_s) }
            end,
            lambda do
              Bench.sleep_until(schedule.warmup_start)
              yield side, schedule
              { "cmd" => "finish" }
            end
          ]
          control = BenchHarnessSpec::FakeControl.new(commands)
          side = Bench::HostSide.new(adapter, control: control)
          side.run
          [control.events.last, JSON.parse(File.read(totals))]
        end
      end

      # One request through the entry hook and the handler; the block builds
      # the response.
      def request(side, id)
        side.hooked({})
        side.handle(id.to_s, "64", pattern.fill(pattern.buffer, id)) do |payload|
          block_given? ? yield(payload) : payload
        end
      end

      it "counts window and resource-interval requests only inside their boundaries" do
        record, totals = host_record do |side, schedule|
          (1..2).each { |id| request(side, id) }
          Bench.sleep_until(schedule.window_start + 100_000_000)
          (3..5).each { |id| request(side, id) }
          Bench.sleep_until(schedule.window_end + 50_000_000)
          request(side, 6)
        end
        expect(record).to include("event" => "record", "requests" => 6, "window_requests" => 3, "hooked" => 6,
                                  "handled" => 6)
        expect(record["served_counter_delta"]).to eq(record["served_in_interval"])
        expect(record["served_in_interval"]).to eq(3)
        expect(record).not_to have_key("failure")
        expect(totals).to eq("hooked" => 6, "handled" => 6, "served" => 6)
      end

      it "counts a request when its response is built, not when its check passes" do
        record, = host_record do |side, schedule|
          # The build starts in the warm-up and ends inside the window, on
          # the schedule's own clock.
          response = request(side, 1) do |payload|
            Bench.sleep_until(schedule.window_start + 100_000_000)
            "built #{payload.bytesize}"
          end
          expect(response).to eq("built 64")
        end
        expect(record).to include("requests" => 1, "window_requests" => 1, "served_in_interval" => 1,
                                  "served_counter_delta" => 1)
      end

      it "does not count a request whose response construction raises" do
        record, totals = host_record do |side, _schedule|
          request(side, 1)
          expect { request(side, 2) { raise ArgumentError, "unbuildable" } }.to raise_error(ArgumentError)
        end
        expect(record).to include("requests" => 1, "handled" => 2)
        expect(totals).to eq("hooked" => 2, "handled" => 2, "served" => 1)
      end

      it "fails a repeated call id, naming it, and keeps an earlier request failure" do
        record, = host_record { |side, _schedule| [7, 8, 7].each { |id| request(side, id) } }
        expect(record["failure"]).to eq("check" => "request", "message" => "call 7 reached the host's handler 2 times")
        record, = host_record do |side, _schedule|
          side.hooked({ "bench-call" => ["9"], "content-encoding" => ["gzip"] })
          2.times { request(side, 7) }
        end
        expect(record["failure"]["message"]).to include("call 9 sent a gzip request")
      end
    end

    describe "the phase 2 matrix" do
      def hosts(protocol)
        protocol == "connect" ? %w[falcon-h1 falcon-h1-rack falcon-h2 async-host] : %w[falcon-h2 async-host]
      end

      def references(hosts, tls: false, connections: "pooled")
        topologies = hosts.map { |host| %w[falcon-h1 falcon-h1-rack].include?(host) ? "h1" : "h2" }.uniq
        topologies.flat_map do |http|
          ["go:#{http}-plain-#{connections}", *("go:#{http}-tls-#{connections}" if tls)]
        end
      end

      # The warm groups: every host in plaintext, with TLS at 1 KiB, and the
      # Connect 1 KiB groups primary.
      def warm_inventory(protocol)
        primary_pairs = [%w[falcon-h1 falcon-h1-rack], %w[falcon-h1+tls falcon-h1-rack+tls],
                         %w[falcon-h1 falcon-h2], %w[falcon-h1+tls falcon-h2+tls]]
        (%w[16b 1k 64k].product([1, 8, 64]) + [["1m", 1], ["1m", 8]]).to_h do |payload, concurrency|
          tls = payload == "1k"
          ruby = hosts(protocol) + (tls ? hosts(protocol).map { |host| "#{host}+tls" } : [])
          pairs = tls && protocol == "connect" ? primary_pairs : []
          ["host-#{protocol}-#{payload}-c#{concurrency}",
           [:host_warm, ruby, references(hosts(protocol), tls: tls), pairs, nil]]
        end
      end

      def plan_inventory
        groups = {}
        %w[connect grpc].each do |protocol|
          groups.merge!(warm_inventory(protocol))
          [1, 8].each do |concurrency|
            groups["host-fresh-#{protocol}-1k-c#{concurrency}"] =
              [:host_fresh, hosts(protocol).flat_map { |host| [host, "#{host}+tls"] },
               references(hosts(protocol), tls: true, connections: "per-call"), [], nil]
            groups["host-yjit-#{protocol}-1k-c#{concurrency}"] =
              [:host_yjit, hosts(protocol), [], [], "host-#{protocol}-1k-c#{concurrency}"]
          end
        end
        groups
      end

      it "lists the exact phase 2 inventory, its 24 primary comparisons and the gRPC-Web demonstration" do
        matrix = Bench::Matrix.phase2.to_h do |group|
          [group.id, [group.kind, group.ruby_entries.map(&:id).sort, group.references.map(&:id).sort, group.pairs,
                      group.reference_from]]
        end
        expected = plan_inventory.transform_values do |kind, ruby, refs, pairs, from|
          [kind, ruby.sort, refs.sort, pairs, from]
        end
        expect(matrix.keys).to match_array(expected.keys)
        expected.each { |id, value| expect(matrix.fetch(id)).to eq(value), id }
        expect(Bench::Matrix.phase2.flat_map(&:entries).select(&:ruby?).map(&:kind).uniq).to eq([:host])
        inventory = Bench::Matrix.inventory(Bench::Matrix.phase2, Bench::Matrix::HOST_KIND_LABELS)
        expect(inventory["kinds"].transform_values { |kind| kind.values_at("groups", "runs", "references") })
          .to eq(host_warm: [22, 84, 42], host_fresh: [4, 24, 12], host_yjit: [4, 12, 0])
        expect(inventory).to include("runs_per_round" => 174, "references" => 54, "primary_groups" => 3,
                                     "primary_runs_per_round" => 36, "primary_comparisons_per_ruby" => 12)
        expect(Bench::Matrix.select(["primary"]).map(&:id))
          .to include("host-connect-1k-c1", "host-connect-1k-c8", "host-connect-1k-c64", "warm-connect-1k-c8")
        demo = Bench::Matrix.find("demo-grpc-web-hosts")
        expect([demo.protocol, demo.ruby_entries.map(&:id), demo.references.map(&:id)])
          .to eq(["grpc_web", %w[falcon-h1 falcon-h2 async-host], %w[go:h1-plain-pooled go:h2-plain-pooled]])
        expect(Bench::Matrix.select(["phase2"])).not_to include(demo)
        output, status = Open3.capture2e(BenchHarnessSpec::ENV_CLEAN, RbConfig.ruby, "scripts/bench.rb", "--list",
                                         chdir: root)
        expect(status.success?).to be(true), output
        expect(output).to include("174 runs per round (54 of them Go references).",
                                  "Primary: 3 groups, 36 runs a round, 5 rounds",
                                  "24 primary comparisons across 2 Rubies")
      end

      it "counterbalances each primary pair 3-2 over five rounds and repeats with the same seed" do
        group = Bench::Matrix.find("host-connect-1k-c8")
        expect(group.ruby_entries.size).to eq(8)
        order = lambda do |seed|
          Bench::Order.rounds(group.entries.map(&:id), rounds: 5, seed: seed, pairs: group.pairs, salt: group.id)
        end
        (1..20).each do |seed|
          rows = order.call(seed)
          group.pairs.each do |first, second|
            before = rows.count { |row| row.index(first) < row.index(second) }
            expect([2, 3]).to include(before), "seed #{seed}: #{first} before #{second} in #{before} of 5 rounds"
          end
        end
        expect(order.call(1)).to eq(order.call(1))
      end

      it "keeps the references and pairs a --variant selection still needs" do
        warm = Bench::Matrix.find("host-connect-1k-c8")
        filtered, = Bench::Matrix.filter([warm], %w[falcon-h1 falcon-h1-rack])
        expect(filtered.ruby_entries.map(&:id)).to eq(%w[falcon-h1 falcon-h1-rack falcon-h1+tls falcon-h1-rack+tls])
        expect(filtered.references.map(&:id)).to eq(%w[go:h1-plain-pooled go:h1-tls-pooled])
        expect(filtered.pairs).to eq([%w[falcon-h1 falcon-h1-rack], %w[falcon-h1+tls falcon-h1-rack+tls]])
        grpc, = Bench::Matrix.filter([Bench::Matrix.find("host-grpc-1k-c1")], %w[async-host])
        expect([grpc.ruby_entries.map(&:id), grpc.references.map(&:id), grpc.pairs])
          .to eq([%w[async-host async-host+tls], %w[go:h2-plain-pooled go:h2-tls-pooled], []])
        expect(Bench::Matrix.filter([warm], %w[threaded])).to eq([])
      end
    end

    describe "real host sides" do
      let(:certificates) { { ca_file: "/certs/ca.pem", cert_file: "/certs/cert.pem", key_file: "/certs/key.pem" } }

      def sides(**) = Bench::Sides.new(ruby: RUBY_VERSION, certificates: certificates, **)

      def entry(group, id) = group.entries.find { |entry| entry.id == id }

      it "runs a host under its package launcher on the server set, with TLS material and YJIT in YJIT groups" do
        pinned = sides(cpus: { client: "0", server: "1-2", driver: "3" })
        warm = Bench::Matrix.find("host-connect-1k-c1")
        server, driver = pinned.run(warm, entry(warm, "falcon-h1-rack+tls"), work: "/w")
        expect(server.command.take(3)).to eq(%w[taskset -c 1-2])
        expect(server.command.drop(4)).to eq(["gems/connectrpc-falcon/scripts/run.rb", "bench", "host_server"])
        expect(server.config).to include("host" => "falcon-h1-rack", "package" => "falcon", "path" => "rack",
                                         "protocol" => "connect", "payload" => 1024, "tls" => true,
                                         "cert_file" => "/certs/cert.pem", "key_file" => "/certs/key.pem",
                                         "totals_path" => "/w/host.totals.json")
        expect(server.env["RUBYOPT"]).to be_nil
        expect([driver.command.take(3), driver.env["GOMAXPROCS"]]).to eq([%w[taskset -c 3], "1"])
        expect(driver.config).to include("ca_file" => "/certs/ca.pem", "http" => "1.1", "tls" => true)
        yjit = Bench::Matrix.find("host-yjit-grpc-1k-c8")
        async, = pinned.with_yjit.run(yjit, entry(yjit, "async-host"), work: "/w")
        expect(async.command.drop(4)).to eq(["gems/connectrpc-async/scripts/run.rb", "bench", "host_server"])
        expect(async.env["RUBYOPT"]).to eq("--yjit")
        expect(async.config).not_to include("cert_file")
      end

      it "passes plants to the host and the driver and rejects an unknown plant" do
        planted = sides(plants: { server: "corrupt", driver: "gzip_request" })
        warm = Bench::Matrix.find("host-grpc-16b-c1")
        server, driver = planted.run(warm, entry(warm, "falcon-h2"), work: "/w")
        expect([server.config["plant"], driver.config["plant"]]).to eq(%w[corrupt gzip_request])
        expect(sides.run(warm, entry(warm, "falcon-h2"), work: "/w").map { |spec| spec.config.key?("plant") })
          .to eq([false, false])
        expect { sides(plants: { driver: "corrupt" }) }.to raise_error(ArgumentError, "unknown plant driver=corrupt")
      end

      it "reports every selected run a plant cannot reach, and none when every run's side takes it" do
        unplanted = lambda do |plants, *ids|
          sides(plants: plants).unplanted(ids.map { |id| Bench::Matrix.find(id) })
        end
        hosts = %w[host-connect-1k-c8 host-fresh-grpc-1k-c1 demo-grpc-web-hosts]
        expect(unplanted.call({ server: "corrupt", driver: "gzip_request" }, *hosts)).to eq([])
        expect(unplanted.call({ server: "status" }, "warm-connect-1k-c8", "first-call-grpc")).to eq([])
        expect(unplanted.call({ driver: "corrupt_request" }, "falcon-h1-16b-c1")).to eq([])
        expect(unplanted.call({}, "falcon-h1-16b-c1", "warm-connect-16b-c1")).to eq([])
        expect(unplanted.call({ server: "corrupt", driver: "gzip_request" }, "falcon-h1-16b-c1", "host-grpc-16b-c1",
                              "warm-connect-16b-c1", "first-call-grpc"))
          .to eq(["falcon-h1-16b-c1: no server side takes server=corrupt in falcon-native, falcon-native-no-watcher",
                  "warm-connect-16b-c1: no driver side takes driver=gzip_request in hyper-pooled, threaded",
                  "first-call-grpc: no driver side takes driver=gzip_request in hyper-pooled, hyper-pooled+tls, " \
                  "threaded, threaded+tls, hyper-per-call, hyper-per-call+tls, per-call, per-call+tls"])
      end

      it "builds no side when nothing is planted, so a missing Ruby stays the bundle check's to report" do
        groups = [Bench::Matrix.find("host-connect-1k-c8")]
        expect(Bench::Sides.new(ruby: "9.9.9").unplanted(groups)).to eq([])
      end

      it "rejects such a selection on the command line before anything starts" do
        arguments = %w[--rounds 1 --warmup 0.1 --window 0.1 --label spec-plant --plant server=corrupt
                       falcon-h1-16b-c1 host-grpc-16b-c1]
        output, status = Open3.capture2e(BenchHarnessSpec::ENV_CLEAN, RbConfig.ruby, "scripts/bench.rb", *arguments,
                                         chdir: root)
        expect(status.success?).to be(false)
        expect(output).to include("Cannot plant a fault in every selected run",
                                  "falcon-h1-16b-c1: no server side takes server=corrupt in falcon-native")
        expect(output).not_to include("Writing ")
        expect(output).not_to include("host-grpc-16b-c1:")
      end
    end

    describe "the summary" do
      let(:dir) { Dir.mktmpdir("bench-host-summary-") }

      after { FileUtils.rm_rf(dir) }

      def records(group, entry, round, cpu, status: "passed")
        common = { "group" => group, "entry" => entry, "round" => round, "position" => 1 }
        schedule = { "warmup_start" => 0, "window_start" => 1_000_000_000, "window_end" => 11_000_000_000 }
        histogram = Bench::Histogram.new
        10.times { histogram.record(1_000_000) }
        run = common.merge("type" => "run", "kind" => "host", "status" => status, "schedule" => schedule,
                           "elapsed_s" => 12.0)
        if status != "passed"
          run["failure"] = { "side" => "Ruby #{entry} host", "kind" => "check", "message" => "request check failed" }
          run["failures"] = [{ "side" => "Go driver", "kind" => "check", "message" => "call check failed" },
                             run["failure"]]
        end
        [run,
         common.merge("type" => "side", "role" => "client", "completed" => 10, "histogram" => histogram.to_h,
                      "cpu" => { "per_1000_calls_s" => 0.1 }),
         common.merge("type" => "side", "role" => "server", "cpu" => { "per_1000_calls_s" => cpu })]
      end

      def render(plants: nil, failed: false)
        settings = plants ? { "plants" => plants } : {}
        group = { "type" => "group", "group" => "host-connect-1k-c1", "kind" => "host_warm", "rounds" => 5,
                  "status" => failed ? "failed" : "passed", "primary" => true, "elapsed_s" => 1.0, "references" => [],
                  "pairs" => [%w[falcon-h1 falcon-h1-rack], %w[falcon-h1 falcon-h2]] }
        lines = [{ "type" => "run_environment", "dirty" => false, "settings" => settings }, group]
        (1..5).each do |round|
          lines.concat(records("host-connect-1k-c1", "falcon-h1", round, 0.4 + (round / 1000.0)))
          lines.concat(records("host-connect-1k-c1", "falcon-h1-rack", round, 0.6 + (round / 1000.0),
                               status: failed && round == 5 ? "failed" : "passed"))
          lines.concat(records("host-connect-1k-c1", "falcon-h2", round, 0.7 + (round / 1000.0)))
        end
        path = File.join(dir, "results.jsonl")
        File.write(path, "#{lines.map { |line| JSON.generate(line) }.join("\n")}\n")
        Bench::Summary.render(path)
      end

      it "compares hosts on server CPU per 1,000 calls and attributes only the execution path" do
        summary = render
        primary = summary[/### Primary comparisons on Ruby.*?### Results/m]
        expect(primary).to include("| host-connect-1k-c1 | server CPU per 1,000 calls | falcon-h1 0.4030 CPU s/1000",
                                   "falcon-h1-rack higher by", "falcon-h2 higher by")
        attribution = summary[/### Attribution.*?### Connection evidence/m]
        expect(attribution).to include("| execution path | falcon-h1 0.4030 CPU s/1000 calls",
                                       "execution path difference: ranges do not overlap")
        expect(attribution).not_to include("falcon-h2")
        expect(summary).to include("Host CPU per 1,000 calls", "phase 1 plans 28 and phase 2 plans 24")
        expect(summary).not_to include("Planted run")
      end

      it "states the completion boundary the host records carry, so an earlier run re-renders with its own" do
        path = File.join(dir, "results.jsonl")
        render
        older = "handler completion, before the host writes the response"
        lines = File.readlines(path).map do |line|
          record = JSON.parse(line)
          record["boundaries"] = { "completion" => older } if record["type"] == "side" && record["role"] == "server"
          "#{JSON.generate(record)}\n"
        end
        File.write(path, lines.join)
        expect(Bench::Summary.render(path)).to include("a host request counts as served at #{older}.")
      end

      it "marks a planted run and lists every failure of a failed run" do
        summary = render(plants: { "driver" => "corrupt_request" }, failed: true)
        expect(summary).to include("**Planted run, not a baseline:** driver=corrupt_request")
        expect(summary).to include("Ruby falcon-h1-rack host (check): request check failed",
                                   "  - also Go driver (check): call check failed")
      end
    end
  end
end
