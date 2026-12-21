# frozen_string_literal: true

module Bench
  module LoadSoak
    # Render only the latest snapshot of each side's cumulative counters.
    # A partial line can never erase a previously flushed observation.
    class Summary
      CLIENT = {
        "resets" => "heads", "held_reset" => "resets", "response_overlap" => "responses",
        "goaway_overlap" => "goaways", "goaway_refused" => "heads", "head_refused" => "goaway_refused",
        "writer_registered" => "head_refused", "stream_refused" => "stream_attempts",
        "unsent_reroutes" => "calls", "retry_decisions" => "refused", "retry_heads" => "heads"
      }.freeze
      SERVER = {
        "fallback_reset" => "fallback_requests", "after_eof" => "fallback_reset", "eof" => "bodies",
        "other_close_error" => "closed", "expired" => "drains"
      }.freeze
      # Server counters that only today's engine's observer counts (peer resets
      # and credit waits). An owned server reports none of them.
      OWNED_UNOBSERVED = /\A(?:fallback_reset|after_eof|credit\..+)\z/
      DRIVER = { "reacquired" => "acquisitions", "repeat_heads" => "heads" }.freeze
      MEMORY = %w[rss_kb heap_bytes heap_live_slots live_slot_bytes old_objects gc major_gc uordblks hblkhd
                  fordblks].freeze

      def initialize(lines)
        previous = {}
        @events = lines.filter_map do |line|
          event = JSON.parse(line)
          raise JSON::ParserError unless readable?(event)

          if event["generations"] && event["type"] != "warm"
            key = event.values_at("lane", "role")
            raise JSON::ParserError unless Report.retains?(previous.fetch(key, []), event["generations"])

            previous[key] = event["generations"]
          end
          event
        rescue JSON::ParserError
          @partial = true
          nil
        end
      end

      def render
        env = @events.find { |e| e["type"] == "environment" } || {}
        @out = ["# Sustained load soak", "**#{status}**", *failures.map { |e| failure(e) }]
        @out << "Revision `#{env['revision']}`, dirty `#{env['dirty']}`. Settings `#{env['settings'].to_json}`."
        @out << "#{env['cpu_model']}, #{env['logical_cpus']} CPUs. Kernel `#{env['kernel']}`."
        @out << "The client groups calls by start epoch, stream events by attempt epoch, and GOAWAYs by arrival. " \
                "The server counts work on each actual listener. A call can cross the switch. " \
                "Rates use starts in the window, including calls that finished later."
        @out << "Each fraction gives events per opportunity. A zero denominator means no opportunities. " \
                "Credit waits can repeat per output. Unavailable memory fields are marked n/a, and events a " \
                "side's engine does not report are marked unavailable. RSS alone cannot establish retention."
        @events.group_by { |e| e["lane"] }.each do |lane, events|
          next unless lane

          if (refused = events.find { |event| event["type"] == "unsupported" })
            @out << "#{lane} was not run on the #{refused['engine']} engine: #{refused['message']}."
          elsif lane.start_with?("controls")
            counts = events.first["counts"]
            @out << "Separate #{lane} observations were `#{counts.to_json}`." if counts
          else
            workload(lane, events)
          end
        end
        @out.join("\n\n") << "\n"
      end

      # Whether the soak is complete and replays without a fault.
      def passed? = status == "passed"

      # For comparing soaks with each other (bench/lib/gate/), keyed by lane and
      # role: each side's highest RSS under load, and after the final GC its RSS,
      # what glibc has allocated and the live heap slots' bytes, all in kB, and
      # the number of those slots.
      def memory_figures
        sides = @events.group_by { |event| event.values_at("lane", "role") }.select { |key, _| key.all? }
        sides.to_h do |key, rows|
          samples, post = memory_samples(rows)
          allocated = post.values_at("uordblks", "hblkhd")
          [key, { peak: samples.filter_map { |sample| sample["rss_kb"] }.max, post_gc: post["rss_kb"],
                  allocated: (allocated.sum / 1024.0 if allocated.all?),
                  slot_bytes: post["live_slot_bytes"]&.fdiv(1024), slots: post["heap_live_slots"] }]
        end
      end

      # The HTTP/2 engine each side reported, keyed by lane and role.
      def engines
        @events.select { |event| event["type"] == "prepared" }.to_h do |event|
          [event.values_at("lane", "role"), event.dig("environment", "h2_engine", event["role"])]
        end
      end

      private

      # Whether a side of `role` on `engine` cannot produce the counter `key`.
      def unobserved?(engine, role, key) = engine == "owned" && role == "server" && OWNED_UNOBSERVED.match?(key)

      # The supervisor flushes the raw event before validating the side.
      # Keep earlier samples usable if the last one broke the protocol.
      def readable?(event)
        return false unless event.is_a?(Hash) && event["type"].is_a?(String)
        return false if event["lane"] && !event["lane"].is_a?(String)
        return false unless event.fetch("environment", {}).is_a?(Hash)
        return false unless event.fetch("pending_drains_s", {}).is_a?(Hash)

        elapsed = event["elapsed"]
        return false unless elapsed.nil? || (elapsed.is_a?(Numeric) && elapsed.finite?)

        if event["type"] == "measure"
          start, stop = event.values_at("start", "end")
          return false unless start.is_a?(Integer) && stop.is_a?(Integer) && start < stop
        end
        return false if event["type"] == "switch" && !event["switched"].is_a?(Integer)

        memory = event.fetch("memory", {})
        return false unless memory.is_a?(Hash) && (memory["mallinfo2"] || {}).is_a?(Hash)
        return false unless memory.except("mallinfo2").values.compact.all?(Integer)
        return false unless (memory["mallinfo2"] || {}).values.compact.all?(Integer)

        data = event.fetch("generations", [])
        return false unless data.is_a?(Array)
        return false if event.key?("generations") && data.empty?

        data.all? { |counts| counts.is_a?(Hash) && counts.values.all?(Integer) }
      end

      def failures = @events.select { |event| event["type"] == "failure" }

      def status
        return "failed or incomplete" if @partial || !failures.empty?

        Replay.new(@events).check
        refused = @events.select { |event| event["type"] == "unsupported" }.map { |event| event["lane"] }
        refused.empty? ? "passed" : "passed, except #{refused.join(', ')}, which were not run"
      rescue RuntimeError, SideFailure, IndexError, TypeError, ArgumentError, NoMethodError
        "incomplete"
      end

      def failure(event)
        message = "#{event['lane']} at #{event['elapsed']} s (#{event['kind']}) #{event['message']}"
        event.fetch("pending_drains_s", {}).each do |generation, seconds|
          message << ". The drain request for generation #{generation} was outstanding for #{seconds} s"
        end
        message
      end

      def workload(lane, events)
        @out << "## #{lane}"
        measure = events.find { |e| e["type"] == "measure" }
        boundaries = events.filter_map { |e| e["switched"] if e["type"] == "switch" }
        if measure
          boundaries.unshift(measure["start"])
          boundaries << measure["end"]
          if boundaries.size > 2
            times = boundaries[1...-1].map { |n| ((n - boundaries.first) / 1e9).round(4) }
            @out << "Relay switches at #{times.join(', ')} s."
          end
        end
        events.select { |e| e["type"] == "drain" }.each do |event|
          kind = event["final"] ? "Final" : "Rolling"
          @out << "#{kind} drain of generation #{event['generation']} requested at #{event['elapsed']} s."
        end
        events.group_by { |e| e["role"] }.each do |role, rows|
          next unless role

          latest = rows.reverse.find { |e| e["generations"] }
          next unless latest

          env = rows.first.fetch("environment", {})
          @out << "### #{role} (#{env['ruby'] || env['go']})"
          @out << "Last #{latest['type']} at #{latest['elapsed']} s."
          success_intervals(role, rows) if Report::LANES.fetch(lane, []).include?(role)
          data = latest["generations"]
          if measure && latest["type"] == "finish" && data.first&.key?("calls")
            seconds = (boundaries.last - boundaries.first) / 1e9
            calls = data.sum { |counts| counts.fetch("calls", 0) }
            ok = data.sum { |counts| counts.fetch("ok", 0) }
            @out << "#{calls} calls, #{(calls / seconds).round(1)} calls/s, #{(ok / seconds).round(1)} successful/s."
          end
          if data.size > 1
            aggregate = Hash.new(0)
            data.each { |counts| counts.each { |key, value| aggregate[key] += value } }
            %w[drain_start drain_end last_refused_id last_cutoff].each { |key| aggregate.delete(key) }
            generation(lane, role, aggregate, "totals", nil)
          end
          data.each_with_index do |counts, i|
            seconds = (boundaries[i + 1] - boundaries[i]) / 1e9 if boundaries[i + 1] && latest["type"] == "finish"
            generation(lane, role, counts, i + 1, seconds)
          end
          @out << "#### Process memory"
          memory(rows)
        end
      end

      # Calls stay with their start epoch even if they complete after a switch.
      # Only consecutive measurement samples can establish a flat interval.
      def success_intervals(role, rows)
        samples = rows.filter_map do |event|
          next unless event["type"] == "sample" && event["elapsed"]

          data = event["generations"]
          next unless data

          [event["elapsed"].floor, data.sum { |counts| counts.fetch("ok", 0) }]
        end
        samples.chunk_while { |(a, x), (b, y)| b == a + 1 && x == y }.each do |chunk|
          first, successes = chunk.first
          last = chunk.last.first
          next unless last - first > 5

          message = "The #{role} had no increase in successes from #{first} s through #{last} s (#{successes})."
          recovery = samples.assoc(last + 1)
          message << " Successes increased at #{last + 1} s." if recovery && recovery.last > successes
          @out << message
        end
      end

      def generation(lane, role, counts, number, seconds)
        counts = counts.except(*Report::GAUGES, *Report::RETIRING) if lane == "rack" && role == "server"
        edges = opportunities(lane, role, counts)
        fields = counts.except(*edges.keys, "drain_start", "drain_end")
        @out << "#### Generation #{number}"
        if counts["calls"] && seconds&.positive?
          success = (counts.fetch("ok", 0) / seconds).round(1)
          @out << "#{(counts['calls'] / seconds).round(1)} calls/s, #{success} successful/s."
        end
        if counts.key?("drain_start")
          duration = counts.key?("drain_end") && ((counts["drain_end"] - counts["drain_start"]) / 1e9).round(5)
          @out << (duration ? "Drain took #{duration} s." : "Drain pending.")
        end
        @out << fields.sort.map { |k, v| "`#{k}` #{v}" }.join(", ") unless fields.empty?
        return if edges.empty?

        engine = engines[[lane, role]]
        rows = edges.map do |key, base|
          next "| `#{key}` | unavailable on the #{engine} engine | `#{base}` |" if unobserved?(engine, role, key)

          amount = counts.fetch(key, 0)
          total = counts.fetch(base, 0)
          rate = format(" (%.2f%%)", 100.0 * amount / total) if key.include?("error.") && total.positive?
          "| `#{key}` | #{amount} / #{total}#{rate} | `#{base}` |"
        end
        @out << (["| Event | Count / opportunities | Base |", "| --- | ---: | --- |"] + rows).join("\n")
      end

      def opportunities(lane, role, counts)
        edges = case role
                when "client" then CLIENT.dup
                when "driver" then DRIVER.dup
                when "server" then %w[async falcon].include?(lane) ? SERVER.dup : {}
                else {}
                end
        if (role == "driver" && lane != "rack") || (role == "server" && lane == "transport")
          edges["selected"] = role == "driver" ? "calls" : "requests"
          edges["injected"] = "selected"
        end
        if role == "client" && lane == "transport"
          edges["stream_failures"] = "stream"
          edges["producer_failures"] = "stream"
        end
        counts.each_key do |key|
          case key
          when /^output\./ then edges[key.sub("output", "credit")] = key
          when /^error\./ then edges[key] = "calls"
          when /^(stream|producer)_error\./ then edges[key] = "stream"
          when /^reset\./ then edges[key] = "resets"
          end
        end
        edges
      end

      # Every measurement sample's memory fields and the one after the final GC.
      def memory_samples(rows)
        samples = rows.filter_map { |e| flat(e["memory"]) if e["type"] == "sample" && e["memory"] }
        [samples, flat(rows.find { |e| e["type"] == "finish" }&.fetch("memory", nil) || {})]
      end

      def flat(memory) = memory.merge(memory["mallinfo2"] || {})

      def memory(rows)
        values, post = memory_samples(rows)
        return if values.empty?

        table = MEMORY.map do |key|
          cells = [values.first[key], values.filter_map { |v| v[key] }.max, values.last[key], post[key]]
          "| #{key} | #{cells.map { |v| v || 'n/a' }.join(' | ')} |"
        end
        @out << (["| Memory | First | Peak | Last | Post GC |",
                  "| --- | ---: | ---: | ---: | ---: |"] + table).join("\n")
      end
    end
  end
end
