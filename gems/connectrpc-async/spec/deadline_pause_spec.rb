# frozen_string_literal: true

$LOAD_PATH.unshift(File.expand_path("../../../spec/fixtures/generation/ruby", __dir__))
require "generation/streaming_connect"
require_relative "support/clock_pause"
require_relative "support/http1_client_helpers"

# No client wait that a call's deadline bounds may end before that deadline: the
# call would report unavailable while its deadline is still ahead (#416).
RSpec.describe "Client waits bounded by the call's deadline" do
  include ClockPause
  include HTTP1ClientHelpers

  mixed = GenerationFixture::Streaming::Mixed

  # Serves the generated Mixed service, whose handlers neither read nor answer
  # anything but a lookup of "warm".
  silent_server = lambda do
    held = ->(*) { Async::Promise.new.wait }
    lookup = ->(message, _) { message.name == "warm" ? message : held.call }
    ConnectRPC::Server.new(services: [mixed::SERVICE], binding: ConnectRPC::Bindings::GoogleProtobuf.new,
                           handlers: mixed.handlers(lookup: lookup, watch: held, collect: held, chat: held))
  end

  define_method(:lookup_request) do |origin, name = "", deadline: nil|
    request("#{origin}#{mixed::LOOKUP.path}", headers: { "content-type" => ["application/proto"] },
                                              body: GenerationFixture::Streaming::Item.new(name: name).to_proto,
                                              deadline: deadline)
  end

  def open_request(origin, method, deadline)
    ConnectRPC::StreamRequest.new(url: URI("#{origin}#{method.path}"), http_method: "POST", deadline: deadline,
                                  headers: { "content-type" => ["application/connect+proto"] })
  end

  define_method(:with_silent_host) do |&block|
    reactor do |task|
      host = deadline_host(server: silent_server.call)
      origin = "http://127.0.0.1:#{host.port}"
      transport = ConnectRPC::Async::Transport.new(origin: origin)
      expect(transport.call(lookup_request(origin, "warm")).status).to eq(200)
      block.call(transport, origin, task)
      expect(lease_usage(transport)).to eq(0)
    ensure
      transport&.close(grace: 0)
      host&.close(grace: 0)
    end
  end

  # An HTTP/2 peer that ignores the call's timeout header. It refuses the first
  # /refused, answers other paths and never answers /held.
  def with_raw_http2
    reactor do |task|
      bound = IO::Endpoint.tcp("127.0.0.1", 0).bound
      refused = false
      peer = ConnectionPeer::RecordingServer.new(task, bound.sockets.first) do |incoming|
        if incoming.path == "/refused" && !refused
          refused = true
          next incoming.stream.send_reset_stream(Protocol::HTTP2::Error::REFUSED_STREAM)
        end
        incoming.path == "/held" ? Async::Promise.new.wait : incoming.read
        incoming.send_response(Protocol::HTTP::Response[200, {}, [incoming.path]])
      end
      origin = "http://127.0.0.1:#{bound.sockets.first.local_address.ip_port}"
      transport = ConnectRPC::Async::Transport.new(origin: origin)
      yield transport, origin, task, peer
      expect(lease_usage(transport)).to eq(0)
    ensure
      transport&.close(grace: 0)
      peer&.stop
      bound&.close
    end
  end

  def unanswered = ->(native, *) { native.read_request && Async::Promise.new.wait }
  def held_handshake = { tls: true, before_handshake: ->(*) { Async::Promise.new.wait } }

  # Runs an HTTP/1.1 stream up to its response's EOF, then holds the close of
  # its body, so finish waits in its cleanup.
  def with_held_close(deadline, cancellation: nil)
    with_http1_peer(response: http1_wire) do |transport, origin, *|
      entered = Async::Promise.new
      transport.open_stream(stream_request(origin, deadline: deadline, cancellation: cancellation)) do |exchange|
        exchange.close_send
        expect([exchange.read(2), exchange.read(1)]).to eq(["ok", nil])
        body = exchange.instance_variable_get(:@operation).fetch(:input_body)
        allow(body).to receive(:close) do
          entered.resolve(nil)
          Async::Promise.new.wait
        end
        yield exchange, entered
      ensure
        expect(entered).to be_resolved
      end
    ensure
      expect(transport.instance_variable_get(:@leases)).to be_empty
    end
  end

  # A call of /refused, its outcome from deadline_outcome, and its response.
  refused_call = Struct.new(:task, :gate, :peer, :resource, :response) do
    def outcome = task.wait
    def finished? = task.finished?
  end

  # Starts a call of /refused whose DATA is held inside its frame, and yields
  # once the peer's refusal has it wait for that output before the retry.
  define_method(:with_refused_output) do |deadline, &block|
    with_raw_http2 do |transport, origin, task, peer|
      expect(transport.call(request("#{origin}/warm")).body).to eq("/warm")
      resource = transport.instance_variable_get(:@resources).first
      gate = FrameGate.new(resource.socket, frame_type: Protocol::HTTP2::DataFrame::TYPE)
      engine_probe(resource.connection).socket = gate
      gate.armed = true
      call = refused_call.new(nil, gate, peer, resource)
      call.task = task.async(finished: false) do
        deadline_outcome(deadline) do
          call.response = transport.call(request("#{origin}/refused", body: "x" * 4096, deadline: deadline))
        end
      end
      gate.started.dequeue
      operation = transport.instance_variable_get(:@calls).keys.first
      wait_until(task, "the retry to wait for the refused output") { operation[:refused_output] || call.finished? }
      block.call(call, task)
      expect(gate.writer).to be_finished
    ensure
      gate&.release&.enqueue(true)
    end
  end

  # A pause is longer than the cleanup allowance, which also bounds some waits.
  # This widens the allowance and returns what restores it.
  def widen_allowance
    usual = AsyncHelpers::INTERNAL::CLEANUP_SECONDS
    stub_const("ConnectRPC::Async::Internal::CLEANUP_SECONDS", 30)
    -> { stub_const("ConnectRPC::Async::Internal::CLEANUP_SECONDS", usual) }
  end

  ClockPause::CLOCKS.each do |kind|
    context "with a pause as the wait starts, on a #{kind} clock" do
      let(:deadline) { pausable_deadline(kind) }

      after { expect(deadline).to be_paused }

      it "ends a unary call by its deadline over HTTP/2" do
        with_silent_host do |transport, origin|
          deadline.pause_in(:perform_call)
          expect_deadline_exceeded(deadline) { transport.call(lookup_request(origin, deadline: deadline)) }
        end
      end

      it "ends a stream's opening by its deadline over HTTP/2" do
        with_silent_host do |transport, origin, task|
          connection = transport.instance_variable_get(:@resources).first.connection
          release = Async::Promise.new
          holder = task.async { engine_probe(connection).hold_writes { release.wait } }
          deadline.pause_in(:stream_operation)
          expect_deadline_exceeded(deadline) do
            transport.open_stream(open_request(origin, mixed::CHAT, deadline)) { raise "The stream opened" }
          end
        ensure
          release&.resolve(nil)
          holder&.wait
        end
      end

      {
        "response head" => :response_head,
        "write" => ->(exchange) { loop { exchange.write("x" * 16_384) } },
        "finish" => :finish
      }.each do |label, operation|
        it "ends a stream's #{label} by its deadline over HTTP/2" do
          with_silent_host do |transport, origin|
            expect_deadline_exceeded(deadline) do
              transport.open_stream(open_request(origin, mixed::CHAT, deadline)) do |exchange|
                deadline.pause_in(:stream_operation)
                expect_deadline_exceeded(deadline) { operation.to_proc.call(exchange) }
              end
            end
          end
        end
      end

      it "ends an HTTP/2 retry's wait for the refused output by the deadline" do
        deadline.pause_in(:retire_refused, &widen_allowance)
        with_refused_output(deadline) do |call|
          expect(call.outcome).to eq(["deadline_exceeded", 0.0])
          expect(call.peer.headers_frames.size).to eq(2)
        end
      end

      it "ends a unary call by its deadline over HTTP/1.1" do
        with_raw_http1(peer: unanswered) do |transport, origin|
          deadline.pause_in(:operate)
          expect_deadline_exceeded(deadline) { transport.call(request(origin, deadline: deadline)) }
        end
      end

      it "ends a stream's read by its deadline over HTTP/1.1" do
        with_raw_http1(peer: unanswered) do |transport, origin|
          expect_deadline_exceeded(deadline) do
            transport.open_stream(stream_request(origin, deadline: deadline)) do |exchange|
              deadline.pause_in(:operate)
              expect_deadline_exceeded(deadline) { exchange.read(1) }
            end
          end
        end
      end

      it "ends a connection setup by the deadline over HTTP/1.1" do
        with_raw_http1(peer: unanswered, **held_handshake) do |transport, origin|
          deadline.pause_in(:setup)
          expect_deadline_exceeded(deadline) { transport.call(request(origin, deadline: deadline)) }
        end
      end

      it "ends the cleanup after finish by the deadline over HTTP/1.1" do
        restore = widen_allowance
        expect_deadline_exceeded(deadline) do
          with_held_close(deadline) do |exchange|
            deadline.pause_in(:cleanup, &restore)
            expect_deadline_exceeded(deadline) { exchange.finish }
          end
        end
      end

      # These waits always report deadline_exceeded, so what a pause could
      # break is that the caller waits until the deadline.
      context "through ThreadedTransport" do
        define_method(:with_threaded_host) do |&block|
          host = threaded_host(server: silent_server.call)
          origin = "http://127.0.0.1:#{host.peer.port}"
          transport = threaded(origin: origin)
          block.call(transport, origin)
        ensure
          transport&.close(grace: 0)
          host&.stop
        end

        it "ends a unary call no earlier than its deadline" do
          with_threaded_host do |transport, origin|
            deadline.pause_in(:await)
            expect_deadline_exceeded(deadline) { transport.call(lookup_request(origin, deadline: deadline)) }
          end
        end

        it "ends a stream operation no earlier than its deadline" do
          with_threaded_host do |transport, origin|
            expect_deadline_exceeded(deadline) do
              transport.open_stream(open_request(origin, mixed::WATCH, deadline)) do |exchange|
                deadline.pause_in(:await_stream)
                expect_deadline_exceeded(deadline) { exchange.response_head }
              end
            end
          end
        end

        it "keeps a stream operation's own timeout running through the pause while the owner is stalled" do
          stub_const("ClockPause::LEFT", 0.5)
          with_threaded_host do |transport, origin|
            outcome = gate = nil
            expect do
              transport.open_stream(open_request(origin, mixed::WATCH, deadline)) do |exchange|
                gate = hold_owner(transport)
                deadline.pause_in(:await_stream)
                outcome = deadline_outcome(deadline) { exchange.response_head(timeout: 0.05) }
              end
            end.to raise_error(ConnectRPC::Error)
            expect(outcome).to match(["unavailable", be_positive])
          ensure
            gate&.push(true)
          end
        end
      end
    end

    it "reports deadline_exceeded from HTTP/1.1 finish itself when its cleanup outlasts the deadline (#{kind} clock)" do
      widen_allowance
      deadline = pausable_deadline(kind)
      expect_deadline_exceeded(deadline) do
        with_held_close(deadline) do |exchange, entered|
          Async::Task.current.async do
            entered.wait
            advance_clock(deadline.remaining - ClockPause::LEFT)
          end
          expect_deadline_exceeded(deadline) { exchange.finish }
        end
      end
    end
  end

  it "reports canceled from HTTP/1.1 finish itself when its call is cancelled during a failed cleanup" do
    stub_const("ConnectRPC::Async::Internal::CLEANUP_SECONDS", 0.2)
    source = ConnectRPC::CancellationSource.new
    finish_error = nil
    expect do
      with_held_close(nil, cancellation: source.token) do |exchange, entered|
        Async::Task.current.async do
          entered.wait
          source.cancel
        end
        exchange.finish
      rescue ConnectRPC::Error => e
        finish_error = e
      end
    end.to raise_error(ConnectRPC::Error)
    expect(finish_error.code).to eq("canceled")
  end

  # An exhausted enumerator raises StopIteration, which Kernel.loop would turn
  # into the wait's result.
  it "never takes a result for an unanswered HTTP/2 call from its clock's own error" do
    with_raw_http2 do |transport, origin, _task, peer|
      samples = [:response, "not an answer"].each.tap { |all| 2.times { all.next } }
      raised = false
      clock = lambda do
        next 0.0 if raised || peer.headers_frames.empty?

        raised = true
        samples.next
      end
      expect { transport.call(request("#{origin}/held", deadline: ConnectRPC::Deadline.new(0.1, clock: clock))) }
        .to raise_error(ConnectRPC::Error) { |error| expect(error.cause).to be_a(StopIteration) }
      expect(peer.accepted).to eq(1)
    end
  end

  # The owner thread follows the clock, but its caller gives up after one
  # allowance, inside a reactor too.
  { "a plain thread" => ->(&call) { call.call }, "an Async task" => ->(&call) { Sync(&call) } }.each do |label, run|
    it "ends an HTTP/2 ThreadedTransport call from #{label} one cleanup allowance later over a stopped clock" do
      allowance = 0.5
      stub_const("ConnectRPC::Async::Internal::CLEANUP_SECONDS", allowance)
      peer = threaded_recording_peer do |incoming|
        incoming.send_response(Protocol::HTTP::Response[200, {}, []]) unless incoming.path == "/held"
      end
      origin = "http://127.0.0.1:#{peer.peer.port}"
      transport = threaded(origin: origin)
      expect(transport.call(request("#{origin}/warm")).status).to eq(200)
      deadline = ClockPause::StoppedClock.new.deadline
      started = AsyncHelpers::INTERNAL.now
      held = request("#{origin}/held", deadline: deadline)
      outcome = run.call { deadline_outcome(deadline) { transport.call(held) } }
      expect(outcome).to match(["deadline_exceeded", be_positive])
      expect(AsyncHelpers::INTERNAL.now - started).to be >= allowance
      expect(peer.peer.headers_frames.size).to eq(2)
    ensure
      transport&.close(grace: 0)
      peer&.stop
    end
  end

  describe "on a custom clock slower than real time" do
    # Yields the reactor's task and a proc that makes a call which never gets
    # an answer.
    def with_unanswered_call(kind, deadline, cancellation: nil, **options)
      if kind.start_with?("an HTTP/2")
        with_raw_http2 do |transport, origin, task, peer|
          outgoing = kind.include?("unary") ? request("#{origin}/held", deadline: deadline) : nil
          outgoing ||= open_request(origin, Struct.new(:path).new("/held"), deadline)
          outgoing.cancellation = cancellation
          stream = -> { transport.open_stream(outgoing, &:response_head) }
          yield task, kind.include?("unary") ? -> { transport.call(outgoing) } : stream
          expect(peer.accepted).to eq(1)
        end
      else
        options.update(held_handshake) if kind.include?("setup")
        with_raw_http1(peer: unanswered, **options) do |transport, origin, accepted, task|
          outgoing = request(origin, deadline: deadline)
          outgoing.cancellation = cancellation
          yield task, -> { transport.call(outgoing) }
          expect(accepted.size).to eq(1)
        end
      end
    end

    ["an HTTP/2 unary call", "an HTTP/2 stream operation", "an HTTP/1.1 unary call",
     "an HTTP/1.1 connection setup"].each do |kind|
      it "ends #{kind} by the deadline's own clock" do
        started = nil
        clock = -> { started ? (AsyncHelpers::INTERNAL.now - started) / 4 : 0.0 }
        deadline = ConnectRPC::Deadline.new(0.1, clock: clock)
        with_unanswered_call(kind, deadline) do |_task, call|
          started = AsyncHelpers::INTERNAL.now
          expect_deadline_exceeded(deadline, &call)
        end
      end

      it "polls a stopped clock at a bounded rate and stays cancellable during #{kind}" do
        clock = ClockPause::StoppedClock.new
        source = ConnectRPC::CancellationSource.new
        with_unanswered_call(kind, clock.deadline, cancellation: source.token) do |task, call|
          running = task.async(finished: false) { deadline_outcome(clock.deadline, &call).first }
          wait_until(task, "the first rechecks") { clock.reads >= 30 || running.finished? }
          started = AsyncHelpers::INTERNAL.now
          first = clock.reads
          wait_until(task, "more rechecks") { clock.reads >= first + 60 || running.finished? }
          expect(running).not_to be_finished
          # At most two waits run at once, and each reads the clock three times
          # per 10 ms recheck, so these reads take at least 90 ms.
          expect(AsyncHelpers::INTERNAL.now - started).to be > 0.08
          source.cancel
          expect(running.wait).to eq("canceled")
        end
      end
    end

    it "leaves a connect timeout its unavailable error and :timeout outcome over a stopped clock" do
      events = []
      clock = ClockPause::StoppedClock.new
      options = { connect_timeout: 0.1, connection_observer: ->(event) { events << event } }
      with_unanswered_call("an HTTP/1.1 connection setup", clock.deadline, **options) do |_task, call|
        expect(&call).to raise_error(ConnectRPC::Error, "HTTP/1 transport failed: timed out") { |error|
          expect(error.code).to eq("unavailable")
        }
        expect(attempt_outcomes(events)).to eq([:timeout])
      end
    end

    it "resends an HTTP/2 call whose refused output retires while a stopped clock is polled" do
      stub_const("ConnectRPC::Async::Internal::CLEANUP_SECONDS", 5)
      clock = ClockPause::StoppedClock.new
      with_refused_output(clock.deadline) do |call, task|
        reads = clock.reads
        wait_until(task, "rechecks") { clock.reads >= reads + 30 || call.finished? }
        expect([call.finished?, call.gate.writer.finished?, call.peer.headers_frames.size]).to eq([false, false, 2])
        call.gate.release.enqueue(true)
        expect(call.outcome.first).to be_nil
        expect(call.response.body).to eq("/refused")
        expect([call.peer.accepted, call.peer.headers_frames.size]).to eq([1, 3])
        expect(call.resource).not_to be_finished
      end
    end

    it "fails an HTTP/2 call whose refused output outlasts the cleanup allowance over a stopped clock" do
      stub_const("ConnectRPC::Async::Internal::CLEANUP_SECONDS", 0.3)
      clock = ClockPause::StoppedClock.new
      started = AsyncHelpers::INTERNAL.now
      with_refused_output(clock.deadline) do |call|
        expect(call.outcome.first).to eq("unavailable")
        expect(AsyncHelpers::INTERNAL.now - started).to be > 0.3
        expect([call.peer.accepted, call.peer.headers_frames.size]).to eq([1, 2])
        expect(call.resource).to be_finished
      end
    end
  end

  { "the default clock" => -> { ConnectRPC::Deadline.new(5) },
    "a stopped clock" => -> { ClockPause::StoppedClock.new.deadline } }.each do |label, build|
    it "keeps unavailable for an HTTP/2 stream operation's own timeout before the deadline on #{label}" do
      deadline = build.call
      elapsed = nil
      with_raw_http2 do |transport, origin|
        code, left = deadline_outcome(deadline) do
          transport.open_stream(open_request(origin, Struct.new(:path).new("/held"), deadline)) do |exchange|
            started = AsyncHelpers::INTERNAL.now
            exchange.response_head(timeout: 0.05)
          ensure
            elapsed = AsyncHelpers::INTERNAL.now - started
          end
        end
        expect(code).to eq("unavailable")
        expect(left).to be_positive
        expect(elapsed).to be >= 0.05
      end
    end

    it "keeps unavailable for an HTTP/1.1 stream operation's own timeout before the deadline on #{label}" do
      deadline = build.call
      elapsed = nil
      with_raw_http1(peer: unanswered) do |transport, origin|
        code, left = deadline_outcome(deadline) do
          transport.open_stream(stream_request(origin, deadline: deadline)) do |exchange|
            started = AsyncHelpers::INTERNAL.now
            exchange.read(1, timeout: 0.05)
          ensure
            elapsed = AsyncHelpers::INTERNAL.now - started
          end
        end
        expect(code).to eq("unavailable")
        expect(left).to be_positive
        expect(elapsed).to be >= 0.05
      end
    end
  end

  # The task fails between two parts of the extended wait.
  it "raises a joined task's own expiry once and unchanged when it lands as the wait is extended" do
    internal = AsyncHelpers::INTERNAL
    reactor do |task|
      failure = internal::Expired.new("the task's own")
      fail = Async::Promise.new
      joined = task.async(finished: false) do
        fail.wait
        raise failure
      end
      extensions = 0
      expect do
        internal.wait(joined, internal.now) do
          last = (extensions += 1) == 3
          fail.resolve(nil) if last
          internal.now + (last ? 5 : 0.01)
        end
      end.to raise_error(internal::Expired) { |error| expect(error).to equal(failure) }
      expect(extensions).to eq(3)
    end
  end
end
