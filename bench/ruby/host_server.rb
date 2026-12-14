# frozen_string_literal: true

# A measured Ruby host side of phase 2: the Peer unary echo on one of the
# rank 2 hosts under the Go driver, in one process and one reactor, with
# each host's documented defaults. Run through the host package's launcher,
# `gems/connectrpc-{falcon,async}/scripts/run.rb bench host_server`.
# bench/lib/host_side.rb speaks the control protocol and checks requests.
#
#   falcon-h1, falcon-h2  connectrpc-falcon's native route (the driver's
#                         HTTP version picks the wire on one listener)
#   falcon-h1-rack        Falcon's Rack fallback: ConnectRPC::Rack as
#                         rack_app, the native server serving no service
#   async-host            ConnectRPC::Async::Host (strict HTTP/2)
require_relative "../lib/host_side"

module Bench
  # Starts and stops one host around a HookedServer (bench/lib/host_hook.rb)
  # whose Unary handler is HostSide#handle.
  class RubyHost
    PATHS = %w[native rack host].freeze
    # The Server protocols a run enables: only what its scenario needs.
    PROTOCOLS = { "connect" => :connect, "grpc" => :grpc, "grpc_web" => :grpc_web }.freeze

    # The Unary implementation Peer.handlers_for binds.
    class Handler
      def initialize(side, message)
        @side = side
        @message = message
      end

      def unary(request, context)
        metadata = context.request_metadata
        payload = @side.handle(metadata[HostSide::CALL_HEADER]&.first, metadata[HostSide::SIZE_HEADER]&.first,
                               request.payload)
        @message.new(value: "host", payload: payload)
      end
    end

    def load(config)
      @package = config.fetch("package")
      @path = config.fetch("path")
      raise ArgumentError, "unknown host path #{@path.inspect}" unless PATHS.include?(@path)

      $LOAD_PATH.unshift(File.join(ROOT, "interop/grpc/ruby"))
      require @package == "falcon" ? "connectrpc/falcon" : "connectrpc/async"
      require "connectrpc/rack" if @path == "rack"
      require "connectrpc/bindings/google_protobuf"
      require "peer_connect"
      require_relative "../lib/host_hook"
      { "package" => @package, "host" => config.fetch("host"), "host_path" => @path }
    end

    def start(config, side)
      peer = ::Connectrpc::Grpcinterop::V1::Peer
      binding = ::ConnectRPC::Bindings::GoogleProtobuf.new
      server = HookedServer.new(observer: side, services: [peer::SERVICE], binding: binding,
                                protocol: PROTOCOLS.fetch(config.fetch("protocol")),
                                handlers: peer.handlers_for(Handler.new(side, ::Connectrpc::Grpcinterop::V1::Message)))
      tls = tls(config)
      ready = Thread::Queue.new
      @stop_reader, @stop_writer = IO.pipe
      @thread = Thread.new { serve(server, binding, tls, ready) }
      port = ready.pop
      raise port if port.is_a?(Exception)

      "#{tls ? 'https' : 'http'}://127.0.0.1:#{port}"
    end

    def stop
      @stop_writer.close
      @thread.join
    end

    private

    # The static TLS hash both hosts take; nil in plaintext.
    def tls(config)
      return unless config["tls"]

      { certificate_chain: [File.read(config.fetch("cert_file"))], private_key: File.read(config.fetch("key_file")),
        client_ca: nil }
    end

    def serve(server, binding, tls, ready)
      Sync do
        @path == "host" ? serve_async(server, tls, ready) : serve_falcon(server, binding, tls, ready)
      end
    rescue StandardError => e
      ready << e
      raise
    end

    def serve_async(server, tls, ready)
      host = ::ConnectRPC::Async::Host.new(server: server, tls: tls).start
      ready << host.port
      ::Async::Task.current.async { @stop_reader.read }.wait
      host.close(grace: 0)
    end

    # As gems/connectrpc-falcon/scripts/http1_benchmark.rb --fallback does,
    # the Rack fallback runs with a native server that serves no service,
    # so every request reaches ConnectRPC::Rack.
    def serve_falcon(server, binding, tls, ready)
      options = if @path == "rack"
                  { server: ::ConnectRPC::Server.new(services: [], binding: binding, handlers: {}),
                    rack_app: ::ConnectRPC::Rack.new(server: server) }
                else
                  { server: server }
                end
      bound = ::ConnectRPC::Falcon::Endpoint.parse("#{tls ? 'https' : 'http'}://127.0.0.1:0").bound
      host = ::ConnectRPC::Falcon::Server.new(endpoint: bound, tls: tls, **options)
      host.run
      ready << bound.sockets.first.local_address.ip_port
      ::Async::Task.current.async { @stop_reader.read }.wait
      host.close(grace: 0)
      bound.close
    end
  end
end

Bench::HostSide.new(Bench::RubyHost.new).run
