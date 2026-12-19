# frozen_string_literal: true

require_relative "fleet_reconcile"

module Bench
  # One Ruby client's server streams, held to a few servers: each stream was
  # opened once on the server it belongs to, got its one message, and then
  # stayed open and silent until the client cancelled it after the window.
  class FleetStreamsReconcile < FleetReconcile
    def self.read(work)
      { streams: json(:client, work, Fleet::STREAMS_FILE), **FleetDirectReconcile.read_server(work) }
    end

    def initialize(parameters, schedule, sides, streams:, entries:, connections:)
      super(parameters, schedule, sides)
      @streams = streams
      @entries = entries
      @connections = connections
      @expected = (0...parameters.fetch("streams")).to_a
    end

    private

    def subject = "server"
    def stream_of(entry) = entry.call_id - 1

    def check
      check_members("the client opened", @streams.map { |stream| stream.fetch("stream") })
      @streams.each { |stream| check_stream(stream) }
      check_members("the servers handled", @entries.map { |entry| stream_of(entry) })
      @entries.each { |entry| check_entry(entry) }
      check_connections
      check_samples("client", { "streams" => @expected.size })
      check_samples("server", { "open_streams" => @expected.size, "open_connections" => @servers })
      check_untouched(@connections)
    end

    def check_members(who, streams)
      counts = streams.tally
      (@expected - counts.keys).each { |stream| fail!("#{who} no stream #{stream}") }
      (counts.keys - @expected).each { |stream| fail!("#{who} stream #{stream}, which is not in the fleet") }
      counts.each { |stream, count| fail!("#{who} stream #{stream} #{count} times") if count > 1 }
    end

    # The client's own view: one verified message, then nothing until its
    # cancellation ended the stream.
    def check_stream(stream)
      name = "stream #{stream.fetch('stream')}"
      outcome = [stream["outcome"] || "still open", stream["detail"]].compact.join(": ")
      if stream["invalid"]
        fail!("#{name} had a bad message: #{stream['invalid']}")
      elsif stream["messages"] != 1
        fail!("#{name} received #{stream['messages']} messages, expected 1 (#{outcome})")
      elsif stream["ended"].zero?
        fail!("#{name} did not end after the client cancelled it")
      else
        check_ending(name, stream["ended"], outcome, cancelled: stream["outcome"] == "canceled")
      end
    end

    def check_entry(entry)
      name = "stream #{stream_of(entry)}"
      server = Fleet.stream_server(stream_of(entry), @parameters)
      if entry.server != server
        fail!("server #{entry.server} handled #{name}, which belongs to server #{server}")
      elsif entry.outcome == :unfinished
        fail!("server side: #{name} was still open on server #{server} after the client cancelled it")
      elsif entry.http != 2
        fail!("#{name} was opened over HTTP/#{entry.http}, the scenario declares HTTP/2")
      elsif [entry.request_encoding, entry.encoding] != %w[identity identity]
        fail!("#{name} saw #{entry.request_encoding} and sent #{entry.encoding}, the scenario expects identity")
      else
        check_ending("server side: #{name} on server #{server}", entry.done, entry.outcome,
                     cancelled: entry.outcome == :canceled)
      end
    end

    def check_ending(name, at, outcome, cancelled:)
      early = @schedule.window_end - at
      if early.positive?
        fail!("#{name} ended #{(early / 1e9).round(1)} s before the window did (#{outcome})")
      elsif !cancelled
        fail!("#{name} ended as #{outcome}, expected the client's cancellation")
      end
    end

    # One connection per server, with no more streams than the server allows.
    def check_connections
      accepted = @connections.group_by(&:server)
      (0...@servers).each do |server|
        count = accepted.fetch(server, []).size
        fail!("server #{server} accepted #{count} connection(s), expected 1") if count != 1
      end
      limit = @parameters.fetch("streams_per_connection")
      @connections.each do |connection|
        next if connection.calls <= limit

        fail!("server #{connection.server} got #{connection.calls} streams on one connection, over its limit of " \
              "#{limit}")
      end
      known = @connections.to_h { |connection| [connection.id, connection.server] }
      stray = @entries.find { |entry| known[entry.conn_id] != entry.server }
      fail!("server side: stream #{stream_of(stray)} names no connection of server #{stray.server}") if stray
    end

    def counts
      { "accepted" => @connections.size,
        "opened_in_window" => @connections.count { |connection| @schedule.in_window?(connection.accepted) },
        "streams" => @streams.size, "ledger_entries" => @entries.size }
    end

    def figures = {}
  end
end
