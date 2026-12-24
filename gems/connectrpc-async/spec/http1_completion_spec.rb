# frozen_string_literal: true

require_relative "support/http1_client_helpers"

RSpec.describe ConnectRPC::Async::HTTP1Transport, "writer and completion arbitration" do
  include HTTP1ClientHelpers

  [false, true].each do |reported|
    label = reported ? "reported" : "previously unreported"
    it "#{reported ? 'permits' : 'rejects'} HTTP completion after a #{label} writer failure" do
      sent = Async::Promise.new
      peer = lambda do |native, socket, *_|
        native.read_request
        socket.write(http1_wire)
        socket.close
        sent.resolve(nil)
      end
      with_raw_http1(peer: peer) do |transport, origin, _accepted, task|
        transport.open_stream(stream_request(origin)) do |exchange|
          sent.wait
          # These fragments transfer ownership locally. The peer has closed;
          # the native writer must discover the socket failure independently.
          operation = exchange.instance_variable_get(:@operation)
          until operation[:writer_state] == :failed
            exchange.write("x" * 16_384)
            task.yield
          end
          wait_until(task, "native socket writer failure") { operation[:writer_state] == :failed }
          expect(operation[:writer_reported]).to be(false)
          expect { exchange.write("last") }.to raise_error(ConnectRPC::Error) if reported
          expect(exchange.close_send).to be_nil
          expect(exchange.close_send).to be_nil
          expect(exchange.response_head.status).to eq(200)
          expect(exchange.read(2)).to eq("ok")
          expect(exchange.read(1)).to be_nil
          if reported
            expect(exchange.finish(timeout: 1)).to be_nil
          else
            expect { exchange.finish(timeout: 1) }.to raise_error(ConnectRPC::Error) { |e| expect(e.code).to eq("unavailable") }
          end
        end
        expect(transport.instance_variable_get(:@leases)).to be_empty
      end
    end
  end

  # protocol-http1 marks the request as sent even when its writer is stopped, so
  # neither that nor the complete response can stand for a sent request. The
  # peer sends the whole response and resolves `cut` once the request is cut off.
  describe "HTTP 200 whose whole response is available before the request is sent" do
    let(:cut) { Async::Promise.new }
    let(:peer) do
      lambda do |native, socket, _raw, index|
        *, body = native.read_request
        socket.write(http1_wire)
        body.join
      rescue EOFError => e
        cut.resolve([index, e.class])
      end
    end

    # Reads the response and returns the operation and the state in which
    # protocol-http1 leaves the connection when it marks the request as sent.
    def read_response(exchange)
      operation = exchange.instance_variable_get(:@operation)
      native = {}
      allow(operation.fetch(:connection)).to receive(:send_end_stream!).and_wrap_original do |original|
        original.call.tap { native[:end] = operation.fetch(:connection).state }
      end
      expect([exchange.read(2), exchange.read(1)]).to eq(["ok", nil])
      [operation, native]
    end

    def expect_cut_request(native)
      # Idle up to protocol-http1 0.43.0; 0.43.1 closes it, as the body was cut off.
      expect(native[:end]).to eq(:idle).or eq(:closed)
      expect(cut.wait).to eq([1, EOFError])
    end

    def expect_new_connection(transport, origin, accepted)
      transport.open_stream(stream_request(origin)) do |exchange|
        exchange.close_send
        expect([exchange.read(2), exchange.read(1), exchange.finish(timeout: 5)]).to eq(["ok", nil, nil])
      end
      expect(accepted.size).to eq(2)
    end

    it "fails and retires at once when finish times out on the writer, even if the error is handled" do
      with_raw_http1(peer: peer) do |transport, origin, accepted, task|
        expect do
          transport.open_stream(stream_request(origin)) do |exchange|
            operation, native = read_response(exchange)
            expect { exchange.finish(timeout: 0.02) }.to raise_error(ConnectRPC::Error) { |e| expect(e.code).to eq("unavailable") }
            expect(operation.fetch(:writer)).to be_finished
            expect(operation.fetch(:resource).raw).to be_closed
            task.with_timeout(5) { expect_cut_request(native) }
          end
        end.to raise_error(ConnectRPC::Error) { |e| expect(e.code).to eq("unavailable") }
        expect_new_connection(transport, origin, accepted)
      end
    end

    it "fails finish and retires with the call when the writer was stopped" do
      with_raw_http1(peer: peer) do |transport, origin, accepted, task|
        native = transport.open_stream(stream_request(origin)) do |exchange|
          operation, native = read_response(exchange)
          AsyncHelpers::INTERNAL.cancel(operation.fetch(:writer))
          expect { exchange.finish(timeout: 5) }.to raise_error(ConnectRPC::Error) { |e| expect(e.code).to eq("unavailable") }
          native
        end
        task.with_timeout(5) { expect_cut_request(native) }
        expect_new_connection(transport, origin, accepted)
      end
    end
  end

  [false, true].each do |tls|
    it "requires native HTTP EOF before finish and retires after handled rejection over #{tls ? 'TLS' : 'TCP'}" do
      with_http1_peer(response: http1_wire, tls: tls) do |transport, origin|
        operation = nil
        number = nil
        result = transport.open_stream(stream_request(origin)) do |exchange|
          exchange.close_send
          expect(exchange.response_head.status).to eq(200)
          operation = exchange.instance_variable_get(:@operation)
          number = operation.fetch(:resource).raw.fileno
          expect { exchange.finish }.to raise_error(ConnectRPC::Error) { |error| expect(error.code).to eq("unavailable") }
          expect(operation[:eof]).not_to be(true)
          expect(operation[:finished]).not_to be(true)
          :handled
        end
        expect(result).to eq(:handled)
        expect(operation[:cleanup_error]).to be_nil
        expect(operation.fetch(:tasks).keys).to all(be_finished)
        expect(operation.fetch(:cleanup_done)).to be_resolved
        expect(operation.fetch(:resource)).to be_finished
        expect(transport.instance_variable_get(:@idle)).to be_empty
        expect(transport.instance_variable_get(:@leases)).to be_empty
        expect { IO.for_fd(number, autoclose: false) }.to raise_error(Errno::EBADF)
      end
    end
  end

  it "fails and retires if owned body cleanup fails after a complete response" do
    with_http1_peer(response: http1_wire) do |transport, origin|
      expect do
        transport.open_stream(stream_request(origin)) do |exchange|
          exchange.close_send
          expect(exchange.read(2)).to eq("ok")
          expect(exchange.read(1)).to be_nil
          operation = exchange.instance_variable_get(:@operation)
          failure = IOError.new("owned cleanup failed")
          allow(operation.fetch(:input_body)).to receive(:close).and_raise(failure)
          expect { exchange.finish(timeout: 1) }.to raise_error(ConnectRPC::Error) { |e| expect(e.code).to eq("unavailable") }
          expect(operation[:cleanup_error]).to equal(failure)
          expect(operation.fetch(:resource).raw).to be_closed
        end
      end.to raise_error(ConnectRPC::Error)
      expect(transport.instance_variable_get(:@leases)).to be_empty
    end
  end

  it "includes cleanup within the supplied finish timeout" do
    with_http1_peer(response: http1_wire) do |transport, origin|
      expect do
        transport.open_stream(stream_request(origin)) do |exchange|
          exchange.close_send
          expect(exchange.read(2)).to eq("ok")
          expect(exchange.read(1)).to be_nil
          operation = exchange.instance_variable_get(:@operation)
          entered = false
          allow(operation.fetch(:input_body)).to receive(:close) do
            entered = true
            Async::Condition.new.wait
          end
          started = AsyncHelpers::INTERNAL.now
          expect { exchange.finish(timeout: 0.05) }.to raise_error(ConnectRPC::Error)
          expect(entered).to be(true)
          expect(AsyncHelpers::INTERNAL.now - started).to be < 0.12
          expect(operation.fetch(:resource).raw).to be_closed
        end
      end.to raise_error(ConnectRPC::Error)
    end
  end

  outcomes = [[false, false, "unavailable"], [false, true, "unavailable"],
              [true, false, "unavailable"], [true, true, "not_found"], [:handled, false, nil]]
  outcomes.each do |reported, remote_error, code|
    it "arbitrates core CS with reported=#{reported}, remote_error=#{remote_error}, result=#{code || 'success'}" do
      payload = AsyncHelpers::MESSAGE.encode(AsyncHelpers::MESSAGE.new(name: "reply"))
      terminal = remote_error ? '{"error":{"code":"not_found","message":"missing"}}' : "{}"
      bytes = (remote_error ? +"".b : [0, payload.bytesize].pack("CN") + payload) +
              [2, terminal.bytesize].pack("CN") + terminal
      closed = Async::Promise.new
      peer = lambda do |native, socket, *_|
        native.read_request
        socket.write(http1_wire(bytes, fields: "Content-Type: application/connect+proto\r\n"))
        socket.close
        closed.resolve(nil)
      end
      with_raw_http1(peer: peer) do |transport, origin, _accepted, task|
        method = ConnectRPC::ClientStreamMethod.new(service: "h1.Failure", name: "Upload",
                                                    request_type: AsyncHelpers::MESSAGE, response_type: AsyncHelpers::MESSAGE)
        core = ConnectRPC::Client.new(base_url: origin, binding: ConnectRPC::Bindings::GoogleProtobuf.new,
                                      transport: transport)
        invoke = lambda do
          core.client_stream(method) do |writer|
            closed.wait
            operation = transport.instance_variable_get(:@calls).keys.first
            until operation[:writer_state] == :failed
              writer.send_message(AsyncHelpers::MESSAGE.new(name: "x" * 16_000))
              task.yield
            end
            expect(operation[:writer_reported]).to be(false)
            next unless reported

            begin
              writer.send_message(AsyncHelpers::MESSAGE.new(name: "last"))
            rescue ConnectRPC::Error => e
              expect(e.code).to eq("unavailable")
              raise unless reported == :handled
            end
          end
        end
        if code
          expect(&invoke).to raise_error(ConnectRPC::Error) { |e| expect(e.code).to eq(code) }
        else
          expect(invoke.call.message.name).to eq("reply")
        end
        expect(transport.instance_variable_get(:@leases)).to be_empty
      end
    end
  end

  # The writer task records its failure before core's first write, which then
  # surfaces it as unavailable. Core forgives that send, and the OK response
  # decides without the writer's raw failure.
  it "completes an OK server stream without the request writer's failure in its outcome" do
    order = []
    allow_any_instance_of(ConnectRPC::Instrumentation::Handle).to receive(:record_failure)
      .and_wrap_original do |original, error|
        order << :writer_failed if error.is_a?(Errno::EPIPE)
        original.call(error)
      end
    allow_any_instance_of(AsyncHelpers::INTERNAL::HTTP1Exchange).to receive(:write)
      .and_wrap_original do |original, bytes|
        order << :write
        original.call(bytes)
      end
    outcomes = []
    observer = Object.new
    observer.define_singleton_method(:start) { |_| observer }
    observer.define_singleton_method(:processing_finished) { |outcome| outcomes << outcome }
    payload = AsyncHelpers::MESSAGE.encode(AsyncHelpers::MESSAGE.new(name: "reply"))
    bytes = [0, payload.bytesize].pack("CN") + payload + "#{[2, 2].pack('CN')}{}"
    peer = lambda do |_native, socket, *_|
      socket.write(http1_wire(bytes, fields: "Content-Type: application/connect+proto\r\n"))
    end
    # The head is buffered and the connection open when its flush fails.
    allow_any_instance_of(AsyncHelpers::INTERNAL::HTTP1Connection).to receive(:write_request)
      .and_wrap_original do |original, *arguments|
        original.call(*arguments)
        raise Errno::EPIPE, "request head flush"
      end
    with_raw_http1(peer: peer) do |transport, origin|
      method = ConnectRPC::ServerStreamMethod.new(service: "h1.Early", name: "Watch",
                                                  request_type: AsyncHelpers::MESSAGE, response_type: AsyncHelpers::MESSAGE)
      core = ConnectRPC::Client.new(base_url: origin, binding: ConnectRPC::Bindings::GoogleProtobuf.new,
                                    transport: transport,
                                    instrumentation: ConnectRPC::Instrumentation.new(subscribers: [observer]))
      received = []
      core.server_stream(method, AsyncHelpers::MESSAGE.new) { |reader| reader.each { |message| received << message } }
      # Later records of the same failure follow; the first precedes the write.
      expect(order.first(2)).to eq(%i[writer_failed write])
      expect(received.map(&:name)).to eq(["reply"])
      expect(outcomes.map { |outcome| [outcome.code, outcome.error] }).to eq([["OK", nil]])
      expect(transport.instance_variable_get(:@leases)).to be_empty
    end
  end

  it "preserves reuse after a fully delivered remote error and core abandonment" do
    terminal = '{"error":{"code":"not_found","message":"missing"}}'
    body = [2, terminal.bytesize].pack("CN") + terminal
    wire = http1_wire(body, fields: "Content-Type: application/connect+proto\r\n")
    with_http1_peer(response: wire) do |transport, origin, accepted|
      method = ConnectRPC::ServerStreamMethod.new(service: "h1.Error", name: "Watch",
                                                  request_type: AsyncHelpers::MESSAGE, response_type: AsyncHelpers::MESSAGE)
      core = ConnectRPC::Client.new(base_url: origin, binding: ConnectRPC::Bindings::GoogleProtobuf.new,
                                    transport: transport)
      2.times do
        expect do
          core.server_stream(method, AsyncHelpers::MESSAGE.new) { |reader| reader.each { |_| nil } }
        end.to raise_error(ConnectRPC::Error) { |e| expect(e.code).to eq("not_found") }
      end
      expect(accepted.size).to eq(1)
    end
  end

  describe "core's terminal tail over a withheld chunked EOF" do
    let(:release) { Async::Promise.new }
    let(:tail) { Async::Queue.new }

    # Writes the terminal chunk, then ends the body (:eof) or drops the
    # connection without the last chunk (:truncate) once released.
    def tail_peer(terminal)
      release = self.release
      lambda do |native, socket, *_|
        incoming = native.read_request
        incoming.last&.each { |_| nil }
        body = [2, terminal.bytesize].pack("CN") + terminal
        socket.write("HTTP/1.1 200 OK\r\nContent-Type: application/connect+proto\r\n" \
                     "Transfer-Encoding: chunked\r\n\r\n#{body.bytesize.to_s(16)}\r\n#{body}\r\n")
        case release.wait
        when :eof then socket.write("0\r\n\r\n")
        when :truncate then socket.close
        end
        Async::Condition.new.wait
      end
    end

    # Each completion check after the terminal reads the next session time;
    # the last one repeats. Enqueues [:tail, expires] once the client enters
    # its HTTP tail, where nil expires leaves the tail to the RPC deadline.
    def control_tail(clock = [0.0])
      allow_any_instance_of(ConnectRPC.const_get(:Streaming)::Session).to receive(:now) do
        clock.size > 1 ? clock.shift : clock.first
      end
      tail = self.tail
      allow_any_instance_of(ConnectRPC.const_get(:Streaming)::Session)
        .to receive(:verify_tail).and_wrap_original do |original, expires|
          tail.enqueue([:tail, expires])
          original.call(expires)
        end
    end

    # Enqueues [:finished] when the call ends, so a call that fails before
    # its tail cannot leave the example waiting for the tail signal.
    def watch(transport, origin, task, options)
      tail = self.tail
      method = ConnectRPC::ServerStreamMethod.new(service: "h1.Tail", name: "Watch",
                                                  request_type: AsyncHelpers::MESSAGE, response_type: AsyncHelpers::MESSAGE)
      core = ConnectRPC::Client.new(base_url: origin, binding: ConnectRPC::Bindings::GoogleProtobuf.new,
                                    transport: transport)
      task.async do
        core.server_stream(method, AsyncHelpers::MESSAGE.new, **options) { |reader| reader.each { |_| nil } }
      rescue ConnectRPC::Error => e
        e
      ensure
        tail.enqueue([:finished])
      end
    end

    after { release.resolve(nil) unless release.resolved? }

    it "accepts EOF held past one second within the RPC deadline" do
      control_tail
      with_raw_http1(peer: tail_peer("{}")) do |transport, origin, _accepted, task|
        call = watch(transport, origin, task, { timeout: 60 })
        expect(tail.dequeue).to eq([:tail, nil])
        # Elapsed real time is the behavior under test: EOF later than the
        # former one-second tail bound, after the client entered its tail.
        task.sleep(1.2)
        release.resolve(:eof)
        expect(call.wait).to be_nil
      end
    end

    it "fails a tail without EOF past one second with deadline_exceeded at the RPC deadline" do
      control_tail
      with_raw_http1(peer: tail_peer("{}")) do |transport, origin, _accepted, task|
        call = watch(transport, origin, task, { timeout: 1.5 })
        expect(tail.dequeue).to eq([:tail, nil])
        expect(call.wait.code).to eq("deadline_exceeded")
        expect(transport.instance_variable_get(:@leases)).to be_empty
      end
    end

    it "applies core's absolute tail bound to a withheld EOF with a nil RPC deadline" do
      # The tail's real allowance is the 0.2 s left of its 30 s bound.
      control_tail([0.0, 29.8])
      with_raw_http1(peer: tail_peer("{}")) do |transport, origin, _accepted, task|
        call = watch(transport, origin, task, { timeout: nil })
        expect(tail.dequeue).to eq([:tail, 30.0])
        error = call.wait
        expect(error.code).to eq("unavailable")
        # The transport's own tail read expired, not core's later check.
        expect(error.message).to eq("HTTP/1 transport failed: timed out")
        expect(transport.instance_variable_get(:@leases)).to be_empty
      end
    end

    # connect-go ignores an uncoded read error after a complete end-stream
    # message; core keeps the terminal a candidate until its tail succeeds.
    it "lets a truncated tail fail a fully received remote error" do
      control_tail
      with_raw_http1(peer: tail_peer('{"error":{"code":"not_found"}}')) do |transport, origin, _accepted, task|
        call = watch(transport, origin, task, { timeout: 60 })
        expect(tail.dequeue).to eq([:tail, nil])
        release.resolve(:truncate)
        expect(call.wait.code).to eq("unavailable")
        expect(transport.instance_variable_get(:@leases)).to be_empty
      end
    end
  end
end
