# frozen_string_literal: true

$LOAD_PATH.unshift(File.expand_path("../../../spec/fixtures/generation/ruby", __dir__))
require "generation/streaming_connect"
require_relative "support/threaded_stream_helpers"
require_relative "support/per_call_helpers"
require_relative "support/response_request_examples"

# response_started and request_ended on the native Async host over h2c and on
# the Async client transports, recorded by one subscriber that both roles share.
RSpec.describe "Response start and request end on Async hosts and transports" do
  include ThreadedStreamHelpers
  include PerCallHelpers
  include ResponseRequestHelpers

  # Serves `server` on an h2c Host with an Async Transport to it.
  def serving(server, **)
    reactor do |task|
      host = ConnectRPC::Async::Host.new(server: server, **).start
      origin = "http://127.0.0.1:#{host.port}"
      transport = ConnectRPC::Async::Transport.new(origin: origin)
      yield origin, transport, task, host
    ensure
      transport&.close(grace: 0)
      host&.close(grace: 0)
    end
  end

  include_examples "response start and request end over native h2c"

  it "starts nothing for an H2 stream refused by full host admission" do
    held = Thread::Queue.new
    entered = Thread::Queue.new
    hold = lambda do |message, _|
      entered << true
      held.pop
      message
    end
    serving(target(lookup: hold), max_requests: 1) do |origin, transport, task|
      first = task.async { typed(transport, origin).lookup(item("held"), timeout: nil) }
      entered.pop
      other = ConnectRPC::Async::Transport.new(origin: origin)
      expect do
        other.call(request("#{origin}#{mixed(:LOOKUP).path}", headers: { "content-type" => ["application/proto"] }))
      end.to raise_error(ConnectRPC::Error) { |error| expect(error.code).to eq("unavailable") }
      # The transport retries a refused stream once; the host refuses both.
      recorder.await(:server, 2)
      expect([1, 2].map { |index| recorder.completion(:server, index).decision })
        .to eq(%i[admission_rejected admission_rejected])
      expect([1, 2].map { |index| recorder.trace(:server, index) }).to eq([[[:start], [:finished]]] * 2)
      held << true
      expect(first.wait.message.name).to eq("held")
      expect_traces(server: LifecycleRecorder::UNARY_SERVER, client: LifecycleRecorder::UNARY_CLIENT)
    ensure
      held << true
      other&.close(grace: 0)
    end
  end

  # A raw peer resets the stream at its first request DATA, without a head, so
  # core recovers no terminal and the application's later close is its own.
  it "ends the client request at the application's close after an unforgiven send failure" do
    reactor do |task|
      bound = IO::Endpoint.tcp("127.0.0.1", 0).bound
      peer = ConnectionPeer::RecordingServer.new(task, bound.sockets.first) do |incoming|
        incoming.body.read
        incoming.stream.send_reset_stream(Protocol::HTTP2::Error::INTERNAL_ERROR)
      end
      origin = "http://127.0.0.1:#{bound.sockets.first.local_address.ip_port}"
      transport = ConnectRPC::Async::Transport.new(origin: origin)
      failures = []
      code = code_of do
        typed(transport, origin).chat do |duplex|
          failures << code_of { 10_000.times { duplex.send_message(item("x" * 1024)) } }
          duplex.close_send
          duplex.receive
        end
      end
      expect(failures).to eq(["unavailable"])
      expect(code).to eq("unavailable")
      recorder.await(:client)
      expect(recorder.squeezed(:client)).to eq([[:start], [:sent], [:request_ended], [:processing], [:finished]])
      expect(recorder.offsets_valid?).to be(true)
    ensure
      transport&.close(grace: 0)
      peer&.stop
      bound&.close
    end
  end

  {
    "ThreadedTransport" => ->(origin) { ConnectRPC::Async::ThreadedTransport.new(origin: origin) },
    "PerCallTransport" => ->(_) { ConnectRPC::Async::PerCallTransport.new }
  }.each do |name, build|
    describe "#{name} from a plain thread" do
      def run_on(build)
        peer = threaded_host(server: target)
        origin = "http://127.0.0.1:#{peer.peer.port}"
        transport = build.call(origin)
        yield origin, transport
      ensure
        transport.close(grace: 0) if transport.respond_to?(:close)
        peer&.stop
      end

      it "orders Connect unary" do
        run_on(build) do |origin, transport|
          expect(typed(transport, origin).lookup(item("q")).message.name).to eq("q")
          expect_traces(server: LifecycleRecorder::UNARY_SERVER, client: LifecycleRecorder::UNARY_CLIENT)
        end
      end

      it "orders a Connect server stream" do
        run_on(build) do |origin, transport|
          expect(watched(typed(transport, origin))).to eq(%w[q q])
          expect_traces(server: LifecycleRecorder::SS_SERVER, client: LifecycleRecorder::SS_CLIENT)
        end
      end

      it "orders gRPC unary" do
        run_on(build) do |origin, transport|
          expect(typed(transport, origin, protocol: :grpc).lookup(item("q")).message.name).to eq("q")
          expect_traces(server: LifecycleRecorder::SINGLE_SERVER, client: LifecycleRecorder::SINGLE_CLIENT)
        end
      end

      it "orders a gRPC server stream" do
        run_on(build) do |origin, transport|
          expect(watched(typed(transport, origin, protocol: :grpc))).to eq(%w[q q])
          expect_traces(server: LifecycleRecorder::SS_SERVER, client: LifecycleRecorder::SS_CLIENT)
        end
      end
    end
  end
end
