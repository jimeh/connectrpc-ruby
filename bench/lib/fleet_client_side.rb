# frozen_string_literal: true

require_relative "check"
require_relative "control"
require_relative "environment"
require_relative "fleet"
require_relative "ledger"
require_relative "meter"
require_relative "pattern"
require_relative "procfs"

module Bench
  # The measured Ruby client of a direct fleet run (docs/plans/benchmarks.md,
  # D10): calling threads, started before the first broadcast, take servers
  # from one queue and call each once. An adapter supplies the transport under
  # test (bench/ruby/fleet_client.rb) or a stub (bench/stubs/fleet_client.rb).
  # A client that lives in one reactor uses bench/lib/fleet_reactor_side.rb.
  #
  #   load(config) -> requires what the client needs; returns extra facts
  #   open(origins) -> a connection set in the run's connection state, with
  #     call(server, id, buffer, timeout_s) -> the response payload, and close
  #   classify(error) -> [outcome, description], telling a refused connection
  #     and a dial timeout apart by their cause
  #   encodings -> as bench/lib/side.rb
  #   connect(origin) -> a bare connection, for the extra_connection plant
  #
  # A broadcast starts just before its first server is queued and completes
  # when the last of its calls has returned. Broadcasts run back to back
  # until the window ends, and the last one finishes in the drain. Each
  # call's record carries its broadcast's start as its intended start, and
  # reconciliation (bench/lib/fleet_reconcile.rb) computes every figure from
  # those records.
  #
  # Plants (config "plant"): miss skips one server of the first broadcast in
  # the window, duplicate calls one twice, and extra_connection opens a
  # second connection to one server at the window's start.
  class FleetClientSide
    PLANTS = %w[miss duplicate extra_connection].freeze
    # Enough threads to prime an idle fleet, whose runs declare none.
    PRIMING_THREADS = 32

    def initialize(adapter, control: Control.attach)
      @adapter = adapter
      @control = control
      @lock = Mutex.new
      @queue = Thread::Queue.new
      @ended = Thread::Queue.new
      @remaining = 0
      @in_call = 0
      @broadcasts = 0
      @errors = {}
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
      @plant = config["plant"]
      raise ArgumentError, "unknown fleet client plant #{@plant.inspect}" unless [nil, *PLANTS].include?(@plant)

      @state = config.fetch("state")
      @timeout = Float(config.fetch("call_timeout_s"))
      @pattern = Pattern.new(Integer(config.fetch("payload")))
      facts = @adapter.load(config) || {}
      @quiescent = Procfs.status_kb("VmRSS")
      @origins = JSON.parse(File.read(config.fetch("origins_path")))
      start_threads(Integer(config["threads"] || PRIMING_THREADS))
      @connections = @adapter.open(@origins) unless @state == "cold"
      prime if Fleet.primed?(@state)
      event = { "event" => "prepared", "environment" => Environment.ruby_process(facts),
                "encodings" => @adapter.encodings }
      if (mismatch = Check.encodings(@adapter.encodings))
        event["failure"] = { "check" => "encoding", "message" => mismatch }
      end
      @control.emit(event)
    end

    def start_threads(count)
      @records = Array.new(count) { +"".b }
      @threads = Array.new(count) { |index| Thread.new { worker(@records[index]) } }
    end

    # One checked call to each healthy server before the schedule starts. It
    # opens a pooled entry's connections and does a per-call entry's one-off
    # start-up work. Faulty servers are not called.
    def prime = broadcast(0, @connections, (0...@origins.size).to_a - @config.fetch("faulty"))

    # Sends one broadcast and waits until its last call has returned.
    def broadcast(number, connections, servers)
      return if servers.empty?

      @remaining = servers.size
      started = Bench.now
      servers.each { |server| @queue << [connections, number, server, started] }
      @ended.pop
    end

    def worker(records)
      buffer = @pattern.buffer
      while (job = @queue.pop)
        perform(records, buffer, *job)
      end
    end

    def perform(records, buffer, connections, number, server, started)
      id = Fleet.call_id(number, server)
      @pattern.fill(buffer, id)
      @lock.synchronize { @in_call += 1 }
      start = Bench.now
      outcome, detail = invoke(connections, server, id, buffer)
      finish = Bench.now
      Ledger.pack_call(records, id, started, start, finish, 0, outcome)
      ended(outcome, detail, number, server)
    end

    def invoke(connections, server, id, buffer)
      payload = connections.call(server, id, buffer, @timeout)
      failure = Check.payload(@pattern, id, 0, payload, buffer)
      failure ? [:failed, failure] : [:completed, nil]
    rescue StandardError => e
      @adapter.classify(e)
    end

    # The first error of each outcome is kept for the failure message.
    def ended(outcome, detail, number, server)
      last = @lock.synchronize do
        @errors[outcome] ||= "server #{server}, broadcast #{number}: #{detail}" if detail
        @in_call -= 1
        (@remaining -= 1).zero?
      end
      @ended << true if last
    end

    def schedule(schedule)
      @schedule = schedule
      @meter = Meter.new(schedule, gauges: -> { gauges }, quiescent: @quiescent)
      @broadcaster = Thread.new { broadcasts } unless %w[idle streams].include?(@state)
      @extra = Thread.new { extra_connection } if @plant == "extra_connection"
      @control.emit("event" => "scheduled", "quiescent_rss_kb" => @meter.quiescent)
    end

    def gauges = { "outstanding" => @in_call, "open_files" => Procfs.open_files }

    def extra_connection
      Bench.sleep_until(@schedule.window_start)
      @adapter.connect(@origins.first)
    end

    # Fault runs make no calls in the warm-up, so no dial to a faulty server
    # exists when the window starts.
    def broadcasts
      Bench.sleep_until(@config["fault"] ? @schedule.window_start : @schedule.warmup_start)
      while Bench.now < @schedule.window_end
        @broadcasts += 1
        connections = @connections || @adapter.open(@origins)
        broadcast(@broadcasts, connections, targets)
        close(connections) unless @connections
      end
    end

    def close(connections) = connections.close

    # Every server once, unless a plant changes the window's first broadcast.
    def targets
      servers = (0...@origins.size).to_a
      return servers unless %w[miss duplicate].include?(@plant) && !@planted && Bench.now >= @schedule.window_start

      @planted = true
      @plant == "miss" ? servers.drop(1) : servers + [0]
    end

    def finish
      @broadcaster&.join
      @meter.join
      extra = @extra&.value
      @queue.close
      @threads.each(&:join)
      data = @records.join
      File.binwrite(@config.fetch("records_path"), data)
      from, to = @meter.interval
      calls = Ledger.unpack_calls(data)
      completed = calls.count { |call| call.outcome == :completed && call.finish >= from && call.finish < to }
      record = { "event" => "record", "calls" => calls.size, "broadcasts" => @broadcasts,
                 "first_errors" => @errors.transform_keys(&:to_s), "threads" => @threads.size,
                 "encodings" => @adapter.encodings, **@meter.record(completed) }
      @control.emit(record)
      @connections&.close
      extra&.close
    end
  end
end
