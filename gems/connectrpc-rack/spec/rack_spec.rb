# frozen_string_literal: true

require "connectrpc/rack"
require "rack/lint"
require "rack/mock"
require "stringio"
require_relative "../../../examples/echo_schema"

RSpec.describe ConnectRPC::Rack do
  let(:binding) { EchoExample::BINDING }
  let(:method) { EchoExample::ECHO }
  let(:message) { EchoExample::Message.new(name: "hello") }
  let(:handler) do
    lambda do |request, context|
      context.response_metadata["x-request"] = context.request_metadata["x-request"] || ["absent"]
      context.response_metadata["x-repeat"] = ["one,two", "three"]
      context.response_trailers["x-tail"] = %w[four five]
      request
    end
  end
  let(:server) do
    ConnectRPC::Server.new(services: [EchoExample::SERVICE], binding: binding, handlers: { method.path => handler })
  end
  let(:app) { described_class.new(->(_) { [202, { "content-type" => "text/plain" }, ["downstream"]] }, server: server) }

  def request(body: nil, codec: :proto, **env)
    body ||= binding.encode(message, type: EchoExample::Message, codec: codec)
    environment = Rack::MockRequest.env_for(method.path, method: "POST", input: body,
                                                         "CONTENT_TYPE" => ConnectRPC::Protocol::CONTENT_TYPES.fetch(codec))
    environment.merge!(env.transform_keys(&:to_s))
    status, headers, chunks = Rack::Lint.new(app).call(environment)
    bytes = +""
    begin
      chunks.each { |chunk| bytes << chunk }
    ensure
      chunks.close if chunks.respond_to?(:close)
    end
    [status, headers, bytes]
  end

  it "rejects streaming media and declarations before reading Rack input or invoking binding or handlers" do
    rpc = ConnectRPC::ServerStreamMethod.new(service: "rack.Streams", name: "Watch",
                                             request_type: EchoExample::Message, response_type: EchoExample::Message)
    target = ConnectRPC::Server.new(services: [ConnectRPC::Service.new(name: rpc.service, rpcs: [rpc])],
                                    binding: binding, handlers: { rpc.path => ->(*) { raise "handler invoked" } })
    middleware = described_class.new(server: target)
    incoming = StringIO.new("must not read")
    expect(incoming).not_to receive(:read)
    expect(binding).not_to receive(:decode)
    expect(binding).not_to receive(:encode)
    { "application/connect+proto" => 415, "application/proto" => 501,
      "application/grpc" => 415, "application/grpc+proto" => 415, "application/grpc+json" => 415 }
      .each do |media, status|
      env = Rack::MockRequest.env_for(rpc.path, method: "POST", "CONTENT_TYPE" => media)
      env["rack.input"] = incoming
      expect(middleware.call(env).first).to eq(status)
    end
  end

  it "loads middleware exclusively from the optional package" do
    owner = Gem.loaded_specs.fetch("connectrpc-rack")
    expect(owner.full_gem_path).to eq(File.expand_path("..", __dir__))
    source = File.join(owner.full_gem_path, "lib/connectrpc/rack.rb")
    expect(described_class.instance_method(:call).source_location.first).to eq(source)
    expect($LOADED_FEATURES.grep(%r{/connectrpc/rack\.rb$})).to eq([source])
    expect(File).not_to exist(File.expand_path("../../../lib/connectrpc/rack.rb", __dir__))
  end

  it "returns the default downstream 404 for an unrelated path" do
    status, headers, body = described_class.new(server: server).call("PATH_INFO" => "/unrelated")
    expect([status, headers, body]).to eq([404, { "content-type" => "text/plain" }, ["Not found"]])
  end

  %i[proto json].each do |codec|
    it "serves typed #{codec} with separate repeated metadata arrays under Rack::Lint" do
      status, headers, body = request(codec: codec, HTTP_X_REQUEST: "client")
      expect(status).to eq(200)
      expect(binding.decode(body, type: EchoExample::Message, codec: codec)).to eq(message)
      expect(headers).to include("x-repeat" => ["one,two", "three"], "trailer-x-tail" => %w[four five],
                                 "x-request" => ["client"])
    end
  end

  it "routes mounted PATH_INFO and falls through only for unrelated services" do
    expect(request(PATH_INFO: "/unrelated").first).to eq(202)
    expect(request(SCRIPT_NAME: "/rpc").first).to eq(200)
    expect(request(PATH_INFO: "/example.v1.EchoService/Missing").first).to eq(501)
    expect(request(PATH_INFO: "/example.v1.EchoService").first).to eq(501)
  end

  %i[proto json].each do |codec|
    it "forwards raw #{codec} GET query under Rack::Lint without reading POST protocol headers" do
      bytes = binding.encode(message, type: EchoExample::Message, codec: codec)
      query = URI.encode_www_form("connect" => "v1", "base64" => "1", "encoding" => codec.to_s,
                                  "message" => [bytes].pack("m0").tr("+/", "-_").delete("="))
      env = Rack::MockRequest.env_for("#{method.path}?#{query}", method: "GET")
      env["HTTP_X_REQUEST"] = "get"
      status, headers, body = Rack::Lint.new(app).call(env)
      received = +""
      body.each { |chunk| received << chunk }
      body.close if body.respond_to?(:close)
      expect(status).to eq(200)
      expect(binding.decode(received, type: EchoExample::Message, codec: codec)).to eq(message)
      expect(headers).to include("vary" => ["Accept-Encoding"], "x-request" => ["get"],
                                 "trailer-x-tail" => %w[four five])
      expect(request(PATH_INFO: "/unrelated", REQUEST_METHOD: "GET", QUERY_STRING: query).first).to eq(202)
    end
  end

  it "starts mixed safe GET as Connect before Web CORS and retains supplied carrier fields" do
    calls = []
    subscriber = Object.new
    subscriber.define_singleton_method(:start) do |call|
      calls << call
      nil
    end
    target = ConnectRPC::Server.new(services: [EchoExample::SERVICE], binding: binding,
                                    handlers: { method.path => handler }, protocol: %i[connect grpc_web],
                                    cors: ConnectRPC::GRPCWebCORS.new(origins: ["https://allowed.example"]),
                                    instrumentation: ConnectRPC::Instrumentation.new(subscribers: [subscriber]))
    bytes = binding.encode(message, type: EchoExample::Message, codec: :proto)
    query = "encoding=proto&base64=1&message=#{[bytes].pack('m0').tr('+/', '-_').delete('=')}"
    env = Rack::MockRequest.env_for("#{method.path}?#{query}", method: "GET",
                                                               "CONTENT_TYPE" => "application/grpc-web",
                                                               "HTTP_ORIGIN" => "https://denied.example")
    status, headers, body = Rack::Lint.new(described_class.new(server: target)).call(env)
    received = +""
    body.each { |chunk| received << chunk }
    body.close if body.respond_to?(:close)
    expect(status).to eq(200)
    expect(binding.decode(received, type: EchoExample::Message, codec: :proto)).to eq(message)
    expect(calls.map(&:protocol)).to eq([:connect])
    expect(calls.first.carrier["content-type"]).to eq(["application/grpc-web"])
    expect(headers).not_to have_key("access-control-allow-origin")
  end

  it "answers a conflicting gRPC-Web CORS head with a readable CORS-decorated error under Rack::Lint" do
    origin = "https://allowed.example"
    allow(handler).to receive(:call) do |request, context|
      context.response_metadata["access-control-allow-origin"] = ["*"]
      context.response_metadata["x-application"] = ["dropped"]
      request
    end
    target = ConnectRPC::Server.new(services: [EchoExample::SERVICE], binding: binding,
                                    handlers: { method.path => handler }, protocol: :grpc_web,
                                    cors: ConnectRPC::GRPCWebCORS.new(origins: [origin]))
    env = Rack::MockRequest.env_for(method.path, method: "POST", input: [0, 0].pack("CN"),
                                                 "CONTENT_TYPE" => "application/grpc-web", "HTTP_ORIGIN" => origin)
    status, headers, body = Rack::Lint.new(described_class.new(server: target)).call(env)
    received = +""
    body.each { |chunk| received << chunk }
    body.close if body.respond_to?(:close)
    expect(status).to eq(200)
    expect(headers).to include("access-control-allow-origin" => [origin],
                               "content-type" => ["application/grpc-web+proto"])
    expect(headers["access-control-expose-headers"]).to eq(["grpc-status, grpc-message, grpc-status-details-bin"])
    expect(headers).not_to have_key("x-application")
    terminal = "grpc-status: 13\r\ngrpc-message: Conflicting application CORS policy\r\n"
    expect(received).to eq([128, terminal.bytesize].pack("CN") + terminal)
  end

  # Rack serves gRPC-Web unary only, so a kept Context's response fields are
  # all a processing_finished subscriber can still reach after the terminal.
  it "keeps a gRPC-Web unary response unchanged by a processing_finished subscriber under Rack::Lint" do
    retained = nil
    rejected = []
    observer = Object.new
    observer.define_singleton_method(:start) { |_| observer }
    observer.define_singleton_method(:processing_finished) do |_|
      [retained.response_metadata, retained.response_trailers].each do |fields|
        fields["x-late"] = ["late"]
      rescue StandardError => e
        rejected << e
      end
    end
    allow(handler).to receive(:call) do |request, context|
      retained = context
      request
    end
    target = ConnectRPC::Server.new(services: [EchoExample::SERVICE], binding: binding,
                                    handlers: { method.path => handler }, protocol: :grpc_web,
                                    instrumentation: ConnectRPC::Instrumentation.new(subscribers: [observer]))
    payload = binding.encode(message, type: EchoExample::Message, codec: :proto)
    env = Rack::MockRequest.env_for(method.path, method: "POST", input: [0, payload.bytesize].pack("CN") + payload,
                                                 "CONTENT_TYPE" => "application/grpc-web")
    status, headers, body = Rack::Lint.new(described_class.new(server: target)).call(env)
    received = +""
    body.each { |chunk| received << chunk }
    body.close if body.respond_to?(:close)
    expect(status).to eq(200)
    expect(headers).not_to have_key("x-late")
    terminal = "grpc-status: 0\r\n"
    expect(received).to eq([0, payload.bytesize].pack("CN") + payload + [128, terminal.bytesize].pack("CN") + terminal)
    expect(rejected.map(&:class)).to eq([FrozenError, FrozenError])
  end

  it "uses a bare 405 with Allow for unsupported verbs" do
    status, headers, body = request(REQUEST_METHOD: "PUT", CONTENT_LENGTH: "0")
    expect([status, headers["allow"], body]).to eq([405, ["GET, POST"], ""])
  end

  ["", "text/plain", "application/connect+proto", "application/grpc", "application/grpc-web+proto",
   "application/json; charset=latin1"].each do |type|
    it "rejects #{type.inspect} with bare 415 and Accept-Post" do
      status, headers, body = request(CONTENT_TYPE: type)
      expect(status).to eq(415)
      expect(headers["accept-post"]).to eq(["application/proto, application/json"])
      expect(body).to eq("")
    end
  end

  it "accepts JSON utf-8 charset and optional protocol version" do
    expect(request(codec: :json, CONTENT_TYPE: "application/json; charset=utf-8",
                   HTTP_CONNECT_PROTOCOL_VERSION: "1").first).to eq(200)
  end

  [{ HTTP_CONNECT_PROTOCOL_VERSION: "2" }, { HTTP_CONNECT_TIMEOUT_MS: "0" }, { HTTP_CONNECT_TIMEOUT_MS: "-1" },
   { HTTP_CONNECT_TIMEOUT_MS: "1.0" }, { HTTP_CONNECT_TIMEOUT_MS: "10000000000" }].each do |env|
    it "rejects invalid protocol headers #{env}" do
      status, _headers, body = request(**env)
      expect(status).to eq(400)
      expect(JSON.parse(body)["code"]).to eq("invalid_argument")
    end
  end

  it "rejects unsupported compression with a safe supported-encoding message" do
    status, _headers, body = request(HTTP_CONTENT_ENCODING: "gzip")
    expect(status).to eq(501)
    expect(JSON.parse(body)).to include("code" => "unimplemented", "message" => /identity/)
  end

  %w[Identity IDENTITY].each do |encoding|
    it "accepts case-insensitive #{encoding} request encoding" do
      expect(request(HTTP_CONTENT_ENCODING: encoding).first).to eq(200)
    end
  end

  it "filters HTTP fields outside the metadata contract while preserving adjacent valid fields" do
    allow(handler).to receive(:call) do |value, context|
      expect(context.request_metadata.to_h).to include("x-request" => ["client"], "x-valid" => ["one,two"])
      %w[user-agent x-tab legal! x-injection x-null].each do |key|
        expect(context.request_metadata[key]).to be_nil
      end
      value
    end
    status, = request(HTTP_USER_AGENT: "caf\xff".b, HTTP_X_TAB: "a\tb", "HTTP_LEGAL!" => "value",
                      HTTP_X_REQUEST: "client", HTTP_X_VALID: "one,two",
                      HTTP_X_INJECTION: "bad\r\nfield: value", HTTP_X_NULL: "bad\x00")
    expect(status).to eq(200)
  end

  [[:proto, "\xff".b], [:json, "{"]].each do |codec, body|
    it "returns invalid_argument for malformed #{codec}" do
      status, _headers, bytes = request(codec: codec, body: body)
      expect(status).to eq(400)
      expect(JSON.parse(bytes)["code"]).to eq("invalid_argument")
    end
  end

  it "returns safe generic internal errors for unexpected application exceptions" do
    [RuntimeError, ArgumentError, ConnectRPC::CodecError].each do |exception|
      allow(handler).to receive(:call).and_raise(exception, "secret database password")
      status, _headers, body = request
      expect(status).to eq(500)
      expect(JSON.parse(body)).to include("code" => "internal", "message" => "Internal error")
      expect(body).not_to include("secret")
    end
  end

  it "writes unexpected exceptions to rack.errors by default and leaves deliberate errors out" do
    errors = StringIO.new
    allow(handler).to receive(:call).and_raise(RuntimeError, "database unavailable")
    status, _headers, body = request("rack.errors" => errors)
    expect(status).to eq(500)
    expect(JSON.parse(body)).to include("code" => "internal", "message" => "Internal error")
    expect(errors.string).to start_with("[connectrpc.rack] #{method.path}: ")
    expect(errors.string).to include("database unavailable (RuntimeError)", "rack_spec.rb")

    deliberate = StringIO.new
    allow(handler).to receive(:call).and_raise(ConnectRPC::Error.new(:not_found, "missing"))
    expect(request("rack.errors" => deliberate).first).to eq(404)
    expect(deliberate.string).to be_empty
  end

  it "keeps rack.errors reporting alongside a server on_error hook" do
    reports = []
    errors = StringIO.new
    allow(handler).to receive(:call).and_raise(RuntimeError, "database unavailable")
    target = ConnectRPC::Server.new(services: [EchoExample::SERVICE], binding: binding,
                                    handlers: { method.path => handler }, on_error: ->(error) { reports << error })
    env = Rack::MockRequest.env_for(method.path, method: "POST", input: "{}", "CONTENT_TYPE" => "application/json",
                                                 "rack.errors" => errors)
    expect(described_class.new(server: target).call(env).first).to eq(500)
    expect(reports.map(&:message)).to eq(["database unavailable"])
    expect(errors.string).to include("database unavailable (RuntimeError)")
  end

  it "frames RPC responses with content-length with and without instrumentation" do
    subscriber = Object.new
    subscriber.define_singleton_method(:start) { |_call| self }
    instrumentation = ConnectRPC::Instrumentation.new(subscribers: [subscriber])
    [nil, instrumentation].each do |observed|
      target = ConnectRPC::Server.new(services: [EchoExample::SERVICE], binding: binding,
                                      handlers: { method.path => handler }, instrumentation: observed)
      env = Rack::MockRequest.env_for(method.path, method: "POST", input: '{"name":"framed"}',
                                                   "CONTENT_TYPE" => "application/json")
      status, headers, body = Rack::Lint.new(described_class.new(server: target)).call(env)
      bytes = +""
      body.each { |chunk| bytes << chunk }
      body.close
      expect([status, headers["content-length"]]).to eq([200, bytes.bytesize.to_s])
    end
  end

  it "preserves deliberate typed errors, metadata and trailers" do
    detail = ConnectRPC::ErrorDetail.new(type: "example.v1.EchoMessage", value: message.to_proto)
    error = ConnectRPC::Error.new(:permission_denied, "deliberate", details: [detail],
                                                                    metadata: { "x-error" => %w[a b] },
                                                                    trailers: { "x-end" => %w[c d] })
    allow(handler).to receive(:call).and_raise(error)
    status, headers, body = request
    expect(status).to eq(403)
    expect(headers).to include("x-error" => %w[a b], "trailer-x-end" => %w[c d])
    expect(JSON.parse(body)).to include("code" => "permission_denied", "message" => "deliberate",
                                        "details" => [detail.to_h])
  end

  it "creates independent contexts for a reusable handler" do
    expect(request(HTTP_X_REQUEST: "first")[1]["x-request"]).to eq(["first"])
    expect(request[1]["x-request"]).to eq(["absent"])
  end

  it "exposes cooperative expiry and checks after handlers finish" do
    now = 0.0
    allow(Process).to receive(:clock_gettime).with(Process::CLOCK_MONOTONIC) { now }
    allow(handler).to receive(:call) do |request, context|
      expect(context.cancelled?).to be(false)
      now = 0.02
      expect(context.cancelled?).to be(true)
      request
    end
    status, _headers, body = request(HTTP_CONNECT_TIMEOUT_MS: "10")
    expect(status).to eq(504)
    expect(JSON.parse(body)["code"]).to eq("deadline_exceeded")
  end

  # env["connectrpc.cancellation"] is the host SPI for a server that can see
  # its client leave, such as Falcon's Rack fallback.
  describe "with a host cancellation token in env" do
    let(:outcomes) { [] }
    let(:server) do
      observer = Object.new
      observer.define_singleton_method(:start) { |_call| observer }
      recorded = outcomes
      observer.define_singleton_method(:processing_finished) { |outcome| recorded << outcome.code }
      ConnectRPC::Server.new(services: [EchoExample::SERVICE], binding: binding, handlers: { method.path => handler },
                             instrumentation: ConnectRPC::Instrumentation.new(subscribers: [observer]))
    end

    it "finishes canceled without invoking the handler when the token is already cancelled" do
      source = ConnectRPC::CancellationSource.new
      source.cancel
      expect(handler).not_to receive(:call)
      status, _headers, body = request("connectrpc.cancellation" => source.token)
      expect(status).to eq(499)
      expect(JSON.parse(body)["code"]).to eq("canceled")
      expect(outcomes).to eq(["canceled"])
    end

    it "cancels the handler's Context when the host cancels the token mid-call" do
      source = ConnectRPC::CancellationSource.new
      observed = []
      allow(handler).to receive(:call) do |request, context|
        context.on_cancel { observed << :listener }
        observed << context.cancelled?
        source.cancel
        observed << context.cancellation_reason
        request
      end
      status, _headers, body = request("connectrpc.cancellation" => source.token)
      expect(observed).to eq([false, :listener, :canceled])
      expect(status).to eq(499)
      expect(JSON.parse(body)["code"]).to eq("canceled")
      expect(outcomes).to eq(["canceled"])
    end

    it "passes no token without the key and leaves the call unaffected" do
      expect(server).to receive(:call).with(hash_including(cancellation: nil)).and_call_original
      expect(request.first).to eq(200)
      expect(outcomes).to eq(["OK"])
    end
  end
end
