# frozen_string_literal: true

require "protocol/http/body/writable"
require_relative "support/fallback_cancellation"

# A ConnectRPC::Rack call on Falcon's HTTP/2 fallback learns whether its
# response reached the stream from rack.response_finished. A response the peer
# reset before it was fully written finishes aborted, with the error, as a
# native route's would.
RSpec.describe "Falcon Rack fallback delivery over HTTP/2" do
  include FallbackCancellationHelpers

  # Runs ConnectRPC::Rack, records the rack.response_finished arguments, and
  # holds the response at `stage` until the peer's reset closes the stream:
  # before the response is sent, once its HEADERS are written, or after the
  # first body byte.
  def staged_app(probe, finished, stage)
    inner = fallback_app(probe)
    lambda do |env|
      env["rack.response_finished"] << ->(_env, status, _headers, error) { finished << [status, error] }
      status, headers, body = inner.call(env)
      gate = gate(probe, env["protocol.http.request"].stream, stage)
      case stage
      when :before_send then gate.call
      when :after_head then after_head(env["protocol.http.request"].stream, gate)
      when :mid_body then body = probe[:body] = first_byte(body.join)
      end
      [status, headers, body]
    end
  end

  # Announces `stage`, then waits until the stream closes. The fallback's
  # token detaches once the app returns, so the stream's close is the signal.
  def gate(probe, stream, stage)
    reset = Async::Promise.new
    hook = Module.new do
      define_method(:closed) { |error| super(error).tap { reset.resolve(true) } }
    end
    stream.singleton_class.prepend(hook)
    lambda do
      probe[:entered].enqueue(stage)
      reset.wait
    end
  end

  # Waits once the stream's response HEADERS are written, inside the
  # connection's send.
  def after_head(stream, gate)
    hook = Module.new do
      define_method(:send_headers) { |*args| super(*args).tap { gate.call } }
    end
    stream.singleton_class.prepend(hook)
  end

  # A body of `bytes` with only its first byte written.
  def first_byte(bytes)
    body = Protocol::HTTP::Body::Writable.new(bytes.bytesize)
    body.write(bytes.byteslice(0, 1))
    body
  end

  def expect_aborted(task, probe, finished)
    wait_until(task, "delivery observed; events #{probe[:events]}") { probe[:deliveries].size == 1 }
    expect(probe[:deliveries]).to eq([:aborted])
    expect(finished.size).to eq(1)
    status, error = finished.first
    expect(status).to eq(200)
    error
  end

  %i[before_send after_head].each do |stage|
    it "finishes a call aborted when the client resets its stream #{stage.to_s.tr('_', ' ')}" do
      reactor do |task|
        probe = fallback_probe
        finished = []
        falcon(server: cancellation_server(probe), rack_app: staged_app(probe, finished, stage)) do |_host, origin|
          raw, client, call = h2_post(task, origin, [message_bytes("quick")])
          expect(probe[:entered].dequeue).to eq(stage)
          reset_stream(client)
          error = expect_aborted(task, probe, finished)
          expect(error).to be_a(Protocol::HTTP2::StreamError)
          expect(error.code).to eq(Protocol::HTTP2::Error::CANCEL)
          expect(probe[:errors]).to eq([])
        ensure
          close_h2(raw, client, call)
        end
      end
    end
  end

  it "finishes a call aborted when the client resets its stream mid-body" do
    reactor do |task|
      probe = fallback_probe
      finished = []
      falcon(server: cancellation_server(probe), rack_app: staged_app(probe, finished, :mid_body)) do |_host, origin|
        raw, client, call = h2_post(task, origin, [message_bytes("quick")])
        response = call.wait
        expect(response.status).to eq(200)
        expect(response.body.read).to eq(message_bytes("quick").byteslice(0, 1))
        reset_stream(client)
        expect(expect_aborted(task, probe, finished)).to be_a(Exception)
      ensure
        probe&.dig(:body)&.close
        close_h2(raw, client, call)
      end
    end
  end
end
