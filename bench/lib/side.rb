# frozen_string_literal: true

require_relative "check"
require_relative "control"
require_relative "environment"
require_relative "histogram"
require_relative "ledger"
require_relative "meter"
require_relative "pattern"
require_relative "procfs"

module Bench
  # The measured Ruby client side: the control protocol, the calling model
  # (one Ruby thread per outstanding call), closed and open loop and the
  # side's record. An adapter supplies the client under test
  # (bench/ruby/adapter.rb) or a stub (bench/stubs/client.rb):
  #
  #   load(config) -> requires what the client needs; returns extra facts
  #   build(config) -> constructs the transport and client
  #   call(id, buffer, timeout_s:, expiry_ns:) -> the response payload, or
  #     [payload, local port]; raises on failure, with an error that may
  #     carry the local port it used (#local_port), as the Go driver
  #     records one for failed calls. An open-loop call gets
  #     its absolute CLOCK_MONOTONIC expiry and no timeout; the adapter
  #     builds its deadline from the expiry at the point of the call.
  #   classify(error) -> [outcome, description] (optional; Check.classify)
  #   admission_budget -> Integer, or nil for no budget
  #   encodings -> { "send" => ..., "accept" => [...] } as configured
  #   gauges -> Hash of client-internal gauges, or nil when unexposed
  #   close
  class ClientSide
    # A cohort call whose dispatch trails its intended start by more than
    # this is a late start.
    LATE_NS = 1_000_000
    # Every scenario in phase 1 sends and accepts identity only (D1).
    ENCODINGS = { "send" => "identity", "accept" => ["identity"] }.freeze
    CONTENTION_SLICE = 100_000
    OpenTally = Struct.new(:latency, :late, :outcomes, :achieved)

    def initialize(adapter, control: Control.attach)
      @adapter = adapter
      @control = control
      @lock = Mutex.new
      @failure = nil
      @stop = false
    end

    def run
      @control.each_command do |command|
        case command.fetch("cmd")
        when "prepare" then prepare(command.fetch("config"))
        when "schedule" then schedule(Schedule.from(command))
        when "finish" then return finish
        else raise ArgumentError, "unknown command #{command['cmd']}"
        end
      end
      raise "control input ended before finish"
    end

    private

    def prepare(config)
      @config = config
      @pattern = Pattern.new(Integer(config.fetch("payload")))
      @open = config.fetch("loop") == "open"
      @workers = @open ? Integer(config.fetch("pool")) : Integer(config.fetch("concurrency"))
      @call_timeout = Float(config.fetch("call_timeout_s", 30))
      extra = @adapter.load(config) || {}
      @adapter.build(config)
      extra = extra.merge(@adapter.facts) if @adapter.respond_to?(:facts)
      @encodings = @adapter.encodings
      event = { "event" => "prepared", "environment" => Environment.ruby_process(extra),
                "admission_budget" => @adapter.admission_budget, "encodings" => @encodings,
                "checker" => checker_cost }
      pool_check(event)
      encoding_check(event)
      @control.emit(event)
    end

    # Contract R8: the client's configured encodings must be the scenario's
    # identity; the server's ledger checks what crossed the wire.
    def encoding_check(event)
      return if @encodings == ENCODINGS

      fail_run("encoding", "the client is configured with #{@encodings.inspect}, the scenario expects " \
                           "#{ENCODINGS.inspect}")
      event["failure"] ||= @failure
    end

    # The open-loop worker pool is no larger than the smallest admission
    # budget in the group, so a variant never rejects what another queues.
    def pool_check(event)
      budget = @adapter.admission_budget
      return unless @open && budget && budget < @workers

      fail_run("pool", "admission budget #{budget} is below the open-loop worker pool of #{@workers}")
      event["failure"] = @failure
    end

    # The checker's own cost on this payload size, outside the window, after
    # an untimed warm-up of the same checks.
    def checker_cost(iterations = 1000)
      buffer = @pattern.fill(@pattern.buffer, 1)
      got = @pattern.fill(@pattern.buffer, 1)
      (iterations / 10).times { Check.payload(@pattern, 1, 0, got, buffer) }
      allocated = GC.stat(:total_allocated_objects)
      started = Bench.now
      iterations.times { Check.payload(@pattern, 1, 0, got, buffer) }
      elapsed = Bench.now - started
      { "payload" => @pattern.size, "ns_per_check" => elapsed / iterations,
        "allocations_per_check" => (GC.stat(:total_allocated_objects) - allocated).fdiv(iterations).round(2) }
    end

    # Every piece of state a worker or the dispatcher reads exists before
    # the first thread starts.
    def schedule(schedule)
      @schedule = schedule
      @in_call = Array.new(@workers, false)
      @records = Array.new(@workers) { +"".b }
      @windows = Array.new(@workers) { Histogram.new }
      @tallies = Array.new(@workers) { OpenTally.new(Histogram.new, Histogram.new, Hash.new(0), 0) }
      prepare_dispatcher if @open
      @meter = Meter.new(schedule, gauges: -> { gauges })
      start_contention
      @threads = Array.new(@workers) { |index| Thread.new { @open ? open_worker(index) : closed_worker(index) } }
      @dispatcher = Thread.new { dispatch } if @open
      @control.emit("event" => "scheduled", "quiescent_rss_kb" => @meter.quiescent)
    end

    # CPU-bound Ruby threads in the client process (D1's contention cells).
    def start_contention
      count = Integer(@config.fetch("contention_threads", 0))
      @contention = Array.new(count) do
        Thread.new do
          value = 0
          loop { CONTENTION_SLICE.times { value += 1 } }
        end
      end
    end

    def gauges
      sample = { "outstanding" => @in_call.count(true), "client" => @adapter.gauges || "unknown" }
      sample["queued"] = @queue.size if @open && @queue
      sample
    end

    def fail_run(check, message, call: nil)
      @lock.synchronize do
        @failure ||= { "check" => check, "message" => message, "call" => call }.compact
        @stop = true
      end
    end

    def invoke(id, buffer, timeout_s:, expiry_ns: nil)
      result = @adapter.call(id, buffer, timeout_s: timeout_s, expiry_ns: expiry_ns)
      payload, port = result.is_a?(Array) ? result : [result, 0]
      failure = Check.payload(@pattern, id, 0, payload, buffer)
      failure ? [:failed, failure, port] : [:completed, nil, port]
    rescue StandardError => e
      outcome, message = @adapter.respond_to?(:classify) ? @adapter.classify(e) : Check.classify(e)
      [outcome, message, e.respond_to?(:local_port) ? Integer(e.local_port) : 0]
    end

    # Each of N workers starts its next call when the previous one ends. A
    # call counts in the window, and its latency is recorded, when it
    # completes inside the window. Any outcome but completed fails the run;
    # a rejection is reported as an admission result, never as latency.
    def closed_worker(index)
      buffer = @pattern.buffer
      records = @records[index]
      window = @windows[index]
      Bench.sleep_until(@schedule.warmup_start)
      sequence = 0
      until @stop
        start = Bench.now
        break if start >= @schedule.window_end

        id = ((index + 1) << 32) | sequence
        sequence += 1
        @pattern.fill(buffer, id)
        @in_call[index] = true
        outcome, detail, port = invoke(id, buffer, timeout_s: @call_timeout)
        finish = Bench.now
        @in_call[index] = false
        Ledger.pack_call(records, id, start, start, finish, port, outcome)
        if outcome == :completed
          window.record(finish - start) if @schedule.in_window?(finish)
        else
          fail_run(outcome == :rejected ? "admission" : "call", "#{outcome}: #{detail}", call: id)
        end
      end
    end

    def prepare_dispatcher
      @queue = Thread::Queue.new
      @interval = 1e9 / Float(@config.fetch("rate"))
      @deadline_ns = (Float(@config.fetch("deadline_s")) * 1e9).round
      @dispatcher_cpu = {}
    end

    # Intended starts at the constant rate from the warm-up's start to the
    # window's end. A late dispatcher queues every overdue arrival at once,
    # so each scheduled arrival is accounted for.
    def dispatch
      arrival = 0
      loop do
        intended = @schedule.warmup_start + (arrival * @interval).round
        break if intended >= @schedule.window_end

        @dispatcher_cpu[:start] ||= Procfs.thread_cpu if intended >= @schedule.window_start
        Bench.sleep_until(intended)
        @queue << [arrival, intended]
        arrival += 1
      end
      @scheduled = arrival
      @dispatcher_cpu[:end] = Procfs.thread_cpu
      @workers.times { @queue << nil }
    end

    # A call's deadline counts from its intended start and travels as that
    # absolute expiry, so neither the queue nor request preparation extends
    # it. One dequeued after it expired ends as timed out before dispatch,
    # with no connection; one that succeeds after its expiry still counts as
    # timed out.
    def open_worker(index)
      buffer = @pattern.buffer
      records = @records[index]
      tally = @tallies[index]
      while (job = @queue.pop)
        arrival, intended = job
        id = arrival + 1
        expiry = intended + @deadline_ns
        start = Bench.now
        if start >= expiry
          outcome = :expired_in_queue
          finish = start
          port = 0
        else
          @pattern.fill(buffer, id)
          @in_call[index] = true
          outcome, detail, port = invoke(id, buffer, timeout_s: nil, expiry_ns: expiry)
          finish = Bench.now
          @in_call[index] = false
          outcome = :timed_out if outcome == :completed && finish > expiry
        end
        Ledger.pack_call(records, id, intended, start, finish, port, outcome)
        open_tally(tally, outcome, intended, start, finish)
        fail_run("call", "failed: #{detail}", call: id) if outcome == :failed
      end
    end

    # A late start is a cohort call dispatched more than LATE_NS after its
    # intended start, judged on its exact delay; the late histogram holds
    # those delays only. A call that expired in the queue never started and
    # counts by its outcome instead.
    def open_tally(tally, outcome, intended, start, finish)
      tally.achieved += 1 if outcome == :completed && @schedule.in_window?(finish)
      return unless @schedule.in_window?(intended)

      tally.outcomes[outcome] += 1
      tally.latency.record(finish - intended) if outcome == :completed
      delay = start - intended
      tally.late.record(delay) if outcome != :expired_in_queue && delay > LATE_NS
    end

    # The backlog at the window's end, from each call's timestamps: arrivals
    # due by then, those that had ended, those a worker was running (in
    # flight) and those still waiting for a worker (queued). Every arrival is
    # dispatched in the drain, so each one has a record.
    def backlog(calls)
      ending = @schedule.window_end
      due = calls.select { |call| call.intended < ending }
      { "due" => due.size, "ended" => due.count { |call| call.finish < ending },
        "in_flight" => due.count { |call| call.start < ending && call.finish >= ending },
        "queued" => due.count { |call| call.start >= ending } }
    end

    def finish
      @dispatcher&.join
      @threads.each(&:join)
      @contention.each(&:kill)
      data = @records.join
      write_records(data)
      calls = Ledger.unpack_calls(data)
      record = @open ? open_record(calls) : closed_record
      from, to = @meter.interval
      completed = calls.count { |call| call.outcome == :completed && call.finish >= from && call.finish < to }
      record.merge!(@meter.record(completed, resources: @contention.empty?))
      record["contention_threads"] = @contention.size
      record["harness_cpu"] = harness_cpu(record.delete("sampler_cpu_s"))
      record["calls"] = calls.size
      record["encodings"] = @encodings
      record["failure"] = @failure if @failure
      @control.emit(record)
      @adapter.close
    end

    def write_records(data) = File.binwrite(@config.fetch("records_path"), data)

    def closed_record
      histogram = @windows.reduce(Histogram.new) { |merged, window| merged.merge(window) }
      { "event" => "record", "loop" => "closed", "completed" => histogram.count,
        "throughput" => histogram.count / @schedule.window_seconds, "histogram" => histogram.to_h }
    end

    def open_record(calls)
      latency = @tallies.reduce(Histogram.new) { |merged, tally| merged.merge(tally.latency) }
      late = @tallies.reduce(Histogram.new) { |merged, tally| merged.merge(tally.late) }
      outcomes = @tallies.each_with_object(Hash.new(0)) do |tally, sum|
        tally.outcomes.each { |outcome, count| sum[outcome.to_s] += count }
      end
      achieved = @tallies.sum(&:achieved)
      { "event" => "record", "loop" => "open", "offered_rate" => Float(@config.fetch("rate")),
        "pool" => @workers, "deadline_s" => @deadline_ns / 1e9, "cohort" => outcomes.values.sum,
        "outcomes" => outcomes, "completed" => achieved, "throughput" => achieved / @schedule.window_seconds,
        "histogram" => latency.to_h,
        "late_starts" => { "count" => late.count, "threshold_ns" => LATE_NS, "histogram" => late.to_h },
        "backlog" => backlog(calls), "scheduled" => @scheduled }
    end

    # The harness's own threads: the sampler over the window, the open-loop
    # dispatcher over the window, and the control reader over its lifetime.
    def harness_cpu(sampler)
      cpu = { "sampler_s" => sampler, "control_lifetime_s" => Procfs.thread_cpu }
      if @dispatcher_cpu&.key?(:start) && @dispatcher_cpu.key?(:end)
        cpu["dispatcher_s"] = @dispatcher_cpu[:end] - @dispatcher_cpu[:start]
      end
      cpu
    end
  end
end
