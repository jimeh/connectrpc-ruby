# frozen_string_literal: true

require_relative "../../../spec/support/lifecycle_recorder"

RSpec.describe "Testing transport response start and request end" do
  let(:binding) { ConnectRPC::Bindings::GoogleProtobuf.new }
  let(:service) { Example::V1::EchoService }
  let(:type) { Example::V1::EchoMessage }
  let(:recorder) { LifecycleRecorder.new }
  let(:origin) { "https://app.example" }
  let(:server) do
    handler = lambda do |request, context|
      case request.name
      when "fail" then raise ConnectRPC::Error.new(:not_found, "missing")
      # Exceeds the gRPC field block, so core rejects the application head.
      when "large" then context.response_metadata["x-large"] = "x" * 70_000
      end
      request
    end
    ConnectRPC::Server.new(services: [service::SERVICE], binding: binding, status_codec: binding,
                           protocol: %i[connect grpc_web], cors: ConnectRPC::GRPCWebCORS.new(origins: [origin]),
                           handlers: service.handlers(echo: handler, fail: handler),
                           instrumentation: recorder.instrumentation)
  end
  let(:transport) { ConnectRPC::Testing::Transport.new(server: server) }

  def client(**)
    core = ConnectRPC::Client.new(base_url: "https://example.invalid", binding: binding, transport: transport,
                                  instrumentation: recorder.instrumentation, **)
    service::Client.new(client: core)
  end

  def send_raw(http_method: "POST", body: "".b, **headers)
    transport.call(ConnectRPC::TransportRequest.new(url: URI("https://example.invalid#{service::ECHO.path}"),
                                                    http_method: http_method, headers: headers, body: body,
                                                    response_limit: 1 << 20, deadline: nil))
  end

  def web_frame(name)
    bytes = type.encode(type.new(name: name))
    [0, bytes.bytesize].pack("CN") + bytes
  end

  def web(name) = send_raw(body: web_frame(name), "content-type" => ["application/grpc-web"])

  # The role's one call's whole trace.
  def expect_trace(role, trace)
    recorder.await(role)
    expect(recorder.calls(role)).to eq(1)
    expect(recorder.trace(role)).to eq(trace)
    expect(recorder.offsets_valid?).to be(true)
    expect(recorder.errors).to be_empty
  end

  describe "Connect unary" do
    { "POST" => false, "GET" => true }.each do |verb, use_get|
      it "starts each role's #{verb} success response once, before its message, and never ends the request" do
        message = type.new(name: "connect")
        expect(client(use_get: use_get).echo(message).message).to eq(message)
        expect_trace(:server, [[:start], [:received], [:response_started, 200], [:sent],
                               [:processing], [:finished]])
        expect_trace(:client, [[:start], [:sent], [:response_started, 200], [:received],
                               [:processing], [:finished]])
      end
    end

    it "starts each role's error response with its status" do
      expect { client.fail(type.new(name: "fail")) }
        .to raise_error(ConnectRPC::Error) { |error| expect(error.code).to eq("not_found") }
      expect_trace(:server, [[:start], [:received], [:response_started, 404], [:processing], [:finished]])
      expect_trace(:client, [[:start], [:sent], [:response_started, 404], [:processing], [:finished]])
    end

    [["POST", "text/plain", 415], ["PUT", "application/proto", 405]].each do |verb, media, status|
      it "starts a #{status} rejection response once" do
        expect(send_raw(http_method: verb, body: "x", "content-type" => [media]).status).to eq(status)
        expect_trace(:server, [[:start], [:response_started, status], [:processing], [:finished]])
      end
    end
  end

  describe "buffered gRPC-Web unary" do
    it "ends the request at the tail check, then starts the response before its message" do
      response = web("web")
      expect([response.status, response.body]).to match([200, start_with(web_frame("web"))])
      expect(response.body).to include("grpc-status: 0\r\n")
      expect_trace(:server, [[:start], [:received], [:request_ended], [:response_started, 200], [:sent],
                             [:processing], [:finished]])
    end

    it "delivers processing_finished before the response start of a handler error" do
      response = web("fail")
      expect([response.status, response.body]).to match([200, include("grpc-status: 5\r\n")])
      expect_trace(:server, [[:start], [:received], [:request_ended], [:processing],
                             [:response_started, 200], [:finished]])
    end

    it "starts only the fallback head of a head core rejected" do
      response = web("large")
      expect(response.headers).not_to have_key("x-large")
      expect([response.status, response.body]).to match([200, include("grpc-status: 8\r\n")])
      expect_trace(:server, [[:start], [:received], [:request_ended], [:processing],
                             [:response_started, 200], [:finished]])
    end

    it "starts a preflight rejection with the returned status before processing_finished" do
      response = send_raw(http_method: "PUT", body: web_frame("put"), "content-type" => ["application/grpc-web"],
                          "origin" => [origin])
      expect([response.status, response.headers["access-control-allow-origin"]]).to eq([405, [origin]])
      expect_trace(:server, [[:start], [:response_started, 405], [:processing], [:finished]])
    end
  end
end
