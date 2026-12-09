# frozen_string_literal: true

# A TLS read that must first write (renegotiation or a key update) returns
# :wait_writable. A real peer cannot force one through Ruby's OpenSSL, so a
# stub stream drives the watcher through it.
RSpec.describe "Falcon HTTP/1.1 watcher waits" do
  # A socket whose reads yield `results` in order and whose writable waits
  # answer `ready` in order, recording every wait.
  def stub_socket(results, ready, waits)
    socket = Object.new
    socket.define_singleton_method(:timeout) { 0.25 }
    socket.define_singleton_method(:to_io) { self }
    socket.define_singleton_method(:read_nonblock) { |*| results.shift }
    socket.define_singleton_method(:wait_writable) do |timeout|
      waits << [:wait_writable, timeout]
      ready.shift
    end
    socket.define_singleton_method(:wait_readable) do |timeout|
      waits << [:wait_readable, timeout]
      true
    end
    socket
  end

  it "waits for writability with the socket's timeout when a read must write first, then signals EOF" do
    reactor do |task|
      waits = []
      socket = stub_socket([:wait_writable, :wait_writable, nil], [nil, true], waits)
      stream = Struct.new(:io).new(socket)
      gone = []
      resource = Object.new
      resource.define_singleton_method(:raw_failed?) { false }
      resource.define_singleton_method(:peer_gone) { gone << :peer_gone }
      watcher = ConnectRPC::Falcon.const_get(:HTTP1Watcher).new(resource, stream)
      # The stub's waits never suspend, so the watcher ends before start returns.
      watcher.start(ConnectRPC::Falcon.const_get(:HTTP1WatchLoop).new(task))
      expect(waits).to eq([[:wait_writable, 0.25], [:wait_writable, 0.25]])
      expect(watcher.expired).to eq(1)
      expect(watcher.state).to eq(:signalled)
      expect(watcher.cause).to be_nil
      expect(gone).to eq([:peer_gone])
    end
  end

  # Starting a new loop runs it to its first wait and only then resumes the
  # caller, so a timeout or cancel can raise into the caller in between. The
  # loop must already own its task, or completion and retirement cannot reach
  # a watcher that is waiting.
  it "keeps a new loop's task when the caller is interrupted before the loop's first wait returns to it" do
    reactor do |task|
      left, right = Socket.pair(:UNIX, :STREAM, 0)
      resource = Object.new
      resource.define_singleton_method(:raw_failed?) { false }
      resource.define_singleton_method(:peer_gone) { nil }
      watch_loop = ConnectRPC::Falcon.const_get(:HTTP1WatchLoop).new(task)
      watcher = ConnectRPC::Falcon.const_get(:HTTP1Watcher).new(resource, IO::Stream(left))
      # Resumed from the ready queue, the caller waits out the rest of this
      # loop iteration, where the timer fires.
      task.yield
      expect { task.with_timeout(0) { watcher.start(watch_loop) } }.to raise_error(Async::TimeoutError)
      expect(watcher.state).to eq(:waiting)
      expect { watcher.complete }.not_to raise_error
      expect(watcher.state).to eq(:stopped_complete)
      wait_until(task, "loop parked") { watch_loop.idle? }
      watch_loop.task.stop
      expect(watch_loop.task).to be_finished
    ensure
      [left, right].each { |socket| AsyncHelpers::INTERNAL.raw_close(socket) if socket }
    end
  end

  # A watch can run in a fiber the ready queue resumed, as the connection
  # task is after a stopped watcher's raise. Work queued then runs only after
  # the next poll, so the parked loop must register its wait before start
  # returns, as a new task did, or that poll misses a departure.
  it "registers a parked loop's wait before the watching fiber's next yield returns" do
    reactor do |task|
      left, right = Socket.pair(:UNIX, :STREAM, 0)
      gone = []
      resource = Object.new
      resource.define_singleton_method(:raw_failed?) { false }
      resource.define_singleton_method(:peer_gone) { gone << :peer_gone }
      watcher_class = ConnectRPC::Falcon.const_get(:HTTP1Watcher)
      watch_loop = ConnectRPC::Falcon.const_get(:HTTP1WatchLoop).new(task)
      first = watcher_class.new(resource, IO::Stream(left))
      first.start(watch_loop)
      first.complete
      wait_until(task, "loop parked") { watch_loop.idle? }
      second = watcher_class.new(resource, IO::Stream(left))
      observed = task.async do |child|
        child.yield
        second.start(watch_loop)
        right.close
        child.yield
        second.state
      end.wait
      expect(observed).to eq(:signalled)
      expect(gone).to eq([:peer_gone])
    ensure
      [left, right].each { |socket| AsyncHelpers::INTERNAL.raw_close(socket) if socket }
    end
  end

  # A task per watcher inherited the fiber storage of the request that
  # started it and had no fiber-locals, and its listeners ran there. The
  # loop's task is reused across requests, so it must take each watcher's
  # storage and drop what an earlier listener left behind.
  it "signals with the starting request's fiber storage and none of an earlier listener's fiber-locals" do
    reactor do |task|
      sockets = Array.new(2) { Socket.pair(:UNIX, :STREAM, 0) }
      seen = []
      resource = Object.new
      resource.define_singleton_method(:raw_failed?) { false }
      resource.define_singleton_method(:peer_gone) do
        seen << [Fiber[:request], Fiber[:first_only], Thread.current[:listener]]
        Thread.current[:listener] = Fiber[:request]
      end
      watcher_class = ConnectRPC::Falcon.const_get(:HTTP1Watcher)
      watch_loop = ConnectRPC::Falcon.const_get(:HTTP1WatchLoop).new(task)
      watchers = sockets.map { |(left, _)| watcher_class.new(resource, IO::Stream(left)) }
      [[:first, true], [:second, nil]].each_with_index do |(request, first_only), index|
        wait_until(task, "loop parked") { watch_loop.idle? }
        task.async do
          Fiber[:request] = request
          Fiber[:first_only] = first_only
          watchers[index].start(watch_loop)
        end.wait
        sockets[index].last.close
        wait_until(task, "watcher #{index} signalled") { watchers[index].state != :waiting }
      end
      expect(watchers.map(&:state)).to eq(%i[signalled signalled])
      expect(seen).to eq([[:first, true, nil], [:second, nil, nil]])
    ensure
      sockets&.flatten&.each { |socket| AsyncHelpers::INTERNAL.raw_close(socket) }
    end
  end

  # Input retirement's abort_read closes the raw socket after a failed
  # response write, which can land while the watcher still waits on it.
  it "stops as stopped_local, without failing or signalling, when its socket is closed under the wait" do
    unless Gem::Version.new(RUBY_VERSION) >= Gem::Version.new("4.0")
      skip "IO#close interrupts a fiber's wait on that IO only from Ruby 4.0"
    end

    reactor do |task|
      left, right = Socket.pair(:UNIX, :STREAM, 0)
      gone = []
      resource = Object.new
      resource.define_singleton_method(:raw_failed?) { false }
      resource.define_singleton_method(:peer_gone) { gone << :peer_gone }
      watcher = ConnectRPC::Falcon.const_get(:HTTP1Watcher).new(resource, IO::Stream(left))
      watch_loop = ConnectRPC::Falcon.const_get(:HTTP1WatchLoop).new(task)
      # A new loop runs the watcher until its first wait, so start returns with it waiting.
      watcher.start(watch_loop)
      expect(watcher.state).to eq(:waiting)
      left.close
      wait_until(task, "watcher stopped; state #{watcher.state}") { watcher.state != :waiting }
      expect(watch_loop.task).not_to be_failed
      expect(watcher.state).to eq(:stopped_local)
      expect(gone).to eq([])
    ensure
      [left, right].each { |socket| AsyncHelpers::INTERNAL.raw_close(socket) if socket }
    end
  end
end
