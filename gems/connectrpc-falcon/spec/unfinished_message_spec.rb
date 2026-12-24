# frozen_string_literal: true

require_relative "support/request_body_helpers"
require_relative "../../connectrpc-async/spec/support/keepalive_client"

# A response that fails inside a message ends like one whose connection broke,
# with no status after the part it sent. Its client reads nothing until the
# call's deadline has passed, so the message cannot end before that.
RSpec.describe "Falcon responses that fail inside a message" do
  include RequestBodyHelpers
  include KeepaliveClient

  let(:stream) { methods.first }
  let(:large) { AsyncHelpers::MESSAGE.new(name: "x" * 1_000_000) }
  let(:failures) { [] }
  let(:completions) { [] }

  def media = { connect: "application/connect+proto", grpc_web: "application/grpc-web", grpc: "application/grpc" }

  def core
    log = completions
    observer = Object.new
    observer.define_singleton_method(:finished) { |completion| log << completion }
    subscriber = Object.new
    subscriber.define_singleton_method(:start) { |_call| observer }
    handler = lambda do |_, writer, _|
      writer.send_message(large)
    rescue StandardError => e
      failures << e
      raise
    end
    target({ stream.path => handler }, protocol: media.keys,
                                       instrumentation: ConnectRPC::Instrumentation.new(subscribers: [subscriber]))
  end

  def expect_aborted(task)
    wait_until(task, "the call's completion", within: 5) { completions.any? }
    expect(completions.map { |completion| [completion.outcome.code, completion.delivery] })
      .to eq([["deadline_exceeded", :aborted]])
  end

  # The content of every whole chunk the peer can still read, and the error that
  # ends the body, or nil after its last chunk.
  def drain(task, peer)
    bytes = +"".b
    while (chunk = task.with_timeout(3) { peer.chunk })
      bytes << chunk
    end
    [bytes, nil]
  rescue EOFError, SystemCallError, OpenSSL::SSL::SSLError => e
    [bytes, e.class]
  end

  timeouts = { connect: "Connect-Timeout-Ms: 300\r\n", grpc_web: "Grpc-Timeout: 300m\r\n" }
  timeouts.to_a.product([false, true]).each do |(protocol, timeout), secure|
    it "closes a #{protocol} response without its last chunk on #{secure ? 'TLS' : 'TCP'}" do
      reactor do |task|
        with_host(core, secure) do |host, peer|
          resources = host.instance_variable_get(:@session).instance_variable_get(:@resources)
          wait_until(task, "the connection") { resources.any? }
          resource = resources.last
          resource.raw.setsockopt(:SOCKET, :SNDBUF, 16_384)
          peer.raw.setsockopt(:SOCKET, :RCVBUF, 65_536)
          fields = "Connection: close\r\n#{timeout}"
          peer.write(request_head(stream, :chunked, media: media.fetch(protocol), extra: fields) +
                     upload(frame("go"), :chunked, finish: true))
          expect(peer.head.first).to eq(200)
          wait_until(task, "the deadline") { failures.any? }
          bytes, ending = drain(task, peer)
          expect(ending).to eq(secure ? OpenSSL::SSL::SSLError : EOFError)
          message = frame("x" * 1_000_000)
          expect(bytes.bytesize).to be_between(16_384, message.bytesize - 1)
          expect(message.start_with?(bytes)).to be(true)
          expect_aborted(task)
          wait_until(task, "the close") { resource.raw.closed? }
        end
      end
    end
  end

  it "resets an HTTP/2 stream" do
    reactor do |task|
      falcon(server: core) do |_host, origin|
        client = keepalive_client(task, URI(origin).port, settings: { KeepaliveClient::INITIAL_WINDOW_SIZE => 1_000 })
        id = client.connection.next_stream_id
        raw_headers(client, id, [[":method", "POST"], [":scheme", "http"], [":authority", "localhost"],
                                 [":path", stream.path], ["content-type", media.fetch(:grpc)],
                                 %w[te trailers], %w[grpc-timeout 300m]])
        raw_data(client, id, frame("go"), end_stream: true)
        wait_until(task, "the reset", within: 5) { client.wire.resets.key?(id) }
        expect_aborted(task)
        expect([client.wire.resets[id], client.wire.headers[id], client.wire.data_bytes[id]])
          .to eq([KeepaliveClient::CANCEL, 1, 1_000])
      ensure
        close_keepalive_client(client)
      end
    end
  end

  # Fails each response with the next of `failures` before its message's last
  # ten bytes.
  def cut_responses(failures)
    [AsyncHelpers::INTERNAL::ServerOutput, AsyncHelpers::INTERNAL::GRPCServerOutput].each do |type|
      allow(type).to receive(:new).and_wrap_original do |create, *args|
        create.call(*args).tap do |output|
          allow(output).to receive(:write).and_wrap_original do |write, bytes, **options|
            raise ConnectRPC::Error.new(failures.shift, "server only") if bytes.bytesize == 10

            write.call(bytes, **options)
          end
        end
      end
    end
  end

  # What is missing is shorter than any status, which would have completed the
  # message. docs/streaming.md lists these codes.
  codes = {
    ["HTTP/1.1", :connect] => { deadline_exceeded: "unavailable", resource_exhausted: "unavailable",
                                not_found: "unavailable" },
    ["HTTP/2", :connect] => { deadline_exceeded: "internal", resource_exhausted: "internal", not_found: "internal" },
    ["HTTP/2", :grpc] => { deadline_exceeded: "canceled", canceled: "canceled",
                           resource_exhausted: "resource_exhausted", not_found: "internal" }
  }
  transports = {
    "HTTP1Transport" => ["HTTP/1.1", ->(origin) { ConnectRPC::Async::HTTP1Transport.new(origin: origin) }],
    "Transport" => ["HTTP/2", ->(origin) { ConnectRPC::Async::Transport.new(origin: origin) }],
    "ThreadedTransport" => ["HTTP/2", ->(origin) { ConnectRPC::Async::ThreadedTransport.new(origin: origin) }],
    "PerCallTransport" => ["HTTP/2", ->(_origin) { ConnectRPC::Async::PerCallTransport.new }]
  }
  transports.to_a.product(codes.to_a).each do |(name, (version, transport)), ((served, protocol), expected)|
    next unless served == version

    it "gives a #{protocol} call through #{name} over #{version} an error and no message" do
      message = AsyncHelpers::MESSAGE.new(name: "x" * 16_390)
      expect(AsyncHelpers::MESSAGE.encode(message).bytesize).to eq(16_384 + 10)
      cut_responses(expected.keys)
      core = target({ stream.path => ->(_, writer, _) { writer.send_message(message) } }, protocol: %i[connect grpc])
      reactor do
        falcon(server: core) do |_host, origin|
          transport = transport.call(origin)
          client = ConnectRPC::Client.new(base_url: origin, transport: transport, protocol: protocol,
                                          binding: ConnectRPC::Bindings::GoogleProtobuf.new)
          received = []
          expected.each_value do |code|
            expect do
              client.server_stream(stream, AsyncHelpers::MESSAGE.new, timeout: 30) do |reader|
                reader.each { |reply| received << reply.name.bytesize }
              end
            end.to raise_error(ConnectRPC::Error) { |error| expect(error.code).to eq(code) }
            expect(received).to be_empty
          end
        ensure
          transport.close(grace: 0) if transport.respond_to?(:close)
        end
      end
    end
  end
end
