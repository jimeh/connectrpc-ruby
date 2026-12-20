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
      # tries: the results of each measurement of the cell. decided: the first one
      # with a final verdict, or the last. settled: the measurement rules ask for
      # no more rounds of its group. shown: each measurement's figures that are
      # not judged.
      Cell = Data.define(:unit, :name, :entry, :tries, :shown, :settled) do
        def decided = tries.index { |results| Verdict::FINAL.include?(Verdict.cell(results)) } || (tries.size - 1)
        def results = tries[decided]
        def outcome = Verdict.cell(results)
        def title = Report.title(unit.item, [name, entry])
        def verdict = settled || outcome == Verdict::NOT_MEASURED ? outcome : Verdict::MORE_ROUNDS
        def close? = outcome != Verdict::NOT_MEASURED && results.any?(&:close?)
        def kept? = decided < tries.size - 1
        # Final verdicts of later measurements that are not the decided one.
        def contradicted? = tries.drop(decided + 1).any? { |later| contradicts?(later) }
        def contradicts?(later) = (Verdict::FINAL - [outcome]).include?(Verdict.cell(later))
        def label = "#{verdict}#{', kept' if kept?}#{', contradicted by a repeat' if contradicted?}"
      end

      # What names a cell within its group. The soak's cells are its servers.
      def self.title(item, key) = item == "soak" ? key.join(" ") : key.last

      def initialize(store)
        @store = store
        @plan = store.plan
        @lines = []
        evidence
      end

      # The cells that the measurement rules give more rounds: every cell
      # whose passes drifted, or with a ratio so close to its limit that the
      # noise of three rounds could decide it. Whoever runs the gate has no
      # choice in it.
      attr_reader :extendable

      # The cells that stay inconclusive with the added rounds.
      def repeatable
        @cells.select { |cell| cell.verdict == Verdict::INCONCLUSIVE }.map { |cell| cell.unit.cell }.uniq
      end

      def render
        header
        overview
        repeated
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

      # Reads the current attempts' units again, as the runner did.
      def evidence
        @figures = {}
        @problems = {}
        @evidence = @plan.blocks.flat_map do |block|
          attempt = @store.current(block)
          block.units.map { |unit| [unit, (figures(attempt, unit) if attempt)&.then { |found| found if found.any? }] }
        end.to_h
        judged = @plan.units.select { |unit| Verdict::METRICS.key?(unit.item) }.uniq(&:cell)
        cells = judged.flat_map { |unit| cells(unit) }
        @extendable = cells.select { |cell| !extended?(cell.unit) && cell.close? }.map { |cell| cell.unit.cell }.uniq
        @cells = cells.map { |cell| cell.with(settled: !@extendable.include?(cell.unit.cell)) }
      end

      def figures(attempt, unit)
        @figures[[attempt.number, unit]] ||= begin
          found = Evidence.new(unit, @store.evidence(attempt, unit), source: @store.data["source"],
                                                                     cpus: @plan.cpus(unit))
          @problems[unit] = found.problem if found.problem
          found.figures || {}
        end
      end

      def entries(unit)
        unit.group ? unit.group.entries.map { |entry| [unit.name, entry.id] } : Evidence::SOAK_SERVERS
      end

      def cells(unit)
        entries(unit).map do |key|
          tries, shown = [Verdict::METRICS, Verdict::SHOWN].map do |metrics|
            @plan.measurements(unit.cell).map { |blocks| judge(metrics[unit.item], key, blocks.flat_map(&:units)) }
          end
          Cell.new(unit, *key, tries, shown, true)
        end
      end

      def judge(metrics, key, units)
        passes = units.group_by(&:pass).sort.map do |_, rounds|
          rounds.map { |one| @evidence[one]&.fetch(key, nil) || {} }
        end
        metrics.map do |metric|
          Verdict.judge(metric, passes.map { |parts| pooled(parts.map { |part| part[metric.id] }) }, @plan.engines)
        end
      end

      # One pass's median over all of its rounds, or nil when any of them is
      # missing.
      def pooled(parts) = (Verdict.median(parts.flatten) if parts.all?)

      def extended?(unit) = @plan.measurements(unit.cell).first.size > 1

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
          "- Rubies: #{@plan.rubies.join(', ')}; items: #{@plan.items.join(', ')}" \
          "#{"; groups: #{@plan.settings['groups'].join(', ')}" if @plan.settings['groups']}",
          *("- Speed groups: #{speed_groups}" if @plan.items.intersect?(Plan::SPEED_ITEMS)),
          "- Passes: #{@plan.engines.join(', ')}; rounds #{rounds}",
          "- Load average (1 min) at the units' starts and ends: " \
          "#{loads.empty? ? 'unknown' : loads.minmax.join(' to ')}",
          "- Units measured: #{@evidence.values.compact.size} of #{@plan.units.size}" \
          "#{"; blocks with earlier attempts: #{replaced}" if replaced.positive?}", ""
        )
        shortfalls.each { |text| line("**#{text}**") }
        omissions = @plan.omissions
        line("**Not the whole gate: this run leaves out #{omissions.join(', ')}.**") if omissions.any?
      end

      def rounds
        first = @plan.settings["rounds"]
        extended = @cells.map(&:unit).uniq.count { |unit| extended?(unit) }
        extended.zero? ? first.to_s : "#{first}, groups extended to #{first + Plan::ADDED_ROUNDS}: #{extended}"
      end

      def speed_groups
        counts = (@plan.items & Plan::SPEED_ITEMS).map do |item|
          matrix = Plan.new({ "items" => [item], "full" => true })
          "#{@plan.groups(item).size} of the matrix's #{matrix.groups(item).size} #{item} groups"
        end
        "#{counts.join(', ')}; the gate compares `#{Plan::GATE_SPEED_GROUPS.join('`, `')}`"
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
             "smaller one, the larger of both engines. A metric that misses its limit without a drift of more than " \
             "#{percent(Verdict::DRIFT_MOST)} fails its cell. Otherwise a metric with more drift makes the cell " \
             "inconclusive. #{Verdict::MORE_ROUNDS.capitalize} means that the rules add rounds before they judge " \
             "the cell. A cell that was decided keeps its verdict when its group is repeated for another cell.")
        shown = @plan.items.flat_map { |item| Verdict::SHOWN[item] }.map(&:label)
        line("Shown for information, without a limit or a say in any verdict: #{shown.join('; ')}.") if shown.any?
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

      # What every measurement of a repeated group showed, since only the first
      # final one counts.
      def repeated
        cells = @cells.select { |cell| cell.tries.size > 1 }
        return if cells.empty?

        line("## Repeated groups")
        line("Every measurement of each cell whose group was repeated. The first final verdict counts. Verdicts that " \
             "a later measurement contradicts: #{cells.count(&:contradicted?)}.")
        metrics = cells.flat_map { |cell| cell.results.map(&:metric) }.uniq
        table(["Group", "Cell", "Measurement", *metrics.map { |metric| "#{metric.label}: ratio, drift" }, "Verdict"],
              cells.flat_map { |cell| cell.tries.each_index.map { |index| measurement(cell, index, metrics) } })
      end

      def measurement(cell, index, metrics)
        results = cell.tries[index]
        figures = metrics.map do |metric|
          found = results.find { |result| result.metric == metric }
          [found&.ratio, found&.drift].map { |share| share ? percent(share) : "-" }.join(", ")
        end
        note = if index == cell.decided then " (counts)"
               elsif index > cell.decided && cell.contradicts?(results) then " (contradicts)"
               end
        [cell.unit.cell, cell.title, index.zero? ? "first" : "repeat #{index}", *figures,
         "#{Verdict.cell(results)}#{note}"]
      end

      def unsettled
        return if extendable.empty? && repeatable.empty?

        line("## Groups to measure further")
        if extendable.any?
          line("A cell in each of these drifted or is close to a limit, so every pass needs " \
               "#{Plan::ADDED_ROUNDS} more rounds: #{extendable.join(', ')}.")
        end
        if repeatable.any?
          line("These still drifted with the added rounds, so they are measured again from the start: " \
               "#{repeatable.join(', ')}.")
        end
        line("This command does that, along with anything that is not measured yet:")
        line("```sh\n#{@plan.run_command(@store.directory, '--settle')}\n```")
      end

      def replacements
        rows = @plan.blocks.flat_map do |block|
          @store.earlier(block).map { |one| [block.id, one.number, one.cause, shortcomings(block, one)] }
        end
        return if rows.empty?

        line("## Earlier attempts")
        line("Their results stay in `attempts/<block>/<attempt>/` and count nowhere above. The last column has what " \
             "they showed all the same: the ratios that missed a limit, over the passes that had finished, and the " \
             "probes that did not pass and have another verdict now. A probe's earlier failure counts unless the " \
             "cause explains it.")
        table(["Block", "Attempt", "Cause", "Missed then"], rows)
      end

      def shortcomings(block, attempt)
        return failures(block.units.first, attempt) if block.item == "hardening"

        ratios = ratios(block, attempt)
        return "not compared" if ratios.empty?

        missed = ratios.reject { |_, metric, ratio| metric.meets?(ratio) }.map do |key, metric, ratio|
          "#{self.class.title(block.item, key)} #{metric.label} #{percent(ratio)}"
        end
        missed.empty? ? "none" : missed.join(", ")
      end

      # Each metric's ratio over the passes that an attempt had finished, with
      # every round of the block.
      def ratios(block, attempt)
        planned = block.units.group_by(&:pass)
        rounds = attempt.accepted.group_by(&:pass).select { |pass, units| units == planned[pass] }
        entries(block.units.first).product(Verdict::METRICS.fetch(block.item)).filter_map do |key, metric|
          values = (1..@plan.engines.size).map do |pass|
            pooled(rounds.fetch(pass, []).map { |unit| figures(attempt, unit).dig(key, metric.id) }) if rounds[pass]
          end
          ratio = Verdict.ratio(values, @plan.engines)
          [key, metric, ratio] if ratio
        end
      end

      def failures(unit, attempt)
        path = @store.evidence(attempt, unit)
        return "no results" unless File.size?(path)

        now = @evidence[unit] || {}
        failed = Evidence.probes(File.readlines(path)).filter_map do |key, probe|
          "#{key.join(' ')} (#{probe['verdict']})" unless ["pass", now.dig(key, "verdict")].include?(probe["verdict"])
        end
        failed.empty? ? "none" : failed.join(", ")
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
          (cell.results + cell.shown[cell.decided]).map do |result|
            [cell.name, cell.entry, result.metric.label, *result.values.map { |value| number(value, result.metric) },
             result.drift ? percent(result.drift) : "-", *([ratio(result)] if @plan.compares?),
             result.verdict == Verdict::NOT_JUDGED ? result.verdict : cell.label]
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
        latencies(keys, passes, names)
        return unless @plan.compares?

        line("Conditions that differ between the engines, with what each observed:")
        table(["Probe", "Host", "Configuration", "Condition", "Limit", *names],
              keys.flat_map { |key| differing(key, passes, names) })
      end

      # An engine can slow siblings down a lot and still meet the probes' limit.
      def latencies(keys, passes, names)
        line("Sibling p99 latency in ms, before the attack and during it. It is for information and decides nothing: " \
             "the limit is among the probes' conditions, and `stalled-bodies` has none. A window with fewer than " \
             "#{Hardening::Verdict::P99_CALLS} successful calls has their number beside it, since its p99 is little " \
             "more than the slowest call. `-` means that no call succeeded.")
        rows = keys.flat_map do |key|
          measured = passes.map { |probes| sibling_p99(probes[key]) }
          measured.flat_map(&:keys).uniq.map do |role|
            [*key, role, *measured.flat_map { |processes| processes.fetch(role, [Verdict::NOT_MEASURED] * 2) }]
          end
        end
        table(["Probe", "Host", "Configuration", "Process",
               *names.flat_map { |name| ["#{name}, before", "#{name}, attack"] }], rows)
      end

      # Process role => its siblings' p99 before and during the attack.
      def sibling_p99(probe)
        probe.to_h.dig("report", "processes").to_a.to_h do |process|
          [process["role"], %w[baseline attack].map do |window|
            p99_cell(process.dig("sibling", "windows", window))
          end]
        end
      end

      def p99_cell(tally)
        return Verdict::NOT_MEASURED unless tally
        return "-" unless (p99 = tally.dig("latency_ms", "p99"))

        few = " (#{tally['ok']} calls)" if tally["ok"] < Hardening::Verdict::P99_CALLS
        "#{format('%.1f', p99)}#{few}"
      end

      # Only passes that measured the probe can differ from each other.
      def differing(key, passes, names)
        conditions = passes.map { |probes| probes.dig(key, "conditions").to_a.to_h { |one| [one["condition"], one] } }
        conditions.flat_map(&:keys).uniq.filter_map do |name|
          found = conditions.map { |pass| pass[name] }
          next if found.compact.map { |one| one["result"] }.uniq.size < 2

          [*key, name, limits(found, names),
           *found.map { |one| one ? "#{one['result']} (#{one['observed']})" : Verdict::NOT_MEASURED }]
        end
      end

      # A limit relative to the run's own baseline can differ between engines.
      def limits(found, names)
        limits = names.zip(found).filter_map { |name, one| [name, one["limit"]] if one }
        return limits.first.last if limits.map(&:last).uniq.one?

        limits.map { |name, limit| "#{name}: #{limit}" }.join("; ")
      end
    end
  end
end
