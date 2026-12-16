# frozen_string_literal: true

require "protocol/rack"
require_relative "support/fallback_cancellation"

# A Rack fallback response whose last body chunk was read, and whose
# END_STREAM the peer's reset overtook, was not delivered. The END_STREAM
# frame waits for the connection's frame guard, which a task holds from just
# after the body's DATA frame until the client's reset closes the stream.
# Falcon runs the app behind its RackGuard; the Async Host runs it behind
# protocol-rack's adapter, whose bundle this one carries.
RSpec.describe "Rack fallback delivery between the last body chunk and END_STREAM" do
  include FallbackCancellationHelpers

  # Runs ConnectRPC::Rack, records the rack.response_finished arguments, and
  # contends the response's END_STREAM write.
  def held_end_app(probe, finished)
    inner = fallback_app(probe)
    lambda do |env|
      env["rack.response_finished"] << ->(_env, status, _headers, error) { finished << [status, error] }
      hold_guard(probe, env["protocol.http.request"].stream)
      inner.call(env)
    end
  end

  # Once the body's DATA frame is written, a task of the spec's own takes the
  # connection's frame guard and keeps it until the stream closes. The
  # stream's output then announces that it is finishing, and goes on to wait
  # for the guard to write END_STREAM without yielding first.
  def hold_guard(probe, stream)
    closed = Async::Promise.new
    holder = nil
    hook = Module.new do
      define_method(:closed) { |error| super(error).tap { closed.resolve(true) } }
      define_method(:write_data) do |data, flags = 0, **options|
        super(data, flags, **options).tap do
          next if holder || flags.anybits?(Protocol::HTTP2::END_STREAM)

          holder = probe[:parent].async do
            connection.synchronize do
              probe[:entered].enqueue(:guard_held)
              closed.wait
            end
          end
        end
      end
      define_method(:finish_output) do |*args|
        probe[:entered].enqueue(:finishing)
        super(*args)
      end
    end
    stream.singleton_class.prepend(hook)
  end

  def falcon_host(probe, finished, &)
    falcon(server: cancellation_server(probe), rack_app: held_end_app(probe, finished), &)
  end

  def async_host(probe, finished)
    host = ConnectRPC::Async::Host.new(server: cancellation_server(probe),
                                       fallback: Protocol::Rack::Adapter.new(held_end_app(probe, finished))).start
    yield host, "http://127.0.0.1:#{host.port}"
  ensure
    host&.close(grace: 0)
  end

  { "Falcon" => :falcon_host, "the Async Host" => :async_host }.each do |name, host|
    it "finishes a call on #{name} aborted when the client resets its stream before END_STREAM" do
      reactor do |task|
        probe = fallback_probe.merge(parent: task)
        finished = []
        send(host, probe, finished) do |_host, origin|
          raw, client, call = h2_post(task, origin, [message_bytes("quick")])
          response = call.wait
          expect(response.status).to eq(200)
          expect(response.body.read).to eq(message_bytes("quick"))
          expect(probe[:entered].dequeue).to eq(:guard_held)
          expect(probe[:entered].dequeue).to eq(:finishing)
          reset_stream(client)
          wait_until(task, "delivery observed; events #{probe[:events]}") do
            probe[:deliveries].size == 1 && finished.size == 1
          end
          expect(probe[:deliveries]).to eq([:aborted])
          status, error = finished.first
          expect(status).to eq(200)
          expect(error).to be_a(Protocol::HTTP2::StreamError)
          expect(error.code).to eq(Protocol::HTTP2::Error::CANCEL)
          expect(probe[:errors]).to eq([])
        ensure
          close_h2(raw, client, call)
        end
      end
    end
  end
end
