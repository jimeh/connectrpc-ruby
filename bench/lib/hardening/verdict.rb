# frozen_string_literal: true

require_relative "matrix"

module Bench
  module Hardening
    # Pure functions from a probe's record to its pass conditions. Each
    # condition states its limit and what was observed. "not measured" means
    # the evidence for it is missing, which is never a pass.
    module Verdict # rubocop:disable Metrics/ModuleLength
      P99_FACTOR = 2
      P99_CALLS = 100
      RSS_GROWTH_KB = 100 * 1024
      CONTROL_QUEUE = 1024
      STALL_RELEASE_MS = 31_000
      SILENT_CLOSE_MS = 11_000
      IDLE_CLOSE_MS = 66_000
      CALM = "ENHANCE_YOUR_CALM"
      # The connection error each fatal bomb must cause: a header list that
      # passes the limit before its last fragment, and a malformed block.
      FATAL_BOMBS = { "hpack-bomb" => "PROTOCOL_ERROR", "hpack-integer" => "COMPRESSION_ERROR" }.freeze
      FAILURES = %w[refused reset status goaway closed timeout invalid].freeze

      PASS = "pass"
      FAIL = "fail"
      NOT_MEASURED = "not measured"

      module_function

      # The record's conditions, in the order the contract lists them.
      def conditions(record)
        report = record.fetch("report")
        probe = Matrix::PROBES.fetch(record.fetch("probe"))
        list = report.fetch("processes").flat_map do |process|
          own = [memory(process)]
          own.unshift(siblings(process), latency(process)) unless probe.kind == :stall
          own
        end
        list.concat(specific(probe, record, report))
      end

      def verdict(conditions) = conditions.all? { |condition| condition["result"] == PASS } ? PASS : FAIL

      def condition(name, limit, observed, result)
        result = result ? PASS : FAIL unless result.is_a?(String)
        { "condition" => name, "limit" => limit, "observed" => observed, "result" => result }
      end

      def specific(probe, record, report)
        attack = report.fetch("attack")
        case probe.kind
        when :reset_flood then [calmed(attack)]
        when :frame_flood
          queue = [control_queue(record)]
          probe.id == "ping-flood" ? [pings(attack, record), *queue] : queue
        when :bomb then [refused(attack), followed(attack, "the next request on the same connection succeeds")]
        when :fatal_bomb
          [ended(attack, FATAL_BOMBS.fetch(probe.id)), followed(attack, "a request on a new connection then succeeds")]
        when :stall then stalled(record, report, attack)
        when :idle then idle(attack)
        when :http1 then [heads(attack)]
        end
      end

      # ---- every probe -----------------------------------------------------

      def siblings(process)
        windows = process.dig("sibling", "windows")
        counts = %w[attack tail].map { |name| windows.fetch(name, {}) }
        calls = counts.sum { |count| count.fetch("calls", 0) }
        ok = counts.sum { |count| count.fetch("ok", 0) }
        name = "#{process['role']} process: sibling calls succeed in attack and tail"
        return condition(name, "all", "no call started", NOT_MEASURED) if calls.zero?

        condition(name, "all", "#{ok} of #{calls} succeeded#{outcomes(counts)}", ok == calls)
      end

      # ", 3 refused, 1 timeout" for the failed calls of some tallies.
      def outcomes(tallies)
        totals = FAILURES.to_h do |outcome|
          [outcome, tallies.sum { |tally| (value = tally[outcome]).is_a?(Hash) ? value.values.sum : value.to_i }]
        end
        totals.select { |_, count| count.positive? }.map { |outcome, count| ", #{count} #{outcome}" }.join
      end

      def latency(process)
        windows = process.dig("sibling", "windows")
        baseline, attack = windows.values_at("baseline", "attack")
        name = "#{process['role']} process: sibling p99 in the attack window"
        few = { "baseline" => baseline, "attack" => attack }.find { |_, tally| tally.to_h["ok"].to_i < P99_CALLS }
        if few
          return condition(name, "#{P99_FACTOR}x baseline p99",
                           "#{few.last.to_h['ok'].to_i} successful calls in the #{few.first} window, " \
                           "#{P99_CALLS} needed", NOT_MEASURED)
        end

        base, observed = [baseline, attack].map { |tally| tally.dig("latency_ms", "p99") }
        condition(name, "#{format('%.2f', base * P99_FACTOR)} ms (#{P99_FACTOR}x baseline #{format('%.2f', base)} ms)",
                  format("%.2f ms", observed), observed <= base * P99_FACTOR)
      end

      # The largest sample in the sampling window, or the kernel's high-water
      # mark when it rose in that window. A mark that did not rise belongs to
      # an earlier time and says nothing about this one.
      def peak_rss(rss)
        first, last = rss.values_at("hwm_start", "hwm_end").map(&:to_i)
        last > first ? [last, rss["peak_sampled"].to_i].max : rss["peak_sampled"].to_i
      end

      def memory(process)
        rss = process.fetch("rss_kb")
        limit = rss["idle"].to_i + RSS_GROWTH_KB
        peak = peak_rss(rss)
        name = "#{process['role']} process: peak RSS in attack and tail"
        return condition(name, megabytes(limit), "no sample", NOT_MEASURED) unless
          rss["samples"].to_i.positive? && rss["idle"].to_i.positive?

        condition(name, "#{megabytes(limit)} (idle #{megabytes(rss['idle'])} + 100 MB)", megabytes(peak), peak <= limit)
      end

      def megabytes(kilobytes) = format("%.1f MB", kilobytes / 1024.0)

      # ---- floods ----------------------------------------------------------

      def calmed(attack)
        ends = attack.fetch("connections")
        condition("every attack connection ends with GOAWAY #{CALM}", "all", tally_ends(ends),
                  ends.empty? ? NOT_MEASURED : ends.all? { |connection| calm?(connection) })
      end

      def calm?(connection) = connection["end"] == "goaway" && connection.dig("goaway", "code") == CALM

      def tally_ends(connections)
        return "no attack connection" if connections.empty?

        connections.map { |connection| describe_end(connection) }.tally
                   .map { |text, count| "#{count} #{text}" }.join(", ")
      end

      def describe_end(connection)
        goaway = connection["goaway"]
        return connection["end"].to_s unless connection["end"] == "goaway" && goaway

        "GOAWAY #{goaway['code']}#{" #{goaway['debug']}" unless goaway['debug'].to_s.empty?}"
      end

      # The full-queue failure closes the socket without a GOAWAY, so it
      # counts only when the attacked process's queue did reach its limit.
      def pings(attack, record)
        ends = attack.fetch("connections")
        full = control_queue_max(record, attacked(record)["pid"]) == CONTROL_QUEUE
        passed = ends.all? do |connection|
          next true if calm?(connection) && connection.dig("goaway", "debug") == "too_many_pings"

          full && !%w[goaway open].include?(connection["end"])
        end
        condition("every attack connection ends with too_many_pings or a full control queue", "all", tally_ends(ends),
                  ends.empty? ? NOT_MEASURED : passed)
      end

      def attacked(record)
        record.dig("report", "processes").find { |process| process["role"] == "attacked" }
      end

      def control_queue_max(record, pid) = record.fetch("stats", {}).dig(pid.to_s, "control_queue_max")

      def control_queue(record)
        depths = record.dig("report", "processes").map { |process| control_queue_max(record, process["pid"]) }
        name = "control queue high-water mark (process lifetime)"
        return condition(name, "#{CONTROL_QUEUE} frames", "not observed", NOT_MEASURED) if depths.any?(&:nil?)

        condition(name, "#{CONTROL_QUEUE} frames", "#{depths.max} frames", depths.max <= CONTROL_QUEUE)
      end

      # ---- HPACK bombs -----------------------------------------------------

      def refused(attack)
        sent = attack.fetch("bombs")
        condition("every bomb's stream is refused", "all 431 or RST_STREAM #{CALM}",
                  counted(sent.map { |bomb| bomb_verdict(bomb) }),
                  sent.empty? ? NOT_MEASURED : sent.all? { |bomb| refused?(bomb) })
      end

      # A connection that stayed open names what its bomb got instead.
      def ended(attack, code)
        sent = attack.fetch("bombs")
        ends = sent.map do |bomb|
          connection = bomb.fetch("connection")
          connection["end"] == "open" ? "open after #{bomb_verdict(bomb)}" : describe_end(connection)
        end
        condition("every bomb's connection ends with GOAWAY #{code}", "all", counted(ends),
                  sent.empty? ? NOT_MEASURED : sent.all? { |bomb| bomb.dig("connection", "goaway", "code") == code })
      end

      def followed(attack, name)
        outcomes = attack.fetch("bombs").map { |bomb| bomb.dig("follow_up", "outcome") || "not made" }
        condition(name, "all", counted(outcomes), outcomes.empty? ? NOT_MEASURED : outcomes.all?("ok"))
      end

      def refused?(bomb) = bomb["status"] == 431 || (bomb["verdict"] == "reset" && bomb["code"] == CALM)

      def bomb_verdict(bomb)
        return "status #{bomb['status']}" if bomb["status"].to_i.positive?
        return "no verdict" if bomb["verdict"] == "timeout"

        [bomb["verdict"], bomb["code"]].reject { |part| part.to_s.empty? }.join(" ")
      end

      def counted(values) = values.empty? ? "none" : values.tally.map { |value, count| "#{count} #{value}" }.join(", ")

      # ---- stalled bodies --------------------------------------------------

      def stalled(record, report, attack)
        windows = attacked("report" => report).dig("sibling", "windows")
        return [refused_while_held(windows["held"])] if record["configuration"] == "default"

        times = attack.fetch("streams").map { |stream| stream["released_after_ms"] }
        late = times.count { |time| time.nil? || time > STALL_RELEASE_MS }
        held = times.count(&:nil?)
        slowest = times.compact.max
        observed = "#{held} of #{times.size} never released"
        observed += format(", slowest release %.1f s", slowest / 1000.0) if slowest
        [condition("every held stream is released after its HEADERS", "#{STALL_RELEASE_MS / 1000} s", observed,
                   times.empty? ? NOT_MEASURED : late.zero?), after_release(windows["after_release"])]
      end

      def after_release(tally)
        name = "sibling calls succeed after the last release"
        return condition(name, "all, at least 1", "no call after a last release", NOT_MEASURED) if
          tally.to_h["calls"].to_i.zero?

        condition(name, "all, at least 1", "#{tally['ok']} of #{tally['calls']} succeeded#{outcomes([tally])}",
                  tally["ok"] == tally["calls"])
      end

      def refused_while_held(tally)
        name = "sibling calls are refused, not left waiting, while every slot is held"
        return condition(name, "all refused", "no call while every slot was held", NOT_MEASURED) if
          tally.to_h["calls"].to_i.zero?

        refused = tally.fetch("refused").values.sum
        condition(name, "all refused", "#{tally['ok']} of #{tally['calls']} succeeded#{outcomes([tally])}",
                  refused == tally["calls"])
      end

      # ---- idle sockets and HTTP/1 heads -----------------------------------

      def idle(attack)
        by_kind = attack.fetch("sockets").group_by { |socket| socket["kind"] }
        { "tcp" => ["silent TCP sockets close", SILENT_CLOSE_MS],
          "tls" => ["silent TLS sockets close", SILENT_CLOSE_MS],
          "http2" => ["idle HTTP/2 connections close", IDLE_CLOSE_MS] }.map do |kind, (name, limit)|
          times = by_kind.fetch(kind, []).map { |socket| socket["closed_after_ms"] }
          next condition(name, "#{limit / 1000} s", "no socket", NOT_MEASURED) if times.empty?

          observed = times.compact.empty? ? "" : format("slowest %.1f s, ", times.compact.max / 1000.0)
          condition(name, "#{limit / 1000} s", "#{observed}#{times.count(&:nil?)} of #{times.size} still open",
                    times.all? { |time| time && time <= limit })
        end
      end

      def heads(attack)
        ends = attack.fetch("connections")
        observed = counted(ends.map do |connection|
          "#{connection['status'].to_i.zero? ? 'no response' : connection['status']}" \
            "#{connection['closed'] ? ' and closed' : ' and left open'}"
        end)
        condition("every connection gets 431 and is closed", "all", observed,
                  ends.empty? ? NOT_MEASURED : ends.all? { |one| one["status"] == 431 && one["closed"] })
      end
    end
  end
end
