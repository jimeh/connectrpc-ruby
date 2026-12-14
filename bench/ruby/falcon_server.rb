# frozen_string_literal: true

# The measured Ruby server side of the Falcon watcher ablation: the Peer
# unary echo on connectrpc-falcon's native HTTP/1.1 route, in one process
# and one reactor, under the Go driver. Run through
# `gems/connectrpc-falcon/scripts/run.rb bench falcon_server`.
require_relative "../lib/control"
require_relative "../lib/environment"
require_relative "../lib/meter"
require_relative "../lib/pattern"
require_relative "falcon_watcher"

module Bench
  # Serves the Peer echo and checks every request against the scenario's
  # payload pattern. Its record carries the window's completed requests,
  # process CPU per call and the watcher-start delta, which must match the
  # variant (FalconWatcher.check).
  class FalconServerSide
    def initialize(control: Control.attach)
      @control = control
      @done = []
      @failure = nil
      @inflight = 0
    end

    def run
      @control.each_command do |command|
        case command.fetch("cmd")
        when "prepare" then prepare(command.fetch("config"))
        when "schedule" then schedule(Schedule.from(command))
        when "finish" then return finish
        else raise ArgumentError, "unknown command #{command['cmd']}"
        end
      end
      raise "control input ended before finish"
    end

    # Peer.handlers_for calls this for the Unary RPC.
    def unary(request, context)
      @inflight += 1
      failure = check(request, context.request_metadata)
      if failure
        @failure ||= { "check" => "request", "message" => failure }
        raise ::ConnectRPC::Error.new(:invalid_argument, failure)
      end
      @done << Bench.now
      @message.new(value: "falcon", payload: request.payload)
    ensure
      @inflight -= 1
    end

    private

    def check(request, metadata)
      id = Integer(metadata["bench-call"]&.first || 0)
      return "request without a call id" if id.zero?

      size = Integer(metadata["bench-size"]&.first || 0)
      return "request declares #{size} bytes, scenario sends #{@pattern.size}" unless size == @pattern.size

      @pattern.check(id, 0, request.payload, @pattern.fill(@expected, id))
    end

    def prepare(config)
      @pattern = Pattern.new(Integer(config.fetch("payload")))
      @expected = @pattern.buffer
      $LOAD_PATH.unshift(File.join(ROOT, "interop/grpc/ruby"))
      require "connectrpc/falcon"
      require "connectrpc/bindings/google_protobuf"
      require "peer_connect"
      FalconWatcher.install(patched: config.fetch("patched"))
      @message = ::Connectrpc::Grpcinterop::V1::Message
      port = start_server
      @control.emit("event" => "prepared", "origin" => "http://127.0.0.1:#{port}",
                    "environment" => Environment.ruby_process("watcher" => FalconWatcher.installed))
    end

    def start_server
      peer = ::Connectrpc::Grpcinterop::V1::Peer
      server = ::ConnectRPC::Server.new(services: [peer::SERVICE], binding: ::ConnectRPC::Bindings::GoogleProtobuf.new,
                                        handlers: peer.handlers_for(self))
      ready = Thread::Queue.new
      @stop_reader, @stop_writer = IO.pipe
      @thread = Thread.new { serve(server, ready) }
      port = ready.pop
      raise port if port.is_a?(Exception)

      port
    end

    def serve(server, ready)
      Sync do
        bound = ::ConnectRPC::Falcon::Endpoint.parse("http://127.0.0.1:0").bound
        host = ::ConnectRPC::Falcon::Server.new(endpoint: bound, server: server)
        host.run
        ready << bound.sockets.first.local_address.ip_port
        ::Async::Task.current.async { @stop_reader.read }.wait
        host.close(grace: 0)
        bound.close
      end
    rescue StandardError => e
      ready << e
      raise
    end

    def schedule(schedule)
      @schedule = schedule
      counts = -> { { "watcher_starts" => FalconWatcher.starts } }
      @meter = Meter.new(schedule, gauges: -> { { "inflight" => @inflight, **counts.call } },
                                   at_start: counts, at_end: counts)
      @control.emit("event" => "scheduled", "quiescent_rss_kb" => @meter.quiescent)
    end

    def finish
      @meter.join
      @stop_writer.close
      @thread.join
      completed = @done.count { |at| @schedule.in_window?(at) }
      record = { "event" => "record", "requests" => @done.size, "window_requests" => completed,
                 **@meter.record(completed) }
      delta = @meter.end_mark["watcher_starts"] - @meter.start_mark["watcher_starts"]
      record["watcher"] = { "variant" => FalconWatcher.installed, "starts_in_window" => delta,
                            "starts_total" => FalconWatcher.starts }
      failure = @failure || ((message = FalconWatcher.check(delta)) && { "check" => "watcher", "message" => message })
      record["failure"] = failure if failure
      @control.emit(record)
    end
  end
end

Bench::FalconServerSide.new.run
