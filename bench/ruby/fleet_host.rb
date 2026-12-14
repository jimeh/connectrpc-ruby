# frozen_string_literal: true

# The measured Ruby host of a held fleet run: `ruby bench/ruby/fleet_host.rb`,
# run through connectrpc-async's or connectrpc-falcon's launcher, in one
# process and one reactor. bench/lib/fleet_host_side.rb speaks the control
# protocol, registers streams and publishes.
require_relative "../lib/fleet_host_side"

module Bench
  # ConnectRPC::Async::Host or connectrpc-falcon's native HTTP/2 route over
  # TLS. Only the request and connection limits differ from each host's
  # defaults, and the keepalive in runs that set one.
  class FleetHost
    # The Peer implementation: the held stream and the subscriber's controls.
    class Handler
      def initialize(side)
        @side = side
      end

      def server_stream(request, writer, context)
        id, size = headers(context, HostSide::CALL_HEADER, HostSide::SIZE_HEADER)
        @side.stream(id, size, request.payload, context) { |message| writer.send_message(message) }
      end

      def unary(request, context)
        id, size, command = headers(context, HostSide::CALL_HEADER, HostSide::SIZE_HEADER,
                                    FleetHostSide::CONTROL_HEADER)
        @side.control(command, id, size, request.payload)
        request
      end

      private

      def headers(context, *names) = names.map { |name| context.request_metadata[name]&.first }
    end

    def load(config)
      $LOAD_PATH.unshift(File.join(ROOT, "interop/grpc/ruby"))
      require config.fetch("package") == "falcon" ? "connectrpc/falcon" : "connectrpc/async"
      require "connectrpc/bindings/google_protobuf"
      require "peer_connect"
      require_relative "../lib/host_hook"
      @message = ::Connectrpc::Grpcinterop::V1::Message
      { "package" => config.fetch("package"), "host" => config.fetch("host") }
    end

    def start(config, side)
      peer = ::Connectrpc::Grpcinterop::V1::Peer
      server = HookedServer.new(observer: side, services: [peer::SERVICE], protocol: :connect,
                                binding: ::ConnectRPC::Bindings::GoogleProtobuf.new,
                                handlers: peer.handlers_for(Handler.new(side)))
      ready = Thread::Queue.new
      @jobs = Thread::Queue.new
      @thread = Thread.new { serve(config, server, ready) }
      port = ready.pop
      raise port if port.is_a?(Exception)

      "https://127.0.0.1:#{port}"
    end

    # Runs the block as a task of the host's reactor.
    def spawn(&block) = @jobs << block

    def message(payload) = @message.new(payload: payload)

    def stop
      @jobs.close
      @thread.join
    end

    private

    # Serves until #stop closes the job queue.
    def serve(config, server, ready)
      Sync do |task|
        host, port, bound = start_host(config, server)
        ready << port
        while (job = @jobs.pop)
          task.async(&job)
        end
        host.close(grace: 0)
        bound&.close
      end
    rescue StandardError => e
      ready << e
      raise
    end

    def start_host(config, server)
      options = { server: server, tls: tls(config), max_requests: config.fetch("max_requests"),
                  max_connections: config.fetch("max_connections") }
      if config["keepalive_s"]
        options[:keepalive] = ::ConnectRPC::Async::ServerKeepalive.new(time: config["keepalive_s"])
      end
      return start_falcon(options) if config.fetch("package") == "falcon"

      host = ::ConnectRPC::Async::Host.new(**options).start
      [host, host.port]
    end

    def start_falcon(options)
      bound = ::ConnectRPC::Falcon::Endpoint.parse("https://127.0.0.1:0").bound
      host = ::ConnectRPC::Falcon::Server.new(endpoint: bound, **options)
      host.run
      [host, bound.sockets.first.local_address.ip_port, bound]
    end

    def tls(config)
      { certificate_chain: [File.read(config.fetch("cert_file"))], private_key: File.read(config.fetch("key_file")),
        client_ca: nil }
    end
  end
end

Bench::FleetHostSide.new(Bench::FleetHost.new).run
