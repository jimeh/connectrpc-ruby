# frozen_string_literal: true

require_relative "support/connection_peer"
require_relative "support/keepalive_client"

RequestBodyDeadlineFixture = Struct.new(:host, :session, :clock, :client, :log) do
  def admitted = session.instance_variable_get(:@admitted)
  def resets = client.wire.resets
  def outcome = log[:completions].first.outcome
  def due(seconds) = clock.sleepers.select { |sleeper| sleeper.seconds == seconds }.map(&:due)
end

# `request_body_deadline` over a real server connection, on a FakeClock.
# `request_body_timeout` is shorter, so a steady trickle never reaches it.
RSpec.describe "Request body deadline" do
  include KeepaliveClient

  let(:deadline) { 45 }
  let(:timeout) { 20 }
  let(:error_name) { "ConnectRPC::Async::Internal::RequestBodyTimeout" }

  def encoded(name) = AsyncHelpers::MESSAGE.encode(AsyncHelpers::MESSAGE.new(name: name))
  def enveloped(name) = [0, encoded(name).bytesize].pack("CN") + encoded(name)
  def echo_path = AsyncHelpers::ECHO::ECHO.path

  def stream_methods
    @stream_methods ||= [ConnectRPC::ServerStreamMethod, ConnectRPC::ClientStreamMethod,
                         ConnectRPC::BidiStreamMethod].map do |type|
      type.new(service: "test.Deadline", name: type.name.split("::").last,
               request_type: AsyncHelpers::MESSAGE, response_type: AsyncHelpers::MESSAGE)
    end
  end

  # A unary call named hold* waits for its release; streams echo.
  def rpc_server(log)
    watch, collect, chat = stream_methods
    echo = lambda do |message, _context|
      log[:invoked] << message.name
      log[:release].wait if message.name.start_with?("hold")
      message
    end
    handlers = AsyncHelpers::ECHO.handlers(echo: echo, fail: echo).merge(
      watch.path => ->(message, output, _context) { output.send_message(message) },
      collect.path => ->(reader, _context) { reader.receive },
      chat.path => ->(stream, _context) { stream.send_message(stream.receive) }
    )
    observer = Object.new
    observer.define_singleton_method(:finished) { |completion| log[:completions] << completion }
    subscriber = Object.new
    subscriber.define_singleton_method(:start) { |_call| observer }
    ConnectRPC::Server.new(
      services: [AsyncHelpers::ECHO::SERVICE, ConnectRPC::Service.new(name: "test.Deadline", rpcs: stream_methods)],
      binding: ConnectRPC::Bindings::GoogleProtobuf.new, handlers: handlers, protocol: %i[connect grpc grpc_web],
      instrumentation: ConnectRPC::Instrumentation.new(subscribers: [subscriber])
    )
  end

  # Reads its input, unless the path says otherwise, and logs what it read,
  # also when it was cancelled while it waited. /open returns a response whose
  # body does not end.
  def fallback(log)
    lambda do |request|
      log[:invoked] << request.path
      log[:requests] << request
      request.body.close if request.path == "/close"
      log[:release].wait unless %w[/read /open].include?(request.path)
      Protocol::HTTP::Response[200, {}, request.path == "/open" ? log[:output] : ["done"]]
    ensure
      unless %w[/close /ignore /open].include?(request.path)
        begin
          log[:read] << request.body&.join
        rescue StandardError => e
          log[:read] << e
        end
      end
    end
  end

  # A nil deadline is left out, as the option's default.
  def with_host(task, request_body_deadline: deadline, request_body_timeout: timeout, **)
    log = { invoked: [], requests: [], completions: [], read: [], release: Async::Promise.new,
            output: Protocol::HTTP::Body::Writable.new }
    host = ConnectRPC::Async::Host.new(
      server: rpc_server(log), fallback: fallback(log), idle_timeout: nil,
      keepalive: ConnectRPC::Async::ServerKeepalive.new(time: nil),
      request_body_timeout: request_body_timeout, **{ request_body_deadline: request_body_deadline }.compact, **
    ).start
    session = host_session(host)
    clock = ConnectionPeer::FakeClock.new
    session.instance_variable_set(:@clock, clock)
    client = keepalive_client(task, host.port)
    wait_until(task, "server connection") { served(session) }
    yield RequestBodyDeadlineFixture.new(host, session, clock, client, log)
  ensure
    log[:release].resolve(true) unless log[:release].resolved?
    log[:output].close
    close_keepalive_client(client)
    host&.close(grace: 0)
  end

  def served(session)
    resource = session.instance_variable_get(:@resources).first
    resource if resource&.upkeep && resource.connection&.reader_task
  end

  def open_request(fixture, path, media: "application/proto", headers: [])
    id = fixture.client.connection.next_stream_id
    fields = request_headers(path, *headers).map { |key, value| [key, key == "content-type" ? media : value] }
    raw_headers(fixture.client, id, fields)
    id
  end

  # A request whose headers arrived at 0 and whose deadline is pending. The
  # PING flushes the server's control frames, whose own bound is shorter.
  def open_bounded(task, fixture, path, **)
    id = open_request(fixture, path, **)
    await_due(task, fixture.clock, deadline)
    ping_through(task, fixture.client, format("open%04d", id))
    id
  end

  def await_cancel(task, fixture, id)
    wait_until(task, "CANCEL; resets #{fixture.resets}") { fixture.resets[id] == KeepaliveClient::CANCEL }
  end

  def expect_open(task, fixture, payload)
    ping_through(task, fixture.client, payload)
    expect(fixture.resets).to eq({})
  end

  # The class of what a later read of an unread body raises, if anything.
  def read_error(request)
    request.body.read
    nil
  rescue StandardError => e
    e.class.name
  end

  def expect_served(fixture)
    response = fixture.client.connection.call(connect_request(echo_path, "after"))
    expect([response.status, response.read]).to eq([200, encoded("after")])
  end

  # Runs the block in each request Context's cancellation listener.
  def on_cancel(&)
    allow(ConnectRPC::Context).to receive(:new).and_wrap_original do |original, **options|
      original.call(**options).tap { |context| context.on_cancel(&) }
    end
  end

  it "ends a trickling unary body with CANCEL at the deadline and frees its slot" do
    events = []
    on_cancel { events << :cancelled }
    reactor do |task|
      with_host(task, max_requests: 1) do |fixture|
        id = open_bounded(task, fixture, echo_path)
        await_due(task, fixture.clock, 20)
        # One byte within each request_body_timeout.
        { 15 => 35, 30 => 50, 44 => 64 }.each do |now, due|
          fixture.clock.advance(now - fixture.clock.now)
          raw_data(fixture.client, id, "\n")
          await_due(task, fixture.clock, due)
        end
        expect_open(task, fixture, "before44")
        expect(events).to eq([])
        fixture.clock.advance(1)
        await_cancel(task, fixture, id)
        wait_until(task, "admission released") { fixture.admitted.empty? }
        expect(events).to eq([:cancelled])
        expect([fixture.outcome.code, fixture.outcome.error.class.name, fixture.outcome.error.message])
          .to eq(["canceled", error_name, "HTTP/2 request body did not end within request_body_deadline"])
        expect(fixture.log[:invoked]).to eq([])
        expect_served(fixture)
        expect(fixture.client.wire.goaways).to eq([])
      end
    end
  end

  {
    "a Connect unary call" => [:echo, "application/proto"],
    "a gRPC unary call" => [:echo, "application/grpc"],
    "a gRPC-Web unary call" => [:echo, "application/grpc-web+proto"],
    "a Connect server stream" => [:watch, "application/connect+proto"],
    "a gRPC server stream" => [:watch, "application/grpc"],
    "a fallback request" => [:fallback, "text/plain"]
  }.each do |name, (route, media)|
    it "bounds the body of #{name}" do
      reactor do |task|
        with_host(task, request_body_timeout: nil) do |fixture|
          path = { echo: echo_path, watch: stream_methods.first.path, fallback: "/read" }.fetch(route)
          headers = media == "application/grpc" ? [%w[te trailers]] : []
          id = open_bounded(task, fixture, path, media: media, headers: headers)
          raw_data(fixture.client, id, "\0")
          fixture.clock.advance(44)
          expect_open(task, fixture, "before44")
          fixture.clock.advance(1)
          await_cancel(task, fixture, id)
          wait_until(task, "admission released") { fixture.admitted.empty? }
        end
      end
    end
  end

  it "ends a body that nobody reads, and frees the slot once the application returns" do
    reactor do |task|
      with_host(task, max_requests: 1) do |fixture|
        id = open_bounded(task, fixture, "/late")
        raw_data(fixture.client, id, "unread")
        wait_until(task, "fallback entered") { fixture.log[:invoked] == ["/late"] }
        fixture.clock.advance(45)
        await_cancel(task, fixture, id)
        expect(fixture.admitted.size).to eq(1)
        fixture.log[:release].resolve(true)
        wait_until(task, "admission released") { fixture.admitted.empty? }
        # The late read raises instead of returning what had arrived.
        expect(fixture.log[:read].map { |error| error.class.name }).to eq([error_name])
        expect_served(fixture)
      end
    end
  end

  it "leaves a body that ended in time alone, however long its handler runs" do
    reactor do |task|
      with_host(task) do |fixture|
        bytes = encoded("hold")
        id = open_bounded(task, fixture, echo_path)
        await_due(task, fixture.clock, 20)
        { 15 => 35, 30 => 50 }.each do |now, due|
          fixture.clock.advance(15)
          raw_data(fixture.client, id, bytes.byteslice((now / 15) - 1, 1))
          await_due(task, fixture.clock, due)
        end
        fixture.clock.advance(14)
        raw_data(fixture.client, id, bytes.byteslice(2..), end_stream: true)
        wait_until(task, "handler entered") { fixture.log[:invoked] == ["hold"] }
        fixture.clock.advance(10)
        expect_open(task, fixture, "after054")
        fixture.log[:release].resolve(true)
        wait_until(task, "response") { fixture.client.wire.data_bytes[id] == bytes.bytesize }
        wait_until(task, "call finished") { fixture.log[:completions].any? }
        expect(fixture.outcome.code).to eq("OK")
        expect(fixture.resets).to eq({})
      end
    end
  end

  it "keeps content of an ended body that is read only after the deadline" do
    reactor do |task|
      with_host(task) do |fixture|
        id = open_bounded(task, fixture, "/late")
        raw_data(fixture.client, id, "whole", end_stream: true)
        ping_through(task, fixture.client, "ended000")
        fixture.clock.advance(45)
        expect_open(task, fixture, "after045")
        fixture.log[:release].resolve(true)
        wait_until(task, "body read and answered") { fixture.log[:read].any? && fixture.admitted.empty? }
        expect(fixture.log[:read]).to eq(["whole"])
      end
    end
  end

  it "leaves a body that the application closed alone" do
    reactor do |task|
      with_host(task) do |fixture|
        id = open_bounded(task, fixture, "/close")
        wait_until(task, "fallback closed its input") { fixture.log[:invoked] == ["/close"] }
        fixture.clock.advance(45)
        expect_open(task, fixture, "after045")
        fixture.log[:release].resolve(true)
        wait_until(task, "response") { fixture.client.wire.data_bytes[id] == "done".bytesize }
        # The response ended before the request, which NO_ERROR says is fine.
        wait_until(task, "admission released") { fixture.admitted.empty? }
        expect(fixture.resets.values - [KeepaliveClient::NO_ERROR]).to eq([])
      end
    end
  end

  %i[client bidi].each.with_index(1) do |kind, index|
    it "never bounds a #{kind} stream's input" do
      reactor do |task|
        with_host(task) do |fixture|
          id = open_request(fixture, stream_methods[index].path, media: "application/connect+proto")
          wait_until(task, "admitted") { fixture.admitted.values == [false] }
          fixture.clock.advance(100)
          expect_open(task, fixture, "after100")
          expect(fixture.clock.delays).not_to include(deadline)
          raw_data(fixture.client, id, enveloped("late"), end_stream: true)
          wait_until(task, "call finished") { fixture.log[:completions].any? }
          expect(fixture.outcome.code).to eq("OK")
          expect(fixture.resets).to eq({})
        end
      end
    end
  end

  { "request_body_timeout" => [20, 20], "request_body_deadline" => [nil, 45] }.each do |option, (per_read, at)|
    it "ends a stalled body with #{option} when that expires first" do
      reactor do |task|
        with_host(task, request_body_timeout: per_read) do |fixture|
          id = open_bounded(task, fixture, echo_path)
          await_due(task, fixture.clock, at)
          fixture.clock.advance(at - 1)
          expect_open(task, fixture, "before00")
          fixture.clock.advance(1)
          await_cancel(task, fixture, id)
          wait_until(task, "call finished") { fixture.log[:completions].any? }
          expect([fixture.outcome.error.class.name, fixture.outcome.error.message])
            .to match([error_name, end_with(option)])
          wait_until(task, "timers ended") { fixture.due(45).empty? }
        end
      end
    end
  end

  it "resets a body once when both bounds are overdue" do
    reactor do |task|
      with_host(task) do |fixture|
        id = open_bounded(task, fixture, echo_path)
        await_due(task, fixture.clock, 20)
        fixture.clock.advance(60)
        await_cancel(task, fixture, id)
        wait_until(task, "call finished") { fixture.log[:completions].any? }
        ping_through(task, fixture.client, "both0060")
        expect(fixture.client.wire.reset_counts).to eq(id => 1)
        expect([fixture.outcome.code, fixture.outcome.error.class.name]).to eq(["canceled", error_name])
      end
    end
  end

  # Both engines signal the call before the stream closes, so its listener
  # can yield while the deadline comes due.
  it "keeps the peer's reset as the error when the deadline comes due while a listener hears of it" do
    clock = nil
    on_cancel do
      clock.advance(45)
      Async::Task.current.yield
    end
    reactor do |task|
      with_host(task, request_body_timeout: nil) do |fixture|
        clock = fixture.clock
        id = open_bounded(task, fixture, echo_path)
        raw_reset(fixture.client, id)
        wait_until(task, "call finished") { fixture.log[:completions].any? }
        expect(clock.now).to eq(45)
        expect([fixture.outcome.code, fixture.outcome.error.class.name])
          .to eq(["canceled", "Protocol::HTTP2::StreamError"])
        expect_open(task, fixture, "after045")
      end
    end
  end

  it "leaves request_body_timeout to end a read while a listener holds up the peer's reset" do
    entered = Async::Promise.new
    release = Async::Promise.new
    on_cancel do
      entered.resolve(true)
      release.wait
    end
    reactor do |task|
      with_host(task) do |fixture|
        id = open_bounded(task, fixture, echo_path)
        await_due(task, fixture.clock, 20)
        raw_reset(fixture.client, id)
        entered.wait
        fixture.clock.advance(20)
        wait_until(task, "call finished") { fixture.log[:completions].any? }
        expect(fixture.outcome.code).to eq("canceled")
      ensure
        release.resolve(true)
      end
    end
  end

  it "keeps the peer's reset when processing ends, and the deadline comes due, while a listener hears of it" do
    reactor do |task|
      with_host(task, request_body_timeout: nil) do |fixture|
        id = open_bounded(task, fixture, "/ignore")
        wait_until(task, "fallback entered") { fixture.log[:requests].any? }
        request = fixture.log[:requests].first
        request.stream.processing_cancellation.on_cancel do
          # The fallback returns before the timer runs.
          fixture.log[:release].resolve(true)
          fixture.clock.advance(45)
          Async::Task.current.yield
        end
        raw_reset(fixture.client, id)
        wait_until(task, "admission released") { fixture.admitted.empty? }
        expect(fixture.clock.now).to eq(45)
        expect_open(task, fixture, "after045")
        expect(read_error(request)).not_to eq(error_name)
      end
    end
  end

  it "ends its timer with a request that ends early" do
    reactor do |task|
      with_host(task) do |fixture|
        id = open_bounded(task, fixture, echo_path)
        raw_reset(fixture.client, id)
        wait_until(task, "timer ended by the peer's reset") { fixture.due(45).empty? }

        open_bounded(task, fixture, "/ignore")
        fixture.log[:release].resolve(true)
        wait_until(task, "timer ended by an early response") { fixture.due(45).empty? }
        expect(fixture.session.instance_variable_get(:@input_deadlines)).to eq({})
      end
    end
  end

  it "ends the body, and frees the slot, while the lifecycle factory still runs" do
    reactor do |task|
      with_host(task, max_requests: 1) do |fixture|
        factory = fixture.session.instance_variable_get(:@lifecycle_factory)
        held = []
        gate = Async::Promise.new
        fixture.session.instance_variable_set(:@lifecycle_factory, lambda do |request|
          if request.headers["x-gate"]
            held << request.stream.id
            gate.wait
          end
          factory.call(request)
        end)
        id = open_bounded(task, fixture, echo_path, headers: [%w[x-gate 1]])
        wait_until(task, "factory held") { held == [id] }
        fixture.clock.advance(45)
        await_cancel(task, fixture, id)
        expect_served(fixture)
        gate.resolve(true)
        wait_until(task, "held exchange finished") { fixture.log[:completions].size == 2 }
        expect(fixture.log[:completions].last.processing_state).to eq(:not_started)
        expect(fixture.log[:invoked]).to eq(["after"])
      ensure
        gate&.resolve(true) unless gate&.resolved?
      end
    end
  end

  it "still ends a body during a graceful close, which then finishes" do
    reactor do |task|
      with_host(task) do |fixture|
        id = open_bounded(task, fixture, echo_path)
        closing = task.async { fixture.host.close(grace: 5) }
        wait_until(task, "both GOAWAYs of the drain") { fixture.client.wire.goaways.size == 2 }
        ping_through(task, fixture.client, "draining")
        fixture.clock.advance(45)
        await_cancel(task, fixture, id)
        expect(task.with_timeout(2) { closing.wait }).to be(true)
      end
    end
  end

  it "does not hold up a graceful close once its request is done" do
    reactor do |task|
      with_host(task) do |fixture|
        id = open_bounded(task, fixture, echo_path)
        closing = task.async { fixture.host.close(grace: 5) }
        wait_until(task, "GOAWAY") { fixture.client.wire.goaways.any? }
        raw_data(fixture.client, id, encoded("done"), end_stream: true)
        expect(task.with_timeout(2) { closing.wait }).to be(true)
        expect(fixture.due(45)).to eq([])
        expect(fixture.log[:invoked]).to eq(["done"])
      end
    end
  end

  it "ends its timer with a forced close" do
    reactor do |task|
      with_host(task) do |fixture|
        open_bounded(task, fixture, echo_path)
        expect(task.with_timeout(2) { fixture.host.close(grace: 0) }).to be(false)
        expect(fixture.due(45)).to eq([])
        expect(fixture.session.instance_variable_get(:@input_deadlines)).to eq({})
      end
    end
  end

  # The listener outlives the request it cancelled on the owned engine, which
  # wakes the reader first. The drain then waits for the timer alone.
  it "lets a listener the deadline runs finish before a graceful close ends" do
    entered = Async::Promise.new
    release = Async::Promise.new
    listened = []
    on_cancel do
      entered.resolve(true)
      listened << release.wait
    end
    reactor do |task|
      with_host(task, request_body_timeout: nil) do |fixture|
        open_bounded(task, fixture, echo_path)
        fixture.clock.advance(45)
        entered.wait
        closing = task.async { fixture.host.close(grace: 5) }
        wait_until(task, "GOAWAY") { fixture.client.wire.goaways.any? }
        ping_through(task, fixture.client, "draining")
        expect(closing).not_to be_finished
        release.resolve(true)
        expect(task.with_timeout(2) { closing.wait }).to be(true)
        expect(listened).to eq([true])
      ensure
        release.resolve(true) unless release.resolved?
      end
    end
  end

  it "cuts off a listener the deadline runs when the close is forced" do
    entered = Async::Promise.new
    unwound = []
    on_cancel do
      entered.resolve(true)
      Async::Promise.new.wait
    ensure
      unwound << true
    end
    reactor do |task|
      with_host(task, request_body_timeout: nil) do |fixture|
        open_bounded(task, fixture, echo_path)
        fixture.clock.advance(45)
        entered.wait
        expect(task.with_timeout(2) { fixture.host.close(grace: 0) }).to be(false)
        expect(unwound).to eq([true])
      end
    end
  end

  [0, 5].each do |grace|
    it "lets a listener that the deadline runs close the host with grace #{grace}" do
      closed = []
      host = nil
      on_cancel { closed << host.close(grace: grace) }
      reactor do |task|
        with_host(task, request_body_timeout: nil) do |fixture|
          host = fixture.host
          open_bounded(task, fixture, echo_path)
          fixture.clock.advance(45)
          wait_until(task, "host closed") { fixture.session.instance_variable_get(:@state) == :closed }
          # An owned caller gets no outcome instead of waiting for itself.
          expect(closed).to eq([nil])
        end
      end
    end
  end

  # Retirement signals the call before it ends any stream, so the listener
  # makes every deadline due in between. The processing of /open has ended, so
  # nothing signals that one.
  it "leaves the streams of a retiring connection to its retirement" do
    listening = nil
    allow(ConnectRPC::Context).to receive(:new).and_wrap_original do |original, **options|
      original.call(**options).tap do |context|
        listening = context.on_cancel { @clock.advance(45) }
      end
    end
    reactor do |task|
      with_host(task, request_body_timeout: nil) do |fixture|
        @clock = fixture.clock
        open_bounded(task, fixture, "/late")
        id = open_request(fixture, "/open")
        wait_until(task, "response started") { fixture.client.wire.headers.key?(id) }
        open_request(fixture, echo_path)
        wait_until(task, "requests bounded and the call listening") { listening && fixture.due(45).size == 3 }
        served(fixture.session).abort(IOError.new("retired"))
        expect(fixture.clock.now).to eq(45)
        # Today's engine closes the body instead of failing it.
        expect(fixture.log[:read].map { |result| result.class.name }).to eq(["IOError"]).or eq(["NilClass"])
        expect(read_error(fixture.log[:requests].last)).not_to eq(error_name)
      end
    end
  end

  it "starts no timer for a request that is complete at dispatch" do
    # Only a reader that yields between the two frames dispatches in between.
    stub_engine_bound(:read_batch, 1000)
    stub_engine_bound(:read_slice, 60)
    reactor do |task|
      with_host(task) do |fixture|
        connection = fixture.client.connection
        head = connection.next_stream_id
        raw_headers(fixture.client, head, request_headers("/read"), end_stream: true)
        wait_until(task, "headers-only request served") { fixture.log[:read] == [nil] }
        id = connection.next_stream_id
        connection.write_frames do |framer|
          frame = Protocol::HTTP2::HeadersFrame.new(id)
          frame.pack(connection.encode_headers(request_headers(echo_path)))
          framer.write_frame(frame)
          data = Protocol::HTTP2::DataFrame.new(id, Protocol::HTTP2::END_STREAM)
          data.pack(encoded("whole"))
          framer.write_frame(data)
        end
        wait_until(task, "unary call served") { fixture.log[:invoked].include?("whole") && fixture.admitted.empty? }
        expect(fixture.clock.delays).not_to include(deadline)
      end
    end
  end

  it "is off by default" do
    reactor do |task|
      with_host(task, request_body_deadline: nil, request_body_timeout: nil) do |fixture|
        id = open_request(fixture, echo_path)
        wait_until(task, "admitted") { fixture.admitted.values == [false] }
        expect(fixture.session.instance_variable_get(:@input_deadlines)).to eq({})
        fixture.clock.advance(100_000)
        expect_open(task, fixture, "after000")
        raw_data(fixture.client, id, encoded("late"), end_stream: true)
        wait_until(task, "call finished") { fixture.log[:completions].any? }
        expect(fixture.outcome.code).to eq("OK")
      end
    end
    options = [ConnectRPC::Async::Host, ConnectRPC::Async::ServerSession].map do |type|
      type.instance_method(:initialize).parameters
    end
    expect(options).to all(include(%i[key request_body_deadline]))
  end

  it "rejects anything but finite positive seconds" do
    reactor do
      [0, -1, Float::INFINITY, "30"].each do |value|
        [{ server: server, type: ConnectRPC::Async::Host },
         { application: ->(_) {}, type: ConnectRPC::Async::ServerSession }].each do |options|
          type = options.delete(:type)
          expect { type.new(request_body_deadline: value, **options) }
            .to raise_error(ArgumentError, "request_body_deadline must be finite positive seconds")
        end
      end
    end
  end
end
