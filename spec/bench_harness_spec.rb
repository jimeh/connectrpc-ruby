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
require_relative "../bench/lib/ledger"
require_relative "../bench/lib/matrix"
require_relative "../bench/lib/order"
require_relative "../bench/lib/reconcile"
require_relative "../bench/lib/runner"
require_relative "../bench/lib/summary"
require_relative "../bench/lib/supervisor"
require_relative "../bench/ruby/falcon_watcher"

# The benchmark harness self-test (docs/plans/benchmarks.md, "Verification
# map"). Stub sides (bench/stubs/) run as real processes under the real
# supervisor and control protocol, with stdlib only, so no package bundle is
# needed.
module BenchHarnessSpec
  ROOT = File.expand_path("..", __dir__)
  # Stub sides need no bundle; this keeps the child from loading Bundler.
  ENV_CLEAN = { "RUBYOPT" => nil, "BUNDLE_GEMFILE" => nil, "BUNDLER_SETUP" => nil, "RUBYLIB" => nil }.freeze
  TIMING = Bench::Timing.new(warmup: 0.3, window: 0.6, drain: 3.0, lead: 0.5, prepare: 20.0, cleanup: 2.0)

  module_function

  def server_spec(work, config = {})
    Bench::SideSpec.new(name: "stub server", role: :server, command: [RbConfig.ruby, "bench/stubs/server.rb"],
                        env: ENV_CLEAN, chdir: ROOT,
                        config: { "ledger_path" => File.join(work, "server.ledger"), "http" => 2 }.merge(config))
  end

  def client_spec(work, config = {}, mode: "client")
    Bench::SideSpec.new(name: "stub client", role: :client, command: [RbConfig.ruby, "bench/stubs/client.rb", mode],
                        env: ENV_CLEAN, chdir: ROOT,
                        config: { "payload" => 64, "loop" => "closed", "concurrency" => 1, "protocol" => "connect",
                                  "connections" => "pooled", "call_timeout_s" => 5,
                                  "records_path" => File.join(work, "client.calls") }.merge(config))
  end

  # Runs one stub run; yields the result, the work directory's call records
  # and the schedule before the work directory goes.
  def run(server: {}, client: {}, rule: :full_reuse, timing: TIMING)
    Dir.mktmpdir("bench-harness-") do |work|
      model = client.fetch("connections", "pooled").to_sym
      reconcile = lambda do |result, schedule, dir|
        Bench::Reconcile.for_run(result: result, schedule: schedule, work: dir, connections_model: model,
                                 rule: rule, http: 2)
      end
      executor = Bench::RunExecutor.new(id: "stub", work: work, server: server_spec(work, server),
                                        client: client_spec(work, client), timing: timing, reconcile: reconcile)
      executor.execute
      calls_path = File.join(work, "client.calls")
      calls = File.exist?(calls_path) ? Bench::Ledger.read_calls(calls_path) : []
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
end

RSpec.describe "Benchmark harness" do
  let(:root) { BenchHarnessSpec::ROOT }

  def stub(**) = BenchHarnessSpec.run(**)

  def failure_of(result) = result.fetch("failure", {})

  describe "a broken side fails the run" do
    it "passes the unplanted stubs, with reconciled port-paired connection evidence" do
      result, calls, = stub(client: { "concurrency" => 2 })
      expect(result["status"]).to eq("passed"), result.inspect
      expect(result.dig("reconcile", "evidence")).to eq("port-paired")
      expect(result.dig("reconcile", "status")).to eq("passed")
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
        expect(result["status"]).to eq("failed")
        expect(failure_of(result)).to include("side" => "stub client")
        expect(failure_of(result)["message"]).to include(message)
      end
    end

    it "passes a three-message stream when nothing is planted" do
      result, = stub(server: { "messages" => 3 }, client: { "messages" => 3 })
      expect(result["status"]).to eq("passed"), result.inspect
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
      result, = stub(client: { "fault" => "hang" })
      expect(result["status"]).to eq("hung")
      expect(failure_of(result)).to include("side" => "stub client")
      expect(failure_of(result)["message"]).to include("did not send record by its deadline")
      expect(result["survivors"]).to be_nil
      expect(pids.size).to eq(2)
      expect(pids.none? { |pid| BenchHarnessSpec.group_alive?(pid) }).to be(true)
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

    it "shows a paused response once per closed-loop worker in flight" do
      result, calls, schedule = stub(server: { "pause_at_s" => 0.1, "pause_s" => 0.3 })
      expect(result["status"]).to eq("passed"), result.inspect
      pause_end = schedule.window_start + 400_000_000
      paused = calls.select { |call| call.finish - call.start >= 150_000_000 }
      expect(paused.size).to eq(1)
      expect(paused.first.finish).to be >= pause_end
    end

    it "shows a paused response in every open-loop call scheduled during the pause" do
      result, calls, schedule = stub(server: { "pause_at_s" => 0.1, "pause_s" => 0.3 },
                                     client: { "loop" => "open", "pool" => 8, "rate" => 100, "deadline_s" => 2 },
                                     rule: :open)
      expect(result["status"]).to eq("passed"), result.inspect
      pause_start = schedule.window_start + 100_000_000
      pause_end = schedule.window_start + 400_000_000
      during = calls.select { |call| call.intended >= pause_start && call.intended < pause_end - 10_000_000 }
      expect(during.size).to be >= 20
      expect(during.map(&:finish)).to all(be >= pause_end)
      before = calls.select do |call|
        call.intended < pause_start - 50_000_000 && call.intended >= schedule.window_start
      end
      expect(before.map { |call| call.finish - call.intended }).to all(be < 100_000_000)
    end
  end

  describe "open-loop accounting" do
    def open_loop(server: {}, client: {})
      stub(server: server, client: { "loop" => "open", "pool" => 4, "rate" => 100, "deadline_s" => 0.1 }.merge(client),
           rule: :open)
    end

    it "times out calls a pause outlasts and shows ranks they reach as no success by the deadline" do
      result, calls, = open_loop(server: { "pause_at_s" => 0.1, "pause_s" => 0.4 })
      expect(result["status"]).to eq("passed"), result.inspect
      record = result.dig("sides", "client")
      expect(record["outcomes"]["timed_out"]).to be > 10
      expect(record["outcomes"].values.sum).to eq(record["cohort"])
      histogram = Bench::Histogram.from_h(record["histogram"])
      expect(histogram.percentile(0.99, record["cohort"])).to be_nil
      expect(histogram.percentile(0.1, record["cohort"])).to be < 100_000_000
      timed_out = calls.select { |call| call.outcome == :timed_out }
      expect(timed_out).not_to be_empty
      expect(result.dig("reconcile", "status")).to eq("passed")
    end

    it "counts immediate rejections as outcomes without connections and passes the connection check" do
      result, = open_loop(client: { "reject_every" => 3 })
      expect(result["status"]).to eq("passed"), result.inspect
      record = result.dig("sides", "client")
      expect(record["outcomes"]["rejected"]).to be > 5
      expect(record["outcomes"].values.sum).to eq(record["cohort"])
      histogram = Bench::Histogram.from_h(record["histogram"])
      expect(histogram.percentile(0.999, record["cohort"])).to be_nil
      expect(histogram.percentile(0.5, record["cohort"])).not_to be_nil
      expect(result.dig("reconcile", "not_on_wire")).to be > 5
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
      expect(record["throughput"]).to be < record["offered_rate"] * 0.8
      backlog = record["backlog"]
      ending = schedule.window_end
      due = calls.select { |call| call.intended < ending }
      expect(backlog["queued"]).to eq(due.count { |call| call.start >= ending })
      expect(backlog["in_flight"]).to eq(due.count { |call| call.start < ending && call.finish >= ending })
      expect(backlog["queued"] + backlog["in_flight"]).to be > 10
      expect(backlog["due"]).to eq(backlog["ended"] + backlog["queued"] + backlog["in_flight"])
      summary = open_summary(result)
      row = summary.lines.find { |text| text.start_with?("| threaded | 1 |") }
      expect(row).to include(format("%.1f/s", record["offered_rate"]), "#{backlog['queued']} queued",
                             "#{backlog['in_flight']} in flight")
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
  end

  describe "window counters" do
    it "count only the calls that complete inside the window" do
      # The pause holds every worker's call across the window end, so calls
      # that start inside the window and finish after it exist in every run.
      result, calls, schedule = stub(server: { "pause_at_s" => 0.55, "pause_s" => 0.2 },
                                     client: { "concurrency" => 8 })
      expect(result["status"]).to eq("passed"), result.inspect
      inside = calls.count { |call| call.outcome == :completed && schedule.in_window?(call.finish) }
      held = calls.count { |call| schedule.in_window?(call.start) && call.finish >= schedule.window_end }
      expect(held).to eq(8)
      expect(result.dig("sides", "client", "completed")).to eq(inside)
      # Counting by start would also take in the held calls' 150 ms or more.
      expect(result.dig("sides", "client", "histogram", "max")).to be < 100_000_000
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

    it "passes a pooled variant in a fresh-connection group that opens none" do
      result, = stub(client: { "concurrency" => 2 })
      expect(result.dig("reconcile", "opened_in_window")).to eq(0)
      expect(result["status"]).to eq("passed")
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
      result, = open_loop_without_connections
      expect(result["status"]).to eq("failed")
      expect(failure_of(result)).to include("side" => "stub server", "kind" => "connections")
      expect(failure_of(result)["message"]).to include("without a connection record")
    end

    it "fails a completed call the server ledger never saw" do
      result, = stub(server: { "plant" => "drop_ledger" })
      expect(result["status"]).to eq("failed")
      expect(failure_of(result)["message"]).to include("server ledger has no entry")
    end

    def open_loop_without_connections
      stub(server: { "plant" => "no_conn_record" },
           client: { "loop" => "open", "pool" => 4, "rate" => 50, "deadline_s" => 1 }, rule: :open)
    end

    describe "the ledger rules" do
      let(:schedule) { Bench::Schedule.new(warmup_start: 0, window_start: 100, window_end: 200) }

      def call(id, outcome, port: 0, start: 150, finish: 160)
        Bench::Ledger::Call.new(id, start, start, finish, port, outcome)
      end

      def entry(id, conn) = Bench::Ledger::Entry.new(id, conn, 151, 159, 2, :ok, "identity", "identity")

      def reconcile(calls, entries, connections, model: :per_call)
        Bench::Reconcile.new(calls: calls, schedule: schedule, connections_model: model, rule: :open, http: 2,
                             entries: entries, connections: connections).call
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
    end
  end

  describe "first calls" do
    def first_calls(processes, client = {})
      Dir.mktmpdir("bench-first-") do |work|
        reconcile = lambda do |result, schedule, dir|
          Bench::Reconcile.for_run(result: result, schedule: schedule, work: dir, connections_model: :pooled,
                                   rule: :exempt, http: 2)
        end
        executor = Bench::FirstCallExecutor.new(
          processes: processes, id: "first", work: work, server: BenchHarnessSpec.server_spec(work),
          client: BenchHarnessSpec.client_spec(work, client, mode: "first_call"),
          timing: BenchHarnessSpec::TIMING, reconcile: reconcile
        )
        executor.execute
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
    end

    it "fails the run when a process fails before its first call" do
      result = first_calls(3, "plant" => "fail_before_call")
      expect(result["status"]).to eq("failed")
      expect(failure_of(result)["side"]).to eq("stub client process 1")
      expect(failure_of(result)["message"]).to include("during build", "planted failure while building")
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

    after { FileUtils.rm_rf(work) }

    # Stub sides for the runner: each entry's stub client against the stub
    # server, and first calls likewise.
    let(:sides) do
      Class.new do
        def run(_group, entry, work:, loop_config:)
          client = { "concurrency" => 1 }.merge(loop_config)
          client["connections"] = "per_call" if entry.connections == :per_call
          [BenchHarnessSpec.server_spec(work), BenchHarnessSpec.client_spec(work, client)]
        end

        def with_yjit = self
      end.new
    end

    it "writes ordered, positioned, sanitized records with every D6 field" do
      group = Bench::Matrix.group(id: "stub-group", kind: :warm, protocol: "connect", payload: "16b", concurrency: 1,
                                  entries: [Bench::Matrix.ruby_entry("hyper-pooled", false),
                                            Bench::Matrix.ruby_entry("threaded", false)],
                                  primary: true, pairs: [%w[hyper-pooled threaded]])
      settings = { "label" => "self-test", "machine" => "stub", "seed" => 3, "rounds" => 2 }
      runner = Bench::Runner.new(groups: [group], sides: sides, out: work, settings: settings,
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
      processes = records.select { |record| record["type"] == "process_environment" }
      expect(processes.size).to eq(8)
      expect(processes.map { |record| record["role"] }.uniq).to contain_exactly("client", "server")
      client = processes.find { |record| record["role"] == "client" }["environment"]
      expect(client.keys).to include("ruby", "yjit", "variables", "affinity", "gems")
      expect(records.last).to include("type" => "supervisor", "status" => "passed")
      [root, Dir.home, Socket.gethostname].each { |secret| expect(text).not_to include(secret) }
      expect(File.exist?(File.join(work, ".work"))).to be(false)
      summary = Bench::Summary.render(runner.results_path)
      expect(summary).to include("## Primary comparisons", "This run made 1 primary comparison(s)",
                                 "## Go references", "## Elapsed time")
    end

    it "runs every group on each Ruby in turn into one results file, never merging them" do
      group = Bench::Matrix.group(id: "stub-group", kind: :warm, protocol: "connect", payload: "16b", concurrency: 1,
                                  entries: [Bench::Matrix.ruby_entry("hyper-pooled", false),
                                            Bench::Matrix.ruby_entry("threaded", false)],
                                  primary: true, pairs: [%w[hyper-pooled threaded]])
      settings = { "label" => "self-test", "rubies" => %w[first second] }
      runner = Bench::Runner.new(groups: [group], sides: { "first" => sides, "second" => sides }, out: work,
                                 settings: settings, timing: BenchHarnessSpec::TIMING, rounds: 1, primary_rounds: 1,
                                 log: nil)
      runner.run
      records = File.readlines(runner.results_path).map { |line| JSON.parse(line) }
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

    it "rewrites the repository, home, host and user names out of text" do
      text = "#{root}/bench/x.rb #{Dir.home}/y /opt/a/b/c #{Socket.gethostname}"
      cleaned = Bench::Sanitize.text(text)
      expect(cleaned).to include("bench/x.rb", "~/y", "<path>/b/c")
      [root, Dir.home, Socket.gethostname].each { |secret| expect(cleaned).not_to include(secret) }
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

    def run_records(group, entry, round, completed, kind: "client", status: "passed")
      common = { "group" => group, "entry" => entry, "round" => round, "position" => 1 }
      [common.merge("type" => "run", "kind" => kind, "status" => status, "schedule" => schedule, "elapsed_s" => 12.0),
       common.merge("type" => "side", "role" => "client", "completed" => completed,
                    "histogram" => histogram(1_000_000, completed), "cpu" => { "per_1000_calls_s" => 0.5 })]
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

    it "renders attribution only for declared pairs that pass the range rule" do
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
      one_group = records.reject { |record| record["entry"] == "hyper-per-call" }
      expect(render(one_group)[/## Attribution.*?## Connection evidence/m]).to include("(none)")
    end

    it "makes no claim from a one-round, failed or overlapping primary group" do
      pair = [%w[hyper-pooled threaded]]
      cases = {
        "no claim: one round" => [1, "passed", [100, 200]],
        "no claim: the group failed" => [3, "failed", [100, 200]],
        "within the observed spread" => [3, "passed", [100, 101]],
        "ranges do not overlap" => [3, "passed", [100, 200]]
      }
      cases.each do |verdict, (rounds, status, (a, b))|
        records = [environment, group_record("p", rounds: rounds, status: status, primary: true, pairs: pair)]
        (1..rounds).each do |round|
          records.concat(run_records("p", "hyper-pooled", round, (a * 10) + (round * (a == 100 && b == 101 ? 5 : 0))))
          records.concat(run_records("p", "threaded", round, b * 10))
        end
        expect(render(records)[/## Primary comparisons.*?## Results/m]).to include(verdict)
      end
    end

    it "gates p99 and p99.9 on call counts and shows contention groups at p50 only" do
      records = [environment, group_record("c", kind: "contention"), *run_records("c", "threaded", 1, 500)]
      row = render(records).lines.find { |line| line.start_with?("| threaded |") }
      expect(row.split("|").map(&:strip).reject(&:empty?).size).to eq(9)
      expect(row).not_to include("CPU")
      records = [environment, group_record("w"), *run_records("w", "threaded", 1, 999)]
      row = render(records).lines.find { |line| line.start_with?("| threaded |") }
      cells = row.split("|").map(&:strip)
      expect(cells[7..8]).to eq(%w[- -])
    end

    it "refuses to mark a dirty tree committable and lists version drift against a baseline" do
      baseline = File.join(dir, "baseline.jsonl")
      File.write(baseline, "#{JSON.generate('type' => 'process_environment',
                                            'environment' => { 'gems' => { 'async' => '2.0.0' } })}\n")
      records = [environment(dirty: true),
                 { "type" => "process_environment", "environment" => { "gems" => { "async" => "2.1.0" } } }]
      summary = render(records, baseline: baseline)
      expect(summary).to include("Not committable as a baseline")
      expect(summary).to include("| gem async | 2.0.0 | 2.1.0 |")
    end
  end

  describe "checks" do
    it "tells the Async admission rejection apart from other unavailable errors" do
      error = Struct.new(:code, :message)
      expect(Bench::Check.classify(error.new(:unavailable, Bench::Check::ADMISSION_FULL)).first).to eq(:rejected)
      expect(Bench::Check.classify(error.new(:unavailable, "connection refused")).first).to eq(:unavailable)
      closed = error.new(:unavailable, "HTTP/2 transport admission is closed")
      expect(Bench::Check.classify(closed).first).to eq(:unavailable)
      expect(Bench::Check.classify(error.new(:deadline_exceeded, "late")).first).to eq(:timed_out)
      expect(Bench::Check.classify(error.new(:internal, "boom")).first).to eq(:failed)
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

    it "lists the exact phase 1 inventory" do
      inventory = Bench::Matrix.inventory
      expect(inventory["runs_per_round"]).to eq(184)
      expect(inventory["references"]).to eq(50)
      expect(inventory["kinds"].transform_values { |kind| kind.values_at("groups", "runs", "references") })
        .to eq(warm: [22, 56, 28], open: [6, 12, 0], contention: [4, 8, 0], yjit: [4, 8, 0], falcon: [2, 4, 2],
               first_call: [2, 18, 0], fresh: [4, 28, 20])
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
end
