# frozen_string_literal: true

require_relative "../lib/control"
require_relative "../lib/environment"
require_relative "../lib/pattern"
require_relative "../lib/load_soak/memory"

control = Bench::Control.attach
require "connectrpc/async"
if ARGV.first == "falcon"
  require "connectrpc/falcon"
  require "connectrpc/rack"
end
$LOAD_PATH.unshift(File.join(Bench::ROOT, "interop/grpc/ruby"))
require "peer_connect"
require_relative "../lib/load_soak/probes"

module Bench
  module LoadSoak
    Peer = ::Connectrpc::Grpcinterop::V1::Peer
    Message = ::Connectrpc::Grpcinterop::V1::Message
    WINDOWS = { stream_receive_window: 65_536, connection_receive_window: 262_144,
                dynamic_receive_windows: false }.freeze
    PATTERNS = [1024, 65_536, 196_608].to_h { |size| [size, Pattern.new(size)] }.freeze

    class Client
      def initialize(config)
        @callers = config.fetch("callers")
        @streams = config.fetch("streams")
        @random = Random.new(config.fetch("seed"))
        @id = 0
        origin = "http://#{config.fetch('address')}"
        observer = ->(event) { Probes.current["connection.#{event.type}"] += 1 }
        @transport = ConnectRPC::Async::Transport.new(origin: origin, connection_observer: observer, **WINDOWS)
        @client = Peer::Client.new(client: ConnectRPC::Client.new(
          base_url: origin, binding: ConnectRPC::Bindings::GoogleProtobuf.new, transport: @transport,
          encoding: :identity, accept_encoding: [:identity]
        ))
      end

      def load(start, stop)
        @tasks = Array.new(@callers) do
          ::Async::Task.current.async do
            Bench.sleep_until(start)
            call(Probes.current, @id += 1) while Bench.now < stop
          end
        end
      end

      def join
        @tasks.each(&:wait)
      end

      def close
        @transport.close(grace: 3)
      end

      private

      def call(counts, id)
        stream = @streams && @random.rand(20).zero?
        large = !stream && @random.rand(10).zero?
        key = if stream
                "stream"
              else
                large ? "large" : "small"
              end
        pattern = PATTERNS.fetch(large ? 65_536 : 1024)
        counts["calls"] += 1
        counts[key] += 1
        options = { metadata: { "bench-call" => id.to_s, "bench-size" => pattern.size.to_s }, timeout: 4 }
        result = if stream
                   @client.client_stream(**options) { |writer| produce(writer, counts, id, pattern) }
                 else
                   @client.unary(Message.new(payload: pattern.fill(pattern.buffer, id)), **options)
                 end
        corrupt = pattern.check(id, stream ? 2 : 0, result.message.payload)
        counts[corrupt ? "corrupt" : "ok"] += 1
      rescue ConnectRPC::Error => e
        counts["error.#{cause(e)}"] += 1
        if stream
          counts["stream_failures"] += 1
          counts["stream_error.#{cause(e)}"] += 1
        end
      end

      def produce(writer, counts, id, pattern)
        3.times do |i|
          writer.send_message(Message.new(payload: pattern.fill(pattern.buffer, id, i)))
        end
      rescue ConnectRPC::Error => e
        counts["producer_failures"] += 1
        counts["producer_error.#{cause(e)}"] += 1
        raise
      end

      def cause(error)
        cause = error.cause
        code = ".#{cause.code}" if cause.respond_to?(:code)
        "#{error.code}.#{cause&.class || 'none'}#{code}"
      end
    end

    class Listener
      attr_reader :address

      def initialize(config, counts)
        @counts = counts
        @h2 = config.fetch("lane") != "rack"
        binding = ConnectRPC::Bindings::GoogleProtobuf.new
        server = ConnectRPC::Server.new(services: [Peer::SERVICE], binding: binding, handlers: Peer.handlers_for(self))
        if config.fetch("lane") == "async"
          @host = ConnectRPC::Async::Host.new(server: server, fallback: method(:page), **WINDOWS).start
          port = @host.port
        else
          @bound = ConnectRPC::Falcon::Endpoint.parse("http://127.0.0.1:0").bound
          if config.fetch("lane") == "rack"
            rack = ConnectRPC::Rack.new(server: server)
            server = ConnectRPC::Server.new(services: [], binding: binding, handlers: {})
          end
          @host = ConnectRPC::Falcon::Server.new(endpoint: @bound, server: server, rack_app: rack || method(:rack_page),
                                                 **WINDOWS)
          @host.run
          port = @bound.sockets.first.local_address.ip_port
        end
        @session = Probes.attach(@host, counts)
        @address = "127.0.0.1:#{port}"
      end

      def unary(request, context)
        metadata = context.request_metadata
        id = metadata["bench-call"]&.first.to_i
        size = metadata["bench-size"]&.first.to_i
        unless id.positive? && [1024, 65_536].include?(size) && !PATTERNS.fetch(size).check(id, 0, request.payload)
          @counts["corrupt"] += 1
          raise ConnectRPC::Error.new(:invalid_argument, "bad echo")
        end
        @counts["requests"] += 1
        Message.new(payload: request.payload)
      end

      def page(request)
        ::Protocol::HTTP::Response[200, {}, [body(request.path, request.headers["bench-call"].first)]]
      end

      def rack_page(env)
        [200, { "content-type" => "application/octet-stream" }, [body(env["PATH_INFO"], env["HTTP_BENCH_CALL"])]]
      end

      def body(path, id)
        @counts["corrupt"] += 1 unless path == "/soak" && id.to_i.positive?
        @counts["requests"] += 1
        pattern = PATTERNS.fetch(196_608)
        pattern.fill(pattern.buffer, id.to_i)
      end

      def reset_warmup
        Probes.reset_warmup(@session, @counts)
      end

      def observe
        return unless @session && @h2

        @counts["active"] = Probes.active(@session)
        @counts["pending"] = 0 unless @counts.key?("pending")
        @counts["closing"] = 0 unless @counts.key?("closing")
      end

      def drain
        observe
        @counts["drain_start"] = Bench.now
        if @h2
          @counts["retiring_active"] = @counts["active"]
          @counts["retiring_pending"] = @counts["pending"]
          @counts["retiring_closing"] = @counts["closing"]
        end
        ::Async::Task.current.async do
          result = @host.close(grace: 3)
          @bound&.close
          @counts[{ true => "graceful", false => "forced" }.fetch(result)] += 1
          @counts["drain_end"] = Bench.now
          @session = @host = @bound = nil
          @counts["active"] = 0 if @h2
        rescue StandardError
          @counts["broken"] += 1
          raise
        end
      end
    end

    class Side
      def initialize
        @generations = []
        @listeners = []
      end

      def epoch
        @generations << (Probes.current = Hash.new(0))
        Probes.current
      end

      def command(command)
        cmd = command.fetch("cmd")
        reply = { "event" => cmd }
        case cmd
        when "prepare"
          @config = command.fetch("config")
          if @config.fetch("role") == "client"
            epoch
            @client = Client.new(@config)
          end
          reply["environment"] = Environment.ruby_process
        when "listen"
          @listeners << Listener.new(@config, epoch)
          reply["address"] = @listeners.last.address
        when "epoch" then epoch
        when "load" then @client.load(command.fetch("window_start"), command.fetch("window_end"))
        when "join" then @client.join
        when "reset"
          if @client
            @generations.clear
            epoch
          else
            @listeners.each(&:reset_warmup)
          end
        when "drain" then @listeners.fetch(command.fetch("config") ? -1 : -2).drain
        when "sample", "finish"
          if cmd == "finish"
            @client&.close
            GC.start(full_mark: true, immediate_sweep: true)
          end
          @listeners.each(&:observe)
          reply["memory"] = Memory.sample
          reply["generations"] = @generations
        else raise "unknown command #{cmd}"
        end
        reply
      end
    end
  end
end

Bench::LoadSoak::Probes.install
Sync do
  side = Bench::LoadSoak::Side.new
  control.each_command do |command|
    control.emit(side.command(command))
    break if command["cmd"] == "finish"
  end
end
