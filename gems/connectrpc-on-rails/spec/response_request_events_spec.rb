# frozen_string_literal: true

require "base64"
require_relative "../../../spec/support/lifecycle_recorder"

RSpec.describe "Rails controller response start and request end" do
  let(:recorder) { LifecycleRecorder.new }
  let(:type) { Example::V1::EchoMessage }

  def observe(controller)
    allow_any_instance_of(controller).to receive(:connect_instrumentation).and_return(recorder.instrumentation)
  end

  def dispatch(verb, path, body: "", **env)
    Rack::MockRequest.new(RailsIntegration::APP).request(verb, path, "HTTP_HOST" => "www.example.com",
                                                                     input: body, **env)
  end

  def proto(name) = type.encode(type.new(name: name))
  def web_frame(name) = [0, proto(name).bytesize].pack("CN") + proto(name)

  def web(env = {})
    dispatch("POST", "/web/example.v1.EchoService/Echo", body: web_frame("web"),
                                                         "CONTENT_TYPE" => "application/grpc-web", **env)
  end

  # The one server call's whole trace.
  def expect_server(trace)
    recorder.await(:server)
    expect(recorder.calls(:server)).to eq(1)
    expect(recorder.trace(:server)).to eq(trace)
    expect(recorder.offsets_valid?).to be(true)
    expect(recorder.errors).to be_empty
  end

  describe "Connect unary" do
    before { observe(EchoController) }

    it "starts a POST success response once, before its message, and never ends the request" do
      response = dispatch("POST", "/example.v1.EchoService/Echo", body: proto("post"),
                                                                  "CONTENT_TYPE" => "application/proto")
      expect([response.status, type.decode(response.body).name]).to eq([200, "post"])
      expect_server([[:start], [:received], [:response_started, 200], [:sent], [:processing],
                     [:finished]])
    end

    it "starts a GET success response once, before its message, and never ends the request" do
      query = "encoding=proto&base64=1&message=#{Base64.urlsafe_encode64(proto('get'), padding: false)}"
      response = dispatch("GET", "/example.v1.EchoService/Echo?#{query}")
      expect([response.status, type.decode(response.body).name]).to eq([200, "get"])
      expect_server([[:start], [:received], [:response_started, 200], [:sent], [:processing],
                     [:finished]])
    end

    it "starts an error response with its status" do
      response = dispatch("POST", "/example.v1.EchoService/Fail", body: proto("fail"),
                                                                  "CONTENT_TYPE" => "application/proto")
      expect([response.status, JSON.parse(response.body)["code"]]).to eq([400, "invalid_argument"])
      expect_server([[:start], [:received], [:response_started, 400], [:processing], [:finished]])
    end

    [["POST", "text/plain", 415], ["PUT", "application/proto", 405]].each do |verb, media, status|
      it "starts a #{status} rejection response once" do
        response = dispatch(verb, "/example.v1.EchoService/Echo", body: proto("rejected"), "CONTENT_TYPE" => media)
        expect(response.status).to eq(status)
        expect_server([[:start], [:response_started, status], [:processing], [:finished]])
      end
    end
  end

  describe "buffered gRPC-Web unary" do
    before { observe(WebEchoController) }

    it "ends the request at the tail check, then starts the response before its message" do
      response = web
      expect([response.status, response.body]).to match([200, start_with(web_frame("web"))])
      expect(response.body).to include("grpc-status: 0\r\n")
      expect_server([[:start], [:received], [:request_ended], [:response_started, 200], [:sent],
                     [:processing], [:finished]])
    end

    it "delivers processing_finished before the response start of a mapped handler error" do
      response = web("HTTP_X_CASE" => "argument")
      expect([response.status, response.body]).to match([200, include("grpc-status: 3\r\n")])
      expect_server([[:start], [:received], [:request_ended], [:processing], [:response_started, 200],
                     [:finished]])
    end

    it "starts only the fallback head of a head core rejected" do
      allow_any_instance_of(WebEchoController).to receive(:rpc_echo) do |_controller, message, context|
        # Exceeds the gRPC field block, so core rejects the application head.
        context.response_metadata["x-large"] = "x" * 70_000
        message
      end
      response = web
      expect(response["x-large"]).to be_nil
      expect([response.status, response.body]).to match([200, include("grpc-status: 8\r\n")])
      expect_server([[:start], [:received], [:request_ended], [:processing], [:response_started, 200],
                     [:finished]])
    end

    it "starts a preflight rejection with the returned status before processing_finished" do
      response = web("CONTENT_TYPE" => "application/grpc-web+json")
      expect(response.status).to eq(415)
      expect_server([[:start], [:response_started, 415], [:processing], [:finished]])
    end
  end
end
