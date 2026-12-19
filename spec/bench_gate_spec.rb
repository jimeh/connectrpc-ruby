# frozen_string_literal: true

require "fileutils"
require "json"
require "rbconfig"
require "tmpdir"
require_relative "../bench/lib/gate/estimate"
require_relative "../bench/lib/gate/plan"
require_relative "../bench/lib/gate/report"
require_relative "../bench/lib/gate/runner"
require_relative "../bench/lib/gate/store"

# The HTTP/2 engine gate's run and report (docs/development.md, "HTTP/2 engine
# gate"), over stub tools and synthetic results.
module BenchGateSpec
  ROOT = File.expand_path("..", __dir__)
  ENV_CLEAN = { "RUBYOPT" => nil, "BUNDLE_GEMFILE" => nil, "BUNDLER_SETUP" => nil, "RUBYLIB" => nil }.freeze
  SOURCE = { "revision" => "a" * 40, "dirty" => false, "diff_sha256" => nil }.freeze
  SECOND = 1_000_000_000
  COMPARISON = %w[upstream owned owned upstream].freeze

  module_function

  # Polls the block until it is truthy; nil after the timeout.
  def poll(seconds)
    deadline = Bench.now + (seconds * SECOND)
    until (value = yield)
      return if Bench.now > deadline

      sleep(0.01)
    end
    value
  end

  def alive?(pid)
    Process.kill(0, pid)
  rescue Errno::ESRCH
    false
  end

  # results.jsonl records of one bench unit, every round alike. figures: entry
  # id => { calls:, cpu: } per second and per 1,000 calls, or { growth: } in kB
  # of RSS; an entry without its own has STEADY's.
  STEADY = { calls: 1000, cpu: 0.2, growth: 0 }.freeze

  def bench_records(unit, figures, rounds: unit.rounds, engine: unit.engine)
    common = { "ruby" => unit.ruby, "group" => unit.group.id }
    runs = unit.group.entries.product((1..rounds).to_a).flat_map do |entry, round|
      key = common.merge("entry" => entry.id, "round" => round, "kind" => entry.kind.to_s, "engine" => engine)
      run_records(key, **STEADY, **figures.fetch(entry.id, {}))
    end
    [*runs, common.merge("type" => "group", "kind" => unit.group.kind.to_s, "status" => "passed", "rounds" => rounds)]
  end

  def run_records(key, calls:, cpu:, growth:)
    measured = { "cpu" => { "per_1000_calls_s" => cpu }, "quiescent_rss_kb" => 1_000,
                 "samples" => [{ "rss_kb" => 1_000 + growth }] }
    client = { "completed" => calls * 10 }
    sides = { "client" => client.merge(measured) }
    sides = { "server" => measured, "client" => client } if key["kind"] == "host"
    [key.merge("type" => "run", "status" => "passed",
               "schedule" => { "window_start" => 0, "window_end" => 10 * SECOND }),
     *sides.map { |role, side| key.merge("type" => "side", "role" => role, **side) }]
  end

  def soak_events(engine, peak, post)
    Bench::Gate::Report::SOAK_SIDES.flat_map do |lane, role|
      common = { "lane" => lane, "role" => role }
      [common.merge("type" => "prepared", "environment" => { "h2_engine" => { role => engine } }),
       common.merge("type" => "sample", "elapsed" => 1, "memory" => { "rss_kb" => peak }),
       common.merge("type" => "finish", "elapsed" => 2, "memory" => { "rss_kb" => post })]
    end
  end

  def probe(engine, condition)
    { "type" => "probe", "ruby" => "3.4.12", "host" => "async", "configuration" => "default", "probe" => "ping-flood",
      "h2_engine" => { "11" => { "client" => engine, "server" => engine }, "12" => nil },
      "verdict" => condition["result"], "conditions" => [condition] }
  end
end

RSpec.describe Bench::Gate do
  let(:dir) { Dir.mktmpdir("bench-gate-spec-") }
  let(:gate) { File.join(dir, "gate") }

  after { FileUtils.rm_rf(dir) }

  def plan(**settings) = Bench::Gate::Plan.new(settings.transform_keys(&:to_s))

  def start(plan, source: BenchGateSpec::SOURCE) = Bench::Gate::Store.start(gate, plan.settings, source: source)

  describe Bench::Gate::Plan do
    it "measures every item of the gate, each cell's passes back to back and the probes once per engine" do
      units = plan.units
      expect(units.map(&:ruby).chunk_while { |a, b| a == b }.map(&:first)).to eq(%w[3.4.12 4.0.9])
      cells = units.chunk_while { |a, b| a.cell == b.cell }.to_a
      expect(cells.map { |cell| cell.first.cell }).to match_array(units.map(&:cell).uniq)
      expect(cells.map { |cell| [cell.first.item == "hardening", cell.map(&:pass)] }.uniq)
        .to contain_exactly([false, [1, 2]], [true, [1]])
      expect(units.filter_map(&:rounds).uniq).to eq([3])

      one = units.select { |unit| unit.pass == 1 && unit.ruby == "3.4.12" }
      expect(one.map(&:item).tally).to eq("server" => 26, "client" => 26, "memory" => 12, "soak" => 1, "hardening" => 1)
      entries = one.filter_map(&:group).flat_map(&:entries)
      expect(entries.map(&:id).uniq).to contain_exactly(
        "async-host", "async-host+tls", "falcon-h2", "falcon-h2+tls", "threaded", "threaded+tls", "per-call",
        "per-call+tls", "async-idle", "async-streams"
      )
      expect(one.filter_map(&:group).select(&:yjit)).to be_empty
      expect(one.filter_map(&:group).map(&:loop).uniq).to contain_exactly(:closed, :fleet)
    end

    it "puts a comparison's passes in counterbalanced order and accepts no other" do
      compared = plan(engines: BenchGateSpec::COMPARISON, rubies: %w[3.4.12], items: %w[soak hardening])
      expect(compared.units.map(&:id)).to eq([*(1..4).map { |pass| "pass#{pass}-3.4.12-soak" },
                                              "pass1-3.4.12-hardening", "pass2-3.4.12-hardening"])
      expect(compared.units.map(&:engine)).to eq([*BenchGateSpec::COMPARISON, "upstream", "owned"])
      expect { plan(engines: %w[upstream owned]) }.to raise_error(ArgumentError, /choose engines/)
    end

    it "runs each unit through its existing tool, with the results in the gate directory" do
      selected = plan(rubies: [RUBY_VERSION], items: %w[server soak hardening], groups: %w[host-grpc-16b-c8],
                      cpus: { "client" => "0,1", "server" => "2-3" }, rounds: 2)
      commands = selected.units.select { |unit| unit.pass == 1 }
                         .map { |unit| selected.command(unit, "/out").first.drop(1).join(" ") }
      expect(selected.run_command("vendor/bench/gate")).to eq(
        "mise run bench:gate -- run vendor/bench/gate --engines upstream,upstream --ruby #{RUBY_VERSION} " \
        "--cpus 'client=0;1,server=2-3' --rounds 2 --items server,soak,hardening --groups host-grpc-16b-c8"
      )
      expect(commands).to eq(
        ["scripts/bench.rb --engine upstream --ruby #{RUBY_VERSION} --out /out " \
         "--label pass1-#{RUBY_VERSION}-host-grpc-16b-c8 --cpus client=0;1,server=2-3 --rounds 2 " \
         "--variant async-host,falcon-h2 --no-references host-grpc-16b-c8",
         "scripts/load_soak.rb --engine upstream --out /out",
         "scripts/hardening.rb --engine upstream --ruby #{RUBY_VERSION} --out /out " \
         "--label pass1-#{RUBY_VERSION}-hardening --cpus server=2-3,driver=0;1"]
      )
    end
  end

  describe Bench::Gate::Runner do
    let(:behavior) { File.join(dir, "behavior").tap { |path| FileUtils.mkdir_p(path) } }
    let(:selected) { plan(rubies: [RUBY_VERSION], items: %w[server], groups: ["host-connect-16b-c?"]) }
    let(:ids) { [1, 8].product([1, 2]).map { |c, pass| "pass#{pass}-#{RUBY_VERSION}-host-connect-16b-c#{c}" } }

    def stub(name) = File.join(BenchGateSpec::ROOT, "bench/stubs", name)
    def started = File.readlines(File.join(behavior, "started"), chomp: true)
    def forget = File.delete(File.join(behavior, "started"))
    def behave(name) = File.write(File.join(behavior, name), "")

    def statuses
      units = JSON.parse(File.read(File.join(gate, "gate.json"))).fetch("units")
      ids.map { |id| units.dig(id, "status") }
    end

    def run_gate(store = start(selected), source: BenchGateSpec::SOURCE)
      command = ->(unit, out) { [[RbConfig.ruby, stub("gate_tool.rb"), out, behavior, unit.id], {}] }
      described_class.new(store, selected.units, command: command, source: -> { source }, log: nil).run
    end

    # Signals a gate process once its second unit's tool runs. Returns the
    # gate's exit status, nil if it does not exit, and whether the tool is
    # still alive by then.
    def interrupt(signal)
      gate_run = Process.detach(Process.spawn(BenchGateSpec::ENV_CLEAN, RbConfig.ruby, stub("gate.rb"), gate, behavior,
                                              chdir: BenchGateSpec::ROOT, out: File::NULL))
      holding = File.join(behavior, "holding")
      expect(BenchGateSpec.poll(20) { File.exist?(holding) }).to be_truthy, "the second unit never started"
      tool = Integer(File.read(holding))
      Process.kill(signal, gate_run.pid)
      gate_run.join(20)
      [gate_run.alive? ? nil : gate_run.value, BenchGateSpec.alive?(tool)]
    ensure
      [tool, gate_run&.pid].compact.each { |pid| Process.kill("KILL", pid) if BenchGateSpec.alive?(pid) }
      gate_run&.join
    end

    it "goes on after a failed unit, reports it and reruns only that one" do
      behave("fail-#{ids[1]}")
      expect(run_gate).to be(false)
      expect(started).to eq(ids)
      expect(statuses).to eq(%w[passed failed passed passed])
      state = JSON.parse(File.read(File.join(gate, "gate.json"))).dig("units", ids[1])
      expect(state).to include("exit_status" => 1, "load_start" => [Float] * 3, "load_end" => [Float] * 3,
                               "started_at" => /\A\d{4}-.+Z\z/, "ended_at" => /\A\d{4}-.+Z\z/)

      File.delete(File.join(behavior, "fail-#{ids[1]}"))
      forget
      expect(run_gate).to be(true)
      expect(started).to eq([ids[1]])
    end

    %w[INT TERM].each do |signal|
      it "stops the running tool on SIG#{signal} and resumes without its partial results" do
        behave("hold-#{ids[1]}")
        status, tool_alive = interrupt(signal)
        expect(tool_alive).to be(false)
        expect(status.exitstatus).to eq(130)
        expect(statuses).to eq(["passed", "interrupted", nil, nil])

        File.delete(File.join(behavior, "hold-#{ids[1]}"))
        forget
        source = { "revision" => "stub", "dirty" => false, "diff_sha256" => nil }
        expect(run_gate(start(selected, source: source), source: source)).to be(true)
        expect(started).to eq(ids.drop(1))
        expect(Dir.children(File.join(gate, "units", ids[1]))).to eq(["results.jsonl"])
        expect(Dir.children(File.join(gate, "replaced", "#{ids[1]}-1"))).to contain_exactly("partial", "results.jsonl")
      end
    end

    it "never takes a unit whose gate run was killed, or whose results are gone, as complete" do
      run_gate
      store = start(selected)
      store.update(selected.units[0], status: "running")
      FileUtils.rm_rf(store.results(selected.units[2]))
      forget
      expect(run_gate).to be(true)
      expect(started).to eq(ids.values_at(0, 2))
    end

    it "measures the named cells again in every pass and keeps what it replaced with the cause" do
      run_gate
      forget
      store = start(selected)
      store.repeat(selected.passes_of(["#{RUBY_VERSION}/host-connect-16b-c8"]), "a backup ran")
      expect(run_gate(store)).to be(true)
      expect(started).to eq(ids.last(2))
      kept = File.join(gate, "replaced", "#{ids[2]}-1")
      expect(Dir.children(kept)).to eq(["results.jsonl"])
      expect(Bench::Gate::Report.new(gate).render)
        .to include("Units complete: 4 of 4; 2 with replaced results", "| #{ids[2]} | a backup ran | #{kept} | - |")
    end

    it "refuses other settings, another revision and a second run at once" do
      store = start(selected)
      expect { start(plan(rubies: [RUBY_VERSION], items: %w[server], groups: ["host-connect-16b-c?"], rounds: 2)) }
        .to raise_error(ArgumentError, /started with other settings \(rounds\)/)
      other = BenchGateSpec::SOURCE.merge("revision" => "b" * 40)
      dirty = BenchGateSpec::SOURCE.merge("dirty" => true, "diff_sha256" => "1")
      expect { start(selected, source: other) }
        .to raise_error(ArgumentError, /started at aaaaaaaaaaaa, and this is bbb/)
      expect { start(selected, source: dirty) }.to raise_error(ArgumentError, /this is aaaaaaaaaaaa with local changes/)
      expect { run_gate(store, source: other) }.to raise_error(ArgumentError, /start a new directory/)
      store.locked { expect { run_gate }.to raise_error(ArgumentError, /another gate run/) }
      expect(File.exist?(File.join(behavior, "started"))).to be(false)
    end

    it "refuses a directory that git would count as a change of the repository" do
      expect { Bench::Gate::Store.start(File.join(BenchGateSpec::ROOT, "bench/gate"), selected.settings) }
        .to raise_error(ArgumentError, /not ignored/)
    end
  end

  describe Bench::Gate::Report do
    let(:groups) { %w[host-connect-1k-c8] }

    # Writes each unit's results as its tool would and renders the report.
    # The block gives a unit's records, or nil for a unit that did not run.
    def render(plan)
      store = start(plan)
      plan.units.each do |unit|
        records = yield(unit)
        next unless records

        FileUtils.mkdir_p(store.results(unit))
        File.write(store.evidence(unit), records.map { |record| "#{JSON.generate(record)}\n" }.join)
        store.update(unit, status: "passed", exit_status: 0, load_start: [unit.pass, 0, 0], load_end: [2.5, 0, 0])
      end
      described_class.new(gate).render
    end

    def compared(**settings)
      plan(engines: BenchGateSpec::COMPARISON, rubies: %w[3.4.12], rounds: 1, **settings)
    end

    # One server group, with each pass's figures per entry, or nil for a pass
    # that did not run.
    def server(*passes, engine: nil)
      render(compared(items: %w[server], groups: groups)) do |unit|
        figures = passes.fetch(unit.pass - 1)
        figures && BenchGateSpec.bench_records(unit, figures, engine: engine || unit.engine)
      end
    end

    def figures(calls, cpu) = { calls: calls, cpu: cpu }

    def row(report, entry, metric) = report.lines.find { |line| line.include?("| #{entry} | #{metric}") }.to_s.chomp

    it "compares the medians of both engines' passes for each variant and TLS mode alone" do
      report = server({}, { "async-host" => figures(940, 0.209), "falcon-h2+tls" => figures(930, 0.2) },
                      { "async-host" => figures(980, 0.209), "falcon-h2+tls" => figures(950, 0.2) },
                      { "async-host" => figures(1010, 0.2) })
      expect(row(report, "async-host", "calls/s"))
        .to eq("| host-connect-1k-c8 | async-host | calls/s | 1000 | 940 | 980 | 1010 | 4.3% | 95.5% | pass |")
      expect(row(report, "async-host", "CPU"))
        .to end_with("| 0.2000 | 0.2090 | 0.2090 | 0.2000 | 0.0% | 104.5% | pass |")
      expect(row(report, "falcon-h2+tls", "calls/s")).to end_with("| 94.0% | fail |")
      expect(row(report, "falcon-h2", "calls/s")).to end_with("| 100.0% | pass |")
      expect(report).to include("| server | 4 | 3 | 1 | 0 | 0 |", "engines observed: upstream, owned",
                                "Load average (1 min) at the units' starts and ends: 1 to 4", "Units complete: 4 of 4")
    end

    it "fails a variant on its CPU per call alone" do
      owned = { "async-host" => figures(1000, 0.211) }
      report = server({}, owned, owned, {})
      expect(row(report, "async-host", "calls/s")).to end_with("| 100.0% | fail |")
      expect(row(report, "async-host", "CPU")).to end_with("| 105.5% | fail |")
    end

    it "calls a variant inconclusive when the upstream passes drift" do
      report = server({}, { "async-host+tls" => figures(100, 9) }, { "async-host+tls" => figures(100, 9) },
                      { "async-host+tls" => figures(1051, 0.2) })
      expect(row(report, "async-host+tls", "calls/s")).to end_with("| 5.1% | 9.8% | inconclusive |")
    end

    it "calls a variant inconclusive when the owned passes drift as well" do
      report = server({}, { "async-host" => figures(1060, 0.2) }, {}, {})
      expect(row(report, "async-host", "calls/s")).to end_with("| 6.0% | 103.0% | inconclusive |")
    end

    it "never passes a variant whose evidence is missing, failed or from another engine" do
      report = server({}, {}, nil, {})
      expect(row(report, "async-host", "calls/s"))
        .to end_with("| 1000 | 1000 | not measured | 1000 | - | - | not measured |")
      expect(report).to include("| pass3-3.4.12-host-connect-1k-c8 | not run |", "| server | 4 | 0 | 0 | 0 | 4 |")
      FileUtils.rm_rf(gate)

      report = server({}, {}, {}, {}, engine: "upstream")
      expect(row(report, "async-host", "calls/s")).to include("| 1000 | not measured | not measured | 1000 |")
      expect(report).to include("| pass2-3.4.12-host-connect-1k-c8 | measured upstream |")
      FileUtils.rm_rf(gate)

      report = render(compared(items: %w[server], groups: groups)) do |unit|
        records = BenchGateSpec.bench_records(unit, {}, rounds: 2)
        records.find { |record| record["type"] == "run" }["status"] = "failed" if unit.pass == 1
        records
      end
      expect(report).to include("| server | 4 | 0 | 0 | 0 | 4 |")
    end

    it "shows a baseline's medians and drift without a verdict" do
      report = render(plan(rubies: %w[3.4.12], items: %w[memory], groups: %w[fleet-*-n100])) do |unit|
        growth = { "async-idle" => [80_000, 82_000], "async-streams" => [9_000, 10_000] }
                 .transform_values { |passes| { growth: passes.fetch(unit.pass - 1) } }
        records = BenchGateSpec.bench_records(unit, growth)
        outlier = records.find { |record| record["type"] == "side" && record["round"] == 2 }
        outlier["samples"] = [{ "rss_kb" => 900_000 }]
        records
      end
      expect(row(report, "async-idle", "RSS growth")).to end_with("| 80000 | 82000 | 2.5% | baseline |")
      expect(row(report, "async-streams", "RSS growth")).to end_with("| 9000 | 10000 | 11.1% | inconclusive |")
      expect(report).to include("is an upstream baseline", "| memory | 2 | 1 | 1 | 0 |",
                                "Not gate evidence: The gate needs pinned CPUs.")
    end

    it "judges memory growth and the soak's RSS by the memory limit" do
      report = render(compared(items: %w[memory soak], groups: %w[push-idle-n100])) do |unit|
        grown = unit.engine == "owned"
        if unit.item == "soak"
          BenchGateSpec.soak_events(unit.engine, grown ? 109_000 : 100_000, grown ? 89_000 : 80_000)
        else
          BenchGateSpec.bench_records(unit, { "async-host" => { growth: grown ? 11_000 : 10_000 },
                                              "falcon-h2" => { growth: grown ? 11_100 : 10_000 } })
        end
      end
      expect(row(report, "async-host", "RSS growth")).to end_with("| 110.0% | pass |")
      expect(row(report, "falcon-h2", "RSS growth")).to end_with("| 111.0% | fail |")
      expect(row(report, "server", "peak RSS")).to end_with("| 109.0% | fail |")
      expect(row(report, "server", "RSS after GC")).to end_with("| 111.2% | fail |")
    end

    # One group's units, its added ones included, with the calls/s of each pass.
    def extend_by_rule(first, added = nil)
      selected = compared(items: %w[server], groups: groups, rounds: 3)
      write = lambda do |store, units, calls|
        units.each do |unit|
          FileUtils.mkdir_p(store.results(unit))
          records = BenchGateSpec.bench_records(unit, { "async-host" => figures(calls.fetch(unit.pass - 1), 0.2) })
          File.write(store.evidence(unit), records.map { |record| "#{JSON.generate(record)}\n" }.join)
          store.update(unit, status: "passed", exit_status: 0)
        end
      end
      store = start(selected)
      write.call(store, selected.units, first)
      needed = described_class.new(gate).extendable
      store.extend_cells(needed)
      write.call(store, store.plan.units.select(&:added), added) if added
      [needed, store]
    end

    it "gives a group more rounds only when an engine's passes drift or a ratio is close to its limit" do
      cell = ["3.4.12/host-connect-1k-c8"]
      { [1000, 1000, 1000, 1000] => [], [1000, 981, 981, 1000] => [], [1000, 900, 900, 1000] => [],
        [1000, 979, 979, 1000] => cell, [1000, 921, 921, 1000] => cell, [1000, 1000, 1000, 1051] => cell,
        [1000, 1000, 1051, 1000] => cell }.each do |calls, expected|
        expect(extend_by_rule(calls).first).to eq(expected), calls.inspect
        FileUtils.rm_rf(gate)
      end
    end

    it "adds the rounds to every pass, judges all of them together and never adds more" do
      needed, store = extend_by_rule([1000, 940, 940, 1000], [2000, 1000, 1000, 2000])
      added = store.plan.units.select(&:added)
      expect(added.map(&:id)).to eq((1..4).map { |pass| "pass#{pass}-3.4.12-host-connect-1k-c8-added" })
      expect(added.map(&:rounds)).to eq([2] * 4)
      report = described_class.new(gate)
      # Medians of 1000, 1000, 1000, 2000, 2000 and of 940, 940, 940, 1000, 1000.
      expect(row(report.render, "async-host", "calls/s"))
        .to end_with("| 1000 | 940 | 940 | 1000 | 0.0% | 94.0% | fail |")
      expect([needed.size, report.extendable]).to eq([1, []])
      expect(report.render).to include("rounds 3, groups extended to 5: 1")

      store.update(added.last, status: "failed")
      expect(row(described_class.new(gate).render, "async-host", "calls/s")).to end_with("| not measured |")
    end

    it "names the command for groups that need more rounds, and repeats only what still drifts with them" do
      _, store = extend_by_rule([1000, 1000, 1000, 1100])
      options = "run #{gate} --engines upstream,owned,owned,upstream --ruby 3.4.12 --rounds 3 --items server " \
                "--groups host-connect-1k-c8"
      store.data["extended"].clear
      store.save
      report = described_class.new(gate).render
      expect(report).to include("mise run bench:gate -- #{options} --extend\n")
      expect(report).not_to include("--repeat")
      FileUtils.rm_rf(gate)

      extend_by_rule([1000, 1000, 1000, 1100], [1000, 1000, 1000, 1100])
      report = described_class.new(gate).render
      expect(report).to include("#{options} --repeat 3.4.12/host-connect-1k-c8 --cause inconclusive\n")
      expect(report).not_to include("--extend")
    end

    it "shows a probe whose earlier failure a later attempt replaced" do
      selected = plan(rubies: %w[3.4.12], items: %w[hardening])
      failed = { "condition" => "control queue", "limit" => "1", "observed" => "2", "result" => "fail" }
      render(selected) { |unit| [BenchGateSpec.probe(unit.engine, failed)] }
      store = start(selected)
      store.repeat(selected.units, "the VM paused")
      store.clear(selected.units.first)
      report = render(selected) { |unit| [BenchGateSpec.probe(unit.engine, failed.merge("result" => "pass"))] }
      expect(report).to include("| the VM paused |", "| ping-flood async default (fail) |",
                                "| ping-flood | async | default | pass |")
    end

    it "lists the probes' verdicts and the conditions that differ between the engines, without judging them" do
      report = render(compared(items: %w[hardening])) do |unit|
        held = unit.engine == "owned" ? { "observed" => "900 frames", "result" => "pass" } : nil
        condition = { "condition" => "control queue", "limit" => "1024 frames", "observed" => "4000 frames",
                      "result" => "fail" }
        [BenchGateSpec.probe(unit.engine, condition.merge(held.to_h))]
      end
      expect(report).to include(
        "| ping-flood | async | default | fail | pass |",
        "| ping-flood | async | default | control queue | 1024 frames | fail (4000 frames) | pass (900 frames) |",
        "| rapid-reset | async | default | not measured | not measured |"
      )
    end
  end
end
