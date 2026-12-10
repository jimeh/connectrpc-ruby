# frozen_string_literal: true

require_relative "../examples/echo_schema"
require_relative "../examples/localhost"
require_relative "support/response_request_recorder"

RSpec.describe "NetHTTP client response start and request end over a real Rack host" do
  let(:recorder) { ResponseRequestRecorder.new }
  let(:message) { EchoExample::Message.new(name: "events") }
  # Not served by the ConnectRPC Server, so the Rack fallback answers it.
  let(:unserved) do
    ConnectRPC::Method.new(service: "example.v1.Elsewhere", name: "Call", request_type: EchoExample::Message,
                           response_type: EchoExample::Message)
  end

  around do |example|
    failure = ->(*) { raise ConnectRPC::Error.new(:invalid_argument, "deliberate") }
    server = ConnectRPC::Server.new(services: [EchoExample::SERVICE], binding: EchoExample::BINDING,
                                    handlers: { EchoExample::ECHO.path => ->(request, _) { request },
                                                EchoExample::FAIL.path => failure })
    fallback = ->(_env) { [503, { "content-type" => "text/plain" }, ["down"]] }
    @host = EchoExample::Localhost.new(ConnectRPC::Rack.new(fallback, server: server))
    example.run
  ensure
    @host&.close
  end

  def client(**)
    ConnectRPC::Client.new(base_url: @host.url, binding: EchoExample::BINDING,
                           instrumentation: recorder.instrumentation, **)
  end

  def expect_client(trace)
    recorder.await(:client)
    expect(recorder.trace(:client)).to eq(trace)
    expect(recorder.offsets(:client)).to all(be_a(Float).and(be >= 0))
  end

  { "POST" => false, "GET" => true }.each do |verb, use_get|
    it "starts a Connect #{verb} response once, before its message, and never ends the request" do
      expect(client(use_get: use_get).call(EchoExample::ECHO, message).message).to eq(message)
      expect_client([:start, :message_sent, [:response_started, 200], :message_received, :processing_finished,
                     :finished])
    end
  end

  it "starts a Connect error response with its status" do
    expect { client.call(EchoExample::FAIL, message) }
      .to raise_error(ConnectRPC::Error) { |error| expect(error.code).to eq("invalid_argument") }
    expect_client([:start, :message_sent, [:response_started, 400], :processing_finished, :finished])
  end

  it "starts a non-Connect 503 head with its status before validating it" do
    expect { client.call(unserved, message) }
      .to raise_error(ConnectRPC::Error) { |error| expect(error.code).to eq("unavailable") }
    expect_client([:start, :message_sent, [:response_started, 503], :processing_finished, :finished])
  end
end
