# frozen_string_literal: true

require "json"
require_relative "ledger"

module Bench
  # Reconciles a side's call records with the server's request ledger and
  # connection records (docs/plans/benchmarks.md, D3; contract R1/R2). The
  # ledger is authoritative for wire progress: an on-wire call is one the
  # server saw, a completed call it never saw fails the run, and a call
  # neither saw counts by the client's outcome.
  #
  # The scenario entry declares the evidence, never the data:
  # "port-paired" (the Go driver and references, and the self-test's stubs)
  # requires every on-wire call to report the local port that the server's
  # connection came from; "server-side" (Ruby clients, which cannot see their
  # port) relies on the ledger alone, so a swap between two overlapping
  # per-call calls is not detectable; "driver-side" (Ruby hosts, which keep
  # no ledger) builds connections from the Go driver's dials, each per-call
  # dial naming the call whose transport dialed it, and checks the host's
  # lifetime request total against the driver's on-wire calls.
  #
  # Every run that measures a window must complete at least one call inside
  # it (for_run requires this whenever the run has a schedule).
  class Reconcile
    EVIDENCE = %w[port-paired server-side driver-side].freeze
    LEDGER_FILE = "server.ledger"
    CONNECTIONS_FILE = "server.connections.json"
    DIALS_FILE = "client.dials.json"
    TOTALS_FILE = "host.totals.json"
    # Server outcomes that record a failed request check (plan D2).
    CHECK_FAILURES = %i[bad_request no_call_id].freeze

    Connection = Data.define(:id, :accepted, :closed, :remote_port, :calls)

    # A side's output that cannot be read; role is :client or :server.
    class BadRecord < StandardError
      attr_reader :role

      def initialize(role, message)
        @role = role
        super(message)
      end
    end

    attr_reader :failures

    # Reconciles one run from its work directory: every *.calls file, and
    # the server's ledger and connection records, or for driver-side
    # evidence the Go driver's dials and, with host_totals, the host's
    # lifetime totals. Unreadable output raises BadRecord naming the side
    # that wrote it.
    def self.for_run(schedule:, work:, connections_model:, rule:, http:, evidence:, host_totals: false)
      calls = read(:client) { Dir.glob(File.join(work, "*.calls")).flat_map { |path| Ledger.read_calls(path) } }
      options = { calls: calls, schedule: schedule, connections_model: connections_model, rule: rule, http: http,
                  evidence: evidence }
      if evidence == "driver-side"
        options[:dials] = read(:client) { JSON.parse(File.read(File.join(work, DIALS_FILE))) }
        options[:totals] = read(:server) { host_totals(File.join(work, TOTALS_FILE)) } if host_totals
      else
        ledger = File.join(work, LEDGER_FILE)
        connections = File.join(work, CONNECTIONS_FILE)
        options[:entries] = read(:server) { File.exist?(ledger) ? Ledger.read_entries(ledger) : [] }
        options[:connections] = read(:server) do
          File.exist?(connections) ? JSON.parse(File.read(connections)).map { |hash| connection(hash) } : []
        end
      end
      new(**options, window_required: !schedule.nil?).call
    end

    def self.read(role)
      yield
    rescue ArgumentError, KeyError, TypeError, NoMatchingPatternError, JSON::ParserError, SystemCallError => e
      raise BadRecord.new(role, "unreadable output: #{e.class}: #{e.message}")
    end

    # The host's lifetime totals, which must carry the entry hook's request
    # count for check_host_totals to mean anything.
    def self.host_totals(path)
      totals = JSON.parse(File.read(path))
      hooked = totals["hooked"] if totals.is_a?(Hash)
      return totals if hooked.is_a?(Integer) && !hooked.negative?

      raise ArgumentError, "host totals must be an object with an integer \"hooked\" of at least 0"
    end

    def self.connection(hash)
      Connection.new(Integer(hash.fetch("id")), Integer(hash.fetch("accepted")), Integer(hash.fetch("closed", 0)),
                     Integer(hash.fetch("remote_port")), Integer(hash.fetch("calls")))
    end

    # calls: Ledger::Call records. entries: Ledger::Entry records, or nil
    # with dials for driver-side evidence. connections: Connection records
    # or their hashes. connections_model: :pooled or :per_call. rule:
    # :full_reuse, :open or :exempt. http: the declared HTTP major version.
    # dials: the Go driver's dial hashes ("id", "port", "at" and, for a
    # per-call dial, "call"). totals: the host's lifetime totals ("hooked").
    # window_required: fail unless a call completed inside the window.
    def initialize(calls:, schedule:, connections_model:, rule:, http:, evidence:, entries: nil, connections: [],
                   dials: nil, encoding: "identity", totals: nil, window_required: false)
      raise ArgumentError, "unknown evidence #{evidence.inspect}" unless EVIDENCE.include?(evidence)

      @calls = calls
      @schedule = schedule
      @model = connections_model
      @rule = rule
      @http = http
      @encoding = encoding
      @evidence = evidence
      @totals = totals
      @window_required = window_required
      @failures = []
      if evidence == "driver-side"
        @connections, @entries = driver_side(dials)
      else
        @entries = entries || []
        @connections = connections.map { |conn| conn.is_a?(Connection) ? conn : self.class.connection(conn) }
      end
      @by_id = @connections.to_h { |conn| [conn.id, conn] }
    end

    def call
      check_window if @window_required
      check_dials if @dial_calls
      ledger = check_ledger
      check_totals unless @evidence == "driver-side"
      check_host_totals if @totals
      check_rule(ledger) unless @rule == :exempt
      { "evidence" => @evidence, "status" => @failures.empty? ? "passed" : "failed",
        "failures" => @failures.first(20), "failure_count" => @failures.size,
        "accepted" => @connections.size, "opened_in_window" => opened_in_window.size,
        "on_wire" => ledger.size, "calls" => @calls.size,
        "not_on_wire" => @calls.count { |call| !ledger.key?(call.id) },
        "ledger_entries" => @entries.size, "unfinished" => @entries.count { |entry| entry.outcome == :unfinished } }
    end

    private

    # The Go driver's dials become connections. A pooled call joins the dial
    # with its local port that preceded it; a per-call call joins the dial
    # its own transport made, which check_dials pairs with the call's
    # GotConn port, so two overlapping calls that swap connections fail.
    def driver_side(dials)
      dials = Array(dials).map do |dial|
        [Integer(dial.fetch("id")), Integer(dial.fetch("port")), Integer(dial.fetch("at")),
         Integer(dial.fetch("call", 0))]
      end
      @dial_calls = dials.group_by(&:last) if @model == :per_call
      by_port = dials.group_by { |_id, port, _at, _call| port }
      entries = @calls.filter_map do |call|
        next if call.port.zero?

        dial = if @dial_calls
                 own = @dial_calls.fetch(call.id, [])
                 own.first if own.size == 1
               else
                 earlier = by_port.fetch(call.port, []).select { |_id, _port, at, _call| at <= call.finish }
                 earlier.max_by { |_id, _port, at, _call| at }
               end
        next unless dial

        Ledger::Entry.new(call.id, dial[0], call.start, call.finish, @http,
                          call.outcome == :completed ? :ok : :error, "identity", "identity")
      end
      counts = entries.group_by(&:conn_id).transform_values(&:size)
      [dials.map { |id, port, at, _call| Connection.new(id, at, 0, port, counts.fetch(id, 0)) }, entries]
    end

    def fail!(message) = @failures << message

    # A run that measures a window must have recorded calls and completed
    # at least one inside the window.
    def check_window
      return fail!("no call was recorded") if @calls.empty?
      return if @calls.any? { |call| call.outcome == :completed && @schedule.in_window?(call.finish) }

      fail!("no call completed inside the measurement window")
    end

    # Per-call driver-side evidence: each dial names the call whose
    # transport made it, each call dialed exactly one connection, and an
    # on-wire call's GotConn port is its own dial's port.
    def check_dials
      known = @calls.to_h { |call| [call.id, call] }
      @dial_calls.each do |call_id, dials|
        if call_id.zero?
          dials.each { |dial| fail!("client side: per-call dial #{dial[0]} names no call") }
        elsif !known.key?(call_id)
          fail!("client side: dial #{dials.first[0]} names call #{call_id}, which the driver never recorded")
        elsif dials.size > 1
          fail!("client side: call #{call_id} dialed #{dials.size} connections; a per-call call dials one")
        end
      end
      @calls.each do |call|
        own = @dial_calls.fetch(call.id, [])
        next unless own.size == 1

        port = own.first[1]
        if call.port.zero?
          fail!("client side: dial #{own.first[0]} for call #{call.id} carried no call")
        elsif call.port != port
          fail!("client side: call #{call.id} used local port #{call.port}, but its own dial came from port #{port}")
        end
      end
    end

    # The host's entry hook saw exactly the calls the Go driver put on the
    # wire (those with a connection, by their GotConn port); a mismatch
    # names the side that is short.
    def check_host_totals
      hooked = @totals.fetch("hooked")
      on_wire = @calls.count { |call| call.port.positive? }
      return if hooked == on_wire

      side = hooked < on_wire ? "server side" : "client side"
      fail!("#{side}: the host's entry hook saw #{hooked} request(s), the Go driver put #{on_wire} call(s) on " \
            "the wire")
    end

    # Every entry is checked, not only one per call id. No phase 1 variant
    # resends a request the server received (hyper's GOAWAY retries cover
    # only requests the server never processed), so a call id the ledger
    # holds twice is unexplained and fails; so does a call id with more than
    # one client record. Returns the known calls' entries.
    def check_ledger
      @calls.group_by(&:id).each do |id, records|
        fail!("client side: call #{id} has #{records.size} call records") if records.size > 1
      end
      by_id = @entries.group_by(&:call_id)
      unnamed = by_id.delete(0)
      fail!("the server received #{unnamed.size} request(s) without a call id") if unnamed
      known = @calls.to_h { |call| [call.id, call] }
      by_id.each do |id, entries|
        fail!("the server saw call #{id}, which the client never recorded") unless known.key?(id)
        fail!("the server recorded call #{id} #{entries.size} times; no variant resends a received request") if
          entries.size > 1
      end
      @calls.each { |call| check_call(call, by_id[call.id]) }
      by_id.slice(*known.keys).transform_values(&:first)
    end

    def check_call(call, entries)
      if entries.nil?
        return unless call.outcome == :completed

        return fail!("call #{call.id} completed but the server ledger has no entry for it") unless
          @evidence == "driver-side"

        return fail!("call #{call.id} completed but no driver dial matches its local port")
      end
      entries.each { |entry| check_entry(call, entry) }
    end

    # A call that expired in the queue was never dispatched, so a server
    # entry for it contradicts the client's record. A failed server check
    # fails the run whatever the client's outcome.
    def check_entry(call, entry)
      if call.outcome == :expired_in_queue
        fail!("client side: call #{call.id} expired in the queue before dispatch, but the server received it")
      end
      if CHECK_FAILURES.include?(entry.outcome)
        fail!("server side: call #{call.id} failed the server's request check (#{entry.outcome})")
      elsif call.outcome == :completed && entry.outcome != :ok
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
      if entry.encoding != @encoding
        fail!("server side: call #{call.id} got a #{entry.encoding} response, scenario expects #{@encoding}")
      end
      check_port(call, conn) if @evidence == "port-paired"
    end

    # Port-paired evidence: the side's local port for each on-wire call
    # names the connection it used, and must be the server's remote port.
    def check_port(call, conn)
      if call.port.zero?
        fail!("call #{call.id} reached the server but reported no local port (port-paired evidence)")
      elsif conn.remote_port != call.port
        fail!("call #{call.id} reported local port #{call.port}, the server's connection #{conn.id} " \
              "came from port #{conn.remote_port}")
      end
    end

    # Each connection's request total, counted by the server, matches the
    # ledger entries that name it.
    def check_totals
      named = @entries.group_by(&:conn_id).transform_values(&:size)
      @connections.each do |conn|
        count = named.fetch(conn.id, 0)
        next if conn.calls == count

        fail!("server side: connection #{conn.id} counted #{conn.calls} request(s), the ledger names it #{count} times")
      end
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
    end

    # A pooled entry's window calls all use connections that carried a
    # completed warm-up call before the window, and the window opens none.
    def full_reuse(ledger)
      opened = opened_in_window
      fail!("#{opened.size} connection(s) opened during the window of a full-reuse cell") unless opened.empty?
      ready = ready_connections(ledger)
      @calls.each do |call|
        next unless call.outcome == :completed && @schedule.in_window?(call.finish)

        conn = ledger[call.id] && @by_id[ledger[call.id].conn_id]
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
  end
end
