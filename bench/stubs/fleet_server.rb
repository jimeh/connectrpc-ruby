# frozen_string_literal: true

# A stub fleet peer for spec/bench_fleet_spec.rb: what bench/peer's fleet
# mode does, over bench/stubs/server.rb's request format. It listens on one
# port per healthy server, binds each faulty one, and writes the same origins
# file, ledger and connection records.
#
# Plants (config "stub_plant"): wrong_server records one call under another
# server's index, faulty_answers and faulty_refuses replace the faulty
# servers with ones that answer or refuse, healthy_fails answers one call
# with an error, unknown_connection records the first server's calls without
# their connection, as a failed lookup does, foreign_connection records them
# on the second server's, drop_connection closes one connection before the
# first sample, end_stream ends the first held stream there, and keep_stream
# never ends it.
require "json"
require "socket"
require_relative "../lib/control"
require_relative "../lib/fleet"
require_relative "../lib/meter"
require_relative "../lib/pattern"

module Bench
  module Stubs
    class FleetServer
      Conn = Struct.new(:id, :server, :accepted, :closed, :calls, :read_in_window, :socket)

      def initialize(control: Control.attach)
        @control = control
        @lock = Mutex.new
        @entries = []
        @conns = []
        @accepting = []
        @held = []
      end

      def run
        @control.each_command do |command|
          case command.fetch("cmd")
          when "prepare" then prepare(command.fetch("config"))
          when "schedule" then schedule(Schedule.from(command))
          when "finish" then return finish
          end
        end
      end

      private

      def prepare(config)
        @config = config
        @plant = config["stub_plant"]
        @pattern = Pattern.new(64)
        faulty = @plant == "faulty_answers" ? [] : config.fetch("faulty")
        origins = Array.new(config.fetch("servers")) do |index|
          port = faulty.include?(index) ? faulty_port : healthy_port(index)
          "stub://127.0.0.1:#{port}"
        end
        File.write(config.fetch("origins_path"), JSON.generate(origins))
        @control.emit("event" => "prepared", "environment" => { "stub" => "fleet server" })
      end

      def healthy_port(index)
        listener = TCPServer.new("127.0.0.1", 0)
        @accepting << listener
        Thread.new { accept_loop(listener, index) }
        listener.addr[1]
      end

      # Bound without listening, or with a full accept queue.
      def faulty_port
        socket = Socket.new(:INET, :STREAM)
        socket.bind(Addrinfo.tcp("127.0.0.1", 0))
        address = socket.local_address
        @held << socket
        return address.ip_port if @config["fault"] == "refused" || @plant == "faulty_refuses"

        socket.listen(0)
        @held << address.connect
        address.ip_port
      end

      def accept_loop(listener, index)
        loop do
          socket = listener.accept
          conn = @lock.synchronize do
            Conn.new(@conns.size + 1, index, Bench.now, 0, 0, false, socket).tap { |c| @conns << c }
          end
          Thread.new { serve(conn) }
        end
      rescue IOError, SystemCallError
        nil
      end

      def serve(conn)
        while (line = conn.socket.gets)
          conn.read_in_window = true if @schedule&.in_window?(Bench.now)
          next if line == "ping\n"

          command, *held = line.split
          next cancel(conn, Integer(held.first)) if command == "cancel"

          id, size = (command == "hold" ? held : line.split).map { |value| Integer(value) }
          payload = conn.socket.read(size)
          failed = @plant == "healthy_fails" && planted?(conn)
          record(conn, id, failed, held: command == "hold")
          conn.socket.write(failed ? "500 identity - 0\n" : "200 identity 0 1\n#{size}\n#{payload}")
        end
      rescue IOError, SystemCallError
        nil
      ensure
        @lock.synchronize { conn.closed = Bench.now }
        conn.socket.close unless conn.socket.closed?
      end

      # True for the window's first call to the first server.
      def planted?(conn)
        return false if @planted || !conn.server.zero? || !@schedule&.in_window?(Bench.now)

        @planted = true
      end

      # A held stream is unfinished until its client cancels it.
      def record(conn, id, failed, held: false)
        server = @plant == "wrong_server" && planted?(conn) ? conn.server + 1 : conn.server
        @lock.synchronize do
          conn.calls += 1
          outcome = failed ? 2 : 1
          outcome = 6 if held
          @entries << [id, conn.id, Bench.now, held ? 0 : Bench.now, server, 2, outcome, 0, 0]
        end
      end

      def cancel(conn, id)
        end_stream(@entries.find { |entry| entry[0] == id }) unless @plant == "keep_stream" && id == 1
        conn.socket.write("cancelled\n")
      end

      def end_stream(entry)
        @lock.synchronize { entry[3, 4] = [Bench.now, entry[4], entry[5], 3] if entry[6] == 6 }
      end

      def schedule(schedule)
        @schedule = schedule
        @meter = Meter.new(schedule, gauges: lambda {
          { "open_connections" => open_count, "open_files" => 0, "open_streams" => held_count }
        })
        drop_connection if @plant == "drop_connection"
        end_stream(@entries.first) if @plant == "end_stream"
        @control.emit("event" => "scheduled", "quiescent_rss_kb" => @meter.quiescent)
      end

      def open_count = @lock.synchronize { @conns.count { |conn| conn.closed.zero? } }

      def held_count = @lock.synchronize { @entries.count { |entry| entry[6] == 6 } }

      def drop_connection
        dropped = @conns.find { |conn| conn.server == 2 }
        dropped.socket.shutdown
        @lock.synchronize { dropped.closed = Bench.now }
      end

      # Moves the first server's calls to the given connection, or to none.
      def attribute_to(owner)
        @conns.each { |conn| conn.calls = 0 if conn.server.zero? }
        @entries.each do |entry|
          next unless entry[4].zero?

          entry[1] = owner ? owner.id : 0
          owner.calls += 1 if owner
        end
      end

      def finish
        @accepting.each(&:close)
        attribute_to(nil) if @plant == "unknown_connection"
        attribute_to(@conns.find { |conn| conn.server == 1 }) if @plant == "foreign_connection"
        connections = @conns.map do |conn|
          conn.to_h.except(:socket).transform_keys(&:to_s).merge("remote_port" => 0)
        end
        File.binwrite(@config.fetch("ledger_path"),
                      @entries.each_with_object(+"".b) { |entry, buffer| Fleet.pack_entry(buffer, *entry) })
        File.write(@config.fetch("connections_path"), JSON.generate(connections))
        @control.emit("event" => "record", "requests" => @entries.size, **@meter.record(@entries.size))
      end
    end
  end
end

Bench::Stubs::FleetServer.new.run
