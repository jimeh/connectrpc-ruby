# frozen_string_literal: true

require_relative "fleet"
require_relative "histogram"
require_relative "matrix"

module Bench
  # The fleet groups' part of summary.md (docs/plans/benchmarks.md, D10),
  # mixed into Summary: completion and reconnect times, latencies, outcomes
  # and idle figures from each run's reconciliation and samples. Both primary
  # metrics are times, where lower is better.
  module FleetSummary # rubocop:disable Metrics/ModuleLength
    FLEET_KINDS = Matrix::FLEET_KIND_LABELS.keys.map(&:to_s).freeze
    FLEET_PRIMARY = { "fleet_call" => :completion, "fleet_silent" => :completion, "push_broadcast" => :completion,
                      "push_reconnect" => :reconnect }.freeze
    FLEET_METRICS = { completion: "broadcast completion time", reconnect: "time until every client is back" }.freeze
    # Name, quantile and the calls a run needs before it is shown (D3).
    FLEET_QUANTILES = [["p50", 0.5, 1], ["p99", 0.99, 1_000]].freeze
    # What one more of in a fleet costs in memory, by the group kinds that show
    # it: the heading's unit and the column's.
    MEMORY_UNITS = { ["idle server", "server"] => %w[fleet_idle push_idle],
                     ["held stream", "stream"] => %w[fleet_streams] }.freeze
    FLEET_NOTE = "Exactly-once evidence (the fleet groups) compares both sides' records with the calls, pushes and " \
                 "streams the run's parameters imply, and with the connections each must use (D10)."

    private

    def fleet_group?(group) = FLEET_KINDS.include?(group["kind"])

    # Whether this file holds fleet runs at all; without them the summary
    # reads as it did before they existed.
    def fleet? = @by_ruby.values.flatten.any? { |record| record["type"] == "group" && fleet_group?(record) }

    def fleet_limits
      limits = @environment["limits"]
      return unless limits && fleet?

      line("- Fleet limits: RLIMIT_NOFILE #{limits['nofile_soft']}; somaxconn #{limits['somaxconn']} " \
           "(Ruby's SOMAXCONN #{limits['ruby_somaxconn']}); tcp_max_syn_backlog #{limits['tcp_max_syn_backlog']}; " \
           "ephemeral ports #{Array(limits['ephemeral_ports']).join('-')}. Fleet groups state their own warm-up " \
           "and window.")
    end

    def fleet_figure(run, name) = run.dig("reconcile", "figures", name)

    # One statistic of a time figure of each run, in ms.
    def fleet_times(runs, name, statistic = "median")
      runs.map { |run| fleet_figure(run, name)&.dig(statistic)&.fdiv(1e6) }
    end

    def fleet_cell(values, unit = " ms", digits = 1)
      stats = stats(values)
      stats ? spread(stats, unit, digits) : "-"
    end

    def fleet_results(group)
      runs = @runs.select { |run| run["group"] == group["group"] }
      line(fleet_shape(runs.first)) if runs.any?
      line
      columns = fleet_columns(group["kind"])
      rows = ruby_entries(group).map do |entry|
        passed = passed(group["group"], entry)
        cells = columns.values.map { |cell| cell.call(passed) }
        [entry, "#{passed.size}/#{runs_for(group['group'], entry).size}", *cells]
      end
      table(["Entry", "Passed", *columns.keys], rows)
    end

    def fleet_shape(run)
      fleet = run["fleet"] || {}
      schedule = run["schedule"]
      times = schedule && "; warm-up #{seconds(schedule, 'warmup_start', 'window_start')} s, window " \
                          "#{seconds(schedule, 'window_start', 'window_end')} s"
      fault = fleet["fault"] && "; every #{Fleet::FAULT_EVERY}th server #{fleet['fault']}, each call's deadline " \
                                "#{fleet['call_timeout_s']} s"
      "#{fleet_size(fleet)}#{times}#{fault}."
    end

    def fleet_size(fleet)
      return "#{fleet['streams']} streams held to #{fleet['servers']} servers" if fleet["streams"]

      "#{fleet['servers']} #{fleet['design'] == 'held' ? 'clients, each holding a stream' : 'servers'}"
    end

    def seconds(schedule, from, to) = ((schedule[to] - schedule[from]) / 1e9).round(1)

    # Column heading => its cell from an entry's passed runs.
    def fleet_columns(kind)
      columns = case kind
                when "fleet_idle", "push_idle", "fleet_streams" then idle_columns
                when "push_one" then one_client_columns
                when "push_reconnect" then reconnect_columns
                when "push_broadcast" then broadcast_columns
                else direct_columns
                end
      columns.merge(resource_columns(kind))
    end

    def direct_columns
      { "Broadcasts in window" => count_cell("completion"), **completion_columns,
        "Last healthy server" => ->(runs) { fleet_cell(fleet_times(runs, "last_healthy")) },
        **latency_columns("Call"),
        "Outcomes (healthy; faulty)" => lambda { |runs|
          %w[healthy_outcomes faulty_outcomes].map { |name| outcome_cell(runs, name) }.join("; ")
        } }
    end

    def broadcast_columns
      { "Broadcasts in window" => count_cell("completion"), **completion_columns, **latency_columns("Message"),
        **lateness_columns }
    end

    def one_client_columns
      { "Pushes in window" => count_cell("lateness"), **latency_columns("Message"), **lateness_columns }
    end

    def reconnect_columns
      { "Cycles in window" => count_cell("reconnect"),
        "Every client back" => ->(runs) { fleet_cell(fleet_times(runs, "reconnect")) },
        "Slowest cycle" => ->(runs) { fleet_cell(fleet_times(runs, "reconnect", "max")) } }
    end

    def idle_columns
      { "RSS above quiescent" => ->(runs) { fleet_cell(runs.map { |run| rss_growth(run) }, " kB", 0) } }
    end

    def completion_columns
      { "Completion" => ->(runs) { fleet_cell(fleet_times(runs, "completion")) },
        "Slowest broadcast" => ->(runs) { fleet_cell(fleet_times(runs, "completion", "max")) } }
    end

    def lateness_columns
      { "Largest lateness" => ->(runs) { fleet_cell(fleet_times(runs, "lateness", "max")) } }
    end

    def count_cell(name)
      ->(runs) { fleet_cell(runs.map { |run| fleet_figure(run, name)&.fetch("count") }, "", 0) }
    end

    def latency_columns(subject)
      columns = FLEET_QUANTILES.to_h do |name, quantile, least|
        ["#{subject} #{name}", lambda { |runs|
          fleet_cell(runs.map do |run|
            histogram = fleet_figure(run, "latency")
            next if histogram.nil? || histogram["count"] < least

            Histogram.from_h(histogram).percentile(quantile)&.fdiv(1e6)
          end, " ms", 2)
        }]
      end
      columns.merge("#{subject} max" => lambda { |runs|
        fleet_cell(runs.map { |run| fleet_figure(run, "latency")&.dig("max")&.fdiv(1e6) }, " ms", 2)
      })
    end

    def outcome_cell(runs, name)
      totals = runs.filter_map { |run| fleet_figure(run, name) }
                   .reduce({}) { |sum, outcomes| sum.merge(outcomes) { |_key, a, b| a + b } }
      totals.empty? ? "none" : totals.map { |outcome, count| "#{outcome} #{count}" }.join(", ")
    end

    # The measured Ruby side, and the Go peer's CPU use, which shows whether
    # the peer had room left.
    def resource_columns(kind)
      ruby = kind.start_with?("push") ? "server" : "client"
      peer = ruby == "server" ? "client" : "server"
      utilization = ->(role) { ->(runs) { fleet_cell(runs.map { |run| cpu_percent(run, role) }, "%", 1) } }
      peak = lambda do |key, unit|
        ->(runs) { fleet_cell(runs.map { |run| fleet_samples(run, ruby, key).max }, unit, 0) }
      end
      { "Ruby CPU (of one core)" => utilization.call(ruby), "Go peer CPU (of one core)" => utilization.call(peer),
        "Ruby open files" => peak.call("open_files", ""), "Ruby peak sampled RSS" => peak.call("rss_kb", " kB") }
    end

    def cpu_percent(run, role) = side(run, role)&.dig("cpu", "utilization")&.then { |value| value * 100 }

    def fleet_samples(run, role, key) = (side(run, role)&.fetch("samples", nil) || []).filter_map { |entry| entry[key] }

    # A run's median RSS in the window above its RSS before the fleet
    # connected, in kB.
    def rss_growth(run)
      role = measured_role(run)
      median = stats(fleet_samples(run, role, "rss_kb"))&.fetch("median")
      quiescent = side(run, role)&.fetch("quiescent_rss_kb", nil)
      median && quiescent && (median - quiescent)
    end

    # The increment for one more idle server or held stream between the
    # smallest and the largest fleet, with the middle one beside the line
    # through both.
    def idle_memory
      MEMORY_UNITS.each { |(heading, unit), kinds| memory_per(heading, unit, kinds) }
    end

    def memory_per(heading, unit, kinds)
      groups = @groups.select { |group| kinds.include?(group["kind"]) }
      return if groups.empty?

      line("### Memory per #{heading} on Ruby #{@ruby}")
      line
      smallest, middle, largest = Matrix::FLEET_SIZES
      rows = groups.group_by { |group| group["kind"] }.flat_map do |kind, sized|
        sized.flat_map { |group| ruby_entries(group) }.uniq.map do |entry|
          growth = Matrix::FLEET_SIZES.to_h { |size| [size, idle_growth(sized, entry, size)] }
          each = growth[largest] && growth[smallest] && (growth[largest] - growth[smallest]).fdiv(largest - smallest)
          line_at_middle = each && (growth[smallest] + (each * (middle - smallest))).round
          [Matrix::FLEET_KIND_LABELS.fetch(kind.to_sym), entry, *growth.values.map { |value| kilobytes(value) },
           kilobytes(line_at_middle), each ? format("%.1f kB", each) : "no claim"]
        end
      end
      table(["Fleet", "Entry", *Matrix::FLEET_SIZES.map { |size| "RSS growth at #{size}" },
             "Line at #{middle}", "Per #{unit}"], rows)
      line
      line("RSS growth is a run's median RSS in the window above its RSS before the fleet connected, as the median " \
           "across rounds. Per #{unit} is the growth from #{smallest} to #{largest} #{unit}s divided by " \
           "#{largest - smallest}, in the whole Ruby process.")
      line
    end

    # Nil unless the group of that size passed every run.
    def idle_growth(groups, entry, size)
      group = groups.find { |candidate| candidate["group"].end_with?("-n#{size}") }
      return unless group && complete?(group["group"])

      stats(passed(group["group"], entry).map { |run| rss_growth(run) })&.fetch("median")
    end

    def kilobytes(value) = value ? "#{value.round} kB" : "missing"
  end
end
