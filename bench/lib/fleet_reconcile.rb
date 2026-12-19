# frozen_string_literal: true

require "json"
require_relative "fleet"
require_relative "histogram"
require_relative "reconcile"

module Bench
  # Reconciles a fleet run (docs/plans/benchmarks.md, D10) with an
  # expectation derived from the run's parameters alone, so two sides that
  # agree on the same omission still fail, and computes the run's figures
  # from the same side files. Each failure names the server or client
  # concerned; one that starts with "server side" blames the server side.
  class FleetReconcile
    EVIDENCE = "exactly-once"
    # Work repeats back to back until the window ends. The last round may end
    # a little before it, while a cold transport closes.
    IDLE_SLACK_NS = 1_000_000_000

    attr_reader :failures

    # parameters: Fleet.parameters of the run. sides: both sides' records,
    # by "client" and "server".
    def self.for_run(parameters:, schedule:, work:, sides:)
      design = if parameters.fetch("design") == "held" then FleetHeldReconcile
               else parameters["streams"] ? FleetStreamsReconcile : FleetDirectReconcile
               end
      design.new(parameters, schedule, sides, **design.read(work)).call
    end

    def self.json(role, work, name) = Reconcile.read(role) { JSON.parse(File.read(File.join(work, name))) }

    def initialize(parameters, schedule, sides)
      @parameters = parameters
      @schedule = schedule
      @sides = sides
      @servers = parameters.fetch("servers")
      @workload = parameters.fetch("workload")
      @failures = []
    end

    def call
      check
      { "evidence" => EVIDENCE, "status" => @failures.empty? ? "passed" : "failed",
        "failures" => @failures.first(20), "failure_count" => @failures.size, **counts, "figures" => figures }
    end

    private

    def fail!(message) = @failures << message

    def samples(role) = @sides.dig(role, "samples") || []

    # finish: when the last round ended.
    def check_repeated(last, finish)
      early = @schedule.window_end - finish
      fail!("#{last} was the last, #{(early / 1e9).round(1)} s before the window ended") if early > IDLE_SLACK_NS
    end

    # gauges: names that must equal the fleet's size, or each with its own
    # expected value. Fails the first sample of each that differs, outside the
    # given intervals.
    def check_samples(role, gauges, except: [])
      prefix = role == "server" ? "server side: " : ""
      checked = samples(role).reject do |sample|
        except.any? { |from, to| sample["at"] <= to && sample.fetch("gauged_at", sample["at"]) >= from }
      end
      fail!("#{prefix}no sample was taken in the window") if samples(role).empty?
      gauges = gauges.to_h { |gauge| [gauge, @servers] } if gauges.is_a?(Array)
      gauges.each do |gauge, expected|
        sample = checked.find { |entry| entry[gauge] != expected }
        next unless sample

        second = ((sample["at"] - @schedule.window_start) / 1e9).round(1)
        fail!("#{prefix}#{sample[gauge].inspect} #{gauge.tr('_', ' ')} at #{second} s into the window, " \
              "expected #{expected}")
      end
    end

    # Keepalive is the only traffic an idle connection has, so bytes arrive
    # on every connection with it and on none without it.
    def check_idle_traffic(read)
      expected = !@parameters["keepalive_s"].nil?
      index, = read.sort_by(&:first).find { |_index, seen| seen != expected }
      return unless index

      fail!("#{expected ? 'no bytes' : 'bytes'} arrived on the connection of #{subject} #{index} during the idle " \
            "window, with keepalive #{expected ? 'on' : 'off'}")
    end

    # The same connections to the direct servers stay open through the window,
    # with no traffic but keepalive.
    def check_untouched(connections)
      closed = connections.find { |connection| connection.closed.between?(1, @schedule.window_end - 1) }
      fail!("server #{closed.server} lost its connection before the window ended") if closed
      check_idle_traffic(connections.map { |connection| [connection.server, connection.read] })
    end

    def stats(values)
      return if values.empty?

      sorted = values.sort
      middle = sorted.size / 2
      median = sorted.size.odd? ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2
      { "count" => sorted.size, "median" => median, "min" => sorted.first, "max" => sorted.last }
    end

    def histogram(values) = values.each_with_object(Histogram.new) { |value, result| result.record(value) }.to_h
  end

  # One Ruby client's unary calls to every server.
  class FleetDirectReconcile < FleetReconcile
    # A silent server's pooled call may end as the shared dial does, so an
    # earlier call must have been running when that dial began.
    DIAL_SLACK_NS = 250_000_000
    DEADLINE_SLACK_NS = 5_000_000

    Connection = Data.define(:id, :server, :accepted, :closed, :calls, :read)

    def self.read(work)
      { calls: Reconcile.read(:client) { Ledger.read_calls(File.join(work, "client.calls")) }, **read_server(work) }
    end

    def self.read_server(work)
      entries = Reconcile.read(:server) { Fleet.read_entries(File.join(work, Reconcile::LEDGER_FILE)) }
      rows = json(:server, work, Reconcile::CONNECTIONS_FILE)
      connections = Reconcile.read(:server) do
        rows.map { |row| Connection.new(*row.fetch_values(*%w[id server accepted closed calls read_in_window])) }
      end
      { entries: entries, connections: connections }
    end

    def initialize(parameters, schedule, sides, calls:, entries:, connections:)
      super(parameters, schedule, sides)
      @calls = calls.sort_by(&:id)
      @entries = entries
      @connections = connections
      @state = parameters.fetch("state")
      @faulty = Fleet.faulty(parameters)
      @healthy = (0...@servers).to_a - @faulty
      @by_id = connections.to_h { |connection| [connection.id, connection] }
      @by_server = connections.group_by(&:server)
      @handled = entries.group_by(&:call_id)
      @broadcasts = @calls.group_by { |call| Fleet.broadcast_of(call.id) }
      @priming = @broadcasts.delete(0) || []
    end

    private

    def subject = "server"

    def broadcast_name(number) = number.zero? ? "the priming" : "broadcast #{number}"

    # Warm and idle fleets keep the one connection per server that its priming
    # call opened.
    def pooled? = %w[warm idle].include?(@state)

    def check
      check_pairs(broadcast_name(0), @priming, Fleet.primed?(@state) ? @healthy : [])
      check_broadcasts
      check_unknown_entries
      @calls.each { |call| check_call(call) }
      check_connections
      check_idle if @workload == "idle"
    end

    # Broadcasts are numbered from 1 without a gap and run back to back until
    # the window ends.
    def check_broadcasts
      last = @broadcasts.keys.max || 0
      if @workload == "idle"
        fail!("an idle run made #{last} broadcast(s)") if last.positive?
        return
      end
      (1..last).each do |number|
        check_pairs(broadcast_name(number), @broadcasts.fetch(number, []), (0...@servers).to_a)
      end
      return fail!("no broadcast started in the window") if in_window.empty?

      check_repeated("broadcast #{last}", @broadcasts.fetch(last, []).map(&:finish).max.to_i)
    end

    # One client record for every expected server and none for another.
    def check_pairs(name, calls, expected)
      counts = calls.map { |call| Fleet.server_of(call.id) }.tally
      (expected - counts.keys).each { |server| fail!("#{name} never called server #{server}") }
      (counts.keys - expected).each { |server| fail!("#{name} called server #{server}, which it must not") }
      counts.each { |server, count| fail!("#{name} called server #{server} #{count} times") if count > 1 }
    end

    def check_unknown_entries
      known = @calls.to_h { |call| [call.id, true] }
      @entries.each do |entry|
        next if known[entry.call_id]

        fail!("server #{entry.server} handled a call the client never recorded " \
              "(broadcast #{Fleet.broadcast_of(entry.call_id)}, server #{Fleet.server_of(entry.call_id)})")
      end
    end

    def check_call(call)
      server = Fleet.server_of(call.id)
      entries = @handled.fetch(call.id, [])
      where = "in #{broadcast_name(Fleet.broadcast_of(call.id))}"
      return check_faulty_call(call, server, entries, where) if @faulty.include?(server)

      if call.outcome != :completed
        detail = @sides.dig("client", "first_errors", call.outcome.to_s)
        fail!("healthy server #{server} failed #{where}: #{call.outcome}#{" (first such error: #{detail})" if detail}")
      end
      return fail!("server #{server} never handled its call #{where}") if entries.empty?
      return fail!("server #{server} handled its call #{where} #{entries.size} times") if entries.size > 1

      check_entry(entries.first, server, where)
    end

    def check_entry(entry, server, where)
      if entry.server != server
        fail!("server #{entry.server} handled the call for server #{server} #{where}")
      elsif entry.outcome != :ok
        fail!("server side: server #{server} recorded #{entry.outcome} #{where}")
      elsif entry.http != 2
        fail!("server #{server} was called over HTTP/#{entry.http} #{where}, the scenario declares HTTP/2")
      elsif [entry.request_encoding, entry.encoding] != %w[identity identity]
        fail!("server #{server} saw #{entry.request_encoding} and sent #{entry.encoding} #{where}, " \
              "the scenario expects identity")
      end
    end

    def check_faulty_call(call, server, entries, where)
      fault = @parameters["fault"]
      unless entries.empty?
        return fail!("server side: #{fault} server #{server} handled a call #{where}, it must not answer")
      end
      return if expected_failure?(call, server, fault)

      fail!("#{fault} server #{server} ended #{where} as #{call.outcome} after " \
            "#{((call.finish - call.start) / 1e6).round} ms, which is not how a #{fault} server fails")
    end

    def expected_failure?(call, server, fault)
      return call.outcome == :refused if fault == "refused"
      return shared_dial?(call, server) if call.outcome == :connect_timed_out

      deadline = (@parameters.fetch("call_timeout_s") * 1e9).round
      call.outcome == :timed_out && call.finish - call.start >= deadline - DEADLINE_SLACK_NS
    end

    # hyper shares one dial per server, which outlives the call that started
    # it; a later call that joins it ends when the dial times out.
    def shared_dial?(call, server)
      return false if @state == "per-call"

      started = call.finish - (@parameters.fetch("connect_timeout_s") * 1e9).round
      calls_to(server).any? do |other|
        other.start < call.start && other.start - DIAL_SLACK_NS <= started && started <= other.finish + DIAL_SLACK_NS
      end
    end

    def calls_to(server)
      @calls_to ||= @calls.group_by { |call| Fleet.server_of(call.id) }
      @calls_to.fetch(server, [])
    end

    def check_connections
      check_named_connections
      named = @entries.group_by(&:conn_id).transform_values(&:size)
      @connections.each do |connection|
        next if connection.calls == named.fetch(connection.id, 0)

        fail!("server side: server #{connection.server} counted #{connection.calls} call(s) on a connection its " \
              "ledger names #{named.fetch(connection.id, 0)} time(s)")
      end
      @healthy.each { |server| pooled? ? check_primed(server) : check_one_each(server) }
      (@by_server.keys - @healthy).each { |server| fail!("server side: faulty server #{server} accepted a connection") }
    end

    # Every ledger entry names a connection that its own server accepted. The
    # rules below compare ids, so entries that share an unknown one, such as
    # the 0 of a failed lookup, would satisfy them.
    def check_named_connections
      @entries.group_by(&:server).each do |server, entries|
        entry = entries.find { |candidate| @by_id[candidate.conn_id]&.server != server }
        next unless entry

        owner = @by_id[entry.conn_id]&.server
        named = owner ? "a connection of server #{owner}" : "connection #{entry.conn_id}, which no server accepted"
        fail!("server side: server #{server} handled a call in " \
              "#{broadcast_name(Fleet.broadcast_of(entry.call_id))} on #{named}")
      end
    end

    # Every call used the one connection that completed the priming call.
    def check_primed(server)
      accepted = @by_server.fetch(server, []).size
      if accepted != 1
        fail!("server #{server} accepted #{accepted} connection(s) in a #{@state} run, expected only the one its " \
              "priming call opened")
      end
      primed = @handled.fetch(Fleet.call_id(0, server), []).first
      calls_to(server).each do |call|
        entry = @handled.fetch(call.id, []).first
        next if entry.nil? || (primed && primed.outcome == :ok && entry.conn_id == primed.conn_id)

        return fail!("server #{server} was called in broadcast #{Fleet.broadcast_of(call.id)} on a connection that " \
                     "completed no priming call")
      end
    end

    # Every call opened its own connection.
    def check_one_each(server)
      calls = calls_to(server)
      accepted = @by_server.fetch(server, []).size
      if accepted != calls.size
        fail!("server #{server} accepted #{accepted} connection(s) for #{calls.size} #{@state} call(s)")
      end
      calls.each do |call|
        entry = @handled.fetch(call.id, []).first
        connection = entry && @by_id[entry.conn_id]
        next unless connection
        next if connection.calls == 1 && connection.accepted.between?(call.start, call.finish)

        return fail!("server #{server} was called in broadcast #{Fleet.broadcast_of(call.id)} on a connection that " \
                     "was not its own (#{@state})")
      end
    end

    def check_idle
      check_samples("server", %w[open_connections])
      check_untouched(@connections)
    end

    def in_window
      @in_window ||= @broadcasts.select { |_number, calls| @schedule.in_window?(calls.first.intended) }
    end

    def counts
      { "accepted" => @connections.size,
        "opened_in_window" => @connections.count { |connection| @schedule.in_window?(connection.accepted) },
        "broadcasts" => @broadcasts.size, "calls" => @calls.size, "ledger_entries" => @entries.size,
        "not_on_wire" => @calls.count { |call| !@handled.key?(call.id) } }
    end

    def figures
      return {} if @workload == "idle"

      calls = in_window.values.flatten
      outcome = ->(selected) { selected.map { |call| call.outcome.to_s }.tally }
      faulty, healthy = calls.partition { |call| @faulty.include?(Fleet.server_of(call.id)) }
      { "completion" => stats(in_window.values.map { |broadcast| broadcast.map(&:finish).max - broadcast[0].intended }),
        "last_healthy" => stats(in_window.values.filter_map { |broadcast| last_healthy(broadcast) }),
        "latency" => histogram(calls.select { |call| call.outcome == :completed }
                                    .map { |call| call.finish - call.start }),
        "healthy_outcomes" => outcome.call(healthy), "faulty_outcomes" => outcome.call(faulty) }
    end

    # Until the last healthy server had decoded and checked its message.
    def last_healthy(broadcast)
      checked = broadcast.filter_map { |call| @handled.fetch(call.id, []).first&.checked }.max
      checked && (checked - broadcast.first.intended)
    end
  end

  # Many clients' streams held by one Ruby host.
  class FleetHeldReconcile < FleetReconcile
    def self.read(work)
      { pushes: json(:server, work, Fleet::PUSHES_FILE), registrations: json(:server, work, Fleet::REGISTRATIONS_FILE),
        deliveries: Reconcile.read(:server) { Fleet.read_deliveries(File.join(work, Fleet::DELIVERIES_FILE)) },
        receipts: Reconcile.read(:client) { Fleet.read_deliveries(File.join(work, Fleet::RECEIPTS_FILE)) },
        streams: json(:client, work, Fleet::STREAMS_FILE), cycles: json(:client, work, Fleet::CYCLES_FILE) }
    end

    def initialize(parameters, schedule, sides, pushes:, registrations:, deliveries:, receipts:, streams:, cycles:)
      super(parameters, schedule, sides)
      @pushes = pushes
      @registrations = registrations
      @deliveries = deliveries
      @receipts = receipts
      @streams = streams
      @cycles = cycles
      @slots = Fleet.slots(schedule, parameters["slot_ns"])
      @published = pushes.to_h { |push| [push.fetch("id"), push] }
    end

    private

    def subject = "client"
    def reconnect? = @workload == "reconnect"

    # Each cycle connects the next generation, counted from 1.
    def generations = @generations ||= (1..(@cycles.size + 1)).to_a

    def check
      check_cycles
      check_streams
      check_cycle_evidence
      check_pushes
      check_messages("server side: the host queued", @deliveries)
      check_messages("the subscriber received", @receipts)
      check_order
      check_overlap if @workload == "broadcast"
      check_held
      check_idle_traffic(@streams.map { |stream| [stream["client"], stream["read_in_window"]] }) if @workload == "idle"
      check_cycle_times if reconnect?
    end

    # Each cycle has its confirming broadcast.
    def check_cycles
      unless reconnect?
        fail!("a #{@workload} run reconnected #{@cycles.size} time(s)") unless @cycles.empty?
        return
      end
      @cycles.each_with_index do |cycle, index|
        generation = index + 2
        if cycle["generation"] != generation
          fail!("cycle #{index + 1} connected generation #{cycle['generation']}, expected #{generation}")
        elsif !@published.key?(generation)
          fail!("server side: the reconnect to generation #{generation} has no confirming broadcast")
        elsif @published[generation]["stale"].to_i.positive?
          fail!("server side: #{@published[generation]['stale']} old stream(s) were still registered 10 s after the " \
                "reconnect to generation #{generation}")
        end
      end
    end

    # The times the reconnect figure rests on: a cycle connects when the last
    # hello of its generation arrives, everything its generation did lies
    # between its start and its end, and its confirming broadcast comes between
    # the last hello and the end.
    def check_cycle_evidence
      streams = @streams.group_by { |stream| stream["generation"] }
      previous = 0
      @cycles.each do |cycle|
        generation, start, connected, finish = cycle.fetch_values("generation", "start", "connected", "end")
        name = "the reconnect to generation #{generation}"
        opened = streams.fetch(generation, [])
        latest = opened.map { |stream| stream["hello"].to_i }.max
        fail!("#{name} started #{previous - start} ns before the previous one ended") if start < previous
        unless connected.between?(start, finish)
          fail!("#{name} connected #{connected - start} ns after its start and ended #{finish - start} ns after it")
        end
        if connected != latest
          fail!("#{name} connected at #{connected}, but its last hello arrived at #{latest.inspect}")
        end
        check_within(name, opened, start, finish)
        check_confirmation(name, generation, connected, finish)
        previous = finish
      end
    end

    def check_within(name, streams, start, finish)
      stream = streams.find do |opened|
        [*opened["dialed"], opened["hello"].to_i].any? { |at| !at.between?(start, finish) }
      end
      fail!("client #{stream['client']} dialed or had its hello outside #{name}") if stream
    end

    def check_confirmation(name, generation, connected, finish)
      push = @published[generation]
      if push && push["at"].nil?
        fail!("server side: the confirming broadcast of #{name} has no time")
      elsif push && !push["at"].between?(connected, finish)
        fail!("server side: #{name} was confirmed #{push['at'] - connected} ns after its last hello")
      end
      late = received.fetch(generation, []).find { |receipt| receipt.at > finish }
      fail!("client #{late.client} received the confirming broadcast after #{name} had ended") if late
    end

    # Cycles run back to back from the warm-up until the window ends.
    def check_cycle_times
      return fail!("no reconnect cycle started in the window") if cycles_in_window.empty?

      check_repeated("the reconnect to generation #{@cycles.last['generation']}", @cycles.last["end"])
    end

    # Each generation has one stream per client on both sides, each on a
    # connection of its own and a hello after its dial. The last generation's
    # streams all end well, and a reconnect dropped every other one before that.
    def check_streams
      check_members("the subscriber opened", @streams.map { |stream| stream.fetch_values("client", "generation") })
      check_members("server side: the host registered", @registrations.map { |entry| entry.first(2) })
      @streams.each do |stream|
        client = "client #{stream['client']}'s stream (generation #{stream['generation']})"
        fail!("#{client} dialed #{stream['dialed'].size} connections, expected 1") if
          stream["dialed"].size != 1
        fail!("#{client} has no hello") if stream["hello"].to_i.zero?
        if stream["hello"].to_i.positive? && stream["dialed"].any? { |at| at > stream["hello"] }
          fail!("#{client} had its hello before it dialed")
        end
        if stream["generation"] == generations.last
          fail!("#{client} did not read a successful end of stream") unless stream["ended"]
        elsif stream["ended"]
          fail!("#{client} ended before the reconnect dropped it")
        end
      end
    end

    def check_members(who, members)
      counts = members.tally
      expected = generations.flat_map { |generation| (0...@servers).map { |client| [client, generation] } }
      (expected - counts.keys).each do |client, generation|
        fail!("#{who} no stream for client #{client} (generation #{generation})")
      end
      known = expected.to_h { |member| [member, true] }
      counts.each do |(client, generation), count|
        if !known[[client, generation]]
          fail!("#{who} a stream for client #{client} (generation #{generation}), which is not in the fleet")
        elsif count > 1
          fail!("#{who} #{count} streams for client #{client} (generation #{generation})")
        end
      end
    end

    # The ids and slots the schedule implies, in order.
    def check_pushes
      ids = @pushes.map { |push| push["id"] }
      expected_pushes.each do |id, slot|
        next fail!("server side: the host published no push #{id}") unless @published.key?(id)
        next if slot.nil?

        at = @published[id].fetch("at")
        fail!("server side: push #{id} was published for another slot") if @published[id]["slot"] != slot
        fail!("server side: push #{id} was published #{slot - at} ns before its slot") if at < slot
      end
      extra = ids.find { |id| !expected_pushes.key?(id) } || ids.tally.find { |_id, count| count > 1 }&.first
      fail!("server side: the host published push #{extra}, which no slot accounts for") if extra
    end

    # Push id => slot. A reconnect's confirming broadcast is numbered by its
    # generation and has no slot.
    def expected_pushes
      @expected_pushes ||= if reconnect? then generations.drop(1).to_h { |generation| [generation, nil] }
                           else @slots.each_with_index.to_h { |slot, index| [index + 1, slot] }
                           end
    end

    # The push ids one client's stream must carry, in order.
    def expected_messages(client, generation)
      if reconnect? then generation == 1 ? [] : [generation]
      elsif @workload == "one" then expected_pushes.keys.select { |id| (id - 1) % @servers == client }
      else expected_pushes.keys
      end
    end

    def check_messages(who, records)
      actual = records.group_by { |record| [record.client, record.generation] }
      members = generations.flat_map { |generation| (0...@servers).map { |client| [client, generation] } }
      (members | actual.keys).each do |client, generation|
        got = actual.fetch([client, generation], []).map(&:push)
        unless client < @servers && generations.include?(generation)
          next fail!("#{who} push #{got.first} for client #{client} (generation #{generation}), " \
                     "which is not in the fleet")
        end

        expected = expected_messages(client, generation)
        next if got == expected

        difference(who, "client #{client}", got, expected)
      end
    end

    def difference(who, client, got, expected)
      if (missing = (expected - got).first) then fail!("#{who} no push #{missing} for #{client}")
      elsif (stray = (got - expected).first) then fail!("#{who} push #{stray} for #{client}, which was no target of it")
      elsif (twice = got.tally.find { |_push, count| count > 1 })
        fail!("#{who} push #{twice.first} for #{client} more than once (#{twice.last} times)")
      else
        index = got.each_index.find { |position| got[position] != expected[position] }
        fail!("#{who} push #{got[index]} before push #{expected[index]} for #{client}")
      end
    end

    # Both processes read one clock, so no receipt precedes its publication.
    def check_order
      early = @receipts.find { |receipt| receipt.at < @published.dig(receipt.push, "at").to_i }
      return unless early

      fail!("client #{early.client} received push #{early.push} " \
            "#{@published[early.push]['at'] - early.at} ns before the host published it")
    end

    def check_overlap
      @pushes.each_cons(2) do |push, following|
        last = received[push["id"]]&.max_by(&:at)
        next unless last && last.at > following["at"]

        fail!("push #{following['id']} started before push #{push['id']} had reached client #{last.client}")
      end
    end

    def check_held
      cycles = @cycles.map { |cycle| cycle.fetch_values("start", "end") }
      check_samples("client", %w[clients streams open_connections], except: cycles)
      check_samples("server", %w[clients streams], except: cycles)
    end

    def received = @received ||= @receipts.group_by(&:push)

    def cycles_in_window = @cycles.select { |cycle| @schedule.in_window?(cycle["start"]) }

    def pushes_in_window = @pushes.select { |push| push["slot"] && @schedule.in_window?(push["slot"]) }

    def counts
      dials = @streams.flat_map { |stream| stream["dialed"] }
      { "accepted" => dials.size, "opened_in_window" => dials.count { |at| @schedule.in_window?(at) },
        "streams" => @streams.size, "cycles" => @cycles.size, "pushes" => @pushes.size,
        "deliveries" => @deliveries.size, "receipts" => @receipts.size }
    end

    def figures
      figures = {}
      if reconnect?
        figures["reconnect"] = stats(cycles_in_window.map { |cycle| cycle["connected"] - cycle["start"] })
      elsif @workload != "idle"
        latencies = pushes_in_window.map do |push|
          received.fetch(push["id"], []).map { |receipt| receipt.at - push["at"] }
        end
        figures["completion"] = stats(latencies.filter_map(&:max)) if @workload == "broadcast"
        figures["latency"] = histogram(latencies.flatten.reject(&:negative?))
        figures["lateness"] = stats(pushes_in_window.map { |push| push["at"] - push["slot"] })
      end
      figures
    end
  end
end

require_relative "fleet_streams_reconcile"
