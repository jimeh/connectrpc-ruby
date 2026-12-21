# frozen_string_literal: true

require "json"
require_relative "fleet_summary"
require_relative "histogram"
require_relative "matrix"

module Bench
  # Renders summary.md from a results.jsonl (docs/plans/benchmarks.md, D3,
  # D5 and D6), also after a failed or hung run. It reports medians with
  # their minimum and maximum, applies the range-overlap rule only to
  # declared primary pairs and attribution pairs, and makes no claim from a
  # failed or incomplete group or one with fewer than three rounds (D6). A
  # primary group's comparison with fewer than five rounds is exploratory
  # and carries no finding. Go references appear only under "Go
  # references", without a verdict. Each Ruby gets its own section and
  # primary comparisons; results from different Rubies never merge. The fleet
  # groups' tables and metrics are in bench/lib/fleet_summary.rb.
  class Summary
    include FleetSummary

    CLAIM_ROUNDS = 3
    PRIMARY_ROUNDS = 5
    P99_CALLS = 1_000
    P999_CALLS = 10_000
    QUANTILES = [["p50", 0.5], ["p90", 0.9], ["p99", 0.99], ["p99.9", 0.999]].freeze
    # The quantiles and each run's slowest call.
    LATENCY_COLUMNS = [*QUANTILES.map(&:first), "max"].freeze
    SWAP_NOTE = "Server-side evidence cannot detect a swap between two overlapping per-call calls, since a " \
                "Ruby client cannot report its local port (contract R1)."
    HYPER_NOTE = "hyper's native (Rust) memory appears only in RSS; GC and allocation counters do not see it."
    DRIVER_NOTE = "Driver-side evidence (the Falcon and host groups) builds connections from the Go driver's " \
                  "dials, each per-call dial naming its call; host groups also check the host's lifetime request " \
                  "total against the driver's on-wire calls. It never reads the host's accepts (contract R5)."
    HOST_KINDS = %w[host_warm host_fresh host_yjit].freeze
    # Group kinds measured on the server side, so on server CPU per 1,000 calls.
    SERVER_KINDS = ["falcon", *HOST_KINDS].freeze

    def self.render(path, baseline: nil) = new(path, baseline: baseline).render

    def initialize(path, baseline: nil)
      @records = File.foreach(path).filter_map { |line| JSON.parse(line) unless line.strip.empty? }
      @baseline = baseline && File.exist?(baseline) ? File.foreach(baseline).map { |line| JSON.parse(line) } : nil
      @environment = @records.find { |record| record["type"] == "run_environment" } || {}
      @supervisor = @records.find { |record| record["type"] == "supervisor" }
      settings = @environment["settings"] || {}
      listed = Array(settings["rubies"] || settings["ruby"])
      fallback = listed.first || "unknown"
      scoped = @records.select { |record| %w[run side group calibration].include?(record["type"]) }
      @by_ruby = scoped.group_by { |record| record["ruby"] || fallback }
      @rubies = (listed & @by_ruby.keys) | @by_ruby.keys
      @lines = []
    end

    def render
      header
      primary_overview
      @rubies.each do |ruby|
        scope(ruby)
        line("## Ruby #{ruby}")
        line
        primary
        results
        idle_memory
        references
        attribution
        connections
        resource_intervals
        failures
      end
      drift
      timing
      "#{@lines.join("\n")}\n"
    end

    # For comparing results files with each other (bench/lib/gate/): every
    # round's value of each Ruby entry's figures, keyed by Ruby, group and
    # entry id. A group that failed or is incomplete has none, and a figure
    # that a round lacks is nil.
    def figures
      @rubies.flat_map do |ruby|
        scope(ruby)
        @groups.select { |group| complete?(group["group"]) }.flat_map do |group|
          ruby_entries(group).map { |entry| [[ruby, group["group"], entry], entry_figures(group["group"], entry)] }
        end
      end.to_h
    end

    # The HTTP/2 engines the measured sides of every run reported.
    def engines = @records.select { |record| record["type"] == "run" }.map { |run| run["engine"] }.uniq

    private

    # Each measured role's engine, as its runs recorded it: a requested owned
    # engine leaves the client role on upstream.
    def measured_engines
      pairs = @records.filter_map do |record|
        [record["engine_role"], record["engine"]] if record["type"] == "run" && record["engine_role"]
      end
      pairs.empty? ? "none reported" : pairs.uniq.sort.map { |role, engine| "#{role} #{engine}" }.join(", ")
    end

    def entry_figures(group, entry)
      runs = passed(group, entry)
      { calls: runs.map { |run| throughput(run) }, cpu: runs.map { |run| cpu_per_thousand(run) },
        rss_growth: runs.map { |run| rss_growth(run) } }.transform_values do |values|
        values if values.none?(&:nil?) && values.size == rounds(group)
      end
    end

    def line(text = "") = @lines << text

    # Points the per-group helpers at one Ruby's records.
    def scope(ruby)
      records = @by_ruby.fetch(ruby, [])
      @ruby = ruby
      @runs = records.select { |record| record["type"] == "run" && record["purpose"].nil? }
      @calibration_runs = records.select { |record| record["type"] == "run" && record["purpose"] == "calibration" }
      @sides = records.select { |record| record["type"] == "side" && record["purpose"].nil? }
      @groups = records.select { |record| record["type"] == "group" }
      @calibrations = records.select { |record| record["type"] == "calibration" }
    end

    def table(headings, rows)
      return line("(none)") if rows.empty?

      line("| #{headings.join(' | ')} |")
      line("|#{headings.map { ' --- ' }.join('|')}|")
      rows.each { |row| line("| #{row.map { |cell| cell.to_s.gsub('|', '/') }.join(' | ')} |") }
    end

    def header
      env = @environment
      settings = env["settings"] || {}
      line("# Benchmark summary")
      line
      plants = (settings["plants"] || {}).map { |role, kind| "#{role}=#{kind}" }
      unless plants.empty?
        line("**Planted run, not a baseline:** #{plants.join(', ')} injects a fault on purpose (self-test).")
        line
      end
      line("- Label: #{settings['label'] || 'unlabelled'}; machine: #{env['machine'] || 'unnamed'}")
      line("- Revision: #{env['revision']}#{' (dirty tree)' if env['dirty']}")
      if env["dirty"] != false
        line("- **Not committable as a baseline:** the tree was #{env['dirty'].nil? ? 'of unknown state' : 'dirty'}" \
             "#{" (diff sha256 #{env['diff_sha256'][0, 16]})" if env['diff_sha256']}.")
      end
      line("- CPU: #{env['cpu_model']}; #{env['logical_cpus']} logical CPUs, #{env['physical_cores'] || 'unknown'} " \
           "physical cores; SMT #{env['smt'] || 'unknown'}; governor #{env['governor'] || 'unreadable'}")
      line("- Kernel #{env['kernel']}; memory #{env['memory_kb']} kB; load average at start " \
           "#{Array(env['load_average']).join(' ')}")
      line("- Ruby #{@rubies.join(', ')}; YJIT #{settings['yjit'] ? 'on' : 'off'} unless a group says otherwise; " \
           "pinning #{(settings['pinning'] || {}).map { |role, cpus| "#{role} #{cpus}" }.join(', ')}")
      line("- HTTP/2 engine requested: #{settings['engine']}; measured: #{measured_engines}") if settings["engine"]
      line("- Warm-up #{settings['warmup_s']} s, window #{settings['window_s']} s, drain #{settings['drain_s']} s; " \
           "rounds #{settings['rounds']} (primary #{settings['primary_rounds']}); seed #{settings['seed']}")
      fleet_limits
      status = @supervisor ? @supervisor["status"] : "incomplete (no supervisor record)"
      status = "#{status} (#{@supervisor['reason']})" if @supervisor&.dig("reason")
      groups = @by_ruby.values.flatten.count { |record| record["type"] == "group" }
      runs = @by_ruby.values.flatten.count { |record| record["type"] == "run" && record["purpose"].nil? }
      line("- Supervisor: #{status}; #{groups} groups, #{runs} runs across #{@rubies.size} Ruby version(s)")
      line("- RSS and VmHWM are kernel-reported (proc_pid_status(5) warns they can be inaccurate). " \
           "Results describe a Ruby variant paired with the fixed Go peer, on this machine only.")
      line
    end

    # ---- data access -----------------------------------------------------

    def group_record(id) = @groups.find { |group| group["group"] == id }

    def runs_for(group, entry) = @runs.select { |run| run["group"] == group && run["entry"] == entry }

    def side(run, role)
      @sides.find do |side|
        side["group"] == run["group"] && side["entry"] == run["entry"] && side["round"] == run["round"] &&
          side["role"] == role
      end
    end

    def window_s(run)
      schedule = run["schedule"]
      schedule ? (schedule["window_end"] - schedule["window_start"]) / 1e9 : nil
    end

    # Ruby clients and the Go driver report the client role; the Falcon
    # group's and the hosts' measured side is the server.
    def measured_role(run) = %w[server host].include?(run["kind"]) ? "server" : "client"

    def throughput(run)
      client = side(run, "client")
      window = window_s(run)
      return nil unless client && window && client["completed"]

      client["completed"] / window
    end

    def cpu_per_thousand(run, role = measured_role(run)) = side(run, role)&.dig("cpu", "per_1000_calls_s")

    # True when the group finished all its rounds and every run passed.
    def complete?(group_id)
      record = group_record(group_id)
      record && record["status"] == "passed" &&
        @runs.select { |run| run["group"] == group_id }.all? { |run| run["status"] == "passed" }
    end

    def rounds(group_id) = group_record(group_id)&.fetch("rounds", 0).to_i

    def stats(values)
      values = values.compact.sort
      return nil if values.empty?

      mid = values.size / 2
      median = values.size.odd? ? values[mid] : (values[mid - 1] + values[mid]) / 2.0
      { "median" => median, "min" => values.first, "max" => values.last, "n" => values.size }
    end

    def spread(stats, unit = "", digits = 0)
      return "missing" unless stats

      fmt = ->(value) { format("%.#{digits}f", value) }
      "#{fmt.call(stats['median'])}#{unit} [#{fmt.call(stats['min'])}-#{fmt.call(stats['max'])}] (n=#{stats['n']})"
    end

    def passed(group, entry) = runs_for(group, entry).select { |run| run["status"] == "passed" }

    # ---- primary comparisons --------------------------------------------

    def primary_count(groups) = groups.select { |group| group["primary"] }.sum { |group| (group["pairs"] || []).size }

    # The count a reader weighs chance differences against (D6): every
    # Ruby's primary comparisons, summed.
    def primary_overview
      counts = @rubies.to_h do |ruby|
        [ruby, primary_count(@by_ruby.fetch(ruby, []).select { |record| record["type"] == "group" })]
      end
      line("## Primary comparisons")
      line
      line("This run made #{counts.values.sum} primary comparison(s) across #{@rubies.size} Ruby version(s) " \
           "(#{counts.map { |ruby, count| "#{ruby}: #{count}" }.join('; ')}); phase 1 plans 28 and phase 2 plans 24 " \
           "across both Rubies#{', and the fleet groups 10' if fleet?}. " \
           "Each Ruby's section lists its own; results from different Rubies never merge.")
      line
    end

    def primary
      groups = @groups.select { |group| group["primary"] }
      line("### Primary comparisons on Ruby #{@ruby}")
      line
      line("#{primary_count(groups)} primary comparison(s) on this Ruby. A difference is reported only when the " \
           "two variants' ranges across rounds do not overlap. Range overlap is a descriptive rule, not a " \
           "significance test. No comparison claims anything below #{CLAIM_ROUNDS} rounds, and a primary " \
           "comparison below #{PRIMARY_ROUNDS} rounds is exploratory, with no finding.")
      line
      rows = groups.flat_map do |group|
        (group["pairs"] || []).map { |pair| comparison_row(group, pair) }
      end
      table(%w[Group Metric A B Verdict], rows)
      line
    end

    def primary_metric(group)
      FLEET_PRIMARY.fetch(group["kind"]) { SERVER_KINDS.include?(group["kind"]) ? :server_cpu : :throughput }
    end

    def metric_values(group, entry, metric)
      return fleet_times(passed(group, entry), metric.to_s) if FLEET_METRICS.key?(metric)

      passed(group, entry).map do |run|
        metric == :server_cpu ? cpu_per_thousand(run, "server") : throughput(run)
      end
    end

    def comparison_row(record, pair)
      group = record["group"]
      metric = primary_metric(record)
      a, b = pair.map { |entry| stats(metric_values(group, entry, metric)) }
      unit, digits = metric_unit(metric)
      [group, metric_name(metric), "#{pair[0]} #{spread(a, unit, digits)}", "#{pair[1]} #{spread(b, unit, digits)}",
       verdict(group, pair, a, b, primary: true, time: FLEET_METRICS.key?(metric))]
    end

    def metric_name(metric)
      FLEET_METRICS.fetch(metric) { metric == :server_cpu ? "server CPU per 1,000 calls" : "throughput" }
    end

    def metric_unit(metric)
      return [" ms", 1] if FLEET_METRICS.key?(metric)

      metric == :server_cpu ? [" CPU s/1000 calls", 4] : [" calls/s", 0]
    end

    # D6's rule: no claim from a failed or incomplete group or below three
    # rounds, and a primary group's comparison below five rounds is
    # exploratory, with no finding. time: the metric is a time, so the
    # verdict names the lower variant.
    def verdict(group, pair, first, second, primary:, time: false)
      return "no claim: the group failed or is incomplete" unless complete?(group)
      return "no claim: fewer than #{CLAIM_ROUNDS} rounds" if rounds(group) < CLAIM_ROUNDS
      return "no claim: missing runs" unless first && second && [first, second].all? { |s| s["n"] == rounds(group) }
      if primary && rounds(group) < PRIMARY_ROUNDS
        return "exploratory (#{rounds(group)} rounds; a primary comparison needs #{PRIMARY_ROUNDS}): no finding"
      end

      if first["max"] < second["min"] || second["max"] < first["min"]
        return lower_verdict(pair, first["median"], second["median"]) if time

        higher = first["median"] > second["median"] ? pair[0] : pair[1]
        ratio = ([first["median"], second["median"]].max / [first["median"], second["median"]].min) - 1
        format("ranges do not overlap: %<higher>s higher by %<pct>.1f%% (medians)", higher: higher, pct: ratio * 100)
      else
        "within the observed spread"
      end
    end

    def lower_verdict(pair, first, second)
      lower, share = first < second ? [pair[0], first / second] : [pair[1], second / first]
      format("ranges do not overlap: %<lower>s lower by %<pct>.1f%% (medians)", lower: lower, pct: (1 - share) * 100)
    end

    # ---- per-group results -----------------------------------------------

    def results
      line("### Results")
      line
      line("Medians across rounds with [minimum-maximum]. p99 needs at least #{P99_CALLS} calls in a run and p99.9 " \
           "at least #{P999_CALLS}; max is each run's slowest call. CPU-contention groups show p50 only and no " \
           "maximum, CPU, GC or allocation figures. " \
           "Throughput and latency count the nominal window; CPU, GC and allocations per call count each side's " \
           "resource interval (see Resource intervals).")
      line
      @groups.each do |group|
        line("#### #{group['group']} (#{group['status']}, #{group['rounds']} round(s))")
        line
        line("Failure: #{group['failure']}") if group["failure"]
        case group["kind"]
        when "open" then open_results(group)
        when "first_call" then first_call_results(group)
        else
          if fleet_group?(group) then fleet_results(group)
          else host_group?(group) ? host_results(group) : closed_results(group)
          end
        end
        position_table(group)
        line
      end
    end

    def ruby_entries(group)
      runs = @runs.select { |run| run["group"] == group["group"] && run["kind"] != "reference" }
      runs.map { |run| run["entry"] }.uniq
    end

    # A phase 2 host group, or a demonstration whose Ruby runs are hosts.
    def host_group?(group)
      HOST_KINDS.include?(group["kind"]) ||
        @runs.any? { |run| run["group"] == group["group"] && run["kind"] == "host" }
    end

    # The quantiles and the slowest call ("max") per run, as stats across
    # runs.
    def percentiles(runs, role = "client", contention: false)
      figures = QUANTILES.to_h do |name, quantile|
        values = runs.map do |run|
          histogram = side(run, role)&.dig("histogram")
          next unless histogram

          count = histogram["count"]
          next if !contention && ((name == "p99" && count < P99_CALLS) || (name == "p99.9" && count < P999_CALLS))
          next if contention && name != "p50"

          Histogram.from_h(histogram).percentile(quantile)
        end
        [name, stats(values)]
      end
      maxima = contention ? [] : runs.map { |run| side(run, role)&.dig("histogram", "max") }
      figures.merge("max" => stats(maxima))
    end

    def micros(stats)
      return "-" unless stats

      spread(stats.merge(%w[median min max].to_h { |key| [key, stats[key] / 1e3] }), " us", 1)
    end

    def closed_results(group)
      contention = group["kind"] == "contention"
      falcon = group["kind"] == "falcon"
      rows = ruby_entries(group).map do |entry|
        runs = passed(group["group"], entry)
        role = falcon ? "server" : "client"
        latency = percentiles(runs, "client", contention: contention)
        row = [entry, "#{runs.size}/#{runs_for(group['group'], entry).size}",
               spread(stats(runs.map { |run| side(run, "client")&.dig("completed") })),
               spread(stats(runs.map { |run| throughput(run) }), "/s")]
        row.concat(LATENCY_COLUMNS.map { |name| micros(latency[name]) })
        unless contention
          row << spread(stats(runs.map { |run| cpu_per_thousand(run, role) }), " s", 4)
          row << spread(stats(runs.map { |run| side(run, role)&.dig("gc", "per_call", "total_allocated_objects") }),
                        "", 1)
          row << spread(stats(runs.map { |run|
            side(run, role)&.dig("samples")&.map { |s|
              s["rss_kb"]
            }&.compact&.max
          }),
                        " kB")
          row << hwm(runs, role)
        end
        row << checker(runs) unless falcon
        row << watcher(runs) if falcon
        row
      end
      headings = ["Entry", "Passed", "Completed in window", "Throughput"] + LATENCY_COLUMNS
      headings += ["CPU per 1,000 calls", "Allocations per call", "Peak sampled RSS", "VmHWM"] unless contention
      headings << (falcon ? "Watcher starts / requests (resource interval; lifetime)" : "Checker cost")
      table(headings, rows)
      notes(group)
    end

    def hwm(runs, role)
      values = runs.map { |run| side(run, role) }.compact
      scope = values.map { |side| side["hwm_scope"] }.uniq.join("/")
      "#{spread(stats(values.map { |side| side['hwm_kb'] }), ' kB')} (#{scope.empty? ? 'unknown' : scope})"
    end

    def checker(runs)
      costs = runs.map { |run| run.dig("prepared", "prepared_client", "checker", "ns_per_check") }
      costs.compact.empty? ? "-" : "#{spread(stats(costs), ' ns')} per call"
    end

    # Phase 2 host groups: the Go driver's window counts and latency, the
    # host's resources per call, the driver's CPU, and the host checker's
    # own cost, which every host result includes.
    def host_results(group)
      rows = ruby_entries(group).map do |entry|
        runs = passed(group["group"], entry)
        latency = percentiles(runs)
        row = [entry, "#{runs.size}/#{runs_for(group['group'], entry).size}",
               spread(stats(runs.map { |run| side(run, "client")&.dig("completed") })),
               spread(stats(runs.map { |run| throughput(run) }), "/s")]
        row.concat(LATENCY_COLUMNS.map { |name| micros(latency[name]) })
        row << spread(stats(runs.map { |run| cpu_per_thousand(run, "server") }), " s", 4)
        row << spread(stats(runs.map { |run| cpu_per_thousand(run, "client") }), " s", 4)
        row << spread(stats(runs.map { |run| side(run, "server")&.dig("gc", "per_call", "total_allocated_objects") }),
                      "", 1)
        row << spread(stats(runs.map { |run| peak_rss(run, "server") }), " kB")
        row << hwm(runs, "server")
        row << host_checker(runs)
      end
      table(["Entry", "Passed", "Completed in window", "Throughput", *LATENCY_COLUMNS, "Host CPU per 1,000 calls",
             "Driver CPU per 1,000 calls", "Host allocations per call", "Host peak sampled RSS", "Host VmHWM",
             "Host checker cost"], rows)
      line
      line("Note: throughput and latency are the Go driver's; #{completion_boundary(group)}.")
      host_gauges(group)
    end

    # When the host records counted a request as served, as they state it.
    def completion_boundary(group)
      runs = @runs.select { |run| run["group"] == group["group"] && run["kind"] != "reference" }
      stated = runs.filter_map { |run| side(run, "server")&.dig("boundaries", "completion") }.uniq
      return "the host records do not state when a request counts as served" if stated.empty?

      "a host request counts as served at #{stated.join('; or at ')}"
    end

    def peak_rss(run, role) = side(run, role)&.dig("samples")&.map { |sample| sample["rss_kb"] }&.compact&.max

    def host_checker(runs)
      costs = runs.map { |run| run.dig("prepared", "prepared_server", "checker", "ns_per_check") }
      costs.compact.empty? ? "-" : "#{spread(stats(costs), ' ns')} per call"
    end

    # The host's handler executions in flight against the Go driver's
    # outstanding calls and open connections.
    def host_gauges(group)
      rows = ruby_entries(group).flat_map do |entry|
        passed(group["group"], entry).map do |run|
          client = side(run, "client")&.fetch("samples", []) || []
          server = side(run, "server")&.fetch("samples", []) || []
          max = ->(samples, key) { samples.map { |sample| sample[key] }.grep(Numeric).max || "unknown" }
          [entry, run["round"], max.call(server, "inflight"), max.call(client, "outstanding"),
           max.call(client, "open_connections")]
        end
      end
      line
      line("Concurrency observed (maximum per-second sample):")
      line
      table(["Entry", "Round", "Host handlers in flight", "Driver outstanding calls", "Driver open connections"], rows)
    end

    def watcher(runs)
      runs.filter_map { |run| side(run, "server")&.fetch("watcher", nil) }.map do |watcher|
        "#{watcher['starts_in_interval']}/#{watcher['requests_in_interval']}; " \
          "#{watcher['starts_total']}/#{watcher['requests_total']}"
      end.join(", ")
    end

    def notes(group)
      entries = ruby_entries(group)
      line
      line("Note: #{HYPER_NOTE}") if entries.any? { |entry| entry.start_with?("hyper") }
      line("Note: closed-loop throughput counts calls completed inside the window.") unless group["kind"] == "falcon"
      return unless group["demo"] || entries.any? { |entry| entry.end_with?("observed") }

      gauges(group)
    end

    # Concurrency observed: the harness's outstanding calls, the client's own
    # gauges where exposed, and the Go server's in-flight calls and open
    # connections, as the maximum of each second's sample.
    def gauges(group)
      rows = ruby_entries(group).flat_map do |entry|
        passed(group["group"], entry).map do |run|
          client = side(run, "client")&.fetch("samples", []) || []
          server = side(run, "server")&.fetch("samples", []) || []
          max = ->(samples, *path) { samples.map { |sample| sample.dig(*path) }.grep(Numeric).max || "unknown" }
          [entry, run["round"], max.call(client, "outstanding"), max.call(client, "client", "pending_calls"),
           max.call(client, "client", "active"), max.call(server, "inflight"), max.call(server, "open_connections"),
           side(run, "server")&.dig("max_streams")]
        end
      end
      line
      line("Concurrency observed (maximum per-second sample):")
      line
      table(["Entry", "Round", "Outstanding (harness)", "Client pending_calls", "Client active connections",
             "Go server in flight", "Go server open connections", "Go server stream limit"], rows)
      line
      line("Async `pending_calls` includes calls waiting for HTTP/2 stream capacity; hyper's counts only callers " \
           "waiting for a dial; `active` counts connections. A variant without an observer reports them as unknown.")
    end

    def open_results(group)
      calibration = @calibrations.find { |record| record["for"] == group["group"] }
      if calibration&.dig("status") == "passed"
        line("Calibrated from #{calibration['group']} (passed): slowest plaintext throughput " \
             "#{calibration['slowest']&.round(1)} calls/s; call deadline #{calibration['deadline_s']&.round(3)} s.")
        line
      elsif calibration
        line("Calibration from #{calibration['group']} failed: #{calibration['failure'] || 'no reason recorded'}.")
        line
      end
      rows = ruby_entries(group).flat_map do |entry|
        runs_for(group["group"], entry).map { |run| open_row(entry, run) }
      end
      table(["Entry", "Round", "Status", "Offered", "Achieved", "Cohort", "Outcomes", "Backlog at window end",
             "Late starts (median, max delay)", *LATENCY_COLUMNS], rows)
      line
      line("Latency is time to success from each call's intended start. A rank that unsuccessful calls reach shows " \
           "\"no success by the deadline\". Achieved counts calls completed inside the window. The backlog counts " \
           "arrivals due by the window's end that were still waiting for a worker (queued) or running (in " \
           "flight) at that moment. A late start began more than 1 ms after its intended start.")
    end

    def open_row(entry, run)
      client = side(run, "client") || {}
      cohort = client["cohort"].to_i
      histogram = client["histogram"] ? Histogram.from_h(client["histogram"]) : nil
      quantiles = QUANTILES.map do |name, quantile|
        next "-" unless histogram
        next "-" if (name == "p99" && cohort < P99_CALLS) || (name == "p99.9" && cohort < P999_CALLS)

        value = histogram.percentile(quantile, cohort)
        value ? format("%.1f us", value / 1e3) : "no success by the deadline"
      end
      quantiles << if histogram.nil? || histogram.max.nil? then "-"
                   elsif histogram.count < cohort then "no success by the deadline"
                   else format("%.1f us", histogram.max / 1e3)
                   end
      offered = client["offered_rate"]
      achieved = throughput(run)
      backlog = client["backlog"] || {}
      outcomes = (client["outcomes"] || {}).map { |name, count| "#{name} #{count}" }.join(", ")
      [entry, run["round"], run["status"], offered && format("%.1f/s", offered), achieved && format("%.1f/s", achieved),
       cohort, outcomes, "#{backlog['queued']} queued, #{backlog['in_flight']} in flight", late_starts(client),
       *quantiles]
    end

    def late_starts(client)
      late = client["late_starts"] || {}
      return "-" unless late["histogram"]

      delays = Histogram.from_h(late["histogram"])
      return late["count"].to_s unless delays.max

      format("%<count>d (%<median>.1f us, %<max>.1f us)", count: late["count"].to_i,
                                                          median: delays.percentile(0.5) / 1e3, max: delays.max / 1e3)
    end

    def first_call_results(group)
      rows = ruby_entries(group).map do |entry|
        runs = passed(group["group"], entry)
        calls = runs.flat_map { |run| side(run, "client")&.fetch("first_calls", []) || [] }
        elapsed = calls.map { |call| call["elapsed_ns"] }.compact.sort
        requires = calls.map { |call| call["require_ns"] }.compact
        [entry, "#{runs.size}/#{runs_for(group['group'], entry).size}", elapsed.size,
         elapsed.empty? ? "-" : format("%.1f ms", elapsed.first / 1e6),
         elapsed.empty? ? "-" : format("%.1f ms", stats(elapsed)["median"] / 1e6),
         elapsed.empty? ? "-" : format("%.1f ms", elapsed.last / 1e6),
         requires.empty? ? "-" : format("%.1f ms", stats(requires)["median"] / 1e6)]
      end
      table(["Entry", "Passed runs", "First calls", "Minimum", "Median", "Maximum", "Requires (outside, median)"],
            rows)
      line
      line("Each first call is timed from just before the transport and client are built until the call returns, " \
           "after the libraries were required and the payload generated (bench/lib/first_call.rb). It is reported " \
           "as a whole, never attributed to a part.")
    end

    def position_table(group)
      order = group["order"]
      return unless order

      line
      line("Order by round: #{order.each_with_index.map { |row, index| "#{index + 1}: #{row.join(', ')}" }.join('; ')}")
    end

    # ---- Go references ----------------------------------------------------

    def references
      line("### Go references")
      line
      line("Each reference shows what loopback, this machine and the harness allowed for one wire topology with " \
           "the Go peer on both sides. It says nothing about which side set a Ruby run's pace and suppresses no " \
           "comparison.")
      line
      rows = @groups.flat_map { |group| reference_rows(group) }
      table(%w[Group Reference Passed Throughput p50 p99 max], rows)
      line
    end

    # A group's references, from its own runs or, for a YJIT group, from the
    # YJIT-off group it names; a reference without a passed run is missing.
    def reference_rows(group)
      source = group["reference_source"] || group["group"]
      (group["references"] || []).map do |reference|
        runs = passed(source, reference)
        label = source == group["group"] ? reference : "#{reference} (from #{source})"
        if runs.empty?
          [group["group"], label, "0", "missing", "-", "-", "-"]
        else
          latency = percentiles(runs)
          [group["group"], label, runs.size, spread(stats(runs.map { |run| throughput(run) }), "/s"),
           micros(latency["p50"]), micros(latency["p99"]), micros(latency["max"])]
        end
      end
    end

    # ---- attribution --------------------------------------------------------

    # Only D4's declared pairs: a variant's plaintext against its TLS runs in
    # one group, hyper :per_call against :pooled in the fresh-connection
    # groups, and a host's native route against its Rack fallback in the
    # host groups. Every other pairing is compared as whole variants (HTTP/1.1
    # against HTTP/2 included), and a first call in a new process is reported
    # as a whole (D4), with no pair. Host groups' pairs use the group's
    # primary metric, server CPU per 1,000 calls.
    def attribution
      line("### Attribution (declared pairs only)")
      line
      rows = @groups.reject { |group| group["kind"] == "first_call" }.flat_map do |group|
        entries = ruby_entries(group)
        metric = HOST_KINDS.include?(group["kind"]) ? primary_metric(group) : :throughput
        unit, digits = metric == :server_cpu ? metric_unit(metric) : ["/s", 0]
        attribution_pairs(group, entries).map do |a, b, kind|
          first, second = [a, b].map { |entry| stats(metric_values(group["group"], entry, metric)) }
          verdict = verdict(group["group"], [a, b], first, second, primary: group["primary"])
          verdict = "#{kind} difference: #{verdict}" if verdict.start_with?("ranges do not overlap")
          [group["group"], kind, "#{a} #{spread(first, unit, digits)}", "#{b} #{spread(second, unit, digits)}",
           verdict]
        end
      end
      table(%w[Group Pair A B Result], rows)
      line
      line("Host groups attribute on server CPU per 1,000 calls (CPU s/1000 calls); their other metrics are " \
           "exploratory. HTTP/1.1 against HTTP/2 is a whole-pairing comparison, never attributed to a narrower " \
           "component.")
      line
    end

    def attribution_pairs(group, entries)
      pairs = entries.select { |entry| entry.end_with?("+tls") }.map { |tls| [tls.delete_suffix("+tls"), tls, "TLS"] }
      if group["kind"] == "fresh"
        pairs += [["hyper-pooled", "hyper-per-call", "connection mode"],
                  ["hyper-pooled+tls", "hyper-per-call+tls", "connection mode"]]
      end
      pairs += Matrix::EXECUTION_PATH.map { |a, b| [a, b, "execution path"] } if HOST_KINDS.include?(group["kind"])
      pairs.select { |a, b, _| entries.include?(a) && entries.include?(b) }
    end

    # ---- connection evidence ---------------------------------------------

    def connections
      line("### Connection evidence")
      line
      rows = @runs.select { |run| run["reconcile"] }.group_by { |run| [run["group"], run["entry"]] }.map do |key, runs|
        reconciled = runs.map { |run| run["reconcile"] }
        [*key, reconciled.map { |r| r["evidence"] }.uniq.join("/"), reconciled.map { |r| r["status"] }.tally.inspect,
         reconciled.map { |r| r["accepted"] }.inspect, reconciled.map { |r| r["opened_in_window"] }.inspect,
         reconciled.sum { |r| r["not_on_wire"].to_i }]
      end
      table(["Group", "Entry", "Evidence", "Status", "Connections accepted", "Opened in window",
             "Calls never on the wire"], rows)
      line
      line(SWAP_NOTE)
      line
      line(DRIVER_NOTE)
      line
      return unless fleet?

      line(FLEET_NOTE)
      line
    end

    # Failed runs, calibration runs included, and failed calibrations with
    # the reason their open-loop groups did not run.
    def failures
      failed = (@runs + @calibration_runs).reject { |run| run["status"] == "passed" }
      calibrations = @calibrations.reject { |record| record["status"] == "passed" }
      line("### Failures")
      line
      line("None.") if failed.empty? && calibrations.empty?
      failed.each do |run|
        failure = run["failure"] || {}
        purpose = run["purpose"] ? " (#{run['purpose']})" : ""
        line("- #{run['group']} #{run['entry']} round #{run['round']}#{purpose}: #{run['status']}; " \
             "#{failure['side']} (#{failure['kind']}): #{failure['message']}")
        Array(run["failures"]).reject { |other| other == failure }.each do |other|
          line("  - also #{other['side']} (#{other['kind']}): #{other['message']}")
        end
        line("  - survivors: #{run['survivors'].join(', ')}") if run["survivors"]
      end
      calibrations.each do |record|
        line("- calibration from #{record['group']} for #{record['for']}: #{record['failure']}")
      end
      line
    end

    # ---- version drift -----------------------------------------------------

    def drift
      return unless @baseline

      line("## Version drift against the baseline")
      line
      ours = versions(@records)
      theirs = versions(@baseline)
      changed = (ours.keys | theirs.keys).sort.filter_map do |key|
        next if ours[key] == theirs[key]

        [*key, theirs[key]&.join(", ") || "absent", ours[key]&.join(", ") || "absent"]
      end
      table(%w[Ruby Package Component Baseline This], changed)
      line
    end

    # Component versions keyed by [Ruby, package, component], each a sorted
    # set, so two processes of one key that disagree both show. The runtime
    # description (RUBY_DESCRIPTION) is a component, so a rebuilt Ruby of
    # the requested version shows. The Go peer's sides are keyed under the
    # Ruby whose runs they served.
    def versions(records)
      sets = Hash.new { |hash, key| hash[key] = [] }
      records.select { |record| record["type"] == "process_environment" }.each do |record|
        env = record["environment"] || {}
        ruby = record["ruby"] || "unknown"
        package = env["package"] || (env["go"] ? "go peer" : "unknown")
        add = ->(component, version) { sets[[ruby, package, component]] |= [version.to_s] }
        add.call("ruby", env["ruby"]) if env["ruby"]
        (env["gems"] || {}).each { |name, version| add.call("gem #{name}", version) }
        (env["hyper_crates"] || {}).each { |name, version| add.call("crate #{name}", version) }
        (env["modules"] || {}).each { |name, version| add.call("go module #{name}", version) }
        add.call("yjit", env["yjit"]) unless env["yjit"].nil?
        add.call("go", env["go"]) if env["go"]
        add.call("openssl", env.dig("openssl", "library")) if env["openssl"]
      end
      sets.transform_values(&:sort)
    end

    # Where each side's resource interval (bench/lib/meter.rb) fell against
    # the nominal window: the largest start and end skew and the widest read
    # bracket over the group's runs, per role.
    def resource_intervals
      line("### Resource intervals")
      line
      rows = @groups.flat_map do |group|
        @sides.select { |side| side["group"] == group["group"] && side["resource_interval"] }
              .group_by { |side| side["role"] }.map do |role, sides|
          intervals = sides.map { |side| side["resource_interval"] }
          widest = ->(key) { format("%.3f ms", intervals.map { |interval| interval[key].to_i.abs }.max / 1e6) }
          [group["group"], role, sides.size, widest.call("start_skew_ns"), widest.call("end_skew_ns"),
           format("%.3f ms", intervals.flat_map { |interval| Array(interval["read_ns"]) }.max.to_i / 1e6)]
        end
      end
      table(["Group", "Role", "Sides", "Largest start skew", "Largest end skew", "Widest read"], rows)
      line
      line("Each side reads its CPU clock, GC counters and own counters at both window marks in one bracket and " \
           "places them at the bracket's midpoint; skew is that point minus the nominal boundary.")
      line
    end

    def timing
      line("## Elapsed time")
      line
      rows = @rubies.flat_map do |ruby|
        scope(ruby)
        @groups.map do |group|
          per_run = stats(@runs.select { |run| run["group"] == group["group"] }.map { |run| run["elapsed_s"] })
          [ruby, group["group"], format("%.1f s", group["elapsed_s"].to_f),
           per_run ? format("%.1f s", per_run["median"]) : "-"]
        end
      end
      table(["Ruby", "Group", "Elapsed", "Median per run"], rows)
      line
      Array(@supervisor&.fetch("rubies", nil)).each do |ruby|
        line("Ruby #{ruby['ruby']} elapsed: #{format('%.1f s', ruby['elapsed_s'].to_f)} (#{ruby['status']})")
      end
      line("Supervisor elapsed: #{format('%.1f s', @supervisor['elapsed_s'].to_f)}") if @supervisor
    end
  end
end
