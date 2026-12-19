# frozen_string_literal: true

# One connection floods frames from another process while a second
# connection makes a call. The server reader finds the flood's input always
# ready, so without a scheduling checkpoint it never lets the reactor run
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
  # How long the flood may run once the server has read from it. Without
  # fairness the reactor, timers included, runs nothing else until the flood
  # stops, so only a separate thread can bound it; the example must outlast
  # it to observe a starved call.
  FLOOD_SECONDS = 3
  # Frames read from the flood before the call starts. A large header block
  # takes milliseconds to apply, so that flood needs only a few.
  PROGRESS_FRAMES = { "priority" => 1_000, "rapid_reset" => 1_000, "large_headers" => 3, "split_frames" => 3 }.freeze
  CALL_DEADLINE = 2

  def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)

  # A flood process against a host, stopped FLOOD_SECONDS after the server
  # first reads from it. `stopped_at` stays nil while it runs.
  class Flood
    attr_reader :stopped_at

    def initialize(host, variant, tls:)
      @pid = Process.spawn({ "RUBYOPT" => nil }, RbConfig.ruby, "--disable-gems", FLOODER, host.port.to_s, variant,
                           *("tls" if tls), in: File::NULL, out: File::NULL)
      # A bound on the external process, not a synchronization: examples
      # observe reads, the call and the flood's state instead. The reactor
      # may be starved, so this thread watches for the first read itself,
      # which keeps process startup out of the flood's time.
      @watchdog = Thread.new do
        started = now
        sleep 0.01 until (host.counters[1]&.frames || 0).positive? || now - started > FLOOD_SECONDS
        sleep FLOOD_SECONDS
        @stopped_at = now
        kill
      end
    end

    def stop
      @watchdog.kill.join
      kill
      Process.wait(@pid)
    end

    private

    def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)

    def kill
      Process.kill(:KILL, @pid)
    rescue Errno::ESRCH
      nil
    end
  end

  # Starts the flood once the sibling connection has completed a call, and
  # yields the sibling's client, the flood's read counter and a proc that
  # reports when the flood was stopped, nil while it runs. With `tls`, both
  # connections use TLS.
  def with_flood(task, variant, tls: false, &)
    return with_ca { |ca_file| flood_host(task, variant, ca_file, &) } if tls

    flood_host(task, variant, nil, &)
  end

  def flood_host(task, variant, ca_file)
    host = ObservedHost.new(server: server, tls: ca_file && host_tls).start
    origin = ca_file ? "https://localhost:#{host.port}" : "http://127.0.0.1:#{host.port}"
    transport = ConnectRPC::Async::Transport.new(origin: origin, ca_file: ca_file)
    typed = client(transport, origin)
    expect(typed.echo(AsyncHelpers::MESSAGE.new(name: "warm")).message.name).to eq("warm")
    expect(host.counters.size).to eq(1)

    flood = Flood.new(host, variant, tls: !ca_file.nil?)
    within = (2 * FLOOD_SECONDS) + 2
    wait_until(task, "the flood connection", within: within) { host.counters.size == 2 }
    counter = host.counters.last
    wait_until(task, "flood reads", within: within) { counter.frames >= PROGRESS_FRAMES.fetch(variant) }
    yield typed, counter, -> { flood.stopped_at }
  ensure
    flood&.stop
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
