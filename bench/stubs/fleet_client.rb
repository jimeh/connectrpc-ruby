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
require "socket"
require_relative "../../lib/connectrpc"
require_relative "../lib/fleet_client_side"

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
          @pinger = Thread.new { ping } if keepalive
        end

        def call(server, id, buffer, timeout)
          @locks[server].synchronize do
            socket = @sockets.delete(server) || dial(server, timeout)
            socket.write("#{id} #{buffer.bytesize}\n#{buffer}")
            status, = socket.gets&.split
            raise ConnectRPC::Error.new(:internal, "stub status #{status.inspect}") unless status == "200"

            payload = socket.read(Integer(socket.gets))
            @per_call ? socket.close : @sockets[server] = socket
            payload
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
                                               keepalive: @config["keepalive_s"])
        connections.sockets.merge!(@kept) if @kept
        connections
      end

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

Bench::Stubs::FleetSide.new(Bench::Stubs::FleetClient.new).run
