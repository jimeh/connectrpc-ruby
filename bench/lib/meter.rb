# frozen_string_literal: true

require_relative "control"
require_relative "procfs"

module Bench
  # Samples a Ruby side through the window (docs/plans/benchmarks.md, D3):
  # process CPU, GC counters and the sampler thread's own CPU at each
  # boundary, VmHWM reset at the window's start, and each second RSS plus the
  # side's gauges. Each mark and sample carries its actual time and skew from
  # the boundary it serves.
  class Meter
    GC_KEYS = %i[count minor_gc_count major_gc_count time total_allocated_objects heap_live_slots].freeze

    attr_reader :start_mark, :end_mark, :samples, :quiescent

    # gauges: -> Hash for each sample. at_start and at_end: -> Hash merged
    # into the start and end marks; the end mark is taken at the window's end,
    # before anything drains.
    def initialize(schedule, gauges:, at_start: nil, at_end: nil)
      @schedule = schedule
      @gauges = gauges
      @at_start = at_start
      @at_end = at_end
      @samples = []
      @quiescent = Procfs.status_kb("VmRSS")
      @thread = Thread.new { run }
    end

    def join = @thread.join

    def record(completed, resources: true)
      join
      record = { "samples" => @samples, "quiescent_rss_kb" => @quiescent, "hwm_kb" => @peak,
                 "hwm_scope" => @peak_reset ? "window" : "lifetime",
                 "window_marks" => [@start_mark, @end_mark].map { |mark| mark.slice("at", "skew_ns") },
                 "sampler_cpu_s" => @end_mark["sampler_cpu"] - @start_mark["sampler_cpu"] }
      record.merge!(resources(completed)) if resources
      record
    end

    private

    def run
      Bench.sleep_until(@schedule.window_start)
      @start_mark = mark(@schedule.window_start)
      @start_mark.merge!(@at_start.call) if @at_start
      @peak_reset = Procfs.reset_peak
      second = 0
      loop do
        target = @schedule.window_start + (second * 1_000_000_000)
        break if target >= @schedule.window_end

        Bench.sleep_until(target)
        at = Bench.now
        @samples << { "at" => at, "skew_ns" => at - target, "rss_kb" => Procfs.status_kb("VmRSS"), **@gauges.call }
        second += 1
      end
      Bench.sleep_until(@schedule.window_end)
      @end_mark = mark(@schedule.window_end)
      @end_mark.merge!(@at_end.call) if @at_end
      @peak = Procfs.status_kb("VmHWM")
    end

    def mark(boundary)
      at = Bench.now
      { "at" => at, "skew_ns" => at - boundary, "cpu" => Procfs.cpu_times, "gc" => GC.stat.slice(*GC_KEYS),
        "sampler_cpu" => Procfs.thread_cpu }
    end

    # CPU, GC and allocation deltas over the window, per completed call.
    def resources(count)
      record = {}
      start = @start_mark
      finish = @end_mark
      if start["cpu"] && finish["cpu"]
        user = finish["cpu"][0] - start["cpu"][0]
        system = finish["cpu"][1] - start["cpu"][1]
        record["cpu"] = { "user_s" => user.round(4), "system_s" => system.round(4),
                          "utilization" => ((user + system) / @schedule.window_seconds).round(4) }
        record["cpu"]["per_1000_calls_s"] = ((user + system) * 1000 / count).round(6) if count.positive?
      end
      deltas = (GC_KEYS - [:heap_live_slots]).to_h { |key| [key.to_s, finish["gc"][key] - start["gc"][key]] }
      gc = { "deltas" => deltas, "heap_live_slots" => finish["gc"][:heap_live_slots] }
      gc["per_call"] = deltas.transform_values { |value| value.fdiv(count).round(3) } if count.positive?
      record["gc"] = gc
      record
    end
  end
end
