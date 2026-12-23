# frozen_string_literal: true

require_relative "support/request_body_helpers"

# `request_body_timeout` on HTTP/1.1, where it bounds each wait of a handler's
# read for request body bytes. These run on real time: the timeout cuts off a
# real socket wait. A stalled upload sends its head and one byte, and stops.
RSpec.describe "Falcon request body timeout" do
  include RequestBodyHelpers

  let(:timeout) { 0.2 }
  let(:no_progress) { "HTTP/1.1 request body made no progress within request_body_timeout" }
  let(:stream) { methods.first }

  # An option that must not be the one that ends a request.
  def ample = 8

  def stalled(framing) = unary_head(framing) + upload("\0", framing)
  def stalled_upload = "POST /upload HTTP/1.1\r\nHost: localhost\r\nContent-Length: 10\r\n\r\na"

  def expect_after(seconds)
    started = AsyncHelpers::INTERNAL.now
    yield.tap { expect(AsyncHelpers::INTERNAL.now - started).to be_between(seconds - 0.05, 3) }
  end

  # Records the limit that each wait for request body bytes asks for, just
  # before it blocks, so a recorded wait has begun once another task sees it.
  def observe_waits
    waits = []
    resource_type = ConnectRPC::Falcon.const_get(:HTTP1Resource)
    allow(resource_type).to receive(:new).and_wrap_original do |constructor, *args, **options|
      constructor.call(*args, **options).tap do |resource|
        allow(resource).to receive(:input_timeout).and_wrap_original do |limit|
          limit.call.tap { |seconds| waits << seconds }
        end
      end
    end
    waits
  end

  # Writes `bytes` one at a time, each well within the one second that these
  # uploads are allowed to pause for.
  def trickle(task, peer, bytes)
    bytes.each_char do |byte|
      peer.write(byte)
      task.sleep(0.02)
    end
  end

  [false, true].product(%i[fixed chunked]).each do |secure, framing|
    it "answers a stalled unary call with canceled and frees its slot on #{secure ? 'TLS' : 'TCP'}/#{framing}" do
      reactor do |task|
        completions = []
        reported = []
        core = server(instrumentation: instrumentation(completions), on_error: ->(error) { reported << error })
        with_host(core, secure, max_requests: 1, request_body_timeout: timeout) do |host, peer, origin|
          status, headers, body = expect_after(timeout) do
            peer.write(stalled(framing))
            task.with_timeout(3) { unary_response(peer) }
          end
          expect([status, headers["connection"]]).to eq([499, ["close"]])
          expect(body).to include('"code":"canceled"')
          wait_until(task, "admission released") { admitted(host).empty? }
          outcome = completions.first.outcome
          expect([outcome.code, outcome.error.class.name, outcome.error.message])
            .to eq(["canceled", error_name, no_progress])
          expect(reported).to eq([])
          other = ConnectH1Wire.new(origin, context: secure ? tls_context : nil)
          expect(whole_call(other)).to eq([200, encoded("whole")])
        ensure
          other&.close
        end
      end
    end
  end

  # Sends an envelope's prefix and none of its message, and returns the body
  # of the answer.
  def stall_message(task, rpc, media, extra: "", **)
    protocol = %i[connect grpc_web]
    core = rpc == echo ? server(protocol: protocol) : target({ rpc.path => ->(*) {} }, protocol: protocol)
    with_host(core, false, **) do |_host, peer|
      expect_after(timeout) do
        peer.write(request_head(rpc, :chunked, media: media, extra: extra) + upload([0, 1000].pack("CN"), :chunked))
        status, headers = task.with_timeout(3) { peer.head }
        expect([status, headers["connection"]]).to eq([200, ["close"]])
        peer.body
      end
    end
  end

  web = ["application/grpc-web+proto", "Grpc-Timeout: 200m\r\n", "grpc-status: 1\r\n", "grpc-status: 4\r\n"]
  connect = ["application/connect+proto", "Connect-Timeout-Ms: 200\r\n",
             '"code":"canceled"', '"code":"deadline_exceeded"']
  { "a gRPC-Web unary call" => [:echo, *web], "a gRPC-Web server stream" => [:stream, *web],
    "a Connect server stream" => [:stream, *connect] }.each do |name, (shape, media, deadline, canceled, exceeded)|
    it "answers #{name} with canceled" do
      reactor do |task|
        expect(stall_message(task, send(shape), media, request_body_timeout: timeout)).to include(canceled)
      end
    end

    it "leaves #{name} to its own earlier deadline" do
      reactor do |task|
        answer = stall_message(task, send(shape), media, extra: deadline,
                                                         request_body_timeout: ample, request_body_deadline: ample)
        expect(answer).to include(exceeded)
      end
    end
  end

  { request_body_timeout: "made no progress within", request_body_deadline: "did not end within" }
    .each do |option, reason|
    it "ends a stalled body at #{option} when that comes first" do
      reactor do |task|
        completions = []
        limits = { request_body_timeout: ample, request_body_deadline: ample, option => timeout }
        with_host(server(instrumentation: instrumentation(completions)), false, **limits) do |_host, peer|
          expect_after(timeout) do
            peer.write(stalled(:chunked))
            expect(task.with_timeout(3) { peer.head }.first).to eq(499)
          end
          wait_until(task, "completion") { completions.any? }
          expect(completions.first.outcome.error.message).to eq("HTTP/1.1 request body #{reason} #{option}")
        end
      end
    end
  end

  { "its Async task" => lambda(&:call), "an application thread" => ->(read) { Thread.new(&read).value } }
    .each do |place, run|
    it "raises from a Rack fallback's read in #{place}, whose response and token stay its own" do
      reactor do |task|
        seen = []
        registry = Async::Utilization::Registry.new
        rack = lambda do |env|
          read = lambda do
            env.fetch("rack.input").read
          rescue IOError => e
            [e.class.name, e.message]
          end
          seen << run.call(read) << env.fetch("connectrpc.cancellation").cancelled?
          [408, { "content-length" => "4" }, ["late"]]
        end
        with_host(server, false, rack_app: rack, utilization_registry: registry,
                                 request_body_timeout: timeout) do |_host, peer|
          status, headers, body = expect_after(timeout) do
            peer.write(stalled_upload)
            task.with_timeout(3) { unary_response(peer) }
          end
          expect([status, headers["connection"], body]).to eq([408, ["close"], "late"])
          expect(seen).to eq([[error_name, no_progress], false])
          wait_until(task, "connection ended") { registry.metric(:connections_active).value.zero? }
        end
      end
    end
  end

  # One read of a chunked body covers a chunk's size line, or the end of a
  # chunk, the last chunk and every trailer, so only progress may count.
  it "serves uploads that keep arriving for longer than the timeout, their framing included" do
    reactor do |task|
      message = encoded("a" * 100)
      size = message.bytesize.to_s(16)
      ending = "\r\n0\r\n\r\n"
      # What is sent at once, then a byte at a time, then at once again.
      uploads = {
        "a declared length" => [unary_head(:fixed, length: message.bytesize), message, ""],
        "one chunk's data" => [unary_head(:chunked) + "#{size}\r\n", message, ending],
        "a size line" => [unary_head(:chunked), "#{size.rjust(100, '0')}\r\n", message + ending],
        "a chunk's end and trailers" => [unary_head(:chunked) + "#{size}\r\n#{message}",
                                         "\r\n0\r\nx-tail: #{'a' * 100}\r\n\r\n", ""]
      }
      with_host(server, false, request_body_timeout: 1) do |_host, _peer, origin|
        answers = uploads.transform_values do |first, slow, last|
          task.async do
            peer = ConnectH1Wire.new(origin)
            started = AsyncHelpers::INTERNAL.now
            peer.write(first)
            trickle(task, peer, slow)
            took = AsyncHelpers::INTERNAL.now - started
            peer.write(last)
            [took > 1.5, *unary_response(peer).values_at(0, 2)]
          ensure
            peer&.close
          end
        end
        expect(answers.transform_values(&:wait)).to eq(uploads.transform_values { [true, 200, message] })
      end
    end
  end

  # Yields a TLS client whose bytes reach `origin` through a relay, one at a
  # time once the given callable has been called.
  def with_slow_relay(task, origin)
    listener = TCPServer.new("127.0.0.1", 0)
    slow = false
    relay = task.async do |parent|
      near = listener.accept
      far = TCPSocket.new("127.0.0.1", URI(origin).port)
      parent.async do
        loop { near.write(far.readpartial(16_384)) }
      rescue IOError, SystemCallError
        nil
      end
      loop do
        bytes = near.readpartial(16_384)
        slow ? trickle(parent, far, bytes) : far.write(bytes)
      end
    rescue IOError, SystemCallError
      nil
    ensure
      [near, far].compact.each { |socket| AsyncHelpers::INTERNAL.raw_close(socket) }
    end
    peer = ConnectH1Wire.new("https://localhost:#{listener.local_address.ip_port}", context: tls_context)
    yield peer, -> { slow = true }
  ensure
    peer&.close
    AsyncHelpers::INTERNAL.cancel(relay)
    AsyncHelpers::INTERNAL.join(relay)
    listener&.close
  end

  it "counts the bytes of an unfinished TLS record as progress" do
    reactor do |task|
      waits = observe_waits
      message = encoded("a" * 100)
      with_host(server, true, request_body_timeout: 1) do |_host, _peer, origin|
        with_slow_relay(task, origin) do |peer, slow_down|
          peer.write(unary_head(:fixed, length: message.bytesize))
          wait_until(task, "the read waits") { waits == [1] }
          slow_down.call
          started = AsyncHelpers::INTERNAL.now
          peer.write(message)
          status, _, body = unary_response(peer)
          expect([status, body]).to eq([200, message])
          expect(AsyncHelpers::INTERNAL.now - started).to be > 1.5
        end
      end
    end
  end

  it "never bounds a client stream's input" do
    reactor do |task|
      waits = observe_waits
      _, collect, = methods
      core = target({ collect.path => ->(reader, _context) { reader.receive } })
      with_host(core, false, request_body_timeout: timeout) do |_host, peer|
        peer.write(request_head(collect, :chunked))
        wait_until(task, "the read waits") { waits == [nil] }
        # The stimulus: the first message comes after more than the timeout.
        task.sleep(timeout + 0.1)
        peer.write(upload(frame("late"), :chunked, finish: true))
        expect(task.with_timeout(3) { peer.head }.first).to eq(200)
        expect(peer.body).to include("late")
      end
    end
  end

  # A fiber that an IO event resumes blocks the reactor between its poll and its
  # timers, which then fire before the next poll. Yields once it holds the
  # reactor, which then stays blocked for longer than every configured limit.
  def block_reactor(seconds)
    reader, writer = IO.pipe
    writer.write("x")
    reader.wait_readable
    yield if block_given?
    Fiber.blocking { sleep(seconds) }
  ensure
    [reader, writer].compact.each(&:close)
  end

  it "counts bytes that arrived in time while the reactor was blocked" do
    reactor do |task|
      waits = observe_waits
      message = encoded("late")
      with_host(server, false, request_body_timeout: 1) do |_host, peer|
        peer.write(unary_head(:fixed, length: message.bytesize) + message.byteslice(0, 1))
        wait_until(task, "the read waits") { waits == [1] }
        block_reactor(1.1) { peer.raw.write_nonblock(message.byteslice(1..)) }
        expect(task.with_timeout(3) { unary_response(peer) }.values_at(0, 2)).to eq([200, message])
      end
    end
  end

  it "decides before a later deadline that also passed while the reactor was blocked" do
    reactor do |task|
      waits = observe_waits
      completions = []
      core = server(instrumentation: instrumentation(completions))
      with_host(core, false, request_body_timeout: timeout, request_body_deadline: timeout * 2) do |_host, peer|
        peer.write(stalled(:fixed))
        wait_until(task, "the read waits") { waits == [timeout] }
        block_reactor(timeout * 3)
        expect(task.with_timeout(3) { unary_response(peer) }.first).to eq(499)
        wait_until(task, "completion") { completions.any? }
        expect(completions.first.outcome.error.message).to eq(no_progress)
      end
    end
  end

  it "does not bound a body with nil" do
    reactor do |task|
      waits = observe_waits
      message = encoded("late")
      with_host(server, false, request_body_timeout: nil) do |_host, peer|
        peer.write(unary_head(:fixed, length: message.bytesize) + message.byteslice(0, 1))
        wait_until(task, "the read waits") { waits.size == 1 }
        with_host(server, false, request_body_timeout: timeout) do |_bounded, sibling|
          sibling.write(stalled(:fixed))
          expect(task.with_timeout(3) { sibling.head }.first).to eq(499)
        end
        peer.write(message.byteslice(1..))
        expect(task.with_timeout(3) { unary_response(peer) }.values_at(0, 2)).to eq([200, message])
      end
    end
  end

  it "leaves the read of a rejected call's unread input to its own timer" do
    reactor do |task|
      waits = observe_waits
      with_host(server(request_limit: 100), false, request_body_timeout: timeout) do |_host, peer|
        status, headers, body = expect_after(timeout) do
          peer.write(unary_head(:fixed) + ("x" * 1000))
          task.with_timeout(3) { unary_response(peer) }
        end
        expect([status, headers["connection"]]).to eq([429, ["close"]])
        expect(body).to include("resource_exhausted")
        expect(waits).to eq([nil])
      end
    end
  end

  it "keeps the connection of a fallback that left a stalled body unread until the body ends" do
    reactor do |task|
      waits = observe_waits
      with_host(server, false, rack_app: ->(_env) { [200, { "content-length" => "2" }, ["ok"]] },
                               request_body_timeout: timeout) do |_host, peer|
        peer.write(stalled_upload)
        expect(task.with_timeout(3) { unary_response(peer) }.values_at(0, 2)).to eq([200, "ok"])
        wait_until(task, "the discard waits") { waits == [nil] }
        # The stimulus: the body stays unfinished for more than the timeout.
        task.sleep(timeout + 0.1)
        peer.write("b" * 9)
        expect(task.with_timeout(3) { whole_call(peer) }).to eq([200, encoded("whole")])
      end
    end
  end

  { "close(grace:)" => false, "drain_tls" => true }.each do |operation, secure|
    stop = lambda do |host, grace|
      next host.close(grace: grace) unless secure

      host.reload_tls(**host_tls)
      host.drain_tls(grace: grace)
    end

    it "lets #{operation} finish once the timeout ends a waiting read" do
      reactor do |task|
        waits = observe_waits
        with_host(server, secure, request_body_timeout: timeout) do |host, peer|
          peer.write(stalled(:fixed))
          wait_until(task, "the read waits") { waits == [timeout] }
          stopping = task.async(finished: false) { instance_exec(host, ample, &stop) }
          expect(task.with_timeout(3) { peer.head }.first).to eq(499)
          expect(task.with_timeout(3) { stopping.wait }).to be(true)
        end
      end
    end

    it "ends a waiting read and its timer when the grace of #{operation} runs out" do
      reactor do |task|
        waits = observe_waits
        # No other timer of the reactor has this length.
        long = 1000
        timers = []
        scheduled = Fiber.scheduler.instance_variable_get(:@timers)
        allow(scheduled).to receive(:after).and_wrap_original do |after, time, &fire|
          after.call(time, &fire).tap { |timer| timers << timer if time == long }
        end
        with_host(server, secure, request_body_timeout: long) do |host, peer|
          peer.write(stalled(:fixed))
          wait_until(task, "the read waits") { waits == [long] }
          expect(timers.map(&:cancelled?)).to eq([false])
          expect(task.with_timeout(3) { instance_exec(host, 0.1, &stop) }).to be(false)
          expect(timers.map(&:cancelled?)).to eq([true])
        end
      end
    end
  end

  [false, true].each do |secure|
    it "waits for nothing when the body arrived before its read on #{secure ? 'TLS' : 'TCP'}" do
      reactor do |task|
        waits = observe_waits
        entered = Async::Queue.new
        release = Async::Queue.new
        rack = lambda do |env|
          entered.enqueue(true)
          release.dequeue
          body = env.fetch("rack.input").read
          [200, { "content-length" => body.bytesize.to_s }, [body]]
        end
        with_host(server, secure, rack_app: rack, request_body_timeout: timeout) do |host, peer|
          expect(task.with_timeout(3) { whole_call(peer) }).to eq([200, encoded("whole")])
          peer.write("POST /upload HTTP/1.1\r\nHost: localhost\r\nContent-Length: 5\r\n\r\n")
          entered.dequeue
          peer.write("later")
          raw = host.instance_variable_get(:@session).instance_variable_get(:@resources).first.raw
          wait_until(task, "the body arrived") { raw.wait_readable(0) }
          release.enqueue(true)
          expect(task.with_timeout(3) { unary_response(peer) }.values_at(0, 2)).to eq([200, "later"])
          expect(waits).to eq([])
        end
      end
    end
  end
end
