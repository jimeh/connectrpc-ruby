# frozen_string_literal: true

# A stdlib stub server for spec/bench_harness_spec.rb: the control protocol,
# a TCP line protocol, a request ledger and connection records in the Go
# peer's formats, and planted faults. A request is "<call id> <size>\n" and
# the payload; a response is "<status> <encoding> <trailer> <count>\n" and
# then each message as "<bytesize>\n" and its bytes.
require "socket"
require_relative "../lib/control"
require_relative "../lib/ledger"
require_relative "../lib/meter"
require_relative "../lib/pattern"
require_relative "../lib/procfs"
require_relative "fault"

module Bench
  module Stubs
    class Server
      Conn = Struct.new(:id, :accepted, :closed, :remote_port, :calls)

      def initialize(control: FaultyControl.new(Control.attach))
        @control = control
        @lock = Mutex.new
        @entries = +"".b
        @conns = []
        @inflight = 0
        @done = []
        @served = ConditionVariable.new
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
        @plant = config["plant"]
        @http = Integer(config.fetch("http", 2))
        @messages = Integer(config.fetch("messages", 1))
        @listener = TCPServer.new("127.0.0.1", 0)
        @accept = Thread.new { accept_loop }
        @control.emit("event" => "prepared", "origin" => "stub://127.0.0.1:#{@listener.addr[1]}",
                      "environment" => { "stub" => "server" }, "max_streams" => 0)
      end

      def schedule(schedule)
        @schedule = schedule
        if (offset = @config["pause_at_s"])
          @pause_start = schedule.window_start + (Float(offset) * 1e9).round
          @pause_end = @pause_start + (Float(@config.fetch("pause_s")) * 1e9).round
        end
        hold_cpu_read(Integer(@config["hold_cpu_read"])) if @config["hold_cpu_read"]
        @meter = Meter.new(schedule, gauges: -> { { "inflight" => @inflight, "open_connections" => open_count } },
                                     counters: -> { { "counter" => @done.size } })
        @control.emit("event" => "scheduled", "quiescent_rss_kb" => @meter.quiescent)
      end

      def open_count = @lock.synchronize { @conns.count { |conn| conn.closed.zero? } }

      def accept_loop
        loop do
          socket = @listener.accept
          conn = @lock.synchronize do
            Conn.new(@conns.size + 1, Bench.now, 0, socket.remote_address.ip_port, 0).tap { |c| @conns << c }
          end
          Thread.new { serve(socket, conn) }
        end
      rescue IOError, SystemCallError
        nil
      end

      def serve(socket, conn)
        while (line = socket.gets)
          id, size = line.split.map { |value| Integer(value) }
          payload = socket.read(size)
          received = Bench.now
          @lock.synchronize { @inflight += 1 }
          respond(socket, id, payload)
          @lock.synchronize do
            @inflight -= 1
            conn.calls += 1
            record(id, conn, received) unless @plant == "drop_ledger"
            @done << Bench.now
            @served.broadcast
          end
        end
      rescue IOError, SystemCallError
        nil
      ensure
        @lock.synchronize { conn.closed = Bench.now }
        socket.close unless socket.closed?
      end

      def record(id, conn, received)
        encoding = @plant == "gzip" ? 1 : 0
        Ledger.pack_entry(@entries, id, conn.id, received, Bench.now, @http, 1, 0, encoding)
      end

      def respond(socket, id, payload)
        hold
        sleep(Float(@config["delay_ms"]) / 1000) if @config["delay_ms"]
        status = @plant == "status" ? 500 : 200
        encoding = @plant == "gzip" ? "gzip" : "identity"
        trailer = @plant == "no_trailer" ? "-" : "0"
        pattern = Pattern.new(payload.bytesize)
        messages = Array.new(@messages) { |index| pattern.fill(pattern.buffer, id, index) }
        messages[0] = payload.dup if @messages == 1
        messages.pop if @plant == "short_stream"
        messages[0].setbyte(messages[0].bytesize - 1, messages[0].getbyte(-1) ^ 0xff) if @plant == "corrupt"
        body = messages.map { |message| "#{message.bytesize}\n#{message}" }.join
        socket.write("#{status} #{encoding} #{trailer} #{messages.size}\n#{body}")
      end

      # Holds every response that would be sent during the pause interval
      # until the interval ends.
      def hold
        return unless @pause_start

        now = Bench.now
        Bench.sleep_until(@pause_end) if now >= @pause_start && now < @pause_end
      end

      # Plants a slow resource read: the meter's first /proc/self/stat read
      # in the window waits until `requests` more requests have been served,
      # so any read after it runs later than the window's start.
      def hold_cpu_read(requests)
        server = self
        held = false
        Procfs.singleton_class.prepend(Module.new do
          define_method(:cpu_times) do
            unless held || Bench.now < server.window_start
              held = true
              server.wait_for_requests(requests)
            end
            super()
          end
        end)
      end

      public

      def window_start = @schedule.window_start

      # Waits until `count` more requests completed, for at most 5 s.
      def wait_for_requests(count)
        deadline = Bench.now + 5_000_000_000
        @lock.synchronize do
          target = @done.size + count
          @served.wait(@lock, (deadline - Bench.now) / 1e9) while @done.size < target && Bench.now < deadline
        end
      end

      private

      def finish
        @listener.close
        File.binwrite(@config.fetch("ledger_path"), @entries)
        connections = @lock.synchronize do
          (@plant == "no_conn_record" ? [] : @conns).map do |conn|
            { "id" => conn.id, "accepted" => conn.accepted, "closed" => conn.closed,
              "remote_port" => conn.remote_port, "calls" => conn.calls }
          end
        end
        record = { "event" => "record", "requests" => @entries.bytesize / Ledger::ENTRY_SIZE,
                   "connections" => connections }
        if @meter
          calls = completed_between(*@meter.interval)
          record.merge!(@meter.record(calls, resources: false))
          record["counter"] = { "delta" => @meter.counter_delta("counter"), "calls" => calls }
        end
        @control.emit(record)
      end

      # Requests served inside the meter's resource interval; the counter
      # rises once per served request, so its delta must equal this.
      def completed_between(from, to) = @done.count { |at| at >= from && at < to }
    end
  end
end

Bench::Stubs::Server.new.run
