# frozen_string_literal: true

require "connectrpc/metrics"
require_relative "support/http1_client_helpers"

# HTTP1Transport publishes ConnectionEvent values from its owner reactor, so
# ConnectRPC::Metrics::ConnectionObserver records H1 connections unchanged.
RSpec.describe ConnectRPC::Async::HTTP1Transport, "connection observer" do
  include HTTP1ClientHelpers

  let(:recorder) do
    Class.new do
      attr_reader :calls

      def initialize = @calls = []
      def increment(key, labels, by) = @calls << [:increment, key, labels, by]
      def observe(key, labels, value) = @calls << [:observe, key, labels, value]
      def set(key, labels, value) = @calls << [:set, key, labels, value]

      def total(key, **labels)
        @calls.select { |op, name, values| op == :increment && name == key && labels <= values }.sum(&:last)
      end
    end.new
  end
  let(:metrics) do
    ConnectRPC::Metrics::ConnectionObserver.new(recorder: recorder, definitions: ConnectRPC::Metrics::Definitions.new,
                                                transport: "h1")
  end

  # A sink publishes the initial state and counts once its metrics exist.
  before { metrics.publish_state }

  # Records every event and forwards it to the metrics observer.
  def recording(events)
    lambda do |event|
      events << event
      metrics.call(event)
    end
  end

  def counts(event) = [event.active, event.draining, event.pending_calls]

  def states(events)
    typed(events, :state_changed).map { |event| [event.previous_state, event.state] }
  end

  def typed(events, type) = events.select { |event| event.type == type }

  # The last value set for each state series.
  def state_gauge
    recorder.calls.each_with_object({}) do |(op, key, labels, value), gauge|
      gauge[labels.fetch(:state)] = value if op == :set && key == :client_connection_state
    end
  end

  # The last value set for each count series.
  def count_gauges
    recorder.calls.each_with_object({}) do |(op, key, labels, value), gauge|
      next unless op == :set

      gauge[labels.fetch(:state)] = value if key == :client_connections
      gauge["pending_calls"] = value if key == :client_pending_calls
    end
  end

  def current_state = state_gauge.select { |_, value| value == 1 }.keys

  def held_peer(entered, release)
    lambda do |native, socket, *_|
      loop do
        incoming = native.read_request
        break unless incoming

        incoming.last&.each { |_| nil }
        entered.enqueue(true)
        release.dequeue
        socket.write(http1_wire)
        native.send_end_stream!
      end
    end
  end

  def ok_peer
    lambda do |native, socket, *_|
      loop do
        incoming = native.read_request
        break unless incoming

        incoming.last&.each { |_| nil }
        socket.write(http1_wire)
        native.send_end_stream!
      end
    end
  end

  # A failed call; nil accepts any code.
  def rpc_error(code = "unavailable")
    yield
    raise "Expected a ConnectRPC::Error"
  rescue ConnectRPC::Error => e
    expect(e.code).to eq(code) if code
    e
  end

  # A lifecycle whose detach runs the given block in each activated task.
  def detach_lifecycle(&) = hooked_lifecycle(detach: proc(&))

  # A lifecycle whose attach and detach run the given callables in each
  # activated task.
  def hooked_lifecycle(attach: -> {}, detach: ->(_token) {})
    observer = Object.new
    observer.define_singleton_method(:attach) { attach.call }
    observer.define_singleton_method(:detach) { |token| detach.call(token) }
    subscriber = Object.new
    subscriber.define_singleton_method(:start) { |_| observer }
    ConnectRPC::Instrumentation.new(subscribers: [subscriber])
                               .start(owner: self, role: :client, method: nil, carrier: {})
  end

  # Holds the first matching delivery after forwarding it, until the
  # delivering task is cancelled.
  def forward_then_hold(entered, &match)
    armed = true
    lambda do |event|
      metrics.call(event)
      next unless armed && match.call(event)

      armed = false
      entered.resolve(nil)
      Async::Promise.new.wait
    end
  end

  it "rejects an observer that does not respond to call" do
    reactor do
      expect { described_class.new(origin: "http://127.0.0.1:1", connection_observer: Object.new) }
        .to raise_error(ArgumentError, "connection_observer must respond to call")
    end
  end

  [false, true].each do |tls|
    it "publishes the ready verdict and counts a parked connection as active over #{tls ? 'TLS' : 'TCP'}" do
      events = []
      with_http1_peer(response: http1_wire, tls: tls, connection_observer: recording(events)) do |transport, origin|
        expect(transport.call(request(origin)).body).to eq("ok")
        expect(states(events)).to eq([%i[idle connecting], %i[connecting ready]])
        expect(counts(typed(events, :state_changed).first)).to eq([0, 0, 1])
        attempts = typed(events, :attempt_finished)
        expect(attempts.map(&:outcome)).to eq([:ready])
        expect(attempts.first.duration).to be_a(Float).and(be_positive)
        expect(events.map(&:pending_bytes).uniq).to eq([0])
        expect(counts(events.last)).to eq([1, 0, 0])
        published = events.size
        expect(transport.call(request(origin)).body).to eq("ok")
        expect(events.size).to eq(published)
        expect(current_state).to eq(["ready"])
        expect(count_gauges).to eq("active" => 1, "draining" => 0, "pending_calls" => 0)
        expect(recorder.total(:client_connection_attempts_total, outcome: "ready")).to eq(1)
      end
    end
  end

  it "publishes a refused dial as a failed verdict and transient failure" do
    events = []
    reactor do
      listener = TCPServer.new("127.0.0.1", 0)
      port = listener.addr[1]
      listener.close
      transport = described_class.new(origin: "http://127.0.0.1:#{port}", connection_observer: recording(events),
                                      proxy: nil)
      rpc_error { transport.call(request("http://127.0.0.1:#{port}")) }
      expect(states(events)).to eq([%i[idle connecting], %i[connecting transient_failure]])
      expect(typed(events, :attempt_finished).map(&:outcome)).to eq([:refused])
      expect(counts(events.last)).to eq([0, 0, 0])
      expect(recorder.total(:client_connection_attempts_total, outcome: "refused")).to eq(1)
    ensure
      transport&.close(grace: 0)
    end
  end

  it "publishes a TLS verification failure as a tls verdict" do
    events = []
    with_raw_http1(peer: ok_peer, tls: true) do |_, origin|
      with_ca(tls_material.fetch(:client_ca)) do |wrong|
        transport = described_class.new(origin: origin, ca_file: wrong, connection_observer: recording(events))
        rpc_error { transport.call(request(origin)) }
        expect(typed(events, :attempt_finished).map(&:outcome)).to eq([:tls])
        expect(events.last.state).to eq(:transient_failure)
      ensure
        transport&.close(grace: 0)
      end
    end
  end

  it "publishes a connect timeout, keeps transient failure through an abandoned dial and recovers on the next" do
    events = []
    held = Async::Queue.new
    release = Async::Promise.new
    before_handshake = lambda do |_raw, index|
      next if index > 2

      held.enqueue(index)
      release.wait
    end
    with_raw_http1(peer: ok_peer, tls: true, before_handshake: before_handshake, connect_timeout: 0.2,
                   connection_observer: recording(events)) do |transport, origin|
      rpc_error { transport.call(request(origin)) }
      expect(held.dequeue).to eq(1)
      expect(typed(events, :attempt_finished).map(&:outcome)).to eq([:timeout])
      expect(states(events)).to eq([%i[idle connecting], %i[connecting transient_failure]])

      # A deadline that expires before connect_timeout is the call's own end.
      rpc_error("deadline_exceeded") { transport.call(request(origin, deadline: ConnectRPC::Deadline.new(0.1))) }
      expect(held.dequeue).to eq(2)
      expect(typed(events, :attempt_finished).size).to eq(1)
      expect(states(events).last(2)).to eq([%i[transient_failure connecting], %i[connecting transient_failure]])

      expect(transport.call(request(origin)).body).to eq("ok")
      expect(states(events).last(2)).to eq([%i[transient_failure connecting], %i[connecting ready]])
      expect(typed(events, :attempt_finished).map(&:outcome)).to eq(%i[timeout ready])
      expect(current_state).to eq(["ready"])
    ensure
      release.resolve(nil)
    end
  end

  it "publishes no verdict for a cancelled dial or one its deadline abandons" do
    events = []
    held = Async::Queue.new
    release = Async::Promise.new
    before_handshake = lambda do |_raw, index|
      held.enqueue(index)
      release.wait
    end
    with_raw_http1(peer: ok_peer, tls: true, before_handshake: before_handshake,
                   connection_observer: recording(events)) do |transport, origin, _accepted, task|
      source = ConnectRPC::CancellationSource.new
      outgoing = request(origin).tap { |value| value.cancellation = source.token }
      caller = task.async { rpc_error(nil) { transport.call(outgoing) } }
      expect(held.dequeue).to eq(1)
      expect(events.last.state).to eq(:connecting)
      expect(counts(events.last)).to eq([0, 0, 1])
      source.cancel
      caller.wait
      wait_until(task, "abandoned dial unwinds") { counts(events.last) == [0, 0, 0] && events.last.state == :idle }

      rpc_error("deadline_exceeded") { transport.call(request(origin, deadline: ConnectRPC::Deadline.new(0.1))) }
      expect(held.dequeue).to eq(2)
      expect(typed(events, :attempt_finished)).to be_empty
      expect(states(events)).to eq([%i[idle connecting], %i[connecting idle]] * 2)
      expect(counts(events.last)).to eq([0, 0, 0])
      expect(current_state).to eq(["idle"])
    ensure
      release.resolve(nil)
    end
  end

  it "settles a TLS verification failure before a held lifecycle detach" do
    events = []
    transport = nil
    release = Async::Promise.new
    # Holds the dial task's detach until the connect timeout's expiry ends the
    # call and its cleanup cancels the dial task.
    lifecycle = detach_lifecycle do |_token|
      release.wait if transport.instance_variable_get(:@leases).any? { |lease| lease.setup.equal?(Async::Task.current) }
    end
    with_raw_http1(peer: ok_peer, tls: true) do |_, origin|
      with_ca(tls_material.fetch(:client_ca)) do |wrong|
        transport = described_class.new(origin: origin, ca_file: wrong, connect_timeout: 0.2,
                                        connection_observer: recording(events))
        rpc_error(nil) { transport.call(request(origin).tap { |outgoing| outgoing.lifecycle = lifecycle }) }
        attempts = typed(events, :attempt_finished)
        expect(attempts.map(&:outcome)).to eq([:tls])
        expect(attempts.first.duration).to be < 0.2
        expect(events.last.state).to eq(:transient_failure)
      ensure
        release.resolve(nil)
        transport&.close(grace: 0)
      end
    end
  end

  it "starts the connect timeout after the dial's connecting delivery" do
    events = []
    connect_timeout = 0.2
    observer = lambda do |event|
      events << event
      if event.type == :state_changed && event.state == :connecting
        # connect_timeout is the boundary under test: this delivery outlasts it
        # on the monotonic clock before the dial runs.
        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        sleep(0.01) while Process.clock_gettime(Process::CLOCK_MONOTONIC) - started < connect_timeout * 2
      end
      metrics.call(event)
    end
    with_raw_http1(peer: ok_peer, tls: true, connect_timeout: connect_timeout,
                   connection_observer: observer) do |transport, origin|
      response = begin
        transport.call(request(origin))
      rescue ConnectRPC::Error => e
        e
      end
      expect(typed(events, :attempt_finished).map(&:outcome)).to eq([:ready])
      expect(response.body).to eq("ok")
      expect(current_state).to eq(["ready"])
    end
  end

  it "abandons a dial whose connect timeout expires after a forced close started" do
    events = []
    entered = Async::Promise.new
    release = Async::Promise.new
    dial_release = Async::Promise.new
    transport = nil
    # Holds the first call's cleanup task, which the forced close waits on for
    # up to CLEANUP_SECONDS before it cleans up the second call.
    held_cleanup = detach_lifecycle do |_token|
      next unless transport.instance_variable_get(:@calls).keys.any? do |operation|
        operation[:cleanup_task].equal?(Async::Task.current)
      end

      entered.resolve(nil)
      release.wait
    end
    # Holds the second call's dial task before it opens a socket.
    held_dial = hooked_lifecycle(attach: lambda do
      dialing = transport.instance_variable_get(:@leases).any? { |lease| lease.setup.equal?(Async::Task.current) }
      dial_release.wait if dialing
    end)
    peer_entered = Async::Queue.new
    peer_release = Async::Queue.new
    with_raw_http1(peer: held_peer(peer_entered, peer_release), connection_limit: 2, connect_timeout: 0.3,
                   connection_observer: recording(events)) do |current, origin, _, task|
      transport = current
      first = task.async do
        rpc_error(nil) { transport.call(request(origin).tap { |outgoing| outgoing.lifecycle = held_cleanup }) }
      end
      peer_entered.dequeue
      second = task.async do
        rpc_error(nil) { transport.call(request(origin).tap { |outgoing| outgoing.lifecycle = held_dial }) }
      end
      wait_until(task, "second dial starts") { counts(events.last) == [1, 0, 1] }
      dial = transport.instance_variable_get(:@leases).find { |lease| lease.attempt == :open }
      closer = task.async { transport.close(grace: 0) }
      entered.wait
      # The second dial's connect timeout expires after the close forced it.
      wait_until(task, "second dial's connect timeout") { dial.attempt != :open }
      release.resolve(nil)
      expect(closer.wait).to be(false)
      [first, second].each(&:wait)
      expect(typed(events, :attempt_finished).map(&:outcome)).to eq([:ready])
      expect(current_state).to eq(["closed"])
      expect(count_gauges).to eq("active" => 0, "draining" => 0, "pending_calls" => 0)
    ensure
      release.resolve(nil)
      dial_release.resolve(nil)
    end
  end

  it "converges after a call is cancelled while its connecting delivery is held" do
    events = []
    entered = Async::Promise.new
    armed = true
    observer = lambda do |event|
      events << event
      if armed && event.type == :state_changed && event.state == :connecting
        armed = false
        entered.resolve(nil)
        # The call's cleanup cancels this delivering task.
        Async::Promise.new.wait
      end
      metrics.call(event)
    end
    with_raw_http1(peer: ok_peer, connection_observer: observer) do |transport, origin, _, task|
      source = ConnectRPC::CancellationSource.new
      outgoing = request(origin).tap { |value| value.cancellation = source.token }
      caller = task.async { rpc_error(nil) { transport.call(outgoing) } }
      entered.wait
      source.cancel
      caller.wait
      expect(typed(events, :attempt_finished)).to be_empty
      expect(current_state).to eq(["idle"])
      expect(count_gauges).to eq("active" => 0, "draining" => 0, "pending_calls" => 0)

      expect(transport.call(request(origin)).body).to eq("ok")
      expect(typed(events, :attempt_finished).map(&:outcome)).to eq([:ready])
      expect(current_state).to eq(["ready"])
      expect(count_gauges).to eq("active" => 1, "draining" => 0, "pending_calls" => 0)
    end
  end

  it "redelivers the state after an interrupted connecting delivery, though it returns to the last one delivered" do
    entered = Async::Promise.new
    observer = forward_then_hold(entered) { |event| event.type == :state_changed && event.state == :connecting }
    with_raw_http1(peer: ok_peer, connection_observer: observer) do |transport, origin, _, task|
      source = ConnectRPC::CancellationSource.new
      outgoing = request(origin).tap { |value| value.cancellation = source.token }
      caller = task.async { rpc_error(nil) { transport.call(outgoing) } }
      entered.wait
      expect(current_state).to eq(["connecting"])
      source.cancel
      # The cancelled call's cleanup flushes after joining the delivering task.
      caller.wait
      expect(current_state).to eq(["idle"])
      expect(count_gauges).to eq("active" => 0, "draining" => 0, "pending_calls" => 0)
    end
  end

  it "redelivers the counts after an interrupted counts delivery, though they return to the last ones delivered" do
    entered = Async::Promise.new
    observer = forward_then_hold(entered) { |event| event.type == :counts_changed && event.pending_calls == 1 }
    peer_entered = Async::Queue.new
    peer_release = Async::Queue.new
    with_raw_http1(peer: held_peer(peer_entered, peer_release), connection_limit: 1,
                   connection_observer: observer) do |transport, origin, _, task|
      first = task.async { transport.call(request(origin)) }
      peer_entered.dequeue
      source = ConnectRPC::CancellationSource.new
      outgoing = request(origin).tap { |value| value.cancellation = source.token }
      waiter = task.async { rpc_error(nil) { transport.call(outgoing) } }
      entered.wait
      expect(count_gauges["pending_calls"]).to eq(1)
      source.cancel
      waiter.wait
      expect(current_state).to eq(["ready"])
      expect(count_gauges).to eq("active" => 1, "draining" => 0, "pending_calls" => 0)
      peer_release.enqueue(true)
      expect(first.wait.body).to eq("ok")
    end
  end

  it "counts a connection as active while leased and while parked" do
    events = []
    entered = Async::Queue.new
    release = Async::Queue.new
    with_raw_http1(peer: held_peer(entered, release),
                   connection_observer: recording(events)) do |transport, origin, _, task|
      call = task.async { transport.call(request(origin)) }
      entered.dequeue
      expect(events.last.state).to eq(:ready)
      expect(counts(events.last)).to eq([1, 0, 0])
      published = events.size
      release.enqueue(true)
      expect(call.wait.body).to eq("ok")
      expect(events.size).to eq(published)
      expect(count_gauges).to eq("active" => 1, "draining" => 0, "pending_calls" => 0)
    end
  end

  it "counts a call waiting for a lease as pending until it proceeds" do
    events = []
    entered = Async::Queue.new
    release = Async::Queue.new
    with_raw_http1(peer: held_peer(entered, release), connection_limit: 1,
                   connection_observer: recording(events)) do |transport, origin, accepted, task|
      first = task.async { transport.call(request(origin)) }
      entered.dequeue
      second = task.async { transport.call(request(origin)) }
      wait_until(task, "second call waits") { counts(events.last) == [1, 0, 1] }
      expect(events.last.type).to eq(:counts_changed)
      expect(count_gauges["pending_calls"]).to eq(1)
      release.enqueue(true)
      expect(first.wait.body).to eq("ok")
      entered.dequeue
      expect(counts(events.last)).to eq([1, 0, 0])
      release.enqueue(true)
      expect(second.wait.body).to eq("ok")
      expect(accepted.size).to eq(1)
      expect(count_gauges).to eq("active" => 1, "draining" => 0, "pending_calls" => 0)
    end
  end

  it "publishes one connection_closed when a non-200 response retires the connection" do
    events = []
    with_http1_peer(response: http1_wire("no", status: "HTTP/1.1 503 Service Unavailable"),
                    connection_observer: recording(events)) do |transport, origin|
      expect(transport.call(request(origin)).status).to eq(503)
      closed = typed(events, :connection_closed)
      expect(closed.map(&:outcome)).to eq([:closed])
      expect(closed.first.duration).to be_nil
      expect(counts(events.last)).to eq([0, 0, 0])
      expect(states(events)).to eq([%i[idle connecting], %i[connecting ready], %i[ready idle]])
      expect(count_gauges).to eq("active" => 0, "draining" => 0, "pending_calls" => 0)
    end
  end

  it "counts a retiring connection as draining until its cleanup joins" do
    events = []
    entered = Async::Promise.new
    release = Async::Promise.new
    transport = nil
    lifecycle = detach_lifecycle do |_token|
      operation = transport.instance_variable_get(:@calls).keys.first
      next unless operation && operation[:cleanup_task].equal?(Async::Task.current)

      entered.resolve(nil)
      release.wait
    end
    with_http1_peer(response: http1_wire("no", status: "HTTP/1.1 503 Service Unavailable"),
                    connection_observer: recording(events)) do |current, origin, _, _, task|
      transport = current
      call = task.async { transport.call(request(origin).tap { |outgoing| outgoing.lifecycle = lifecycle }) }
      entered.wait
      expect(counts(events.last)).to eq([0, 1, 0])
      expect(count_gauges).to eq("active" => 0, "draining" => 1, "pending_calls" => 0)
      expect(typed(events, :connection_closed)).to be_empty
      release.resolve(nil)
      expect(call.wait.status).to eq(503)
      expect(typed(events, :connection_closed).size).to eq(1)
      expect(counts(events.last)).to eq([0, 0, 0])
      expect(events.last.state).to eq(:idle)
    ensure
      release.resolve(nil)
    end
  end

  it "keeps a complete response that its cleanup task finds not reusable while the observer stalls" do
    events = []
    transport = nil
    stalled = Async::Promise.new
    observer = lambda do |event|
      events << event
      # Only a delivery from the time-bounded cleanup task stalls.
      in_cleanup = transport.instance_variable_get(:@calls).keys.any? do |operation|
        operation[:cleanup_task].equal?(Async::Task.current)
      end
      stalled.wait if in_cleanup
      metrics.call(event)
    end
    with_http1_peer(response: http1_wire(fields: "Connection: close\r\n"),
                    connection_observer: observer) do |current, origin|
      transport = current
      expect(transport.call(request(origin)).body).to eq("ok")
      expect(typed(events, :connection_closed).size).to eq(1)
      expect(counts(events.last)).to eq([0, 0, 0])
      expect(count_gauges).to eq("active" => 0, "draining" => 0, "pending_calls" => 0)
    ensure
      stalled.resolve(nil)
    end
  end

  it "publishes draining for a Connection: close response once its cleanup ends, before removal" do
    events = []
    with_http1_peer(response: http1_wire(fields: "Connection: close\r\n"),
                    connection_observer: recording(events)) do |transport, origin|
      expect(transport.call(request(origin)).body).to eq("ok")
      drained = events.index { |event| counts(event) == [0, 1, 0] }
      closed = events.index { |event| event.type == :connection_closed }
      expect(drained).not_to be_nil
      expect(drained).to be < closed
      expect(counts(events.last)).to eq([0, 0, 0])
    end
  end

  it "publishes one connection_closed for a stale idle connection retired at acquire" do
    events = []
    close_first = Async::Promise.new
    # The first connection closes once its one response's connection is parked.
    peer = lambda do |native, socket, _raw, index|
      loop do
        incoming = native.read_request
        break unless incoming

        incoming.last&.each { |_| nil }
        socket.write(http1_wire)
        native.send_end_stream!
        next unless index == 1

        close_first.wait
        break
      end
    end
    with_raw_http1(peer: peer, connection_observer: recording(events)) do |transport, origin, accepted, task|
      expect(transport.call(request(origin)).body).to eq("ok")
      close_first.resolve(nil)
      wait_until(task, "server closes the idle connection") { accepted.first.closed? }
      published = events.size
      expect(transport.call(request(origin)).body).to eq("ok")
      expect(accepted.size).to eq(2)
      expect(events.drop(published).map { |event| [event.type, event.state, *counts(event)] }).to eq(
        [[:state_changed, :idle, 0, 0, 0], [:connection_closed, :idle, 0, 0, 0],
         [:state_changed, :connecting, 0, 0, 1], [:state_changed, :ready, 1, 0, 0],
         [:attempt_finished, :ready, 1, 0, 0]]
      )
    end
  end

  it "publishes one connection_closed before the resend's dial when a stale GET is resent" do
    events = []
    served = Hash.new(0)
    # The first connection closes after reading its second request.
    peer = lambda do |native, socket, _raw, index|
      loop do
        incoming = native.read_request
        break unless incoming

        incoming.last&.each { |_| nil }
        served[index] += 1
        break if index == 1 && served[index] == 2

        socket.write(http1_wire)
        native.send_end_stream!
      end
    end
    with_raw_http1(peer: peer, connection_observer: recording(events)) do |transport, origin, accepted|
      expect(transport.call(request("#{origin}/get", method: "GET")).body).to eq("ok")
      published = events.size
      expect(transport.call(request("#{origin}/get", method: "GET")).body).to eq("ok")
      expect(served).to eq(1 => 2, 2 => 1)
      expect(accepted.size).to eq(2)
      # The first attempt's cleanup retires its connection, which drains until removed.
      expect(events.drop(published).map { |event| [event.type, event.state, *counts(event)] }).to eq(
        [[:state_changed, :idle, 0, 1, 0], [:connection_closed, :idle, 0, 0, 0],
         [:state_changed, :connecting, 0, 0, 1], [:state_changed, :ready, 1, 0, 0],
         [:attempt_finished, :ready, 1, 0, 0]]
      )
    end
  end

  it "keeps the ready verdict of a dial whose lifecycle detach is held when the call is cancelled" do
    events = []
    entered = Async::Promise.new
    release = Async::Promise.new
    transport = nil
    lifecycle = detach_lifecycle do |_token|
      resource = transport.instance_variable_get(:@leases).first
      next unless resource&.setup.equal?(Async::Task.current) && resource.connection

      entered.resolve(nil)
      release.wait
    end
    with_http1_peer(response: http1_wire, connection_observer: recording(events)) do |current, origin, _, _, task|
      transport = current
      source = ConnectRPC::CancellationSource.new
      outgoing = request(origin).tap do |value|
        value.lifecycle = lifecycle
        value.cancellation = source.token
      end
      call = task.async { rpc_error(nil) { transport.call(outgoing) } }
      entered.wait
      source.cancel
      call.wait
      wait_until(task, "retired connection published") { counts(events.last) == [0, 0, 0] }
      expect(typed(events, :attempt_finished).map(&:outcome)).to eq([:ready])
      expect(typed(events, :connection_closed).size).to eq(1)
      expect(events.last.state).to eq(:idle)
    ensure
      release.resolve(nil)
    end
  end

  it "converges on the closed state when close overlaps a blocked observer delivery" do
    entered = Async::Promise.new
    release = Async::Promise.new
    armed = true
    events = []
    observer = lambda do |event|
      events << event
      if armed && event.type == :state_changed && event.state == :ready
        armed = false
        entered.resolve(nil)
        release.wait
      end
      metrics.call(event)
    end
    with_http1_peer(response: http1_wire, connection_observer: observer) do |transport, origin, _, _, task|
      call = task.async { transport.call(request(origin)) }
      entered.wait
      closer = task.async { transport.close(grace: 2) }
      wait_until(task, "close starts") { transport.inspect.include?("state=closing") }
      release.resolve(nil)
      expect(call.wait.body).to eq("ok")
      expect(closer.wait).to be(true)
      expect(current_state).to eq(["closed"])
      expect(count_gauges).to eq("active" => 0, "draining" => 0, "pending_calls" => 0)
      expect(events.last.state).to eq(:closed)
    ensure
      release.resolve(nil)
    end
  end

  it "delivers the closed state after a held delivery that a forced close overlapped" do
    entered = Async::Promise.new
    release = Async::Promise.new
    armed = true
    observer = lambda do |event|
      if armed && event.type == :admission_rejected
        armed = false
        entered.resolve(nil)
        release.wait
      end
      metrics.call(event)
    end
    peer_entered = Async::Queue.new
    peer_release = Async::Queue.new
    with_raw_http1(peer: held_peer(peer_entered, peer_release), max_requests: 1,
                   connection_observer: observer) do |transport, origin, _, task|
      held = task.async { rpc_error(nil) { transport.call(request(origin)) } }
      peer_entered.dequeue
      # The rejected caller's own fiber delivers; close does not cancel it.
      rejected = task.async { rpc_error { transport.call(request(origin)) } }
      entered.wait
      expect(transport.close(grace: 0)).to be(false)
      held.wait
      expect(current_state).to eq(["ready"])
      release.resolve(nil)
      expect(rejected.wait.message).to include("admission is full")
      expect(current_state).to eq(["closed"])
      expect(count_gauges).to eq("active" => 0, "draining" => 0, "pending_calls" => 0)
      expect(recorder.total(:client_admission_rejected_total)).to eq(1)
    ensure
      release.resolve(nil)
    end
  end

  it "delivers the closed state again after its delivery is interrupted" do
    entered = Async::Promise.new
    release = Async::Promise.new
    armed = true
    delivering = nil
    observer = lambda do |event|
      if armed && event.type == :state_changed && event.state == :closed
        armed = false
        delivering = Async::Task.current
        entered.resolve(nil)
        release.wait
      end
      metrics.call(event)
    end
    with_http1_peer(response: http1_wire, connection_observer: observer) do |transport, origin, _, _, task|
      expect(transport.call(request(origin)).body).to eq("ok")
      closer = task.async { transport.close }
      entered.wait
      delivering.cancel
      closer.wait
      expect(transport.inspect).to include("state=closed")
      expect(current_state).to eq(["closed"])
      expect(count_gauges).to eq("active" => 0, "draining" => 0, "pending_calls" => 0)
    ensure
      release.resolve(nil)
    end
  end

  it "publishes closed with zero counts when its owner exits without close" do
    events = []
    with_http1_peer(response: http1_wire) do |_, origin, _, _, task|
      owner = task.async do
        transport = described_class.new(origin: origin, connection_observer: recording(events))
        expect(transport.call(request(origin)).body).to eq("ok")
      end
      owner.wait
      wait_until(task, "the owner guard closes the transport") { events.last.state == :closed }
      expect(states(events).last(2)).to eq([%i[ready closing], %i[closing closed]])
      expect(counts(events.last)).to eq([0, 0, 0])
      expect(typed(events, :connection_closed)).to be_empty
      expect(current_state).to eq(["closed"])
      expect(count_gauges).to eq("active" => 0, "draining" => 0, "pending_calls" => 0)
    end
  end

  it "publishes no verdict for dials a forced close abandons and ends closed with zero counts" do
    events = []
    held = Async::Queue.new
    release = Async::Promise.new
    before_handshake = lambda do |_raw, index|
      held.enqueue(index)
      release.wait
    end
    with_raw_http1(peer: ok_peer, tls: true, before_handshake: before_handshake, connection_limit: 2,
                   connection_observer: recording(events)) do |transport, origin, _accepted, task|
      # Close shuts down every raw socket before it cleans up the first
      # operation, so the second dial can fail on its own socket first.
      calls = Array.new(2) { task.async { rpc_error { transport.call(request(origin)) } } }
      expect(Array.new(2) { held.dequeue }).to eq([1, 2])
      calls << task.async { rpc_error { transport.call(request(origin)) } }
      wait_until(task, "dial and lease waiters") { counts(events.last) == [0, 0, 3] }
      expect(transport.close(grace: 0)).to be(false)
      calls.each(&:wait)
      expect(typed(events, :attempt_finished)).to be_empty
      expect(events.last.type).to eq(:state_changed)
      expect(events.last.state).to eq(:closed)
      expect(counts(events.last)).to eq([0, 0, 0])
      expect(current_state).to eq(["closed"])
    ensure
      release.resolve(nil)
    end
  end

  it "publishes closing with live counts while a graceful close lets a call finish" do
    events = []
    entered = Async::Queue.new
    release = Async::Queue.new
    with_raw_http1(peer: held_peer(entered, release),
                   connection_observer: recording(events)) do |transport, origin, _, task|
      call = task.async { transport.call(request(origin)) }
      entered.dequeue
      closer = task.async { transport.close(grace: 2) }
      wait_until(task, "closing published") { events.last.state == :closing }
      expect(counts(events.last)).to eq([1, 0, 0])
      release.enqueue(true)
      expect(call.wait.body).to eq("ok")
      expect(closer.wait).to be(true)
      expect(states(events).last(2)).to eq([%i[ready closing], %i[closing closed]])
      expect(counts(events.last)).to eq([0, 0, 0])
      expect(typed(events, :connection_closed)).to be_empty
    end
  end

  it "publishes admission rejections at max_requests and none once closed" do
    events = []
    entered = Async::Queue.new
    release = Async::Queue.new
    with_raw_http1(peer: held_peer(entered, release), max_requests: 1,
                   connection_observer: recording(events)) do |transport, origin, _, task|
      held = task.async { transport.call(request(origin)) }
      entered.dequeue
      error = rpc_error { transport.call(request(origin)) }
      expect(error.message).to include("admission is full")
      expect(typed(events, :admission_rejected).size).to eq(1)
      expect(recorder.total(:client_admission_rejected_total)).to eq(1)
      release.enqueue(true)
      expect(held.wait.body).to eq("ok")
      transport.close
      error = rpc_error { transport.call(request(origin)) }
      expect(error.message).to include("admission is closed")
      expect(typed(events, :admission_rejected).size).to eq(1)
    end
  end

  it "ignores an observer's Async timeout at closing like any other observer failure" do
    events = []
    observer = lambda do |event|
      events << event
      metrics.call(event)
      raise Async::TimeoutError, "observer timeout" if event.type == :state_changed && event.state == :closing
    end
    entered = Async::Queue.new
    release = Async::Queue.new
    with_raw_http1(peer: held_peer(entered, release), connection_observer: observer) do |transport, origin, _, task|
      call = task.async { transport.call(request(origin)) }
      entered.dequeue
      closer = task.async { transport.close(grace: 5) }
      wait_until(task, "closing delivered") { events.last.state == :closing }
      release.enqueue(true)
      expect(call.wait.body).to eq("ok")
      expect(closer.wait).to be(true)
      expect(states(events).last(2)).to eq([%i[ready closing], %i[closing closed]])
      expect(counts(events.last)).to eq([0, 0, 0])
      expect(current_state).to eq(["closed"])
      expect(count_gauges).to eq("active" => 0, "draining" => 0, "pending_calls" => 0)
    end
  end

  it "publishes closing then closed for an idle connection without a connection_closed" do
    events = []
    with_http1_peer(response: http1_wire, connection_observer: recording(events)) do |transport, origin|
      expect(transport.call(request(origin)).body).to eq("ok")
      expect(transport.close).to be(true)
      expect(states(events).last(2)).to eq([%i[ready closing], %i[closing closed]])
      expect(counts(events.last)).to eq([0, 0, 0])
      expect(typed(events, :connection_closed)).to be_empty
      expect(current_state).to eq(["closed"])
      expect(count_gauges).to eq("active" => 0, "draining" => 0, "pending_calls" => 0)
    end
  end

  it "ignores observer failures and rejects transport calls and close from the observer" do
    reentry = []
    transport = nil
    origin = nil
    observer = lambda do |event|
      if event.type == :state_changed && event.state == :ready
        [-> { transport.call(request(origin)) }, -> { transport.close }].each do |attempt|
          attempt.call
        rescue ConnectRPC::Async::LifecycleError => e
          reentry << e.message
        end
      end
      raise "observer failure"
    end
    with_http1_peer(response: http1_wire, connection_observer: observer) do |current, address|
      transport = current
      origin = address
      2.times { expect(transport.call(request(origin)).body).to eq("ok") }
      expect(reentry).to eq(["Transport calls and close are not allowed from a connection observer"] * 2)
      expect(transport.close).to be(true)
    end
  end
end
