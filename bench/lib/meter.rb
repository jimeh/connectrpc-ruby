# frozen_string_literal: true

require_relative "control"
require_relative "procfs"

module Bench
  # Samples a Ruby side through the window (docs/plans/benchmarks.md, D3):
  # resource reads at each boundary, VmHWM reset at the window's start, and
  # each second RSS plus the side's gauges.
  #
  # A read is timed by its own bracket, the clock before and after it, and
  # placed at the bracket's midpoint; the record keeps each bracket's width.
  # A read can run long after its boundary: the meter thread waits for the
  # GVL after its sleep, and every read that releases the GVL (a /proc read)
  # waits again, for up to a time slice when another thread is busy. So the
  # boundary reads that feed per-call figures (the process CPU clock, GC
  # counters, the sampler's thread CPU and the side's counters) run first, in
  # one tight bracket that never releases the GVL. Those figures cover the
  # resource interval between the two brackets and divide by the calls
  # completed inside it, not inside the nominal window. User and system time
  # from /proc/self/stat follow in their own bracket and interval.
  class Meter
    GC_KEYS = %i[count minor_gc_count major_gc_count time total_allocated_objects heap_live_slots].freeze

    attr_reader :start_mark, :end_mark, :samples, :quiescent

    # gauges: -> Hash for each sample. counters: -> Hash of the side's own
    # counters, read at both boundaries inside the resource bracket.
    # quiescent: an RSS the side read earlier, before its fleet connected.
    def initialize(schedule, gauges:, counters: nil, quiescent: nil)
      @schedule = schedule
      @gauges = gauges
      @counters = counters
      @samples = []
      @quiescent = quiescent || Procfs.status_kb("VmRSS")
      @thread = Thread.new { run }
    end

    def join = @thread.join

    # The resource interval: from the start bracket's midpoint to the end
    # bracket's, as a half-open [start, end).
    def interval
      join
      [@start_mark.fetch("at"), @end_mark.fetch("at")]
    end

    # A counter's change over the resource interval.
    def counter_delta(name) = @end_mark.dig("counters", name) - @start_mark.dig("counters", name)

    # completed: the calls completed inside the resource interval, from the
    # side's completion times.
    def record(completed, resources: true)
      join
      record = { "samples" => @samples, "quiescent_rss_kb" => @quiescent, "hwm_kb" => @peak,
                 "hwm_scope" => @peak_reset ? "window" : "lifetime",
                 "window_marks" => [@start_mark, @end_mark].map { |mark| mark.slice("at", "skew_ns", "read_ns") },
                 "resource_interval" => resource_interval(completed),
                 "sampler_cpu_s" => @end_mark["sampler_cpu"] - @start_mark["sampler_cpu"] }
      record.merge!(resources(completed)) if resources
      record
    end

    private

    def run
      Bench.sleep_until(@schedule.window_start)
      @start_mark = mark(@schedule.window_start)
      @peak_reset = Procfs.reset_peak
      second = 0
      loop do
        target = @schedule.window_start + (second * 1_000_000_000)
        break if target >= @schedule.window_end

        Bench.sleep_until(target)
        at = Bench.now
        gauges = @gauges.call
        @samples << { "at" => at, "skew_ns" => at - target, **gauges, "rss_kb" => Procfs.status_kb("VmRSS") }
        second += 1
      end
      Bench.sleep_until(@schedule.window_end)
      @end_mark = mark(@schedule.window_end)
      @peak = Procfs.status_kb("VmHWM")
    end

    def mark(boundary)
      before = Bench.now
      mark = { "process_cpu" => Procfs.process_cpu, "gc" => GC.stat.slice(*GC_KEYS),
               "sampler_cpu" => Procfs.thread_cpu, "counters" => @counters ? @counters.call : {} }
      after = Bench.now
      mark.merge!(placed(before, after, boundary))
      cpu_before = Bench.now
      cpu = Procfs.cpu_times
      mark.merge("cpu" => cpu, "cpu_read" => placed(cpu_before, Bench.now, boundary))
    end

    def placed(before, after, boundary)
      at = before + ((after - before) / 2)
      { "at" => at, "skew_ns" => at - boundary, "read_ns" => after - before }
    end

    def resource_interval(completed)
      start, finish = interval
      { "start" => start, "end" => finish, "seconds" => ((finish - start) / 1e9).round(6),
        "start_skew_ns" => @start_mark["skew_ns"], "end_skew_ns" => @end_mark["skew_ns"],
        "read_ns" => [@start_mark["read_ns"], @end_mark["read_ns"]], "completed" => completed }
    end

    # CPU, GC and allocation deltas over the resource interval, per call
    # completed inside it. Utilization and CPU per call come from the
    # process CPU clock (every thread, as /proc/self/stat's user plus system
    # time); user and system split come from /proc over their own interval.
    def resources(count)
      seconds = (@end_mark["at"] - @start_mark["at"]) / 1e9
      record = {}
      process = @end_mark["process_cpu"] - @start_mark["process_cpu"]
      cpu = { "process_s" => process.round(6), "utilization" => (process / seconds).round(4),
              "source" => "CLOCK_PROCESS_CPUTIME_ID over the resource interval" }
      cpu["per_1000_calls_s"] = (process * 1000 / count).round(6) if count.positive?
      if @start_mark["cpu"] && @end_mark["cpu"]
        cpu["user_s"] = (@end_mark["cpu"][0] - @start_mark["cpu"][0]).round(4)
        cpu["system_s"] = (@end_mark["cpu"][1] - @start_mark["cpu"][1]).round(4)
        cpu["proc_interval"] = [@start_mark, @end_mark].map { |mark| mark["cpu_read"].slice("skew_ns", "read_ns") }
      end
      record["cpu"] = cpu
      deltas = (GC_KEYS - [:heap_live_slots]).to_h { |key| [key.to_s, @end_mark["gc"][key] - @start_mark["gc"][key]] }
      gc = { "deltas" => deltas, "heap_live_slots" => @end_mark["gc"][:heap_live_slots] }
      gc["per_call"] = deltas.transform_values { |value| value.fdiv(count).round(3) } if count.positive?
      record["gc"] = gc
      record
    end
  end
end
