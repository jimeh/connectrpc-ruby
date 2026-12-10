# frozen_string_literal: true

require "net/http"
require_relative "../../../examples/echo_schema"
require_relative "../../../examples/localhost"
require_relative "../../../spec/support/lifecycle_recorder"

RSpec.describe "Rack server response start and request end over rackup/WEBrick" do
  let(:recorder) { LifecycleRecorder.new }
  let(:origin) { "https://app.example" }

  around do |example|
    handler = lambda do |request, context|
      case request.name
      when "fail" then raise ConnectRPC::Error.new(:not_found, "missing")
      # Exceeds the gRPC field block, so core rejects the application head.
      when "large" then context.response_metadata["x-large"] = "x" * 70_000
      end
      request
    end
    server = ConnectRPC::Server.new(services: [EchoExample::SERVICE], binding: EchoExample::BINDING,
                                    status_codec: EchoExample::BINDING, protocol: %i[connect grpc_web],
                                    cors: ConnectRPC::GRPCWebCORS.new(origins: [origin]),
                                    handlers: { EchoExample::ECHO.path => handler },
                                    instrumentation: recorder.instrumentation)
    @host = EchoExample::Localhost.new(ConnectRPC::Rack.new(server: server))
    example.run
  ensure
    @host&.close
  end

  def client(use_get: false)
    ConnectRPC::Client.new(base_url: @host.url, binding: EchoExample::BINDING, use_get: use_get)
  end

  def send_raw(verb, body: "", path: EchoExample::ECHO.path, **headers)
    uri = URI(@host.url)
    Net::HTTP.start(uri.host, uri.port) { |http| http.send_request(verb, path, body, headers) }
  end

  def web_frame(name)
    bytes = EchoExample::Message.encode(EchoExample::Message.new(name: name))
    [0, bytes.bytesize].pack("CN") + bytes
  end

  def web(name) = send_raw("POST", body: web_frame(name), "content-type" => "application/grpc-web")

  # The one server call's whole trace.
  def expect_server(trace)
    recorder.await(:server)
    expect(recorder.calls(:server)).to eq(1)
    expect(recorder.trace(:server)).to eq(trace)
    expect(recorder.offsets_valid?).to be(true)
    expect(recorder.errors).to be_empty
  end

  describe "Connect unary" do
    { "POST" => false, "GET" => true }.each do |verb, use_get|
      it "starts a #{verb} success response once, before its message, and never ends the request" do
        message = EchoExample::Message.new(name: "connect")
        expect(client(use_get: use_get).call(EchoExample::ECHO, message).message).to eq(message)
        expect_server([[:start], [:received], [:response_started, 200], [:sent], [:processing],
                       [:finished]])
      end
    end

    it "starts an error response with its status" do
      expect { client.call(EchoExample::ECHO, EchoExample::Message.new(name: "fail")) }
        .to raise_error(ConnectRPC::Error) { |error| expect(error.code).to eq("not_found") }
      expect_server([[:start], [:received], [:response_started, 404], [:processing], [:finished]])
    end

    [["POST", "text/plain", "415"], ["PUT", "application/proto", "405"]].each do |verb, media, status|
      it "starts a #{status} rejection response once" do
        expect(send_raw(verb, body: "x", "content-type" => media).code).to eq(status)
        expect_server([[:start], [:response_started, status.to_i], [:processing], [:finished]])
      end
    end
  end

  describe "buffered gRPC-Web unary" do
    it "ends the request at the tail check, then starts the response before its message" do
      response = web("web")
      expect([response.code, response.body]).to match(["200", start_with(web_frame("web"))])
      expect(response.body).to include("grpc-status: 0\r\n")
      expect_server([[:start], [:received], [:request_ended], [:response_started, 200], [:sent],
                     [:processing], [:finished]])
    end

    it "ends no request whose tail check finds a second message" do
      response = send_raw("POST", body: web_frame("web") + web_frame("again"), "content-type" => "application/grpc-web")
      expect(response.code).to eq("200")
      expect(response.body).to include("grpc-status: 12\r\ngrpc-message: Expected exactly one request\r\n")
      expect_server([[:start], [:received], [:processing], [:response_started, 200], [:finished]])
    end

    it "delivers processing_finished before the response start of a handler error" do
      response = web("fail")
      expect([response.code, response.body]).to match(["200", include("grpc-status: 5\r\n")])
      expect_server([[:start], [:received], [:request_ended], [:processing], [:response_started, 200],
                     [:finished]])
    end

    it "starts only the fallback head of a head core rejected" do
      response = web("large")
      expect(response["x-large"]).to be_nil
      expect([response.code, response.body]).to match(["200", include("grpc-status: 8\r\n")])
      expect_server([[:start], [:received], [:request_ended], [:processing], [:response_started, 200],
                     [:finished]])
    end

    it "starts a preflight rejection with the returned status before processing_finished" do
      response = send_raw("PUT", body: web_frame("put"), "content-type" => "application/grpc-web", "origin" => origin)
      expect([response.code, response["access-control-allow-origin"]]).to eq(["405", origin])
      expect_server([[:start], [:response_started, 405], [:processing], [:finished]])
    end

    it "starts no lifecycle for a CORS preflight" do
      response = send_raw("OPTIONS", "origin" => origin, "access-control-request-method" => "POST")
      expect([response.code, response["access-control-allow-origin"]]).to eq(["204", origin])
      expect(recorder).to be_empty
    end
  end
end
