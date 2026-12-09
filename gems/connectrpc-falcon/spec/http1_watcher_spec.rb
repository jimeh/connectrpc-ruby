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
