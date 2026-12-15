# frozen_string_literal: true

# A stub subscriber for spec/bench_fleet_spec.rb: what bench/peer's
# subscribe mode does, over bench/stubs/fleet_host.rb's protocol. Each client
# holds one stream on its own connection, and the same side files carry what
# it saw.
#
# Plants (config "stub_plant"): missing_stream and extra_stream open one
# stream too few or too many, double_stream opens the second client's as the
# first's, lose leaves one receipt out, drop_stream closes one connection in
# the window, and shared_dial reports a second dial for one stream. The rest
# falsify what it writes: foreign_generation repeats the first client's
# receipts under a generation that does not exist, no_hello leaves out one
# stream's hello, early_connected and late_connected move when each cycle's
# last client connected, overlap starts the last cycle before the previous
# one ended, early_dial dials one stream before its cycle started, late_dial
# dials one after its hello, late_hello moves one hello past the confirming
# broadcast, late_receipt receives that broadcast after its cycle, and
# early_end ends one stream that a reconnect dropped.
require "json"
require "socket"
require_relative "../lib/control"
require_relative "../lib/fleet"
require_relative "../lib/meter"
require_relative "../lib/pattern"

module Bench
  module Stubs
    class FleetSubscriber
      Stream = Struct.new(:client, :generation, :dialed, :hello, :ended, :read_in_window, :socket, :reader, :closed)

      CONFIRM_TIMEOUT_S = 2

      def initialize(control: Control.attach)
        @control = control
        @lock = Mutex.new
        @progress = ConditionVariable.new
        @streams = []
        @receipts = []
        @cycles = []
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
        @servers = config.fetch("servers")
        @pattern = Pattern.new(config.fetch("payload"))
        @quiescent = Procfs.status_kb("VmRSS")
        connect(1)
        @control.emit("event" => "prepared", "environment" => { "stub" => "subscriber" })
      end

      def connect(generation)
        clients = (0...@servers).to_a
        clients.pop if @plant == "missing_stream"
        clients << @servers if @plant == "extra_stream"
        clients[1] = 0 if @plant == "double_stream"
        opened = clients.map { |client| open_stream(client, generation) }
        reached? { opened.all?(&:hello) }
      end

      def request(client, generation, command = "-")
        host, port = @config.fetch("origin").delete_prefix("stub://").split(":")
        socket = TCPSocket.new(host, Integer(port))
        id = Fleet.call_id(generation, client)
        socket.write("#{id} #{@pattern.size} #{command}\n#{@pattern.fill(@pattern.buffer, id)}")
        socket
      end

      def open_stream(client, generation)
        stream = Stream.new(client, generation, [Bench.now], nil, false, false, request(client, generation), nil, false)
        stream.dialed << Bench.now if @plant == "shared_dial" && client.zero?
        @lock.synchronize { @streams << stream }
        stream.reader = Thread.new { read(stream) }
        stream
      end

      def read(stream)
        while (line = stream.socket.gets)
          now = Bench.now
          stream.read_in_window = true if @schedule&.in_window?(now)
          next if line == "ping\n"
          return finished(stream) if line == "0\n"

          id, = stream.socket.read(Integer(line)).unpack(Pattern::HEADER_FORMAT)
          received(stream, id, now)
        end
      rescue IOError, SystemCallError
        nil
      ensure
        @lock.synchronize { stream.closed = true }
      end

      def finished(stream) = @lock.synchronize { stream.ended = true }

      def received(stream, id, now)
        @lock.synchronize do
          if id.zero? then stream.hello = now
          elsif @plant == "lose" && !@lost && @schedule.in_window?(now) then @lost = true
          else @receipts << [id, now, stream.client, stream.generation]
          end
          @progress.broadcast
        end
      end

      def reached?(timeout = CONFIRM_TIMEOUT_S)
        deadline = Bench.now + (timeout * 1e9)
        @lock.synchronize do
          until yield
            remaining = (deadline - Bench.now) / 1e9
            return false unless remaining.positive?

            @progress.wait(@lock, remaining)
          end
        end
        true
      end

      def schedule(schedule)
        @schedule = schedule
        @meter = Meter.new(schedule, gauges: -> { gauges }, quiescent: @quiescent)
        @cycler = Thread.new { cycles } if @config["workload"] == "reconnect"
        Thread.new { drop_stream } if @plant == "drop_stream"
        @control.emit("event" => "scheduled", "quiescent_rss_kb" => @meter.quiescent)
      end

      def gauges
        open = @lock.synchronize { @streams.reject(&:closed) }
        { "clients" => open.map(&:client).uniq.size, "streams" => open.size, "open_connections" => open.size,
          "open_files" => 0, "gauged_at" => Bench.now }
      end

      def drop_stream
        Bench.sleep_until(@schedule.window_start)
        @streams[2].socket.shutdown
      end

      def cycles
        Bench.sleep_until(@schedule.warmup_start)
        generation = 1
        while Bench.now < @schedule.window_end
          generation += 1
          started = Bench.now
          @streams.each { |stream| disconnect(stream) }
          connect(generation)
          connected = @streams.select { |stream| stream.generation == generation }.map(&:hello).max
          control("confirm", generation)
          confirmed = reached? { @receipts.count { |receipt| receipt[3] == generation } >= @servers }
          @cycles << { "generation" => generation, "start" => started, "connected" => connected, "end" => Bench.now }
          break unless confirmed
        end
      end

      def disconnect(stream)
        stream.socket.shutdown
      rescue SystemCallError, IOError
        nil
      end

      def control(command, generation)
        socket = request(0, generation, command)
        raise "the stub host refused #{command}" unless socket.gets == "ok\n"
      ensure
        socket&.close
      end

      def falsify(rows)
        last = @cycles.last
        case @plant
        when "foreign_generation"
          @receipts.concat(@receipts.select { |receipt| receipt[2].zero? }.map { |receipt| [*receipt.first(3), 2] })
        when "no_hello" then rows.first[:hello] = 0
        when "early_connected" then @cycles.each { |cycle| cycle["connected"] = cycle["start"] - 1_000_000 }
        when "late_connected" then last["connected"] = last["end"]
        when "overlap" then last["start"] = @cycles[-2]["end"] - 1
        when "early_dial" then rows.last[:dialed] = [last["start"] - 1]
        when "late_dial" then rows.last[:dialed] = [rows.last[:hello] + 1]
        when "late_hello" then rows.last[:hello] = last["connected"] = last["end"]
        when "late_receipt" then @receipts.last[1] = last["end"] + 1
        when "early_end" then rows.first[:ended] = true
        end
      end

      def finish
        @cycler&.join
        control("end", @cycles.size + 1)
        @streams.each { |stream| stream.reader.join }
        rows = @streams.map do |stream|
          stream.to_h.slice(:client, :generation, :dialed, :hello, :ended, :read_in_window)
        end
        falsify(rows)
        work = @config.fetch("work")
        File.binwrite(File.join(work, Fleet::RECEIPTS_FILE),
                      @receipts.each_with_object(+"".b) { |receipt, buffer| Fleet.pack_delivery(buffer, *receipt) })
        File.write(File.join(work, Fleet::STREAMS_FILE), JSON.generate(rows))
        File.write(File.join(work, Fleet::CYCLES_FILE), JSON.generate(@cycles))
        @control.emit("event" => "record", "receipts" => @receipts.size, **@meter.record(@receipts.size))
      end
    end
  end
end

Bench::Stubs::FleetSubscriber.new.run
