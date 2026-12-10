# frozen_string_literal: true

generated = File.expand_path("../../../spec/fixtures/generation/ruby", __dir__)
$LOAD_PATH.unshift(generated)
require "generation/streaming_connect"
$LOAD_PATH.delete(generated)
require_relative "../../connectrpc-async/spec/support/threaded_stream_helpers"
require_relative "../../connectrpc-async/spec/support/response_request_examples"

# response_started and request_ended on Falcon over prior-knowledge h2c and
# over HTTP/1.1 with the Async HTTP1Transport, recorded by one subscriber that
# both roles share.
RSpec.describe "Response start and request end on Falcon" do
  include ThreadedStreamHelpers
  include ResponseRequestHelpers

  # Serves `server` on Falcon with an Async Transport (h2c) to it.
  def serving(server, **)
    reactor do |task|
      falcon(server: server, **) do |host, origin|
        transport = ConnectRPC::Async::Transport.new(origin: origin)
        yield origin, transport, task, host
      ensure
        transport&.close(grace: 0)
      end
    end
  end

  include_examples "response start and request end over native h2c"

  describe "HTTP/1.1 with the HTTP1Transport" do
    def serving_http1(server, **)
      reactor do |task|
        falcon(server: server, **) do |_host, origin|
          transport = ConnectRPC::Async::HTTP1Transport.new(origin: origin)
          yield origin, transport, task
        ensure
          transport&.close(grace: 0)
        end
      end
    end

    it "orders Connect unary on both roles, with no request end" do
      serving_http1(target) do |origin, transport|
        expect(typed(transport, origin).lookup(item("q")).message.name).to eq("q")
        expect_traces(server: LifecycleRecorder::UNARY_SERVER, client: LifecycleRecorder::UNARY_CLIENT)
      end
    end

    it "orders a Connect server stream and its implicit close" do
      serving_http1(target) do |origin, transport|
        expect(watched(typed(transport, origin))).to eq(%w[q q])
        expect_traces(server: LifecycleRecorder::SS_SERVER, client: LifecycleRecorder::SS_CLIENT)
      end
    end

    [true, false].each do |close|
      it "ends a Connect client stream at #{close ? "the application's" : "core's"} close before the response" do
        serving_http1(target) do |origin, transport|
          expect(typed(transport, origin).collect { |writer| upload(writer, close: close) }.message.name).to eq("a,b")
          expect_traces(server: LifecycleRecorder::CS_SERVER, client: LifecycleRecorder::CS_CLIENT)
        end
      end
    end

    it "starts nothing for a request the host refuses at full admission" do
      held = Thread::Queue.new
      entered = Thread::Queue.new
      hold = lambda do |message, _|
        entered << true
        held.pop
        message
      end
      serving_http1(target(lookup: hold), max_requests: 1) do |origin, transport, task|
        first = task.async { typed(transport, origin).lookup(item("held"), timeout: nil) }
        entered.pop
        status, = http1(origin, mixed(:LOOKUP).path, method: "POST", headers: { "content-type" => "application/proto" },
                                                     body: "")
        expect(status).to eq(503)
        recorder.await(:server)
        completion = recorder.completion(:server, 1)
        expect([completion.decision, completion.http_status]).to eq([:admission_rejected, 503])
        expect(recorder.trace(:server, 1)).to eq([[:start], [:finished]])
        held << true
        expect(first.wait.message.name).to eq("held")
        expect_traces(server: LifecycleRecorder::UNARY_SERVER, client: LifecycleRecorder::UNARY_CLIENT)
      ensure
        held << true
      end
    end
  end
end
