# frozen_string_literal: true

# The measured Ruby client of the fleet's Async memory runs: `ruby
# bench/ruby/fleet_async_client.rb`, run through connectrpc-async's launcher.
# bench/lib/fleet_reactor_side.rb speaks the control protocol and opens the
# connections and streams.
require_relative "../lib/fleet_reactor_side"
$LOAD_PATH.unshift(File.join(Bench::ROOT, "interop/grpc/ruby"))
require "connectrpc/async"
require "connectrpc/bindings/google_protobuf"
require "peer_connect"

module Bench
  # One ConnectRPC::Async::Transport per server, all in the reactor this
  # process runs in, with every option at its default but the test CA.
  class FleetAsyncClient
    Peer = ::Connectrpc::Grpcinterop::V1::Peer
    Message = ::Connectrpc::Grpcinterop::V1::Message

    class Connections
      OPEN_TIMEOUT_S = 10
      CANCEL_TIMEOUT_S = 10

      def initialize(origins, ca_file)
        @transports = origins.map { |origin| ::ConnectRPC::Async::Transport.new(origin: origin, ca_file: ca_file) }
        binding = ::ConnectRPC::Bindings::GoogleProtobuf.new
        @clients = origins.zip(@transports).map do |origin, transport|
          ::ConnectRPC::Client.new(base_url: origin, binding: binding, transport: transport, protocol: :connect,
                                   encoding: :identity, accept_encoding: [:identity])
        end
        @cancellation = ::ConnectRPC::CancellationSource.new
        @tasks = []
      end

      def call(server, id, buffer, timeout)
        @clients[server].call(Peer::UNARY, Message.new(payload: buffer), metadata: metadata(id, buffer),
                                                                         timeout: timeout).message.payload
      end

      # The stream's task keeps asking for the next message, as an application
      # that follows a stream does.
      def hold(server, id, buffer, stream)
        opened = ::Async::Promise.new
        @tasks << ::Async::Task.current.async do
          follow(@clients[server], id, buffer, stream) { opened.resolve(true) }
        ensure
          opened.resolve(true)
        end
        ::Async::Task.current.with_timeout(OPEN_TIMEOUT_S) { opened.wait }
      rescue ::Async::TimeoutError
        nil
      end

      def cancel
        @cancellation.cancel
        ::Async::Task.current.with_timeout(CANCEL_TIMEOUT_S) { @tasks.each(&:wait) }
      rescue ::Async::TimeoutError
        nil
      end

      def close = @transports.each(&:close)

      private

      def follow(client, id, buffer, stream)
        options = { metadata: metadata(id, buffer), timeout: nil, cancellation: @cancellation.token }
        client.server_stream(Peer::SERVER_STREAM, Message.new(payload: buffer), **options) do |reader|
          while (message = reader.receive)
            stream.message(message.payload)
            yield
          end
        end
        stream.ended("ok")
      rescue ::ConnectRPC::Error => e
        stream.ended(e.code.to_s, e.message)
      end

      def metadata(id, buffer) = { "bench-call" => id.to_s, "bench-size" => buffer.bytesize.to_s }
    end

    def load(config)
      @config = config
      { "package" => "async", "state" => config.fetch("state") }
    end

    def open(origins) = Connections.new(origins, @config.fetch("ca_file"))
    def encodings = Check::ENCODINGS
    def classify(error) = Check.classify(error)

    def connect(origin)
      uri = URI(origin)
      TCPSocket.new(uri.host, uri.port)
    end
  end
end

Sync { Bench::FleetReactorSide.new(Bench::FleetAsyncClient.new).run }
