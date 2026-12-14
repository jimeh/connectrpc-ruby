# frozen_string_literal: true

# A stub Ruby host for spec/bench_harness_spec.rb: the real HostSide
# (bench/lib/host_side.rb) behind a TCP adapter that speaks
# bench/stubs/server.rb's line protocol, so bench/stubs/client.rb drives it
# as the Go driver drives a real host. A request line may carry a third
# field, its encoding. Like a core Server entry, the adapter passes every
# request's headers to the entry hook, answers a non-identity request with
# 415 before any handler runs, and turns a ConnectRPC::Error from the
# handler into an error status. It loads the dependency-free core library.
#
# Adapter plants (config "stub_plant"): skip_hook (requests bypass the entry
# hook, as on a host or protocol the hooks miss), bypass_one (the first
# request is answered without the hook or the handler, so the host's totals
# fall one short of the driver's) and handle_twice (the first request runs
# through the hook and the handler twice, as after a host bug or a retry).
require "socket"
require_relative "../../lib/connectrpc"
require_relative "../lib/host_side"

module Bench
  module Stubs
    class HostAdapter
      def load(config)
        @plant = config["stub_plant"]
        { "stub" => "host" }
      end

      def start(_config, side)
        @side = side
        @lock = Mutex.new
        @listener = TCPServer.new("127.0.0.1", 0)
        @accept = Thread.new { accept_loop }
        "stub://127.0.0.1:#{@listener.addr[1]}"
      end

      def stop
        @listener.close
        @accept.join
      end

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
        while (line = socket.gets)
          id, size, encoding = line.split
          payload = socket.read(Integer(size))
          status, body = @lock.synchronize { dispatch(id, size, encoding || "identity", payload) }
          message = body ? "1\n#{body.bytesize}\n#{body}" : "0\n"
          socket.write("#{status} identity #{status == 200 ? '0' : '-'} #{message}")
        end
      rescue IOError, SystemCallError
        nil
      ensure
        socket.close unless socket.closed?
      end

      # [HTTP status, response payload or nil].
      def dispatch(id, size, encoding, payload)
        if @plant == "bypass_one" && !@planted
          @planted = true
          return [200, payload]
        end
        if @plant == "handle_twice" && !@planted
          @planted = true
          dispatch(id, size, encoding, payload)
        end

        @side.hooked({ "bench-call" => [id], "content-encoding" => [encoding] }) unless @plant == "skip_hook"
        return [415, nil] unless encoding == "identity"

        [200, @side.handle(id, size, payload, &:itself)]
      rescue ConnectRPC::Error => e
        [e.code == "invalid_argument" ? 400 : 500, nil]
      end
    end
  end
end

Bench::HostSide.new(Bench::Stubs::HostAdapter.new).run
