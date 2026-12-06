# frozen_string_literal: true

RSpec.describe "Native streaming terminal completion" do
  def rpc
    ConnectRPC::BidiStreamMethod.new(service: "completion.API", name: "Chat", request_type: AsyncHelpers::MESSAGE,
                                     response_type: AsyncHelpers::MESSAGE)
  end

  %i[remote_error remote_success handled_send_failure].each do |scenario|
    it "arbitrates an actual early #{scenario} after native peer response and request rejection" do
      reactor do
        declaration = rpc
        handler = lambda do |_duplex, _|
          raise ConnectRPC::Error.new(:not_found, "early") if scenario == :remote_error
        end
        target = ConnectRPC::Server.new(
          services: [ConnectRPC::Service.new(name: declaration.service, rpcs: [declaration])],
          binding: ConnectRPC::Bindings::GoogleProtobuf.new, handlers: { declaration.path => handler }
        )
        host = ConnectRPC::Async::Host.new(server: target).start
        origin = "http://127.0.0.1:#{host.port}"
        transport = ConnectRPC::Async::Transport.new(origin: origin)
        core = ConnectRPC::Client.new(base_url: origin, transport: transport,
                                      binding: ConnectRPC::Bindings::GoogleProtobuf.new)
        send_failure = nil
        result = begin
          core.bidi_stream(declaration, timeout: nil) do |duplex|
            duplex.headers
            begin
              duplex.send_message(AsyncHelpers::MESSAGE.new(name: "x" * 500_000))
            rescue ConnectRPC::Error => e
              send_failure = e
              raise unless scenario == :handled_send_failure
            end
            duplex.receive
          end
        rescue ConnectRPC::Error => e
          e
        end
        expect(send_failure).to be_a(ConnectRPC::Error)
        expect(send_failure.code).to eq("unavailable")
        if scenario == :handled_send_failure
          expect(result).to be_nil
        else
          expect(result.code).to eq(scenario == :remote_error ? "not_found" : "unavailable")
          # A remote error has no local cause; a local transport failure keeps its own.
          expect(result.cause).to(scenario == :remote_error ? be_nil : be_a(IOError))
        end
        expect(transport.instance_variable_get(:@calls)).to be_empty
        expect(lease_usage(transport)).to eq(0)
      ensure
        transport&.close(grace: 0)
        host&.close(grace: 0)
      end
    end
  end

  # Each completion check after the terminal reads the next session time; the
  # last one repeats. Shortening the gap between the first two shortens the
  # transport's real tail wait.
  def session_clock(times)
    allow_any_instance_of(ConnectRPC.const_get(:Streaming)::Session).to receive(:now) do
      times.size > 1 ? times.shift : times.first
    end
  end

  # Enqueues [:read, allowance] for the tail read once the client enters its
  # HTTP tail.
  def observe_tail(queue)
    tail = false
    allow_any_instance_of(ConnectRPC.const_get(:Streaming)::Session)
      .to receive(:verify_tail).and_wrap_original do |original, expires|
        tail = true
        original.call(expires)
      end
    allow_any_instance_of(AsyncHelpers::INTERNAL::StreamExchange)
      .to receive(:read).and_wrap_original do |original, length, **options|
        queue.enqueue([:read, options[:timeout]]) if tail && length == 1
        original.call(length, **options)
      end
  end

  not_found = '{"error":{"code":"not_found"}}'
  # peer: :eof sends EOF with the terminal, :late sends it once the client
  # waits in its tail and the session clock reads +at+, :held after +at+ real
  # seconds, :cancel cancels instead and :never withholds it.
  scenarios = [
    { name: "late EOF within 30 s without a deadline", timeout: nil, peer: :late, at: 29.9, code: nil,
      allowance: 30.0 },
    { name: "late EOF past 30 s without a deadline", timeout: nil, peer: :late, at: 30.001, code: :unavailable,
      allowance: 30.0 },
    { name: "late remote error EOF past 30 s without a deadline", terminal: not_found, timeout: nil, peer: :late,
      at: 30.001, code: :unavailable, allowance: 30.0 },
    { name: "native tail expiry without a deadline", timeout: nil, peer: :never, clock: [0.0, 29.8],
      code: :unavailable, allowance: 30.0 - 29.8, expired: true },
    { name: "EOF held past one second with a deadline", timeout: 60, peer: :held, at: 1.2, code: nil,
      allowance: nil },
    { name: "late remote error EOF with a deadline", terminal: not_found, timeout: 60, peer: :late, at: 30.001,
      code: :not_found, allowance: nil },
    { name: "missing EOF past one second with a deadline", timeout: 1.5, peer: :never, code: :deadline_exceeded,
      allowance: nil },
    { name: "missing EOF and cancellation", timeout: nil, peer: :cancel, code: :canceled, allowance: 30.0 },
    { name: "remote error with EOF", terminal: not_found, timeout: nil, peer: :eof, code: :not_found,
      allowance: 30.0 },
    { name: "extra byte without a deadline", extra: true, timeout: nil, peer: :never, code: :internal,
      allowance: 30.0 },
    { name: "extra byte with a deadline", extra: true, timeout: 60, peer: :never, code: :internal,
      allowance: nil }
  ]
  scenarios.each do |scenario|
    it "completes an actual terminal tail: #{scenario[:name]}" do
      reactor do |task|
        bound = IO::Endpoint.tcp("127.0.0.1", 0).bound
        tail = Async::Queue.new
        body = AsyncHelpers::INTERNAL::OutputBody.new
        terminal = scenario.fetch(:terminal, "{}")
        peer = task.async(finished: false) do
          raw, = bound.sockets.first.accept
          connection = Async::HTTP::Protocol::HTTP2.server(raw)
          incoming = connection.requests.dequeue
          incoming.send_response(Protocol::HTTP::Response[200, { "content-type" => "application/connect+proto" }, body])
          bytes = [2, terminal.bytesize].pack("CN") + terminal
          bytes += "x" if scenario[:extra]
          body.write(bytes)
          body.close_write if scenario[:peer] == :eof
          Async::Condition.new.wait
        ensure
          connection&.close
          AsyncHelpers::INTERNAL.raw_close(raw)
        end
        origin = "http://127.0.0.1:#{bound.sockets.first.local_address.ip_port}"
        transport = ConnectRPC::Async::Transport.new(origin: origin)
        core = ConnectRPC::Client.new(base_url: origin, transport: transport,
                                      binding: ConnectRPC::Bindings::GoogleProtobuf.new)
        clock = scenario.fetch(:clock, [0.0])
        session_clock(clock)
        observe_tail(tail)
        source = ConnectRPC::CancellationSource.new
        call = task.async do
          core.bidi_stream(rpc, timeout: scenario[:timeout], cancellation: source.token, &:receive)
        rescue ConnectRPC::Error => e
          e
        ensure
          # A call that ends before its tail read cannot leave the example
          # waiting for the tail signal.
          tail.enqueue([:finished])
        end
        signal = tail.dequeue
        expect(signal).to match([:read, anything])
        allowance = signal.last
        case scenario[:peer]
        when :late
          clock.replace([scenario[:at]])
          body.close_write
        when :held
          # Elapsed real time is the behavior under test: EOF later than the
          # former one-second tail bound. The tail read above has started.
          task.sleep(scenario[:at])
          body.close_write
        when :cancel then source.cancel
        end
        result = call.wait
        if scenario[:code]
          expect(result).to be_a(ConnectRPC::Error)
          expect(result.code).to eq(scenario[:code].to_s)
          # Only the transport's own operation expiry is a local failure with a cause.
          expect(result.cause).to(scenario[:expired] ? be_a(AsyncHelpers::INTERNAL::Expired) : be_nil)
        else
          expect(result).to be_nil
        end
        if scenario[:allowance]
          expect(allowance).to be_within(1e-9).of(scenario[:allowance])
        else
          expect(allowance).to be_nil
        end
        expect(lease_usage(transport)).to eq(0)
      ensure
        body&.close
        transport&.close(grace: 0)
        peer&.cancel
        peer&.wait
        bound&.close
      end
    end
  end
end
