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
      watcher.start(task).wait
      expect(waits).to eq([[:wait_writable, 0.25], [:wait_writable, 0.25]])
      expect(watcher.expired).to eq(1)
      expect(watcher.state).to eq(:signalled)
      expect(watcher.cause).to be_nil
      expect(gone).to eq([:peer_gone])
    end
  end
end
