# frozen_string_literal: true

require "json"
require "socket"
require_relative "control"
require_relative "ledger"

module Bench
  # What the fleet runs (docs/plans/benchmarks.md, D10) share between the
  # matrix, the sides and the supervisor: the parameters of one run, the
  # expectations that follow from them, the side files reconciliation reads
  # and the machine limits a run needs.
  #
  # A direct run has one Ruby client calling many servers, or holding many
  # server streams to a few. A held run has many clients, each holding one
  # server stream to one Ruby host.
  module Fleet
    # A group's fleet: its design and workload, the fleet size, the kind of
    # faulty server (nil, "refused" or "silent"), its own durations in seconds
    # and, where one client holds streams, how many it holds in all.
    Scenario = Data.define(:design, :workload, :servers, :fault, :warmup, :window, :streams) do
      def initialize(streams: nil, **) = super
    end

    # Every 20th server of a fault run is faulty.
    FAULT_EVERY = 20
    FAULT_TIMEOUT_S = 1.0
    CALL_TIMEOUT_S = 30.0
    # hyper's default connect_timeout, which these runs keep.
    CONNECT_TIMEOUT_S = 10.0
    KEEPALIVE_S = 10.0
    # The default stream limit of this project's hosts, which the Go servers of
    # a streams run enforce. A client fills one connection per server to it.
    STREAM_LIMIT = 100
    # The interval between a held workload's scheduled pushes.
    SLOT_NS = { "broadcast" => 1_000_000_000, "one" => 10_000_000 }.freeze
    # Both must cover twice the largest fleet, since a reconnecting client's
    # old stream can still be counted while its new one opens.
    HOST_LIMITS = { "max_requests" => 4096, "max_connections" => 4096 }.freeze

    ORIGINS_FILE = "fleet.origins.json"
    PUSHES_FILE = "host.pushes.json"
    DELIVERIES_FILE = "host.deliveries"
    REGISTRATIONS_FILE = "host.registrations.json"
    RECEIPTS_FILE = "client.receipts"
    STREAMS_FILE = "client.streams.json"
    CYCLES_FILE = "client.cycles.json"

    # A request the fleet peer handled: call id, connection id, the time its
    # message was decoded and checked, the time it ended, the index of the
    # server that handled it, HTTP major version, outcome, request and response
    # encoding.
    ENTRY_FORMAT = "Q<Q<Q<Q<L<L<L<L<L<"
    ENTRY_SIZE = 52
    Entry = Data.define(:call_id, :conn_id, :checked, :done, :server, :http, :outcome, :request_encoding, :encoding)

    # One message of one push: the push, when the client decoded it (0 in
    # the host's record of what it queued), the client and its generation.
    DELIVERY_FORMAT = "Q<Q<L<L<"
    DELIVERY_SIZE = 24
    Delivery = Data.define(:push, :at, :client, :generation)

    module_function

    # A run's parameters as plain values, which its records carry, its sides
    # are configured from and reconciliation derives its expectation from.
    def parameters(scenario, entry)
      common = scenario.to_h.transform_keys(&:to_s).except("warmup", "window", "streams")
      common.merge!("streams" => scenario.streams, "streams_per_connection" => STREAM_LIMIT) if scenario.streams
      if scenario.design == "direct"
        common.merge("state" => entry.state, "threads" => entry.threads, "keepalive_s" => entry.keepalive,
                     "call_timeout_s" => scenario.fault ? FAULT_TIMEOUT_S : CALL_TIMEOUT_S,
                     "connect_timeout_s" => CONNECT_TIMEOUT_S)
      else
        common.merge("slot_ns" => SLOT_NS[scenario.workload],
                     "keepalive_s" => entry.keepalive, **HOST_LIMITS)
      end
    end

    # The indexes of a direct run's faulty servers.
    def faulty(parameters)
      return [] unless parameters["fault"]

      (0...parameters.fetch("servers")).select { |index| (index % FAULT_EVERY) == FAULT_EVERY - 1 }
    end

    # Whether a direct run calls each healthy server once before its schedule
    # starts. A cold run opens a new connection set per broadcast instead.
    def primed?(state) = state != "cold"

    # A call's id names its broadcast (0 for priming calls, then from 1) and
    # its server.
    def call_id(broadcast, server) = (broadcast << 32) | (server + 1)
    def broadcast_of(call_id) = call_id >> 32
    def server_of(call_id) = (call_id & 0xffff_ffff) - 1

    # The server a streams run's stream goes to, filling one after another.
    # Streams are numbered from 0 and their call ids from 1.
    def stream_server(stream, parameters) = stream / parameters.fetch("streams_per_connection")

    # The absolute slots of a held run's scheduled pushes, counted from the
    # window's start and repeated through the warm-up. Push n is slot n - 1.
    # They fall half an interval off the whole seconds at which every side
    # samples itself, so a broadcast never coincides with a sample.
    def slots(schedule, interval)
      return [] unless interval

      first = -((schedule.window_start - schedule.warmup_start) / interval)
      (first..).lazy.map { |index| schedule.window_start + (index * interval) + (interval / 2) }
               .take_while { |slot| slot < schedule.window_end }.to_a
    end

    def pack_entry(buffer, *fields) = fields.pack(ENTRY_FORMAT, buffer: buffer)

    def read_entries(path)
      Ledger.records(File.binread(path), File.basename(path), ENTRY_SIZE,
                     ENTRY_FORMAT) do |call, conn, checked, done, server, http, outcome, request, response|
        Entry.new(call, conn, checked, done, server, http,
                  Ledger::SERVER_OUTCOMES.fetch(outcome) { :"unknown_#{outcome}" },
                  Ledger::ENCODINGS.fetch(request, "other"), Ledger::ENCODINGS.fetch(response, "other"))
      end
    end

    def pack_delivery(buffer, push, at, client, generation)
      [push, at, client, generation].pack(DELIVERY_FORMAT, buffer: buffer)
    end

    def read_deliveries(path)
      Ledger.records(File.binread(path), File.basename(path), DELIVERY_SIZE, DELIVERY_FORMAT) do |*fields|
        Delivery.new(*fields)
      end
    end

    # Why this machine or the chosen durations cannot run a selected fleet
    # group, checked before anything starts. limits: Environment.limits.
    # window: an override in seconds, or nil for each group's own.
    def refusals(groups, limits, window: nil)
      groups.select(&:fleet).flat_map do |group|
        fleet = group.fleet
        refusals = [descriptor_refusal(fleet, limits["nofile_soft"]), *queue_refusals(fleet, limits),
                    window_refusal(fleet, window || fleet.window)]
        refusals.compact.map { |reason| "#{group.id}: #{reason}" }
      end
    end

    def descriptor_refusal(fleet, soft)
      needed = (2 * fleet.servers) + 512
      "RLIMIT_NOFILE is #{soft}, a fleet of #{fleet.servers} needs #{needed}" if soft && soft < needed
    end

    # A full accept queue would turn a mass reconnect into a measure of SYN
    # retries.
    def queue_refusals(fleet, limits)
      return [] unless fleet.workload == "reconnect"

      { "net.core.somaxconn" => limits["somaxconn"], "Socket::SOMAXCONN" => limits["ruby_somaxconn"] }
        .filter_map do |name, value|
          "#{name} is #{value}, a mass reconnect needs #{fleet.servers}" if value && value < fleet.servers
        end
    end

    # An idle run's window must hold a round of keepalive PINGs, and a window
    # of scheduled pushes at least one of them.
    def window_refusal(fleet, window)
      if fleet.workload == "idle"
        "a window of #{window} s holds no round of PINGs at #{KEEPALIVE_S} s" if window <= KEEPALIVE_S
      elsif (interval = SLOT_NS[fleet.workload])
        schedule = Schedule.new(warmup_start: 0, window_start: 0, window_end: (window * 1e9).round)
        "a window of #{window} s holds no push, the first is due after #{interval / 2e9} s" if
          slots(schedule, interval).empty?
      end
    end
  end
end
