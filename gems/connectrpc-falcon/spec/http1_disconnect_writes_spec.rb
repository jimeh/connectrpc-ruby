# frozen_string_literal: true

require_relative "support/http1_cancellation"

# A response write that fails on the transport while processing runs signals
# processing before body cleanup and delivery observation, as Go's
# checkConnErrorWriter does. Retirement would signal too, but only after
# both. Each case first drives the watcher to stopped_pipelined, so only the
# write can notice the reset.
RSpec.describe "Falcon HTTP/1.1 response write failures" do
  include HTTP1CancellationHelpers

  # Records when each Exchange finishes, which observes delivery.
  def observe_exchanges(probe)
    allow(AsyncHelpers::INTERNAL::Exchange).to receive(:new).and_wrap_original do |constructor, *args|
      constructor.call(*args).tap do |exchange|
        allow(exchange).to receive(:finish).and_wrap_original do |finish, *values|
          probe[:events] << [:exchange_finish]
          finish.call(*values)
        end
      end
    end
  end

  # Records when the native Connect response body closes.
  def observe_output_bodies(probe)
    allow(AsyncHelpers::INTERNAL::OutputBody).to receive(:new).and_wrap_original do |constructor, **options|
      constructor.call(**options).tap do |body|
        allow(body).to receive(:close).and_wrap_original do |close, *values|
          probe[:events] << [:body_closed]
          close.call(*values)
        end
      end
    end
  end

  # tcpi_state, the first TCP_INFO byte. Linux enters TCP_CLOSE (7) on RST.
  def tcp_state(raw) = raw.getsockopt(Socket::IPPROTO_TCP, Socket::TCP_INFO).data.unpack1("C")
  def tcp_close = 7

  def before?(events, first, later)
    (index = events.index(first)) && (other = events.index(later)) && index < other
  end

  def pipeline_byte(task, peer, watchers)
    wait_state(task, watchers, :waiting)
    peer.write("P")
    wait_state(task, watchers, :stopped_pipelined)
  end

  # The kernel has processed the client's RST, so the next write fails.
  def wait_reset(task, resource)
    wait_observed(task, "server socket reset (TCP_INFO state #{tcp_close})", ->(state) { state == tcp_close }) do
      tcp_state(resource.raw)
    end
  end

  def skip_without_tcp_info
    skip "TCP_INFO socket state is Linux-only" unless RUBY_PLATFORM.include?("linux") && defined?(Socket::TCP_INFO)
  end

  [false, true].each do |secure|
    transport = secure ? "TLS" : "TCP"

    it "signals before the body closes and delivery is observed when a body write fails, #{transport}" do
      reactor do |task|
        probe = cancellation_probe
        watchers = observe_watchers
        observe_exchanges(probe)
        observe_output_bodies(probe)
        with_cancellation_host(probe, secure: secure) do |host, peer|
          peer.write(call_bytes(:watch, "hold-write"))
          expect(probe[:entered].dequeue).to eq("hold-write")
          pipeline_byte(task, peer, watchers)
          depart(peer, :reset)
          probe[:release]["hold-write"].enqueue(:flood)
          wait_until(task, "Watch unwound; events #{probe[:events].uniq}", within: 5) do
            probe[:events].any? { |event| event[0] == :unwound }
          end
          wait_until(task, "processing and delivery") { probe[:outcomes].size == 1 && probe[:deliveries].size == 1 }
          events = probe[:events].reject { |event| event[0] == :sending }
          expect(before?(events, [:listener, "hold-write"], [:body_closed])).to be(true), events.inspect
          expect(before?(events, [:listener, "hold-write"], [:exchange_finish])).to be(true), events.inspect
          expect(probe[:listener_tasks]["hold-write"]).to equal(resources(host).first.task)
          expect(call_trace(probe, "hold-write")).to eq(cancelled_first("hold-write"))
          expect(probe[:outcomes].first.code).to eq("canceled")
          expect(probe[:deliveries]).to eq([:aborted])
        end
      end
    end

    it "signals in the connection task when the response head write fails, #{transport}" do
      skip_without_tcp_info
      reactor do |task|
        probe = cancellation_probe
        watchers = observe_watchers
        observe_exchanges(probe)
        observe_output_bodies(probe)
        with_cancellation_host(probe, secure: secure) do |host, peer|
          peer.write(call_bytes(:watch, "hold-head"))
          expect(probe[:entered].dequeue).to eq("hold-head")
          pipeline_byte(task, peer, watchers)
          resource = resources(host).first
          allow(resource.connection).to receive(:write_response).and_wrap_original do |write, *args|
            write.call(*args)
          rescue StandardError => e
            probe[:events] << [:head_failed, e.class]
            raise
          end
          # Every write drains at once, so the head write reaches the socket.
          resource.connection.stream.minimum_write_size = 1
          depart(peer, :reset)
          wait_reset(task, resource)
          probe[:release]["hold-head"].enqueue(true)
          wait_until(task, "processing and delivery") { probe[:outcomes].size == 1 && probe[:deliveries].size == 1 }
          events = probe[:events]
          expect(events).to include([:head_failed, Protocol::HTTP::RemoteError])
          expect(before?(events, [:listener, "hold-head"], [:head_failed, Protocol::HTTP::RemoteError]))
            .to be(true), events.inspect
          expect(before?(events, [:listener, "hold-head"], [:exchange_finish])).to be(true), events.inspect
          expect(before?(events, [:listener, "hold-head"], [:body_closed])).to be(true), events.inspect
          expect(probe[:listener_tasks]["hold-head"]).to equal(resource.task)
          expect(probe[:outcomes].first.code).to eq("canceled")
          expect(probe[:deliveries]).to eq([:aborted])
        end
      end
    end

    it "signals when the connection header write fails before any body writer runs, #{transport}" do
      skip_without_tcp_info
      reactor do |task|
        probe = cancellation_probe
        watchers = observe_watchers
        observe_exchanges(probe)
        observe_output_bodies(probe)
        with_cancellation_host(probe, secure: secure) do |host, peer|
          # A non-persistent response writes `connection: close` in
          # write_body, before the body writer.
          peer.write(call_bytes(:watch, "hold-connection", extra: "Connection: close\r\n"))
          expect(probe[:entered].dequeue).to eq("hold-connection")
          pipeline_byte(task, peer, watchers)
          resource = resources(host).first
          connection = resource.connection
          # The head stays buffered; the connection header crosses the write
          # threshold and drains.
          allow(connection).to receive(:write_response).and_wrap_original do |write, *args|
            write.call(*args).tap do
              buffered = connection.stream.instance_variable_get(:@write_buffer).bytesize
              connection.stream.minimum_write_size = buffered + 1
            end
          end
          %i[write_chunked_body write_fixed_length_body write_body_and_close write_empty_body].each do |writer|
            allow(connection).to receive(writer).and_wrap_original do |original, *args|
              probe[:events] << [:body_writer, writer]
              original.call(*args)
            end
          end
          depart(peer, :reset)
          wait_reset(task, resource)
          probe[:release]["hold-connection"].enqueue(true)
          wait_until(task, "processing and delivery") { probe[:outcomes].size == 1 && probe[:deliveries].size == 1 }
          events = probe[:events]
          expect(events.select { |event| event[0] == :body_writer }).to eq([])
          expect(before?(events, [:listener, "hold-connection"], [:exchange_finish])).to be(true), events.inspect
          expect(before?(events, [:listener, "hold-connection"], [:body_closed])).to be(true), events.inspect
          expect(probe[:listener_tasks]["hold-connection"]).to equal(resource.task)
          expect(probe[:outcomes].first.code).to eq("canceled")
          expect(probe[:deliveries]).to eq([:aborted])
        end
      end
    end

    it "does not signal for a producer error the body read raises, however it is classed, #{transport}" do
      reactor do |task|
        probe = cancellation_probe
        tokens = []
        failing = Class.new(Protocol::HTTP::Body::Wrapper) do
          define_method(:read) { raise Errno::EPIPE, "producer" }
          define_method(:close) do |error = nil|
            probe[:events] << [:inner_closed, tokens.last.cancelled?]
            super(error)
          end
        end
        allow(ConnectRPC::Falcon.const_get(:HTTP1ResponseBody)).to receive(:new)
          .and_wrap_original do |constructor, body, **options|
            tokens << options.fetch(:resource).instance_variable_get(:@source).token
            constructor.call(failing.new(body), **options)
          end
        allow(AsyncHelpers::INTERNAL::Exchange).to receive(:new).and_wrap_original do |constructor, *args|
          constructor.call(*args).tap do |exchange|
            allow(exchange).to receive(:finish).and_wrap_original do |finish, *values|
              probe[:events] << [:exchange_finish, tokens.last&.cancelled?]
              finish.call(*values)
            end
          end
        end
        with_cancellation_host(probe, secure: secure) do |_host, peer|
          # The handler's first send publishes the head, then waits for the
          # connection task to take its message, which the failing body
          # never does.
          peer.write(call_bytes(:watch, "early-producer"))
          wait_until(task, "exchange finished; events #{probe[:events]}") do
            probe[:events].any? { |event| event[0] == :exchange_finish }
          end
          events = probe[:events].take_while { |event| event[0] != :unwound }
          expect(events).to eq([[:inner_closed, false], [:exchange_finish, false]])
        end
      end
    end
  end
end
