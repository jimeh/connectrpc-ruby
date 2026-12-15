# frozen_string_literal: true

# The measured Ruby client of a direct fleet run: `ruby
# bench/ruby/fleet_client.rb`, run through connectrpc-hyper's launcher.
# bench/lib/fleet_client_side.rb speaks the control protocol and broadcasts.
require "uri"
require_relative "../lib/fleet_client_side"

module Bench
  # One hyper Transport calling every server of the fleet through the
  # generated Peer schema. The states "warm", "cold" and "idle" pool
  # connections and "per-call" opens one per call; every other option keeps
  # its default, except keepalive in idle runs that measure it.
  class FleetClient
    # One Transport and a Client per server, which hyper pools by origin.
    class Connections
      def initialize(transport, clients, message, method)
        @transport = transport
        @clients = clients
        @message = message
        @method = method
      end

      def call(server, id, buffer, timeout)
        metadata = { "bench-call" => id.to_s, "bench-size" => buffer.bytesize.to_s }
        @clients[server].call(@method, @message.new(payload: buffer), metadata: metadata, timeout: timeout)
                        .message.payload
      end

      def close = @transport.close
    end

    # The outcomes that hyper's native failure kinds name.
    CAUSES = { refused: :refused, connect_timeout: :connect_timed_out }.freeze

    def load(config)
      @config = config
      $LOAD_PATH.unshift(File.join(ROOT, "interop/grpc/ruby"))
      require "connectrpc"
      require "connectrpc/bindings/google_protobuf"
      require "connectrpc/hyper"
      require "peer_connect"
      { "package" => "hyper", "state" => config.fetch("state") }
    end

    def open(origins)
      transport = ::ConnectRPC::Hyper::Transport.new(
        connections: @config.fetch("state") == "per-call" ? :per_call : :pooled, ca_file: @config.fetch("ca_file"),
        keepalive: keepalive
      )
      binding = ::ConnectRPC::Bindings::GoogleProtobuf.new
      clients = origins.map do |origin|
        ::ConnectRPC::Client.new(base_url: origin, binding: binding, transport: transport, protocol: :connect,
                                 encoding: :identity, accept_encoding: [:identity])
      end
      Connections.new(transport, clients, ::Connectrpc::Grpcinterop::V1::Message,
                      ::Connectrpc::Grpcinterop::V1::Peer::UNARY)
    end

    def encodings = Check::ENCODINGS

    # An unavailable call's outcome comes from the native failure that caused
    # it, so a refused connection and a dial that timed out stay apart.
    def classify(error)
      outcome, message = Check.classify(error)
      cause = error.cause.respond_to?(:kind) ? error.cause.kind : nil
      outcome = CAUSES.fetch(cause, outcome) if outcome == :unavailable
      [outcome, "#{message}#{" (caused by #{cause})" if cause}"]
    end

    def connect(origin)
      uri = URI(origin)
      TCPSocket.new(uri.host, uri.port)
    end

    private

    def keepalive
      time = @config["keepalive_s"]
      time && ::ConnectRPC::Keepalive.new(time: time, permit_without_calls: true)
    end
  end
end

Bench::FleetClientSide.new(Bench::FleetClient.new).run
