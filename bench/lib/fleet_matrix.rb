# frozen_string_literal: true

require_relative "fleet"

module Bench
  # The fleet groups (docs/plans/benchmarks.md, D10): one Ruby process that
  # pushes to 100, 500 or 1,000 servers, by a unary call to each or down a
  # server stream each one holds. Two entries measure the memory of
  # connectrpc-async's client instead, for the HTTP/2 engine gate
  # (docs/plans/http2-engine.md, D8), and are compared only between engines.
  # All are Connect over TLS with 1 KiB messages, with no Go references.
  module Matrix
    FLEET_SIZES = [100, 500, 1000].freeze
    FLEET_HOSTS = %w[async-host falcon-h2].freeze
    FLEET_WARMUP = 3.0
    FLEET_WINDOW = 10.0
    # Silent servers, idle fleets and mass reconnects have slower events.
    FLEET_LONG_WINDOW = 20.0
    FLEET_KIND_LABELS = {
      fleet_call: "direct broadcasts", fleet_refused: "direct, refusing servers",
      fleet_silent: "direct, silent servers", fleet_idle: "direct, idle",
      fleet_streams: "direct, held streams",
      push_broadcast: "held, broadcasts", push_one: "held, one client", push_idle: "held, idle",
      push_reconnect: "held, mass reconnect"
    }.freeze

    module_function

    # A direct entry: hyper in one connection state at one thread count.
    # state: "warm" and "cold" pool connections, "per-call" opens one each.
    def fleet_entry(state, threads)
      per_call = state == "per-call"
      Entry.new(id: "hyper-#{state}-t#{threads}", kind: :client, variant: per_call ? "hyper-per-call" : "hyper-pooled",
                tls: true, http: "2", connections: per_call ? :per_call : :pooled, patched: false,
                state: state, threads: threads)
    end

    def fleet_idle_entry(keepalive)
      Entry.new(id: keepalive ? "hyper-idle-keepalive" : "hyper-idle", kind: :client, variant: "hyper-pooled",
                tls: true, http: "2", connections: :pooled, patched: false, state: "idle", keepalive: keepalive)
    end

    # One Async Transport per server, all in one reactor. state: "idle" or
    # "streams".
    def fleet_async_entry(state)
      Entry.new(id: "async-#{state}", kind: :client, variant: "async-transport", tls: true, http: "2",
                connections: :pooled, patched: false, state: state)
    end

    def push_entry(host, keepalive = nil)
      Entry.new(id: host, kind: :host, variant: host, tls: true, http: "2", connections: :pooled, patched: false,
                keepalive: keepalive)
    end

    def fleet_group(id, kind, design, workload, servers, entries, fault: nil, window: FLEET_WINDOW, pairs: [],
                    streams: nil)
      scenario = Fleet::Scenario.new(design: design, workload: workload, servers: servers, fault: fault,
                                     warmup: FLEET_WARMUP, window: window, streams: streams)
      group(id: "#{id}-n#{streams || servers}", kind: kind, protocol: "connect", payload: "1k", concurrency: nil,
            loop: :fleet, rule: :fleet, entries: entries, primary: !pairs.empty?, pairs: pairs, fleet: scenario)
    end

    # Primary comparisons exist only at the largest fleet.
    def fleet_pairs(servers, *pairs) = servers == FLEET_SIZES.last ? pairs : []

    def fleet_direct_groups
      FLEET_SIZES.map do |servers|
        entries = %w[warm cold per-call].product([8, 32, 64]).map { |state, threads| fleet_entry(state, threads) }
        fleet_group("fleet-call", :fleet_call, "direct", "call", servers, entries,
                    pairs: fleet_pairs(servers, %w[hyper-warm-t32 hyper-per-call-t32],
                                       %w[hyper-warm-t8 hyper-warm-t64]))
      end
    end

    # Fault runs use pooled connections at 32 threads; the largest fleet adds
    # per-call connections, and against silent servers the thread counts.
    def fleet_fault_groups
      largest = { "refused" => [["per-call", 32]], "silent" => [["warm", 8], ["warm", 64], ["per-call", 32]] }
      windows = { "refused" => FLEET_WINDOW, "silent" => FLEET_LONG_WINDOW }
      largest.keys.product(FLEET_SIZES).map do |fault, servers|
        cells = [["warm", 32], *(largest.fetch(fault) if servers == FLEET_SIZES.last)]
        pairs = fault == "silent" ? fleet_pairs(servers, %w[hyper-warm-t8 hyper-warm-t64]) : []
        fleet_group("fleet-#{fault}", :"fleet_#{fault}", "direct", "call", servers,
                    cells.map { |state, threads| fleet_entry(state, threads) },
                    fault: fault, window: windows.fetch(fault), pairs: pairs)
      end
    end

    def fleet_idle_groups
      FLEET_SIZES.map do |servers|
        fleet_group("fleet-idle", :fleet_idle, "direct", "idle", servers,
                    [fleet_idle_entry(nil), fleet_idle_entry(Fleet::KEEPALIVE_S), fleet_async_entry("idle")],
                    window: FLEET_LONG_WINDOW)
      end
    end

    def fleet_streams_groups
      FLEET_SIZES.map do |streams|
        fleet_group("fleet-streams", :fleet_streams, "direct", "streams", streams.ceildiv(Fleet::STREAM_LIMIT),
                    [fleet_async_entry("streams")], window: FLEET_LONG_WINDOW, streams: streams)
      end
    end

    def push_groups
      { "broadcast" => FLEET_WINDOW, "one" => FLEET_WINDOW, "idle" => FLEET_LONG_WINDOW,
        "reconnect" => FLEET_LONG_WINDOW }.to_a.product(FLEET_SIZES).map do |(workload, window), servers|
        keepalive = workload == "idle" ? Fleet::KEEPALIVE_S : nil
        pairs = %w[broadcast reconnect].include?(workload) ? fleet_pairs(servers, FLEET_HOSTS) : []
        fleet_group("push-#{workload}", :"push_#{workload}", "held", workload, servers,
                    FLEET_HOSTS.map { |host| push_entry(host, keepalive) }, window: window, pairs: pairs)
      end
    end

    def fleet
      @fleet ||= [*fleet_direct_groups, *fleet_fault_groups, *fleet_idle_groups, *fleet_streams_groups,
                  *push_groups].freeze
    end

    def describe_fleet(group)
      scenario = group.fleet
      notes = []
      notes << "every #{Fleet::FAULT_EVERY}th server #{scenario.fault}" if scenario.fault
      notes << "primary, pairs #{group.pairs.map { |pair| pair.join(' vs ') }.join('; ')}" if group.primary
      streams = "#{scenario.streams} streams on " if scenario.streams
      ["  #{group.id} (#{group.protocol}, TLS, #{group.payload}, #{streams}#{scenario.servers} servers, " \
       "warm-up #{scenario.warmup.round} s, window #{scenario.window.round} s)" \
       "#{" [#{notes.join('; ')}]" unless notes.empty?}",
       "    Ruby: #{group.entries.map(&:id).join(', ')}"]
    end
  end
end
