# frozen_string_literal: true

require_relative "../hardening/matrix"
require_relative "evidence"
require_relative "plan"
require_relative "store"
require_relative "verdict"

module Bench
  module Gate
    # Renders gate.md from a gate directory, also from a partial one. What to
    # expect comes from the plan, and only evidence that its check accepts
    # counts, so everything else shows as "not measured".
    class Report
      # settled: the measurement rules ask for no more rounds of its group.
      Cell = Data.define(:unit, :name, :entry, :results, :settled) do
        def outcome = Verdict.cell(results)
        def verdict = settled || outcome == Verdict::NOT_MEASURED ? outcome : Verdict::MORE_ROUNDS
        def close? = outcome != Verdict::NOT_MEASURED && results.any?(&:close?)
      end

      def initialize(store)
        @store = store
        @plan = store.plan
        @lines = []
        evidence
      end

      # The bench cells that the measurement rules give more rounds: every cell
      # whose passes drifted, or with a ratio so close to its limit that the
      # noise of three rounds could decide it. Whoever runs the gate has no
      # choice in it.
      attr_reader :extendable

      # The cells that stay inconclusive where more rounds are no option.
      def repeatable
        @cells.select { |cell| cell.verdict == Verdict::INCONCLUSIVE }.map { |cell| cell.unit.cell }.uniq
      end

      def render
        header
        overview
        unsettled
        replacements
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

      # Reads every complete block's units again, as the runner did.
      def evidence
        @problems = {}
        @evidence = @plan.blocks.flat_map do |block|
          attempt = @store.current(block)
          block.units.map { |unit| [unit, (figures(attempt, unit) if attempt)] }
        end.to_h
        judged = @plan.units.select { |unit| unit.pass == 1 && !unit.added && Verdict::METRICS.key?(unit.item) }
        cells = judged.flat_map { |unit| cells(unit) }
        @extendable = cells.select { |cell| cell.unit.rounds && !extended?(cell.unit) && cell.close? }
                           .map { |cell| cell.unit.cell }.uniq
        @cells = cells.map { |cell| cell.with(settled: !@extendable.include?(cell.unit.cell)) }
      end

      def figures(attempt, unit)
        found = Evidence.new(unit, @store.evidence(attempt, unit), source: @store.data["source"],
                                                                   cpus: @plan.cpus(unit))
        @problems[unit] = found.problem
        found.figures
      end

      def cells(unit)
        names = unit.group ? unit.group.entries.map { |entry| [unit.name, entry.id] } : Evidence::SOAK_SIDES
        names.map do |name, entry|
          passes = passes(unit).map { |units| units.map { |one| @evidence[one]&.fetch([name, entry], nil) || {} } }
          results = Verdict::METRICS.fetch(unit.item).map do |metric|
            values = passes.map { |parts| pooled(parts.map { |figures| figures[metric.id] }) }
            Verdict.judge(metric, values, @plan.engines)
          end
          Cell.new(unit, name, entry, results, true)
        end
      end

      # One pass's median over its first and added rounds, or nil when any of
      # them is missing.
      def pooled(parts) = (Verdict.median(parts.flatten) if parts.all?)

      # A cell's units by pass, each pass with its added unit, if any.
      def passes(unit)
        @passes ||= @plan.units.group_by(&:cell)
        @passes.fetch(unit.cell).group_by(&:pass).values
      end

      def extended?(unit) = passes(unit).first.size > 1

      # ---- header ----------------------------------------------------------

      def header
        data = @store.data
        environment = data["environment"]
        attempts = @plan.blocks.filter_map { |block| @store.current(block) }
        loads = attempts.flat_map { |attempt| attempt.units.values }
                        .flat_map { |state| [state["load_start"], state["load_end"]] }.filter_map { |load| load&.first }
        replaced = @plan.blocks.count { |block| @store.earlier(block).any? }
        line("# HTTP/2 engine gate")
        purpose = @plan.compares? ? "compares the owned engine with upstream" : "is an upstream baseline"
        line("Limits and method: `docs/plans/http2-engine.md`, D8. This report #{purpose}.")
        @lines.push(
          "- Revision: #{data['source']['revision']}",
          "- Machine: #{environment['machine'] || 'unnamed'}; #{environment['cpu_model']}, " \
          "#{environment['logical_cpus']} logical CPUs; kernel #{environment['kernel']}",
          "- CPU pinning: #{pinning}",
          "- Passes: #{@plan.engines.join(', ')}; rounds #{rounds}",
          "- Load average (1 min) at the units' starts and ends: " \
          "#{loads.empty? ? 'unknown' : loads.minmax.join(' to ')}",
          "- Units measured: #{@evidence.values.compact.size} of #{@plan.units.size}" \
          "#{"; blocks with earlier attempts: #{replaced}" if replaced.positive?}", ""
        )
        shortfalls.each { |text| line("**#{text}**") }
      end

      def rounds
        first = @plan.settings["rounds"]
        extended = @cells.map(&:unit).uniq.count { |unit| extended?(unit) }
        extended.zero? ? first.to_s : "#{first}, groups extended to #{first + Plan::ADDED_ROUNDS}: #{extended}"
      end

      # The soak takes no CPU sets.
      def pinning
        cpus = @plan.settings["cpus"]
        return "none" if cpus.empty?

        sets = cpus.map { |role, list| "#{role} #{list}" }.join(", ")
        @plan.items.include?("soak") ? "#{sets}; the soak is unpinned" : sets
      end

      # What keeps these results from being gate evidence at all.
      def shortfalls
        settings = @plan.settings
        texts = []
        texts << "The gate needs exactly #{Plan::ROUNDS} rounds." if settings["rounds"] != Plan::ROUNDS
        texts << "The gate needs separate CPU sets for client and server." unless Plan.separated?(settings["cpus"])
        texts.map { |text| "Not gate evidence: #{text}" }
      end

      def overview
        line("## Overview")
        rows = Verdict::METRICS.keys.intersection(@plan.items).map do |item|
          verdicts = @cells.select { |cell| cell.unit.item == item }.map(&:verdict).tally
          [item, verdicts.values.sum, *outcomes.map { |verdict| verdicts.fetch(verdict, 0) }]
        end
        table(["Item", "Cells", *outcomes], rows)
        line("A cell is one Ruby, group and variant with its TLS mode; nothing is pooled across cells. Values are " \
             "medians over a pass's rounds. Drift is the difference of an engine's two passes relative to the " \
             "smaller one, the larger of both engines. Above #{percent(Verdict::DRIFT_MOST)} in any metric the cell " \
             "is inconclusive. #{Verdict::MORE_ROUNDS.capitalize} means that the rules add rounds before they judge " \
             "the cell.")
        limits = @plan.items.flat_map { |item| Verdict::METRICS.fetch(item, []) }.uniq
        return unless @plan.compares?

        line("The ratio is the median of the owned passes over the median of the upstream passes. Limits: " \
             "#{limits.map { |metric| "#{metric.label} #{metric.limit}" }.join('; ')}.")
      end

      def outcomes
        compared = @plan.compares? ? [Verdict::PASS, Verdict::FAIL] : [Verdict::BASELINE]
        [*compared, Verdict::MORE_ROUNDS, Verdict::INCONCLUSIVE, Verdict::NOT_MEASURED]
      end

      def percent(share) = share.infinite? ? "no base" : format("%.1f%%", share * 100)

      def unsettled
        return if extendable.empty? && repeatable.empty?

        line("## Groups to measure further")
        if extendable.any?
          line("A cell in each of these drifted or is close to a limit, so every pass needs " \
               "#{Plan::ADDED_ROUNDS} more rounds: #{extendable.join(', ')}.")
        end
        if repeatable.any?
          line("These drifted where more rounds are no option, so they are measured again " \
               "from the start: #{repeatable.join(', ')}.")
        end
        line("This command does that, along with anything that is not measured yet:")
        line("```sh\n#{@plan.run_command(@store.directory, '--settle')}\n```")
      end

      def replacements
        rows = @plan.blocks.flat_map do |block|
          @store.earlier(block).map { |one| [block.id, one.number, one.cause, failures(block, one)] }
        end
        return if rows.empty?

        line("## Earlier attempts")
        line("None of their results count above. They stay in `attempts/<block>/<attempt>/`. A probe listed here " \
             "failed or had an error then and has another verdict now, or none. Its earlier failure counts unless " \
             "the cause explains it.")
        table(["Block", "Attempt", "Cause", "Probes that changed"], rows)
      end

      def failures(block, attempt)
        unit = block.units.first
        path = @store.evidence(attempt, unit)
        return "-" unless unit.item == "hardening" && File.exist?(path)

        now = @evidence[unit] || {}
        probes = Evidence.probes(File.readlines(path)).reject do |key, probe|
          probe["verdict"] == "pass" || probe["verdict"] == now.dig(key, "verdict")
        end
        probes.empty? ? "none" : probes.map { |key, probe| "#{key.join(' ')} (#{probe['verdict']})" }.join(", ")
      end

      def unfinished
        rows = @plan.blocks.filter_map do |block|
          problems = block.units.filter_map { |unit| "#{unit.id}: #{@problems[unit]}" if @problems[unit] }
          next if @store.current(block) && problems.empty?

          [block.id, problems.first || @store.attempts(block).last&.cause || "not run"]
        end
        return if rows.empty?

        line("## Blocks without evidence")
        table(%w[Block State], rows)
        line("Measure what is missing with:\n\n```sh\n#{@plan.run_command(@store.directory)}\n```")
      end

      # ---- results ---------------------------------------------------------

      def results(ruby, item)
        line("### #{item.capitalize}")
        rows = @cells.select { |cell| cell.unit.ruby == ruby && cell.unit.item == item }.flat_map do |cell|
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
        line("The probes' own verdicts (`docs/plans/hardening-probes.md`), from one pass per engine.")
        units = @plan.units.select { |unit| unit.ruby == ruby && unit.item == "hardening" }
        passes = units.map { |unit| @evidence[unit] || {} }
        keys = Hardening::Matrix.runs.map { |run| [run.probe.id, run.host, run.configuration.id] }
        names = units.map(&:engine)
        table(["Probe", "Host", "Configuration", *names],
              keys.map { |key| [*key, *passes.map { |probes| probes.dig(key, "verdict") || Verdict::NOT_MEASURED }] })
        return unless @plan.compares?

        line("Conditions that differ between the engines, with what each observed:")
        table(["Probe", "Host", "Configuration", "Condition", "Limit", *names],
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
