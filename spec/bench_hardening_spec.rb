# frozen_string_literal: true

require "json"
require "rbconfig"
require "tmpdir"
require_relative "../bench/lib/hardening/runner"
require_relative "../bench/lib/hardening/stats"
require_relative "../bench/lib/hardening/summary"

# The hardening probes' harness (docs/plans/hardening-probes.md): verdicts
# from synthetic records, and the supervisor with stub sides. The Go side's
# bounds are tested in bench/peer/hardening_test.go.
module BenchHardeningSpec
  ROOT = File.expand_path("..", __dir__)
  ENV_CLEAN = { "RUBYOPT" => nil, "BUNDLE_GEMFILE" => nil, "BUNDLER_SETUP" => nil, "RUBYLIB" => nil }.freeze

  module_function

  # The fixtures carry every field that bench/peer/hardening.go reports.
  def connection(ending, goaway: nil, port: 40_000)
    fields = { "opened_ms" => 1.0, "frames" => 400, "bytes" => 6_800, "port" => port, "end" => ending }
    fields["goaway"] = { "code" => goaway, "debug" => "", "last_stream_id" => 1 } if goaway
    ending == "open" ? fields : fields.merge("ended_ms" => 9.0)
  end

  def calm = connection("goaway", goaway: "ENHANCE_YOUR_CALM").tap { |one| one["goaway"]["debug"] = "too_many_pings" }

  def bomb(kind, verdict, code: "", status: 0, follow_up: "ok", **more)
    { "kind" => kind, "sent_ms" => 1.0, "verdict" => verdict, "code" => code, "status" => status, "verdict_ms" => 2.0,
      "follow_up" => { "outcome" => follow_up, "code" => "", "status" => 200, "took_ms" => 2.0 },
      **more.transform_keys(&:to_s) }
  end

  # A bomb that ended its connection, followed by a call on a new one.
  def fatal_bomb(code, **) = bomb("unary", "goaway", code: code, connection: connection("goaway", goaway: code), **)

  def refused_bombs
    [bomb("unary", "status", status: 431), bomb("fallback", "status", status: 431),
     bomb("grpc", "reset", code: "ENHANCE_YOUR_CALM")]
  end

  def bombs(*sent, size:)
    { "connections" => [*sent.filter_map { |bomb| bomb["connection"] }, connection("open")],
      "bombs" => sent, "block_bytes" => size }
  end

  def stream(kind, released: nil, code: "", status: 0)
    { "released_after_ms" => released, "kind" => kind, "code" => code, "status" => status }
  end

  def socket(kind, closed) = { "kind" => kind, "end" => closed ? "eof" : "open", "closed_after_ms" => closed }

  def head(status, closed: true)
    { "status" => status, "bytes" => 1_114_112, "closed" => closed, "end" => closed ? "eof" : "open",
      "ended_ms" => 9.0, "opened_ms" => 1.0 }
  end

  def stalled(*streams)
    { "connections" => [connection("open")], "streams" => streams, "opened" => 3,
      "refused_while_filling" => { "refused REFUSED_STREAM" => 1 },
      "held_at_end" => streams.count { |one| one["kind"] == "held" }, "full_ms" => 400.0 }
  end

  # What each probe reports about its attack when every condition holds.
  ATTACKS = {
    "rapid-reset" => { "connections" => [connection("goaway", goaway: "ENHANCE_YOUR_CALM")], "streams" => 400 },
    "malformed-flood" => { "connections" => [connection("goaway", goaway: "ENHANCE_YOUR_CALM")], "streams" => 400 },
    "ping-flood" => { "connections" => [calm] },
    "settings-flood" => { "connections" => [connection("open")] },
    "large-list-flood" => { "connections" => [connection("open")], "streams" => 400 },
    "hpack-bomb" => bombs(fatal_bomb("PROTOCOL_ERROR"), size: 140_000),
    "hpack-bomb-frame" => bombs(*refused_bombs, size: 16_384),
    "hpack-integer" => bombs(fatal_bomb("COMPRESSION_ERROR"), size: 140_000),
    "stalled-bodies" => stalled(stream("status", released: 30_100.0, status: 408),
                                stream("reset", released: 30_000.0, code: "CANCEL")),
    "idle-sockets" => { "connections" => [connection("eof")],
                        "sockets" => [socket("tcp", 10_100.0), socket("tls", 10_200.0), socket("http2", 65_200.0)] },
    "http1-head-flood" => { "connections" => [head(431)],
                            "near_limit_head" => { "bytes" => 1_010_000, "status" => 200, "pid" => 11,
                                                   "error" => nil } }
  }.freeze

  def tally(calls, p99: 5.0, **failed)
    none = { "goaway" => 0, "closed" => 0, "timeout" => 0, "invalid" => 0,
             "refused" => {}, "reset" => {}, "status" => {} }
    ok = calls - failed.values.sum { |value| value.is_a?(Hash) ? value.values.sum : value }
    counts = { "calls" => calls, "ok" => ok, **none, **failed.transform_keys(&:to_s) }
    ok.zero? ? counts : counts.merge("latency_ms" => { "p50" => p99, "p99" => p99, "max" => p99 })
  end

  def process(role, pid)
    cpu = { "seconds" => 1.0, "share" => 0.1 }
    { "role" => role, "pid" => pid, "alive" => true,
      "sibling" => { "recovered_after_ms" => 9.0, "failures" => [], "reconnects" => [],
                     "windows" => { "baseline" => tally(400, p99: 4.0), "attack" => tally(800, p99: 8.0),
                                    "tail" => tally(800) } },
      "cpu" => { "attack" => cpu, "tail" => cpu },
      "rss_kb" => { "idle" => 40_000, "samples" => 200, "peak_sampled" => 60_000,
                    "hwm_start" => 45_000, "hwm_end" => 60_100 } }
  end

  def stats(queue: 1, full: [], engine: "upstream")
    { "at" => 1, "h2_engine" => { "client" => engine, "server" => engine }, "handler_calls" => 2_000,
      "fallback_calls" => 0, "reactor_lag_max_ms" => 5.0, "control_queue_max" => queue,
      "control_queue_full_ports" => full }
  end

  # A record on which every condition of the probe holds.
  def record(probe, configuration: "recommended-tls")
    attack = { "frames" => 1, "bytes" => 17, "misdirected_dials" => 0, "late_connections" => 0, "dial_errors" => [],
               **ATTACKS.fetch(probe) }
    processes = [process("attacked", 11), process("other", 12)]
    if probe == "stalled-bodies"
      windows = processes.first["sibling"]["windows"]
      windows["held"] = tally(50, refused: { "REFUSED_STREAM" => 50 })
      if configuration == "default"
        attack.merge!(stalled(*[stream("held")] * 2))
      else
        processes.each { |process| process["sibling"]["windows"]["after_release"] = tally(10) }
      end
    end
    servers = { "11" => stats(queue: 1024), "12" => stats }
    copy("type" => "probe", "ruby" => "3.4.12", "host" => "falcon", "configuration" => configuration, "probe" => probe,
         "h2_engine" => servers.transform_values { |one| one["h2_engine"] }, "stats" => servers,
         "report" => { "probe" => probe, "stopped" => nil, "attack" => attack, "processes" => processes,
                       "windows" => { "baseline" => [0, 5], "attack" => [5, 15], "tail" => [15, 25] } })
  end

  def copy(value) = JSON.parse(JSON.generate(value))

  # Real processes for both sides of a probe, without sockets.
  class StubLauncher
    def initialize(host: {}, engine: "upstream")
      @host = host
      @engine = engine
    end

    def hosts(run, work)
      [side("stub host", :server, "host", { "stats_dir" => work, "options" => run.configuration.options,
                                            "stats" => BenchHardeningSpec.stats, **@host },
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
  def connection(...) = BenchHardeningSpec.connection(...)

  describe "verdicts" do
    let(:verdict) { Bench::Hardening::Verdict }

    def windows(record, process = 0) = record.dig("report", "processes", process, "sibling", "windows")
    def process(record, index = 0) = record.dig("report", "processes", index)
    def rss(record) = record.dig("report", "processes", 0, "rss_kb")
    def attack(record) = record.dig("report", "attack")
    def bomb(...) = BenchHardeningSpec.bomb(...)
    def stream(...) = BenchHardeningSpec.stream(...)
    def socket(...) = BenchHardeningSpec.socket(...)
    def head(...) = BenchHardeningSpec.head(...)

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

    it "raises on a renamed field instead of reading it as nil" do
      { "idle-sockets" => %w[report processes 0 alive], "settings-flood" => %w[stats 11 control_queue_max],
        "ping-flood" => %w[stats 11 control_queue_full_ports], "stalled-bodies" => %w[report attack full_ms],
        "rapid-reset" => %w[report processes 0 rss_kb hwm_end], "hpack-bomb-frame" => %w[report attack bombs 0 kind],
        "hpack-bomb" => %w[report attack bombs 0 connection], "http1-head-flood" => %w[report attack near_limit_head],
        "hpack-integer" => %w[report processes 1 sibling windows tail timeout] }.each do |probe, (*parents, field)|
        renamed = record(probe)
        parent = parents.inject(renamed) do |value, key|
          value.is_a?(Array) ? value.fetch(Integer(key)) : value.fetch(key)
        end
        parent["#{field}_renamed"] = parent.delete(field)
        expect { verdict.conditions(renamed) }.to raise_error(KeyError, /#{field}/), "#{probe} #{field}"
      end
    end

    it "needs every server process alive at the end of the tail, for every kind of probe" do
      BenchHardeningSpec::ATTACKS.each_key do |probe|
        expect(unmet(probe) { |record| process(record, 1)["alive"] = false })
          .to eq([["other process: alive at the end of the tail", "gone", "fail"]]), probe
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

    it "limits p99 to the larger of 25 ms and twice the process's own baseline" do
      p99 = lambda do |baseline, attack|
        changed = record("rapid-reset")
        windows(changed).merge!("baseline" => tally(800, p99: baseline), "attack" => tally(800, p99: attack))
        verdict.conditions(changed).find do |one|
          one["condition"] == "attacked process: sibling p99 in the attack window"
        end
      end
      pairs = [[4.0, 25.0], [4.0, 25.01], [12.5, 25.01], [13.0, 26.0], [13.0, 26.01]]
      expect(pairs.map { |pair| p99[*pair]["result"] }).to eq(%w[pass fail fail pass fail])
      expect(p99[4.0, 8.01]).to include("limit" => "25.00 ms (2x baseline 4.00 ms, at least 25 ms)",
                                        "observed" => "8.01 ms")
    end

    it "does not measure p99 from under 100 calls" do
      expect(unmet("rapid-reset") { |record| windows(record)["attack"] = tally(99) })
        .to eq([["attacked process: sibling p99 in the attack window",
                 "99 successful calls in the attack window, 100 needed", "not measured"]])
    end

    it "does not measure the siblings unless a call started in the attack and in the tail" do
      name = "attacked process: sibling calls succeed in attack and tail"
      expect(unmet("rapid-reset") { |record| windows(record)["tail"] = tally(0) })
        .to eq([[name, "800 of 800 succeeded, no call started in the tail window", "not measured"]])
      expect(unmet("rapid-reset") do |record|
        windows(record).merge!("attack" => tally(0), "tail" => tally(3, closed: 3))
      end)
        .to include([name, "0 of 3 succeeded, 3 closed, no call started in the attack window", "not measured"])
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
      name = "every attack connection ends with GOAWAY ENHANCE_YOUR_CALM, not for its pings"
      expect(unmet("rapid-reset") { |record| attack(record)["connections"] << connection("open") })
        .to eq([[name, "1 GOAWAY ENHANCE_YOUR_CALM, 1 open", "fail"]])
      expect(unmet("rapid-reset") { |record| attack(record)["connections"] << BenchHardeningSpec.calm })
        .to eq([[name, "1 GOAWAY ENHANCE_YOUR_CALM, 1 GOAWAY ENHANCE_YOUR_CALM too_many_pings", "fail"]])
      expect(unmet("rapid-reset") { |record| attack(record)["connections"] = [] })
        .to eq([[name, "no attack connection", "not measured"]])
    end

    it "accepts a silently closed ping connection only when its own control queue was full" do
      name = "every attack connection ends with too_many_pings or its own full control queue"
      calm = "1 GOAWAY ENHANCE_YOUR_CALM too_many_pings"
      silent = [connection("eof", port: 40_001), connection("connection_reset", port: 40_002)]
      closed = record("ping-flood")
      attack(closed)["connections"].concat(silent)
      closed["stats"]["11"]["control_queue_full_ports"] = [40_001, 40_002]
      expect(verdict.verdict(verdict.conditions(closed))).to eq("pass")

      # A port's second connection cannot borrow the first one's full queue.
      reused = [connection("eof", port: 40_000)]
      # The connection with the GOAWAY has port 40,000, and its queue can be
      # full as well.
      { [silent, [40_000, 40_001]] => ["#{calm}, 1 eof, 1 connection_reset; 1 silent without a full queue", "fail"],
        [reused, [40_000]] => ["#{calm}, 1 eof; 1 silent without a full queue", "fail"],
        [silent, nil] => ["#{calm}, 1 eof, 1 connection_reset; 2 silent with an unobserved full queue",
                          "not measured"],
        [[connection("error: tls: bad record MAC")], [40_000]] => ["#{calm}, 1 error: tls: bad record MAC", "fail"],
        [[connection("open")], nil] => ["#{calm}, 1 open", "fail"],
        [[connection("goaway", goaway: "NO_ERROR")], [40_000]] => ["#{calm}, 1 GOAWAY NO_ERROR", "fail"] }
        .each do |(ends, full), expected|
        expect(unmet("ping-flood") do |record|
          attack(record)["connections"].concat(ends)
          record["stats"]["11"]["control_queue_full_ports"] = full
          record["stats"]["12"]["control_queue_full_ports"] = [40_001, 40_002]
        end).to eq([[name, *expected]])
      end
    end

    it "lets no flood pass the control queue's limit, nor an unobserved queue" do
      queue = "control queue high-water mark (process lifetime)"
      expect(unmet("settings-flood") { |record| record["stats"]["11"]["control_queue_max"] = 1025 })
        .to eq([[queue, "1025 frames", "fail"]])
      expect(unmet("settings-flood") { |record| record["stats"]["12"]["control_queue_max"] = nil })
        .to eq([[queue, "not observed", "not measured"]])
    end

    it "judges each kind of bomb by its own refusal, and needs one of each" do
      refused = "every bomb's stream is refused"
      passing = "1 unary status 431, 1 fallback status 431, 1 grpc reset ENHANCE_YOUR_CALM"
      { bomb("unary", "status", status: 200) => "1 unary status 200",
        bomb("unary", "reset", code: "ENHANCE_YOUR_CALM") => "1 unary reset ENHANCE_YOUR_CALM",
        bomb("fallback", "reset", code: "PROTOCOL_ERROR") => "1 fallback reset PROTOCOL_ERROR",
        bomb("unary", "reset", code: "CANCEL", status: 431) => "1 unary reset CANCEL after status 431",
        bomb("grpc", "reset", code: "ENHANCE_YOUR_CALM", status: 200) =>
          "1 grpc reset ENHANCE_YOUR_CALM after status 200",
        bomb("grpc", "status", status: 431) => "1 grpc status 431" }.each do |served, observed|
        expect(unmet("hpack-bomb-frame") { |record| attack(record)["bombs"] << served })
          .to eq([[refused, "#{passing}, #{observed}", "fail"]])
      end
      expect(unmet("hpack-bomb-frame") { |record| attack(record)["bombs"].pop })
        .to eq([[refused, "1 unary status 431, 1 fallback status 431; no grpc bomb", "not measured"]])
      unanswered = bomb("unary", "timeout").merge("follow_up" => nil)
      expect(unmet("hpack-bomb-frame") { |record| attack(record)["bombs"] = [unanswered] })
        .to eq([[refused, "1 unary no verdict; no fallback or grpc bomb", "fail"],
                ["the next request on the same connection succeeds", "1 not made", "fail"]])
      expect(unmet("hpack-bomb-frame") { |record| attack(record)["bombs"] = [] }.map(&:last))
        .to eq(["not measured"] * 2)
    end

    it "needs the connection error each fatal bomb calls for, and a new connection that is served" do
      ended = "every bomb's connection ends with GOAWAY PROTOCOL_ERROR"
      followed = "a request on a new connection then succeeds"
      refused = bomb("unary", "status", status: 431, connection: connection("open"))
      expect(unmet("hpack-bomb") { |record| attack(record)["bombs"] << refused })
        .to eq([[ended, "1 GOAWAY PROTOCOL_ERROR, 1 open after status 431", "fail"]])
      other = BenchHardeningSpec.fatal_bomb("COMPRESSION_ERROR", follow_up: "no connection")
      expect(unmet("hpack-bomb") { |record| attack(record)["bombs"] = [other] })
        .to eq([[ended, "1 GOAWAY COMPRESSION_ERROR", "fail"], [followed, "1 no connection", "fail"]])
      expect(unmet("hpack-integer") { |record| attack(record)["bombs"] = [] }.map(&:last)).to eq(["not measured"] * 2)
    end

    it "needs every stalled stream released in time and only successes afterwards" do
      released = "every held stream is released after its HEADERS"
      ends = "1 status 408, 1 reset CANCEL"
      expect(unmet("stalled-bodies") { |record| attack(record)["streams"] << stream("held") })
        .to eq([[released, "1 of 3 never released, slowest release 30.1 s: #{ends}, 1 held", "fail"]])
      late = stream("goaway", released: 31_001.0, code: "NO_ERROR")
      expect(unmet("stalled-bodies") { |record| attack(record)["streams"] << late })
        .to eq([[released, "0 of 3 never released, slowest release 31.0 s: #{ends}, 1 goaway NO_ERROR", "fail"]])
      [->(windows) { windows["after_release"] = tally(0) }, ->(windows) { windows.delete("after_release") }]
        .each do |change|
        expect(unmet("stalled-bodies") { |record| change.call(windows(record)) })
          .to eq([["attacked process: sibling calls succeed after the last release", "no call after a last release",
                   "not measured"]])
      end
      expect(unmet("stalled-bodies") { |record| windows(record, 1)["after_release"] = tally(10, timeout: 10) })
        .to eq([["other process: sibling calls succeed after the last release", "0 of 10 succeeded, 10 timeout",
                 "fail"]])
    end

    it "needs held slots and refusals, not timeouts, in the default configuration" do
      held = "every slot stays held to the end of the attack window"
      refused = "sibling calls are refused, not left waiting, while every slot is held"
      passing = verdict.conditions(record("stalled-bodies", configuration: "default"))
      expect(passing.map { |one| one["condition"] }.last(2)).to eq([held, refused])
      expect(verdict.verdict(passing)).to eq("pass")
      waited = tally(4, timeout: 1, refused: { "REFUSED_STREAM" => 3 })
      expect(unmet("stalled-bodies", configuration: "default") { |record| windows(record)["held"] = waited })
        .to eq([[refused, "0 of 4 succeeded, 3 refused, 1 timeout", "fail"]])
      dropped = stream("reset", released: 9_000.0, code: "REFUSED_STREAM")
      expect(unmet("stalled-bodies", configuration: "default") { |record| attack(record)["streams"][0] = dropped })
        .to eq([[held, "1 reset REFUSED_STREAM, 1 held", "fail"]])
    end

    it "measures nothing about stalled bodies that never held every slot" do
      { "default" => 2, "recommended-tls" => 3 }.each do |configuration, conditions|
        unheld = unmet("stalled-bodies", configuration: configuration) { |record| attack(record)["full_ms"] = nil }
        expect(unheld.map { |one| one.drop(1) })
          .to eq([["the slots were never all held: 3 streams opened, 1 refused REFUSED_STREAM",
                   "not measured"]] * conditions)
      end
    end

    it "fails a socket that stays open or closes late, and an HTTP/1 head that is not answered and closed" do
      expect(unmet("idle-sockets") do |record|
        attack(record)["sockets"] = [socket("tcp", 11_001.0), socket("tls", nil)]
      end).to eq([["silent TCP sockets close", "slowest 11.0 s, 0 of 1 still open", "fail"],
                  ["silent TLS sockets close", "1 of 1 still open", "fail"],
                  ["idle HTTP/2 connections close", "no socket", "not measured"]])
      expect(unmet("http1-head-flood") do |record|
        attack(record)["connections"] << head(431, closed: false) << head(0)
      end).to eq([["every head that passes 1 MiB gets 431 and its connection is closed",
                   "1 431 and closed, 1 431 and left open, 1 no response and closed", "fail"]])
    end

    it "needs the attacked process to serve a head just under the HTTP/1 limit" do
      { { "status" => 431, "pid" => 0 } => "status 431", { "pid" => 12 } => "status 200 from process 12",
        { "status" => 0, "pid" => 0, "error" => "EOF" } => "no response (EOF)" }.each do |change, observed|
        expect(unmet("http1-head-flood") { |record| attack(record)["near_limit_head"].merge!(change) })
          .to eq([["a complete head just under 1 MiB is served", observed, "fail"]])
      end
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
      host = { "plant" => "worker", "options" => { "future_limit" => 1 } }
      runner, (environment, probe, supervisor) = run(host: host)
      expect(environment).to include("type" => "run_environment", "revision" => be_a(String))
      expect(probe).to include("type" => "probe", "verdict" => "pass", "engine" => "upstream",
                               "h2_engine" => { probe["stats"].keys.first => {
                                 "client" => "upstream", "server" => "upstream"
                               } },
                               "unsupported_options" => { "future_limit" => 1 },
                               "load_average" => be_an(Array))
      pid, stats = probe.fetch("stats").first
      expect(stats).to include("control_queue_max" => 1)
      expect(alive?(Integer(pid))).to be(false)
      expect(supervisor).to include("type" => "supervisor", "status" => "complete")
      expect(runner).to be_measured
      summary = Bench::Hardening::Summary.render(runner.results_path)
      expect(summary).to include("| idle-sockets | pass |", "`future_limit`", "observed: upstream")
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

    it "fails a probe, naming the process, when a server process runs another engine or reports none" do
      { "owned" => "owned", nil => "unreported" }.each do |engine, name|
        runner, records = run(host: { "stats" => BenchHardeningSpec.stats.merge(
          "h2_engine" => engine && { "client" => engine, "server" => engine }
        ) })
        pid, observed = records[1].fetch("h2_engine").first
        expect(observed&.fetch("server")).to eq(engine)
        expect(records[1]).to include("verdict" => "error", "error" => {
                                        "side" => "server process #{pid}", "kind" => "engine",
                                        "message" => "its HTTP/2 server role uses the #{name} engine, " \
                                                     "not the requested upstream"
                                      })
        expect(runner).not_to be_measured
      end
    end

    it "gives a probe's whole start-up one deadline" do
      deadlines = []
      allow(Bench::SideProcess).to receive(:new).and_wrap_original do |create, *arguments|
        create.call(*arguments).tap do |side|
          allow(side).to receive(:expect).and_wrap_original do |expect, event, deadline|
            deadlines << deadline if event == "prepared"
            expect.call(event, deadline)
          end
        end
      end
      started = Bench.now
      run
      expect(deadlines.size).to eq(2) # the host and the prober
      expect(deadlines.uniq).to contain_exactly(
        be_between(started, Bench.now + (Bench::Hardening::Runner::PREPARE_S * 1_000_000_000))
      )
    end
  end

  # The host process itself needs the Async bundle, so a stand-in writer
  # refuses frames here the way ControlWriter does.
  it "lists the client port of each connection that overran its control queue once" do
    answer = Struct.new(:value) { def resolved? = !value.nil? }
    resource = Struct.new(:raw)
    writer = Class.new do
      attr_writer :stopped

      define_method(:initialize) do |port|
        @queue = []
        @resource = resource.new(Struct.new(:remote_address).new(Addrinfo.tcp("127.0.0.1", port)))
      end
      define_method(:stopped?) { @stopped }
      define_method(:write) do |frame|
        next answer.new(false) if @stopped || @queue.size >= 2

        @queue << frame
        answer.new(nil)
      end
      prepend Bench::Hardening::ControlQueue
    end
    allow(Bench::Hardening::ControlQueue).to receive(:installed).and_return(:writer)
    Dir.mktmpdir do |dir|
      stats = Bench::Hardening::Stats.new(dir)
      full = writer.new(40_001)
      stopped = writer.new(40_002)
      stopped.stopped = true
      4.times { full.write(:ping) }
      stopped.write(:ping)
      stats.write
      expect(JSON.parse(File.read(File.join(dir, "#{Process.pid}.json"))))
        .to include("control_queue_max" => 2, "control_queue_full_ports" => [40_001], "h2_engine" => nil)
    end
  ensure
    Bench::Hardening::Stats.current = nil
  end

  describe "the owned engine's control queue" do
    let(:stats) { Bench::Hardening::Stats }
    let(:installed) { Bench::Hardening::ControlQueue.tap(&:install).installed }

    # As ConnectRPC::HTTP2::Model::ControlQueue, which this bundle does not have.
    def queue_class(*without)
      Class.new do
        def initialize(limit)
          @limit = limit
          @entries = []
        end

        def over_limit? = @entries.size > @limit
        def push(settled = nil, &build) = @entries << [build, settled]
        def take = @entries.shift
        without.each { |name| undef_method(name) }
      end
    end

    before do
      allow(Bench::Engine).to receive(:observed).and_return("client" => "upstream", "server" => "owned")
      Bench::Hardening::ControlQueue.instance_variable_set(:@installed, nil)
    end

    after do
      stats.current = nil
      Bench::Hardening::ControlQueue.instance_variable_set(:@installed, nil)
    end

    def written
      Dir.mktmpdir do |dir|
        stats.new(dir)
        yield
        stats.current.write
        JSON.parse(File.read(File.join(dir, "#{Process.pid}.json")))
      end
    end

    it "gives the most frames that waited at once, without the one that ends the connection" do
      queue = stub_const("ConnectRPC::HTTP2::Model::ControlQueue", queue_class)
      expect(installed).to eq(:owned)
      push = ->(one, count) { count.times { one.push { :frame } } }
      first = queue.new(3)
      seen = written do
        push[first, 2]
        first.take
        push[first, 1]
        push[queue.new(3), 1]
      end
      expect(seen).to include("control_queue_max" => 2, "control_queue_full_ports" => nil)
      expect(written { push[queue.new(3), 4] }).to include("control_queue_max" => 3)
      expect(written { push[queue.new(3), 5] }).to include("control_queue_max" => 4)
    end

    it "is not observed when the engine has no such class" do
      hide_const("ConnectRPC::HTTP2::Model::ControlQueue")
      expect(installed).to be_nil
    end

    it "is not measured when the queue cannot be observed" do
      stub_const("ConnectRPC::HTTP2::Model::ControlQueue", queue_class(:over_limit?))
      expect(installed).to be_nil
      unobserved = record("settings-flood").tap { |one| one["stats"]["11"] = written { nil } }
      condition = Bench::Hardening::Verdict.conditions(unobserved).last
      expect(condition).to include("observed" => "not observed", "result" => "not measured")
    end
  end

  it "renders a run that stopped early, with its errors and unmet conditions" do
    Dir.mktmpdir do |dir|
      failed = record("rapid-reset")
      failed["report"]["attack"]["connections"] = [connection("open")]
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

  it "runs every probe on its hosts in every configuration, and measures each within 120 s" do
    runs = Bench::Hardening::Matrix.runs
    expect(runs.map(&:id).uniq.size).to eq(81)
    expect(runs.map { |run| run.deadline_s + Bench::Hardening::Matrix::SUPERVISOR_SLACK_S }.max).to be <= 120
    expect(runs.select { |run| run.probe.id == "http1-head-flood" }.map(&:host).uniq).to eq(%w[falcon])
  end
end
