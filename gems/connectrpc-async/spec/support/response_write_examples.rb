# frozen_string_literal: true

require_relative "keepalive_client"

# Which frames of an RPC's response share a write on the owned engine. The rule:
# content goes out at once unless the RPC has ended by then, successfully. Only
# then is what follows it known, and written with it.
#
# `with_writes_host(server)` starts the host and yields its port.
RSpec.shared_examples "HTTP/2 response writes" do
  include KeepaliveClient

  echo = "/example.v1.EchoService/Echo"
  watch = "/test.Writes/Watch"

  def encoded(name) = AsyncHelpers::MESSAGE.encode(AsyncHelpers::MESSAGE.new(name: name))
  def enveloped(name) = encoded(name).then { |bytes| [0, bytes.bytesize].pack("CN") + bytes }

  # Serves a unary echo, and Watch with the block. Yields a client, and what each
  # write for a stream's response gave the socket: [frame, whether it ends the
  # stream] for each of its frames.
  def with_writes(task, on_watch = nil, **)
    method = ConnectRPC::ServerStreamMethod.new(service: "test.Writes", name: "Watch",
                                                request_type: AsyncHelpers::MESSAGE,
                                                response_type: AsyncHelpers::MESSAGE)
    handlers = AsyncHelpers::ECHO.handlers(echo: ->(message, _) { message }, fail: ->(message, _) { message })
    core = ConnectRPC::Server.new(
      services: [AsyncHelpers::ECHO::SERVICE, ConnectRPC::Service.new(name: method.service, rpcs: [method])],
      binding: ConnectRPC::Bindings::GoogleProtobuf.new, protocol: %i[connect grpc grpc_web],
      handlers: handlers.merge(method.path => ->(_message, output, _context) { on_watch.call(output) })
    )
    writes = []
    on_server_connection { |connection| record_writes(connection, writes) }
    with_writes_host(core) do |port|
      client = keepalive_client(task, port, **)
      yield client, writes
    ensure
      close_keepalive_client(client)
    end
  end

  def record_writes(connection, writes)
    names = { Protocol::HTTP2::HeadersFrame => :headers, Protocol::HTTP2::DataFrame => :data }
    engine_probe(connection).on_write do |frames|
      seen = frames.select { |frame| names.key?(frame.class) }
      writes << seen.map { |frame| [names.fetch(frame.class), frame.end_stream?] } if seen.any?
    end
  end

  def message(name) = AsyncHelpers::MESSAGE.new(name: name)

  def call(client, path, body, content_type)
    headers = Protocol::HTTP::Headers[[["content-type", content_type], %w[te trailers]]]
    client.connection.call(Protocol::HTTP::Request.new("http", "127.0.0.1", "POST", path, "HTTP/2", headers,
                                                       Protocol::HTTP::Body::Buffered.wrap(body)))
  end

  def read_all(response) = response.body.each.to_a.join

  head = [:headers, false]
  content = [:data, false]
  {
    "application/proto" => [[head, [:data, true]]],
    "application/grpc" => [[head, content, [:headers, true]]],
    # The trailers are content there, after the message.
    "application/grpc-web+proto" => [[head, content], [[:data, true]]]
  }.each do |content_type, expected|
    it "puts a unary #{content_type} response into #{expected.size == 1 ? 'one write' : 'two writes'}" do
      reactor do |task|
        with_writes(task) do |client, writes|
          unary = content_type == "application/proto"
          response = call(client, echo, unary ? encoded("page") : enveloped("page"), content_type)
          expect(response.status).to eq(200)
          expect(read_all(response)).to start_with(unary ? encoded("page") : enveloped("page"))
          expect(response.headers.to_h["grpc-status"]).to eq(["0"]) if content_type == "application/grpc"
          expect(writes).to eq(expected)
        end
      end
    end
  end

  # What a peer sees first must not depend on when the handler ends.
  it "delivers a message before the end of a handler that waits after it, and the last one with the end" do
    reactor do |task|
      resume = Async::Queue.new
      handler = lambda do |output|
        output.send_message(message("first"))
        resume.dequeue
        output.send_message(message("last"))
      end
      with_writes(task, handler) do |client, writes|
        response = call(client, watch, enveloped("go"), "application/grpc")
        expect(task.with_timeout(2) { response.body.read }).to eq(enveloped("first"))
        expect(writes).to eq([[head], [content]])
        resume.enqueue(true)
        expect(read_all(response)).to eq(enveloped("last"))
        expect(response.headers.to_h["grpc-status"]).to eq(["0"])
        expect(writes.drop(2)).to eq([[content, [:headers, true]]])
      end
    end
  end

  it "delivers a message before the error of a handler that fails after it" do
    reactor do |task|
      handler = lambda do |output|
        output.send_message(message("first"))
        raise ConnectRPC::Error.new(:aborted, "failed later")
      end
      with_writes(task, handler) do |client, _|
        response = call(client, watch, enveloped("go"), "application/grpc")
        expect(read_all(response)).to eq(enveloped("first"))
        expect(response.headers.to_h.values_at("grpc-status", "grpc-message")).to eq([["10"], ["failed later"]])
      end
    end
  end

  it "sends what fits at once, and the end with the last content, to a peer with little credit" do
    reactor do |task|
      with_writes(task, settings: { KeepaliveClient::INITIAL_WINDOW_SIZE => 3 }) do |client, writes|
        id = client.connection.next_stream_id
        raw_headers(client, id, [[":method", "POST"], [":scheme", "http"], [":authority", "127.0.0.1"],
                                 [":path", echo], %w[content-type application/grpc], %w[te trailers]])
        raw_data(client, id, enveloped("page"), end_stream: true)
        wait_until(task, "the head and the content that fits") { writes.size == 1 }
        expect(writes).to eq([[head, content]])
        ping_through(task, client, "credit00")
        expect([client.wire.headers[id], client.wire.data_bytes[id]]).to eq([1, 3])
        raw_window_update(client, id, 100)
        wait_until(task, "the trailers") { client.wire.headers[id] == 2 }
        expect(client.wire.data_bytes[id]).to eq(enveloped("page").bytesize)
        expect(writes.drop(1)).to eq([[content, [:headers, true]]])
      end
    end
  end
end
