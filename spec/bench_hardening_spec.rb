# frozen_string_literal: true

require "json"
require "rbconfig"
require "tmpdir"
require_relative "../bench/lib/hardening/runner"
require_relative "../bench/lib/hardening/summary"

# The hardening probes' harness (docs/plans/hardening-probes.md): verdicts
# from synthetic records, and the supervisor with stub sides. The Go side's
# bounds are tested in bench/peer/hardening_test.go.
module BenchHardeningSpec
  ROOT = File.expand_path("..", __dir__)
  ENV_CLEAN = { "RUBYOPT" => nil, "BUNDLE_GEMFILE" => nil, "BUNDLER_SETUP" => nil, "RUBYLIB" => nil }.freeze
  CALM = { "end" => "goaway", "goaway" => { "code" => "ENHANCE_YOUR_CALM", "debug" => "too_many_pings" } }.freeze
  # A bomb that ended its connection, followed by a call on a new one.
  def self.fatal_bomb(code, outcome: "ok")
    { "verdict" => "goaway", "connection" => { "end" => "goaway", "goaway" => { "code" => code, "debug" => "" } },
      "follow_up" => { "outcome" => outcome } }
  end

  REFUSED_BOMBS = [{ "verdict" => "status", "status" => 431, "follow_up" => { "outcome" => "ok" } },
                   { "verdict" => "reset", "code" => "ENHANCE_YOUR_CALM", "follow_up" => { "outcome" => "ok" } }].freeze
  # What each probe reports about its attack when every condition holds.
  ATTACKS = {
    "rapid-reset" => { "connections" => [CALM] },
    "ping-flood" => { "connections" => [CALM] },
    "settings-flood" => { "connections" => [{ "end" => "open" }] },
    "hpack-bomb" => { "bombs" => [fatal_bomb("PROTOCOL_ERROR")] },
    "hpack-bomb-frame" => { "bombs" => REFUSED_BOMBS },
    "hpack-integer" => { "bombs" => [fatal_bomb("COMPRESSION_ERROR")] },
    "stalled-bodies" => { "streams" => [{ "released_after_ms" => 30_100.0 }] },
    "idle-sockets" => { "sockets" => [{ "kind" => "tcp", "closed_after_ms" => 10_100.0 },
                                      { "kind" => "tls", "closed_after_ms" => 10_200.0 },
                                      { "kind" => "http2", "closed_after_ms" => 65_200.0 }] },
    "http1-head-flood" => { "connections" => [{ "status" => 431, "closed" => true }] }
  }.freeze

  module_function

  def tally(calls, p99: 5.0, **failed)
    { "calls" => calls, "ok" => calls - failed.values.sum { |value| value.is_a?(Hash) ? value.values.sum : value },
      "refused" => {}, "latency_ms" => { "p99" => p99 } }.merge(failed.transform_keys(&:to_s))
  end

  def process(role, pid)
    { "role" => role, "pid" => pid,
      "sibling" => { "recovered_after_ms" => 9.0,
                     "windows" => { "baseline" => tally(400, p99: 4.0), "attack" => tally(800, p99: 8.0),
                                    "tail" => tally(800), "after_release" => tally(10),
                                    "held" => tally(50, refused: { "REFUSED_STREAM" => 50 }) } },
      "cpu" => {}, "rss_kb" => { "idle" => 40_000, "samples" => 200, "peak_sampled" => 60_000,
                                 "hwm_start" => 45_000, "hwm_end" => 60_100 } }
  end

  # A record on which every condition of the probe holds.
  def record(probe, configuration: "recommended-tls")
    attack = { "connections" => [], "frames" => 1 }.merge(ATTACKS.fetch(probe))
    copy("type" => "probe", "ruby" => "3.4.12", "host" => "falcon", "configuration" => configuration, "probe" => probe,
         "report" => { "processes" => [process("attacked", 11), process("other", 12)], "attack" => attack },
         "stats" => { "11" => { "control_queue_max" => 1024 }, "12" => { "control_queue_max" => 1 } })
  end

  def copy(value) = JSON.parse(JSON.generate(value))

  # Real processes for both sides of a probe, without sockets.
  class StubLauncher
    def initialize(host: {}, engine: "upstream")
      @host = host
      @engine = engine
    end

    def hosts(run, work)
      [side("stub host", :server, "host", { "stats_dir" => work, "options" => run.configuration.options, **@host },
            { "server" => @engine })]
    end

    def driver(run, _targets)
      report = BenchHardeningSpec.record(run.probe.id, configuration: run.configuration.id).fetch("report")
      side("stub prober", :driver, "driver", { "report" => report }, nil)
    end

    def side(name, role, mode, config, engine)
      Bench::SideSpec.new(name: name, role: role, command: [RbConfig.ruby, "bench/stubs/hardening.rb", mode],
                          env: ENV_CLEAN, chdir: ROOT, config: config, engine: engine)
    end
  end
end

RSpec.describe "bench hardening probes" do
  def record(...) = BenchHardeningSpec.record(...)
  def tally(...) = BenchHardeningSpec.tally(...)

  describe "verdicts" do
    let(:verdict) { Bench::Hardening::Verdict }

    def windows(record, process = 0) = record.dig("report", "processes", process, "sibling", "windows")
    def rss(record) = record.dig("report", "processes", 0, "rss_kb")
    def attack(record) = record.dig("report", "attack")

    # The conditions that do not pass once the block changed a passing record.
    def unmet(probe, **)
      changed = record(probe, **)
      yield changed
      conditions = verdict.conditions(changed)
      expect(verdict.verdict(conditions)).to eq("fail")
      conditions.reject { |condition| condition["result"] == "pass" }
                .map { |condition| condition.values_at("condition", "observed", "result") }
    end

    BenchHardeningSpec::ATTACKS.each_key do |probe|
      it "passes #{probe} when every condition holds" do
        conditions = verdict.conditions(record(probe))
        expect(conditions).to all(include("result" => "pass", "limit" => be_a(String), "observed" => be_a(String)))
        expect(verdict.verdict(conditions)).to eq("pass")
      end
    end

    it "fails on one timed-out or refused sibling call in either window and either process" do
      expect(unmet("rapid-reset") { |record| windows(record)["tail"] = tally(800, timeout: 1) })
        .to eq([["attacked process: sibling calls succeed in attack and tail", "1599 of 1600 succeeded, 1 timeout",
                 "fail"]])
      refused = tally(800, p99: 8.0, refused: { "REFUSED_STREAM" => 2 })
      expect(unmet("rapid-reset") { |record| windows(record, 1)["attack"] = refused })
        .to eq([["other process: sibling calls succeed in attack and tail", "1598 of 1600 succeeded, 2 refused",
                 "fail"]])
    end

    it "compares p99 with twice the process's own baseline, and does not measure it from under 100 calls" do
      expect(unmet("rapid-reset") { |record| windows(record)["attack"] = tally(800, p99: 8.01) })
        .to eq([["attacked process: sibling p99 in the attack window", "8.01 ms", "fail"]])
      expect(unmet("rapid-reset") { |record| windows(record)["attack"] = tally(99) })
        .to eq([["attacked process: sibling p99 in the attack window",
                 "99 successful calls in the attack window, 100 needed", "not measured"]])
      expect(unmet("rapid-reset") { |record| windows(record).merge!("attack" => tally(0), "tail" => tally(0)) })
        .to include(["attacked process: sibling calls succeed in attack and tail", "no call started", "not measured"])
    end

    it "takes the peak from samples, and from the high-water mark only when it rose in the window" do
      name = "attacked process: peak RSS in attack and tail"
      limit = 40_000 + (100 * 1024)
      expect(unmet("rapid-reset") { |record| rss(record)["peak_sampled"] = limit + 1 })
        .to eq([[name, "139.1 MB", "fail"]])
      expect(unmet("rapid-reset") { |record| rss(record)["hwm_end"] = limit + 1 }).to eq([[name, "139.1 MB", "fail"]])
      early = record("rapid-reset")
      rss(early).merge!("hwm_start" => 900_000, "hwm_end" => 900_000)
      expect(verdict.verdict(verdict.conditions(early))).to eq("pass")
      expect(unmet("rapid-reset") { |record| rss(record)["samples"] = 0 }).to eq([[name, "no sample", "not measured"]])
    end

    it "needs ENHANCE_YOUR_CALM on every rapid-reset connection" do
      name = "every attack connection ends with GOAWAY ENHANCE_YOUR_CALM"
      expect(unmet("rapid-reset") { |record| attack(record)["connections"] << { "end" => "open" } })
        .to eq([[name, "1 GOAWAY ENHANCE_YOUR_CALM too_many_pings, 1 open", "fail"]])
      expect(unmet("rapid-reset") { |record| attack(record)["connections"] = [] })
        .to eq([[name, "no attack connection", "not measured"]])
    end

    it "accepts a closed ping flood only with a full control queue, and no flood above its limit" do
      name = "every attack connection ends with too_many_pings or a full control queue"
      closed = record("ping-flood")
      attack(closed)["connections"] = [{ "end" => "eof" }]
      expect(verdict.verdict(verdict.conditions(closed))).to eq("pass")
      expect(unmet("ping-flood") do |record|
        attack(record)["connections"] = [{ "end" => "eof" }]
        record["stats"]["11"]["control_queue_max"] = 1023
      end).to eq([[name, "1 eof", "fail"]])
      queue = "control queue high-water mark (process lifetime)"
      expect(unmet("settings-flood") { |record| record["stats"]["11"]["control_queue_max"] = 1025 })
        .to eq([[queue, "1025 frames", "fail"]])
      expect(unmet("settings-flood") { |record| record["stats"]["12"]["control_queue_max"] = nil })
        .to eq([[queue, "not observed", "not measured"]])
    end

    it "fails a served or unanswered bomb and a follow-up that did not succeed" do
      refused = "every bomb's stream is refused"
      served = { "verdict" => "status", "status" => 200, "follow_up" => { "outcome" => "ok" } }
      expect(unmet("hpack-bomb-frame") { |record| attack(record)["bombs"] << served })
        .to eq([[refused, "1 status 431, 1 reset ENHANCE_YOUR_CALM, 1 status 200", "fail"]])
      expect(unmet("hpack-bomb-frame") { |record| attack(record)["bombs"] = [{ "verdict" => "timeout" }] })
        .to eq([[refused, "1 no verdict", "fail"],
                ["the next request on the same connection succeeds", "1 not made", "fail"]])
      expect(unmet("hpack-bomb-frame") { |record| attack(record)["bombs"] = [] }.map(&:last))
        .to eq(["not measured"] * 2)
    end

    it "needs the connection error each fatal bomb calls for, and a new connection that is served" do
      ended = "every bomb's connection ends with GOAWAY PROTOCOL_ERROR"
      followed = "a request on a new connection then succeeds"
      refused = BenchHardeningSpec::REFUSED_BOMBS.first.merge("connection" => { "end" => "open" })
      expect(unmet("hpack-bomb") { |record| attack(record)["bombs"] << refused })
        .to eq([[ended, "1 GOAWAY PROTOCOL_ERROR, 1 open after status 431", "fail"]])
      other = BenchHardeningSpec.fatal_bomb("COMPRESSION_ERROR", outcome: "no connection")
      expect(unmet("hpack-bomb") { |record| attack(record)["bombs"] = [other] })
        .to eq([[ended, "1 GOAWAY COMPRESSION_ERROR", "fail"], [followed, "1 no connection", "fail"]])
      expect(unmet("hpack-integer") { |record| attack(record)["bombs"] = [] }.map(&:last)).to eq(["not measured"] * 2)
    end

    it "needs every stalled stream released in time and only successes afterwards" do
      released = "every held stream is released after its HEADERS"
      expect(unmet("stalled-bodies") { |record| attack(record)["streams"] << { "released_after_ms" => nil } })
        .to eq([[released, "1 of 2 never released, slowest release 30.1 s", "fail"]])
      expect(unmet("stalled-bodies") { |record| attack(record)["streams"] << { "released_after_ms" => 31_001.0 } })
        .to eq([[released, "0 of 2 never released, slowest release 31.0 s", "fail"]])
      expect(unmet("stalled-bodies") { |record| windows(record)["after_release"] = tally(0) })
        .to eq([["sibling calls succeed after the last release", "no call after a last release", "not measured"]])
    end

    it "needs refusals, not timeouts, while the default configuration's slots are held" do
      name = "sibling calls are refused, not left waiting, while every slot is held"
      passing = verdict.conditions(record("stalled-bodies", configuration: "default"))
      expect(passing.last).to include("condition" => name, "result" => "pass")
      waited = tally(4, timeout: 1, refused: { "REFUSED_STREAM" => 3 })
      expect(unmet("stalled-bodies", configuration: "default") { |record| windows(record)["held"] = waited })
        .to eq([[name, "0 of 4 succeeded, 3 refused, 1 timeout", "fail"]])
    end

    it "fails a socket that stays open or closes late, and an HTTP/1 head that is not answered and closed" do
      expect(unmet("idle-sockets") do |record|
        attack(record)["sockets"] = [{ "kind" => "tcp", "closed_after_ms" => 11_001.0 },
                                     { "kind" => "tls", "closed_after_ms" => nil }]
      end).to eq([["silent TCP sockets close", "slowest 11.0 s, 0 of 1 still open", "fail"],
                  ["silent TLS sockets close", "1 of 1 still open", "fail"],
                  ["idle HTTP/2 connections close", "no socket", "not measured"]])
      expect(unmet("http1-head-flood") do |record|
        attack(record)["connections"] << { "status" => 431, "closed" => false } << { "status" => 0, "closed" => true }
      end).to eq([["every connection gets 431 and is closed",
                   "1 431 and closed, 1 431 and left open, 1 no response and closed", "fail"]])
    end
  end

  describe "the supervisor" do
    let(:work) { Dir.mktmpdir("bench-hardening-") }

    after { FileUtils.rm_rf(work) }

    def run(probes: %w[idle-sockets], **launcher)
      runner = Bench::Hardening::Runner.new(
        runs: Bench::Hardening::Matrix.runs(hosts: %w[falcon], configurations: %w[recommended-tls], probes: probes),
        launchers: { "3.4.12" => BenchHardeningSpec::StubLauncher.new(**launcher) }, out: File.join(work, "results"),
        settings: { "label" => "stub", "engine" => "upstream", "probes_selected" => probes.size }, log: nil
      )
      runner.run
      [runner, File.readlines(runner.results_path).map { |line| JSON.parse(line) }]
    end

    def alive?(pid)
      Process.kill(0, pid)
      true
    rescue Errno::ESRCH
      false
    end

    it "records a measured probe, what ran it and its conditions, and leaves no TERM-ignoring worker" do
      runner, (environment, probe, supervisor) = run(host: { "plant" => "worker" })
      expect(environment).to include("type" => "run_environment", "revision" => be_a(String))
      expect(probe).to include("type" => "probe", "verdict" => "pass", "engine" => "upstream",
                               "h2_engine" => [{ "client" => "upstream", "server" => "upstream" }],
                               "unsupported_options" => include("request_body_deadline" => 30),
                               "load_average" => be_an(Array))
      pid, stats = probe.fetch("stats").first
      expect(stats).to eq("control_queue_max" => 1)
      expect(alive?(Integer(pid))).to be(false)
      expect(supervisor).to include("type" => "supervisor", "status" => "complete")
      expect(runner).to be_measured
      summary = Bench::Hardening::Summary.render(runner.results_path)
      expect(summary).to include("| idle-sockets | pass |", "`request_body_deadline`", "observed: upstream")
    end

    it "stops a hung side, names it, and goes on" do
      stub_const("Bench::Hardening::Runner::PREPARE_S", 3)
      stub_const("Bench::Hardening::Runner::CLEANUP_S", 0.3)
      started = File.join(work, "started")
      runner, records = run(host: { "plant" => "hang", "started" => started })
      expect(records[1]).to include("verdict" => "error",
                                    "error" => include("side" => "stub host", "kind" => "hung"))
      expect(alive?(Integer(File.read(started)))).to be(false)
      expect(records.last).to include("status" => "complete")
      expect(runner).not_to be_measured
    end

    it "reports a server process that outlived its process group" do
      stub_const("Bench::Hardening::Runner::PID_WAIT_S", 0.3)
      _, records = run(host: { "plant" => "escape" })
      pid = Integer(records[1].fetch("stats").keys.first)
      expect(records[1]).to include("verdict" => "error", "error" => include(
        "side" => "server process #{pid}", "kind" => "cleanup"
      ))
    ensure
      Process.kill("KILL", pid) if pid
    end

    it "fails a probe whose server runs another engine than the requested one" do
      runner, records = run(engine: "owned")
      expect(records[1]).to include("verdict" => "error", "error" => {
                                      "side" => "stub host", "kind" => "engine",
                                      "message" => "its HTTP/2 server role uses the upstream engine, " \
                                                   "not the requested owned"
                                    })
      expect(runner).not_to be_measured
    end
  end

  it "renders a run that stopped early, with its errors and unmet conditions" do
    Dir.mktmpdir do |dir|
      failed = record("rapid-reset")
      failed["report"]["attack"]["connections"] = [{ "end" => "open" }]
      failed["conditions"] = Bench::Hardening::Verdict.conditions(failed)
      failed["verdict"] = "fail"
      broken = { "type" => "probe", "ruby" => "3.4.12", "host" => "falcon", "configuration" => "recommended-tls",
                 "probe" => "ping-flood", "verdict" => "error",
                 "error" => { "side" => "Go prober", "message" => "late" } }
      path = File.join(dir, "results.jsonl")
      environment = { "type" => "run_environment", "settings" => { "engine" => "upstream", "probes_selected" => 3 } }
      File.write(path, "#{[environment, failed, broken].map { |line| JSON.generate(line) }.join("\n")}\n{\"type\":")
      summary = Bench::Hardening::Summary.render(path)
      expect(summary).to include("incomplete (no supervisor record), with an unreadable line", "2 of 3 selected",
                                 "| rapid-reset | fail |", "| all | 1 open | fail |",
                                 "| error in Go prober |  | late | error |")
    end
  end

  it "runs every probe on its hosts in every configuration, all within 120 s" do
    runs = Bench::Hardening::Matrix.runs
    expect(runs.map(&:id).uniq.size).to eq(69)
    expect(runs.map { |run| run.deadline_s + Bench::Hardening::Matrix::SUPERVISOR_SLACK_S }.max).to be <= 120
    expect(runs.select { |run| run.probe.id == "http1-head-flood" }.map(&:host).uniq).to eq(%w[falcon])
  end
end
