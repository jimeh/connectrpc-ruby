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
module BenchGateSpec # rubocop:disable Metrics/ModuleLength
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
    runs = unit.group.entries.product((1..unit.count).to_a).flat_map do |entry, round|
      key = common.merge("entry" => entry.id, "round" => round, "kind" => entry.kind.to_s, "engine" => unit.engine)
      run_records(key, **STEADY, **figures.fetch(entry.id, {}))
    end
    group = { "type" => "group", "kind" => unit.group.kind.to_s, "status" => "passed", "rounds" => unit.count }
    run_around(unit, "passed", [*runs, common.merge(group)], groups: [unit.group.id], rounds: unit.count)
  end

  def run_records(key, calls:, cpu:, growth:)
    measured = { "cpu" => { "per_1000_calls_s" => cpu }, "quiescent_rss_kb" => 1_000,
                 "samples" => [{ "rss_kb" => 1_000 + growth }] }
    client = { "completed" => calls * 10 }
    sides = { "client" => client.merge(measured), "server" => {} }
    sides = { "server" => measured, "client" => client } if key["kind"] == "host"
    environments = [process(key["ruby"], key["engine"]), { "go" => "go1.27.3" }]
    [key.merge("type" => "run", "status" => "passed",
               "schedule" => { "window_start" => 0, "window_end" => 10 * SECOND }),
     *sides.map { |role, side| key.merge("type" => "side", "role" => role, **side) },
     *sides.keys.zip(environments).map do |role, environment|
       key.merge("type" => "process_environment", "role" => role, "environment" => environment)
     end]
  end

  def process(ruby, engine)
    { "ruby" => "ruby #{ruby} (2026-10-23) +PRISM", "h2_engine" => { "client" => engine, "server" => engine } }
  end

  # The committed soak as if the unit had measured it, with memory figures of
  # the engine's sides that include what it did not record yet. figures: by
  # lane, kB of RSS under load and after the last GC, and then also of glibc's
  # large blocks and of live slots. Under load those two are always the same.
  SOAK_FIGURES = { peak: 100_000, post: 80_000, large: 50_000, slots: 10_000 }.freeze

  def soak_events(unit, figures = {})
    events = File.readlines(SOAK).map { |line| JSON.parse(line) }
    events.first.merge!(SOURCE.slice("revision", "dirty"))
    events.first["settings"].merge!("ruby" => unit.ruby, "engine" => unit.engine)
    events.each do |event|
      next unless Bench::Gate::Evidence::SOAK_SIDES.include?(event.values_at("lane", "role"))

      event["environment"] = process(unit.ruby, unit.engine) if event["type"] == "prepared"
      next unless event["memory"]

      side = SOAK_FIGURES.merge(figures.fetch(event["lane"], {}))
      side = side.merge(post: side[:peak], large: 60_000, slots: 20_000) unless event["type"] == "finish"
      event["memory"].merge!("rss_kb" => side[:post], "heap_live_slots" => 9_000,
                             "live_slot_bytes" => side[:slots] * 1024)
      event["memory"]["mallinfo2"].merge!("uordblks" => 50_000 * 1024, "hblkhd" => side[:large] * 1024)
    end
  end

  # The whole probe matrix, passed but for the probes that differ: their keys
  # with the result and observation of their one condition, and the siblings'
  # windows of their server process.
  CONDITION = { "condition" => "control queue", "limit" => "1024 frames", "observed" => "900 frames",
                "result" => "pass" }.freeze

  def probe_records(unit, differing = {})
    probes = Bench::Hardening::Matrix.runs.map do |run|
      key = [run.probe.id, run.host, run.configuration.id]
      one = differing.fetch(key, {})
      condition = CONDITION.merge(one.except("windows"))
      processes = [{ "role" => "server", "sibling" => { "windows" => one["windows"] } }]
      { "type" => "probe", "ruby" => unit.ruby, "probe" => key[0], "host" => key[1], "configuration" => key[2],
        "environment" => process(unit.ruby, unit.engine),
        "h2_engine" => { "11" => { "client" => unit.engine, "server" => unit.engine }, "12" => nil },
        "verdict" => condition["result"], "conditions" => [condition], "report" => { "processes" => processes } }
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
        store.seal(attempt, unit)
        store.update(attempt, unit, status: "passed", load_start: [unit.pass, 0, 0], load_end: [2.5, 0, 0])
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
  # The committed soak's, which the synthetic ones are made of.
  let(:schedule) { { "duration" => 300, "roll_every" => 60, "seed" => 342 } }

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
        .to contain_exactly([false, [1, 2]], [false, [1, 1, 1, 2, 2, 2]], [true, [1]])
      expect(units.filter_map(&:rounds).uniq).to eq([1..3, 1..1, 2..2, 3..3])
      expect(plan.omissions).to be_empty
      expect(plan.blocks.flat_map(&:units)).to eq(units)
      expect(plan.blocks.map { |block| [block.units.map(&:cell).uniq.size, block.units.size] }.tally)
        .to eq([1, 2] => 72, [1, 6] => 2, [1, 1] => 2)

      one = units.select { |unit| unit.pass == 1 && unit.ruby == "3.4.12" }
      expect(one.map(&:item).tally).to eq("server" => 12, "client" => 12, "memory" => 12, "soak" => 3, "hardening" => 1)
      entries = one.filter_map(&:group).flat_map(&:entries)
      expect(entries.map(&:id).uniq).to contain_exactly(
        "async-host", "async-host+tls", "falcon-h2", "falcon-h2+tls", "threaded", "threaded+tls", "per-call",
        "per-call+tls", "async-idle", "async-streams"
      )
      expect(one.filter_map(&:group).select(&:yjit)).to be_empty
      expect(one.filter_map(&:group).map(&:loop).uniq).to contain_exactly(:closed, :fleet)
    end

    it "compares twelve groups of each role, and measures the rest of the matrix only with --full" do
      trimmed = %w[host- host-fresh- warm- fresh-].to_h do |prefix|
        ids = %w[server client].flat_map { |item| plan.groups(item) }.map(&:id)
        [prefix, ids.filter_map { |id| id[/\A#{prefix}(?=connect|grpc)(.*)/, 1] }.sort]
      end
      warm = %w[connect grpc].product(%w[16b-c1 1k-c1 1k-c64 1m-c8 64k-c8]).map { |pair| pair.join("-") }
      fresh = %w[connect-1k-c1 grpc-1k-c1]
      expect(trimmed).to eq("host-" => warm, "host-fresh-" => fresh, "warm-" => warm, "fresh-" => fresh)

      full = plan(full: true)
      expect(%w[server client memory].map { |item| full.groups(item).size }).to eq([26, 26, 12])
      expect(full.omissions).to be_empty
      expect(full.run_command("gate")).to end_with(" --full")
      expect { plan(groups: %w[host-*-c8 warm-grpc-16b-c8]) }
        .to raise_error(ArgumentError, /matches "warm-grpc-16b-c8"; --full adds the groups that the gate leaves out/)
      expect(plan(full: true, items: %w[server], rubies: Bench::Matrix::RUBIES, groups: %w[*-1k-c8 *-1k-c1]).omissions)
        .to eq(["item client", "item memory", "item soak", "item hardening", "8 of 12 server groups"])
    end

    it "puts a comparison's passes in counterbalanced order and accepts no other" do
      compared = plan(engines: BenchGateSpec::COMPARISON, rubies: %w[3.4.12], items: %w[soak hardening], rounds: 1)
      expect(compared.units.map(&:id)).to eq([*(1..4).map { |pass| "pass#{pass}-3.4.12-soak-round1" },
                                              "pass1-3.4.12-hardening", "pass2-3.4.12-hardening"])
      expect(compared.units.map(&:engine)).to eq([*BenchGateSpec::COMPARISON, "upstream", "owned"])
      expect { plan(engines: %w[upstream owned]) }.to raise_error(ArgumentError, /choose engines/)
    end

    it "runs each unit through its existing tool, with the results in the gate directory" do
      selected = plan(rubies: [RUBY_VERSION], items: %w[server soak hardening], groups: %w[host-grpc-16b-c1],
                      cpus: { "client" => "0,1", "server" => "2-3" }, rounds: 2)
      commands = selected.units.select { |unit| unit.pass == 1 && unit.rounds&.first != 2 }
                         .map { |unit| selected.command(unit, "/out").first.drop(1).join(" ") }
      expect(selected.run_command("vendor/bench/gate")).to eq(
        "mise run bench:gate -- run vendor/bench/gate --engines upstream,upstream --ruby #{RUBY_VERSION} " \
        "--cpus 'client=0;1,server=2-3' --rounds 2 --items server,soak,hardening --groups host-grpc-16b-c1"
      )
      expect(commands).to eq(
        ["scripts/bench.rb --engine upstream --ruby #{RUBY_VERSION} --out /out " \
         "--label pass1-#{RUBY_VERSION}-host-grpc-16b-c1 --cpus client=0;1,server=2-3 --rounds 2 " \
         "--variant async-host,falcon-h2 --no-references host-grpc-16b-c1",
         "scripts/load_soak.rb --engine upstream --duration 20 --roll-every 6 --seed 342 --out /out",
         "scripts/hardening.rb --engine upstream --ruby #{RUBY_VERSION} --out /out " \
         "--label pass1-#{RUBY_VERSION}-hardening --cpus server=2-3,driver=0;1"]
      )
    end
  end

  describe Bench::Gate::Evidence do
    let(:selected) { plan(rubies: %w[3.4.12], items: %w[server soak hardening], groups: %w[host-connect-1k-c1]) }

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

    before { stub_const("Bench::Gate::Plan::SOAK", schedule) }

    it "accepts a finished run of each tool with all of its figures" do
      %w[server soak hardening].each { |item| expect(problem(unit(item), BenchGateSpec.records(unit(item)))).to be_nil }
    end

    it "refuses bench results of another unit, Ruby, engine, revision, round count or CPU set" do
      server = unit("server")
      { "label" => "pass2-3.4.12-host-connect-1k-c1", "rubies" => %w[4.0.9], "engine" => "owned",
        "groups" => %w[host-connect-1k-c64], "rounds" => 2 }.each do |name, value|
        records = changed(server, "run_environment") { |record| record["settings"][name] = value }
        expect(problem(server, records)).to start_with("#{name} is #{value.inspect}, not ")
      end
      records = changed(server, "run_environment") { |record| record["revision"] = "b" * 40 }
      expect(problem(server, records)).to start_with("revision is ")
      records = changed(server, "run_environment") { |record| record["dirty"] = true }
      expect(problem(server, records)).to eq("dirty is true, not false")
      expect(problem(server, BenchGateSpec.records(server), cpus: { "server" => "2-3" }))
        .to eq('pinning is {"server" => "unpinned"}, not {"server" => "2-3"}')
    end

    it "refuses bench rounds that another Ruby or engine ran, or that are not each there once" do
      server = unit("server")
      entry = server.group.entries.first.id
      process = lambda do |change|
        problem(server, changed(server, "process_environment") { |record| change.call(record) })
      end
      expect(process.call(->(record) { record["environment"] = BenchGateSpec.process("4.0.9", "upstream") }))
        .to eq("the Ruby of #{entry} round 1 is \"4.0.9\", not \"3.4.12\"")
      expect(process.call(->(record) { record["environment"] = BenchGateSpec.process("3.4.12", "owned") }))
        .to eq("the engine of #{entry} round 1 is \"owned\", not \"upstream\"")
      expect(process.call(->(record) { record["round"] = 2 }))
        .to start_with("the rounds with a process_environment is ")
    end

    it "refuses bench results that hold another Ruby's rounds too, or one round twice" do
      server = unit("server")
      rows = lambda do |change|
        records = BenchGateSpec.records(server)
        extra = records.select { |record| %w[run side process_environment].include?(record["type"]) }
        records.insert(-2, *extra.map { |record| record.merge(change) })
      end
      expect(problem(server, rows.call({ "ruby" => "4.0.9" }))).to start_with("the rounds with a run is ")
      expect(problem(server, rows.call({}))).to start_with("the rounds with a run is ")
      [%w[server client], %w[client server]].each do |kept, doubled|
        records = BenchGateSpec.records(server)
        row = records.find { |record| record["type"] == "side" && record["role"] == doubled }
        records.insert(1, row.merge("round" => 2, "completed" => 90_000))
        expect(problem(server, records)).to start_with("the rounds with a side is "), "with one #{kept} row a round"
      end
      twice = changed(server, "side") { |side| side["round"] = 2 }
      expect(problem(server, twice)).to start_with("the rounds with a side is ")
      expect(problem(server, changed(server, "run") { |run| run["engine"] = "owned" }))
        .to start_with("the engine of a run is ")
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

    it "refuses a soak without a server's memory figures after its last GC" do
      soak = unit("soak")
      { "mallinfo2" => "uordblks, hblkhd", "live_slot_bytes" => "live_slot_bytes" }.each do |key, missing|
        events = BenchGateSpec.records(soak)
        events.find { |one| one.values_at("type", "lane", "role") == %w[finish falcon server] }["memory"][key] = nil
        expect(problem(soak, events)).to eq("the falcon server has no #{missing} after its last GC")
      end
    end

    it "refuses a soak that failed, stopped early or lacks an RSS sample" do
      soak = unit("soak")
      events = BenchGateSpec.records(soak)
      expect(problem(soak, events[..-2])).to eq("the soak failed or is incomplete")
      expect(problem(soak, events.reject { |event| event["type"] == "complete" && event["lane"] == "rack" }))
        .to eq("the soak failed or is incomplete")
      sample = events.find { |event| event["type"] == "sample" && event.values_at("lane", "role") == %w[async server] }
      sample["memory"]["rss_kb"] = nil
      expect(problem(soak, events)).to eq("a sample of the async server has no RSS")
      other = BenchGateSpec.records(soak).each do |event|
        event["environment"] = BenchGateSpec.process("4.0.9", "upstream") if event.dig("environment", "h2_engine")
      end
      expect(problem(soak, other)).to eq('the Ruby of transport client is "4.0.9", not "3.4.12"')
      stub_const("Bench::Gate::Plan::SOAK", schedule.merge("duration" => 20))
      expect(problem(soak, BenchGateSpec.records(soak))).to eq("duration is 300, not 20")
    end

    it "refuses probe results that are incomplete or could not be measured, but not a failed probe" do
      hardening = unit("hardening")
      expect(problem(hardening, changed(hardening, "probe") { |probe| probe["verdict"] = "fail" })).to be_nil
      expect(problem(hardening, changed(hardening, "probe") { |probe| probe["verdict"] = "error" }))
        .to end_with("was not measured")
      records = BenchGateSpec.records(hardening)
      records.delete_at(1)
      expect(problem(hardening, records)).to match(/measured \d+ probes, not each of the \d+ once/)
      expect(problem(hardening, changed(hardening, "probe") { |probe| probe["h2_engine"] = { "11" => nil } }))
        .to end_with('is [], not ["upstream"]')
      other = changed(hardening, "probe") { |probe| probe["environment"] = BenchGateSpec.process("4.0.9", "upstream") }
      expect(problem(hardening, other)).to end_with('is "4.0.9", not "3.4.12"')
      expect(problem(hardening, changed(hardening, "supervisor") { |record| record["status"] = "interrupted" }))
        .to start_with("the last record is ")
    end
  end

  describe Bench::Gate::Runner do
    let(:behavior) { File.join(dir, "behavior").tap { |path| FileUtils.mkdir_p(path) } }
    let(:selected) { plan(rubies: [RUBY_VERSION], items: %w[server], groups: %w[host-connect-*-c1]) }
    let(:ids) { %w[16b 1k].product([1, 2]).map { |size, pass| "pass#{pass}-#{RUBY_VERSION}-host-connect-#{size}-c1" } }
    let(:blocks) { %w[16b 1k].map { |size| "#{RUBY_VERSION}-host-connect-#{size}-c1" } }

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

    # Signals a gate process once the tool of the unit that holds runs and ready
    # returns true, and yields the tool's pid when the gate has exited. Returns the gate's exit
    # status, nil if it does not exit, and whether the tool is still alive.
    def interrupt(signal, ready: -> { true })
      gate_run = Process.detach(Process.spawn(BenchGateSpec::ENV_CLEAN, RbConfig.ruby, stub("gate.rb"), gate, behavior,
                                              chdir: BenchGateSpec::ROOT, out: File::NULL))
      holding = File.join(behavior, "holding")
      expect(BenchGateSpec.poll(20) { File.exist?(holding) }).to be_truthy, "the unit to hold never started"
      tool = Integer(File.read(holding))
      expect(BenchGateSpec.poll(20, &ready)).to be_truthy, "the gate did not get ready for the signal"
      Process.kill(signal, gate_run.pid)
      gate_run.join(20)
      yield tool if block_given?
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

    it "measures a block again whose gate run was killed" do
      run_gate
      forget
      complete = run_gate do |store|
        block = store.plan.blocks[1]
        store.update(store.current(block), block.units[0], status: "running")
      end
      expect([complete, started]).to eq([true, ids.last(2)])
    end

    it "needs the results that a tool wrote alone after its gate run was killed" do
      behave("wait-#{ids[0]}")
      interrupt("KILL") do |tool|
        behave("release")
        expect(BenchGateSpec.poll(20) { !BenchGateSpec.alive?(tool) }).to be(true)
      end
      source = { "revision" => "stub", "dirty" => false, "files" => {} }
      file = File.join(gate, "attempts", blocks[0], "1", ids[0], "results.jsonl")
      results = File.read(file)
      File.delete(file)
      expect { run_gate(source: source) }.to raise_error(ArgumentError, /#{ids[0]}.results.jsonl is missing or changed/)
      expect { Bench::Gate::Store.load(gate) }.to raise_error(ArgumentError, /create it empty/)

      File.write(file, results)
      expect(run_gate(source: source)).to be(true)
      expect(states(blocks[0])).to eq([%w[running], %w[passed passed]])
      File.write(file, "{\n")
      expect { Bench::Gate::Store.load(gate) }.to raise_error(ArgumentError, /missing or changed/)
    end

    it "needs the results that a tool had begun, also when they vanish before it ends" do
      behave("hold-#{ids[0]}")
      begun = -> { attempts(blocks[0]).to_a.dig(0, "units", ids[0], "results") }
      file = File.join(gate, "attempts", blocks[0], "1", ids[0], "results.jsonl")
      interrupt("INT", ready: -> { begun.call && File.delete(file) })
      expect(states(blocks[0])).to eq([%w[interrupted]])
      source = { "revision" => "stub", "dirty" => false, "files" => {} }
      expect { run_gate(source: source) }.to raise_error(ArgumentError, /#{ids[0]}.results.jsonl is missing or changed/)
      expect { Bench::Gate::Store.load(gate) }.to raise_error(ArgumentError, /missing or changed/)
    end

    it "refuses a report until a running tool has begun its results, and says that it may be too early" do
      with_store(selected) do |store|
        attempt = store.start(store.plan.blocks.first)
        unit = attempt.block.units.first
        store.update(attempt, unit, status: "running")
        expect { Bench::Gate::Store.load(gate) }.to raise_error(ArgumentError, /try again in a moment/)
        BenchGateSpec.write(store.evidence(attempt, unit), [])
        expect(Bench::Gate::Report.new(Bench::Gate::Store.load(gate)).render).to include("#{unit.id}: running")
      end
    end

    it "neither continues nor reports a gate whose results are gone or changed, also those of a failed unit" do
      behave("fail-#{ids[0]}")
      run_gate
      forget
      file = File.join(gate, "attempts", blocks[0], "1", ids[0], "results.jsonl")
      [-> { File.write(file, "{}\n{}\n") }, -> { File.delete(file) }].each do |damage|
        damage.call
        expect { run_gate }.to raise_error(ArgumentError, /#{ids[0]}.results.jsonl is missing or changed/)
        expect { Bench::Gate::Store.load(gate) }.to raise_error(ArgumentError, /start a new directory/)
      end
      expect(File.exist?(File.join(behavior, "started"))).to be(false)
    end

    it "fails a unit whose results do not pass the evidence check" do
      expect(run_gate(problem: nil)).to be(false)
      expect(attempts(blocks[0])[0].dig("units", ids[0]))
        .to include("status" => "failed", "problem" => 'the first record is nil, not "run_environment"')
    end

    it "fails the unit during which the source changed, and measures nothing more on it" do
      sources = [BenchGateSpec::SOURCE] * 3
      changed = BenchGateSpec::SOURCE.merge("files" => { "Gemfile.lock" => "2" })
      expect { run_gate(now: -> { sources.shift || changed }) }
        .to raise_error(ArgumentError, /another source \(Gemfile.lock\); start a new directory/)
      expect(started).to eq(ids.first(2))
      expect(attempts(blocks[0])[0].dig("units", ids[1], "problem"))
        .to eq("the source changed while it ran (Gemfile.lock)")
    end

    it "measures nothing on a source that changed between two passes" do
      sources = [BenchGateSpec::SOURCE] * 2
      changed = BenchGateSpec::SOURCE.merge("revision" => "b" * 40)
      expect { run_gate(now: -> { sources.shift || changed }) }.to raise_error(ArgumentError, /now bbbbbbbbbbbb/)
      expect(started).to eq(ids.first(1))
      expect(states(blocks[0])).to eq([%w[passed]])
    end

    it "refuses other settings, another machine, another or a dirty source, and a second run at once" do
      with_store(selected) do |store|
        expect { run_gate }.to raise_error(ArgumentError, /another gate run/)
        store.settle(extend: [], repeat: [])
      end
      before = File.read(File.join(gate, "gate.json"))
      allow(Bench::Environment).to receive(:run).and_return(Bench::Environment.run(machine: nil, settings: {})
                                                                              .merge("cpu_model" => "another"))
      expect { with_store(selected) }.to raise_error(ArgumentError, /another machine or kernel/)
      allow(Bench::Environment).to receive(:run).and_call_original
      expect { with_store(plan(rubies: [RUBY_VERSION], items: %w[server], groups: %w[host-connect-*-c1], rounds: 2)) }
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
    let(:groups) { %w[host-connect-1k-c1] }
    let(:cell) { "3.4.12/host-connect-1k-c1" }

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

    # Applies the measurement rules, then measures what they ask for, with each
    # pass's figures per entry or one variant's calls/s.
    def settle(*passes)
      Bench::Gate::Store.open(gate, store.plan.settings, source: BenchGateSpec::SOURCE) do |store|
        now = described_class.new(store)
        store.settle(extend: now.extendable, repeat: now.repeatable)
        BenchGateSpec.measure(store) do |unit|
          figures = passes.fetch(unit.pass - 1) or next
          figures = { "async-host" => figures(figures, 0.2) } unless figures.is_a?(Hash)
          BenchGateSpec.bench_records(unit, figures)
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
        .to eq("| host-connect-1k-c1 | async-host | calls/s | 1000 | 890 | 930 | 1010 | 4.5% | 90.5% | fail |")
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
      expect(report).to include("| 3.4.12-host-connect-1k-c1 | interrupted before pass3-3.4.12-host-connect-1k-c1 |",
                                "| server | 4 | 0 | 0 | 0 | 0 | 4 |", "Units measured: 0 of 4")
    end

    it "does not count results that its own check refuses, whatever gate.json says" do
      report = render(compared(items: %w[server], groups: groups)) do |unit|
        BenchGateSpec.bench_records(unit).each do |record|
          record["environment"]["h2_engine"] = { "server" => "upstream" } if record["type"] == "process_environment"
        end
      end
      expect(row(report, "async-host", "calls/s")).to include("| 1000 | not measured | not measured | 1000 |")
      expect(report).to include("pass2-3.4.12-host-connect-1k-c1: the engine of", "Units measured: 2 of 4")
    end

    it "says what a narrowed selection leaves out" do
      report = calls(1000, 1000, 1000, 1000)
      expect(report).to include("- Rubies: 3.4.12; items: server; groups: host-connect-1k-c1",
                                "**Not the whole gate: this run leaves out Ruby 4.0.9, item client, item memory, " \
                                "item soak, item hardening, 11 of 12 server groups.**")
    end

    it "does not pass a variant whose ratio is undefined" do
      report = server(*([{ "async-host" => figures(1000, 0.0) }] * 4))
      expect(row(report, "async-host", "CPU")).to end_with("| 0.0% | - | not measured |")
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

    it "judges memory growth by the memory limit" do
      report = render(compared(items: %w[memory], groups: %w[push-idle-n100], rounds: 1)) do |unit|
        grown = unit.engine == "owned"
        BenchGateSpec.bench_records(unit, { "async-host" => { growth: grown ? 10_500 : 10_000 },
                                            "falcon-h2" => { growth: grown ? 11_500 : 10_000 } })
      end
      expect(row(report, "async-host", "RSS growth")).to end_with("| 105.0% | pass |")
      expect(row(report, "falcon-h2", "RSS growth")).to end_with("| 115.0% | fail |")
    end

    it "judges each of the soak's two memory figures after GC by the memory limit, and only shows the others" do
      stub_const("Bench::Gate::Plan::SOAK", schedule)
      # An owned engine that runs every lane, as after phase 2b; today's refuses
      # the Falcon lanes, so its soak does not pass.
      stub_const("Bench::LoadSoak::Report::OWNED_UNSUPPORTED", {})
      rendered = render(compared(items: %w[soak], rounds: 1)) do |unit|
        next BenchGateSpec.soak_events(unit) if unit.engine == "upstream"

        # RSS is over the limit, and drifts between the two owned passes.
        rss = { peak: 120_000 + (unit.pass * 10_000), post: 100_000 + (unit.pass * 10_000) }
        BenchGateSpec.soak_events(unit, "async" => { **rss, large: 55_000 }, "falcon" => { **rss, slots: 11_500 })
      end
      rows = rendered.lines(chomp: true).grep(/\| (async|falcon) \| server \|/)
      expect(rows).to contain_exactly(
        "| async | server | glibc memory after GC, kB | 100000 | 105000 | 105000 | 100000 | 0.0% | 105.0% | pass |",
        "| async | server | live slots after GC, kB | 10000 | 10000 | 10000 | 10000 | 0.0% | 100.0% | pass |",
        "| async | server | peak RSS, kB | 100000 | 140000 | 150000 | 100000 | 7.1% | 145.0% | not judged |",
        "| async | server | RSS after GC, kB | 80000 | 120000 | 130000 | 80000 | 8.3% | 156.2% | not judged |",
        "| async | server | live slots after GC, count | 9000 | 9000 | 9000 | 9000 | 0.0% | 100.0% | not judged |",
        "| falcon | server | glibc memory after GC, kB | 100000 | 100000 | 100000 | 100000 | 0.0% | 100.0% | fail |",
        "| falcon | server | live slots after GC, kB | 10000 | 11500 | 11500 | 10000 | 0.0% | 115.0% | fail |",
        "| falcon | server | peak RSS, kB | 100000 | 140000 | 150000 | 100000 | 7.1% | 145.0% | not judged |",
        "| falcon | server | RSS after GC, kB | 80000 | 120000 | 130000 | 80000 | 8.3% | 156.2% | not judged |",
        "| falcon | server | live slots after GC, count | 9000 | 9000 | 9000 | 9000 | 0.0% | 100.0% | not judged |"
      )
      expect(report.extendable).to eq([])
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
      [metrics::ALLOCATED, metrics::SLOT_BYTES].each do |metric|
        expect([1089, 1090, 1100, 1110, 1111].map { |value| close.call(metric, value) })
          .to eq([false, true, true, true, false])
      end
    end

    it "gives no verdict to any cell of a group that needs more rounds" do
      report = calls(1000, 940, 940, 1000)
      expect(report).to include("| server | 4 | 0 | 0 | 4 | 0 | 0 |")
    end

    it "adds the rounds to every pass, judges all of them together and never adds more" do
      calls(1000, 940, 940, 1000)
      rendered = settle(2000, 1000, 1000, 2000)
      added = store.plan.units.select(&:stage)
      expect(added.map(&:id)).to eq((1..4).map { |pass| "pass#{pass}-#{cell.tr('/', '-')}-added" })
      expect(added.map(&:rounds)).to eq([4..5] * 4)
      # Medians of 1000, 1000, 1000, 2000, 2000 and of 940, 940, 940, 1000, 1000.
      expect(row(rendered, "async-host", "calls/s")).to end_with("| 1000 | 940 | 940 | 1000 | 0.0% | 94.0% | fail |")
      expect(report.extendable).to eq([])
      expect(rendered).to include("rounds 3, groups extended to 5: 1")
      expect(rendered).not_to include("Groups to measure further")
    end

    # Both hosts' calls/s in each pass.
    def both(*passes)
      passes.map { |async, falcon| { "async-host" => figures(async, 0.2), "falcon-h2" => figures(falcon, 0.2) } }
    end

    it "repeats a group that stays inconclusive with all of its rounds, and keeps the cells that were decided" do
      command = "run #{gate} --engines upstream,owned,owned,upstream --ruby 3.4.12 --rounds 3 --items server " \
                "--groups host-connect-1k-c1 --settle\n"
      drifting = both([1000, 1000], [1000, 800], [1000, 800], [1100, 1000])
      expect(server(*drifting)).to include(command, "2 more rounds: #{cell}.")
      rendered = settle(*drifting)
      expect(row(rendered, "async-host", "calls/s")).to end_with("| inconclusive |")
      expect(row(rendered, "falcon-h2", "calls/s")).to end_with("| 80.0% | fail |")
      expect(rendered).to include(command, "from the start: #{cell}.")

      rendered = settle(*both([1000, 1000], [1000, 1000], [1000, 1000], [1000, 1000]))
      steady = "100.0%, 0.0%"
      expect(row(rendered, "falcon-h2", "calls/s")).to end_with("| 80.0% | fail, kept, contradicted by a repeat |")
      expect(rendered).to include(
        "| server | 4 | 3 | 1 | 0 | 0 | 0 |", "a later measurement contradicts: 1.",
        "| #{cell} | async-host | first | 95.2%, 10.0% | #{steady} | inconclusive |",
        "| #{cell} | async-host | repeat 1 | #{steady} | #{steady} | pass (counts) |",
        "| #{cell} | falcon-h2 | first | 80.0%, 0.0% | #{steady} | fail (counts) |",
        "| #{cell} | falcon-h2 | repeat 1 | #{steady} | #{steady} | pass (contradicts) |"
      )
      expect(rendered).not_to include("Groups to measure further")
      sizes = store.plan.blocks.map { |block| [block.stage, block.units.first.count] }
      expect(sizes).to eq([[nil, 3], ["added", 2], ["repeat1", 5]])

      settle(*both([1000, 1000], [1000, 1000], [1000, 1000], [1000, 1000]))
      expect(store.plan.blocks.map { |block| store.attempts(block).size }).to eq([1, 1, 1])
    end

    it "never completes a repeat from two attempts" do
      drifting = both([1000, 1000], [1000, 1000], [1000, 1000], [1100, 1000])
      server(*drifting)
      settle(*drifting)
      rendered = settle({}, { "async-host" => figures(800, 0.2) }, nil, nil)
      expect(row(rendered, "async-host", "calls/s")).to end_with("| not measured |")
      expect(rendered).to include("| 3.4.12-host-connect-1k-c1-repeat1 | 1 | interrupted before pass3-")
        .and include("| async-host calls/s 80.0% |")
      rendered = settle({}, {}, {}, {})
      expect(row(rendered, "async-host", "calls/s")).to end_with("| pass |")
      expect(store.plan.blocks.map { |block| store.attempts(block).size }).to eq([1, 1, 2])
    end

    it "fails a cell on one metric even when another one drifts" do
      first = { "async-host" => figures(1000, 0.2) }
      slow = { "async-host" => figures(1000, 0.3) }
      passes = [first, slow, slow, { "async-host" => figures(1100, 0.2) }]
      server(*passes)
      expect(row(settle(*passes), "async-host", "calls/s")).to end_with("| fail |")
      expect(report.repeatable).to be_empty
    end

    it "shows the ratios that an attempt had missed before it stopped" do
      slow = { "async-host" => figures(800, 0.2) }
      server({}, slow, slow, nil)
      with_store(compared(items: %w[server], groups: groups)) do |store|
        BenchGateSpec.measure(store) { |unit| BenchGateSpec.records(unit) }
      end
      expect(report.render).to include(
        "| 1 | interrupted before pass4-3.4.12-host-connect-1k-c1 | async-host calls/s 80.0% |"
      )
    end

    it "names the server in a repeated soak and in what finished passes of an earlier attempt missed" do
      # The results are the figures themselves, since a real soak takes long to
      # read and the evidence check has its own specs.
      allow(Bench::Gate::Evidence).to receive(:new) do |unit, path, **|
        rss = unit.engine == "owned" ? 2 : 1
        figures = JSON.parse(File.read(path)).to_h do |lane, allocated|
          [[lane, "server"], { allocated: [allocated], slot_bytes: [1], peak: [rss], post_gc: [rss], slots: [1] }]
        end
        instance_double(Bench::Gate::Evidence, problem: nil, figures: figures)
      end
      # What glibc has allocated after GC in each pass's rounds, for Async and Falcon.
      attempt = lambda do |*passes|
        with_store(compared(items: %w[soak], rounds: 1)) do |store|
          now = described_class.new(store)
          store.settle(extend: now.extendable, repeat: now.repeatable)
          BenchGateSpec.measure(store) do |unit|
            async, falcon = passes.fetch(unit.pass - 1)[unit.rounds.first - 1]
            async && [{ "async" => async, "falcon" => falcon }]
          end
        end
        report.render
      end
      steady = [[80, 80]] * 3
      slow = [[80, 100]] * 3
      drifting = [steady, steady, steady, [[90, 80]] * 3]
      2.times { attempt.call(*drifting) }
      expect(attempt.call(steady, slow.first(1) + [nil]))
        .to include("| 3.4.12-soak-repeat1 | 1 | interrupted before pass2-3.4.12-soak-round2-repeat1 | not compared |")
      expect(attempt.call(steady, slow, slow, steady.first(2) + [nil]))
        .to include("before pass4-3.4.12-soak-round3-repeat1 | falcon server glibc memory after GC, kB 125.0% |")
      expect(attempt.call(*([steady] * 4)))
        .to include("| 3.4.12/soak | async server | repeat 1 |", "| 3.4.12/soak | falcon server | first |")
      expect(store.plan.blocks.map { |block| block.units.size }).to eq([4, 8, 12])
    end

    it "reruns a probe matrix only by name and with a cause, and shows what failed before" do
      probe = %w[ping-flood async default]
      selected = plan(rubies: %w[3.4.12], items: %w[server hardening], groups: groups)
      render(selected) do |unit|
        next BenchGateSpec.records(unit) if unit.group

        BenchGateSpec.probe_records(unit, { probe => { "result" => "fail", "observed" => "4000 frames" } })
      end
      rendered = with_store(selected) do |store|
        expect { store.rerun_probes(["3.4.12-host-connect-1k-c1"], "a backup ran") }
          .to raise_error(ArgumentError, /no complete probe run/)
        store.rerun_probes(["pass1-3.4.12-hardening"], "the VM paused")
        BenchGateSpec.measure(store) { |unit| BenchGateSpec.records(unit) }
        described_class.new(store).render
      end
      expect(rendered).to include("| pass1-3.4.12-hardening | 1 | the VM paused | ping-flood async default (fail) |",
                                  "| ping-flood | async | default | pass |")
    end

    it "keeps showing a probe that failed before its matrix was interrupted, and needs its results for that" do
      probe = %w[ping-flood async default]
      selected = plan(rubies: %w[3.4.12], items: %w[hardening])
      partial = with_store(selected) do |store|
        attempt = store.start(store.plan.blocks.first)
        unit = attempt.block.units.first
        records = BenchGateSpec.probe_records(unit, { probe => { "result" => "fail" } })
        BenchGateSpec.write(store.evidence(attempt, unit), records.first(3) + records.select do |record|
          record["verdict"] == "fail"
        end)
        store.evidence(attempt, unit)
      end
      expect(render(selected) { |unit| BenchGateSpec.records(unit) }).to include("| ping-flood async default (fail) |")
      File.delete(partial)
      expect { store }.to raise_error(ArgumentError, /missing or changed/)
    end

    it "says so when an earlier probe run left no results, instead of showing no failures" do
      selected = plan(rubies: %w[3.4.12], items: %w[hardening])
      with_store(selected) do |store|
        attempt = store.start(store.plan.blocks.first)
        unit = attempt.block.units.first
        store.update(attempt, unit, status: "running")
        BenchGateSpec.write(store.evidence(attempt, unit), [])
      end
      expect(render(selected) { |unit| BenchGateSpec.records(unit) })
        .to include("| pass1-3.4.12-hardening: running | no results |")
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

    it "shows both engines' sibling p99s side by side with a small count of calls, and judges none" do
      window = ->(p99, ok = 100) { { "ok" => ok, "latency_ms" => { "p99" => p99 }.compact } }
      rendered = render(compared(items: %w[hardening])) do |unit|
        attack = unit.engine == "owned" ? window.call(900.04) : window.call(8.25, 99)
        none = unit.engine == "owned" ? nil : { "baseline" => window.call(4.0), "attack" => window.call(nil, 0) }
        BenchGateSpec.probe_records(unit, { %w[stalled-bodies async default] =>
                                              { "windows" => { "baseline" => window.call(4.0), "attack" => attack } },
                                            %w[ping-flood async default] => { "windows" => none } })
      end
      expect(rendered).to include(
        "| Process | upstream, before | upstream, attack | owned, before | owned, attack |",
        "| stalled-bodies | async | default | server | 4.0 | 8.2 (99 calls) | 4.0 | 900.0 |",
        "| ping-flood | async | default | server | 4.0 | - | not measured | not measured |",
        "| stalled-bodies | async | default | pass | pass |"
      )
    end

    it "reads a gate from before --full as the whole matrix that it measured" do
      settings = { full: true, items: %w[server client], groups: %w[host-connect-16b-c8] }
      render(plan(**settings)) { |unit| BenchGateSpec.records(unit) }
      file = File.join(gate, "gate.json")
      data = JSON.parse(File.read(file))
      data["settings"].delete("full")
      File.write(file, JSON.generate(data))
      expect(report.render).to include("- Speed groups: 1 of the matrix's 26 server groups, 0 of the matrix's 26 " \
                                       "client groups; the gate compares `*-16b-c1`", "Units measured: 4 of 4")
    end

    it "shows each engine's own limit of a differing condition where the limits differ" do
      rendered = render(compared(items: %w[hardening])) do |unit|
        one = unit.engine == "owned" ? { "limit" => "26 ms" } : { "limit" => "25 ms", "result" => "fail" }
        BenchGateSpec.probe_records(unit, { %w[ping-flood async default] => { **one, "observed" => "25.5 ms" } })
      end
      expect(rendered).to include("| control queue | upstream: 25 ms; owned: 26 ms | fail (25.5 ms) | pass (25.5 ms) |")
    end
  end
end
