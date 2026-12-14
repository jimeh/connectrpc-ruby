# frozen_string_literal: true

require_relative "ledger"

module Bench
  # Reconciles a side's call records with the server's request ledger and
  # connection records (docs/plans/benchmarks.md, D3; contract R1/R2). The
  # ledger is authoritative for wire progress: an on-wire call is one the
  # server saw, a completed call it never saw fails the run, and a call
  # neither saw counts by the client's outcome.
  #
  # Evidence: "port-paired" when the side reports each call's local port (the
  # Go driver and references, stubs), also matched to the server's remote
  # port; "server-side" when it cannot (Ruby clients), in which case a swap
  # between two overlapping per-call calls is not detectable; "driver-side"
  # when the Ruby host keeps no ledger and the Go driver's own dial records
  # carry the connections (the Falcon group).
  class Reconcile
    Connection = Data.define(:id, :accepted, :closed, :remote_port, :calls)

    attr_reader :failures

    # Reconciles one run from its work directory: every *.calls file, and
    # the server's ledger and connection records, or with driver_side the
    # Go driver's dials.
    def self.for_run(result:, schedule:, work:, connections_model:, rule:, http:, driver_side: false)
      calls = Dir.glob(File.join(work, "*.calls")).flat_map { |path| Ledger.read_calls(path) }
      options = { calls: calls, schedule: schedule, connections_model: connections_model, rule: rule, http: http }
      if driver_side
        options[:dials] = result.dig("sides", "client", "dials")
      else
        ledger = File.join(work, "server.ledger")
        options[:entries] = File.exist?(ledger) ? Ledger.read_entries(ledger) : []
        options[:connections] = result.dig("sides", "server", "connections") || []
      end
      new(**options).call
    end

    # calls: Ledger::Call records. entries: Ledger::Entry records, or nil
    # with dials for driver-side evidence. connections: server connection
    # hashes. connections_model: :pooled or :per_call. rule: :full_reuse,
    # :open or :exempt. http: the declared HTTP major version.
    def initialize(calls:, schedule:, connections_model:, rule:, http:, entries: nil, connections: [], dials: nil,
                   encoding: "identity")
      @calls = calls
      @schedule = schedule
      @model = connections_model
      @rule = rule
      @http = http
      @encoding = encoding
      @failures = []
      if entries
        @entries = entries
        @connections = connections.map { |conn| connection(conn) }
        @evidence = calls.any? { |call| call.port.positive? } ? "port-paired" : "server-side"
      else
        @connections, @entries = driver_side(dials)
        @evidence = "driver-side"
      end
      @by_id = @connections.to_h { |conn| [conn.id, conn] }
    end

    def call
      ledger = check_ledger
      check_rule(ledger) unless @rule == :exempt
      { "evidence" => @evidence, "status" => @failures.empty? ? "passed" : "failed",
        "failures" => @failures.first(20), "failure_count" => @failures.size,
        "accepted" => @connections.size, "opened_in_window" => opened_in_window.size,
        "on_wire" => ledger.size, "calls" => @calls.size,
        "not_on_wire" => @calls.count { |call| !ledger.key?(call.id) } }
    end

    private

    def connection(hash)
      Connection.new(Integer(hash.fetch("id")), Integer(hash.fetch("accepted")), Integer(hash.fetch("closed", 0)),
                     Integer(hash.fetch("remote_port")), Integer(hash.fetch("calls")))
    end

    # The Go driver's dials become connections; each call joins the dial
    # with its local port that preceded it.
    def driver_side(dials)
      dials = Array(dials).map do |dial|
        [Integer(dial.fetch("id")), Integer(dial.fetch("port")), Integer(dial.fetch("at"))]
      end
      by_port = dials.group_by { |_id, port, _at| port }
      entries = @calls.filter_map do |call|
        dial = by_port.fetch(call.port, []).select { |_id, _port, at| at <= call.finish }.max_by(&:last)
        next unless dial

        Ledger::Entry.new(call.id, dial[0], call.start, call.finish, @http,
                          call.outcome == :completed ? :ok : :error, "identity", "identity")
      end
      counts = entries.group_by(&:conn_id).transform_values(&:size)
      [dials.map { |id, port, at| Connection.new(id, at, 0, port, counts.fetch(id, 0)) }, entries]
    end

    def fail!(message) = @failures << message

    def check_ledger
      ledger = {}
      @entries.each do |entry|
        if entry.call_id.zero?
          fail!("the server received a request without a call id")
        elsif ledger.key?(entry.call_id) && ledger[entry.call_id].outcome == :ok
          next
        else
          ledger[entry.call_id] = entry
        end
      end
      known = @calls.to_h { |call| [call.id, call] }
      ledger.each_key { |id| fail!("the server saw call #{id}, which the client never recorded") unless known.key?(id) }
      @calls.each { |call| check_call(call, ledger[call.id]) }
      ledger.select { |id, _| known.key?(id) }
    end

    def check_call(call, entry)
      if entry.nil?
        fail!("call #{call.id} completed but the server ledger has no entry for it") if call.outcome == :completed
        return
      end
      if call.outcome == :completed && entry.outcome != :ok
        fail!("call #{call.id} completed but the server recorded #{entry.outcome}")
      end
      conn = @by_id[entry.conn_id]
      return fail!("server side: call #{call.id} reached the server without a connection record") if conn.nil?
      return if @evidence == "driver-side"

      fail!("call #{call.id} used HTTP/#{entry.http}, the scenario declares HTTP/#{@http}") if entry.http != @http
      if entry.request_encoding != @encoding
        fail!("client side: call #{call.id} sent a #{entry.request_encoding} request body, " \
              "scenario expects #{@encoding}")
      end
      return if entry.encoding == @encoding

      fail!("server side: call #{call.id} got a #{entry.encoding} response, scenario expects #{@encoding}")
    end

    def opened_in_window
      return [] unless @schedule

      @connections.select { |conn| @schedule.in_window?(conn.accepted) }
    end

    def check_rule(ledger)
      if @model == :per_call
        per_call(ledger)
      elsif @rule == :full_reuse
        full_reuse(ledger)
      end
      check_ports(ledger) if @evidence == "port-paired"
    end

    # A pooled entry's window calls all use connections that carried a
    # completed warm-up call before the window, and the window opens none.
    def full_reuse(ledger)
      opened = opened_in_window
      fail!("#{opened.size} connection(s) opened during the window of a full-reuse cell") unless opened.empty?
      ready = ready_connections(ledger)
      @calls.each do |call|
        next unless call.outcome == :completed && @schedule.in_window?(call.finish)

        entry = ledger[call.id]
        next unless entry

        conn = @by_id[entry.conn_id]
        next unless conn

        unless conn.accepted < @schedule.window_start && ready[conn.id]
          fail!("window call #{call.id} used connection #{conn.id}, which carried no completed warm-up call")
        end
      end
    end

    # Connections that carried a completed warm-up call.
    def ready_connections(ledger)
      @calls.each_with_object(Hash.new(false)) do |call, ready|
        entry = ledger[call.id]
        ready[entry.conn_id] = true if entry && call.outcome == :completed && call.finish < @schedule.window_start
      end
    end

    # Each on-wire call's connection carried exactly that call and was
    # accepted after the call started and before it ended. Inside the call's
    # own interval also places the accept in the call's phase: a call that
    # straddles a boundary may dial on either side of it, while a connection
    # opened in an earlier phase was accepted before the call started.
    def per_call(ledger)
      @calls.each do |call|
        entry = ledger[call.id]
        conn = entry && @by_id[entry.conn_id]
        next unless conn

        if conn.calls != 1
          fail!("per-call connection #{conn.id} carried #{conn.calls} calls (call #{call.id})")
        elsif conn.accepted < call.start || conn.accepted > call.finish
          fail!("call #{call.id} used connection #{conn.id}, accepted outside the call")
        end
      end
    end

    # The side's local port for each call names the connection it opened or
    # used; the server's remote port for the call's connection must match.
    def check_ports(ledger)
      @calls.each do |call|
        entry = ledger[call.id]
        conn = entry && @by_id[entry.conn_id]
        next unless conn && call.port.positive?
        next if conn.remote_port == call.port

        fail!("call #{call.id} reported local port #{call.port}, the server's connection #{conn.id} " \
              "came from port #{conn.remote_port}")
      end
    end
  end
end
