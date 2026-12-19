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
require_relative "../bench/lib/output"

# The HTTP/2 engine gate's run and report (docs/development.md, "HTTP/2 engine
# gate"), over stub tools and synthetic results.
module BenchGateSpec
  ROOT = File.expand_path("..", __dir__)
  ENV_CLEAN = { "RUBYOPT" => nil, "BUNDLE_GEMFILE" => nil, "BUNDLER_SETUP" => nil, "RUBYLIB" => nil }.freeze
  SOURCE = { "revision" => "a" * 40, "dirty" => false, "files" => { "Gemfile.lock" => "1" } }.freeze
  SOAK = File.join(ROOT, "bench/results/2026-12-17-load-soak/events.jsonl")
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

  # The records around a tool's results, as bench and the probes write them.
  def run_around(unit, status, records, **settings)
    recorded = { "label" => unit.id, "rubies" => [unit.ruby], "engine" => unit.engine,
                 "pinning" => { "client" => "unpinned", "server" => "unpinned", "driver" => "unpinned" } }
    [SOURCE.slice("revision", "dirty").merge("type" => "run_environment",
                                             "settings" => recorded.merge(settings.transform_keys(&:to_s))),
     *records, { "type" => "supervisor", "status" => status }]
  end

  # results.jsonl records of one bench unit, every round alike. figures: entry
  # id => { calls:, cpu: } per second and per 1,000 calls, or { growth: } in kB
  # of RSS; an entry without its own has STEADY's.
  STEADY = { calls: 1000, cpu: 0.2, growth: 100 }.freeze

  def bench_records(unit, figures = {})
    common = { "ruby" => unit.ruby, "group" => unit.group.id }
    runs = unit.group.entries.product((1..unit.rounds).to_a).flat_map do |entry, round|
      key = common.merge("entry" => entry.id, "round" => round, "kind" => entry.kind.to_s, "engine" => unit.engine)
      run_records(key, **STEADY, **figures.fetch(entry.id, {}))
    end
    group = { "type" => "group", "kind" => unit.group.kind.to_s, "status" => "passed", "rounds" => unit.rounds }
    run_around(unit, "passed", [*runs, common.merge(group)], groups: [unit.group.id], rounds: unit.rounds)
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

  # The committed soak as if the unit had measured it, with the RSS of the
  # engine's sides under load and after the last GC.
  def soak_events(unit, peak = 100_000, post = 80_000)
    events = File.readlines(SOAK).map { |line| JSON.parse(line) }
    events.first.merge!(SOURCE.slice("revision", "dirty"))
    events.first["settings"].merge!("ruby" => unit.ruby, "engine" => unit.engine)
    events.each do |event|
      event["environment"]["h2_engine"] = { event["role"] => unit.engine } if event["type"] == "prepared"
      next unless event["memory"] && Bench::Gate::Evidence::SOAK_SIDES.include?(event.values_at("lane", "role"))

      event["memory"]["rss_kb"] = event["type"] == "finish" ? post : peak
    end
  end

  # The whole probe matrix, passed but for the probes that differ: their keys
  # with the result and observation of their one condition.
  CONDITION = { "condition" => "control queue", "limit" => "1024 frames", "observed" => "900 frames",
                "result" => "pass" }.freeze

  def probe_records(unit, differing = {})
    probes = Bench::Hardening::Matrix.runs.map do |run|
      key = [run.probe.id, run.host, run.configuration.id]
      condition = CONDITION.merge(differing.fetch(key, {}))
      { "type" => "probe", "ruby" => unit.ruby, "probe" => key[0], "host" => key[1], "configuration" => key[2],
        "h2_engine" => { "11" => { "client" => unit.engine, "server" => unit.engine }, "12" => nil },
        "verdict" => condition["result"], "conditions" => [condition] }
    end
    run_around(unit, "complete", probes)
  end

  def records(unit)
    case unit.item
    when "soak" then soak_events(unit)
    when "hardening" then probe_records(unit)
    else bench_records(unit)
    end
  end

  def write(path, records)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, records.map { |record| "#{JSON.generate(record)}\n" }.join)
  end

  # Measures what a store's blocks still lack. The block gives a unit's
  # records, or nil where the attempt stops.
  def measure(store)
    store.plan.blocks.reject { |block| store.current(block) }.each do |block|
      attempt = store.start(block)
      block.units.each do |unit|
        break unless (records = yield(unit))

        write(store.evidence(attempt, unit), records)
        store.update(attempt, unit, status: "passed", load_start: [unit.pass, 0, 0], load_end: [2.5, 0, 0],
                                    sha256: Bench::Gate::Store.digest(store.evidence(attempt, unit)))
      end
    end
  end
end

RSpec.describe Bench::Output do
  it "refuses a results directory whose work directory exists, since the tool would delete that" do
    Dir.mktmpdir("bench-output-spec-") do |dir|
      out = File.join(dir, "results")
      expect(described_class.directory(out, "unused")).to eq(out)
      FileUtils.mkdir_p(File.join(dir, ".work", "results"))
      expect { described_class.directory(out, "unused") }.to raise_error(ArgumentError, /would use and delete it/)
    end
  end
end

RSpec.describe Bench::Gate do
  let(:dir) { Dir.mktmpdir("bench-gate-spec-") }
  let(:gate) { File.join(dir, "gate") }

  after { FileUtils.rm_rf(dir) }

  def plan(**settings) = Bench::Gate::Plan.new(settings.transform_keys(&:to_s))

  def with_store(plan, source: BenchGateSpec::SOURCE, &)
    Bench::Gate::Store.open(gate, plan.settings, source: source, &)
  end

  describe Bench::Gate::Plan do
    it "measures every item of the gate, each cell's passes back to back and the probes once per engine" do
      units = plan.units
      expect(units.map(&:ruby).chunk_while { |a, b| a == b }.map(&:first)).to eq(%w[3.4.12 4.0.9])
      cells = units.chunk_while { |a, b| a.cell == b.cell }.to_a
      expect(cells.map { |cell| cell.first.cell }).to match_array(units.map(&:cell).uniq)
      expect(cells.map { |cell| [cell.first.item == "hardening", cell.map(&:pass)] }.uniq)
        .to contain_exactly([false, [1, 2]], [true, [1]])
      expect(units.filter_map(&:rounds).uniq).to eq([3])
      expect(plan.blocks.flat_map(&:units)).to eq(units)
      expect(plan.blocks.map { |block| [block.units.map(&:cell).uniq.size, block.units.size] }.tally)
        .to eq([1, 2] => 130, [1, 1] => 2)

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

  describe Bench::Gate::Evidence do
    let(:selected) { plan(rubies: %w[3.4.12], items: %w[server soak hardening], groups: %w[host-connect-1k-c8]) }

    def unit(item) = selected.units.find { |one| one.item == item }

    def problem(unit, records, **)
      path = File.join(dir, "evidence")
      BenchGateSpec.write(path, records)
      described_class.new(unit, path, source: BenchGateSpec::SOURCE, **).problem
    end

    # The unit's records with the first one of that type changed.
    def changed(unit, type)
      BenchGateSpec.records(unit).tap { |records| yield records.find { |record| record["type"] == type } }
    end

    it "accepts a finished run of each tool with all of its figures" do
      %w[server soak hardening].each { |item| expect(problem(unit(item), BenchGateSpec.records(unit(item)))).to be_nil }
    end

    it "refuses bench results of another unit, Ruby, engine, revision, round count or CPU set" do
      server = unit("server")
      { "label" => "pass2-3.4.12-host-connect-1k-c8", "rubies" => %w[4.0.9], "engine" => "owned",
        "groups" => %w[host-connect-1k-c1], "rounds" => 2 }.each do |name, value|
        records = changed(server, "run_environment") { |record| record["settings"][name] = value }
        expect(problem(server, records)).to start_with("#{name} is #{value.inspect}, not ")
      end
      records = changed(server, "run_environment") { |record| record["revision"] = "b" * 40 }
      expect(problem(server, records)).to start_with("revision is ")
      records = changed(server, "run_environment") { |record| record["dirty"] = true }
      expect(problem(server, records)).to eq("dirty is true, not false")
      expect(problem(server, changed(server, "run") { |run| run["engine"] = "owned" }))
        .to start_with("the engine in use is ")
      expect(problem(server, BenchGateSpec.records(server), cpus: { "server" => "2-3" }))
        .to eq('pinning is {"server" => "unpinned"}, not {"server" => "2-3"}')
    end

    it "refuses bench results that stopped early, failed or lack a figure" do
      server = unit("server")
      complete = BenchGateSpec.records(server)
      expect(problem(server, complete[..-2])).to start_with("the last record is ")
      expect(problem(server, changed(server, "supervisor") { |record| record["status"] = "aborted" }))
        .to start_with("the last record is ")
      failed = changed(server, "run") { |run| run["status"] = "failed" }
      expect(problem(server, failed)).to end_with("has 0 rounds of calls/s, not 3")
      unmeasured = changed(server, "side") { |side| side.delete("cpu") }
      expect(problem(server, unmeasured)).to include("0 rounds of CPU s per 1,000 calls")
      path = File.join(dir, "cut")
      File.write(path, "{}\n{")
      expect(described_class.new(server, path, source: BenchGateSpec::SOURCE).problem).to start_with("unreadable")
    end

    it "refuses a soak that failed, stopped early or lacks an RSS sample" do
      soak = unit("soak")
      events = BenchGateSpec.records(soak)
      expect(problem(soak, events[..-2])).to eq("the soak failed or is incomplete")
      expect(problem(soak, events.reject { |event| event["type"] == "complete" && event["lane"] == "rack" }))
        .to eq("the soak failed or is incomplete")
      sample = events.find { |event| event["type"] == "sample" && event.values_at("lane", "role") == %w[async server] }
      sample["memory"]["rss_kb"] = nil
      expect(problem(soak, events)).to eq("a async server sample has no RSS")
    end

    it "refuses probe results that are incomplete or could not be measured, but not a failed probe" do
      hardening = unit("hardening")
      expect(problem(hardening, changed(hardening, "probe") { |probe| probe["verdict"] = "fail" })).to be_nil
      expect(problem(hardening, changed(hardening, "probe") { |probe| probe["verdict"] = "error" }))
        .to end_with("was not measured")
      records = BenchGateSpec.records(hardening)
      records.delete_at(1)
      expect(problem(hardening, records)).to match(/measured \d+ probes, not each of the \d+ once/)
      expect(problem(hardening, changed(hardening, "supervisor") { |record| record["status"] = "interrupted" }))
        .to start_with("the last record is ")
    end
  end

  describe Bench::Gate::Runner do
    let(:behavior) { File.join(dir, "behavior").tap { |path| FileUtils.mkdir_p(path) } }
    let(:selected) { plan(rubies: [RUBY_VERSION], items: %w[server], groups: ["host-connect-16b-c?"]) }
    let(:ids) { [1, 8].product([1, 2]).map { |c, pass| "pass#{pass}-#{RUBY_VERSION}-host-connect-16b-c#{c}" } }
    let(:blocks) { [1, 8].map { |c| "#{RUBY_VERSION}-host-connect-16b-c#{c}" } }

    def stub(name) = File.join(BenchGateSpec::ROOT, "bench/stubs", name)
    def started = File.readlines(File.join(behavior, "started"), chomp: true)
    def forget = File.delete(File.join(behavior, "started"))
    def behave(name) = File.write(File.join(behavior, name), "")
    def stop_behaving(name) = File.delete(File.join(behavior, name))

    def attempts(block) = JSON.parse(File.read(File.join(gate, "gate.json"))).dig("attempts", block)
    def states(block) = attempts(block).to_a.map { |one| one["units"].values.map { |unit| unit["status"] } }
    def files(block, number, unit) = Dir.children(File.join(gate, "attempts", block, number.to_s, unit))

    def run_gate(source: BenchGateSpec::SOURCE, now: -> { source }, problem: ->(*) {})
      with_store(selected, source: source) do |store|
        yield store if block_given?
        command = ->(unit, out) { [[RbConfig.ruby, stub("gate_tool.rb"), out, behavior, unit.id], {}] }
        described_class.new(store, command: command, problem: problem, source: now, log: nil).run
      end
    end

    # Signals a gate process once the tool of the unit that holds runs. Returns
    # the gate's exit status, nil if it does not exit, and whether the tool is
    # still alive by then.
    def interrupt(signal)
      gate_run = Process.detach(Process.spawn(BenchGateSpec::ENV_CLEAN, RbConfig.ruby, stub("gate.rb"), gate, behavior,
                                              chdir: BenchGateSpec::ROOT, out: File::NULL))
      holding = File.join(behavior, "holding")
      expect(BenchGateSpec.poll(20) { File.exist?(holding) }).to be_truthy, "the unit to hold never started"
      tool = Integer(File.read(holding))
      Process.kill(signal, gate_run.pid)
      gate_run.join(20)
      [gate_run.alive? ? nil : gate_run.value, BenchGateSpec.alive?(tool)]
    ensure
      [tool, gate_run&.pid].compact.each { |pid| Process.kill("KILL", pid) if BenchGateSpec.alive?(pid) }
      gate_run&.join
    end

    it "ends a block's attempt at a failed pass, goes on, and then measures all of its passes again" do
      behave("fail-#{ids[1]}")
      expect(run_gate).to be(false)
      expect(started).to eq(ids)
      expect(blocks.map { |block| states(block) }).to eq([[%w[passed failed]], [%w[passed passed]]])
      expect(attempts(blocks[0])[0].dig("units", ids[1]))
        .to include("problem" => "exit 1", "load_start" => [Float] * 3, "load_end" => [Float] * 3,
                    "started_at" => /\A\d{4}-.+Z\z/, "ended_at" => /\A\d{4}-.+Z\z/)

      stop_behaving("fail-#{ids[1]}")
      forget
      expect(run_gate).to be(true)
      expect(started).to eq(ids.first(2))
      expect(states(blocks[0])).to eq([%w[passed failed], %w[passed passed]])
      expect(files(blocks[0], 1, ids[1])).to eq(["results.jsonl"])
    end

    it "does not measure a block's other passes once one failed" do
      behave("fail-#{ids[0]}")
      run_gate
      expect(started).to eq(ids.values_at(0, 2, 3))
    end

    %w[INT TERM].each do |signal|
      it "stops the running tool on SIG#{signal}, and resumes with a new attempt beside the partial one" do
        behave("hold-#{ids[1]}")
        status, tool_alive = interrupt(signal)
        expect(tool_alive).to be(false)
        expect(status.exitstatus).to eq(130)
        expect(blocks.map { |block| states(block) }).to eq([[%w[passed interrupted]], []])

        stop_behaving("hold-#{ids[1]}")
        forget
        expect(run_gate(source: { "revision" => "stub", "dirty" => false, "files" => {} })).to be(true)
        expect(started).to eq(ids)
        expect(files(blocks[0], 1, ids[1])).to contain_exactly("partial", "results.jsonl")
        expect(files(blocks[0], 2, ids[1])).to eq(["results.jsonl"])
      end
    end

    it "never takes a block as complete whose gate run was killed, or whose results are gone or changed" do
      kills = { "killed" => ->(store, attempt, unit) { store.update(attempt, unit, status: "running") },
                "gone" => ->(store, attempt, unit) { FileUtils.rm_rf(store.results(attempt, unit)) },
                "changed" => ->(store, attempt, unit) { File.write(store.evidence(attempt, unit), "{}\n{}\n") } }
      run_gate
      kills.each do |name, kill|
        forget
        complete = run_gate do |store|
          block = store.plan.blocks[1]
          kill.call(store, store.current(block), block.units[0])
        end
        expect([complete, started]).to eq([true, ids.last(2)]), name
      end
      expect(attempts(blocks[1]).map { |one| one["cause"] }.compact.uniq).to eq(["its results are missing or changed"])
    end

    it "fails a unit whose results do not pass the evidence check" do
      expect(run_gate(problem: nil)).to be(false)
      expect(attempts(blocks[0])[0].dig("units", ids[0]))
        .to include("status" => "failed", "problem" => 'the first record is nil, not "run_environment"')
    end

    it "fails the unit during which the source changed, and measures nothing more on it" do
      sources = [BenchGateSpec::SOURCE] * 2
      changed = BenchGateSpec::SOURCE.merge("files" => { "Gemfile.lock" => "2" })
      expect { run_gate(now: -> { sources.shift || changed }) }
        .to raise_error(ArgumentError, /another source \(Gemfile.lock\); start a new directory/)
      expect(started).to eq(ids.first(2))
      expect(attempts(blocks[0])[0].dig("units", ids[1], "problem"))
        .to eq("the source changed while it ran (Gemfile.lock)")
    end

    it "refuses other settings, another or a dirty source, and a second run at once" do
      with_store(selected) do |store|
        expect { run_gate }.to raise_error(ArgumentError, /another gate run/)
        store.settle(extend: [], repeat: [])
      end
      before = File.read(File.join(gate, "gate.json"))
      expect { with_store(plan(rubies: [RUBY_VERSION], items: %w[server], groups: ["host-connect-16b-c?"], rounds: 2)) }
        .to raise_error(ArgumentError, /started with other settings \(rounds\)/)
      { { "revision" => "b" * 40 } => /revision aaaaaaaaaaaa, now bbbbbbbbbbbb/, { "dirty" => true } => /local changes/,
        { "files" => { "Gemfile.lock" => "2" } } => /another source \(Gemfile.lock\)/ }.each do |change, message|
        source = BenchGateSpec::SOURCE.merge(change)
        expect { with_store(selected, source: source) }.to raise_error(ArgumentError, message)
      end
      expect(File.read(File.join(gate, "gate.json"))).to eq(before)
      expect(File.exist?(File.join(behavior, "started"))).to be(false)
    end

    it "refuses a directory with other files, and one that git would count as a change of the repository" do
      FileUtils.mkdir_p(gate)
      File.write(File.join(gate, "notes"), "")
      expect { with_store(selected) }.to raise_error(ArgumentError, /holds something else/)
      expect { Bench::Gate::Store.open(File.join(BenchGateSpec::ROOT, "bench/gate"), selected.settings) }
        .to raise_error(ArgumentError, /not ignored/)
    end
  end

  describe Bench::Gate::Report do
    let(:groups) { %w[host-connect-1k-c8] }
    let(:cell) { "3.4.12/host-connect-1k-c8" }

    def store = Bench::Gate::Store.load(gate)
    def report = described_class.new(store)

    # Measures the plan and renders the report. The block gives a unit's
    # records, or nil for a unit that did not run.
    def render(plan, &)
      with_store(plan) { |store| BenchGateSpec.measure(store, &) }
      report.render
    end

    def compared(**settings) = plan(engines: BenchGateSpec::COMPARISON, rubies: %w[3.4.12], **settings)

    # One server group, with each pass's figures per entry, or nil for a pass
    # that did not run.
    def server(*passes)
      render(compared(items: %w[server], groups: groups)) do |unit|
        figures = passes.fetch(unit.pass - 1)
        figures && BenchGateSpec.bench_records(unit, figures)
      end
    end

    # The same with the calls/s of one variant.
    def calls(*passes) = server(*passes.map { |calls| { "async-host" => figures(calls, 0.2) } })

    # Applies the measurement rules, then measures what they ask for.
    def settle(*passes)
      Bench::Gate::Store.open(gate, store.plan.settings, source: BenchGateSpec::SOURCE) do |store|
        now = described_class.new(store)
        store.settle(extend: now.extendable, repeat: now.repeatable)
        BenchGateSpec.measure(store) do |unit|
          BenchGateSpec.bench_records(unit, { "async-host" => figures(passes.fetch(unit.pass - 1), 0.2) })
        end
      end
      report.render
    end

    def figures(calls, cpu) = { calls: calls, cpu: cpu }

    def row(report, entry, metric) = report.lines.find { |line| line.include?("| #{entry} | #{metric}") }.to_s.chomp

    it "compares the medians of both engines' passes for each variant and TLS mode alone" do
      report = server({}, { "async-host" => figures(890, 0.228), "falcon-h2+tls" => figures(1100, 0.15) },
                      { "async-host" => figures(930, 0.228), "falcon-h2+tls" => figures(1100, 0.15) },
                      { "async-host" => figures(1010, 0.2) })
      expect(row(report, "async-host", "calls/s"))
        .to eq("| host-connect-1k-c8 | async-host | calls/s | 1000 | 890 | 930 | 1010 | 4.5% | 90.5% | fail |")
      expect(row(report, "async-host", "CPU"))
        .to end_with("| 0.2000 | 0.2280 | 0.2280 | 0.2000 | 0.0% | 114.0% | fail |")
      expect(row(report, "falcon-h2+tls", "calls/s")).to end_with("| 110.0% | pass |")
      expect(row(report, "falcon-h2", "calls/s")).to end_with("| 100.0% | pass |")
      expect(report).to include("| server | 4 | 3 | 1 | 0 | 0 | 0 |",
                                "Load average (1 min) at the units' starts and ends: 1 to 4", "Units measured: 4 of 4")
      expect(report).not_to include("Groups to measure further")
    end

    it "fails a variant on its CPU per call alone" do
      owned = { "async-host" => figures(1000, 0.22) }
      report = server({}, owned, owned, {})
      expect(row(report, "async-host", "calls/s")).to end_with("| 100.0% | fail |")
      expect(row(report, "async-host", "CPU")).to end_with("| 110.0% | fail |")
    end

    it "measures nothing of a block that stopped early, and shows why" do
      report = server({}, {}, nil, {})
      expect(row(report, "async-host", "calls/s")).to end_with("| not measured | - | - | not measured |")
      expect(report).to include("| 3.4.12-host-connect-1k-c8 | interrupted before pass3-3.4.12-host-connect-1k-c8 |",
                                "| server | 4 | 0 | 0 | 0 | 0 | 4 |", "Units measured: 0 of 4")
    end

    it "does not count results that its own check refuses, whatever gate.json says" do
      report = render(compared(items: %w[server], groups: groups)) do |unit|
        BenchGateSpec.bench_records(unit).tap do |records|
          records.each { |record| record["engine"] &&= "upstream" if record["type"] == "run" }
        end
      end
      expect(row(report, "async-host", "calls/s")).to include("| 1000 | not measured | not measured | 1000 |")
      expect(report).to include("pass2-3.4.12-host-connect-1k-c8: the engine in use is")
    end

    it "shows a baseline's medians and drift without a verdict" do
      growths = { "async-idle" => [80_000, 82_000], "async-streams" => [9_000, 10_000] }
      report = render(plan(rubies: %w[3.4.12], items: %w[memory], groups: %w[fleet-*-n100])) do |unit|
        records = BenchGateSpec.bench_records(unit, growths.transform_values { |one| { growth: one[unit.pass - 1] } })
        outlier = records.find { |record| record["type"] == "side" && record["round"] == 2 }
        outlier["samples"] = [{ "rss_kb" => 900_000 }]
        records
      end
      expect(row(report, "async-idle", "RSS growth")).to end_with("| 80000 | 82000 | 2.5% | baseline |")
      expect(row(report, "async-streams", "RSS growth")).to end_with("| 9000 | 10000 | 11.1% | needs more rounds |")
      expect(report).to include("is an upstream baseline", "| memory | 2 | 1 | 1 | 0 | 0 |")
    end

    it "is gate evidence only with three rounds and separate CPU sets for client and server" do
      separate = { "client" => "0-1", "server" => "2,3" }
      { [3, separate] => [], [2, separate] => ["exactly 3 rounds"], [5, separate] => ["exactly 3 rounds"],
        [3, {}] => ["separate CPU sets"], [3, { "driver" => "4" }] => ["separate CPU sets"],
        [3, { "client" => "0-2", "server" => "2-3" }] => ["separate CPU sets"] }.each do |(rounds, cpus), expected|
        with_store(compared(items: %w[server], groups: groups, rounds: rounds, cpus: cpus)) { nil }
        notes = report.render.lines.grep(/Not gate evidence/)
        expect(notes.size).to eq(expected.size), [rounds, cpus].inspect
        expect(notes.join).to include(expected.first) if expected.any?
        FileUtils.rm_rf(gate)
      end
    end

    it "judges memory growth and the soak's RSS by the memory limit" do
      report = render(compared(items: %w[memory soak], groups: %w[push-idle-n100])) do |unit|
        grown = unit.engine == "owned"
        next BenchGateSpec.soak_events(unit, grown ? 109_000 : 100_000, grown ? 89_000 : 80_000) if unit.item == "soak"

        BenchGateSpec.bench_records(unit, { "async-host" => { growth: grown ? 10_500 : 10_000 },
                                            "falcon-h2" => { growth: grown ? 11_500 : 10_000 } })
      end
      expect(row(report, "async-host", "RSS growth")).to end_with("| 105.0% | pass |")
      expect(row(report, "falcon-h2", "RSS growth")).to end_with("| 115.0% | fail |")
      expect(row(report, "server", "peak RSS")).to end_with("| 109.0% | fail |")
      expect(row(report, "server", "RSS after GC")).to end_with("| 111.2% | fail |")
    end

    it "asks for more rounds when an engine's passes drift by over 5% or a ratio is within its margin, ends included" do
      { [1000, 1000, 1000, 1000] => false, [1000, 1100, 1100, 1050] => false, [1000, 1100, 1100, 1051] => true,
        [1000, 1100, 1156, 1000] => true, [1000, 981, 981, 1000] => false, [1000, 980, 980, 1000] => true,
        [1000, 950, 950, 1000] => true, [1000, 920, 920, 1000] => true, [1000, 919, 919, 1000] => false }
        .each do |passes, close|
        rendered = calls(*passes)
        expect(report.extendable).to eq(close ? [cell] : []), passes.inspect
        expect(row(rendered, "async-host", "calls/s").end_with?("| needs more rounds |")).to be(close), passes.inspect
        FileUtils.rm_rf(gate)
      end
    end

    it "takes both ends of the CPU and memory margins as close to the limit" do
      metrics = Bench::Gate::Verdict
      close = lambda do |metric, value|
        metrics.judge(metric, [1000, value, value, 1000], BenchGateSpec::COMPARISON).close?
      end
      expect([1019, 1020, 1050, 1080, 1081].map { |value| close.call(metrics::CPU, value) })
        .to eq([false, true, true, true, false])
      expect([1059, 1060, 1100, 1140, 1141].map { |value| close.call(metrics::RSS_GROWTH, value) })
        .to eq([false, true, true, true, false])
    end

    it "gives no verdict to any cell of a group that needs more rounds" do
      report = calls(1000, 940, 940, 1000)
      expect(report).to include("| server | 4 | 0 | 0 | 4 | 0 | 0 |")
    end

    it "adds the rounds to every pass, judges all of them together and never adds more" do
      calls(1000, 940, 940, 1000)
      rendered = settle(2000, 1000, 1000, 2000)
      added = store.plan.units.select(&:added)
      expect(added.map(&:id)).to eq((1..4).map { |pass| "pass#{pass}-#{cell.tr('/', '-')}-added" })
      expect(added.map(&:rounds)).to eq([2] * 4)
      # Medians of 1000, 1000, 1000, 2000, 2000 and of 940, 940, 940, 1000, 1000.
      expect(row(rendered, "async-host", "calls/s")).to end_with("| 1000 | 940 | 940 | 1000 | 0.0% | 94.0% | fail |")
      expect(report.extendable).to eq([])
      expect(rendered).to include("rounds 3, groups extended to 5: 1")
      expect(rendered).not_to include("Groups to measure further")
    end

    it "measures a group that stays inconclusive again with all of its rounds, and never one that failed" do
      command = "run #{gate} --engines upstream,owned,owned,upstream --ruby 3.4.12 --rounds 3 --items server " \
                "--groups host-connect-1k-c8 --settle\n"
      expect(calls(1000, 1000, 1000, 1100)).to include(command, "2 more rounds: #{cell}.")
      rendered = settle(1000, 1000, 1000, 1100)
      expect(row(rendered, "async-host", "calls/s")).to end_with("| inconclusive |")
      expect(rendered).to include(command, "from the start: #{cell}.")

      rendered = settle(1000, 900, 900, 1000)
      expect(row(rendered, "async-host", "calls/s")).to end_with("| 90.0% | fail |")
      blocks = ["3.4.12-host-connect-1k-c8", "3.4.12-host-connect-1k-c8-added"]
      expect(rendered).to include(*blocks.map { |block| "| #{block} | 1 | inconclusive | - |" },
                                  "blocks with earlier attempts: 2")

      settle(1000, 1000, 1000, 1000)
      expect(store.plan.blocks.map { |block| store.attempts(block).size }).to eq([2, 2])
    end

    it "reruns a probe matrix only by name and with a cause, and shows what failed before" do
      probe = %w[ping-flood async default]
      selected = plan(rubies: %w[3.4.12], items: %w[server hardening], groups: groups)
      render(selected) do |unit|
        next BenchGateSpec.records(unit) if unit.group

        BenchGateSpec.probe_records(unit, { probe => { "result" => "fail", "observed" => "4000 frames" } })
      end
      rendered = with_store(selected) do |store|
        expect { store.rerun_probes(["3.4.12-host-connect-1k-c8"], "a backup ran") }
          .to raise_error(ArgumentError, /no complete probe run/)
        store.rerun_probes(["pass1-3.4.12-hardening"], "the VM paused")
        BenchGateSpec.measure(store) { |unit| BenchGateSpec.records(unit) }
        described_class.new(store).render
      end
      expect(rendered).to include("| pass1-3.4.12-hardening | 1 | the VM paused | ping-flood async default (fail) |",
                                  "| ping-flood | async | default | pass |")
    end

    it "lists the probes' verdicts and the conditions that differ between the engines, without judging them" do
      report = render(compared(items: %w[hardening])) do |unit|
        flood = unit.engine == "owned" ? {} : { "observed" => "4000 frames", "result" => "fail" }
        BenchGateSpec.probe_records(unit, { %w[ping-flood async default] => flood })
      end
      expect(report).to include(
        "| ping-flood | async | default | fail | pass |",
        "| ping-flood | async | default | control queue | 1024 frames | fail (4000 frames) | pass (900 frames) |",
        "| rapid-reset | async | default | pass | pass |"
      )
      expect(report).not_to include("| rapid-reset | async | default | control queue |")
    end
  end
end
