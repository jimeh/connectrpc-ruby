# frozen_string_literal: true

require_relative "fleet"
require_relative "fleet_hub"
require_relative "host_side"

module Bench
  # The measured Ruby host side of a held fleet run (docs/plans/benchmarks.md,
  # D10): every client holds one server stream, and a publisher in the host's
  # reactor puts messages on each stream's queue. An adapter supplies the
  # host under test (bench/ruby/fleet_host.rb) or a stub
  # (bench/stubs/fleet_host.rb):
  #
  #   load(config) and stop -> as bench/lib/host_side.rb
  #   start(config, side) -> serves until #stop; returns the origin. The
  #     host calls side.hooked(headers) as HostSide describes,
  #     side.stream(...) from the streaming handler and side.control(...)
  #     from the unary one.
  #   spawn { } -> runs the block beside the handlers
  #   message(payload) -> one response message, shared by a push's targets
  #
  # The subscriber's request ids are Fleet.call_id(generation, client). It
  # steers the host with unary calls: "confirm" asks for one broadcast to a
  # generation once the older streams have ended, and "end" waits for the
  # publisher's last slot and then ends every stream.
  #
  # Plants (config "plant"): miss leaves the first target of the window's
  # first push without its message, and duplicate sends it two.
  class FleetHostSide < HostSide
    CONTROL_HEADER = "bench-control"
    PLANTS = %w[miss duplicate].freeze
    # How long a confirming broadcast waits for the old handlers to end.
    OLD_STREAMS_S = 10.0

    def initialize(adapter, control: Control.attach)
      super
      @hub = FleetHub.new
      @pushes = []
      @deliveries = +"".b
      @delivered = 0
      @published = Thread::Queue.new
    end

    # Serves one stream until its queue is closed: hello, then each message
    # the publisher queues. context.on_cancel registers a block to call when
    # the client has gone, and the block given sends one message.
    def stream(call_id, size, payload, context)
      check(call_id, size, payload)
      id = Integer(call_id, 10)
      registration = @hub.register(Fleet.server_of(id), Fleet.broadcast_of(id))
      cancel = context.on_cancel { registration.close }
      yield message(0, registration.client)
      while (pushed = registration.pop)
        yield pushed
      end
    ensure
      cancel&.unregister
      @hub.remove(registration) if registration
    end

    def control(command, call_id, size, payload)
      check(call_id, size, payload)
      case command
      when "confirm" then confirm(Fleet.broadcast_of(Integer(call_id, 10)))
      when "end"
        @published.pop
        @hub.close
      else raise ::ConnectRPC::Error.new(:invalid_argument, "unknown control #{command.inspect}")
      end
    end

    private

    # Fails the call and the run when a request is not the subscriber's
    # pattern for its id.
    def check(call_id, size, payload)
      @handled += 1
      failure = HostCheck.request(@pattern, @pattern.buffer, call_id, size, payload)
      return unless failure

      fail_request("call #{call_id || 'without an id'}: #{failure}")
      raise ::ConnectRPC::Error.new(:invalid_argument, failure)
    end

    def prepare(config)
      @config = config
      @plant = config["plant"]
      raise ArgumentError, "unknown fleet host plant #{@plant.inspect}" unless [nil, *plants].include?(@plant)

      @pattern = Pattern.new(Integer(config.fetch("payload")))
      facts = @adapter.load(config) || {}
      origin = @adapter.start(config, self)
      @quiescent = Procfs.status_kb("VmRSS")
      @control.emit("event" => "prepared", "origin" => origin, "environment" => Environment.ruby_process(facts))
    end

    def plants = PLANTS

    def schedule(schedule)
      @schedule = schedule
      @meter = Meter.new(schedule, gauges: -> { gauges }, counters: -> { { "delivered" => @delivered } },
                                   quiescent: @quiescent)
      @adapter.spawn { publish_slots }
      @control.emit("event" => "scheduled", "quiescent_rss_kb" => @meter.quiescent)
    end

    # gauged_at closes the interval in which the counts were read.
    def gauges
      clients, streams = @hub.counts
      { "clients" => clients, "streams" => streams, "open_files" => Procfs.open_files, "gauged_at" => Bench.now }
    end

    # Publishes every slot, late when the reactor was busy but never skipped.
    def publish_slots
      Fleet.slots(@schedule, @config["slot_ns"]).each_with_index do |slot, index|
        Bench.sleep_until(slot)
        publish(index + 1, slot, targets(index))
      end
    rescue StandardError => e
      @failure ||= { "check" => "publisher", "message" => "#{e.class}: #{e.message}" }
    ensure
      @published << true
    end

    def targets(index)
      return @hub.all(1) if @config.fetch("workload") == "broadcast"

      [@hub.find(index % @config.fetch("servers"), 1)].compact
    end

    # A push is timed from just before its first message is queued.
    def publish(id, slot, targets, **facts)
      planted = plant_due? ? targets.first : nil
      shared = message(id)
      at = Bench.now
      targets.each do |registration|
        times = { "miss" => 0, "duplicate" => 2 }.fetch(@plant, 1) if registration.equal?(planted)
        (times || 1).times { deliver(registration, id, shared) }
      end
      @pushes << { "id" => id, "slot" => slot, "at" => at, **facts }
    end

    # True once, at the first push of the window, when a fault is planted.
    def plant_due?
      return false if @plant.nil? || @planted || Bench.now < @schedule.window_start

      @planted = true
    end

    def deliver(registration, id, shared)
      return unless registration.push(shared)

      @delivered += 1
      Fleet.pack_delivery(@deliveries, id, 0, registration.client, registration.generation)
    end

    def message(id, index = 0) = @adapter.message(@pattern.fill(@pattern.buffer, id, index))

    def confirm(generation)
      stale = @hub.wait_for_only(generation, OLD_STREAMS_S)
      publish(generation, nil, @hub.all(generation), "stale" => stale)
    end

    def finish
      @meter.join
      @adapter.stop
      work = @config.fetch("work")
      File.write(File.join(work, Fleet::PUSHES_FILE), JSON.generate(@pushes))
      File.binwrite(File.join(work, Fleet::DELIVERIES_FILE), @deliveries)
      File.write(File.join(work, Fleet::REGISTRATIONS_FILE), JSON.generate(@hub.log))
      record = { "event" => "record", "pushes" => @pushes.size, "deliveries" => @delivered,
                 "registrations" => @hub.log.size, "hooked" => @hooked, "handled" => @handled,
                 "encodings" => @encodings, **@meter.record(@meter.counter_delta("delivered")) }
      failure = @failure || hook_failure
      record["failure"] = failure if failure
      @control.emit(record)
    end
  end
end
