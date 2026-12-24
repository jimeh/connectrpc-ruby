# frozen_string_literal: true

require_relative "support/request_body_helpers"

# `frame_write_timeout` and `response_body_timeout` on HTTP/1.1, where they
# bound each wait of a socket write for the client to take response bytes. These
# run on real time and real sockets, whose small buffers a response soon fills.
RSpec.describe "Falcon response write timeout" do
  include RequestBodyHelpers

  let(:timeout) { 0.2 }
  let(:expired) { AsyncHelpers::INTERNAL::ResponseBodyTimeout }
  let(:watchdog) { AsyncHelpers::INTERNAL::WriteWatchdog }
  let(:stream) { methods.first }
  let(:large) { AsyncHelpers::MESSAGE.new(name: "x" * 1_000_000) }

  # An option that must not be the one that ends a response.
  def ample = 8

  def message(option) = "HTTP/1.1 client took no response bytes within #{option}"
  def now = AsyncHelpers::INTERNAL.now
  def get(version = "1.1") = "GET /page HTTP/#{version}\r\nHost: localhost\r\n\r\n"
  def old_get = get("1.0")
  def unary_call(**) = unary_head(:fixed, length: 0, **)
  def stream_call = request_head(stream, :chunked) + upload(frame("a"), :chunked, finish: true)

  # The newest connection of `host`, once accepted.
  def resource(host) = host.instance_variable_get(:@session).instance_variable_get(:@resources).last

  # Yields a peer on a connection whose buffers hold little of a response.
  def with_small_buffers(implementation, secure, **)
    with_host(implementation, secure, **) do |host, peer, origin|
      wait_until(Async::Task.current, "the connection") { resource(host) }
      resource(host).raw.setsockopt(:SOCKET, :SNDBUF, 16_384)
      peer.raw.setsockopt(:SOCKET, :RCVBUF, 65_536)
      yield host, peer, origin
    end
  end

  # When each blocked write asked for its limit, just before it waits, so a
  # recorded wait has begun once another task sees it.
  def observe_waits
    waits = []
    allow(ConnectRPC::Falcon.const_get(:HTTP1Resource)).to receive(:new).and_wrap_original do |create, *args, **options|
      create.call(*args, **options).tap do |resource|
        allow(resource).to receive(:write_limit).and_wrap_original do |limit|
          waits << now
          limit.call
        end
      end
    end
    waits
  end

  # The timers that last `seconds`, which nothing else in the reactor may use.
  def observe_timers(seconds)
    timers = []
    scheduled = Fiber.scheduler.instance_variable_get(:@timers)
    allow(scheduled).to receive(:after).and_wrap_original do |after, time, &fire|
      after.call(time, &fire).tap { |timer| timers << timer if time == seconds }
    end
    timers
  end

  # Everything the peer can still read, and the error that ends it: EOFError
  # after a clean end, TLS's close_notify included. Pauses after each read of the
  # first `slow` bytes.
  def drain(task, peer, slow: 0, pause: nil)
    bytes = +"".b
    loop do
      bytes << task.with_timeout(3) { peer.socket.readpartial(16_384) }
      task.sleep(pause) if bytes.bytesize < slow
    end
  rescue EOFError, SystemCallError, OpenSSL::SSL::SSLError => e
    [bytes, e.class]
  end

  def closed(task, host) = wait_until(task, "the connection closed", within: 5) { resource(host).raw.closed? }

  # Sends `request`, reads nothing and returns once its admission slot is free.
  def stall(task, host, peer, request)
    started = now
    peer.write(request)
    wait_until(task, "admission") { admitted(host).any? }
    wait_until(task, "admission released", within: 5) { admitted(host).empty? }
    now - started
  end

  [false, true].each do |secure|
    transport = secure ? "TLS" : "TCP"

    it "ends a unary response that its client does not read and frees its slot on #{transport}" do
      reactor do |task|
        completions = []
        reported = []
        core = server(echo: ->(*) { large }, instrumentation: instrumentation(completions),
                      on_error: ->(error) { reported << error })
        with_small_buffers(core, secure, max_requests: 1, frame_write_timeout: timeout,
                                         response_body_timeout: ample) do |host, peer, origin|
          expect(stall(task, host, peer, unary_call)).to be_between(timeout, 3)
          # Processing had finished, so the call keeps its outcome.
          expect(completions.map { |completion| [completion.outcome.code, completion.delivery] })
            .to eq([["OK", :aborted]])
          expect([completions.first.error.class, completions.first.error.message])
            .to eq([expired, message(:frame_write_timeout)])
          expect(reported).to eq([])
          other = ConnectH1Wire.new(origin, context: secure ? tls_context : nil)
          other.write(unary_call)
          expect(task.with_timeout(3) { unary_response(other) }.values_at(0, 2))
            .to eq([200, AsyncHelpers::MESSAGE.encode(large)])
        ensure
          other&.close
        end
      end
    end

    it "cancels a server stream whose client does not read on #{transport}" do
      reactor do |task|
        completions = []
        reported = []
        context = nil
        handler = lambda do |_request, writer, call|
          context = call
          loop { writer.send_message(large) }
        end
        core = target({ stream.path => handler }, instrumentation: instrumentation(completions),
                                                  on_error: ->(error) { reported << error })
        # `response_body_timeout` does not cover server streams.
        with_small_buffers(core, secure, max_requests: 1, frame_write_timeout: timeout * 2,
                                         response_body_timeout: timeout / 2) do |host, peer|
          expect(stall(task, host, peer, stream_call)).to be_between(timeout * 2, 4)
          expect(completions.map { |completion| [completion.outcome.code, completion.delivery] })
            .to eq([["canceled", :aborted]])
          expect([completions.first.error.class, completions.first.error.message])
            .to eq([expired, message(:frame_write_timeout)])
          expect([context.cancelled?, reported]).to eq([true, []])
        end
      end
    end
  end

  it "ends a unary response at response_body_timeout when that is the smaller option" do
    reactor do |task|
      completions = []
      core = server(echo: ->(*) { large }, instrumentation: instrumentation(completions))
      with_small_buffers(core, false, frame_write_timeout: ample, response_body_timeout: timeout) do |host, peer|
        expect(stall(task, host, peer, unary_call)).to be_between(timeout, 3)
        expect(completions.first.error.message).to eq(message(:response_body_timeout))
      end
    end
  end

  # A Rack app whose endless body records how it and its response ended.
  def endless_app(body, ends)
    endless = body.dup
    endless.define_singleton_method(:close) { ends << :closed }
    lambda do |env|
      env["rack.response_finished"] << ->(_env, _status, _headers, error) { ends << [error.class, error&.message] }
      [200, {}, endless]
    end
  end

  { "an enumerable" => Enumerator.new { |body| loop { body << ("x" * 100_000) } },
    "a streaming" => ->(body) { loop { body.write("x" * 100_000) } } }.each do |name, body|
    it "ends #{name} Rack body whose client does not read" do
      reactor do |task|
        ends = []
        with_small_buffers(server, false, rack_app: endless_app(body, ends), max_requests: 1,
                                          frame_write_timeout: timeout) do |host, peer, origin|
          expect(stall(task, host, peer, get)).to be_between(timeout, 3)
          expect(ends).to contain_exactly(:closed, [expired, message(:frame_write_timeout)])
          other = ConnectH1Wire.new(origin)
          expect(whole_call(other)).to eq([200, encoded("whole")])
        ensure
          other&.close
        end
      end
    end
  end

  # HTTP/1.0 has no length here, so only the way the connection ends can show
  # that bytes are missing.
  { "a Content-Length" => [:unary_call, "content-length: ", false],
    "chunks" => [:get, "transfer-encoding: chunked", false],
    "HTTP/1.0 and no length" => [:old_get, "\r\n\r\nx", false, true] }.each do |name, (request, framing, *transports)|
    transports.each do |secure|
      it "resets the connection of a cut-off response with #{name} on #{secure ? 'TLS' : 'TCP'}" do
        reactor do |task|
          body = Enumerator.new { |chunks| loop { chunks << ("x" * 100_000) } }
          with_small_buffers(server(echo: ->(*) { large }), secure, rack_app: endless_app(body, []),
                                                                    frame_write_timeout: timeout) do |host, peer|
            stall(task, host, peer, send(request))
            closed(task, host)
            bytes, ending = drain(task, peer)
            expect(bytes).to include(framing)
            expect(bytes).not_to end_with("0\r\n\r\n")
            expect(bytes.bytesize).to be < 1_000_000
            expect(ending).to eq(Errno::ECONNRESET)
          end
        end
      end
    end
  end

  # The close that resets the connection comes before the disposal steps that
  # every retirement takes, and must not skip them either.
  it "completes retirement when the close that resets the connection fails" do
    reactor do |task|
      with_small_buffers(server(echo: ->(*) { large }), true, frame_write_timeout: timeout) do |host, peer|
        raw = resource(host).raw
        attempts = 0
        raw.define_singleton_method(:close) { (attempts += 1) == 1 ? raise("raw close failed") : super() }
        expect do
          stall(task, host, peer, unary_call)
          wait_until(task, "the retirement to end") { resource(host).instance_variable_get(:@cleanup)&.finished? }
        end.to output(teardown_warnings(RuntimeError)).to_stderr
        expect(resource(host).send(:retirement_completed?)).to be(true)
        expect(raw).to be_closed
        expect(drain(task, peer).last).to eq(Errno::ECONNRESET)
      end
    end
  end

  # While the handler stays busy after the expiry, a client that reads again
  # must not get to an end that looks clean.
  it "sends no FIN before the reset while the application holds on to a cut-off response" do
    reactor do |task|
      release = Async::Promise.new
      rack = lambda do |env|
        Async::Task.current.async { |busy| busy.defer_cancel { release.wait } }
        endless_app(Enumerator.new { |body| loop { body << ("x" * 100_000) } }, []).call(env)
      end
      with_small_buffers(server, false, rack_app: rack, frame_write_timeout: timeout) do |host, peer|
        peer.write(old_get)
        wait_until(task, "the expiry", within: 5) { resource(host).finished? }
        reading = task.async { drain(task, peer) }
        wait_until(task, "the client read what was queued") { !peer.raw.wait_readable(0.1) }
        expect(reading).not_to be_finished
        release.resolve(true)
        expect(reading.wait.last).to eq(Errno::ECONNRESET)
      ensure
        release.resolve(true)
      end
    end
  end

  [false, true].each do |secure|
    it "lets a client that keeps reading take longer than the timeout on #{secure ? 'TLS' : 'TCP'}" do
      reactor do |task|
        waits = observe_waits
        with_small_buffers(server(echo: ->(*) { large }), secure, frame_write_timeout: 0.3) do |_host, peer|
          started = now
          peer.write(unary_call(extra: "Connection: close\r\n"))
          bytes, ending = drain(task, peer, slow: 1_000_000, pause: 0.02)
          expect(now - started).to be > 1
          expect(waits.size).to be > 5
          # A connection that retires after its response sends no close_notify.
          expect(ending).to eq(secure ? OpenSSL::SSL::SSLError : EOFError)
          expect(bytes.split("\r\n\r\n", 2).last == AsyncHelpers::MESSAGE.encode(large)).to be(true)
        end
      end
    end
  end

  # With the kernel's own send buffer, a blocked write goes on only after the
  # client has read most of a megabyte, which takes this one about three limits.
  # Its small receive buffer makes it acknowledge many times within each.
  def read_below_writable(task)
    waits = observe_waits
    huge = AsyncHelpers::MESSAGE.new(name: "x" * 6_000_000)
    with_host(server(echo: ->(*) { huge }, response_limit: 8_000_000), false, frame_write_timeout: 0.3) do |_, peer|
      peer.raw.setsockopt(:SOCKET, :RCVBUF, 65_536)
      peer.write(unary_call(extra: "Connection: close\r\n"))
      bytes, ending = drain(task, peer, slow: 2_000_000, pause: 0.015)
      yield bytes.split("\r\n\r\n", 2).last == AsyncHelpers::MESSAGE.encode(huge), ending, waits
    end
  end

  it "renews a wait while the client acknowledges data" do
    skip "TCP_INFO is Linux-only" unless watchdog::TCP_INFO

    reactor do |task|
      read_below_writable(task) do |whole, ending, waits|
        expect([whole, ending]).to eq([true, EOFError])
        expect(waits.each_cons(2).map { |first, second| second - first }.max).to be > 0.45
      end
    end
  end

  it "keeps the limit fixed without TCP_INFO" do
    stub_const("#{watchdog.name}::TCP_INFO", nil)
    reactor do |task|
      read_below_writable(task) { |whole, ending| expect([whole, ending]).to eq([false, Errno::ECONNRESET]) }
    end
  end

  it "does not bound a write with both options nil" do
    reactor do |task|
      waits = observe_waits
      core = server(echo: ->(*) { large })
      with_small_buffers(core, false, frame_write_timeout: nil, response_body_timeout: nil) do |host, peer|
        peer.write(unary_call)
        wait_until(task, "the write waits") { waits.any? }
        with_small_buffers(core, false, frame_write_timeout: timeout) do |bounded, sibling|
          stall(task, bounded, sibling, unary_call)
        end
        expect(admitted(host).size).to eq(1)
        expect(task.with_timeout(3) { unary_response(peer) }.last == AsyncHelpers::MESSAGE.encode(large)).to be(true)
      end
    end
  end

  # Fills the socket's buffers, TCP's to the last byte, so the next write has to
  # wait. TLS allows no other size after a write that did not fit.
  fill = lambda do |raw, sizes = [65_536, 1]|
    loop do
      next if sizes.any? { |size| raw.write_nonblock("x" * size, exception: false).is_a?(Integer) }
      break unless raw.wait_writable(0.05)
    end
  end

  # No request started, so no route decides whether response_body_timeout applies.
  { 400 => "bad header", 431 => "x: #{'a' * 3000}" }.each do |status, field|
    it "ends a #{status} response that its client does not read at response_body_timeout" do
      reactor do |task|
        waits = observe_waits
        with_small_buffers(server, false, http1_max_request_head_bytes: 1024, idle_timeout: nil,
                                          frame_write_timeout: nil, response_body_timeout: timeout) do |host, peer|
          fill.call(resource(host).raw)
          peer.write("GET /page HTTP/1.1\r\nHost: localhost\r\n#{field}\r\n\r\n")
          closed(task, host)
          expect(waits.size).to eq(1)
          expect(drain(task, peer).last).to eq(Errno::ECONNRESET)
        end
      end
    end
  end

  # What a Rack app can do that writes to its client before its response. Each
  # blocks on a client that does not read.
  early = {
    "an interim response" => lambda do |env, _stream|
      loop { env["protocol.http.request"].send_interim_response(103, { "x-fill" => "a" * 65_536 }) }
    end,
    "the flush before a body read" => lambda do |env, stream|
      stream.minimum_write_size = 10_000_000
      stream.write("x" * 1_000_000)
      env["rack.input"].read
    end
  }
  # What OpenSSL can ask for: TLS 1.3 answers a key update from within a read.
  tls = {
    "a TLS read that has to write" => lambda do |env, stream|
      fill.call(stream.io, [10_000])
      allow(stream).to receive(:sysread_nonblock).and_return(:wait_writable)
      env["rack.input"].read
    end,
    "a TLS write that has to read" => lambda do |env, stream|
      allow(stream.io).to receive(:write_nonblock).and_return(:wait_readable)
      env["protocol.http.request"].send_interim_response(103, {})
    end
  }
  places = { "a task" => lambda(&:call), "an application thread" => ->(write) { Thread.new(&write).value } }
  cases = early.merge(tls).to_a.product([places.first]) + [[early.to_a.last, places.to_a.last]]
  cases.each do |(name, write), (place, run)|
    it "ends #{name} in #{place}, after which the app can send nothing" do
      reactor do |task|
        seen = []
        waits = observe_waits
        host = nil
        attempt = lambda do |env, action|
          before = waits.size
          run.call(lambda do
            instance_exec(env, resource(host).connection.stream, &action)
          rescue IOError => e
            seen << [e.class, e.message, waits.size > before]
          end)
        end
        rack = lambda do |env|
          attempt.call(env, write)
          seen << env.fetch("connectrpc.cancellation").cancelled?
          attempt.call(env, ->(again, _) { again["protocol.http.request"].send_interim_response(103, {}) })
          attempt.call(env, ->(again, _) { again["protocol.http.request"].body.read })
          [200, { "content-length" => "5" }, ["final"]]
        end
        # A read that has to write is the client's failure to read, not to send.
        with_small_buffers(server, tls.key?(name), rack_app: rack, frame_write_timeout: timeout,
                                                   request_body_timeout: timeout) do |started, peer|
          host = started
          stall(task, host, peer, "POST /page HTTP/1.1\r\nHost: localhost\r\nContent-Length: 10\r\n\r\na")
          failure = [expired, message(:frame_write_timeout)]
          expect(seen).to eq([[*failure, true], true, [*failure, false], [*failure, false]])
          closed(task, host)
          bytes, ending = drain(task, peer)
          expect(bytes).not_to include("200")
          expect(ending).to eq(Errno::ECONNRESET)
        end
      end
    end
  end

  # An endpoint can set the socket's own timeout. It covers a whole wait, which
  # progress does not extend.
  it "sends nothing after a write that the socket's own timeout ended" do
    reactor do |task|
      seen = []
      waits = observe_waits
      allow(watchdog).to receive(:new).and_return(double(progressed?: true))
      rack = lambda do |env|
        interim = env["protocol.http.request"]
        2.times do
          before = waits.size
          loop { interim.send_interim_response(103, { "x-fill" => "a" * 65_536 }) }
        rescue IOError => e
          seen << [e.class, e.message, waits.size > before]
        end
        [200, { "content-length" => "5" }, ["final"]]
      end
      with_small_buffers(server, false, rack_app: rack, frame_write_timeout: timeout) do |host, peer|
        resource(host).raw.timeout = timeout * 2.5
        expect(stall(task, host, peer, get)).to be_between(timeout * 2.5, 3)
        expect(seen).to eq([[IO::TimeoutError, "write timeout", true], [IO::TimeoutError, "write timeout", false]])
        closed(task, host)
        bytes, ending = drain(task, peer)
        expect(bytes).not_to include("HTTP/1.1 200")
        expect(ending).to eq(Errno::ECONNRESET)
      end
    end
  end

  # Ways to stop a write that are not its own limit. The bytes it had left are
  # lost all the same.
  interrupted = {
    "the deadline of the body read that flushed it" => [
      { request_body_deadline: 0.3 }, lambda do |env, stream, _waits|
        early.fetch("the flush before a body read").call(env, stream)
      end
    ],
    "the application's own timeout" => [
      {}, lambda do |env, stream, _waits|
        Async::Task.current.with_timeout(0.3) { early.fetch("an interim response").call(env, stream) }
      end
    ],
    "the cancellation of its task" => [
      {}, lambda do |env, stream, waits|
        writer = Async { early.fetch("an interim response").call(env, stream) }
        wait_until(Async::Task.current, "the write waits") { waits.any? }
        writer.cancel
      end
    ]
  }
  interrupted.each do |name, (options, write)|
    it "sends nothing after a write that #{name} ended" do
      reactor do |task|
        seen = []
        waits = observe_waits
        host = nil
        rack = lambda do |env|
          begin
            instance_exec(env, resource(host).connection.stream, waits, &write)
          rescue Async::TimeoutError, IOError => e
            seen << e.class
          end
          begin
            env["protocol.http.request"].send_interim_response(103, {})
          rescue IOError => e
            seen << e.message
          end
          [200, { "content-length" => "5" }, ["final"]]
        end
        with_small_buffers(server, false, rack_app: rack, frame_write_timeout: ample, **options) do |started, peer|
          host = started
          stall(task, host, peer, "POST /page HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n" \
                                  "Content-Length: 10\r\n\r\na")
          bytes, ending = drain(task, peer)
          expect(bytes).not_to include("HTTP/1.1 200")
          expect(ending).to eq(Errno::ECONNRESET)
          expect(seen.last).to eq("HTTP/1.1 response output was cut short")
        end
      end
    end
  end

  { "close(grace:)" => ->(host, _peer) { host.close(grace: 0.1) },
    "drain_tls" => lambda do |host, _peer|
      host.reload_tls(**host_tls)
      host.drain_tls(grace: 0.1)
    end,
    "a disconnect" => ->(_host, peer) { peer.close } }.each do |name, ending|
    it "ends a waiting write and its timer with #{name}" do
      reactor do |task|
        waits = observe_waits
        long = 1000
        timers = observe_timers(long)
        core = server(echo: ->(*) { large })
        limits = { frame_write_timeout: long, response_body_timeout: long }
        with_small_buffers(core, name == "drain_tls", **limits) do |host, peer|
          peer.write(unary_call)
          wait_until(task, "the write waits") { waits.any? }
          expect(timers.last.cancelled?).to be(false)
          task.with_timeout(3) { instance_exec(host, peer, &ending) }
          wait_until(task, "admission released") { admitted(host).empty? }
          expect(timers).to all(be_cancelled)
        end
      end
    end
  end

  [false, true].each do |secure|
    it "neither waits nor samples for a response that the socket takes at once on #{secure ? 'TLS' : 'TCP'}" do
      reactor do |task|
        waits = observe_waits
        timers = observe_timers(77)
        expect(watchdog).not_to receive(:new)
        with_host(server, secure, frame_write_timeout: 77) do |_host, peer|
          expect(task.with_timeout(3) { whole_call(peer) }).to eq([200, encoded("whole")])
          expect([waits, timers]).to eq([[], []])
        end
      end
    end
  end

  # As in request_body_timeout_spec.rb: a fiber that an IO event resumes blocks
  # the reactor between its poll and its timers, which then fire first.
  it "lets a client go on that made room in time while the reactor was blocked" do
    # Without samples, only the last look at the socket can save the write.
    stub_const("#{watchdog.name}::TCP_INFO", nil)
    reactor do |task|
      waits = observe_waits
      with_small_buffers(server(echo: ->(*) { large }), false, frame_write_timeout: 1) do |_host, peer|
        peer.write(unary_call(extra: "Connection: close\r\n"))
        wait_until(task, "the write waits") { waits.any? }
        reader, writer = IO.pipe
        writer.write("x")
        reader.wait_readable
        first = Fiber.blocking do
          peer.raw.read_nonblock(1_000_000).tap { sleep(1.1) }
        end
        rest, ending = drain(task, peer)
        expect(ending).to eq(EOFError)
        expect((first + rest).split("\r\n\r\n", 2).last == AsyncHelpers::MESSAGE.encode(large)).to be(true)
      ensure
        [reader, writer].compact.each(&:close)
      end
    end
  end
end
