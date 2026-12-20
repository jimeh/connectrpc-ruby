# frozen_string_literal: true

module Bench
  # The benchmark matrix (docs/plans/benchmarks.md, D1 "Phase 1 matrix" and
  # "Phase 2 matrix"): phase 1's rank 1 client groups and the Falcon HTTP/1.1
  # watcher ablation, and phase 2's rank 2 Ruby hosts under the Go driver,
  # each with its Go references (D5), primary comparisons (D6) and
  # connection rules (D3). The fleet groups (D10) are in fleet_matrix.rb.
  # `mise run bench -- --list` prints them all.
  module Matrix # rubocop:disable Metrics/ModuleLength
    PAYLOADS = { "16b" => 16, "1k" => 1024, "64k" => 65_536, "1m" => 1_048_576 }.freeze
    PROTOCOLS = %w[connect grpc].freeze
    POOLED = %w[hyper-pooled threaded].freeze
    RUBIES = %w[3.4.12 4.0.9].freeze

    # Ruby client variants: package bundle, connection model, HTTP version,
    # protocols, documented admission budget (nil: none) and what the
    # client's own gauges expose.
    Variant = Data.define(:id, :package, :connections, :http, :protocols, :admission_budget, :gauges)
    VARIANTS = [
      Variant.new("hyper-pooled", :hyper, :pooled, "2", PROTOCOLS, nil, nil),
      Variant.new("threaded", :async, :pooled, "2", PROTOCOLS, 128, nil),
      Variant.new("hyper-per-call", :hyper, :per_call, "2", PROTOCOLS, nil, nil),
      Variant.new("per-call", :async, :per_call, "2", PROTOCOLS, nil, nil),
      Variant.new("net-http", :core, :per_call, "1.1", %w[connect], nil, nil),
      # The reactor-owned Transport, which only the fleet groups measure.
      Variant.new("async-transport", :async, :pooled, "2", PROTOCOLS, 128, nil),
      # Demonstration only: a connection_observer reports each transport's
      # pending calls and active connections (bench/ruby/adapter.rb).
      Variant.new("threaded-observed", :async, :pooled, "2", PROTOCOLS, 128, "connection_observer"),
      Variant.new("hyper-pooled-observed", :hyper, :pooled, "2", PROTOCOLS, nil, "connection_observer")
    ].to_h { |variant| [variant.id, variant] }.freeze
    FIRST_CALL = %w[hyper-pooled threaded hyper-per-call per-call net-http].freeze
    FRESH = %w[hyper-per-call per-call net-http hyper-pooled].freeze

    # Phase 2's Ruby hosts (D1 rank 2): package bundle, execution path
    # (bench/ruby/host_server.rb), the HTTP version the Go driver speaks to
    # it and the protocols the matrix drives. falcon-h1 and falcon-h2 share
    # one Falcon listener configuration; the driver's HTTP version picks the
    # wire. Every host runs with its documented defaults.
    Host = Data.define(:id, :package, :path, :http, :protocols)
    HOSTS = [
      Host.new("falcon-h1", :falcon, "native", "1.1", %w[connect]),
      Host.new("falcon-h1-rack", :falcon, "rack", "1.1", %w[connect]),
      Host.new("falcon-h2", :falcon, "native", "2", PROTOCOLS),
      Host.new("async-host", :async, "host", "2", PROTOCOLS)
    ].to_h { |host| [host.id, host] }.freeze

    # kind: :client (a Ruby client against the Go server), :server (phase
    # 1's Falcon watcher host under the Go driver), :host (a phase 2 Ruby
    # host under the Go driver) or :reference (Go to Go).
    # Only fleet entries (fleet_matrix.rb) have a connection state, a thread
    # count or a keepalive interval of their own.
    Entry = Data.define(:id, :kind, :variant, :tls, :http, :connections, :patched, :state, :threads, :keepalive) do
      def initialize(state: nil, threads: nil, keepalive: nil, **) = super

      def ruby? = kind != :reference

      def topology
        "#{http == '1.1' ? 'h1' : 'h2'}#{tls ? '-tls' : '-plain'}-#{connections == :pooled ? 'pooled' : 'per-call'}"
      end
    end

    # loop: :closed, :open or :first_call. rule: :full_reuse (pooled entries
    # open no connection in the window; per-call entries one per call),
    # :open (connections recorded with outcomes) or :exempt (first calls).
    # fleet: a fleet group's Fleet::Scenario, whose loop and rule are :fleet.
    Group = Data.define(:id, :kind, :protocol, :payload, :concurrency, :loop, :rule, :entries, :primary, :pairs,
                        :yjit, :timeslice, :rate, :reference_from, :calibration, :max_streams, :demo,
                        :server_delay_ms, :fleet) do
      def payload_bytes = PAYLOADS.fetch(payload)
      def ruby_entries = entries.select(&:ruby?)
      def references = entries.reject(&:ruby?)
      def runs_per_round = entries.size
    end

    module_function

    # The role ("client" or "server") in which an entry's measured Ruby side
    # runs connectrpc-async's HTTP/2 engine, or nil when it does not.
    def engine_role(entry)
      case entry.kind
      when :client then "client" if VARIANTS.fetch(entry.variant).package == :async
      when :host then "server" if HOSTS.fetch(entry.variant).http == "2"
      end
    end

    def ruby_entry(variant, tls)
      spec = VARIANTS.fetch(variant)
      Entry.new(tls ? "#{variant}+tls" : variant, :client, variant, tls, spec.http, spec.connections, false)
    end

    # A host entry; connections is the Go driver's model (:per_call in the
    # fresh-connection groups).
    def host_entry(host, tls, connections = :pooled)
      Entry.new(tls ? "#{host}+tls" : host, :host, host, tls, HOSTS.fetch(host).http, connections, false)
    end

    def hosts_for(protocol) = HOSTS.values.select { |host| host.protocols.include?(protocol) }.map(&:id)

    def reference(http, tls, connections)
      entry = Entry.new("", :reference, "go", tls, http, connections, false)
      entry.with(id: "go:#{entry.topology}")
    end

    # One Go reference per wire topology the group's Ruby entries use.
    def references_for(entries)
      entries.map { |entry| reference(entry.http, entry.tls, entry.connections) }.uniq(&:id)
    end

    def group(**fields)
      defaults = { primary: false, pairs: [], yjit: false, timeslice: nil, rate: nil, reference_from: nil,
                   calibration: nil, max_streams: nil, demo: false, loop: :closed, rule: :full_reuse,
                   server_delay_ms: nil, fleet: nil }
      Group.new(**defaults, **fields)
    end

    def warm_groups
      PROTOCOLS.flat_map do |protocol|
        cells = %w[16b 1k 64k].product([1, 8, 64]) + [["1m", 1], ["1m", 8]]
        cells.map do |payload, concurrency|
          tls = payload == "1k"
          entries = POOLED.map { |variant| ruby_entry(variant, false) }
          entries += POOLED.map { |variant| ruby_entry(variant, true) } if tls
          pairs = tls ? [%w[hyper-pooled threaded], %w[hyper-pooled+tls threaded+tls]] : []
          group(id: "warm-#{protocol}-#{payload}-c#{concurrency}", kind: :warm, protocol: protocol, payload: payload,
                concurrency: concurrency, entries: entries + references_for(entries), primary: tls, pairs: pairs)
        end
      end
    end

    # Open loop at 25%, 50% and 75% of the slowest plaintext Ruby variant's
    # throughput in the calibration group's first round.
    def open_groups
      PROTOCOLS.flat_map do |protocol|
        [25, 50, 75].map do |percent|
          group(id: "open-#{protocol}-1k-r#{percent}", kind: :open, protocol: protocol, payload: "1k",
                concurrency: 128, loop: :open, rule: :open, rate: percent / 100.0,
                calibration: "warm-#{protocol}-1k-c64", entries: POOLED.map { |variant| ruby_entry(variant, false) })
        end
      end
    end

    # The open-loop worker pool (D2 "Excess load waits alike"): the smallest
    # admission budget among the group's variants, so no variant rejects
    # calls another would queue. A group without a budgeted variant (hyper
    # alone after --variant) falls back to the calibration group's
    # concurrency, and the record says so.
    def open_pool(group)
      budgets = group.ruby_entries.filter_map do |entry|
        budget = VARIANTS.fetch(entry.variant).admission_budget
        [budget, entry.variant] if budget
      end
      if budgets.empty?
        calibration = find(group.calibration)
        { "pool" => calibration.concurrency,
          "pool_source" => "no variant has an admission budget; #{calibration.id}'s concurrency" }
      else
        budget, variant = budgets.min_by(&:first)
        { "pool" => budget, "pool_source" => "smallest admission budget in the group (#{variant})" }
      end
    end

    def contention_groups
      [1, 8].product([nil, 10]).map do |concurrency, timeslice|
        group(id: "contention-connect-16b-c#{concurrency}-ts#{timeslice || 'default'}", kind: :contention,
              protocol: "connect", payload: "16b", concurrency: concurrency, timeslice: timeslice,
              entries: POOLED.map { |variant| ruby_entry(variant, false) })
      end
    end

    def yjit_groups
      PROTOCOLS.product([1, 8]).map do |protocol, concurrency|
        group(id: "yjit-#{protocol}-1k-c#{concurrency}", kind: :yjit, protocol: protocol, payload: "1k",
              concurrency: concurrency, yjit: true, reference_from: "warm-#{protocol}-1k-c#{concurrency}",
              entries: POOLED.map { |variant| ruby_entry(variant, false) })
      end
    end

    def falcon_groups
      [1, 8].map do |concurrency|
        entries = [Entry.new("falcon-native", :server, "falcon", false, "1.1", :pooled, false),
                   Entry.new("falcon-native-no-watcher", :server, "falcon", false, "1.1", :pooled, true)]
        group(id: "falcon-h1-16b-c#{concurrency}", kind: :falcon, protocol: "connect", payload: "16b",
              concurrency: concurrency, entries: entries + [reference("1.1", false, :pooled)], primary: true,
              pairs: [%w[falcon-native falcon-native-no-watcher]])
      end
    end

    def first_call_groups
      PROTOCOLS.map do |protocol|
        variants = FIRST_CALL.select { |variant| VARIANTS.fetch(variant).protocols.include?(protocol) }
        group(id: "first-call-#{protocol}", kind: :first_call, protocol: protocol, payload: "1k", concurrency: 1,
              loop: :first_call, rule: :exempt,
              entries: variants.flat_map { |variant| [ruby_entry(variant, false), ruby_entry(variant, true)] })
      end
    end

    def fresh_groups
      PROTOCOLS.product([1, 8]).map do |protocol, concurrency|
        variants = FRESH.select { |variant| VARIANTS.fetch(variant).protocols.include?(protocol) }
        entries = variants.flat_map { |variant| [ruby_entry(variant, false), ruby_entry(variant, true)] }
        group(id: "fresh-#{protocol}-1k-c#{concurrency}", kind: :fresh, protocol: protocol, payload: "1k",
              concurrency: concurrency, entries: entries + references_for(entries))
      end
    end

    # The phase 1 "Concurrency is observed" demonstration (D3), outside the
    # matrix: a Go server stream limit below the concurrency, with each
    # response held 20 ms so the server's streams stay full and calls wait in
    # the client, and calls sharing one HTTP/2 connection.
    def demo_groups
      observed = ruby_entry("threaded-observed", false)
      [group(id: "demo-stream-limit", kind: :demo, protocol: "connect", payload: "1k", concurrency: 16,
             max_streams: 4, server_delay_ms: 20, demo: true, entries: [observed]),
       group(id: "demo-one-connection", kind: :demo, protocol: "connect", payload: "1k", concurrency: 8, demo: true,
             entries: [observed, ruby_entry("hyper-pooled-observed", false)])]
    end

    # Phase 2's primary pairs, in each primary host group.
    HOST_PAIRS = [%w[falcon-h1 falcon-h1-rack], %w[falcon-h1+tls falcon-h1-rack+tls],
                  %w[falcon-h1 falcon-h2], %w[falcon-h1+tls falcon-h2+tls]].freeze
    # The declared execution-path attribution pairs (D4): a host's native
    # route against its Rack fallback, in one group.
    EXECUTION_PATH = [%w[falcon-h1 falcon-h1-rack], %w[falcon-h1+tls falcon-h1-rack+tls]].freeze

    # Phase 2's warm closed-loop host groups: every host of the protocol in
    # plaintext, and over TLS too in the 1 KiB groups. The Connect 1 KiB
    # groups are primary, on server CPU per 1,000 calls: native against Rack
    # fallback (D4's execution path) and HTTP/1.1 against HTTP/2 (rank 2's
    # guidance, a whole-pairing comparison), each in plaintext and TLS.
    def host_warm_groups
      PROTOCOLS.flat_map do |protocol|
        cells = %w[16b 1k 64k].product([1, 8, 64]) + [["1m", 1], ["1m", 8]]
        cells.map do |payload, concurrency|
          tls = payload == "1k"
          entries = hosts_for(protocol).map { |host| host_entry(host, false) }
          entries += hosts_for(protocol).map { |host| host_entry(host, true) } if tls
          primary = tls && protocol == "connect"
          pairs = primary ? HOST_PAIRS : []
          group(id: "host-#{protocol}-#{payload}-c#{concurrency}", kind: :host_warm, protocol: protocol,
                payload: payload, concurrency: concurrency, entries: entries + references_for(entries),
                primary: primary, pairs: pairs)
        end
      end
    end

    # The Go driver opens one connection per call against every host of the
    # protocol, plaintext and TLS, with per-call Go references.
    def host_fresh_groups
      PROTOCOLS.product([1, 8]).map do |protocol, concurrency|
        entries = hosts_for(protocol).flat_map do |host|
          [host_entry(host, false, :per_call), host_entry(host, true, :per_call)]
        end
        group(id: "host-fresh-#{protocol}-1k-c#{concurrency}", kind: :host_fresh, protocol: protocol, payload: "1k",
              concurrency: concurrency, entries: entries + references_for(entries))
      end
    end

    def host_yjit_groups
      PROTOCOLS.product([1, 8]).map do |protocol, concurrency|
        group(id: "host-yjit-#{protocol}-1k-c#{concurrency}", kind: :host_yjit, protocol: protocol, payload: "1k",
              concurrency: concurrency, yjit: true, reference_from: "host-#{protocol}-1k-c#{concurrency}",
              entries: hosts_for(protocol).map { |host| host_entry(host, false) })
      end
    end

    # Phase 2's gRPC-Web demonstration, outside the matrix: the load mode's
    # third protocol (unary, binary) against every host that serves it,
    # with Go references from connect-go's gRPC-Web handler. Ranks 4 and 6
    # own gRPC-Web scenarios.
    def host_demo_groups
      entries = %w[falcon-h1 falcon-h2 async-host].map { |host| host_entry(host, false) }
      [group(id: "demo-grpc-web-hosts", kind: :demo, protocol: "grpc_web", payload: "1k", concurrency: 8,
             demo: true, entries: entries + references_for(entries))]
    end

    def phase1
      @phase1 ||= [*warm_groups, *open_groups, *contention_groups, *yjit_groups, *falcon_groups,
                   *first_call_groups, *fresh_groups].freeze
    end

    def phase2 = @phase2 ||= [*host_warm_groups, *host_fresh_groups, *host_yjit_groups].freeze

    def all = @all ||= [*phase1, *demo_groups, *phase2, *host_demo_groups, *fleet].freeze

    def find(id) = all.find { |group| group.id == id }

    # Shell-style patterns over group ids; "phase1", "phase2" and "fleet"
    # select a phase's matrix, "all" every one, and "primary" every phase's
    # primary groups.
    # Demonstrations run only by name.
    def select(patterns)
      phases = phase1 + phase2 + fleet
      patterns.flat_map do |pattern|
        matches = case pattern
                  when "phase1" then phase1
                  when "phase2" then phase2
                  when "fleet" then fleet
                  when "all" then phases
                  when "primary" then phases.select(&:primary)
                  else all.select { |group| File.fnmatch?(pattern, group.id) }
                  end
        raise ArgumentError, "no scenario matches #{pattern.inspect}; see --list" if matches.empty?

        matches
      end.uniq
    end

    # --variant: only these Ruby variants, hosts or entry ids (a fleet entry
    # shares its variant with the other thread counts), with the references
    # their topologies need and the pairs both of whose members remain.
    # Phase 1's Falcon watcher entries always stay, since they are the
    # group's subject rather than a selectable variant.
    def filter(groups, variants)
      return groups unless variants

      groups.filter_map do |group|
        ruby = group.ruby_entries.select do |entry|
          variants.intersect?([entry.variant, entry.id]) || entry.kind == :server
        end
        next if ruby.empty?

        topologies = ruby.map(&:topology)
        references = group.references.select { |entry| topologies.include?(entry.topology) }
        ids = ruby.map(&:id)
        group.with(entries: ruby + references, pairs: group.pairs.select { |pair| pair.all? { |id| ids.include?(id) } })
      end
    end

    # --no-references: the Ruby runs alone.
    def without_references(groups) = groups.map { |group| group.with(entries: group.ruby_entries) }

    KIND_LABELS = {
      warm: "warm closed loop", open: "warm open loop", contention: "CPU contention", yjit: "YJIT on",
      falcon: "Falcon watcher ablation", first_call: "first call in a new process", fresh: "fresh connection"
    }.freeze
    HOST_KIND_LABELS = {
      host_warm: "host warm closed loop", host_fresh: "host fresh connection", host_yjit: "host YJIT on"
    }.freeze

    # Per-kind Ruby runs and Go references per round.
    def inventory(groups = phase1, labels = KIND_LABELS)
      kinds = labels.keys.to_h do |kind|
        selected = groups.select { |group| group.kind == kind }
        [kind, { "groups" => selected.size, "runs" => selected.sum { |group| group.ruby_entries.size },
                 "references" => selected.sum { |group| group.references.size } }]
      end
      primary = groups.select(&:primary)
      { "kinds" => kinds, "runs_per_round" => groups.sum(&:runs_per_round),
        "references" => groups.sum { |group| group.references.size },
        "primary_groups" => primary.size, "primary_runs_per_round" => primary.sum(&:runs_per_round),
        "primary_comparisons_per_ruby" => primary.sum { |group| group.pairs.size } }
    end

    def list(rubies: RUBIES, rounds: 3, primary_rounds: 5)
      phases = [["Phase 1 matrix (docs/plans/benchmarks.md, D1)", phase1, KIND_LABELS, demo_groups],
                ["Phase 2 matrix (docs/plans/benchmarks.md, D1)", phase2, HOST_KIND_LABELS, host_demo_groups],
                ["Fleet matrix (docs/plans/benchmarks.md, D10)", fleet, FLEET_KIND_LABELS, []]]
      phases.map do |title, groups, labels, demos|
        section(title, groups, labels, demos, rubies: rubies, rounds: rounds, primary_rounds: primary_rounds)
      end.join("\n\n")
    end

    def section(title, groups, labels, demos, rubies:, rounds:, primary_rounds:)
      totals = inventory(groups, labels)
      lines = [title, ""]
      labels.each do |kind, label|
        counts = totals["kinds"].fetch(kind)
        lines << format("%-30<label>s %2<groups>d groups, %3<runs>d Ruby runs, %2<refs>d Go references",
                        label: label, groups: counts["groups"], runs: counts["runs"], refs: counts["references"])
      end
      comparisons = totals["primary_comparisons_per_ruby"] * rubies.size
      lines.push("", "#{totals['runs_per_round']} runs per round (#{totals['references']} of them Go references).",
                 "Primary: #{totals['primary_groups']} groups, #{totals['primary_runs_per_round']} runs a round, " \
                 "#{primary_rounds} rounds; other groups #{rounds} rounds.",
                 "#{comparisons} primary comparisons across #{rubies.size} Rubies (#{rubies.join(', ')}), " \
                 "#{totals['primary_comparisons_per_ruby']} per Ruby.", "")
      groups.each { |group| lines.concat(describe(group)) }
      lines << "Demonstrations (outside the matrix; run by name):" unless demos.empty?
      demos.each { |group| lines.concat(describe(group)) }
      lines.join("\n")
    end

    def describe(group)
      return describe_fleet(group) if group.fleet

      notes = []
      notes << "primary, pairs #{group.pairs.map { |pair| pair.join(' vs ') }.join('; ')}" if group.primary
      notes << "rate #{(group.rate * 100).round}% of #{group.calibration}" if group.rate
      if group.loop == :open
        pool = open_pool(group)
        notes << "worker pool #{pool['pool']}, the #{pool['pool_source']}"
      end
      notes << "references from #{group.reference_from}" if group.reference_from
      notes << "RUBY_THREAD_TIMESLICE=#{group.timeslice}" if group.timeslice
      notes << "server max streams #{group.max_streams}" if group.max_streams
      notes << "server holds each response #{group.server_delay_ms} ms" if group.server_delay_ms
      ruby = group.ruby_entries.map(&:id).join(", ")
      references = group.references.map(&:id).join(", ")
      ["  #{group.id} (#{group.protocol}, #{group.payload}, concurrency #{group.concurrency}, #{group.loop} loop)" \
       "#{" [#{notes.join('; ')}]" unless notes.empty?}",
       "    Ruby: #{ruby}#{"\n    Go references: #{references}" unless references.empty?}"]
    end
  end
end

require_relative "fleet_matrix"
