# frozen_string_literal: true

# ReadAhead is the HTTP/1.1 disconnect watcher's only read: what it reads
# must reach the parser, in order, and its waits must never raise a socket
# timeout.
RSpec.describe "connectrpc-async HTTP/1.1 read-ahead" do
  let(:read_ahead) { AsyncHelpers::INTERNAL.const_get(:ReadAhead) }

  def with_pair
    left, right = Socket.pair(:UNIX, :STREAM, 0)
    yield IO::Stream(left), right, left
  ensure
    [left, right].each { |socket| AsyncHelpers::INTERNAL.raw_close(socket) }
  end

  it "appends bytes after any the parser has buffered, so parser reads return them in order" do
    reactor do
      with_pair do |stream, peer|
        peer.write("GET / HTTP/1.1\r\n")
        expect(stream.read_partial(4)).to eq("GET ")
        peer.write("Host: a\r\n")
        expect(read_ahead.read(stream)).to eq(:data)
        expect(stream.gets("\r\n")).to eq("/ HTTP/1.1\r\n")
        expect(stream.gets("\r\n")).to eq("Host: a\r\n")
      end
    end
  end

  it "returns :wait_readable on an idle socket and nil at EOF, buffering nothing" do
    reactor do
      with_pair do |stream, peer|
        expect(read_ahead.read(stream)).to eq(:wait_readable)
        peer.close
        expect(read_ahead.read(stream)).to be_nil
        expect(stream.instance_variable_get(:@read_buffer)).to be_empty
      end
    end
  end

  it "reports an expired socket timeout as nil instead of raising, and a truthy value once ready" do
    reactor do
      with_pair do |stream, peer, socket|
        socket.timeout = 0.01
        expect(read_ahead.wait(stream, :wait_readable)).to be_nil
        peer.write("x")
        expect(read_ahead.wait(stream, :wait_readable)).to be_truthy
        expect(read_ahead.wait(stream, :wait_writable)).to be_truthy
      end
    end
  end
end
