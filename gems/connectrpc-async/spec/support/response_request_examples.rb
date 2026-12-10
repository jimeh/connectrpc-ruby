# frozen_string_literal: true

require "protocol/http/body/writable"
require_relative "../../../../spec/support/lifecycle_recorder"

# Servers, clients and raw h2c requests for the response start and request end
# examples. Requires generation/streaming_connect on the load path and
# ThreadedStreamHelpers. The Falcon bundle loads this file too.
module ResponseRequestHelpers
  def recorder = @recorder ||= LifecycleRecorder.new
  def mixed(name) = ThreadedStreamHelpers::MIXED.const_get(name)
  def web_protocols = %i[connect grpc grpc_web]

  def chat_echo = ->(duplex, _) { duplex.each { |message| duplex.send_message(message) } }

  def collect_all
    lambda do |reader, _|
      names = []
      reader.each { |message| names << message.name } # rubocop:disable Style/MapIntoArray -- RequestReader has block-only each.
      item(names.join(","))
    end
  end

  def target(lookup: ->(message, _) { message }, watch: nil, collect: collect_all, chat: chat_echo,
             protocol: :auto, **)
    watch ||= ->(message, writer, _) { 2.times { writer.send_message(message) } }
    handlers = ThreadedStreamHelpers::MIXED.handlers(lookup: lookup, watch: watch, collect: collect, chat: chat)
    ConnectRPC::Server.new(services: [mixed(:SERVICE)], binding: ThreadedStreamHelpers::BINDING, protocol: protocol,
                           instrumentation: recorder.instrumentation, handlers: handlers, **)
  end

  def typed(transport, origin, **)
    mixed_client(transport, origin, instrumentation: recorder.instrumentation, **)
  end

  # A raw h2c request; returns [status, headers, body].
  def raw(origin, path, headers:, body: nil, method: "POST")
    uri = URI(origin)
    socket = IO::Endpoint.tcp(uri.hostname, uri.port).connect
    connection = Async::HTTP::Protocol::HTTP2.client(socket)
    response = connection.call(Protocol::HTTP::Request[method, path, headers, body && [body],
                                                       scheme: "http", authority: uri.authority])
    [response.status, response.headers.to_h, response.read]
  ensure
    response&.close
    connection&.close
    AsyncHelpers::INTERNAL.raw_close(socket) if socket
  end

  def code_of
    yield
    nil
  rescue ConnectRPC::Error => e
    e.code
  end

  # Waits for each named role's call to finish, then compares whole traces.
  def expect_traces(server: nil, client: nil)
    recorder.await(:server) if server
    recorder.await(:client) if client
    expect(recorder.trace(:server)).to eq(server) if server
    expect(recorder.trace(:client)).to eq(client) if client
    expect(recorder.offsets_valid?).to be(true)
    expect(recorder.errors).to be_empty
  end

  # Sends two messages in lockstep with their echoes, then closes and drains.
  def lockstep(duplex, replies)
    %w[a b].each do |name|
      duplex.send_message(item(name))
      replies << duplex.receive.name
    end
    duplex.close_send
    replies << duplex.receive
  end

  def upload(writer, close: true)
    %w[a b].each { |name| writer.send_message(item(name)) }
    writer.close_send if close
  end

  # A server stream's reply names; the stream call itself returns nil.
  def watched(client, **)
    names = []
    client.watch(item("q"), **) { |reader| reader.each { |message| names << message.name } }
    names
  end
end

# Server fire points and client fire points over HTTP/2. The including group
# defines `serving(server, **) { |origin, transport, task| }`, which serves
# `server` on a native h2c host and yields an Async Transport to it.
RSpec.shared_examples "response start and request end over native h2c" do
  include ResponseRequestHelpers

  describe "Connect and gRPC with the Async Transport" do
    it "orders Connect unary POST success on both roles, with no request end" do
      serving(target) do |origin, transport|
        expect(typed(transport, origin).lookup(item("q")).message.name).to eq("q")
        expect_traces(server: LifecycleRecorder::UNARY_SERVER, client: LifecycleRecorder::UNARY_CLIENT)
      end
    end

    it "orders Connect unary GET success on both roles, with no request end" do
      serving(target) do |origin, transport|
        expect(typed(transport, origin, use_get: true).lookup(item("q")).message.name).to eq("q")
        expect_traces(server: LifecycleRecorder::UNARY_SERVER, client: LifecycleRecorder::UNARY_CLIENT)
      end
    end

    it "starts a Connect unary error response once on both roles" do
      serving(target(lookup: ->(*) { raise ConnectRPC::Error.new(:not_found, "missing") })) do |origin, transport|
        expect(code_of { typed(transport, origin).lookup(item("q")) }).to eq("not_found")
        expect_traces(server: [[:start], [:received], [:response_started, 404], [:processing], [:finished]],
                      client: [[:start], [:sent], [:response_started, 404], [:processing], [:finished]])
      end
    end

    [["POST", "text/plain", 415], ["PUT", "application/proto", 405]].each do |verb, media, status|
      it "starts a Connect unary #{status} rejection once" do
        serving(target) do |origin|
          expect(raw(origin, mixed(:LOOKUP).path, method: verb, headers: { "content-type" => media }, body: "x").first)
            .to eq(status)
          expect_traces(server: [[:start], [:response_started, status], [:processing], [:finished]])
        end
      end
    end

    it "orders a Connect server stream and its implicit close" do
      serving(target) do |origin, transport|
        expect(watched(typed(transport, origin))).to eq(%w[q q])
        expect_traces(server: LifecycleRecorder::SS_SERVER, client: LifecycleRecorder::SS_CLIENT)
      end
    end

    [true, false].each do |close|
      it "ends a Connect client stream at #{close ? "the application's" : "core's"} close before the response" do
        serving(target) do |origin, transport|
          expect(typed(transport, origin).collect { |writer| upload(writer, close: close) }.message.name).to eq("a,b")
          expect_traces(server: LifecycleRecorder::CS_SERVER, client: LifecycleRecorder::CS_CLIENT)
        end
      end
    end

    %i[connect grpc].each do |protocol|
      it "orders a #{protocol} bidi stream ended by the client's explicit close" do
        serving(target) do |origin, transport|
          replies = []
          typed(transport, origin, protocol: protocol).chat { |duplex| lockstep(duplex, replies) }
          expect(replies).to eq(["a", "b", nil])
          expect_traces(server: LifecycleRecorder::BIDI_SERVER, client: LifecycleRecorder::BIDI_CLIENT)
        end
      end
    end

    it "ends gRPC unary at the implicit close and request_complete?" do
      serving(target) do |origin, transport|
        expect(typed(transport, origin, protocol: :grpc).lookup(item("q")).message.name).to eq("q")
        expect_traces(server: LifecycleRecorder::SINGLE_SERVER, client: LifecycleRecorder::SINGLE_CLIENT)
      end
    end

    it "ends a gRPC server stream at the implicit close and request_complete?" do
      serving(target) do |origin, transport|
        expect(watched(typed(transport, origin, protocol: :grpc))).to eq(%w[q q])
        expect_traces(server: LifecycleRecorder::SS_SERVER, client: LifecycleRecorder::SS_CLIENT)
      end
    end

    it "ends a gRPC client stream at the client's close and the handler's EOF read" do
      serving(target) do |origin, transport|
        expect(typed(transport, origin, protocol: :grpc).collect { |writer| upload(writer) }.message.name)
          .to eq("a,b")
        expect_traces(server: LifecycleRecorder::CS_SERVER, client: LifecycleRecorder::CS_CLIENT)
      end
    end

    it "keeps an abandoned server stream's request end, which its close fired first" do
      serving(target(watch: ->(message, writer, _) { 3.times { writer.send_message(message) } })) do |origin, transport|
        typed(transport, origin).watch(item("q")) do |reader|
          reader.receive
          reader.abandon
        end
        expect_traces(client: [[:start], [:sent], [:request_ended], [:response_started, 200], [:received],
                               [:processing], [:finished]])
      end
    end

    it "starts a non-200 Connect stream head before validating it" do
      echo = ->(message, _) { message }
      unrelated = ConnectRPC::Server.new(services: [AsyncHelpers::ECHO::SERVICE], binding: ThreadedStreamHelpers::BINDING,
                                         handlers: AsyncHelpers::ECHO.handlers(echo: echo, fail: echo))
      serving(unrelated) do |origin, transport|
        expect(code_of { watched(typed(transport, origin)) }).to eq("unimplemented")
        expect_traces(client: [[:start], [:sent], [:request_ended], [:response_started, 404], [:processing],
                               [:finished]])
        expect(recorder.calls(:server)).to eq(0)
      end
    end

    it "starts the client response when core recovers the server's error after a send failure" do
      refuse = ->(*) { raise ConnectRPC::Error.new(:not_found, "early") }
      serving(target(collect: refuse)) do |origin, transport|
        code = code_of do
          typed(transport, origin).collect do |writer|
            10_000.times { writer.send_message(item("x" * 1024)) }
          end
        end
        expect(code).to eq("not_found")
        recorder.await(:client)
        # The application never read; the recovered error's head is the only read.
        expect(recorder.squeezed(:client)).to eq([[:start], [:sent], [:response_started, 200], [:processing],
                                                  [:finished]])
        expect(recorder.errors).to be_empty
      end
    end
  end

  describe "gRPC-Web" do
    let(:media) { { "content-type" => "application/grpc-web+proto" } }

    it "ends a streamed unary request at the tail check and starts the response before the reply" do
      serving(target(protocol: web_protocols)) do |origin|
        status, _, body = raw(origin, mixed(:LOOKUP).path, headers: media, body: envelope(item("q")))
        expect(status).to eq(200)
        expect(body).to include("grpc-status: 0")
        expect_traces(server: LifecycleRecorder::SINGLE_SERVER)
      end
    end

    it "ends a server-streaming request at the tail check and starts the response once" do
      serving(target(protocol: web_protocols)) do |origin|
        status, _, body = raw(origin, mixed(:WATCH).path, headers: media, body: envelope(item("q")))
        expect(status).to eq(200)
        expect(body).to include("grpc-status: 0")
        expect_traces(server: LifecycleRecorder::SS_SERVER)
      end
    end

    it "starts only the fallback head of a head core rejected, before the held processing result" do
      oversized = lambda do |message, writer, context|
        context.response_metadata["x-large"] = ["x" * 70_000]
        writer.send_message(message)
      end
      serving(target(protocol: web_protocols, watch: oversized)) do |origin|
        status, headers, = raw(origin, mixed(:WATCH).path, headers: media, body: envelope(item("q")))
        expect(status).to eq(200)
        expect(headers).not_to include("x-large")
        expect_traces(server: [[:start], [:received], [:request_ended], [:response_started, 200], [:processing],
                               [:finished]])
      end
    end

    it "starts a preflight rejection with the returned status" do
      serving(target(protocol: web_protocols)) do |origin|
        expect(raw(origin, mixed(:LOOKUP).path, method: "PUT", headers: media, body: "").first).to eq(405)
        expect_traces(server: [[:start], [:response_started, 405], [:processing], [:finished]])
      end
    end

    it "starts no lifecycle for a CORS preflight" do
      cors = ConnectRPC::GRPCWebCORS.new(origins: ["https://app.example"])
      serving(target(protocol: web_protocols, cors: cors)) do |origin|
        preflight = { "origin" => "https://app.example", "access-control-request-method" => "POST" }
        status, headers, = raw(origin, mixed(:LOOKUP).path, method: "OPTIONS", headers: preflight)
        expect(status).to eq(204)
        expect(headers["access-control-allow-origin"]).to eq(["https://app.example"])
        expect(recorder).to be_empty
        # A later call's whole trace shows the preflight left nothing behind.
        expect(raw(origin, mixed(:LOOKUP).path, headers: media, body: envelope(item("q"))).first).to eq(200)
        expect_traces(server: LifecycleRecorder::SINGLE_SERVER)
        expect(recorder.calls(:server)).to eq(1)
      end
    end
  end

  describe "native preflight rejections on the host's handle" do
    connect = "application/connect+proto"
    {
      "call_stream's 415 on a server without Connect" => [{ protocol: :grpc }, "POST", :WATCH, connect, 415],
      "call_stream's 405 for a non-POST stream" => [{}, "PUT", :WATCH, connect, 405],
      "call_grpc's 415 on a server without gRPC" => [{ protocol: :connect }, "POST", :LOOKUP, "application/grpc", 415],
      "call_grpc's 405 for a non-POST call" => [{}, "PUT", :LOOKUP, "application/grpc", 405]
    }.each do |label, (options, verb, rpc, content_type, status)|
      # The rejection returns before processing begins, so no processing result.
      it "starts #{label} once" do
        serving(target(**options)) do |origin|
          expect(raw(origin, mixed(rpc).path, method: verb, headers: { "content-type" => content_type },
                                              body: envelope(item("q"))).first).to eq(status)
          expect_traces(server: [[:start], [:response_started, status], [:finished]])
        end
      end
    end
  end

  describe "absence" do
    it "starts no client response for a bidi call abandoned before reading the head" do
      serving(target) do |origin, transport|
        typed(transport, origin).chat do |duplex|
          duplex.send_message(item("a"))
          duplex.abandon
        end
        expect_traces(client: [[:start], [:sent], [:processing], [:finished]])
      end
    end

    it "ends no request on either role when the server ends a bidi call before the client closes" do
      serving(target(chat: ->(duplex, _) { duplex.send_message(duplex.receive) })) do |origin, transport|
        replies = []
        typed(transport, origin).chat do |duplex|
          duplex.send_message(item("a"))
          replies << duplex.receive.name << duplex.receive
          duplex.close_send
        end
        expect(replies).to eq(["a", nil])
        expect_traces(server: [[:start], [:received], [:response_started, 200], [:sent], [:processing], [:finished]],
                      client: [[:start], [:sent], [:response_started, 200], [:received], [:processing], [:finished]])
      end
    end

    it "ends no client request when the transport's close raises" do
      serving(target) do |origin, transport|
        failure = nil
        typed(transport, origin).chat do |duplex|
          duplex.send_message(item("a"))
          duplex.receive
          # A forced transport close retires the open exchange beneath core.
          transport.close(grace: 0)
          failure = code_of { duplex.close_send }
          duplex.abandon
        end
        expect(failure).to eq("unavailable")
        expect_traces(client: [[:start], [:sent], [:response_started, 200], [:received], [:processing], [:finished]])
      end
    end

    it "ends no server request for a client-stream handler that stops before EOF" do
      serving(target(collect: ->(reader, _) { reader.receive })) do |origin, transport|
        response = typed(transport, origin).collect do |writer|
          writer.send_message(item("a"))
          writer.close_send
        end
        expect(response.message.name).to eq("a")
        expect_traces(server: [[:start], [:received], [:response_started, 200], [:sent], [:processing], [:finished]],
                      client: [[:start], [:sent], [:request_ended], [:response_started, 200], [:received],
                               [:processing], [:finished]])
      end
    end

    [Protocol::HTTP2::Error::CANCEL, Protocol::HTTP2::Error::NO_ERROR].each do |code|
      it "ends no server request when the peer resets an upload (code #{code}), whose input raises" do
        reads = Thread::Queue.new
        reading = lambda do |reader, _|
          reads << reader.receive.name
          begin
            reads << [:returned, reader.receive]
          rescue StandardError => e
            reads << [:raised, e]
            raise
          end
          item("unreachable")
        end
        serving(target(collect: reading)) do |origin, _, task|
          uri = URI(origin)
          socket = IO::Endpoint.tcp(uri.hostname, uri.port).connect
          connection = AsyncHelpers::INTERNAL::ClientConnection.new(IO::Stream(socket))
          connection.send_connection_preface(AsyncHelpers::INTERNAL.settings(128))
          connection.read_in_background(parent: task)
          body = Protocol::HTTP::Body::Writable.new
          response = connection.create_response
          connection.write_request(response, Protocol::HTTP::Request[
            "POST", mixed(:COLLECT).path, { "content-type" => "application/connect+proto" }, body,
            scheme: "http", authority: uri.authority
          ])
          body.write(envelope(item("a")))
          expect(reads.pop(timeout: 5)).to eq("a")
          response.stream.send_reset_stream(code)
          outcome, value = reads.pop(timeout: 5)
          expect(outcome).to eq(:raised), "the second read returned #{value.inspect} instead of raising"
          # Core still renders the error terminal, and the host's publication
          # accepts its head locally after the reset.
          expect_traces(server: [[:start], [:received], [:response_started, 200], [:processing], [:finished]])
        ensure
          body&.close
          connection&.close
          AsyncHelpers::INTERNAL.raw_close(socket) if socket
        end
      end
    end
  end
end
