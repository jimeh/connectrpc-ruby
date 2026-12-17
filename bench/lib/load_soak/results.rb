# frozen_string_literal: true

module Bench
  module LoadSoak
    # Final snapshots have joined callers and completed drains. In-flight
    # snapshots cannot yet reconcile the mix, outcomes or body closes.
    module Results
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

      def check_listener(lane, counts)
        check_server(counts)
        check_gauges(lane, counts)
        return unless %w[async falcon].include?(lane)

        require_counts([counts], %w[drains])
        require_counts([counts], %w[fallback_requests bodies closed]) if counts.fetch("output.196608", 0).positive?
      end

      def check_caller(role, counts)
        check_client(counts)
        raise "no request heads" unless counts.fetch("heads", 0).positive?

        if role == "driver"
          require_counts([counts], %w[acquisitions])
        elsif counts.values_at("output.1024", "output.65536").compact.sum != counts["heads"]
          raise "missing request output"
        end
      end

      def check_results(lane, results, size)
        raise "unexpected roles" unless results.keys.sort == roles(lane).sort

        results.each do |role, data|
          raise "missing generation on #{role}" unless data.size == size

          check_health(data)
          data.each do |counts|
            case role
            when "relay" then raise "no pair" unless counts.fetch("paired", 0).positive?
            when "server" then check_listener(lane, counts)
            else check_caller(role, counts)
            end
          end
        end
        server = results.fetch("server")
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
          require_counts(driver, %w[large])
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
    end
  end
end
