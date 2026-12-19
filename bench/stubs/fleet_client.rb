# frozen_string_literal: true

# A stub direct fleet client for spec/bench_fleet_spec.rb: the real
# FleetClientSide (bench/lib/fleet_client_side.rb) over TCP sockets to
# bench/stubs/fleet_server.rb, in the connection states of the real client.
# It loads the dependency-free core library for its errors.
#
# Plants (config "stub_plant"): skip_priming leaves the first server out of
# the priming calls, redial replaces its connection at the window's first
# call to it, and reuse keeps its connection from one cold transport to the
# next.
#
# With the argument `reactor` it is the real FleetReactorSide instead
# (bench/lib/fleet_reactor_side.rb), for idle connections and held streams. Its
# stub plants: extra_stream opens one stream too many, repeat_stream the first
# one twice, crowd the fourth on the first server, early_end ends the first one
# at once, keep_stream never reports its end, and chatter writes in the window.
require "socket"
require_relative "../../lib/connectrpc"
require_relative "../lib/fleet_reactor_side"

module Bench
  module Stubs
    class FleetClient
      # One socket per server, or per call in the per-call state.
      class Connections
        attr_reader :sockets

        def initialize(origins, per_call:, keepalive:)
          @origins = origins
          @per_call = per_call
          @locks = origins.map { Mutex.new }
          @sockets = {}
          @held = []
          @pinger = Thread.new { ping } if keepalive
        end

        def call(server, id, buffer, timeout)
          @locks[server].synchronize do
            socket = @sockets.delete(server) || dial(server, timeout)
            socket.write("#{id} #{buffer.bytesize}\n#{buffer}")
            payload = read_payload(socket)
            @per_call ? socket.close : @sockets[server] = socket
            payload
          end
        end

        def hold(server, id, buffer, stream)
          socket = @sockets[server] ||= dial(server, 5)
          socket.write("hold #{id} #{buffer.bytesize}\n#{buffer}")
          stream.message(read_payload(socket))
          @held << [socket, id, stream]
        end

        def cancel
          @held.each do |socket, id, stream|
            socket.write("cancel #{id}\n")
            socket.gets
            stream.ended("canceled")
          end
        end

        def drop(server) = @locks[server].synchronize { @sockets.delete(server)&.close }

        def close
          @pinger&.kill
          @sockets.each_value(&:close)
        end

        def dial(server, timeout)
          host, port = @origins[server].delete_prefix("stub://").split(":")
          Socket.tcp(host, Integer(port), connect_timeout: timeout)
        end

        private

        def read_payload(socket)
          status, = socket.gets&.split
          raise ConnectRPC::Error.new(:internal, "stub status #{status.inspect}") unless status == "200"

          socket.read(Integer(socket.gets))
        end

        def ping
          loop do
            sleep(0.05)
            @sockets.each_value { |socket| socket.write("ping\n") }
          end
        end
      end

      def load(config)
        @config = config
        { "stub" => "fleet client" }
      end

      def open(origins)
        connections = Connections.new(origins, per_call: @config["state"] == "per-call",
                                               keepalive: @config["keepalive_s"] || chatter?)
        connections.sockets.merge!(@kept) if @kept
        connections
      end

      def chatter? = @config["stub_plant"] == "chatter"

      # Every socket but the kept one, which the next transport gets.
      def close(connections)
        @kept = connections.sockets.slice(0)
        connections.sockets.delete(0)
        connections.close
      end

      def encodings = Check::ENCODINGS

      def classify(error)
        case error
        when Errno::ECONNREFUSED then [:refused, "stub dial refused"]
        when Errno::ETIMEDOUT, IO::TimeoutError then [:timed_out, "stub dial timed out"]
        else Check.classify(error)
        end
      end

      def connect(origin)
        host, port = origin.delete_prefix("stub://").split(":")
        TCPSocket.new(host, Integer(port))
      end
    end

    class ReactorSide < FleetReactorSide
      # A stream that ends at once, or whose end is never reported.
      class Planted < Stream
        def initialize(*, plant)
          super(*)
          @plant = plant
        end

        def message(payload)
          super
          ended("unavailable", "planted") if @plant == "early_end"
        end

        def ended(...) = @plant == "keep_stream" || !@ended.zero? ? nil : super
      end

      private

      def planted = @config["stub_plant"]

      def stream_indexes
        extra = { "extra_stream" => [super.last], "repeat_stream" => [0] }.fetch(planted, [])
        [*super, *extra]
      end

      def stream(index) = index.zero? ? Planted.new(index, @pattern, planted) : super

      def server(index)
        return 0 if planted == "crowd" && index == 3

        [super, @origins.size - 1].min
      end
    end

    class FleetSide < FleetClientSide
      private

      def broadcast(number, connections, servers)
        planted = @config["stub_plant"]
        servers = servers.drop(1) if number.zero? && planted == "skip_priming"
        if planted == "redial" && !@redialed && @schedule && Bench.now >= @schedule.window_start
          @redialed = true
          connections.drop(0)
        end
        super
      end

      def close(connections)
        return super unless @config["stub_plant"] == "reuse"

        @adapter.close(connections)
      end
    end
  end
end

side = ARGV.first == "reactor" ? Bench::Stubs::ReactorSide : Bench::Stubs::FleetSide
side.new(Bench::Stubs::FleetClient.new).run
