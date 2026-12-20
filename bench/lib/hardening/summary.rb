# frozen_string_literal: true

require "json"
require_relative "matrix"
require_relative "verdict"

module Bench
  module Hardening
    # Renders summary.md from a results.jsonl, also from a partial one: the
    # verdict matrix, each probe's unmet conditions with limit and observed
    # value, and the sibling, CPU and memory facts with their windows named.
    class Summary
      EXPOSURE = "With the default options a client can hold every admission slot with bodies it never ends. This " \
                 "result is a documented exposure either way: a pass only says that the slots stayed held and that " \
                 "siblings are refused promptly."

      attr_reader :probes

      def self.render(path) = new(File.readlines(path)).render

      def initialize(lines)
        records = lines.filter_map do |line|
          JSON.parse(line)
        rescue JSON::ParserError
          @partial = true
          nil
        end
        @environment = records.find { |record| record["type"] == "run_environment" } || {}
        @supervisor = records.find { |record| record["type"] == "supervisor" }
        @probes = records.select { |record| record["type"] == "probe" }
        @lines = []
      end

      def render
        header
        @probes.group_by { |record| record["ruby"] }.each do |ruby, records|
          line("## Ruby #{ruby}")
          matrix(records)
          unmet(records)
          siblings(records)
          processes(records)
        end
        "#{@lines.join("\n")}\n"
      end

      private

      def line(text = "") = @lines.push(text, "")

      def table(headings, rows)
        @lines << "| #{headings.join(' | ')} |" << "|#{' --- |' * headings.size}"
        rows.each { |row| @lines << "| #{row.map { |cell| cell.to_s.gsub('|', '/').tr("\n", ' ') }.join(' | ')} |" }
        @lines << ""
      end

      def header
        env = @environment
        settings = env["settings"] || {}
        status = @supervisor ? @supervisor["status"] : "incomplete (no supervisor record)"
        status += ", with an unreadable line" if @partial
        line("# HTTP/2 hardening probes")
        line("A failed condition is a result, not a broken run. Conditions and windows are defined in " \
             "`docs/plans/hardening-probes.md`.")
        @lines.push(
          "- Requested HTTP/2 engine: #{settings['engine']}; observed: #{observed_engines}",
          "- Run: #{status}; #{@probes.size} of #{settings['probes_selected']} selected probes recorded, " \
          "#{@probes.map { |probe| probe['verdict'] }.tally.map { |verdict, count| "#{count} #{verdict}" }.join(', ')}",
          "- Label: #{settings['label']}; machine: #{env['machine'] || 'unnamed'}; #{env['cpu_model']}, " \
          "#{env['logical_cpus']} logical CPUs; pinning #{settings['pinning'].to_json}",
          "- Revision: #{env['revision']}#{' (dirty tree)' if env['dirty']}; load average at start " \
          "#{Array(env['load_average']).join(' ')}",
          "- Elapsed: #{@supervisor ? "#{@supervisor['elapsed_s']} s" : 'unknown'}", ""
        )
      end

      def observed_engines
        engines = @probes.flat_map { |probe| probe.fetch("h2_engine", {}).values }
        engines.empty? ? "none" : engines.map { |roles| roles&.fetch("server") || "unreported" }.uniq.join(", ")
      end

      def matrix(records)
        line("### Verdicts")
        columns = records.map { |record| record.values_at("host", "configuration") }.uniq
        rows = records.map { |record| record["probe"] }.uniq.map do |probe|
          [probe, *columns.map do |column|
            found = records.find { |record| record.values_at("probe", "host", "configuration") == [probe, *column] }
            found ? found["verdict"] : "-"
          end]
        end
        table(["Probe", *columns.map { |column| column.join(" ") }], rows)
        line("`stalled-bodies` in the `default` configuration: #{EXPOSURE}") if
          records.any? { |record| record.values_at("probe", "configuration") == %w[stalled-bodies default] }
        ignored = records.flat_map { |record| (record["unsupported_options"] || {}).keys }.uniq
        return if ignored.empty?

        line("This revision has no #{ignored.map { |name| "`#{name}`" }.join(', ')} option, so the recommended " \
             "configurations ran without it.")
      end

      def unmet(records)
        line("### Unmet conditions")
        rows = records.flat_map do |record|
          name = record.values_at("probe", "host", "configuration")
          next [[*name, "error in #{record.dig('error', 'side')}", "", record.dig("error", "message"), "error"]] if
            record["error"]

          record["conditions"].reject { |condition| condition["result"] == Verdict::PASS }.map do |condition|
            [*name, *condition.values_at("condition", "limit", "observed", "result")]
          end
        end
        return line("None.") if rows.empty?

        table(%w[Probe Host Configuration Condition Limit Observed Result], rows)
      end

      def each_process(records)
        records.select { |record| record["report"] }.flat_map do |record|
          record.dig("report", "processes").map do |process|
            [*record.values_at("probe", "host", "configuration"), process["role"], *yield(record, process)]
          end
        end
      end

      def siblings(records)
        line("### Sibling calls")
        line("Successful calls of those started in each window, and p99 latency of the successful ones. Recovery is " \
             "from the attack's end to the end of the first successful call started after it.")
        rows = each_process(records) do |_record, process|
          windows = process.dig("sibling", "windows")
          [*%w[baseline attack tail].flat_map do |name|
            tally = windows.fetch(name)
            p99 = tally.dig("latency_ms", "p99")
            ["#{tally['ok'].to_i}/#{tally['calls'].to_i}#{Verdict.outcomes([tally])}", p99 ? format("%.2f", p99) : "-"]
          end, process.dig("sibling", "recovered_after_ms") || "never"]
        end
        table(["Probe", "Host", "Configuration", "Process", "Baseline ok", "Baseline p99 ms", "Attack ok",
               "Attack p99 ms", "Tail ok", "Tail p99 ms", "Recovered after ms"], rows)
      end

      def processes(records)
        line("### Server processes")
        line("CPU is the share of one core over the attack and the tail window. Idle RSS is absolute, before any " \
             "connection. Peak RSS covers attack and tail. Reactor lag, control queue depth and handler and fallback " \
             "calls cover the process's lifetime.")
        rows = each_process(records) do |record, process|
          rss = process.fetch("rss_kb")
          stats = record.fetch("stats", {})[process["pid"].to_s] || {}
          [*%w[attack tail].map { |name| process.dig("cpu", name, "share") || "-" },
           Verdict.megabytes(rss["idle"].to_i), Verdict.megabytes(Verdict.peak_rss(rss)),
           *%w[reactor_lag_max_ms control_queue_max handler_calls fallback_calls].map { |key| stats[key] || "-" },
           record.dig("report", "attack", "connections").size, record.dig("report", "attack", "frames"),
           record.dig("report", "stopped") || "-"]
        end
        table(["Probe", "Host", "Configuration", "Process", "CPU attack", "CPU tail", "Idle RSS", "Peak RSS",
               "Reactor lag max ms", "Control queue max", "Handler calls", "Fallback calls", "Attack connections",
               "Attack frames", "Stopped by"], rows)
      end
    end
  end
end
