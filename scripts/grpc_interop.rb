# frozen_string_literal: true

require "open3"
require "tmpdir"
require_relative "h2_engine"

h2_engine = H2Engine.check!("#{ARGV.fetch(0, 'async')} gRPC interop", roles: %w[client server],
                                                                      host: ARGV.fetch(0, "async"))
require "connectrpc/async"
require "connectrpc/bindings/google_protobuf"
root = File.expand_path("..", __dir__)
$LOAD_PATH.unshift(File.join(root, "interop/grpc/ruby"), File.join(root, "spec/fixtures/generation/echo"))
require "peer_connect"
require "echo_connect"
require_relative "../gems/connectrpc-async/spec/support/helpers"
require_relative "../gems/connectrpc-async/spec/support/connect_proxy"
host_kind = ARGV.fetch(0, "async")
raise "Expected async or falcon" unless %w[async falcon].include?(host_kind)

module GRPCInterop
  PEER = Connectrpc::Grpcinterop::V1::Peer
  MESSAGE = Connectrpc::Grpcinterop::V1::Message
  BINDING = ConnectRPC::Bindings::GoogleProtobuf.new

  def self.server # rubocop:disable Metrics/AbcSize, Metrics/MethodLength
    ConnectRPC::Server.new(services: [PEER::SERVICE], binding: BINDING, protocol: :grpc, encoding: :gzip,
                           handlers: PEER.handlers(
                             unary: lambda { |request, context|
                               context.response_metadata["x-head"] = ["ready"]
                               context.response_trailers["x-tail"] = ["done"]
                               request
                             },
                             server_stream: lambda { |request, writer, _context|
                               writer.send_headers(metadata: { "x-head" => ["ready"] })
                               [request.value, "second", ""].each do |value|
                                 writer.send_message(MESSAGE.new(value: value, payload: request.payload))
                               end
                             },
                             client_stream: lambda { |reader, _context|
                               values = []
                               reader.each { |message| values << message.value } # rubocop:disable Style/MapIntoArray -- RequestReader has block-only each.
                               MESSAGE.new(value: values.join(","))
                             },
                             bidi: ->(duplex, _context) { duplex.each { |message| duplex.send_message(message) } }
                           ))
  end

  def self.probe(client) # rubocop:disable Metrics/AbcSize, Metrics/MethodLength
    probe_unary_stream(client)
    reply = client.client_stream do |writer|
      %w[a b].each { |value| writer.send_message(MESSAGE.new(value: value)) }
    end
    raise "CS reply" unless reply.message.value == "a,b"

    client.bidi do |duplex|
      duplex.send_message(MESSAGE.new(value: "chat"))
      raise "Incremental bidi" unless duplex.receive.value == "chat"

      duplex.close_send
      raise "Bidi EOF" unless duplex.receive.nil?
    end
  end

  # The unary and server-stream shapes, which ThreadedTransport also carries.
  def self.probe_unary_stream(client) # rubocop:disable Metrics/AbcSize, Metrics/CyclomaticComplexity
    reply = client.unary(MESSAGE.new(value: "unary", payload: "\0\xFF".b))
    raise "Unary message/metadata" unless reply.message.value == "unary" && reply.message.payload == "\0\xFF".b &&
                                          reply.metadata["x-head"] == ["ready"] && reply.trailers["x-tail"] == ["done"]

    values = []
    client.server_stream(MESSAGE.new(value: "first")) do |reader|
      raise "Early headers" unless reader.headers["x-head"] == ["ready"]

      reader.each { |message| values << message.value }
    end
    raise "SS messages" unless values == ["first", "second", ""]

    probe_errors(client)
  end

  # The peer's rich NotFound status after leading headers ("error"), and as
  # trailers-only responses: one END_STREAM HEADERS frame, so the response
  # metadata arrives as trailers and there is no leading metadata.
  def self.probe_errors(client)
    expect_rich_error("Unary headers-first error", "x-head" => ["ready"]) { client.unary(MESSAGE.new(value: "error")) }
    expect_rich_error("Unary trailers-only error", {}) { client.unary(MESSAGE.new(value: "trailers-only")) }
    expect_rich_error("SS trailers-only error", {}) do
      client.server_stream(MESSAGE.new(value: "trailers-only")) do |reader|
        # Any message, even one followed by the expected error, fails the probe.
        reader.each { |message| raise "SS trailers-only message #{message.value.inspect}" } # rubocop:disable Lint/UnreachableLoop
        raise "SS trailers-only stream ended without an error"
      end
    end
  end

  def self.expect_rich_error(label, metadata) # rubocop:disable Metrics/AbcSize
    yield
    raise "#{label} succeeded"
  rescue ConnectRPC::Error => e
    details = e.details.map { |detail| [detail.type, detail.decode(type: MESSAGE, binding: BINDING)] }
    leading = metadata.empty? ? e.metadata.to_h : e.metadata.to_h.slice(*metadata.keys)
    observed = [e.code, e.message, details, leading, e.trailers["x-tail"]]
    expected = ["not_found", "rich peer error",
                [["connectrpc.grpcinterop.v1.Message", MESSAGE.new(value: "opaque", payload: "\0\xFF".b)]],
                metadata, ["done"]]
    raise "#{label}: #{observed.inspect}" unless observed == expected
  end

  # Both codings on their own plain threads through one ThreadedTransport.
  def self.threaded_probe(origin, options) # rubocop:disable Metrics/MethodLength
    threaded = ConnectRPC::Async::ThreadedTransport.new(origin: origin, **options)
    %i[identity gzip].map do |coding|
      Thread.new do
        core = ConnectRPC::Client.new(base_url: origin, binding: BINDING, transport: threaded, protocol: :grpc,
                                      encoding: coding)
        probe_unary_stream(PEER::Client.new(client: core))
      end
    end.each(&:join)
    raise "Threaded gRPC close" unless threaded.close
  ensure
    threaded&.close(grace: 0)
  end

  # Both codings through one PerCallTransport: each on its own plain thread,
  # then each inside a reactor task. Every call opens and closes its own
  # connection to the request URL's origin, directly or through `proxy`.
  def self.per_call_probe(origin, options, helpers, proxy: nil)
    per_call = ConnectRPC::Async::PerCallTransport.new(proxy: proxy&.url, **options)
    clients = %i[identity gzip].map do |coding|
      PEER::Client.new(client: ConnectRPC::Client.new(base_url: origin, binding: BINDING, transport: per_call,
                                                      protocol: :grpc, encoding: coding))
    end
    clients.map { |client| Thread.new { probe_unary_stream(client) } }.each(&:join)
    helpers.reactor { |task| clients.map { |client| task.async { probe_unary_stream(client) } }.each(&:wait) }
  end
end

helpers = Object.new.extend(AsyncHelpers)
binary = File.join(root, "vendor/grpc/peer")
system("go", "mod", "verify", chdir: File.join(root, "interop/grpc"), exception: true)
system("go", "build", "-mod=readonly", "-o", binary, ".", chdir: File.join(root, "interop/grpc"), exception: true)
Dir.mktmpdir("grpc-interop-", File.join(root, "vendor/grpc")) do |fixtures| # rubocop:disable Metrics/BlockLength
  ca = helpers.credentials(1, "grpc peer CA", authority: true)
  identities = { "server" => helpers.credentials(101, "localhost", issuer: ca, usage: "serverAuth"),
                 "client" => helpers.credentials(201, "client", issuer: ca, usage: "clientAuth") }
  File.write(File.join(fixtures, "ca.pem"), ca.first.to_pem)
  identities.each do |name, (certificate, key)|
    File.write(File.join(fixtures, "#{name}.pem"), certificate.to_pem)
    File.write(File.join(fixtures, "#{name}.key"), key.private_to_pem)
  end
  untrusted = helpers.credentials(999, "untrusted client", usage: "clientAuth")
  File.write(File.join(fixtures, "untrusted-client.pem"), untrusted.first.to_pem)
  File.write(File.join(fixtures, "untrusted-client.key"), untrusted.last.private_to_pem)
  %w[h2c tls mtls].each do |mode| # rubocop:disable Metrics/BlockLength
    if host_kind == "async"
      system(binary, "control", mode, fixtures, exception: true)
      Open3.popen2(binary, "serve", mode, fixtures) do |input, output, process| # rubocop:disable Metrics/BlockLength
        raise "grpc-go readiness timeout" unless output.wait_readable(10)

        origin = output.gets.strip
        helpers.reactor do
          options = mode == "h2c" ? {} : { ca_file: File.join(fixtures, "ca.pem") }
          options.merge!(helpers.host_tls(identities.fetch("client")).except(:client_ca)) if mode == "mtls"
          transport = ConnectRPC::Async::Transport.new(origin: origin, **options)
          %i[identity gzip].each do |coding|
            core = ConnectRPC::Client.new(base_url: origin, binding: GRPCInterop::BINDING, transport: transport,
                                          protocol: :grpc, encoding: coding)
            GRPCInterop.probe(GRPCInterop::PEER::Client.new(client: core))
            puts "PASS Ruby->grpc-go #{mode}/#{coding} unary/server-stream/client-stream/bidi metadata/halfclose, " \
                 "headers-first and trailers-only rich errors"
          end
        ensure
          transport&.close(grace: 0)
        end
        options = mode == "h2c" ? {} : { ca_file: File.join(fixtures, "ca.pem") }
        options.merge!(helpers.host_tls(identities.fetch("client")).except(:client_ca)) if mode == "mtls"
        GRPCInterop.threaded_probe(origin, options)
        puts "PASS Ruby->grpc-go #{mode}/identity+gzip unary/server-stream and rich errors (headers-first, " \
             "trailers-only) through ThreadedTransport from plain threads"
        GRPCInterop.per_call_probe(origin, options, helpers)
        puts "PASS Ruby->grpc-go #{mode}/identity+gzip unary/server-stream and rich errors (headers-first, " \
             "trailers-only) through PerCallTransport from plain threads and inside a reactor"
        proxy = ConnectProxy.new
        GRPCInterop.per_call_probe(origin, options, helpers, proxy: proxy)
        heads = Array.new(proxy.heads.size) { proxy.heads.pop }
        authority = URI(origin).authority
        # Two codings, from two threads and two tasks, five calls each.
        raise "Proxy CONNECT heads" unless heads == ["CONNECT #{authority} HTTP/1.1\r\nHost: #{authority}\r\n\r\n"] * 20

        puts "PASS Ruby->grpc-go #{mode}/identity+gzip unary/server-stream and rich errors through PerCallTransport " \
             "tunnelled by a local HTTP CONNECT proxy, from plain threads and inside a reactor"
      ensure
        proxy&.stop
        input.close
        unless process.join(5)
          Process.kill("TERM", process.pid)
          process.join
          raise "grpc-go shutdown timeout"
        end
        raise "grpc-go failed" unless process.value.success?
      end
    end
    helpers.reactor do |task| # rubocop:disable Metrics/BlockLength
      tls = helpers.host_tls(identities.fetch("server"), anchors: mode == "mtls" ? [ca] : nil) unless mode == "h2c"
      scheme = mode == "h2c" ? "http" : "https"
      if host_kind == "falcon"
        require "connectrpc/falcon"
        require_relative "../gems/connectrpc-falcon/spec/support/process_cluster"
        reader, writer = IO.pipe
        writer = FalconProcessFixtures::FalconEventWriter.new(writer)
        writer.sync = true
        configuration = Async::Service::Configuration.build do
          service "grpc-interop" do
            include ConnectRPC::Falcon::Environment
            include FalconProcessFixtures::FalconWorkerObservation

            url "#{scheme}://127.0.0.1:0"
            count 2
            health_check_timeout nil
            events writer
            connectrpc_server { GRPCInterop.server }
            tls tls
          end
        end
        host = FalconProcessFixtures::FalconProcessCluster.new(configuration, reader, writer)
        host.event(:running, count: 2)
        pids = host.events.select { |event| event.fetch("kind") == "running" }.map { |event| event.fetch("pid") }
        raise "Real Falcon workers missing" unless pids.uniq.size == 2 && !pids.include?(Process.pid)

        port = host.service.port
      else
        host = ConnectRPC::Async::Host.new(server: GRPCInterop.server, tls: tls).start
        port = host.port
      end
      origin = "#{scheme}://127.0.0.1:#{port}"
      task.async { system(binary, "client", origin, mode, fixtures, exception: true) }.wait
      negatives = case mode
                  when "tls" then %w[untrusted-server hostname]
                  when "mtls" then %w[missing-client untrusted-client]
                  else []
                  end
      negatives.each do |scenario|
        task.async { system(binary, "negative", origin, mode, fixtures, scenario, exception: true) }.wait
      end
      if host_kind == "falcon"
        host.stop
        host.event(:closed, count: 2)
        closed = host.events.select { |event| event.fetch("kind") == "closed" }
        raise "Falcon leaked owned requests/connections" unless closed.all? do |event|
          event.values_at("requests", "connections") == [0, 0]
        end
      end
      puts "PASS grpc-go->#{host_kind} #{mode}/identity+gzip all four shapes#{" workers #{pids.join(',')}" if pids}"
    ensure
      host_kind == "falcon" ? host&.close : host&.close(grace: 0)
    end
  end
end
h2_engine.confirm!
