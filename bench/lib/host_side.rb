# frozen_string_literal: true

require "json"
require_relative "control"
require_relative "environment"
require_relative "host_check"
require_relative "meter"
require_relative "pattern"

module Bench
  # The measured Ruby host side of phase 2 (docs/plans/benchmarks.md, D1
  # rank 2): the control protocol, the Peer Unary handler's request check,
  # the entry hook's encoding record and the side's record. An adapter
  # supplies the host under test (bench/ruby/host_server.rb) or a stub
  # (bench/stubs/host.rb):
  #
  #   load(config) -> requires what the host needs; returns extra facts
  #   start(config, side) -> serves until #stop; returns the origin. The
  #     host calls side.hooked(headers) at every core Server entry before
  #     dispatch, and side.handle(call_id, size, payload) from the Unary
  #     handler with a block that builds the response from the payload to
  #     echo; handle returns that response or raises.
  #   stop
  #
  # Boundaries: a request counts as served once its handler has built the
  # response message, before the host encodes and writes it, and the
  # in-flight gauge counts handler executions, the build included. The hook
  # count must equal the handler count (and be nonzero), so a host or
  # protocol whose requests bypass the hooked entries fails rather than
  # passing unchecked, and each call id must reach the handler once. The
  # lifetime totals go to
  # config "totals_path" for the supervisor's reconciliation against the
  # Go driver's on-wire calls.
  class HostSide
    # The headers the Go driver sets on every call (bench/peer/server.go).
    CALL_HEADER = "bench-call"
    SIZE_HEADER = "bench-size"
    COMPLETION = "handler completion with the response message built, before the host encodes and writes it"
    INFLIGHT = "handler executions in progress"

    def initialize(adapter, control: Control.attach)
      @adapter = adapter
      @control = control
      @done = []
      @calls = []
      @handled = 0
      @hooked = 0
      @inflight = 0
      @encodings = Hash.new(0)
      @failure = nil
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

    # The entry hook: every request a core Server entry receives, before
    # core dispatches it. A non-identity request encoding fails the run on
    # its own, since core may reject the request before any handler runs.
    def hooked(headers)
      @hooked += 1
      encoding = HostCheck.encoding(headers)
      @encodings[encoding] += 1
      return if encoding == "identity"

      call = Array(headers[CALL_HEADER]).first
      fail_request("call #{call || 'without an id'} sent a #{encoding} request, the scenario expects identity")
    end

    # The Peer Unary handler's work: checks the request, applies a plant,
    # and yields the payload to echo to the block that builds the response.
    # The request counts as served only once that block returns. A failed
    # check raises ConnectRPC::Error, so the driver's call fails too. The
    # call id is only kept here; finish looks for a repeat, outside the
    # measured work.
    def handle(call_id, size, payload)
      @inflight += 1
      @handled += 1
      failure = HostCheck.request(@pattern, @scratch, call_id, size, payload)
      if failure
        fail_request("call #{call_id || 'without an id'}: #{failure}")
        raise ::ConnectRPC::Error.new(:invalid_argument, failure)
      end
      @calls << HostCheck.uint64(call_id)
      response = yield plant(payload)
      @done << Bench.now
      response
    ensure
      @inflight -= 1
    end

    private

    # Keeps the first request failure.
    def fail_request(message)
      @failure = { "check" => "request", "message" => message } if @failure.nil?
    end

    # Self-test plants (never in a measured run): corrupt flips the last
    # response payload byte, and status fails every call in the handler.
    def plant(payload)
      case @plant
      when "corrupt"
        payload = payload.dup
        payload.setbyte(payload.bytesize - 1, payload.getbyte(-1) ^ 0xff)
        payload
      when "status" then raise ::ConnectRPC::Error.new(:internal, "planted failure")
      else payload
      end
    end

    def prepare(config)
      @config = config
      @plant = config["plant"]
      raise ArgumentError, "unknown host plant #{@plant.inspect}" unless [nil, "corrupt", "status"].include?(@plant)

      @pattern = Pattern.new(Integer(config.fetch("payload")))
      @scratch = @pattern.buffer
      facts = @adapter.load(config) || {}
      origin = @adapter.start(config, self)
      @control.emit("event" => "prepared", "origin" => origin, "checker" => checker_cost,
                    "environment" => Environment.ruby_process(facts))
    end

    # The request check's own cost on this payload size, outside the
    # window, after an untimed warm-up of the same checks.
    def checker_cost(iterations = 1000)
      payload = @pattern.fill(@pattern.buffer, 1)
      scratch = @pattern.buffer
      size = @pattern.size.to_s
      (iterations / 10).times { HostCheck.request(@pattern, scratch, "1", size, payload) }
      allocated = GC.stat(:total_allocated_objects)
      started = Bench.now
      iterations.times { HostCheck.request(@pattern, scratch, "1", size, payload) }
      elapsed = Bench.now - started
      { "payload" => @pattern.size, "ns_per_check" => elapsed / iterations,
        "allocations_per_check" => (GC.stat(:total_allocated_objects) - allocated).fdiv(iterations).round(2) }
    end

    def schedule(schedule)
      @schedule = schedule
      @meter = Meter.new(schedule, gauges: -> { { "inflight" => @inflight } },
                                   counters: -> { { "served" => @done.size } })
      @control.emit("event" => "scheduled", "quiescent_rss_kb" => @meter.quiescent)
    end

    # Throughput counts the nominal window; CPU, GC and allocations count
    # the meter's resource interval (bench/lib/meter.rb).
    def finish
      @meter.join
      @adapter.stop
      from, to = @meter.interval
      in_interval = @done.count { |at| at >= from && at < to }
      totals = { "hooked" => @hooked, "handled" => @handled, "served" => @done.size }
      File.write(@config.fetch("totals_path"), JSON.generate(totals))
      window = @done.count { |at| @schedule.in_window?(at) }
      record = { "event" => "record", "requests" => @done.size, "window_requests" => window,
                 "served_in_interval" => in_interval, "served_counter_delta" => @meter.counter_delta("served"),
                 **totals, "encodings" => @encodings,
                 "boundaries" => { "completion" => COMPLETION, "inflight" => INFLIGHT },
                 **@meter.record(in_interval) }
      failure = @failure || repeat_failure || hook_failure
      record["failure"] = failure if failure
      @control.emit(record)
    end

    # The driver sends each call id once, so a repeat is the host's doing or
    # an HTTP retry, and neither is a run to measure.
    def repeat_failure
      id, count = @calls.tally.find { |_id, times| times > 1 }
      id && { "check" => "request", "message" => "call #{id} reached the host's handler #{count} times" }
    end

    def hook_failure
      message = if @hooked.zero?
                  "the entry hook saw no request, so it did not observe this host and protocol"
                elsif @hooked != @handled
                  "the entry hook saw #{@hooked} requests and the handler #{@handled}; " \
                    "every request must pass both exactly once"
                end
      message && { "check" => "hook", "message" => message }
    end
  end
end
