# frozen_string_literal: true

require_relative "matrix"

module Bench
  module Hardening
    # Pure functions from a probe's record to its pass conditions. Each
    # condition states its limit and what was observed. "not measured" means
    # the evidence for it is missing, which is never a pass. What a report
    # always has is read with fetch, so a renamed field raises.
    module Verdict # rubocop:disable Metrics/ModuleLength
      P99_FACTOR = 2
      # The least that limit is, in ms. The upstream baselines settle it, before
      # any run on the owned engine (docs/plans/http2-engine.md, D8).
      P99_FLOOR_MS = 25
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
      # How the stream of a bomb of each kind must be refused. A 431 counts
      # only as a complete response.
      REFUSALS = { "unary" => "status 431", "fallback" => "status 431", "grpc" => "reset #{CALM}" }.freeze
      # The ends of a stream whose whole response arrived.
      COMPLETE = %w[ok status invalid].freeze
      PINGS = "too_many_pings"
      # How a connection looks that failed on its full control queue. The
      # server closes it without a GOAWAY.
      SILENT_ENDS = %w[eof connection_reset].freeze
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
          sibling = probe.kind == :stall ? [] : [siblings(process), latency(process)]
          [alive(process), *sibling, memory(process)]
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
        when :stall then stalled(record, attack)
        when :idle then idle(attack)
        when :http1 then [near_limit(record, attack), heads(attack)]
        end
      end

      # ---- every probe -----------------------------------------------------

      def alive(process)
        condition("#{process.fetch('role')} process: alive at the end of the tail", "alive",
                  process.fetch("alive") ? "alive" : "gone", process.fetch("alive"))
      end

      def windows(process) = process.fetch("sibling").fetch("windows")

      def siblings(process)
        counts = windows(process).fetch_values("attack", "tail")
        empty = %w[attack tail].zip(counts).select { |_, count| count.fetch("calls").zero? }.map(&:first)
        observed = succeeded(counts)
        observed += ", no call started in the #{empty.join(' or ')} window" if empty.any?
        condition("#{process.fetch('role')} process: sibling calls succeed in attack and tail",
                  "all, at least 1 in each window", observed,
                  empty.any? ? NOT_MEASURED : counts.all? { |count| count.fetch("ok") == count.fetch("calls") })
      end

      def succeeded(tallies)
        ok, calls = %w[ok calls].map { |name| tallies.sum { |tally| tally.fetch(name) } }
        "#{ok} of #{calls} succeeded#{outcomes(tallies)}"
      end

      # ", 3 refused, 1 timeout" for the failed calls of some tallies.
      def outcomes(tallies)
        totals = FAILURES.to_h do |outcome|
          [outcome, tallies.sum { |tally| (value = tally.fetch(outcome)).is_a?(Hash) ? value.values.sum : value }]
        end
        totals.select { |_, count| count.positive? }.map { |outcome, count| ", #{count} #{outcome}" }.join
      end

      def latency(process)
        tallies = %w[baseline attack].to_h { |window| [window, windows(process).fetch(window)] }
        name = "#{process.fetch('role')} process: sibling p99 in the attack window"
        few, tally = tallies.find { |_, calls| calls.fetch("ok") < P99_CALLS }
        if few
          return condition(name, "#{P99_FACTOR}x baseline p99, at least #{P99_FLOOR_MS} ms",
                           "#{tally.fetch('ok')} successful calls in the #{few} window, #{P99_CALLS} needed",
                           NOT_MEASURED)
        end

        base, observed = tallies.values.map { |calls| calls.fetch("latency_ms").fetch("p99") }
        limit = [base * P99_FACTOR, P99_FLOOR_MS].max
        condition(name, "#{format('%.2f', limit)} ms (#{P99_FACTOR}x baseline #{format('%.2f', base)} ms, " \
                        "at least #{P99_FLOOR_MS} ms)", format("%.2f ms", observed), observed <= limit)
      end

      # The largest sample in the sampling window, or the kernel's high-water
      # mark when it rose in that window. A mark that did not rise belongs to
      # an earlier time and says nothing about this one.
      def peak_rss(rss)
        first, last, sampled = rss.fetch_values("hwm_start", "hwm_end", "peak_sampled")
        last > first ? [last, sampled].max : sampled
      end

      def memory(process)
        rss = process.fetch("rss_kb")
        idle, samples = rss.fetch_values("idle", "samples")
        limit = idle + RSS_GROWTH_KB
        peak = peak_rss(rss)
        name = "#{process.fetch('role')} process: peak RSS in attack and tail"
        return condition(name, megabytes(limit), "no sample", NOT_MEASURED) unless samples.positive? && idle.positive?

        condition(name, "#{megabytes(limit)} (idle #{megabytes(idle)} + 100 MB)", megabytes(peak), peak <= limit)
      end

      def megabytes(kilobytes) = format("%.1f MB", kilobytes / 1024.0)

      # ---- floods ----------------------------------------------------------

      # The PING policy uses the same code, and says nothing about resets.
      def calmed(attack)
        ends = attack.fetch("connections")
        held = ends.all? { |one| calm?(one) && one.fetch("goaway").fetch("debug") != PINGS }
        condition("every attack connection ends with GOAWAY #{CALM}, not for its pings", "all", tally_ends(ends),
                  ends.empty? ? NOT_MEASURED : held)
      end

      def calm?(connection)
        connection.fetch("end") == "goaway" && connection.fetch("goaway").fetch("code") == CALM
      end

      def tally_ends(connections)
        connections.empty? ? "no attack connection" : counted(connections.map { |connection| describe_end(connection) })
      end

      def describe_end(connection)
        return connection.fetch("end") unless connection.fetch("end") == "goaway"

        "GOAWAY #{connection.fetch('goaway').fetch_values('code', 'debug').reject(&:empty?).join(' ')}"
      end

      # A full control queue ends a connection without a GOAWAY, and so do
      # other faults. A silent end counts only for a connection whose own
      # control writer, matched by the prober's port, refused a frame for that
      # reason. A port that two connections used names neither of them.
      def pings(attack, record)
        ends = attack.fetch("connections")
        full = process_stats(record, attacked(record)).fetch("control_queue_full_ports")
        others = ends.reject { |one| calm?(one) && one.fetch("goaway").fetch("debug") == PINGS }
        silent, wrong = others.partition { |one| SILENT_ENDS.include?(one.fetch("end")) }
        ports = ends.map { |one| one.fetch("port") }.tally
        unexplained = silent.reject { |one| full.to_a.include?(one.fetch("port")) && ports[one.fetch("port")] == 1 }
        observed = tally_ends(ends)
        observed += "; #{unexplained.size} silent #{full ? 'without a' : 'with an unobserved'} full queue" if
          unexplained.any?
        result = wrong.empty? && unexplained.empty?
        result = NOT_MEASURED if ends.empty? || (wrong.empty? && unexplained.any? && full.nil?)
        condition("every attack connection ends with too_many_pings or its own full control queue", "all", observed,
                  result)
      end

      def attacked(record)
        record.fetch("report").fetch("processes").find { |process| process.fetch("role") == "attacked" }
      end

      def process_stats(record, process) = record.fetch("stats").fetch(process.fetch("pid").to_s)

      def control_queue(record)
        processes = record.fetch("report").fetch("processes")
        depths = processes.map { |process| process_stats(record, process).fetch("control_queue_max") }
        name = "control queue high-water mark (process lifetime)"
        return condition(name, "#{CONTROL_QUEUE} frames", "not observed", NOT_MEASURED) if depths.any?(&:nil?)

        condition(name, "#{CONTROL_QUEUE} frames", "#{depths.max} frames", depths.max <= CONTROL_QUEUE)
      end

      # ---- HPACK bombs -----------------------------------------------------

      # Each kind of request has its own refusal, so each needs its own bomb.
      def refused(attack)
        sent = attack.fetch("bombs")
        unsent = REFUSALS.keys - sent.map { |bomb| bomb.fetch("kind") }
        observed = counted(sent.map { |bomb| "#{bomb.fetch('kind')} #{bomb_verdict(bomb)}" })
        observed += "; no #{unsent.join(' or ')} bomb" if unsent.any?
        held = sent.all? { |bomb| bomb_verdict(bomb) == REFUSALS.fetch(bomb.fetch("kind")) }
        condition("every bomb's stream is refused",
                  "unary and fallback 431, gRPC RST_STREAM #{CALM}, at least 1 of each", observed,
                  held && unsent.any? ? NOT_MEASURED : held)
      end

      # A connection that stayed open names what its bomb got instead.
      def ended(attack, code)
        sent = attack.fetch("bombs")
        ends = sent.map do |bomb|
          connection = bomb.fetch("connection")
          connection.fetch("end") == "open" ? "open after #{bomb_verdict(bomb)}" : describe_end(connection)
        end
        held = sent.all? do |bomb|
          connection = bomb.fetch("connection")
          connection.fetch("end") == "goaway" && connection.fetch("goaway").fetch("code") == code
        end
        condition("every bomb's connection ends with GOAWAY #{code}", "all", counted(ends),
                  sent.empty? ? NOT_MEASURED : held)
      end

      def followed(attack, name)
        outcomes = attack.fetch("bombs").map { |bomb| bomb.fetch("follow_up")&.fetch("outcome") || "not made" }
        condition(name, "all", counted(outcomes), outcomes.empty? ? NOT_MEASURED : outcomes.all?("ok"))
      end

      def bomb_verdict(bomb)
        outcome, code, status = bomb.fetch_values("verdict", "code", "status")
        outcome == "timeout" && status.zero? ? "no verdict" : answer(outcome, code, status)
      end

      # How a stream ended: the status of a complete response, or else the end
      # and its code. A status whose response never finished is added to them.
      def answer(outcome, code, status)
        return "status #{status}" if COMPLETE.include?(outcome)

        ending = [outcome, code].reject(&:empty?).join(" ")
        status.zero? ? ending : "#{ending} after status #{status}"
      end

      def counted(values) = values.empty? ? "none" : values.tally.map { |value, count| "#{count} #{value}" }.join(", ")

      # ---- stalled bodies --------------------------------------------------

      # Both configurations say something about a server whose slots are all
      # taken. Without that moment neither has anything to judge.
      def stalled(record, attack)
        windows = windows(attacked(record))
        conditions = if record.fetch("configuration") == "default"
                       [held_to_the_end(attack), refused_while_held(windows["held"])]
                     else
                       [released(attack), *record.fetch("report").fetch("processes").map { |one| after_release(one) }]
                     end
        return conditions if attack.fetch("full_ms")

        filling = attack.fetch("refused_while_filling").map { |name, count| ", #{count} #{name}" }.join
        observed = "the slots were never all held: #{attack.fetch('opened')} streams opened#{filling}"
        conditions.map { |condition| condition.merge("observed" => observed, "result" => NOT_MEASURED) }
      end

      def stream_ends(attack)
        counted(attack.fetch("streams").map { |stream| answer(*stream.fetch_values("kind", "code", "status")) })
      end

      def held_to_the_end(attack)
        streams = attack.fetch("streams")
        condition("every slot stays held to the end of the attack window", "all", stream_ends(attack),
                  streams.empty? ? NOT_MEASURED : streams.all? { |stream| stream.fetch("kind") == "held" })
      end

      def released(attack)
        times = attack.fetch("streams").map { |stream| stream.fetch("released_after_ms") }
        late = times.count { |time| time.nil? || time > STALL_RELEASE_MS }
        slowest = times.compact.max
        observed = "#{times.count(&:nil?)} of #{times.size} never released"
        observed += format(", slowest release %.1f s", slowest / 1000.0) if slowest
        condition("every held stream is released after its HEADERS", "#{STALL_RELEASE_MS / 1000} s",
                  "#{observed}: #{stream_ends(attack)}", times.empty? ? NOT_MEASURED : late.zero?)
      end

      # The process has no such window when it never began.
      def after_release(process)
        tally = windows(process)["after_release"]
        name = "#{process.fetch('role')} process: sibling calls succeed after the last release"
        return condition(name, "all, at least 1", "no call after a last release", NOT_MEASURED) if
          tally.nil? || tally.fetch("calls").zero?

        condition(name, "all, at least 1", succeeded([tally]), tally.fetch("ok") == tally.fetch("calls"))
      end

      def refused_while_held(tally)
        name = "sibling calls are refused, not left waiting, while every slot is held"
        return condition(name, "all refused", "no call while every slot was held", NOT_MEASURED) if
          tally.nil? || tally.fetch("calls").zero?

        condition(name, "all refused", succeeded([tally]),
                  tally.fetch("refused").values.sum == tally.fetch("calls"))
      end

      # ---- idle sockets and HTTP/1 heads -----------------------------------

      def idle(attack)
        by_kind = attack.fetch("sockets").group_by { |socket| socket.fetch("kind") }
        { "tcp" => ["silent TCP sockets close", SILENT_CLOSE_MS],
          "tls" => ["silent TLS sockets close", SILENT_CLOSE_MS],
          "http2" => ["idle HTTP/2 connections close", IDLE_CLOSE_MS] }.map do |kind, (name, limit)|
          times = by_kind.fetch(kind, []).map { |socket| socket.fetch("closed_after_ms") }
          next condition(name, "#{limit / 1000} s", "no socket", NOT_MEASURED) if times.empty?

          observed = times.compact.empty? ? "" : format("slowest %.1f s, ", times.compact.max / 1000.0)
          condition(name, "#{limit / 1000} s", "#{observed}#{times.count(&:nil?)} of #{times.size} still open",
                    times.all? { |time| time && time <= limit })
        end
      end

      # Without this a server that refuses every head would pass the next one.
      def near_limit(record, attack)
        head = attack.fetch("near_limit_head")
        status, pid, error = head.fetch_values("status", "pid", "error")
        observed = status.zero? ? "no response" : "status #{status}"
        observed += " from process #{pid}" if pid.positive?
        condition("a complete head just under 1 MiB is served", "200 for #{head.fetch('bytes')} bytes",
                  "#{observed}#{" (#{error})" if error}",
                  status == 200 && pid == attacked(record).fetch("pid") && error.nil?)
      end

      def heads(attack)
        ends = attack.fetch("connections")
        observed = counted(ends.map do |connection|
          "#{connection.fetch('status').zero? ? 'no response' : connection.fetch('status')}" \
            "#{connection.fetch('closed') ? ' and closed' : ' and left open'}"
        end)
        condition("every head that passes 1 MiB gets 431 and its connection is closed", "all", observed,
                  ends.empty? ? NOT_MEASURED : ends.all? { |one| one.fetch("status") == 431 && one.fetch("closed") })
      end
    end
  end
end
