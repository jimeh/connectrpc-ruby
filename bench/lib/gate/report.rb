# frozen_string_literal: true

require_relative "../hardening/summary"
require_relative "../load_soak/summary"
require_relative "../summary"
require_relative "plan"
require_relative "store"
require_relative "verdict"

module Bench
  module Gate
    # Renders gate.md from a gate directory, also from a partial one. What to
    # expect comes from the plan, so evidence that is missing, failed or from
    # another engine than the pass asked for shows as "not measured".
    class Report
      # Each soak lane and role that runs connectrpc-async's HTTP/2.
      SOAK_SIDES = [%w[transport client], %w[async server], %w[falcon server], %w[falcon client]].freeze
      ROUNDS = 5

      Cell = Data.define(:ruby, :item, :unit, :name, :entry, :results) do
        def verdict = Verdict.cell(results)
      end

      def initialize(directory, store: Store.load(directory))
        @directory = directory
        @store = store
        @plan = Plan.new(store.data["settings"])
        @observed = {}
        @lines = []
      end

      def render
        evidence
        header
        overview
        repeats
        unfinished
        @plan.rubies.each do |ruby|
          line("## Ruby #{ruby}")
          Verdict::METRICS.each_key { |item| results(ruby, item) if @plan.items.include?(item) }
          hardening(ruby) if @plan.items.include?("hardening")
        end
        "#{@lines.join("\n").rstrip}\n"
      end

      private

      def line(text = "") = @lines.push(text, "")

      def table(headings, rows)
        return line("(none)") if rows.empty?

        @lines << "| #{headings.join(' | ')} |" << "|#{' --- |' * headings.size}"
        rows.each { |row| @lines << "| #{row.map { |cell| cell.to_s.gsub('|', '/') }.join(' | ')} |" }
        @lines << ""
      end

      # ---- evidence --------------------------------------------------------

      # Reads every complete unit: its figures keyed by [name, entry], or a
      # hardening unit's probes. A unit with a run on another engine has none.
      def evidence
        @evidence = @plan.units.to_h { |unit| [unit, (figures(unit) if @store.complete?(unit))] }
        judged = @plan.units.select { |unit| unit.pass == 1 && Verdict::METRICS.key?(unit.item) }
        @cells = judged.flat_map { |unit| cells(unit) }
      end

      def figures(unit)
        engines, found = case unit.item
                         when "soak" then soak(unit)
                         when "hardening" then probes(unit)
                         else bench(unit)
                         end
        @observed[unit] = engines
        found if engines == [unit.engine]
      end

      def bench(unit)
        summary = Summary.new(@store.evidence(unit))
        [summary.engines, summary.medians.transform_keys { |_ruby, group, entry| [group, entry] }]
      end

      def soak(unit)
        summary = LoadSoak::Summary.new(File.readlines(@store.evidence(unit)))
        [summary.engines.values_at(*SOAK_SIDES).uniq, summary.rss]
      end

      def probes(unit)
        probes = Hardening::Summary.new(File.readlines(@store.evidence(unit))).probes
        [probes.flat_map { |probe| Array(probe["h2_engine"]).map { |engines| engines.to_h["server"] } }.uniq,
         probes.to_h { |probe| [probe.values_at("probe", "host", "configuration"), probe] }]
      end

      def cells(unit)
        names = unit.group ? unit.group.entries.map { |entry| [unit.name, entry.id] } : SOAK_SIDES
        names.map do |name, entry|
          figures = passes(unit).map { |pass| @evidence[pass]&.fetch([name, entry], nil) || {} }
          results = Verdict::METRICS.fetch(unit.item).map do |metric|
            Verdict.judge(metric, figures.map { |figure| figure[metric.id] }, @plan.engines)
          end
          Cell.new(unit.ruby, unit.item, unit, name, entry, results)
        end
      end

      def passes(unit)
        @passes ||= @plan.units.group_by(&:cell)
        @passes.fetch(unit.cell)
      end

      # ---- header ----------------------------------------------------------

      def header
        data = @store.data
        environment = data["environment"]
        states = @plan.units.map { |unit| @store.state(unit) }
        loads = states.flat_map { |state| [state["load_start"], state["load_end"]] }.filter_map { |load| load&.first }
        repeats = states.sum { |state| state.fetch("repeats", 0) }
        line("# HTTP/2 engine gate")
        purpose = @plan.compares? ? "compares the owned engine with upstream" : "is an upstream baseline"
        line("Limits and method: `docs/plans/http2-engine.md`, D8. This report #{purpose}.")
        @lines.push(
          "- Revision: #{data['revision']}#{' (dirty tree)' if data['dirty']}",
          "- Machine: #{environment['machine'] || 'unnamed'}; #{environment['cpu_model']}, " \
          "#{environment['logical_cpus']} logical CPUs; kernel #{environment['kernel']}",
          "- CPU pinning: #{pinning}",
          "- Passes: #{@plan.engines.join(', ')}; engines observed: #{observed}; rounds #{@plan.settings['rounds']}",
          "- Load average (1 min) at the units' starts and ends: " \
          "#{loads.empty? ? 'unknown' : loads.minmax.join(' to ')}",
          "- Units complete: #{@plan.units.count { |unit| @store.complete?(unit) }} of #{@plan.units.size}" \
          "#{"; #{repeats} repeated after a first result" if repeats.positive?}", ""
        )
        shortfalls.each { |text| line("**#{text}**") }
      end

      # The soak takes no CPU sets.
      def pinning
        cpus = @plan.settings["cpus"]
        return "none" if cpus.empty?

        sets = cpus.map { |role, list| "#{role} #{list}" }.join(", ")
        @plan.items.include?("soak") ? "#{sets}; the soak is unpinned" : sets
      end

      def observed
        engines = @observed.values.flatten.uniq.map { |engine| engine || "unreported" }
        engines.empty? ? "none" : engines.join(", ")
      end

      # What keeps these results from being gate evidence at all.
      def shortfalls
        settings = @plan.settings
        texts = []
        texts << "The tree was not known to be clean." unless @store.data["dirty"] == false
        texts << "The gate needs #{ROUNDS} rounds." if settings["rounds"] < ROUNDS
        texts << "The gate needs pinned CPUs." if settings["cpus"].empty?
        texts.map { |text| "Not gate evidence: #{text}" }
      end

      def overview
        line("## Overview")
        rows = Verdict::METRICS.keys.intersection(@plan.items).map do |item|
          verdicts = @cells.select { |cell| cell.item == item }.map(&:verdict).tally
          [item, verdicts.values.sum, *outcomes.map { |verdict| verdicts.fetch(verdict, 0) }]
        end
        table(["Item", "Cells", *outcomes], rows)
        line("A cell is one Ruby, group and variant with its TLS mode; nothing is pooled across cells. Values are " \
             "medians over a pass's rounds. Drift is the difference of the two upstream passes relative to the " \
             "smaller one. Above #{percent(Verdict::DRIFT_MOST)} in any metric the cell is inconclusive.")
        limits = @plan.items.flat_map { |item| Verdict::METRICS.fetch(item, []) }.uniq
        return unless @plan.compares?

        line("The ratio is the median of the owned passes over the median of the upstream passes. Limits: " \
             "#{limits.map { |metric| "#{metric.label} #{metric.limit}" }.join('; ')}.")
      end

      def outcomes
        compared = @plan.compares? ? [Verdict::PASS, Verdict::FAIL] : [Verdict::BASELINE]
        [*compared, Verdict::INCONCLUSIVE, Verdict::NOT_MEASURED]
      end

      def percent(share) = share.infinite? ? "no base" : format("%.1f%%", share * 100)

      def repeats
        units = @cells.select { |cell| cell.verdict == Verdict::INCONCLUSIVE }.map { |cell| cell.unit.cell }.uniq
        return if units.empty?

        line("## Inconclusive units")
        line("These #{units.size} units drifted. This command measures just them again, in every pass:")
        line("```sh\n#{@plan.run_command(@directory, '--repeat', units.join(','))}\n```")
      end

      def unfinished
        rows = @plan.units.reject { |unit| @evidence[unit] }.map do |unit|
          [unit.id, @store.complete?(unit) ? "measured #{@observed[unit].join(', ')}" : status(unit)]
        end
        return if rows.empty?

        line("## Units without evidence")
        table(%w[Unit State], rows)
        line("Run what is missing with:\n\n```sh\n#{@plan.run_command(@directory)}\n```")
      end

      def status(unit)
        state = @store.state(unit)
        return "not run" if state.empty?
        return "results missing" if state["status"] == "passed"

        "#{state['status']}#{" (exit #{state['exit_status']})" if state['exit_status']}"
      end

      # ---- results ---------------------------------------------------------

      def results(ruby, item)
        line("### #{item.capitalize}")
        rows = @cells.select { |cell| cell.ruby == ruby && cell.item == item }.flat_map do |cell|
          cell.results.map do |result|
            [cell.name, cell.entry, result.metric.label, *result.values.map { |value| number(value, result.metric) },
             result.drift ? percent(result.drift) : "-", *([ratio(result)] if @plan.compares?), cell.verdict]
          end
        end
        table([item == "soak" ? "Workload" : "Group", item == "soak" ? "Side" : "Variant", "Metric", *pass_names,
               "Drift", *(["Owned / upstream"] if @plan.compares?), "Cell"], rows)
      end

      def pass_names = @plan.engines.each_with_index.map { |engine, index| "Pass #{index + 1} #{engine}" }
      def number(value, metric) = value ? format("%.#{metric.digits}f", value) : Verdict::NOT_MEASURED
      def ratio(result) = result.ratio ? percent(result.ratio) : "-"

      def hardening(ruby)
        line("### Hardening")
        line("The probes' own verdicts (`docs/plans/hardening-probes.md`). The gate sets no limit on how passes may " \
             "differ, so this section has no verdict of its own.")
        units = @plan.units.select { |unit| unit.ruby == ruby && unit.item == "hardening" }
        passes = units.map { |unit| @evidence[unit] || {} }
        keys = Hardening::Matrix.runs.map { |run| [run.probe.id, run.host, run.configuration.id] }
        table(["Probe", "Host", "Configuration", *pass_names],
              keys.map { |key| [*key, *passes.map { |probes| probes.dig(key, "verdict") || Verdict::NOT_MEASURED }] })
        line("Conditions that differ between passes, with what each observed:")
        table(["Probe", "Host", "Configuration", "Condition", "Limit", *pass_names],
              keys.flat_map { |key| differing(key, passes) })
      end

      # Only passes that measured the probe can differ from each other.
      def differing(key, passes)
        conditions = passes.map { |probes| probes.dig(key, "conditions").to_a.to_h { |one| [one["condition"], one] } }
        conditions.flat_map(&:keys).uniq.filter_map do |name|
          found = conditions.map { |pass| pass[name] }
          next if found.compact.map { |one| one["result"] }.uniq.size < 2

          [*key, name, found.compact.first["limit"],
           *found.map { |one| one ? "#{one['result']} (#{one['observed']})" : Verdict::NOT_MEASURED }]
        end
      end
    end
  end
end
