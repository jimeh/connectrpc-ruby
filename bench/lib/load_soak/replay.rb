# frozen_string_literal: true

module Bench
  module LoadSoak
    # Consume the supervisor's events in emission order. Use recorded monotonic
    # times for pending drains, which may be from a different machine or boot.
    class Replay
      SECOND = 1_000_000_000

      def initialize(events)
        @events = events
        @index = 0
        @at = 0
      end

      def check
        environment(take("environment"))
        unsupported = Report.unsupported(@engine)
        %i[async falcon].each do |pkg|
          lane = "controls-#{pkg}"
          unsupported.key?(lane) ? refused(lane) : Report.check_controls(pkg, take("controls", lane))
        end
        Report::LANES.each_key { |lane| unsupported.key?(lane) ? refused(lane) : workload(lane) }
        take("passed", @lane)
        raise "extra events" unless @index == @events.size
      end

      private

      def take(type, lane = nil, role = nil)
        event = @events.fetch(@index)
        @index += 1
        raise "expected #{type}" unless event.values_at("type", "lane", "role") == [type, lane, role]

        at = event.fetch("at")
        raise "invalid timestamp" unless at.is_a?(Integer) && at >= @at

        @at = at
        event
      end

      # A lane the engine cannot run has one event, and nothing else.
      def refused(lane)
        @lane = lane
        take("unsupported", lane)
      end

      def environment(event)
        %w[revision dirty cpu_model logical_cpus kernel].each { |key| event.fetch(key) }
        settings = event.fetch("settings")
        @engine = settings.fetch("engine", Engine::DEFAULT)
        @duration, @roll = settings.values_at("duration", "roll_every")
        raise "missing revision" if event["revision"].to_s.empty?
        raise "missing Ruby" if settings["ruby"].to_s.empty?
        raise "invalid seed" unless settings["seed"].is_a?(Integer) && settings["seed"].between?(0, (2**32) - 1)
        unless @duration.is_a?(Integer) && @roll.is_a?(Integer) && @duration > @roll && @roll.positive?
          raise "invalid schedule"
        end
        raise "invalid settings" unless Report::SETTINGS.all? { |k, v| settings[k.to_s] == v }
      end

      def workload(lane)
        @lane = lane
        roles = Report.roles(lane)
        roles.each do |role|
          env = take("prepared", lane, role).fetch("environment")
          runtime = Report.ruby_side?(lane, role) ? "ruby" : "go"
          raise "missing #{runtime}" if env[runtime].to_s.empty?
        end
        @size = 1
        @drains = []
        window("warmup", 1)
        roles.each { |role| snapshot("warm", role) }
        window("measure", @duration)
        progress = {}
        @duration.times do |second|
          roll(second) if lane != "rack" && second.positive? && (second % @roll).zero?
          roles.each do |role|
            data = snapshot("sample", role, second)
            Report.check_progress(progress, role, data, second) if Report::LANES.fetch(lane).include?(role)
          end
        end
        drain(@size, true)
        loop do
          break if snapshot("retiring", "server").all? { |counts| counts["drain_end"] }
        end
        results = roles.reverse.to_h { |role| [role, snapshot("finish", role)] }
        Report.check_results(lane, results, @size)
        take("complete", lane)
      end

      def window(type, duration)
        event = take(type, @lane)
        @start = event.fetch("start")
        @end = event.fetch("end")
        raise "invalid #{type} window" unless @start >= @at && @end - @start == duration * SECOND
      end

      def timed(type, role, second)
        event = take(type, @lane, role)
        elapsed = event.fetch("elapsed")
        if second
          raise "off schedule" unless elapsed.floor == second && (@at - @start) / SECOND == second
        elsif @at < @end || elapsed < (@end - @start) / SECOND
          raise "early #{type}"
        end
        event
      end

      def snapshot(type, role, second = nil)
        event = timed(type, role, second)
        data = Report.check_snapshot(@lane, role, event, @size, at: @at)
        if role == "server"
          @drains.each_with_index do |requested, i|
            counts = data.fetch(i)
            raise "invalid drain start" unless counts.fetch("drain_start").between?(requested, @at)
            raise "invalid drain end" if counts.fetch("drain_end", @at) > @at
          end
        end
        data
      end

      def roll(second)
        event = timed("switch", nil, second)
        @size += 1
        switched = event.fetch("switched")
        raise "invalid switch" unless event["generation"] == @size && switched.between?(@start + (second * SECOND), @at)

        drain(@size - 1, false, second)
      end

      def drain(generation, final, second = nil)
        snapshot("before_drain", "server", second)
        event = timed("drain", nil, second)
        raise "invalid drain" unless event.values_at("generation", "final") == [generation, final]

        @drains << @at
      end
    end
  end
end
