# frozen_string_literal: true

# A plain Host fallback body closes on its stream's output task, after the
# stream wrote END_STREAM. A close that defers cancellation, as a Rack
# fallback's rack.response_finished callback may, still ends when the
# connection retires: forced retirement, abort and owner shutdown interrupt it
# within close(grace:), and the stream's host admission slot is released once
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
  # delivered inside the deferral, :released once `release` resolved.
  def deferring_body(events, closing, release)
    body = Protocol::HTTP::Body::Buffered.wrap(["page"])
    body.define_singleton_method(:close) do |error = nil|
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
end
