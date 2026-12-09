# frozen_string_literal: true

require "connectrpc/on_rails"
require "protocol/http/body/writable"
require_relative "support/fallback_cancellation"

# A ConnectRPC::OnRails action served from a standalone route set; no Rails
# application boots. Each request's env carries the spec's hold handler and
# instrumentation.
class FalconFallbackRpcController < ActionController::API
  include ConnectRPC::OnRails::Controller

  private

  def connect_service
    ConnectRPC::Service.new(name: FallbackCancellationHelpers::HOLD.service, rpcs: [FallbackCancellationHelpers::HOLD])
  end

  def connect_binding = ConnectRPC::Bindings::GoogleProtobuf.new
  def connect_handlers = { FallbackCancellationHelpers::HOLD.path => request.get_header("falcon.test.hold") }
  def connect_instrumentation = request.get_header("falcon.test.instrumentation")
end

# Falcon's Rack fallback over HTTP/2 injects the request stream's own token,
# and Rails inherits the key through transfer_response on either protocol.
RSpec.describe "Falcon Rack and Rails fallback cancellation" do
  include FallbackCancellationHelpers

  def rails_app(probe)
    routes = ActionDispatch::Routing::RouteSet.new
    routes.draw { match "/test.Fallback(/*rpc)", to: "falcon_fallback_rpc#connect", via: :post, format: false }
    hold = fallback_hold(probe)
    instrumentation = cancellation_instrumentation(probe)
    app = lambda do |env|
      env["falcon.test.hold"] = hold
      env["falcon.test.instrumentation"] = instrumentation
      routes.call(env)
    end
    probed(probe, app)
  end

  # Starts a prior-knowledge h2c POST of `body` in its own task and returns
  # the client connection and that task.
  def h2_post(task, origin, body)
    uri = URI(origin)
    raw = IO::Endpoint.tcp(uri.hostname, uri.port).connect
    client = Async::HTTP::Protocol::HTTP2.client(raw)
    request = Protocol::HTTP::Request["POST", FallbackCancellationHelpers::HOLD.path,
                                      { "content-type" => "application/proto" }, body,
                                      scheme: uri.scheme, authority: uri.authority]
    call = task.async(finished: false) { client.call(request) }
    [raw, client, call]
  end

  def reset_stream(client) = client.streams.each_value.first.send_reset_stream(Protocol::HTTP2::Error::CANCEL)

  def close_h2(raw, client, call)
    call&.stop
    client&.close
    AsyncHelpers::INTERNAL.raw_close(raw) if raw
  end

  { "ConnectRPC::Rack call" => :fallback_app, "Rails action" => :rails_app }.each do |subject, builder|
    it "cancels a #{subject} whose HTTP/2 client resets its stream mid-call" do
      reactor do |task|
        probe = fallback_probe
        falcon(server: cancellation_server(probe), rack_app: send(builder, probe)) do |_host, origin|
          raw, client, call = h2_post(task, origin, [message_bytes("hold-h2")])
          expect(probe[:entered].dequeue).to eq("hold-h2")
          reset_stream(client)
          wait_event(task, probe, [:listener, "hold-h2"])
          expect(probe[:contexts]["hold-h2"].cancellation_reason).to eq(:canceled)
          probe[:release]["hold-h2"].enqueue(true)
          wait_until(task, "processing finished") { probe[:outcomes].size == 1 }
          expect(call_trace(probe, "hold-h2")).to eq(cancelled_first("hold-h2"))
          expect(probe[:outcomes].first.code).to eq("canceled")
          wait_until(task, "delivery observed") { probe[:deliveries].size == 1 }
        ensure
          close_h2(raw, client, call)
        end
      end
    end
  end

  it "cancels a ConnectRPC::Rack call whose HTTP/2 client resets while rack.input waits for its body" do
    reactor do |task|
      probe = fallback_probe
      falcon(server: cancellation_server(probe), rack_app: fallback_app(probe)) do |_host, origin|
        body = Protocol::HTTP::Body::Writable.new
        raw, client, call = h2_post(task, origin, body)
        wait_event(task, probe, [:reading])
        reset_stream(client)
        wait_until(task, "processing finished; events #{probe[:events]}") { probe[:outcomes].size == 1 }
        expect(probe[:outcomes].first.code).to eq("canceled")
        expect(probe[:events].select { |event| event[0] == :read_failed }.map(&:last)).to eq([true])
        expect(probe[:errors]).to eq([])
      ensure
        body&.close
        close_h2(raw, client, call)
      end
    end
  end

  it "cancels a Rails action when its HTTP/1.1 client closes mid-call" do
    reactor do |task|
      probe = fallback_probe
      watchers = observe_watchers
      with_cancellation_host(probe, rack_app: rails_app(probe)) do |_host, peer|
        peer.write(hold_bytes("hold-rails"))
        expect(probe[:entered].dequeue).to eq("hold-rails")
        wait_state(task, watchers, :waiting)
        depart(peer, :close)
        wait_event(task, probe, [:listener, "hold-rails"])
        expect(watchers.map(&:state)).to eq([:signalled])
        probe[:release]["hold-rails"].enqueue(true)
        wait_until(task, "processing finished") { probe[:outcomes].size == 1 }
        expect(call_trace(probe, "hold-rails")).to eq(cancelled_first("hold-rails"))
        expect(probe[:outcomes].first.code).to eq("canceled")
        wait_until(task, "delivery observed") { probe[:deliveries].size == 1 }
      end
    end
  end
end
