# frozen_string_literal: true

require "json"
require "open3"
require "rbconfig"
require "tmpdir"
require_relative "../bench/lib/fleet_executor"
require_relative "../bench/lib/fleet_hub"
require_relative "../bench/lib/matrix"
require_relative "../bench/lib/order"
require_relative "../bench/lib/runner"
require_relative "../bench/lib/sides"
require_relative "../bench/lib/summary"

# The self-test of the fleet runs (docs/plans/benchmarks.md, D10 and its
# "Verification map" rows). Stub sides (bench/stubs/fleet_*.rb) run as real
# processes under the real supervisor, client side, host side and
# reconciliation, with small fleets.
module BenchFleetSpec
  ROOT = File.expand_path("..", __dir__)
  ENV_CLEAN = { "RUBYOPT" => nil, "BUNDLE_GEMFILE" => nil, "BUNDLER_SETUP" => nil, "RUBYLIB" => nil }.freeze
  TIMING = Bench::Timing.new(warmup: 0.2, window: 0.6, drain: 8.0, lead: 0.5, prepare: 20.0, cleanup: 2.0)
  PAYLOAD = 64
  # The 20th server is the faulty one.
  SERVERS = 20
  CLIENTS = 6
  # One client's held streams, three to a connection.
  STREAMS = 6
  SLOT_NS = 100_000_000

  module_function

  def side(name, role, script, config, *arguments)
    Bench::SideSpec.new(name: name, role: role, command: [RbConfig.ruby, "bench/stubs/#{script}.rb", *arguments],
                        env: ENV_CLEAN, chdir: ROOT, config: config.compact)
  end

  def direct_parameters(state: "warm", fault: nil, workload: "call", keepalive: nil)
    scenario = Bench::Fleet::Scenario.new(design: "direct", workload: workload, servers: SERVERS, fault: fault,
                                          warmup: 0, window: 0)
    entry = workload == "idle" ? Bench::Matrix.fleet_idle_entry(keepalive) : Bench::Matrix.fleet_entry(state, 4)
    Bench::Fleet.parameters(scenario, entry)
  end

  def streams_parameters
    scenario = Bench::Fleet::Scenario.new(design: "direct", workload: "streams", servers: 2, fault: nil,
                                          warmup: 0, window: 0, streams: STREAMS)
    Bench::Fleet.parameters(scenario, Bench::Matrix.fleet_async_entry("streams")).merge("streams_per_connection" => 3)
  end

  def held_parameters(workload)
    scenario = Bench::Fleet::Scenario.new(design: "held", workload: workload, servers: CLIENTS, fault: nil,
                                          warmup: 0, window: 0)
    parameters = Bench::Fleet.parameters(scenario,
                                         Bench::Matrix.push_entry("async-host", workload == "idle" ? 10 : nil))
    parameters["slot_ns"] &&= SLOT_NS
    parameters
  end

  def direct_sides(work, parameters, server, client, *)
    origins = File.join(work, Bench::Fleet::ORIGINS_FILE)
    faulty = Bench::Fleet.faulty(parameters)
    [side("stub fleet server", :server, "fleet_server",
          { "servers" => parameters["servers"], "faulty" => faulty, "fault" => parameters["fault"],
            "origins_path" => origins,
            "ledger_path" => File.join(work, Bench::Reconcile::LEDGER_FILE),
            "connections_path" => File.join(work, Bench::Reconcile::CONNECTIONS_FILE), "stub_plant" => server }),
     side("stub fleet client", :client, "fleet_client",
          parameters.slice("state", "threads", "fault", "call_timeout_s", "keepalive_s", "streams",
                           "streams_per_connection")
                    .merge("payload" => PAYLOAD, "faulty" => faulty, "origins_path" => origins,
                           "records_path" => File.join(work, "client.calls"),
                           "streams_path" => File.join(work, Bench::Fleet::STREAMS_FILE), **client), *)]
  end

  def held_sides(work, parameters, host, subscriber)
    shared = parameters.slice("servers", "workload", "slot_ns", "keepalive_s")
                       .merge("payload" => PAYLOAD, "work" => work)
    [side("stub fleet host", :server, "fleet_host", shared.merge(host)),
     side("stub subscriber", :client, "fleet_subscriber", shared.merge("stub_plant" => subscriber))]
  end

  def execute(parameters, timing)
    Dir.mktmpdir("bench-fleet-") do |work|
      server, client = yield(work)
      executor = Bench::FleetExecutor.new(parameters: parameters, id: "stub", work: work, server: server,
                                          client: client, timing: timing)
      executor.execute
      executor.result
    end
  end
end

RSpec.describe "Fleet benchmarks" do
  # Runs one direct run of stub sides. server: the stub server's plant.
  # client: the stub client's config, with its "plant" or "stub_plant".
  def direct(server: nil, client: {}, timing: BenchFleetSpec::TIMING, **)
    parameters = BenchFleetSpec.direct_parameters(**)
    BenchFleetSpec.execute(parameters, timing) do |work|
      BenchFleetSpec.direct_sides(work, parameters, server, client)
    end
  end

  # Runs one run of the client that lives in a reactor, as direct does.
  def reactor(parameters = BenchFleetSpec.streams_parameters, server: nil, client: {})
    BenchFleetSpec.execute(parameters, BenchFleetSpec::TIMING) do |work|
      BenchFleetSpec.direct_sides(work, parameters, server, client, "reactor")
    end
  end

  # Runs one held run. host: the stub host's config. subscriber: a plant.
  def held(workload, host: {}, subscriber: nil, timing: BenchFleetSpec::TIMING)
    parameters = BenchFleetSpec.held_parameters(workload)
    BenchFleetSpec.execute(parameters, timing) do |work|
      BenchFleetSpec.held_sides(work, parameters, host, subscriber)
    end
  end

  def message(result) = result.dig("failure", "message").to_s
  def blamed(result) = result.dig("failure", "side")
  def figures(result) = result.dig("reconcile", "figures")

  describe "a direct broadcast reaches every server exactly once" do
    %w[warm cold per-call].each do |state|
      it "passes an unplanted #{state} run with its completion time and outcomes" do
        result = direct(state: state)
        expect(result["status"]).to eq("passed"), result.inspect
        expect(figures(result)["completion"]["count"]).to be_positive
        expect(figures(result)["last_healthy"]["median"]).to be <= figures(result)["completion"]["median"]
        expect(figures(result)["healthy_outcomes"].keys).to eq(["completed"])
      end
    end

    {
      "a skipped server" => [{ client: { "plant" => "miss" } }, /broadcast \d+ never called server 0/],
      "a server called twice" => [{ client: { "plant" => "duplicate" } }, /broadcast \d+ called server 0 2 times/],
      "a call on another server's port" => [{ server: "wrong_server" },
                                            /server 1 handled the call for server 0 in broadcast/],
      "a healthy server that fails" => [{ server: "healthy_fails" },
                                        /healthy server 0 failed in broadcast \d+: failed .*stub status "500"/],
      "a refusing server that answers" => [{ server: "faulty_answers", fault: "refused" },
                                           /refused server 19 handled a call/],
      "a silent server that answers" => [{ server: "faulty_answers", fault: "silent" },
                                         /silent server 19 handled a call/],
      "a silent server that refuses" => [{ server: "faulty_refuses", fault: "silent" },
                                         /silent server 19 ended in broadcast 1 as refused/]
    }.each do |plant, (options, expected)|
      it "fails #{plant} and names it" do
        result = direct(**options)
        expect(result["status"]).to eq("failed")
        expect(message(result)).to match(expected)
      end
    end

    it "passes a refusing fleet whose faulty calls all fail as refused" do
      result = direct(fault: "refused")
      expect(result["status"]).to eq("passed"), result.inspect
      expect(figures(result)["faulty_outcomes"].keys).to eq(["refused"])
    end

    it "counts a broadcast that starts in the window and ends after it" do
      result = direct(fault: "silent")
      expect(result["status"]).to eq("passed"), result.inspect
      expect(figures(result)["completion"]["count"]).to eq(1)
      expect(figures(result)["completion"]["median"]).to be > BenchFleetSpec::TIMING.window * 1e9
      expect(figures(result)["last_healthy"]["median"]).to be < BenchFleetSpec::TIMING.window * 1e9
      expect(figures(result)["faulty_outcomes"]).to eq("timed_out" => 1)
    end

    # hyper ends a pooled call with the shared dial's timeout, which no stub
    # reproduces, so these records are written out.
    it "accepts a dial timeout only from a pooled call that joined an earlier call's dial" do
      second = 1_000_000_000
      outcome = lambda do |state, earlier|
        parameters = BenchFleetSpec.direct_parameters(state: state, fault: "silent")
        joined = Bench::Ledger::Call.new(Bench::Fleet.call_id(9, 19), 0, 19.5 * second, 20 * second, 0,
                                         :connect_timed_out)
        first = Bench::Ledger::Call.new(Bench::Fleet.call_id(1, 19), 0, earlier * second, (earlier + 1) * second, 0,
                                        :timed_out)
        reconcile = Bench::FleetDirectReconcile.new(parameters, Bench::Schedule.new(0, 0, 20 * second), {},
                                                    calls: [first, joined], entries: [], connections: [])
        reconcile.call
        reconcile.failures.grep(/silent server 19 ended in broadcast 9 as connect_timed_out/).size
      end
      expect(outcome.call("warm", 10)).to eq(0)
      expect(outcome.call("warm", 13)).to eq(1)
      expect(outcome.call("per-call", 10)).to eq(1)
    end
  end

  describe "a direct fleet has the intended connections" do
    {
      "an extra connection to one server" => [{ client: { "plant" => "extra_connection" } },
                                              /server 0 accepted 2 connection\(s\) in a warm run/],
      "an extra connection beside per-call ones" => [{ state: "per-call", client: { "plant" => "extra_connection" } },
                                                     /server 0 accepted \d+ connection\(s\) for \d+ per-call call/],
      "a warm run that dials in its window" => [{ client: { "stub_plant" => "redial" } },
                                                /server 0 accepted 2 connection\(s\) in a warm run/],
      "a warm connection without a priming call" => [{ client: { "stub_plant" => "skip_priming" } },
                                                     /the priming never called server 0/],
      "a cold call on a reused connection" => [{ state: "cold", client: { "stub_plant" => "reuse" } },
                                               /server 0 accepted 1 connection\(s\) for \d+ cold call/],
      "calls on another server's connection" => [{ server: "foreign_connection" },
                                                 /server 0 handled a call in .* on a connection of server 1/]
    }.each do |plant, (options, expected)|
      it "fails #{plant} and names it" do
        result = direct(**options)
        expect(result["status"]).to eq("failed")
        expect(message(result)).to match(expected)
      end
    end

    %w[warm cold per-call idle].each do |state|
      it "fails a server whose calls name no known connection (#{state})" do
        result = direct(server: "unknown_connection", **(state == "idle" ? { workload: "idle" } : { state: state }))
        expect(message(result))
          .to match(/server side: server 0 handled a call in .* on connection 0, which no server accepted/)
      end
    end

    it "fails an idle fleet that loses a connection and names it" do
      result = direct(server: "drop_connection", workload: "idle")
      expect(result["status"]).to eq("failed")
      expect(result.dig("reconcile", "failures"))
        .to include(/server side: 19 open connections at .* expected 20/,
                    "server 2 lost its connection before the window ended")
    end

    it "names the connection that completed no priming call beside the missing call" do
      result = direct(client: { "stub_plant" => "skip_priming" })
      expect(result.dig("reconcile", "failures"))
        .to include(/server 0 was called in broadcast 1 on a connection that completed no priming call/)
    end

    it "requires traffic on every idle connection with keepalive on, and on none without it" do
      [nil, 10].each do |keepalive|
        result = direct(workload: "idle", keepalive: keepalive)
        expect(result["status"]).to eq("passed"), result.inspect
      end
      parameters = BenchFleetSpec.direct_parameters(workload: "idle", keepalive: 10)
      result = BenchFleetSpec.execute(parameters, BenchFleetSpec::TIMING) do |work|
        server, client = BenchFleetSpec.direct_sides(work, parameters, nil, {})
        [server, client.with(config: client.config.except("keepalive_s"))]
      end
      expect(message(result)).to match(/no bytes arrived on the connection of server 0 .* keepalive on/)
    end
  end

  describe "one client's held streams stay open and silent" do
    it "passes an unplanted run with every stream opened, messaged and cancelled once" do
      result = reactor
      expect(result["status"]).to eq("passed"), result.inspect
      expect(result["reconcile"]).to include("accepted" => 2, "streams" => 6, "ledger_entries" => 6, "figures" => {})
      expect(result.dig("sides", "client", "samples")).to all(include("streams" => 6))
    end

    {
      "a missing stream" => [{ client: { "plant" => "miss" } }, "the client opened no stream 0"],
      "an extra stream" => [{ client: { "stub_plant" => "extra_stream" } },
                            "the client opened stream 6, which is not in the fleet"],
      "a stream opened twice" => [{ client: { "stub_plant" => "repeat_stream" } },
                                  "the client opened stream 0 2 times"],
      "more streams on a connection than the server allows" => [
        { client: { "stub_plant" => "crowd" } }, "server 0 got 4 streams on one connection, over its limit of 3"
      ],
      "two connections to one server" => [{ client: { "plant" => "extra_connection" } },
                                          "server 0 accepted 2 connection(s), expected 1"],
      "a stream the client saw end early" => [{ client: { "stub_plant" => "early_end" } },
                                              /\Astream 0 ended .* before the window did \(unavailable: planted\)/],
      "a stream the server saw end early" => [{ server: "end_stream" },
                                              /\Aserver side: stream 0 on server 0 ended .* before the window did/],
      "a server whose open streams fall short" => [{ server: "end_stream" }, /\Aserver side: 5 open streams at/],
      "a stream the cancellation did not end for the client" => [
        { client: { "stub_plant" => "keep_stream" } }, "stream 0 did not end after the client cancelled it"
      ],
      "a stream the cancellation did not end on the server" => [
        { server: "keep_stream" }, "server side: stream 0 was still open on server 0 after the client cancelled it"
      ],
      "bytes in the window" => [{ client: { "stub_plant" => "chatter" } },
                                /\Abytes arrived on the connection of server 0 .* keepalive off/]
    }.each do |plant, (options, expected)|
      it "fails #{plant} and names it" do
        result = reactor(**options)
        expect(result["status"]).to eq("failed")
        expect(result.dig("reconcile", "failures")).to include(expected)
      end
    end

    it "holds idle connections from the same reactor, one per server" do
      parameters = BenchFleetSpec.direct_parameters(workload: "idle")
      result = reactor(parameters)
      expect(result["status"]).to eq("passed"), result.inspect
      expect(result.dig("reconcile", "accepted")).to eq(BenchFleetSpec::SERVERS)
      expect(message(reactor(parameters, client: { "plant" => "extra_connection" })))
        .to match(/server 0 accepted 2 connection\(s\) in a idle run/)
    end
  end

  describe "a held push reaches every target exactly once" do
    %w[broadcast one idle reconnect].each do |workload|
      it "passes an unplanted #{workload} run" do
        result = held(workload)
        expect(result["status"]).to eq("passed"), result.inspect
        figure = { "broadcast" => "completion", "one" => "lateness", "reconnect" => "reconnect" }[workload]
        expect(figures(result)[figure]["count"]).to be_positive if figure
        expect(figures(result)).to eq({}) if workload == "idle"
      end
    end

    {
      "a target both sides leave out" => ["broadcast", { "plant" => "miss" }, nil,
                                          /server side: the host queued no push \d+ for client 0/, "stub fleet host"],
      "a push sent twice" => ["broadcast", { "plant" => "duplicate" }, nil,
                              /server side: the host queued push \d+ for client 0 more than once/, "stub fleet host"],
      "a push one client misses" => ["broadcast", {}, "lose",
                                     /the subscriber received no push \d+ for client \d/, "stub subscriber"],
      "a push out of order" => ["broadcast", { "stub_plant" => "reorder" }, nil,
                                /the host queued push \d+ before push \d+ for client 0/, "stub fleet host"],
      "a push to a client that is no target" => ["one", { "stub_plant" => "stray" }, nil,
                                                 /queued push \d+ for client \d, which was no target of it/,
                                                 "stub fleet host"],
      "a whole broadcast missing from both sides" => ["broadcast", { "stub_plant" => "skip_slot" }, nil,
                                                      /the host published no push \d+/, "stub fleet host"],
      "a duplicate after the last push" => ["broadcast", { "stub_plant" => "trailing_duplicate" }, nil,
                                            /the host queued push \d+ for client 0 more than once/, "stub fleet host"],
      "pushes queued again under an unknown generation" => [
        "broadcast", { "stub_plant" => "foreign_generation" }, nil,
        /the host queued push 1 for client 0 \(generation 2\), which is not in the fleet/, "stub fleet host"
      ],
      "pushes received again under an unknown generation" => [
        "broadcast", {}, "foreign_generation",
        /the subscriber received push 1 for client 0 \(generation 2\), which is not in the fleet/, "stub subscriber"
      ],
      "a confirming broadcast one client misses" => ["reconnect", { "plant" => "miss" }, nil,
                                                     /the host queued no push \d+ for client 0/, "stub fleet host"]
    }.each do |plant, (workload, host, subscriber, expected, side)|
      it "fails #{plant} and names it" do
        result = held(workload, host: host, subscriber: subscriber)
        expect(result["status"]).to eq("failed")
        expect([message(result), blamed(result)]).to match([expected, side])
      end
    end
  end

  describe "a held fleet has the intended streams" do
    {
      "one stream too few" => ["broadcast", "missing_stream", /opened no stream for client 5/],
      "an extra stream" => ["broadcast", "extra_stream", /opened a stream for client 6 .* not in the fleet/],
      "one client with two streams while another has none" => ["idle", "double_stream",
                                                               /opened no stream for client 1/],
      "a second connection for one stream" => ["broadcast", "shared_dial",
                                               /client 0's stream \(generation 1\) dialed 2 connections/],
      "a stream without a hello" => ["idle", "no_hello", /client 0's stream \(generation 1\) has no hello/],
      "an idle fleet that loses a connection" => ["idle", "drop_stream", /client 2's stream .* did not read/]
    }.each do |plant, (workload, subscriber, expected)|
      it "fails #{plant} and names it" do
        result = held(workload, subscriber: subscriber)
        expect(result["status"]).to eq("failed")
        expect(message(result)).to match(expected)
      end
    end

    it "counts clients apart from streams at every sample on both sides" do
      failures = held("idle", subscriber: "double_stream").dig("reconcile", "failures")
      expect(failures).to include(/\A5 clients at .* expected 6/, /server side: 5 clients at .* expected 6/)
      expect(failures.grep(/\d streams at/)).to eq([])
    end

    it "requires keepalive traffic on every idle stream" do
      result = held("idle", host: { "stub_plant" => "no_traffic" })
      expect(message(result)).to match(/no bytes arrived on the connection of client 0 .* keepalive on/)
    end

    it "keeps a new generation registered when the old one is cleaned up late" do
      hub = Bench::FleetHub.new
      old = hub.register(3, 1)
      current = hub.register(3, 2)
      expect(hub.wait_for_only(2, 0)).to eq(1)
      hub.remove(old)
      expect(hub.find(3, 2)).to equal(current)
      expect([hub.counts, hub.wait_for_only(2, 0)]).to eq([[1, 1], 0])
    end
  end

  describe "held timing" do
    it "fails a broadcast that starts before the previous one has reached every client" do
      expect(message(held("broadcast", host: { "stub_plant" => "slow" })))
        .to match(/push \d+ started before push \d+ had reached client 0/)
    end

    it "publishes late after a stall, reports the lateness and skips no slot" do
      result = held("one", host: { "stub_plant" => "stall" })
      expect(result["status"]).to eq("passed"), result.inspect
      expect(figures(result)["lateness"]).to include("count" => 6, "max" => be >= 250_000_000)
      expect(figures(result)["latency"]["max"]).to be < 100_000_000
    end

    it "fails a receipt that precedes its publication" do
      expect(message(held("broadcast", host: { "stub_plant" => "early" })))
        .to match(/client \d received push \d+ \d+ ns before the host published it/)
    end

    it "fails a reconnect cycle without its confirming broadcast" do
      expect(message(held("reconnect", host: { "stub_plant" => "no_confirm" })))
        .to match(/the reconnect to generation 2 has no confirming broadcast/)
    end

    it "fails a confirming broadcast that was recorded without its time" do
      expect(message(held("reconnect", host: { "stub_plant" => "untimed_confirm" })))
        .to match(/server side: the confirming broadcast of the reconnect to generation 2 has no time/)
    end

    {
      "early_connected" => /\Athe reconnect to generation 2 connected -1000000 ns after its start/,
      "late_connected" => /\Athe reconnect to generation \d+ connected at \d+, but its last hello arrived at \d+/,
      "overlap" => /\Athe reconnect to generation \d+ started 1 ns before the previous one ended/,
      "early_dial" => /\Aclient 5 dialed or had its hello outside the reconnect to generation \d+/,
      "late_dial" => /\Aclient 5's stream \(generation \d+\) had its hello before it dialed/,
      "late_hello" => /\Aserver side: the reconnect to generation \d+ was confirmed -\d+ ns after its last hello/,
      "late_receipt" => /\Aclient \d received the confirming broadcast after the reconnect to generation \d+ had ended/,
      "early_end" => /\Aclient 0's stream \(generation 1\) ended before the reconnect dropped it/
    }.each do |plant, expected|
      it "fails a reconnect whose times do not hold together (#{plant})" do
        expect(message(held("reconnect", subscriber: plant))).to match(expected)
      end
    end
  end

  describe "the fleet matrix" do
    let(:limits) do
      { "nofile_soft" => 4096, "somaxconn" => 4096, "ruby_somaxconn" => 4096 }
    end

    def plan_inventory
      calls = %w[warm cold per-call].product([8, 32, 64]).map { |state, threads| "hyper-#{state}-t#{threads}" }
      hosts = %w[async-host falcon-h2]
      [100, 500, 1000].each_with_object({}) do |size, groups|
        largest = size == 1000
        refused = largest ? %w[hyper-warm-t32 hyper-per-call-t32] : %w[hyper-warm-t32]
        silent = largest ? %w[hyper-warm-t32 hyper-warm-t8 hyper-warm-t64 hyper-per-call-t32] : %w[hyper-warm-t32]
        pair = ->(*pairs) { largest ? pairs : [] }
        groups.merge!(
          "fleet-call-n#{size}" => [calls, 10.0, pair.call(%w[hyper-warm-t32 hyper-per-call-t32],
                                                           %w[hyper-warm-t8 hyper-warm-t64])],
          "fleet-refused-n#{size}" => [refused, 10.0, []],
          "fleet-silent-n#{size}" => [silent, 20.0, pair.call(%w[hyper-warm-t8 hyper-warm-t64])],
          "fleet-idle-n#{size}" => [%w[hyper-idle hyper-idle-keepalive async-idle], 20.0, []],
          "fleet-streams-n#{size}" => [%w[async-streams], 20.0, []],
          "push-broadcast-n#{size}" => [hosts, 10.0, pair.call(hosts)], "push-one-n#{size}" => [hosts, 10.0, []],
          "push-idle-n#{size}" => [hosts, 20.0, []], "push-reconnect-n#{size}" => [hosts, 20.0, pair.call(hosts)]
        )
      end
    end

    it "lists the exact inventory, its 73 runs a round and its 10 primary comparisons" do
      matrix = Bench::Matrix.fleet.to_h do |group|
        [group.id, [group.entries.map(&:id), group.fleet.window, group.pairs]]
      end
      expect(matrix).to eq(plan_inventory)
      expect(Bench::Matrix.fleet.map { |group| [group.protocol, group.payload, group.yjit, group.fleet.warmup] }.uniq)
        .to eq([["connect", "1k", false, 3.0]])
      expect(Bench::Matrix.select(["fleet"])).to eq(Bench::Matrix.fleet)
      expect(Bench::Matrix.select(["all"])).to include(*Bench::Matrix.fleet)
      output, status = Open3.capture2e(BenchFleetSpec::ENV_CLEAN, RbConfig.ruby, "scripts/bench.rb", "--list",
                                       chdir: BenchFleetSpec::ROOT)
      expect(status.success?).to be(true), output
      expect(output[/Fleet matrix.*/m]).to include("73 runs per round", "10 primary comparisons across 2 Rubies",
                                                   "5 per Ruby")
    end

    it "gives each entry its own connection state, threads and keepalive" do
      settings = lambda do |group, entry, *keys|
        found = Bench::Matrix.find(group)
        Bench::Fleet.parameters(found.fleet, found.entries.find { |candidate| candidate.id == entry })
                    .values_at(*keys)
      end
      direct = %w[state threads keepalive_s call_timeout_s fault]
      expect(settings.call("fleet-call-n500", "hyper-cold-t64", *direct)).to eq(["cold", 64, nil, 30.0, nil])
      expect(settings.call("fleet-silent-n1000", "hyper-per-call-t32", *direct))
        .to eq(["per-call", 32, nil, 1.0, "silent"])
      expect(settings.call("fleet-idle-n100", "hyper-idle", *direct)).to eq(["idle", nil, nil, 30.0, nil])
      expect(settings.call("fleet-idle-n100", "hyper-idle-keepalive", *direct)).to eq(["idle", nil, 10.0, 30.0, nil])
      streams = %w[servers streams streams_per_connection state keepalive_s]
      expect(settings.call("fleet-streams-n500", "async-streams", *streams)).to eq([5, 500, 100, "streams", nil])
      expect(settings.call("fleet-idle-n500", "async-idle", *streams)).to eq([500, nil, nil, "idle", nil])
      held = %w[servers slot_ns keepalive_s max_requests max_connections]
      expect(settings.call("push-one-n100", "falcon-h2", *held)).to eq([100, 10_000_000, nil, 4096, 4096])
      expect(settings.call("push-idle-n1000", "async-host", *held)).to eq([1000, nil, 10.0, 4096, 4096])
      faulty = Bench::Fleet.faulty("fault" => "silent", "servers" => 1000)
      expect([faulty.size, faulty.first(2), faulty.last]).to eq([50, [19, 39], 999])
    end

    it "repeats the schedule's slots through the warm-up and none after the window" do
      schedule = Bench::Schedule.new(1_000, 4_300, 6_300)
      expect(Bench::Fleet.slots(schedule, 1_000)).to eq([1_800, 2_800, 3_800, 4_800, 5_800])
      expect(Bench::Fleet.slots(schedule, nil)).to eq([])
    end

    it "refuses a fleet this machine's limits or the window cannot hold" do
      refusals = lambda do |id, window: nil, **change|
        Bench::Fleet.refusals([Bench::Matrix.find(id)], limits.merge(change.transform_keys(&:to_s)), window: window)
      end
      expect(refusals.call("fleet-call-n1000")).to eq([])
      expect(refusals.call("fleet-call-n1000", nofile_soft: 2511))
        .to eq(["fleet-call-n1000: RLIMIT_NOFILE is 2511, a fleet of 1000 needs 2512"])
      expect(refusals.call("push-reconnect-n500", somaxconn: 499, ruby_somaxconn: 128))
        .to eq(["push-reconnect-n500: net.core.somaxconn is 499, a mass reconnect needs 500",
                "push-reconnect-n500: Socket::SOMAXCONN is 128, a mass reconnect needs 500"])
      expect(refusals.call("push-broadcast-n500", somaxconn: 128)).to eq([])
      expect(refusals.call("push-idle-n100", window: 10.0)).to match([/holds no round of PINGs/])
      expect(refusals.call("push-idle-n100")).to eq([])
      # Slots fall half an interval into the window, which excludes its end.
      expect(refusals.call("push-broadcast-n100", window: 0.5))
        .to eq(["push-broadcast-n100: a window of 0.5 s holds no push, the first is due after 0.5 s"])
      expect(refusals.call("push-one-n100", window: 0.005))
        .to eq(["push-one-n100: a window of 0.005 s holds no push, the first is due after 0.005 s"])
      expect(refusals.call("push-broadcast-n100", window: 0.6)).to eq([])
      expect(refusals.call("push-one-n100", window: 0.006)).to eq([])
      expect(refusals.call("warm-connect-1k-c8", nofile_soft: 1)).to eq([])
    end
  end

  describe "the real sides" do
    def sides(**)
      certificates = { ca_file: "ca", cert_file: "cert", key_file: "key" }
      Bench::Sides.new(ruby: RUBY_VERSION, certificates: certificates, **)
    end

    it "pins a direct run's Go fleet and Ruby client, and a held run's Ruby host and Go subscriber" do
      pinned = sides(cpus: { client: "1", server: "2", driver: "3" })
      commands = %w[fleet-call-n100 push-one-n100].map do |id|
        group = Bench::Matrix.find(id)
        pinned.run(group, group.entries.first, work: "/w").map { |side| side.command.values_at(2, -2, -1) }
      end
      expect(commands).to eq([[["2", Bench::Sides::PEER, "fleet"], %w[1 bench fleet_client]],
                              [%w[2 bench fleet_host], ["3", Bench::Sides::PEER, "subscribe"]]])
    end

    it "runs the Async memory entries under connectrpc-async, held to the requested engine" do
      engines = %w[fleet-idle-n100 fleet-streams-n100].to_h do |id|
        group = Bench::Matrix.find(id)
        [id, group.entries.to_h do |entry|
          server, client = sides.run(group, entry, work: "/w")
          [entry.id, [client.command.last(2), client.engine, server.config["max_streams"]]]
        end]
      end
      hyper = [%w[bench fleet_client], nil, nil]
      expect(engines).to eq(
        "fleet-idle-n100" => { "hyper-idle" => hyper, "hyper-idle-keepalive" => hyper,
                               "async-idle" => [%w[bench fleet_async_client], { "client" => "upstream" }, nil] },
        "fleet-streams-n100" => { "async-streams" => [%w[bench fleet_async_client], { "client" => "upstream" }, 100] }
      )
    end

    it "plants each fault in the side that takes it and reports every run none reaches" do
      unplanted = lambda do |role, kind, *ids|
        sides(plants: { role => kind }).unplanted(ids.map { |id| Bench::Matrix.find(id) })
      end
      held = %w[push-broadcast-n100 push-one-n100 push-reconnect-n100]
      expect(unplanted.call(:server, "miss", *held) + unplanted.call(:server, "duplicate", *held)).to eq([])
      expect(unplanted.call(:driver, "missing_stream", *held, "push-idle-n100")).to eq([])
      expect(unplanted.call(:client, "miss", "fleet-call-n100", "fleet-silent-n100")).to eq([])
      expect(unplanted.call(:client, "extra_connection", "fleet-call-n100", "fleet-idle-n100")).to eq([])
      expect(unplanted.call(:client, "miss", "push-one-n100", "fleet-idle-n100", "warm-connect-1k-c8").map do |line|
        line[/\A[^ ]+ no \w+ side/]
      end).to eq(["push-one-n100: no client side", "fleet-idle-n100: no client side",
                  "warm-connect-1k-c8: no client side"])
      expect(unplanted.call(:server, "miss", "push-idle-n100", "fleet-call-n100", "host-connect-1k-c1").size).to eq(3)
      expect(unplanted.call(:driver, "missing_stream", "host-connect-1k-c1").size).to eq(1)
    end

    it "rejects such a selection on the command line before anything starts" do
      arguments = %w[--rounds 1 --label spec-fleet-plant --plant server=miss push-one-n100 push-idle-n100]
      output, status = Open3.capture2e(BenchFleetSpec::ENV_CLEAN, RbConfig.ruby, "scripts/bench.rb", *arguments,
                                       chdir: BenchFleetSpec::ROOT)
      expect(status.success?).to be(false)
      expect(output).to include("push-idle-n100: no server side takes server=miss in async-host, falcon-h2")
      expect(output).not_to include("Writing ")
    end
  end

  describe "fleet results" do
    around { |example| Dir.mktmpdir("bench-fleet-results-") { |dir| @dir = dir and example.run } }

    let(:path) { File.join(@dir, "results.jsonl") }

    # Runs one small held group through the real Runner with stub sides.
    def run_group(slot_ns)
      allow(Bench::Fleet).to receive(:parameters).and_wrap_original do |original, *arguments|
        original.call(*arguments).merge("slot_ns" => slot_ns)
      end
      group = Bench::Matrix.fleet_group("push-one", :push_one, "held", "one", BenchFleetSpec::CLIENTS,
                                        [Bench::Matrix.push_entry("async-host")])
      stubs = Object.new
      stubs.define_singleton_method(:run) do |selected, entry, work:, **|
        BenchFleetSpec.held_sides(work, Bench::Fleet.parameters(selected.fleet, entry), {}, nil)
      end
      Bench::Runner.new(groups: [group], sides: stubs, out: @dir, settings: {}, timing: BenchFleetSpec::TIMING,
                        rounds: 1, log: nil, fleet_timing: { warmup: 0.2, window: 0.6 }).run
      File.readlines(path).map { |line| JSON.parse(line) }
    end

    it "keeps a record's size independent of the pushes, with no path or host name in it" do
      sizes = [50_000_000, 5_000_000].map do |slot_ns|
        records = run_group(slot_ns)
        run = records.find { |record| record["type"] == "run" }
        expect(run).to include("status" => "passed", "fleet" => include("servers" => BenchFleetSpec::CLIENTS))
        expect(run["reconcile"]["pushes"]).to be >= 800_000_000 / slot_ns
        text = File.read(path)
        expect(text).not_to include(BenchFleetSpec::ROOT)
        expect(text).not_to include(@dir)
        expect(text).not_to include(Socket.gethostname)
        # A histogram is bounded by its buckets, not by a fixed size.
        run["reconcile"]["figures"].delete("latency")
        JSON.generate(run).size
      end
      expect(sizes.last).to be_within(60).of(sizes.first)
    end

    # rounds of one entry's runs: figures of its reconciliation, and the
    # Ruby side's RSS growth.
    def recorded(group, entry, figures: {}, growth: 0, rounds: 5, failed: nil)
      kind = entry.kind == :host ? "host" : "client"
      ruby = entry.kind == :host ? "server" : "client"
      (1..rounds).flat_map do |round|
        common = { "group" => group.id, "entry" => entry.id, "round" => round, "position" => 1 }
        values = figures.transform_values { |value| { "median" => value + round, "max" => value + 9, "count" => 4 } }
        run = { "type" => "run", "kind" => kind, "status" => round == failed ? "failed" : "passed",
                "fleet" => Bench::Fleet.parameters(group.fleet, entry), "elapsed_s" => 15.0,
                "schedule" => { "warmup_start" => 0, "window_start" => 3_000_000_000, "window_end" => 13_000_000_000 },
                "reconcile" => { "evidence" => "exactly-once", "status" => "passed", "accepted" => 1,
                                 "opened_in_window" => 0, "figures" => values } }
        samples = [{ "rss_kb" => 50_000 + growth, "open_files" => 1010 }]
        measured = { "quiescent_rss_kb" => 50_000, "samples" => samples, "cpu" => { "utilization" => 0.5 } }
        [common.merge(run), common.merge(measured, "type" => "side", "role" => ruby),
         common.merge("type" => "side", "role" => (%w[client server] - [ruby]).first, "samples" => [],
                      "cpu" => { "utilization" => 0.25 })]
      end
    end

    def render(recorded_groups)
      lines = [{ "type" => "run_environment", "dirty" => false, "settings" => {},
                 "limits" => { "nofile_soft" => 4096, "somaxconn" => 4096 } }]
      recorded_groups.each do |group, runs|
        failed = runs.any? { |run| run["status"] == "failed" }
        lines << { "type" => "group", "group" => group.id, "kind" => group.kind.to_s, "rounds" => 5,
                   "status" => failed ? "failed" : "passed", "primary" => group.primary, "pairs" => group.pairs }
        lines.concat(runs)
      end
      File.write(path, lines.map { |line| "#{JSON.generate(line)}\n" }.join)
      Bench::Summary.render(path)
    end

    it "renders completion and reconnect times with the lower variant named, and idle memory per server" do
      ms = 1_000_000
      groups = %w[push-broadcast-n1000 push-reconnect-n1000].zip(%w[completion reconnect]).to_h do |id, figure|
        group = Bench::Matrix.find(id)
        runs = group.entries.zip([200 * ms, 100 * ms]).flat_map do |entry, value|
          recorded(group, entry, figures: { figure => value })
        end
        [group, runs]
      end
      { 100 => 10_000, 500 => 49_000, 1000 => 100_000 }.each do |size, growth|
        group = Bench::Matrix.find("fleet-idle-n#{size}")
        groups[group] = group.entries.flat_map { |entry| recorded(group, entry, growth: growth) }
      end
      { 100 => 5_000, 500 => 9_000, 1000 => 14_000 }.each do |size, growth|
        group = Bench::Matrix.find("fleet-streams-n#{size}")
        groups[group] = recorded(group, group.entries.first, growth: growth)
      end
      summary = render(groups)
      expect(summary).to include(
        "and the fleet groups 10", "RLIMIT_NOFILE 4096",
        "| push-broadcast-n1000 | broadcast completion time | async-host 200.0 ms [200.0-200.0] (n=5) | " \
        "falcon-h2 100.0 ms [100.0-100.0] (n=5) | ranges do not overlap: falcon-h2 lower by 50.0% (medians) |",
        "| push-reconnect-n1000 | time until every client is back | async-host 200.0 ms",
        "| direct, idle | hyper-idle | 10000 kB | 49000 kB | 100000 kB | 50000 kB | 100.0 kB |",
        "| direct, idle | async-idle | 10000 kB |", "Memory per held stream",
        "Line at 500 | Per stream |",
        "| direct, held streams | async-streams | 5000 kB | 9000 kB | 14000 kB | 9000 kB | 10.0 kB |",
        "1000 streams held to 10 servers; warm-up 3.0 s",
        "1000 servers; warm-up 3.0 s, window 10.0 s."
      )
    end

    it "yields no comparison and no memory figure from a group with a failed run" do
      group = Bench::Matrix.find("push-broadcast-n1000")
      failing = [1, nil].zip(group.entries, [200_000_000, 100_000_000]).flat_map do |failed, entry, value|
        recorded(group, entry, figures: { "completion" => value }, failed: failed)
      end
      idle = [100, 1000].to_h do |size|
        sized = Bench::Matrix.find("push-idle-n#{size}")
        [sized, sized.entries.flat_map { |entry| recorded(sized, entry, growth: size, failed: size == 100 ? 2 : nil) }]
      end
      summary = render({ group => failing, **idle })
      expect(summary).to match(/push-broadcast-n1000 .* no claim: the group failed or is incomplete/)
      expect(summary).not_to include("ranges do not overlap:")
      expect(summary).to include("| held, idle | async-host | missing | missing | 1000 kB | missing | no claim |")
    end
  end
end
