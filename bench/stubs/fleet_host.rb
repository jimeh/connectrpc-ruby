# frozen_string_literal: true

# A stub held-stream host for spec/bench_fleet_spec.rb: the real
# FleetHostSide (bench/lib/fleet_host_side.rb) over TCP. A request is
# "<call id> <size> <control or ->\n" and the payload. A stream answers with
# "<size>\n" and each message, then "0\n"; a control answers "ok\n".
#
# Plants (config "stub_plant"): skip_slot publishes nothing in one window
# slot, stall starts one 250 ms late, reorder swaps two messages of the first
# client, stray sends a push to a client it does not target,
# trailing_duplicate repeats the last push after it, early records one push
# later than it was made, no_confirm skips the confirming broadcasts,
# untimed_confirm records them without their time, slow holds the first
# client's messages for 150 ms, no_traffic ignores the keepalive,
# and foreign_generation records the first client's messages again under a
# generation that does not exist.
require "socket"
require_relative "../../lib/connectrpc"
require_relative "../lib/fleet_host_side"

module Bench
  module Stubs
    class FleetHost
      # What a handler sees of its call: a block to run once the client's
      # connection ends.
      class Context
        Registration = Data.define(:thread) do
          def unregister = thread.kill
        end

        def initialize(socket) = @socket = socket

        def on_cancel
          Registration.new(Thread.new do
            @socket.read
            yield
          rescue IOError, SystemCallError
            yield
          end)
        end
      end

      def load(config)
        @config = config
        { "stub" => "fleet host" }
      end

      def start(_config, side)
        @side = side
        @listener = TCPServer.new("127.0.0.1", 0)
        Thread.new { accept_loop }
        "stub://127.0.0.1:#{@listener.addr[1]}"
      end

      def spawn(&) = Thread.new(&)
      def message(payload) = payload
      def stop = @listener.close

      private

      def accept_loop
        loop do
          socket = @listener.accept
          Thread.new { serve(socket) }
        end
      rescue IOError, SystemCallError
        nil
      end

      def serve(socket)
        id, size, command = socket.gets.split
        payload = socket.read(Integer(size))
        @side.hooked({ "bench-call" => [id] })
        if command == "-"
          pinger = ping(socket)
          @side.stream(id, size, payload, Context.new(socket)) { |message| write(socket, id, message) }
          pinger&.kill
          socket.write("0\n")
        else
          @side.control(command, id, size, payload)
          socket.write("ok\n")
        end
      rescue IOError, SystemCallError
        nil
      ensure
        socket.close
      end

      def write(socket, id, message)
        sleep(0.15) if @config["stub_plant"] == "slow" && Fleet.server_of(Integer(id)).zero?
        socket.write("#{message.bytesize}\n#{message}")
      end

      def ping(socket)
        return unless @config["keepalive_s"] && @config["stub_plant"] != "no_traffic"

        Thread.new do
          loop do
            sleep(0.05)
            socket.write("ping\n")
          end
        rescue IOError, SystemCallError
          nil
        end
      end
    end

    class FleetHostSide < Bench::FleetHostSide
      private

      def publish_slots
        super
        return unless plant?("trailing_duplicate")

        last = @pushes.last["id"]
        deliver(@hub.all(1).first, last, message(last))
      end

      def publish(id, slot, targets, **facts)
        if stub_due?("skip_slot") then return
        elsif stub_due?("stall") then sleep(0.25)
        elsif stub_due?("stray") then targets += [@hub.all(1).find { |entry| entry != targets.first }]
        elsif stub_due?("early") then @early = id
        elsif stub_due?("reorder") then @reorder = id
        end

        super
        @pushes.last["at"] += 1_000_000_000 if @early == id
      end

      # Holds the first client's message of one push until after the next.
      def deliver(registration, id, shared)
        Fleet.pack_delivery(@deliveries, id, 0, 0, 2) if plant?("foreign_generation") && registration.client.zero?
        return super unless @reorder && registration.client.zero?
        return @held_back = [registration, id, shared] if id == @reorder

        super
        super(*@held_back) if @held_back
        @held_back = @reorder = nil
      end

      def confirm(generation)
        return if plant?("no_confirm")

        super
        @pushes.last.delete("at") if plant?("untimed_confirm")
      end

      def plant?(name) = @config["stub_plant"] == name

      # True once, at the first push of the window.
      def stub_due?(name)
        return false if !plant?(name) || @stubbed || Bench.now < @schedule.window_start

        @stubbed = true
      end
    end
  end
end

Bench::Stubs::FleetHostSide.new(Bench::Stubs::FleetHost.new).run
