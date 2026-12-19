# frozen_string_literal: true

# One connection floods frames from another process while a second
# connection makes a call. The server reader finds the flood's input always
# buffered, so without a scheduling checkpoint it never lets the reactor run
# anything else until the flood stops.
module ReaderFairness
  # Counts the frames a server connection's reader returns from, and the
  # deepest its request queue gets after one.
  class ReadCounter
    attr_reader :connection, :frames, :peak_requests

    def initialize(connection)
      @connection = connection
      @frames = 0
      @peak_requests = 0
      counter = self
      connection.define_singleton_method(:read_frame) do |*args, &block|
        super(*args, &block).tap { counter.read }
      end
    end

    def read
      @frames += 1
      depth = @connection.requests.size
      @peak_requests = depth if depth > @peak_requests
    end
  end

  # A Host whose session counts each HTTP/2 connection's reads, attached
  # before the connection's reader starts. A small receive buffer bounds the
  # input a starved reader still finds queued once the flood stops.
  class ObservedHost < ConnectRPC::Async::Host
    class Session < ConnectRPC::Async::ServerSession
      def initialize(counters:, **)
        @counters = counters
        super(**)
      end

      private

      def setup_connection(resource, &)
        super.tap do
          resource.socket.setsockopt(Socket::SOL_SOCKET, Socket::SO_RCVBUF, 64 * 1024)
          connection = resource.connection
          @counters << ReadCounter.new(connection) if connection.is_a?(AsyncHelpers::INTERNAL::ServerConnection)
        end
      end
    end

    attr_reader :counters

    def initialize(**)
      @counters = []
      super
    end

    private

    def build_session(**) = Session.new(counters: @counters, **)
  end

  FLOODER = File.expand_path("frame_flood.rb", __dir__)
  # How long the flood may run. Without fairness the reactor, timers included,
  # runs nothing else until the flood stops, so only a separate thread can
  # bound it; the example must outlast it to observe a starved call.
  FLOOD_SECONDS = 3
  PROGRESS_FRAMES = 1_000
  CALL_DEADLINE = 2

  def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)

  # Starts the flood once the sibling connection has completed a call, and
  # yields the sibling's client, the flood's read counter and a proc that
  # reports when the flood was stopped, nil while it runs.
  def with_flood(task, variant)
    host = ObservedHost.new(server: server).start
    origin = "http://127.0.0.1:#{host.port}"
    transport = ConnectRPC::Async::Transport.new(origin: origin)
    typed = client(transport, origin)
    expect(typed.echo(AsyncHelpers::MESSAGE.new(name: "warm")).message.name).to eq("warm")
    expect(host.counters.size).to eq(1)

    pid = Process.spawn({ "RUBYOPT" => nil }, RbConfig.ruby, "--disable-gems", FLOODER, host.port.to_s, variant,
                        in: File::NULL, out: File::NULL)
    stopped = nil
    watchdog = Thread.new do
      # A bound on the external flood process, not a synchronization: the
      # example observes reads, the call and the flood's state instead.
      sleep FLOOD_SECONDS
      stopped = now
      Process.kill(:KILL, pid)
    end
    wait_until(task, "the flood connection", within: FLOOD_SECONDS + 4) { host.counters.size == 2 }
    flood = host.counters.last
    wait_until(task, "flood reads", within: FLOOD_SECONDS + 4) { flood.frames >= PROGRESS_FRAMES }
    yield typed, flood, -> { stopped }
  ensure
    watchdog&.kill&.join
    if pid
      begin
        Process.kill(:KILL, pid)
      rescue Errno::ESRCH
        nil
      end
      Process.wait(pid)
    end
    transport&.close(grace: 0)
    host&.close(grace: 0)
  end

  # The call completes within its deadline while the flood's connection is
  # still open and still being read.
  def expect_served_during_flood(typed, flood, stopped)
    read_before = flood.frames
    started = now
    reply = typed.echo(AsyncHelpers::MESSAGE.new(name: "sibling"), timeout: FLOOD_SECONDS + 4)
    elapsed = now - started
    expect(stopped.call).to be_nil, "the call waited until the flood stopped (#{elapsed.round(3)} s)"
    expect(elapsed).to be < CALL_DEADLINE
    expect(reply.message.name).to eq("sibling")
    expect(flood.frames).to be > read_before
    expect(flood.connection).not_to be_closed
  end
end
