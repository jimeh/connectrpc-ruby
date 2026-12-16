# frozen_string_literal: true

require "weakref"
require_relative "support/observation"

# connection_observer: (instrumentation plan D7) through core's
# ConnectionObserver and a recorder. Expected states and counts come from
# the peer and the calls each example drives; waits are on observed events,
# hold points and peer events.
RSpec.describe "Connection observer" do
  after { @scripted&.each(&:call) }

  def observed(gate: nil, **)
    log = ObservedLog.new(gate: gate)
    [hyper(connection_observer: log, **), log]
  end

  def closed_port
    server = TCPServer.new("127.0.0.1", 0)
    server.addr[1].tap { server.close }
  end

  def frame(type, flags, stream, payload = "".b)
    [payload.bytesize].pack("N")[1, 3] + [type, flags, stream].pack("CCN") + payload
  end

  # An HTTP/2 server scripted at the byte level: on each connection it reads
  # the client's preface, writes `reply`, then only reads. With `tls` it
  # first negotiates h2 with the peer's server certificate, after
  # `accept_delay` seconds.
  def scripted_server(reply, tls: false, accept_delay: nil)
    listener = TCPServer.new("127.0.0.1", 0)
    port = listener.addr[1]
    context = scripted_tls if tls
    sockets = Queue.new
    acceptor = Thread.new do
      Thread.current.report_on_exception = false
      loop do
        socket = listener.accept
        sockets << socket
        Thread.new(socket) { |client| serve_scripted(client, context, reply, sockets, accept_delay) }
      end
    rescue IOError, SystemCallError
      nil
    end
    (@scripted ||= []) << lambda do
      listener.close
      acceptor.join(5)
      sockets.pop.close until sockets.empty?
    end
    "#{tls ? 'https' : 'http'}://127.0.0.1:#{port}"
  end

  def serve_scripted(client, context, reply, sockets, accept_delay)
    Thread.current.report_on_exception = false
    if context
      # The time spent before the handshake completes is what a preface
      # deadline spec measures, so this wall-clock wait is deliberate.
      sleep(accept_delay) if accept_delay
      client = OpenSSL::SSL::SSLSocket.new(client, context).tap(&:accept)
      sockets << client
    end
    client.read(24)
    client.write(reply)
    loop { client.readpartial(4096) }
  rescue IOError, SystemCallError, OpenSSL::SSL::SSLError
    nil
  end

  def scripted_tls
    context = OpenSSL::SSL::SSLContext.new
    context.add_certificate(OpenSSL::X509::Certificate.new(File.read(File.join(peer.certs, "server.pem"))),
                            OpenSSL::PKey.read(File.read(File.join(peer.certs, "server.key"))))
    context.alpn_select_cb = ->(protocols) { "h2" if protocols.include?("h2") }
    context
  end

  def ok(origin, transport, scenario = "ok", **)
    raw_call(origin, scenario, transport: transport, protocol: :connect, **).message
  end

  def code_of(&) = error_of(&)&.code

  def observer_threads = Thread.list.select { |thread| thread.name == "connectrpc-hyper observer" && thread.alive? }
  def observer_thread(transport) = transport.instance_variable_get(:@observation_thread)

  # Waits for the observer thread to exit after the final state, then
  # expects the last event to be `:state_changed` to `closed` with zero
  # counts. Returns every event.
  def expect_closed_last(transport, log)
    log.settle(:closed)
    expect(observer_thread(transport).join(10)).to be_truthy
    events = log.events
    last = events.last
    expect([last.type, last.state, last.active, last.draining, last.pending_calls])
      .to eq([:state_changed, :closed, 0, 0, 0])
    events
  end

  describe "verdicts" do
    it "publishes a refused verdict with its duration and moves to transient_failure" do
      transport, log = observed
      expect(code_of { ok("http://127.0.0.1:#{closed_port}", transport) }).to eq("unavailable")
      log.settle(:transient_failure)
      attempt, = log.of(:attempt_finished)
      expect([log.outcomes(:attempt_finished), attempt.duration]).to match([[:refused], be_positive])
      expect(log.recorder.gauges).to eq([[:transient_failure], 0, 0, 0])
      expect(log.recorder.attempts).to eq("refused" => 1)
    end

    # The tap's reader parks on the server's SETTINGS, so h2 has not read
    # them: the dial is open, its caller pending, and nothing is ready.
    it "stays connecting until h2 accepted the server's SETTINGS, then publishes ready" do
      transport, log = observed
      native_driver = driver(transport)
      native_driver.hold("wire:settings", 10)
      call = Thread.new { ok(peer["raw"], transport) }
      wait_until("the server's SETTINGS held") { native_driver.reached("wire:settings") == 1 }
      log.settle(:connecting, [0, 0, 1])
      expect(native_driver.observation).to eq([:connecting, 0, 0, 1, 1, 0])
      expect(log.of(:attempt_finished)).to be_empty
      native_driver.release("wire:settings")
      expect(call.value).to eq(MSG.new)
      log.settle(:ready, [1, 0, 0])
      expect(log.outcomes(:attempt_finished)).to eq([:ready])
      # A successful dial with no later traffic leaves the recorder ready.
      expect(log.recorder.gauges).to eq([[:ready], 1, 0, 0])
    ensure
      native_driver&.release("wire:settings")
    end

    # connect:handshaken parks the dial between the handshake and the
    # preface wait for a known time; both verdicts' durations include it.
    it "measures a ready and a failed verdict from dial start, across the time before the preface" do
      transport, log = observed(**tls_options)
      rejected = driver(transport)
      rejected.hold("connect:handshaken", 0.3)
      expect(code_of { ok(peer["connect_mtls"], transport) }).to eq("unavailable")
      log.wait("the rejection's verdict") { |events| events.any? { |event| event.type == :attempt_finished } }
      mtls, log2 = observed(**tls_options(mtls: true))
      accepted = driver(mtls)
      accepted.hold("connect:handshaken", 0.3)
      mtls_client = client(peer["connect_mtls"], transport: mtls, protocol: :connect)
      expect(mtls_client.unary(MSG.new, timeout: 5).message).to eq(MSG.new)
      log2.settle(:ready, [1, 0, 0])
      failed, = log.of(:attempt_finished)
      ready, = log2.of(:attempt_finished)
      expect([failed.outcome, ready.outcome]).to match([eq(:tls).or(eq(:closed)), :ready])
      expect([failed.duration, ready.duration]).to all(be >= 0.3)
    ensure
      [rejected, accepted].each { |held| held&.release("connect:handshaken") }
    end

    # h2 fails the connection for the invalid frames. A valid GOAWAY before
    # any SETTINGS fails the dial through the tap: the connection's
    # dispatcher task is held unpolled, so its end cannot. connect_timeout
    # stays short, so a dial that missed the GOAWAY fails as :timeout.
    {
      "a SETTINGS frame on stream 1" => [[4, 0, 1, ""], :protocol, false],
      "a GOAWAY on stream 1" => [[7, 0, 1, [0, 0].pack("NN")], :protocol, false],
      "a GOAWAY shorter than 8 bytes" => [[7, 0, 0, [0].pack("N")], :protocol, false],
      "a NO_ERROR GOAWAY" => [[7, 0, 0, [0, 0].pack("NN")], :closed, true],
      "a GOAWAY with PROTOCOL_ERROR" => [[7, 0, 0, [0, 2].pack("NN")], :protocol, true]
    }.each do |name, ((type, flags, stream, payload), outcome, tap)|
      it "fails the verdict for #{name} in place of the server's SETTINGS, never ready" do
        origin = scripted_server(frame(type, flags, stream, payload.b))
        transport, log = observed(connect_timeout: 2)
        native_driver = driver(transport)
        native_driver.hold("wire:settings", 0)
        native_driver.hold("dispatcher", 10) if tap
        error = error_of { ok(origin, transport) }
        expect([error&.code, error&.message]).to eq(["unavailable", "HTTP transport failed: connection closed"])
        log.settle(:transient_failure)
        expect(log.outcomes(:attempt_finished)).to eq([outcome])
        expect(log.events.map(&:state)).not_to include(:ready)
        # The tap recognised SETTINGS (or gave up reading) all the same.
        expect(native_driver.reached("wire:settings")).to eq(type == 4 ? 1 : 0)
      ensure
        %w[wire:settings dispatcher].each { |point| native_driver&.release(point) }
      end
    end

    it "fails per-call and pooled dials whose server ends the connection before its preface" do
      %i[pooled per_call].each do |connections|
        transport, log = observed(connections: connections, **tls_options)
        expect(code_of { ok(peer["connect_mtls"], transport) }).to eq("unavailable")
        log.settle(:transient_failure)
        expect(log.outcomes(:attempt_finished)).to contain_exactly(eq(:tls).or(eq(:closed)))
      end
    end
  end

  describe "preface deadline" do
    # A TLS peer that completes its side of the TLS handshake only after
    # 0.5 s, then never sends SETTINGS. Half of the 1 s connect_timeout is
    # spent before the handshake completes, so a timer restarted at the
    # handshake would fail the dial at about 1.5 s. Call deadlines are 5 s.
    { pooled: 2, per_call: 1 }.each do |connections, callers|
      it "fails a #{connections} dial whose server never sends SETTINGS at connect_timeout from dial start" do
        origin = scripted_server("", tls: true, accept_delay: 0.5)
        transport, log = observed(connections: connections, connect_timeout: 1, **tls_options)
        started = monotonic
        calls = Array.new(callers) do
          Thread.new { [code_of { ok(origin, transport, timeout: 5) }, monotonic - started] }
        end
        outcomes = calls.map(&:value)
        log.settle(:transient_failure)
        attempt, = log.of(:attempt_finished)
        expect(log.outcomes(:attempt_finished)).to eq([:timeout])
        expect(attempt.duration).to be_between(0.95, 1.3)
        expect(outcomes).to all(match(["unavailable", be_between(0.95, 1.3)]))
      end
    end
  end

  describe "keepalive before the preface" do
    # hyper probes a connection waiting for its preface when
    # permit_without_calls is set; the scripted peer never answers.
    it "fails a dial whose keepalive timed out before the server's SETTINGS with :timeout" do
      origin = scripted_server("")
      keepalive = ConnectRPC::Keepalive.new(time: 0.2, timeout: 0.2, permit_without_calls: true)
      transport, log = observed(connect_timeout: 10, keepalive: keepalive)
      started = monotonic
      error = error_of { ok(origin, transport, timeout: 20) }
      expect([error&.code, error&.message]).to eq(["unavailable", "HTTP transport failed: timed out"])
      expect(monotonic - started).to be < 5
      expect(transport.close).to be(true)
      log.settle(:closed)
      expect(log.outcomes(:attempt_finished)).to eq([:timeout])
    end
  end

  describe "abandonment" do
    def abandoned?(log)
      log.of(:attempt_finished).empty? && log.events.none? { |event| event.state == :transient_failure }
    end

    it "publishes nothing for a per-call dial that is cancelled or whose deadline expires" do
      port, cleanup = full_backlog
      transport, log = observed(connections: :per_call)
      origin = "http://127.0.0.1:#{port}"
      source = ConnectRPC::CancellationSource.new
      call = Thread.new { code_of { ok(origin, transport, cancellation: source.token, timeout: 20) } }
      log.settle(:connecting, [0, 0, 1])
      source.cancel
      expect(call.value).to eq("canceled")
      log.settle(:idle)
      seen = log.events.size
      expect(code_of { ok(origin, transport, timeout: 0.3) }).to eq("deadline_exceeded")
      log.wait("the expired dial abandoned") do |events|
        tail = events.drop(seen)
        tail.any? { |event| event.state == :connecting } && tail.last.state == :idle && tail.last.pending_calls.zero?
      end
      expect(abandoned?(log)).to be(true)
    ensure
      cleanup&.call
    end

    it "publishes nothing for a per-call call cancelled after its handshake, before the server's SETTINGS" do
      transport, log = observed(connections: :per_call)
      native_driver = driver(transport)
      native_driver.hold("wire:settings", 10)
      source = ConnectRPC::CancellationSource.new
      call = Thread.new { code_of { ok(peer["raw"], transport, cancellation: source.token, timeout: 20) } }
      wait_until("the server's SETTINGS held") { native_driver.reached("wire:settings") == 1 }
      source.cancel
      expect(call.value).to eq("canceled")
      native_driver.release("wire:settings")
      log.settle(:idle)
      expect(abandoned?(log)).to be(true)
    ensure
      native_driver&.release("wire:settings")
    end

    # C1 is pooled. A refused call on it retries on an unshared dial B, held
    # before it starts; a GOAWAY then retires C1, and the next caller starts
    # pool dial A, held before its pooling decision. B pools first, so A's
    # connection closes unused: no verdict, and its caller is served by B.
    it "publishes nothing for a pool dial whose connection the pool does not use" do
      from = peer.mark
      origin = peer["raw_goaway"]
      tag = "unused-#{rand(1 << 30)}"
      transport, log = observed
      native_driver = driver(transport)
      expect(ok(origin, transport)).to eq(MSG.new)
      %w[dial:unshared dial:deciding].each { |point| native_driver.hold(point, 10) }
      retried = Thread.new { ok(origin, transport, "refuse-once:#{tag}") }
      wait_until("the retry's unshared dial held") { native_driver.reached("dial:unshared") == 1 }
      peer.command("raw-goaway rawgo")
      wait_until("the GOAWAY retired the pooled connection") { native_driver.observation[1].zero? }
      waiter = Thread.new { ok(origin, transport) }
      wait_until("the pool dial held") { native_driver.reached("dial:deciding") == 1 }
      native_driver.release("dial:unshared")
      expect(retried.value).to eq(MSG.new)
      native_driver.release("dial:deciding")
      expect(waiter.value).to eq(MSG.new)
      # The first call already left ready [1, 0, 0], so wait for B's verdict.
      log.wait("B's verdict") { |events| events.count { |event| event.type == :attempt_finished } >= 2 }
      log.settle(:ready, [1, 0, 0])
      # close flushes every earlier event, so a verdict from A would show.
      expect(transport.close).to be(true)
      log.settle(:closed)
      expect(log.outcomes(:attempt_finished)).to eq(%i[ready ready])
      expect(peer.count(/\Arawgo accept /, from: from)).to eq(3)
    ensure
      %w[dial:unshared dial:deciding].each { |point| native_driver&.release(point) }
    end

    it "publishes nothing for a pool dial that close ends, and closes with zero counts" do
      transport, log = observed
      native_driver = driver(transport)
      native_driver.hold("dial:deciding", 10)
      call = Thread.new { code_of { ok(peer["raw"], transport) } }
      wait_until("the pool dial held") { native_driver.reached("dial:deciding") == 1 }
      expect(transport.close(grace: 0)).to be(false).or be(true)
      expect(call.value).to eq("unavailable")
      log.settle(:closed)
      expect(log.of(:attempt_finished)).to be_empty
      expect(log.of(:connection_closed)).to be_empty
      expect(log.recorder.gauges).to eq([[:closed], 0, 0, 0])
    ensure
      native_driver&.release("dial:deciding")
    end

    # A per-call dial finishes its handshake while forced teardown is parked
    # after it refused spawns, before or after `shutdown` fired: its
    # dispatcher is refused, yet h2 already offered the SETTINGS ACK. Forced
    # teardown ended the dial, so close settles its attempt as an
    # abandonment.
    { "after spawns are refused" => "force:refused", "after shutdown fired" => "force:shutdown" }.each do |name, point|
      it "publishes no verdict for a per-call dial that forced teardown ended after its handshake, #{name}" do
        transport, log = observed(connections: :per_call)
        native_driver = driver(transport)
        native_driver.hold("connect:handshaken", 10)
        native_driver.hold(point, 10)
        dialing = Thread.new { code_of { ok(peer["raw"], transport, timeout: 20) } }
        wait_until("the handshake") { native_driver.reached("connect:handshaken") == 1 }
        closer = Thread.new { transport.close(grace: 0) }
        wait_until("forced teardown parked #{name}") { native_driver.reached(point) == 1 }
        native_driver.release("connect:handshaken")
        expect(dialing.value).to eq("unavailable")
        native_driver.release(point)
        expect(closer.value).to be(false)
        log.settle(:closed)
        expect(log.of(:attempt_finished)).to be_empty
        expect(log.recorder.attempts).to be_empty
      ensure
        ["connect:handshaken", point].each { |held| native_driver&.release(held) }
        closer&.join(10)
      end
    end

    # Nothing can release a hold point once its driver is collected, so the
    # example below ends only after the bound lets its dial finish: the dial's
    # connection closes when the core that holds the point is dropped. An
    # after hook waits even when the example failed, and RSpec reports a
    # timeout here beside that failure rather than in its place.
    after { peer.wait_closed("raw", from: @collected_from) if @collected_from }

    # The caller leaves; the pool dial keeps the driver core alive, but the
    # collected transport's driver closes the observer at once.
    it "publishes closed and no verdict when a transport is collected while its pool dial is held" do
      log = ObservedLog.new
      @collected_from = peer.mark
      # Built on a thread that exits, so no stale slot on this thread's
      # machine stack keeps the transport alive.
      thread = Thread.new { held_transport(log) }.value
      wait_until("the transport collected", timeout: 20) do
        GC.start
        log.events.last&.state == :closed
      end
      wait_until("the observer thread exited") { !thread.alive? }
      expect(log.of(:attempt_finished)).to be_empty
      expect(log.recorder.gauges).to eq([[:closed], 0, 0, 0])
    end

    # Returns the observer thread; nothing here outlives the call but it.
    def held_transport(log)
      transport = ConnectRPC::Hyper::Transport.new(connection_observer: log)
      native_driver = driver(transport)
      # Released by its bound, after the collection.
      native_driver.hold("dial:deciding", 5)
      call = Thread.new { code_of { ok(peer["raw"], transport) } }
      wait_until("the pool dial held") { native_driver.reached("dial:deciding") == 1 }
      log.settle(:connecting, [0, 0, 1])
      call.kill.join
      log.settle(:connecting)
      observer_thread(transport)
    end

    it "still reaches a shared dial's verdict after one of its waiters leaves" do
      port, cleanup = full_backlog
      transport, log = observed(connect_timeout: 1)
      native_driver = driver(transport)
      origin = "http://127.0.0.1:#{port}"
      leaving = staying = nil
      count_dial_joins(native_driver) do
        leaving = Thread.new { code_of { ok(origin, transport, timeout: 0.3) } }
        staying = Thread.new { code_of { ok(origin, transport, timeout: 5) } }
        wait_joined(native_driver, 2)
      end
      expect([leaving.value, staying.value]).to eq(%w[deadline_exceeded unavailable])
      log.settle(:transient_failure)
      expect(log.outcomes(:attempt_finished)).to eq([:timeout])
    ensure
      cleanup&.call
    end
  end

  describe "state and counts" do
    it "follows a GOAWAY and a server close on an idle pooled connection without traffic" do
      transport, log = observed
      expect(ok(peer["raw_goaway"], transport)).to eq(MSG.new)
      log.settle(:ready, [1, 0, 0])
      peer.command("raw-goaway rawgo")
      log.settle(:idle)
      expect(client(peer["grpc_restart"], transport: transport).unary(MSG.new, timeout: 5).message).to eq(MSG.new)
      log.settle(:ready, [1, 0, 0])
      peer.command("kill")
      log.settle(:idle)
      expect(log.outcomes(:connection_closed)).to eq(%i[goaway closed])
      expect(log.recorder.gauges).to eq([[:idle], 0, 0, 0])
    end

    # The stream is held by the peer; the GOAWAY names it, so it completes.
    it "drains a connection whose GOAWAY arrives while its last stream is held" do
      from = peer.mark
      tag = "drain-#{rand(1 << 30)}"
      transport, log = observed
      held = Thread.new { raw_call(peer["raw_goaway"], "hold:#{tag}", transport: transport, timeout: 20).message }
      peer.wait_event(/\Arawgo request hold:#{tag} /, from: from)
      log.settle(:ready, [1, 0, 0])
      peer.command("raw-goaway rawgo")
      log.settle(:idle, [0, 1, 0])
      expect(log.of(:connection_closed)).to be_empty
      peer.command("release #{tag}")
      expect(held.value).to eq(MSG.new)
      log.settle(:idle)
      expect(log.outcomes(:connection_closed)).to eq([:goaway])
    end

    it "closes an idle connection after idle_timeout" do
      transport, log = observed(idle_timeout: 0.2)
      expect(ok(peer["raw"], transport)).to eq(MSG.new)
      log.settle(:idle)
      expect(log.outcomes(:connection_closed)).to eq([:closed])
    end

    it "publishes closing with live counts through the grace, then closed with zero counts and no close event" do
      from = peer.mark
      tag = "closing-#{rand(1 << 30)}"
      transport, log = observed
      held = Thread.new { raw_call(peer["raw"], "hold:#{tag}", transport: transport, timeout: 20).message }
      peer.wait_event(/\Araw request hold:#{tag} /, from: from)
      log.settle(:ready, [1, 0, 0])
      closer = Thread.new { transport.close(grace: 10) }
      log.settle(:closing, [0, 1, 0])
      peer.command("release #{tag}")
      expect(held.value).to eq(MSG.new)
      expect(closer.value).to be(true)
      log.settle(:closed)
      expect(log.of(:connection_closed)).to be_empty
      expect(log.recorder.gauges).to eq([[:closed], 0, 0, 0])
    end

    # Origin A refuses, then listens (a relay to the peer on the same port);
    # origin B is ready, then retired by a GOAWAY.
    it "aggregates two origins, including a failed origin recovering" do
      port = closed_port
      transport, log = observed
      expect(code_of { ok("http://127.0.0.1:#{port}", transport) }).to eq("unavailable")
      log.settle(:transient_failure)
      expect(ok(peer["raw_goaway"], transport)).to eq(MSG.new)
      log.settle(:ready, [1, 0, 0])
      peer.command("raw-goaway rawgo")
      # B is idle, which outranks A's failure.
      log.settle(:idle)
      seen = log.events.size
      with_relay(port, URI(peer["raw"]).port) { expect(ok("http://127.0.0.1:#{port}", transport)).to eq(MSG.new) }
      # B's earlier ready would satisfy a wait over every event, and A's
      # ready state can coalesce away if its connection ends before the
      # observer catches up; its verdict cannot.
      log.wait("A's ready verdict") do |events|
        events.drop(seen).any? { |event| event.type == :attempt_finished && event.outcome == :ready }
      end
      expect(log.outcomes(:attempt_finished)).to eq(%i[refused ready ready])
      states = log.of(:state_changed).map(&:state)
      expect(states.uniq).to include(:transient_failure, :ready, :idle)
    end

    def with_relay(port, target)
      listener = TCPServer.new("127.0.0.1", port)
      relay = Thread.new do
        Thread.current.report_on_exception = false
        client = listener.accept
        upstream = TCPSocket.new("127.0.0.1", target)
        [[client, upstream], [upstream, client]].map do |from, to|
          Thread.new { IO.copy_stream(from, to) rescue nil } # rubocop:disable Style/RescueModifier
        end.each(&:join)
      rescue IOError, SystemCallError
        nil
      end
      yield
    ensure
      listener&.close
      relay&.kill
    end

    it "counts an unshared retry connection while it serves its call, then closes it" do
      transport, log = observed
      tag = "retry-#{rand(1 << 30)}"
      expect(ok(peer["raw"], transport)).to eq(MSG.new)
      expect(ok(peer["raw"], transport, "refuse-once:#{tag}")).to eq(MSG.new)
      # The first call already left ready [1, 0, 0]; the retry connection's
      # close is the event that ends its own.
      log.wait("the retry connection closed") { |events| events.any? { |event| event.type == :connection_closed } }
      log.settle(:ready, [1, 0, 0])
      # Only counted connections publish a close.
      expect(log.outcomes(:attempt_finished)).to eq(%i[ready ready])
      expect(log.outcomes(:connection_closed)).to eq([:closed])
    end

    it "counts per-call HTTP/2 connections and closes each with its call" do
      transport, log = observed(connections: :per_call)
      2.times { expect(ok(peer["raw"], transport)).to eq(MSG.new) }
      # The first call's close alone already shows idle with zero counts.
      log.wait("both connections closed") { |events| events.count { |event| event.type == :connection_closed } >= 2 }
      log.settle(:idle)
      expect(log.outcomes(:attempt_finished)).to eq(%i[ready ready])
      expect(log.outcomes(:connection_closed)).to eq(%i[closed closed])
    end

    it "counts HTTP/1.1 connections, parked ones as active, and per-call ones until their call ends" do
      server = TinyHTTP.new
      pooled, pooled_log = observed(http2: false)
      expect(ok(server.origin, pooled)).to eq(MSG.new)
      pooled_log.settle(:ready, [1, 0, 0])
      per_call, per_call_log = observed(http2: false, connections: :per_call)
      expect(ok(server.origin, per_call)).to eq(MSG.new)
      per_call_log.settle(:idle)
      expect(per_call_log.outcomes(:connection_closed)).to eq([:closed])
    ensure
      server&.close
    end

    it "counts the parked HTTP/1.1 connection of a default transport whose server chose HTTP/1.1" do
      transport, log = observed(**tls_options)
      peer_client = client(peer["connect_tls_h1"], transport: transport, protocol: :connect)
      expect(peer_client.unary(MSG.new, timeout: 5).message).to eq(MSG.new)
      log.settle(:ready, [1, 0, 0])
      expect(log.outcomes(:attempt_finished)).to eq([:ready])
    end

    # The HTTP/1.1 connection was ready at its handshake; the gRPC call
    # cannot use it, so it closes unused. close flushes every earlier event.
    it "counts and closes a per-call connection whose TLS server chose HTTP/1.1 for a gRPC call" do
      transport, log = observed(connections: :per_call, **tls_options)
      error = error_of { raw_call(peer["connect_tls_h1"], "ok", transport: transport) }
      expect([error&.code, error&.message]).to eq(["unavailable", "HTTP transport failed: ALPN negotiation failed"])
      expect(transport.close).to be(true)
      log.settle(:closed)
      expect(log.outcomes(:attempt_finished)).to eq([:ready])
      expect(log.outcomes(:connection_closed)).to eq([:closed])
      # The close comes after the call ended, so its counts are back to zero.
      closed, = log.of(:connection_closed)
      expect([closed.active, closed.draining, closed.pending_calls]).to eq([0, 0, 0])
    end
  end

  describe "lifecycle" do
    it "starts no thread at construction, and delivers the final closed for a close before first use" do
      before = observer_threads
      transport, log = observed
      expect(observer_threads).to eq(before)
      expect(transport.connection_events_dropped).to eq(0)
      expect(transport.close).to be(true)
      log.settle(:closed)
      expect(log.of(:state_changed).last.state).to eq(:closed)
      expect(log.recorder.gauges).to eq([[:closed], 0, 0, 0])
      wait_until("the observer thread exited") { observer_threads.empty? }
    end

    # The spec keeps only a weak reference and the observer's queue.
    it "keeps a transport its observer references alive until close" do
      states = Queue.new
      kept = referencing_transport(states)
      3.times { GC.start }
      expect(kept.weakref_alive?).to be(true)
      thread = observer_thread(kept.__getobj__)
      expect(kept.close).to be(true)
      wait_until("the final closed") { states.pop(timeout: 10) == :closed }
      wait_until("the observer thread exited") { !thread.alive? }
    end

    def referencing_transport(states)
      transport = nil
      transport = ConnectRPC::Hyper::Transport.new(connection_observer: lambda { |event|
        states << event.state if transport
      })
      expect(ok(peer["raw"], transport)).to eq(MSG.new)
      WeakRef.new(transport)
    end

    # The thread is killed while the transport is ready on two origins. A
    # GOAWAY then retires one origin's connection; the next call, on the
    # other origin, restarts the thread, which delivers the queued close,
    # then republishes the state.
    it "restarts a killed observer thread on the next call, republishing the state after the queued events" do
      transport, log = observed
      expect(ok(peer["raw_goaway"], transport)).to eq(MSG.new)
      expect(ok(peer["raw"], transport)).to eq(MSG.new)
      log.settle(:ready, [2, 0, 0])
      observer_thread(transport).kill.join
      seen = log.events.size
      peer.command("raw-goaway rawgo")
      wait_until("the GOAWAY observed") { driver(transport).observation[1] == 1 }
      expect(ok(peer["raw"], transport)).to eq(MSG.new)
      # The queued close alone already shows ready with one connection, so
      # wait for the republication itself.
      log.wait("the republished state") { |events| events.drop(seen).any? { |event| event.type == :state_changed } }
      first, second = log.events.drop(seen)
      expect([first.type, first.state, first.outcome]).to eq(%i[connection_closed ready goaway])
      expect([second.type, second.state, second.previous_state, second.active])
        .to eq([:state_changed, :ready, :ready, 1])
      expect(log.recorder.gauges).to eq([[:ready], 1, 0, 0])
    end

    # Each error a start can raise (Thread.new's, or the empty-storage
    # fiber's when no stack is left) leaves the start to a later close.
    [ThreadError, FiberError].each do |error|
      it "retries an observer thread whose start raised #{error} on the next close" do
        observation = ConnectRPC::Hyper.const_get(:Observation)
        starts = 0
        allow(observation).to receive(:start).and_wrap_original do |original, *args, **options|
          starts += 1
          raise error, "injected" if starts == 1

          original.call(*args, **options)
        end
        transport, log = observed
        expect(transport.close).to be(true)
        expect([starts, observer_thread(transport), log.events]).to eq([1, nil, []])
        expect(transport.close).to be(true)
        expect_closed_last(transport, log)
        expect(starts).to eq(2)
      end
    end

    it "restarts a killed observer thread on close, delivering the final closed" do
      transport, log = observed
      expect(ok(peer["raw_goaway"], transport)).to eq(MSG.new)
      log.settle(:ready, [1, 0, 0])
      observer_thread(transport).kill.join
      peer.command("raw-goaway rawgo")
      wait_until("the GOAWAY observed") { driver(transport).observation.first == :idle }
      expect(transport.close).to be(true)
      log.settle(:closed)
      expect(log.recorder.gauges).to eq([[:closed], 0, 0, 0])
      expect(log.outcomes(:connection_closed)).to eq([:goaway])
    end

    # The observer holds the thread at `closing` while teardown publishes
    # `closed`; the thread is killed before it delivers it. close returned,
    # so only a later close can restart it.
    it "restarts a thread killed after teardown published closed on the next close" do
      latch = Queue.new
      gated = Queue.new
      armed = false
      transport, log = observed(gate: lambda { |event|
        next unless armed

        armed = false
        gated << event
        latch.pop
      })
      native_driver = driver(transport)
      expect(ok(peer["raw"], transport)).to eq(MSG.new)
      log.settle(:ready, [1, 0, 0])
      native_driver.hold("force:shutdown", 10)
      armed = true
      closer = Thread.new { transport.close(grace: 0) }
      expect(gated.pop(timeout: 10)&.state).to eq(:closing)
      native_driver.release("force:shutdown")
      expect(closer.value).to be(true).or be(false)
      thread = observer_thread(transport)
      thread.kill.join
      expect(transport.close).to be(true).or be(false)
      log.settle(:closed)
      expect(log.recorder.gauges).to eq([[:closed], 0, 0, 0])
    ensure
      native_driver&.release("force:shutdown")
    end

    # The observer holds the thread at its first event while four calls are
    # refused, so their verdicts wait in one native batch; the thread is
    # killed at the first of them. The gate sees every event delivered, the
    # killed one included.
    it "delivers the rest of a killed thread's batch after it restarts, each verdict once" do
      latch = Queue.new
      stalled = Queue.new
      delivered = Queue.new
      phase = :stall
      transport, log = observed(gate: lambda { |event|
        delivered << event.outcome if event.type == :attempt_finished
        case phase
        when :stall
          phase = :stalled
          stalled << true
          latch.pop
        when :kill
          next unless event.type == :attempt_finished

          phase = :killed
          Thread.current.kill
        end
      })
      origin = "http://127.0.0.1:#{closed_port}"
      expect(code_of { ok(origin, transport) }).to eq("unavailable")
      stalled.pop
      3.times { expect(code_of { ok(origin, transport) }).to eq("unavailable") }
      wait_until("the verdicts queued") { driver(transport).observation.first == :transient_failure }
      phase = :kill
      thread = observer_thread(transport)
      latch << true
      thread.join(10)
      expect([phase, thread.alive?]).to eq([:killed, false])
      expect(transport.close).to be(true)
      events = expect_closed_last(transport, log)
      expect(events.filter_map { |event| event.outcome if event.type == :attempt_finished }).to eq(%i[refused] * 3)
      expect(Array.new(delivered.size) { delivered.pop }).to eq(%i[refused refused refused refused])
      expect(transport.connection_events_dropped).to eq(0)
    end

    # As above, but teardown publishes `closed` while the thread is held, so
    # the restarted thread's first batch holds the verdicts with the final
    # snapshot. The verdicts still come before the final closed.
    it "delivers a killed thread's batch before the final closed when its restart finds the transport closed" do
      latch = Queue.new
      stalled = Queue.new
      phase = :stall
      transport, log = observed(gate: lambda { |event|
        case phase
        when :stall
          phase = :stalled
          stalled << true
          latch.pop
        when :kill
          next unless event.type == :attempt_finished

          phase = :killed
          Thread.current.kill
        end
      })
      origin = "http://127.0.0.1:#{closed_port}"
      expect(code_of { ok(origin, transport) }).to eq("unavailable")
      stalled.pop
      3.times { expect(code_of { ok(origin, transport) }).to eq("unavailable") }
      expect(transport.close).to be(true)
      expect(driver(transport).observation.first).to eq(:closed)
      phase = :kill
      thread = observer_thread(transport)
      latch << true
      thread.join(10)
      expect([phase, thread.alive?]).to eq([:killed, false])
      expect(transport.close).to be(true)
      events = expect_closed_last(transport, log)
      expect(events.filter_map { |event| event.outcome if event.type == :attempt_finished }).to eq(%i[refused] * 3)
    end

    # The value lives only in the calling thread's fiber storage, and that
    # thread has exited, so only the observer thread could still hold it.
    it "runs the observer without the fiber storage of the call that started its thread" do
      seen = Queue.new
      transport = hyper(connection_observer: ->(_event) { seen << [Fiber[:request_id], Fiber.current.storage] })
      kept = Thread.new do
        value = Object.new
        Fiber[:request_id] = value
        expect(ok(peer["raw"], transport)).to eq(MSG.new)
        WeakRef.new(value)
      end.value
      expect(seen.pop(timeout: 10)).to eq([nil, {}])
      expect(observer_thread(transport)).to be_alive
      wait_until("the caller's fiber storage collected", timeout: 20) do
        GC.start
        !kept.weakref_alive?
      end
    end

    # The observer runs on the thread's root fiber, where Fiber.yield raises
    # FiberError, which the thread swallows like any StandardError. The gate
    # yields at the ready verdict, a queued event that never coalesces, so
    # the gate always sees it and the log never records it; the ready state
    # is always published after it.
    it "keeps delivering after an observer calls Fiber.yield" do
      yielded = Queue.new
      transport, log = observed(gate: lambda { |event|
        next unless event.type == :attempt_finished

        yielded << [Thread.current, event.outcome]
        Fiber.yield
      })
      expect(ok(peer["raw"], transport)).to eq(MSG.new)
      log.settle(:ready, [1, 0, 0])
      expect(yielded.pop(timeout: 1)).to eq([observer_thread(transport), :ready])
      expect(observer_thread(transport)).to be_alive
      expect(log.of(:attempt_finished)).to be_empty
    end

    describe "in a forked child" do
      before { skip "fork is unavailable" unless Process.respond_to?(:fork) }

      # The child calls a host the environment sends through an unusable
      # proxy, so its call builds its driver and starts its observer thread,
      # then fails before any native operation. The child reads its first
      # event before it closes, since a close the thread has not yet seen
      # would coalesce with the republication; every later event comes before
      # its final closed.
      it "publishes idle and zero counts in a forked child without traffic, keeping the parent's connection" do
        environment = { "HTTPS_PROXY" => "1://unusable", "NO_PROXY" => "127.0.0.1" }
        output, status = ruby_child(<<~RUBY, env: environment)
          require "connectrpc/metrics"
          # The state gauges set to 1 and the active connections gauge.
          class Recorder
            def initialize = @series = {}
            def increment(*) = nil
            def observe(*) = nil
            def set(key, labels, value) = @series[[key, labels]] = value

            def gauges
              states = @series.filter_map { |(key, labels), value| labels[:state] if key == :client_connection_state && value == 1 }
              [states, @series.find { |(key, labels), _| key == :client_connections && labels[:state] == "active" }&.last]
            end
          end
          recorder = Recorder.new
          metrics = ConnectRPC::Metrics::ConnectionObserver.new(recorder: recorder, definitions: ConnectRPC::Metrics::Definitions.new,
                                                                transport: "hyper")
          events = Queue.new
          transport = ConnectRPC::Hyper::Transport.new(
            ca_file: #{File.join(peer.certs, 'ca.pem').dump}, connection_observer: lambda do |event|
              metrics.call(event)
              events << event
            end
          )
          client(#{peer['grpc_tls'].dump}, transport).unary(MSG.new, timeout: 5)
          parent = nil
          parent = events.pop until parent && parent.state == :ready && parent.pending_calls.zero?
          reader, writer = IO.pipe
          writer.sync = true
          pid = fork do
            writer.puts "inherited \#{recorder.gauges.inspect}"
            begin
              client("https://peer.invalid:1", transport).unary(MSG.new, timeout: 5)
            rescue ConnectRPC::Error => e
              writer.puts "call \#{e.message}"
            end
            writer.puts events.pop(timeout: 5)&.deconstruct.inspect
            writer.puts "child \#{recorder.gauges.inspect}"
            transport.close
            loop do
              event = events.pop(timeout: 5)
              writer.puts event&.deconstruct.inspect
              break if event.nil? || event.state == :closed
            end
          rescue Exception => e # rubocop:disable Lint/RescueException
            writer.puts "child \#{e.class}: \#{e.message} \#{e.backtrace.first(3)}"
          ensure
            exit!(0)
          end
          writer.close
          Process.wait(pid)
          puts reader.read
          client(#{peer['grpc_tls'].dump}, transport).unary(MSG.new, timeout: 5)
          p [:parent, transport.instance_variable_get(:@driver).opened, transport.close]
        RUBY
        expect(status).to be_success, output
        lines = output.lines.map(&:chomp)
        expect(lines.first(4)).to eq(['inherited [["ready"], 1]', "call HTTP transport failed: invalid proxy address",
                                      "[:state_changed, :idle, :ready, nil, nil, 0, 0, 0]", 'child [["idle"], 0]'])
        rest = lines[4...-1]
        expect(rest).to all(match(/\A\[:state_changed, :(closing|closed), /))
        expect(rest.last).to start_with("[:state_changed, :closed, ")
        expect(lines.last).to eq("[:parent, 1, true]")
      end

      # The child's observer thread is held before its first look at the native
      # queue until the child's first call, and so its dial, has ended. Each
      # line is an event and the recorder's gauges after it.
      it "publishes the reset to idle first in a forked child whose first dial ended before its thread ran" do
        output, status = ruby_child(<<~RUBY)
          require "connectrpc/metrics"
          #{fork_recorder}
          recorder = Recorder.new
          metrics = ConnectRPC::Metrics::ConnectionObserver.new(recorder: recorder, definitions: ConnectRPC::Metrics::Definitions.new,
                                                                transport: "hyper")
          events = Queue.new
          transport = ConnectRPC::Hyper::Transport.new(connection_observer: lambda do |event|
            metrics.call(event)
            events << [event.type, event.state, event.previous_state, event.outcome, event.active, event.draining,
                       event.pending_calls, *recorder.gauges]
          end)
          client(#{peer['grpc_h2c'].dump}, transport).unary(MSG.new, timeout: 5)
          parent = nil
          parent = events.pop until parent && parent[1] == :ready && parent[6].zero?
          reader, writer = IO.pipe
          pid = fork do
            events.clear
            gate = Queue.new
            ConnectRPC::Hyper.const_get(:Observation).prepend(Module.new do
              define_method(:run) do |*args, **options|
                gate.pop
                super(*args, **options)
              end
            end)
            client(#{peer['grpc_h2c'].dump}, transport).unary(MSG.new, timeout: 5)
            gate << true
            loop do
              event = events.pop(timeout: 5)
              writer.puts event.inspect
              break if event.nil? || (event[0] == :state_changed && event[1] == :ready)
            end
          ensure
            exit!(0)
          end
          writer.close
          Process.wait(pid)
          puts reader.read
        RUBY
        expect(status).to be_success, output
        expect(output.lines.map(&:chomp)).to eq(
          ['[:state_changed, :idle, :ready, nil, 0, 0, 0, ["idle"], 0]',
           '[:attempt_finished, :idle, nil, :ready, 1, 0, 0, ["idle"], 1]',
           '[:state_changed, :ready, :idle, nil, 1, 0, 0, ["ready"], 1]']
        )
      end

      it "publishes idle, then closed, with zero counts in a forked child that closes before it used the transport" do
        output, status = ruby_child(<<~RUBY)
          events = Queue.new
          transport = ConnectRPC::Hyper::Transport.new(connection_observer: ->(event) { events << event })
          client(#{peer['grpc_h2c'].dump}, transport).unary(MSG.new, timeout: 5)
          parent = nil
          parent = events.pop until parent && parent.state == :ready && parent.pending_calls.zero?
          reader, writer = IO.pipe
          pid = fork do
            events.clear
            writer.puts transport.close.inspect
            2.times { writer.puts events.pop(timeout: 5)&.deconstruct.inspect }
          ensure
            exit!(0)
          end
          writer.close
          Process.wait(pid)
          puts reader.read
          p [:parent, transport.close]
        RUBY
        expect(status).to be_success, output
        expect(output.lines.map(&:chomp)).to eq(
          ["true", "[:state_changed, :idle, :ready, nil, nil, 0, 0, 0]",
           "[:state_changed, :closed, :idle, nil, nil, 0, 0, 0]", "[:parent, true]"]
        )
      end

      # The child's observer is held, then killed, in the callback for its
      # reset, so the first close's thread delivers nothing. The second close
      # restarts it without a driver: it delivers the reset again (with the
      # reset state as `previous_state`), then closed.
      it "restarts a forked unused child's killed observer thread on the next close, delivering closed" do
        output, status = ruby_child(<<~RUBY)
          events = Queue.new
          $gate = nil
          transport = ConnectRPC::Hyper::Transport.new(connection_observer: lambda do |event|
            $gate&.call(event)
            events << event
          end)
          client(#{peer['grpc_h2c'].dump}, transport).unary(MSG.new, timeout: 5)
          parent = nil
          parent = events.pop until parent && parent.state == :ready && parent.pending_calls.zero?
          reader, writer = IO.pipe
          pid = fork do
            events.clear
            blocked = Queue.new
            armed = true
            $gate = lambda do |event|
              next unless armed && event.state == :idle

              armed = false
              blocked << Thread.current
              Queue.new.pop
            end
            writer.puts transport.close.inspect
            thread = blocked.pop(timeout: 5)
            writer.puts thread.equal?(transport.instance_variable_get(:@observation_thread)).inspect
            thread.kill.join
            writer.puts transport.close.inspect
            loop do
              event = events.pop(timeout: 5)
              writer.puts event&.deconstruct.inspect
              break if event.nil? || event.state == :closed
            end
            writer.puts transport.instance_variable_get(:@observation_thread).join(5).nil?.inspect
          ensure
            exit!(0)
          end
          writer.close
          Process.wait(pid)
          puts reader.read
          p [:parent, transport.close]
        RUBY
        expect(status).to be_success, output
        expect(output.lines.map(&:chomp)).to eq(
          ["true", "true", "true", "[:state_changed, :idle, :idle, nil, nil, 0, 0, 0]",
           "[:state_changed, :closed, :idle, nil, nil, 0, 0, 0]", "false", "[:parent, true]"]
        )
      end

      # The child builds its own driver without traffic, so its feed stays
      # empty and idle. Its thread is killed inside the reset callback; the
      # restart redelivers the reset and must not republish the same idle.
      it "redelivers a killed forked child's reset once, without republishing an unchanged idle" do
        output, status = ruby_child(<<~RUBY)
          events = Queue.new
          $gate = nil
          transport = ConnectRPC::Hyper::Transport.new(connection_observer: lambda do |event|
            events << event
            $gate&.call(event)
          end)
          client(#{peer['grpc_h2c'].dump}, transport).unary(MSG.new, timeout: 5)
          parent = nil
          parent = events.pop until parent && parent.state == :ready && parent.pending_calls.zero?
          reader, writer = IO.pipe
          pid = fork do
            events.clear
            blocked = Queue.new
            armed = true
            $gate = lambda do |event|
              next unless armed && event.state == :idle

              armed = false
              blocked << Thread.current
              Queue.new.pop
            end
            transport.send(:driver)
            blocked.pop(timeout: 5).kill.join
            transport.send(:driver)
            # Closed only once the restarted thread published its first batch
            # and waits on the feed, so a republished idle would precede it.
            restarted = transport.instance_variable_get(:@observation_thread)
            deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 10
            until restarted.status == "sleep" && restarted.backtrace.to_a.any? { |line| line.include?("Feed#take") }
              raise "the restarted thread never waited" if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

              Thread.pass
            end
            writer.puts transport.close.inspect
            loop do
              event = events.pop(timeout: 5)
              writer.puts event&.deconstruct.inspect
              break if event.nil? || event.state == :closed
            end
          ensure
            exit!(0)
          end
          writer.close
          Process.wait(pid)
          puts reader.read
        RUBY
        expect(status).to be_success, output
        closed, *events = output.lines.map(&:chomp)
        redelivered = "[:state_changed, :idle, :idle, nil, nil, 0, 0, 0]"
        # close may publish `closing` before `closed`, or coalesce them.
        expect([closed, events.first, events.count(redelivered)])
          .to eq(["true", "[:state_changed, :idle, :ready, nil, nil, 0, 0, 0]", 1])
        expect(events.last).to match(/\A\[:state_changed, :closed, :(idle|closing), nil, nil, 0, 0, 0\]\z/)
      end

      # The parent's close is held after teardown, before Ruby records its
      # outcome, while its observer thread has already published `closed` and
      # finished. A child forked then inherits the pending close; its first
      # observer start fails, and the retry must not take the parent's
      # finished observation for its own.
      it "retries a forked child's failed observer start when the parent's observer had finished" do
        output, status = ruby_child(<<~RUBY)
          events = Queue.new
          transport = ConnectRPC::Hyper::Transport.new(connection_observer: ->(event) { events << event })
          client(#{peer['grpc_h2c'].dump}, transport).unary(MSG.new, timeout: 5)
          parent_pid = Process.pid
          reached = Queue.new
          release = Queue.new
          ConnectRPC::Hyper::Transport.prepend(Module.new do
            define_method(:record_close) do |outcome|
              if Process.pid == parent_pid && reached.empty?
                reached << true
                release.pop
              end
              super(outcome)
            end
            private :record_close
          end)
          closer = Thread.new { transport.close }
          reached.pop(timeout: 5) or raise "the parent's teardown never ended"
          transport.instance_variable_get(:@observation_thread).join(5) or raise "the parent's observer never finished"
          reader, writer = IO.pipe
          pid = fork do
            events.clear
            starts = 0
            ConnectRPC::Hyper.const_get(:Observation).singleton_class.prepend(Module.new do
              define_method(:start) do |*args, **options|
                starts += 1
                raise ThreadError, "injected" if starts == 1

                super(*args, **options)
              end
            end)
            writer.puts transport.close.inspect
            writer.puts transport.close.inspect
            2.times { writer.puts events.pop(timeout: 5)&.deconstruct.inspect }
            writer.puts starts
          ensure
            exit!(0)
          end
          writer.close
          Process.wait(pid)
          puts reader.read
          release << true
          p [:parent, closer.value]
        RUBY
        expect(status).to be_success, output
        expect(output.lines.map(&:chomp)).to eq(
          ["true", "true", "[:state_changed, :idle, :closed, nil, nil, 0, 0, 0]",
           "[:state_changed, :closed, :idle, nil, nil, 0, 0, 0]", "2", "[:parent, true]"]
        )
      end

      # A held stream keeps the parent's close pending across the fork, so the
      # child inherits `closing` from the parent's last publication.
      it "publishes idle, then closed, in a forked child that inherits the parent's pending close" do
        from = peer.mark
        key = peer.hold_key
        output, status = ruby_child(<<~RUBY)
          events = Queue.new
          transport = ConnectRPC::Hyper::Transport.new(connection_observer: ->(event) { events << event })
          held = Queue.new
          holder = Thread.new do
            client(#{peer['grpc_h2c'].dump}, transport).server_stream(MSG.new(value: "hold:#{key}"), timeout: 30) do |reader|
              held << reader.receive.value
              reader.each { nil }
            end
          rescue ConnectRPC::Error
            nil
          end
          held.pop
          closer = Thread.new { transport.close(grace: 30) }
          loop do
            parent = events.pop(timeout: 10)
            raise "the parent never published closing" unless parent
            break if parent.state == :closing
          end
          reader, writer = IO.pipe
          pid = fork do
            events.clear
            writer.puts transport.close.inspect
            2.times { writer.puts events.pop(timeout: 5)&.deconstruct.inspect }
          ensure
            exit!(0)
          end
          writer.close
          Process.wait(pid)
          puts reader.read
          holder.kill.join
          closer.join
        RUBY
        expect(status).to be_success, output
        expect(output.lines.map(&:chomp)).to eq(
          ["true", "[:state_changed, :idle, :closing, nil, nil, 0, 0, 0]",
           "[:state_changed, :closed, :idle, nil, nil, 0, 0, 0]"]
        )
        peer.wait_event(peer.hold_done(key), from: from)
      end

      # The state gauges set to 1 and the active connections gauge, for a
      # child Ruby.
      def fork_recorder = <<~RUBY
        class Recorder
          def initialize = @series = {}
          def increment(*) = nil
          def observe(*) = nil
          def set(key, labels, value) = @series[[key, labels]] = value

          def gauges
            states = @series.filter_map { |(key, labels), value| labels[:state] if key == :client_connection_state && value == 1 }
            [states, @series.find { |(key, labels), _| key == :client_connections && labels[:state] == "active" }&.last]
          end
        end
      RUBY
    end
  end

  # The observer blocks on a latch at its first event while calls continue,
  # so every later event waits in the native queue: the queue's lock is not
  # held while the observer runs. 150 per-call calls each queue a verdict
  # and a close, 300 events, past the queue's 256.
  it "converges on the transport's state and counts after a stalled observer overflowed the queue" do
    latch = Queue.new
    stalled = Queue.new
    transport, log = observed(connections: :per_call, gate: lambda { |_event|
      next unless latch

      stalled << true
      latch.pop
      latch = nil
    })
    expect(ok(peer["raw"], transport)).to eq(MSG.new)
    stalled.pop
    150.times { expect(ok(peer["raw"], transport)).to eq(MSG.new) }
    wait_until("events dropped") { transport.connection_events_dropped.positive? }
    latch << true
    log.settle(:idle)
    expect(log.recorder.gauges).to eq([[:idle], 0, 0, 0])
    expect(transport.connection_events_dropped).to be_positive
  end
end
