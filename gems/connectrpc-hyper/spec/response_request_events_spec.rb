# frozen_string_literal: true

require_relative "../../../spec/support/lifecycle_recorder"

# Client response_started and request_ended over hyper, against grpc-go,
# connect-go and the programmable raw HTTP/2 peer.
RSpec.describe "Response start and request end over hyper", :interop do
  let(:recorder) { LifecycleRecorder.new }

  def raw_bidi
    ConnectRPC::BidiStreamMethod.new(service: "raw.v1.Raw", name: "Chat", request_type: MSG, response_type: MSG)
  end

  def observed(origin, transport:, protocol:)
    client(origin, transport: transport, protocol: protocol, instrumentation: recorder.instrumentation)
  end

  def observed_core(origin, transport:, protocol: :grpc)
    core(origin, transport: transport, protocol: protocol, instrumentation: recorder.instrumentation)
  end

  def expect_client(trace, squeezed: false)
    recorder.await(:client)
    expect(squeezed ? recorder.squeezed(:client) : recorder.trace(:client)).to eq(trace)
    expect(recorder.offsets_valid?).to be(true)
    expect(recorder.errors).to be_empty
  end

  def head(status = 200) = [:response_started, status]

  # The raw peer's default and limit scenarios answer and end the stream as
  # soon as they read the request HEADERS, so hyper can see the stream end
  # before it accepts the request message; core then forgives the failed send.
  # Either whole trace is valid: with or without that one message_sent.
  def expect_early_answer(trace)
    recorder.await(:client)
    expect(recorder.trace(:client)).to eq(trace).or eq(trace - [[:sent]])
    expect(recorder.offsets_valid?).to be(true)
    expect(recorder.errors).to be_empty
  end

  # Each shape's success trace. Connect unary never ends its request; the
  # peer's server stream answers three messages.
  def success(shape, protocol)
    case shape
    when :unary
      ended = protocol == :connect ? [] : [[:request_ended]]
      [[:start], [:sent], *ended, head, [:received], [:processing], [:finished]]
    when :server_stream
      [[:start], [:sent], [:request_ended], head, [:received], [:received], [:received], [:processing], [:finished]]
    when :client_stream
      [[:start], [:sent], [:sent], [:request_ended], head, [:received], [:processing], [:finished]]
    else
      [[:start], [:sent], head, [:received], [:sent], [:received], [:request_ended], [:processing], [:finished]]
    end
  end

  def run(shape, peer_client)
    case shape
    when :unary then peer_client.unary(MSG.new(value: "hello"), timeout: 5).message.value
    when :server_stream
      received = []
      peer_client.server_stream(MSG.new(value: "first"), timeout: 5) { |reader| received = values(reader) }
      received
    when :client_stream
      peer_client.client_stream(timeout: 5) do |writer|
        %w[a b].each { |value| writer.send_message(MSG.new(value: value)) }
        writer.close_send
      end.message.value
    else
      result = []
      peer_client.bidi(timeout: 5) do |stream|
        %w[1 2].each do |value|
          stream.send_message(MSG.new(value: value))
          result << stream.receive.value
        end
        stream.close_send
        result << stream.receive
      end
      result
    end
  end

  def result(shape)
    { unary: "hello", server_stream: ["first", "second", ""], client_stream: "a,b",
      bidi_stream: ["1", "2", nil] }.fetch(shape)
  end

  {
    "pooled HTTP/2" => [{}, %i[unary server_stream client_stream bidi_stream], %i[connect grpc]],
    "per-call HTTP/2" => [{ connections: :per_call }, %i[unary server_stream client_stream bidi_stream],
                          %i[connect grpc]],
    "HTTP/1.1 (http2: false)" => [{ http2: false }, %i[unary server_stream client_stream], %i[connect]]
  }.each do |mode, (options, shapes, protocols)|
    protocols.product(shapes).each do |protocol, shape|
      it "orders a #{protocol} #{shape} call over #{mode}" do
        origin = peer[protocol == :grpc ? "grpc_h2c" : "connect_h2c"]
        transport = hyper(**options)
        expect(run(shape, observed(origin, transport: transport, protocol: protocol))).to eq(result(shape))
        expect_client(success(shape, protocol))
      end
    end
  end

  it "starts grpc-go's trailers-only error response" do
    peer_client = observed(peer["grpc_h2c"], transport: hyper, protocol: :grpc)
    error = error_of { peer_client.unary(MSG.new(value: "bare-error"), timeout: 5) }
    expect(error.code).to eq("not_found")
    expect_client([[:start], [:sent], [:request_ended], head, [:processing], [:finished]])
  end

  it "starts a non-200 gRPC head before core validates it" do
    error = error_of do
      observed_core(peer["raw"], transport: hyper)
        .call(HyperHelpers::RAW_UNARY, MSG.new, metadata: { "x-scenario" => "unknown" }, timeout: 5)
    end
    expect(error.code).to eq("unimplemented")
    expect_early_answer([[:start], [:sent], [:request_ended], head(404), [:processing], [:finished]])
  end

  it "starts nothing for a gRPC head hyper rejects for its fields" do
    error = error_of do
      observed_core(peer["raw"], transport: hyper)
        .call(HyperHelpers::RAW_UNARY, MSG.new, metadata: { "x-scenario" => "limit:head:65537:first" }, timeout: 5)
    end
    expect([error.code, error.message]).to eq(["resource_exhausted", "gRPC field block exceeds byte limit"])
    expect_early_answer([[:start], [:sent], [:request_ended], [:processing], [:finished]])
  end

  %i[grpc connect].each do |protocol|
    it "starts the response when core recovers the server's error after a send failure (#{protocol})" do
      metadata = { "x-scenario" => "end-on-data:status:5" }
      error = error_of do
        observed_core(peer["raw"], transport: hyper, protocol: protocol)
          .client_stream(HyperHelpers::RAW_CLIENT_STREAM, metadata: metadata, timeout: 5) do |writer|
          10_000.times { writer.send_message(MSG.new) }
        end
      end
      expect([error.code, error.message]).to eq(%w[not_found ended])
      # The application never read; the recovered error's head is the only read.
      expect_client([[:start], [:sent], head, [:processing], [:finished]], squeezed: true)
    end
  end

  # The peer never reads the 1 MiB request, so its writes wait for window while
  # the OK status ends the stream: the write fails, core forgives it and closes.
  it "ends the request at the close after a forgiven send failure" do
    tag = "forgiven-#{rand(1 << 30)}"
    received = []
    observed_core(peer["raw"], transport: hyper)
      .server_stream(HyperHelpers::RAW_SERVER_STREAM, MSG.new(value: "x" * 1_048_576),
                     metadata: { "x-scenario" => "script:#{tag}:noread,head,status=0,gate,window" },
                     timeout: 5) { |reader| received.concat(values(reader)) }
    expect(received).to eq([])
    expect_client([[:start], [:request_ended], head, [:processing], [:finished]])
  ensure
    peer.command("release #{tag}.1")
  end

  # The peer resets the stream without a head, so core recovers no terminal
  # and the application's close after the failed send is its own.
  it "ends the request at the application's close after an unforgiven send failure" do
    failures = []
    error = error_of do
      observed_core(peer["raw"], transport: hyper)
        .bidi_stream(raw_bidi, metadata: { "x-scenario" => "end-on-data:reset:8" }, timeout: 5) do |stream|
        failures << error_of { 10_000.times { stream.send_message(MSG.new) } }&.code
        stream.close_send
        stream.receive
      end
    end
    expect(failures).to eq(["canceled"])
    expect(error.code).to eq("canceled")
    expect_client([[:start], [:sent], [:request_ended], [:processing], [:finished]], squeezed: true)
  end

  it "keeps an abandoned server stream's request end, which its close fired first" do
    peer_client = observed(peer["grpc_h2c"], transport: hyper, protocol: :grpc)
    peer_client.server_stream(MSG.new(value: "first"), timeout: 5) do |reader|
      reader.receive
      reader.abandon
    end
    expect_client([[:start], [:sent], [:request_ended], head, [:received], [:processing], [:finished]])
  end

  it "starts no response for a bidi call abandoned before reading the head" do
    observed(peer["grpc_h2c"], transport: hyper, protocol: :grpc).bidi(timeout: 5) do |stream|
      stream.send_message(MSG.new(value: "1"))
      stream.abandon
    end
    expect_client([[:start], [:sent], [:processing], [:finished]])
  end

  # The peer answers OK at the first request DATA and keeps reading, so the
  # response ends first and core's own close claims the half-close.
  it "ends no request when the server ends a bidi call before the client closes" do
    replies = []
    observed_core(peer["raw"], transport: hyper)
      .bidi_stream(raw_bidi, metadata: { "x-scenario" => "end-on-data:status:0:open" }, timeout: 5) do |stream|
      stream.send_message(MSG.new)
      replies << stream.receive
      stream.close_send
    end
    expect(replies).to eq([nil])
    expect_client([[:start], [:sent], head, [:processing], [:finished]])
  end
end
