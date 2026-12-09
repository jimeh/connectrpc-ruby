# frozen_string_literal: true

require "protocol/http/body/writable"
require "protocol/rack"
require_relative "support/fallback_cancellation"

# A ConnectRPC::Rack call on an HTTP/2 fallback learns whether its response
# reached the stream from rack.response_finished. A response the peer reset
# before it was fully written finishes aborted, with the error, as a native
# route's would. Falcon runs the app behind its RackGuard; the Async Host runs
# it behind protocol-rack's adapter, whose bundle this one carries.
RSpec.describe "Rack fallback delivery over HTTP/2" do
  include FallbackCancellationHelpers

  # Runs ConnectRPC::Rack, records the rack.response_finished arguments, and
  # holds the response at the request's x-stage until the peer's reset closes
  # the stream: before the response is sent, once its HEADERS are written, or
  # after the first body byte. Any other stage returns at once.
  def staged_app(probe, finished)
    inner = fallback_app(probe)
    lambda do |env|
      stage = env["HTTP_X_STAGE"]&.to_sym
      stream = env["protocol.http.request"].stream
      probe[:streams] = (probe[:streams] || {}).merge(stage => stream)
      env["rack.response_finished"] << ->(_env, status, _headers, error) { finished[stage] = [status, error] }
      status, headers, body = inner.call(env)
      case stage
      when :before_send then gate(probe, stream, stage).call
      when :after_head then after_head(stream, gate(probe, stream, stage))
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
  # connection's send and so while it holds the connection's frame guard.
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

  def h2_client(origin)
    uri = URI(origin)
    raw = IO::Endpoint.tcp(uri.hostname, uri.port).connect
    [raw, Async::HTTP::Protocol::HTTP2.client(raw)]
  end

  # Starts a Hold POST named "quick" at `stage` in its own task, or with
  # `get`, a bodyless GET that ConnectRPC::Rack answers 404.
  def staged_call(task, client, origin, stage, get: false)
    uri = URI(origin)
    request = if get
                Protocol::HTTP::Request["GET", "/page", { "x-stage" => stage.to_s }, nil,
                                        scheme: uri.scheme, authority: uri.authority]
              else
                headers = { "content-type" => "application/proto", "x-stage" => stage.to_s }
                Protocol::HTTP::Request["POST", FallbackCancellationHelpers::HOLD.path, headers,
                                        [message_bytes("quick")], scheme: uri.scheme, authority: uri.authority]
              end
    task.async(finished: false) { client.call(request) }
  end

  def reset(stream) = stream.send_reset_stream(Protocol::HTTP2::Error::CANCEL)

  def expect_aborted(task, probe, finished, stage)
    wait_until(task, "delivery observed; events #{probe[:events]}") { probe[:deliveries].size == 1 }
    expect(probe[:deliveries]).to eq([:aborted])
    status, error = finished.fetch(stage)
    expect(status).to eq(200)
    error
  end

  def expect_reset_error(error)
    expect(error).to be_a(Protocol::HTTP2::StreamError)
    expect(error.code).to eq(Protocol::HTTP2::Error::CANCEL)
  end

  def falcon_host(probe, finished, &)
    falcon(server: cancellation_server(probe), rack_app: staged_app(probe, finished), &)
  end

  def async_host(probe, finished)
    host = ConnectRPC::Async::Host.new(server: cancellation_server(probe),
                                       fallback: Protocol::Rack::Adapter.new(staged_app(probe, finished))).start
    yield host, "http://127.0.0.1:#{host.port}"
  ensure
    host&.close(grace: 0)
  end

  { "Falcon" => :falcon_host, "the Async Host" => :async_host }.each do |name, host|
    %i[before_send after_head].each do |stage|
      it "finishes a call on #{name} aborted when the client resets its stream #{stage.to_s.tr('_', ' ')}" do
        reactor do |task|
          probe = fallback_probe
          finished = {}
          send(host, probe, finished) do |_host, origin|
            raw, client = h2_client(origin)
            call = staged_call(task, client, origin, stage)
            expect(probe[:entered].dequeue).to eq(stage)
            reset(client.streams.each_value.first)
            expect_reset_error(expect_aborted(task, probe, finished, stage))
            expect(probe[:errors]).to eq([])
          ensure
            close_h2(raw, client, call)
          end
        end
      end
    end
  end

  it "finishes a call aborted when the client resets its stream mid-body" do
    reactor do |task|
      probe = fallback_probe
      finished = {}
      falcon_host(probe, finished) do |_host, origin|
        raw, client = h2_client(origin)
        call = staged_call(task, client, origin, :mid_body)
        response = call.wait
        expect(response.status).to eq(200)
        expect(response.body.read).to eq(message_bytes("quick").byteslice(0, 1))
        reset(client.streams.each_value.first)
        expect(expect_aborted(task, probe, finished, :mid_body)).to be_a(Exception)
      ensure
        probe&.dig(:body)&.close
        close_h2(raw, client, call)
      end
    end
  end

  # A sibling holds the frame guard while its HEADERS are written, so the
  # second response waits for the guard and its stream closes meanwhile. The
  # second request is a bodyless GET: reading a body returns credit, which
  # needs the guard before the app can respond.
  it "reports the reset, not a failed send, for a stream reset while its response waits for the frame guard" do
    reactor do |task|
      probe = fallback_probe
      finished = {}
      falcon_host(probe, finished) do |_host, origin|
        raw, client = h2_client(origin)
        holder = staged_call(task, client, origin, :after_head)
        expect(probe[:entered].dequeue).to eq(:after_head)
        waiter = staged_call(task, client, origin, :waiting, get: true)
        connection = probe[:streams][:after_head].connection
        wait_until(task, "the second response to wait for the frame guard") do
          probe[:streams][:waiting] && connection.guard_waiting?
        end
        held, waiting = client.streams.values
        reset(waiting)
        wait_until(task, "the waiting stream to close") { probe[:streams][:waiting].closed? }
        reset(held)
        expect_reset_error(expect_aborted(task, probe, finished, :after_head))
        wait_until(task, "the waiting response's completion") { finished.key?(:waiting) }
        status, error = finished.fetch(:waiting)
        expect(status).to eq(404)
        expect_reset_error(error)
      ensure
        waiter&.stop
        close_h2(raw, client, holder)
      end
    end
  end
end
