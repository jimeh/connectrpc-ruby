# frozen_string_literal: true

# Core's Connect streaming session decides how long a client waits for HTTP EOF
# after the terminal envelope; the transport applies the call's deadline to
# each wait (#102).
RSpec.describe "Connect terminal tail over a withheld HTTP/1.1 EOF" do
  let(:release) { Queue.new }
  let(:tail) { Queue.new }

  # Answers a server stream with its terminal chunk, then ends the body once
  # released.
  def tail_server
    release = self.release
    server = TinyHTTP.new do |_request, socket|
      body = "#{[2, 2].pack('CN')}{}"
      socket.write("HTTP/1.1 200 OK\r\ncontent-type: application/connect+proto\r\ntransfer-encoding: chunked\r\n\r\n" \
                   "#{body.bytesize.to_s(16)}\r\n#{body}\r\n")
      socket.write("0\r\n\r\n") if release.pop(timeout: 10) == :eof
    end
    (@servers ||= []) << server
    server
  end

  after do
    release << nil
    @servers&.each(&:close)
  end

  # Each completion check after the terminal reads the next session time; the
  # last one repeats. Signals once the client enters its HTTP tail.
  def control_tail(clock = [0.0])
    session = ConnectRPC.const_get(:Streaming)::Session
    allow_any_instance_of(session).to receive(:now) { clock.size > 1 ? clock.shift : clock.first }
    tail = self.tail
    allow_any_instance_of(session).to receive(:verify_tail).and_wrap_original do |original, expires|
      tail << true
      original.call(expires)
    end
  end

  def watch(server, options)
    core = ConnectRPC::Client.new(base_url: server.origin, transport: hyper(http2: false),
                                  binding: ConnectRPC::Bindings::GoogleProtobuf.new)
    Thread.new do
      core.server_stream(HyperHelpers::RAW_SERVER_STREAM, MSG.new, **options) { |reader| reader.each { nil } }
    rescue ConnectRPC::Error => e
      e
    end
  end

  it "accepts EOF held past one second within the RPC deadline" do
    control_tail
    call = watch(tail_server, { timeout: 60 })
    expect(tail.pop(timeout: 10)).to be(true)
    # Elapsed real time is the behavior under test: EOF later than the former
    # one-second tail bound, after the client entered its tail.
    sleep 1.2
    release << :eof
    expect(call.join(10)).to equal(call)
    expect(call.value).to be_nil
  end

  it "applies core's absolute tail bound to a withheld EOF with a nil RPC deadline" do
    # The tail's real allowance is the 0.2 s left of its 30 s bound.
    control_tail([0.0, 29.8])
    call = watch(tail_server, { timeout: nil })
    expect(tail.pop(timeout: 10)).to be(true)
    expect(call.join(10)).to equal(call)
    error = call.value
    expect(error).to be_a(ConnectRPC::Error)
    expect([error.code, error.message]).to eq(["unavailable", "HTTP transport failed: timed out"])
  end
end
