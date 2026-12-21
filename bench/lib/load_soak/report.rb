# frozen_string_literal: true

require "json"
require_relative "../supervisor"
require_relative "results"
require_relative "replay"
require_relative "summary"

module Bench
  module LoadSoak
    module Report
      extend Results

      LANES = { "transport" => %w[client], "async" => %w[driver], "falcon" => %w[driver client],
                "rack" => %w[driver] }.freeze

      SETTINGS = { callers: 64, warmup: 1, deadline: 4, grace: 3, stream_window: 65_536,
                   connection_window: 262_144, fault_per_thousand: 1 }.freeze
      GAUGES = %w[active pending closing].freeze
      VARIABLE = (GAUGES + %w[last_refused_id last_cutoff]).freeze
      RETIRING = %w[retiring_active retiring_pending retiring_closing].freeze

      ASYNC = %w[heads responses response_overlap goaways goaway_overlap goaway_refused head_refused
                 writer_registered stream_attempts stream_refused retry_decisions retry_heads unsent_reroutes
                 held_reset other_close_error client_wait server_wait expired active_at_expiry
                 pending_at_drain pending_at_expiry closing_at_drain closing_at_expiry].freeze
      BOTH = %w[resets fallback_requests fallback_reset eof after_eof closed drains].freeze

      # The lanes, controls included, that the owned server engine cannot run,
      # and why. They are refused and reported as not run, never as passed.
      OWNED_UNSUPPORTED = {
        "controls-async" => "its controls count engine observation points (server_wait, resets, fallback_reset) " \
                            "that the owned engine does not report",
        "controls-falcon" => "the owned engine does not serve Falcon",
        "falcon" => "the owned engine does not serve Falcon",
        "rack" => "the owned engine does not serve Falcon's Rack fallback"
      }.freeze

      module_function

      # Lane => why the requested engine cannot run it.
      def unsupported(engine) = engine == "owned" ? OWNED_UNSUPPORTED : {}

      def roles(lane)
        (lane == "rack" ? %w[server] : %w[server relay]) + LANES.fetch(lane)
      end

      def ruby_side?(lane, role) = role == "client" || (role == "server" && lane != "transport")

      def check_controls(pkg, reply)
        raise "control spec failure" unless reply.fetch("status").zero?

        check_health([reply.fetch("counts")])

        required = pkg == :async ? BOTH + ASYNC : BOTH
        missing = required.reject { |key| reply.fetch("counts").fetch(key, 0).positive? }
        raise "missing positive controls #{missing.join(', ')}" unless missing.empty?
      end

      def check_memory(memory)
        keys = if memory.key?("heap_bytes")
                 %w[heap_bytes gc]
               else
                 memory.fetch("mallinfo2")
                 %w[heap_live_slots old_objects gc major_gc]
               end
        memory.fetch("rss_kb")
        raise "missing heap sample" unless keys.all? { |key| memory[key].is_a?(Integer) }
      end

      def check_health(generations, at: Bench.now)
        raise "missing generations" if generations.empty?

        generations.each do |counts|
          raise "invalid counter" unless counts.values.all? { |v| v.is_a?(Integer) && v >= 0 }
          raise "corrupt payload" if counts.fetch("corrupt", 0).positive?
          raise "broken side" if counts.fetch("broken", 0).positive?
          next unless counts["drain_start"]

          last = counts["drain_end"] || at
          if last - counts["drain_start"] > 7_000_000_000
            raise SideFailure.new("server", "hung", "drain deadline exceeded")
          end
        end
      end

      def check_snapshot(lane, role, reply, size, at: Bench.now)
        memory = reply.fetch("memory")
        raise "wrong heap sample" if memory.key?("heap_bytes") == ruby_side?(lane, role)

        check_memory(memory)
        data = reply.fetch("generations")
        raise "missing generation on #{role}" unless data.size == size

        check_health(data, at: at)
        data.each { |counts| check_gauges(lane, counts) } if role == "server"
        data
      end

      # The event counters are sparse. Gauges are written even when the observation is zero.
      def check_gauges(lane, counts)
        return if lane == "rack"

        if lane == "transport"
          required = []
          required << "active" if counts["requests"]
          required << "retiring_active" if counts["drain_start"]
          # Go publishes forced and active_at_expiry under separate locks before drain_end.
          required << "active_at_expiry" if counts["drain_end"] && counts.fetch("forced", 0).positive?
        else
          required = GAUGES.dup
          required.concat(RETIRING) if counts["drain_start"]
          if counts.fetch("drains", 0).positive?
            required.push("active_at_drain", "pending_at_drain", "closing_at_drain")
          end
          if counts.fetch("expired", 0).positive?
            required.push("active_at_expiry", "pending_at_expiry", "closing_at_expiry")
          end
        end
        missing = required - counts.keys
        raise "missing #{missing.join(', ')}" unless missing.empty?
      end

      # Counts accumulate within each generation. Gauges and last observed IDs
      # can decrease but must remain present. Warm-up has separate counters.
      def retains?(previous, data)
        previous.each_with_index.all? do |counts, i|
          current = data[i]
          current && counts.all? do |key, value|
            current.key?(key) && (current[key] >= value || VARIABLE.include?(key))
          end
        end
      end

      def check_progress(progress, role, data, second)
        calls = data.sum { |c| c.fetch("calls", 0) }
        progress[role] = [calls, second] if !progress.key?(role) || calls > progress[role].first
        raise "stalled caller group #{role}" if second - progress[role].last > 5
      end

      def render(lines) = Summary.new(lines).render
    end
  end
end
