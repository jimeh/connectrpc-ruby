# frozen_string_literal: true

require_relative "support/keepalive_client"

# A plain Host fallback body closes on its stream's output task, after the
# stream wrote END_STREAM, or once a failure ended its read or write. A HEAD
# response's body closes on the dispatch worker before its HEADERS. A close
# that defers cancellation, as a Rack fallback's rack.response_finished
# callback may, still ends when the connection retires: forced retirement,
# abort and owner shutdown interrupt it within close(grace:), whether it was
# running when retirement started or started because retirement ended the
# body's read or write, and the stream's host admission slot is released once
# it has.
RSpec.describe "HTTP/2 fallback body close under retirement" do
  def h2c(host)
    raw = IO::Endpoint.tcp("127.0.0.1", host.port).connect
    [raw, Async::HTTP::Protocol::HTTP2.client(raw)]
  end

  def page(path = "/page")
    Protocol::HTTP::Request["GET", path, {}, nil, scheme: "http", authority: "127.0.0.1"]
  end

  # The status and body of a GET on `connection`, or nil when it was refused.
  def admitted(connection, path)
    response = connection.call(page(path))
    [response.status, response.read]
  rescue Protocol::HTTP::RefusedError
    nil
  end

  # A body whose close defers cancellation around a wait that only `release`
  # ends. Each close records how it ended: :interrupted for a cancellation
  # delivered inside the deferral, :released once `release` resolved, and
  # adds its error to `errors`.
  def deferring_body(events, closing, release, body = Protocol::HTTP::Body::Buffered.wrap(["page"]), errors: [])
    body.define_singleton_method(:close) do |error = nil|
      errors << error
      Async::Task.current.defer_cancel do
        closing.enqueue(true)
        release.wait
        events << :released
      rescue Async::Cancel
        events << :interrupted
        raise
      end
      super(error)
    end
    body
  end

  def fallback(events, closing, release, resources)
    lambda do |request|
      next Protocol::HTTP::Response[200, {}, ["next"]] if request.path == "/next"

      resources << request.stream.connection.resource
      Protocol::HTTP::Response[200, {}, deferring_body(events, closing, release)]
    end
  end

  # The host's session owner is a task of its own, which waits until it is
  # cancelled.
  def with_host(fallback, **)
    started = Async::Promise.new
    owner = Async::Task.current.async(finished: false) do
      started.resolve(ConnectRPC::Async::Host.new(server: server, fallback: fallback, **).start)
      Async::Promise.new.wait
    end
    host = started.wait
    clients = []
    yield host, lambda {
      clients << h2c(host)
      clients.last.last
    }, owner
  ensure
    clients&.each do |raw, connection|
      connection.close
      AsyncHelpers::INTERNAL.raw_close(raw)
    end
    host&.close(grace: 0) unless owner&.finished?
    AsyncHelpers::INTERNAL.cancel(owner) if owner
  end

  # Starts a call whose response the client reads to the end, and returns
  # once its body's close has started deferring cancellation.
  def held_close(connect, closing)
    expect(connect.call.call(page).read).to eq("page")
    closing.dequeue
  end

  it "interrupts a deferring fallback body close within close(grace:)" do
    reactor do |task|
      events = []
      closing = Async::Queue.new
      release = Async::Promise.new
      with_host(fallback(events, closing, release, [])) do |host, connect|
        held_close(connect, closing)
        closer = task.async { host.close(grace: 0.05) }
        wait_until(task, "close(grace:) to return") { closer.finished? }
        expect(events).to eq([:interrupted])
        expect(closer.wait).to be(false)
      ensure
        release.resolve(true) unless release.resolved?
      end
    end
  end

  it "interrupts a deferring fallback body close when the session owner is cancelled" do
    reactor do |task|
      events = []
      closing = Async::Queue.new
      release = Async::Promise.new
      with_host(fallback(events, closing, release, [])) do |_, connect, owner|
        held_close(connect, closing)
        owner.cancel
        wait_until(task, "the owner's retirement to interrupt the close") { events.any? }
        expect(events).to eq([:interrupted])
        task.with_timeout(2) { AsyncHelpers::INTERNAL.join_complete(owner) }
        expect(owner).to be_finished
      ensure
        release.resolve(true) unless release.resolved?
      end
    end
  end

  # One connection retires while the host keeps serving. A second connection
  # proves the host-wide limit.
  it "releases the admission slot of a deferring fallback body close once its connection retires" do
    reactor do |task|
      events = []
      closing = Async::Queue.new
      release = Async::Promise.new
      resources = []
      with_host(fallback(events, closing, release, resources), max_requests: 1) do |_, connect|
        held_close(connect, closing)
        second = connect.call
        expect { second.call(page("/next")) }.to raise_error(Protocol::HTTP::RefusedError)
        retiring = task.async { resources.first.abort }
        wait_until(task, "the connection's retirement to interrupt the close") { events.any? }
        expect(events).to eq([:interrupted])
        task.with_timeout(2) { retiring.wait }
        wait_until(task, "a new call to be admitted") { admitted(second, "/next") }
        expect(admitted(second, "/next")).to eq([200, "next"])
        expect(release).not_to be_resolved
      ensure
        release.resolve(true) unless release.resolved?
      end
    end
  end

  # A close that rescues the forced cancellation inside its deferral finishes
  # its cleanup there. Retirement waits for it and delivers nothing more, and
  # the stream's dispatch, with its admission slot, finishes only after it.
  it "waits for a deferring fallback body close's cleanup after its forced cancellation" do
    reactor do |task|
      events = []
      cleaning = Async::Queue.new
      release = Async::Promise.new
      resources = []
      body = Protocol::HTTP::Body::Buffered.wrap(["page"])
      body.define_singleton_method(:close) do |error = nil|
        Async::Task.current.defer_cancel do
          Async::Promise.new.wait
        rescue Async::Cancel
          events << :rescued
          cleaning.enqueue(true)
          begin
            release.wait
          rescue Async::Cancel
            events << :cleanup_interrupted
            raise
          end
          events << :cleaned_up
        end
        super(error)
      end
      fallback = lambda do |request|
        next Protocol::HTTP::Response[200, {}, ["next"]] if request.path == "/next"

        resources << request.stream.connection.resource
        request.stream.singleton_class.prepend(Module.new do
          define_method(:dispatched!) { super().tap { events << :dispatched } }
        end)
        Protocol::HTTP::Response[200, {}, body]
      end
      with_host(fallback, max_requests: 1) do |_, connect|
        expect(connect.call.call(page).read).to eq("page")
        retiring = task.async { resources.first.abort }
        cleaning.dequeue
        expect(admitted(connect.call, "/next")).to be_nil
        release.resolve(true)
        task.with_timeout(2) { retiring.wait }
        expect(events).to eq(%i[rescued cleaned_up dispatched])
      ensure
        release.resolve(true) unless release.resolved?
      end
    end
  end

  # The output gets a cancellation it has already deferred, as from another
  # caller, while its body's close defers it. Retirement's one stop then
  # forces that cancellation, and the close's cleanup after it is not
  # interrupted again.
  it "forces a body close that already deferred a cancellation only once" do
    reactor do |task|
      events = []
      cleaning = Async::Queue.new
      closers = Async::Queue.new
      release = Async::Promise.new
      resources = []
      body = Protocol::HTTP::Body::Buffered.wrap(["page"])
      body.define_singleton_method(:close) do |error = nil|
        Async::Task.current.defer_cancel do
          closers.enqueue(Async::Task.current)
          Async::Promise.new.wait
        rescue Async::Cancel
          events << :rescued
          cleaning.enqueue(true)
          begin
            release.wait
          rescue Async::Cancel
            events << :cleanup_interrupted
            raise
          end
          events << :cleaned_up
        end
        super(error)
      end
      fallback = lambda do |request|
        resources << request.stream.connection.resource
        Protocol::HTTP::Response[200, {}, body]
      end
      with_host(fallback) do |_, connect|
        expect(connect.call.call(page).read).to eq("page")
        output = closers.dequeue
        output.cancel
        expect(output.cancel_deferred?).to be(true)
        retiring = task.async { resources.first.abort }
        cleaning.dequeue
        release.resolve(true)
        task.with_timeout(2) { retiring.wait }
        expect(events).to eq(%i[rescued cleaned_up])
      ensure
        release.resolve(true) unless release.resolved?
      end
    end
  end

  describe "when retirement ends the body's read or write" do
    include KeepaliveClient

    # The first read returns a chunk; the next one waits until it is
    # cancelled.
    def stalled_body
      body = Protocol::HTTP::Body::Buffered.wrap(["page"])
      reads = 0
      body.define_singleton_method(:read) do
        (reads += 1) == 1 ? super() : Async::Promise.new.wait
      end
      body
    end

    it "interrupts a deferring close that starts once retirement ends a body read" do
      reactor do |task|
        events = []
        closing = Async::Queue.new
        release = Async::Promise.new
        errors = []
        fallback = lambda do |_|
          Protocol::HTTP::Response[200, {}, deferring_body(events, closing, release, stalled_body, errors: errors)]
        end
        with_host(fallback) do |host, connect|
          response = connect.call.call(page)
          expect(response.body.read).to eq("page")
          closer = task.async { host.close(grace: 0.05) }
          closing.dequeue
          wait_until(task, "close(grace:) to return") { closer.finished? }
          expect(events).to eq([:interrupted])
          expect(errors.map(&:class)).to eq([Async::Cancel])
          expect(closer.wait).to be(false)
        ensure
          release.resolve(true) unless release.resolved?
        end
      end
    end

    it "interrupts a deferring close that starts once retirement ends a wait for flow-control credit" do
      reactor do |task|
        events = []
        closing = Async::Queue.new
        release = Async::Promise.new
        credit_waits = Async::Queue.new
        output_class = Class.new(AsyncHelpers::INTERNAL::ResponseOutput) do
          define_method(:await_credit) do |stream|
            credit_waits.enqueue(true)
            super(stream)
          end
        end
        fallback = lambda do |request|
          request.stream.singleton_class.prepend(Module.new { define_method(:output_class) { output_class } })
          Protocol::HTTP::Response[200, {}, deferring_body(events, closing, release)]
        end
        with_host(fallback, idle_timeout: nil) do |host|
          client = keepalive_client(task, host.port, settings: { KeepaliveClient::INITIAL_WINDOW_SIZE => 0 })
          stream = client.connection.next_stream_id
          raw_headers(client, stream, [[":method", "GET"], [":scheme", "http"], [":authority", "127.0.0.1"],
                                       [":path", "/page"]], end_stream: true)
          credit_waits.dequeue
          closer = task.async { host.close(grace: 0.05) }
          closing.dequeue
          wait_until(task, "close(grace:) to return") { closer.finished? }
          expect(events).to eq([:interrupted])
          expect(closer.wait).to be(false)
        ensure
          release.resolve(true) unless release.resolved?
          close_keepalive_client(client) if client
        end
      end
    end
  end

  # Upstream closes a HEAD response's body on the dispatch worker, inside the
  # frame guard, before it writes the HEADERS. Retirement forces that close
  # once, and the worker does not close the body again.
  it "interrupts a deferring HEAD response body close once" do
    reactor do |task|
      events = []
      closing = Async::Queue.new
      release = Async::Promise.new
      with_host(fallback(events, closing, release, [])) do |host, connect|
        connection = connect.call
        head = task.async do
          connection.call(Protocol::HTTP::Request["HEAD", "/page", {}, nil, scheme: "http", authority: "127.0.0.1"])
        rescue StandardError => e
          e
        end
        closing.dequeue
        closer = task.async { host.close(grace: 0.05) }
        wait_until(task, "close(grace:) to return") { closer.finished? }
        expect(events).to eq([:interrupted])
        expect(closing).to be_empty
        expect(closer.wait).to be(false)
      ensure
        release.resolve(true) unless release.resolved?
        head&.stop
      end
    end
  end
end
