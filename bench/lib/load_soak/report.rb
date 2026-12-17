# frozen_string_literal: true

require "json"
require_relative "../supervisor"
require_relative "summary"

module Bench
  module LoadSoak
    module Report
      ASYNC = %w[heads responses response_overlap goaways goaway_overlap goaway_refused head_refused
                 writer_registered stream_attempts stream_refused retry_decisions retry_heads unsent_reroutes
                 held_reset other_close_error client_wait server_wait expired active_at_expiry
                 pending_at_drain pending_at_expiry closing_at_drain closing_at_expiry].freeze
      BOTH = %w[resets fallback_requests fallback_reset eof after_eof closed drains].freeze

      module_function

      def check_controls(pkg, reply)
        raise "control spec failure" unless reply.fetch("status").zero?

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

      def check_health(generations)
        raise "missing generations" if generations.empty?

        generations.each do |counts|
          raise "invalid counter" unless counts.values.all? { |v| v.is_a?(Integer) && v >= 0 }
          raise "corrupt payload" if counts.fetch("corrupt", 0).positive?
          raise "broken side" if counts.fetch("broken", 0).positive?
          next unless counts["drain_start"]

          last = counts["drain_end"] || Bench.now
          if last - counts["drain_start"] > 7_000_000_000
            raise SideFailure.new("server", "hung", "drain deadline exceeded")
          end
        end
      end

      def check_client(counts)
        check_health([counts])
        calls = counts.fetch("calls", 0)
        errors = counts.sum { |key, value| key.start_with?("error.") ? value : 0 }
        mix = counts.values_at("small", "large", "stream", "fallback").compact.sum
        raise "stalled client" unless calls.positive?
        raise "outcomes do not balance" unless calls == counts.fetch("ok", 0) + errors
        raise "mix does not balance" unless calls == mix
        raise "injected without selection" if counts.fetch("injected", 0) > counts.fetch("selected", 0)
      end

      def check_server(counts)
        raise "no generation traffic" unless counts.fetch("requests", 0).positive?

        outcomes = counts.values_at("forced", "graceful").compact.sum
        raise "missing drain" unless counts["drain_start"] && counts["drain_end"] && outcomes == 1
        raise "invalid drain timing" unless counts["drain_end"] >= counts["drain_start"]

        idle = counts.fetch("pending", 0).zero? && counts.fetch("closing", 0).zero?
        raise "missing body close" unless idle && counts["closed"] == counts["bodies"]
      end

      def check_results(lane, results, size)
        results.each do |role, data|
          raise "missing generation on #{role}" unless data.size == size

          check_health(data)
          data.each do |counts|
            case role
            when "relay" then raise "no pair" unless counts.fetch("paired", 0).positive?
            when "server" then check_server(counts)
            else
              check_client(counts)
              raise "no request heads" unless counts.fetch("heads", 0).positive?
            end
          end
        end
        server = results.fetch("server")
        require_counts(results.fetch("relay"), %w[paired]) unless lane == "rack"
        if %w[transport falcon].include?(lane)
          client = results.fetch("client")
          require_counts(client, %w[responses output.1024 output.65536])
          check_attempts(client)
        end
        if lane == "transport"
          require_counts(server, %w[checked checked_stream])
          require_counts(client, %w[stream stream_attempts])
        else
          driver = results.fetch("driver")
          require_counts(driver, %w[acquisitions large])
          if lane == "rack"
            raise "unexpected rack traffic" unless driver.first["large"] == driver.first["calls"]
          else
            require_counts(driver, %w[small fallback])
            require_counts(server, %w[fallback_requests closed drains output.1024 output.65536 output.196608])
          end
        end
      end

      def check_attempts(client)
        misplaced = client.any? { |counts| counts.fetch("retry_decisions", 0) > counts.fetch("refused", 0) }
        raise "retry decision without refusal" if misplaced

        total = ->(key) { client.sum { |counts| counts.fetch(key, 0) } }
        raise "retry without refusal" if total.call("retry_heads") > total.call("retry_decisions")
        raise "unaccounted attempts" if total.call("heads") > total.call("calls") + total.call("retry_heads")
        raise "multiple streaming attempts" if total.call("stream_attempts") > total.call("stream")
      end

      def require_counts(data, keys)
        keys.each { |key| raise "missing #{key}" unless data.any? { |counts| counts.fetch(key, 0).positive? } }
      end

      def render(lines) = Summary.new(lines).render
    end
  end
end
