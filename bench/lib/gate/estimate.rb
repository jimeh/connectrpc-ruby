# frozen_string_literal: true

require_relative "../hardening/matrix"
require_relative "../load_soak/report"
require_relative "../supervisor"

module Bench
  module Gate
    # How long a unit takes: its tool's windows, plus the time around them as
    # measured on the machine of the committed baselines (bench/results).
    module Estimate
      # Loading a tool and checking its bundles, per unit.
      START_S = 2.5
      # Around one run's warm-up and window, and what each server, client or
      # stream of a fleet adds.
      RUN_S = 1.7
      PER_MEMBER_S = { "async-idle" => 0.017, "async-streams" => 0.002 }.freeze
      PER_CLIENT_S = 0.004
      PROBE_S = 2.5
      SOAK_LANE_S = 5
      SOAK_DURATION_S = 20

      module_function

      def seconds(unit, rounds)
        case unit.item
        when "soak" then START_S + (LoadSoak::Report::LANES.size * (SOAK_DURATION_S + SOAK_LANE_S))
        when "hardening" then START_S + Hardening::Matrix.runs.sum { |run| run.windows_s + PROBE_S }
        else START_S + (rounds * unit.group.entries.sum { |entry| run_seconds(unit.group, entry) })
        end
      end

      def run_seconds(group, entry)
        fleet = group.fleet
        return RUN_S + Timing.default.warmup + Timing.default.window unless fleet

        members = fleet.streams || fleet.servers
        RUN_S + fleet.warmup + fleet.window + (members * PER_MEMBER_S.fetch(entry.id, PER_CLIENT_S))
      end

      def duration(seconds)
        return "#{seconds.round} s" if seconds < 120
        return format("%.1f min", seconds / 60.0) if seconds < 7200

        format("%.1f h", seconds / 3600.0)
      end

      # Every unit in order, then the total of each item and of the whole run.
      def list(plan)
        estimates = plan.units.to_h { |unit| [unit, seconds(unit, plan.settings["rounds"])] }
        lines = estimates.map do |unit, time|
          format("%-48<id>s %-9<engine>s %5<time>d s", id: unit.id, engine: unit.engine, time: time)
        end
        totals = estimates.group_by { |unit, _| unit.item }.map do |item, rows|
          "#{item}: #{rows.size} units, #{duration(rows.sum(&:last))}"
        end
        [*lines, "", *totals, "total: #{estimates.size} units, #{duration(estimates.values.sum)}"].join("\n")
      end
    end
  end
end
