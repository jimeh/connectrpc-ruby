# frozen_string_literal: true

RSpec.describe "Transport failures" do
  def failure(origin, protocol: :grpc, transport: hyper, value: "x", timeout: 5)
    error_of { client(origin, transport: transport, protocol: protocol).unary(MSG.new(value: value), timeout: timeout) }
  end

  it "uses fixed phrases with the native failure as cause" do
    refused = TCPServer.new("127.0.0.1", 0).then { |server| server.addr[1].tap { server.close } }
    error = failure("http://127.0.0.1:#{refused}")
    expect([error.code, error.message]).to eq(["unavailable", "HTTP transport failed: connection refused"])
    expect([error.cause.class.name, error.cause.kind, error.cause.errno])
      .to eq(["ConnectRPC::Hyper::Native::Failure", :refused, Errno::ECONNREFUSED::Errno])

    error = failure(peer["grpc_tls"])
    expect([error.code, error.message]).to eq(["unavailable", "HTTP transport failed: TLS verification failed"])

    closing = TCPServer.new("127.0.0.1", 0)
    closer = Thread.new { loop { closing.accept.close } }
    error = failure("http://127.0.0.1:#{closing.addr[1]}", protocol: :connect)
    expect([error.code, error.message]).to eq(["unavailable", "HTTP transport failed: connection closed"])

    # The raw peer never resets a stalled call at its deadline, as grpc-go's
    # server can first, so the client's deadline ends it.
    error = error_of { raw_call(peer["raw"], "stall", transport: hyper, timeout: 0.2) }
    expect([error.code, error.message, error.cause]).to eq(["deadline_exceeded", "Deadline exceeded", nil])
  ensure
    closer&.kill
    closing&.close
  end

  it "bounds TCP and TLS setup by connect_timeout, well inside the call deadline", :linux_only do
    port, cleanup = full_backlog
    silent = TCPServer.new("127.0.0.1", 0)
    acceptor = Thread.new { loop { silent.accept } }
    [["http://127.0.0.1:#{port}", {}], ["https://127.0.0.1:#{silent.addr[1]}", tls_options]].each do |origin, tls|
      started = monotonic
      error = failure(origin, transport: hyper(connect_timeout: 0.3, **tls), timeout: 10)
      expect([error.code, error.message]).to eq(["unavailable", "HTTP transport failed: timed out"])
      expect(error.cause.kind).to eq(:connect_timeout)
      expect(monotonic - started).to be_between(0.29, 3)
    end
  ensure
    cleanup&.call
    acceptor&.kill
    silent&.close
  end

  # The shim resolves peer.pair to 127.0.0.2 (a full backlog on the peer's
  # port drops its SYNs), then 127.0.0.1 (the peer). A per-call dial is the
  # call's own, so Go's partialDeadline splits the earlier of connect_timeout
  # and the call deadline, giving the first address max(3 s / 2, 2 s) = 2 s
  # and leaving 1 s for the peer. (A pool dial splits connect_timeout alone;
  # see the pooling specs.)
  it "gives each address of an unshared dial its share of the earlier of connect_timeout and the deadline",
     :dns_shim do
    environment = stall_environment
    port = URI(peer["grpc_h2c"]).port
    blackhole = Socket.new(:INET, :STREAM)
    blackhole.bind(Addrinfo.tcp("127.0.0.2", port))
    blackhole.listen(0)
    fillers = Array.new(8) do
      socket = Socket.new(:INET, :STREAM)
      socket.connect_nonblock(Addrinfo.tcp("127.0.0.2", port), exception: false)
      socket
    end
    # [connect_timeout, call deadline]
    budgets = [[3, 10], [20, 3]]
    output, status = ruby_child(<<~RUBY, env: environment)
      results = #{budgets.inspect}.map do |connect_timeout, timeout|
        transport = ConnectRPC::Hyper::Transport.new(connections: :per_call, connect_timeout: connect_timeout,
                                                     proxy: nil)
        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        reply = begin
          client("http://peer.pair:#{port}", transport).unary(MSG.new(value: "second"), timeout: timeout).message.value
        rescue ConnectRPC::Error => e
          [e.code, e.message]
        end
        transport.close(grace: 0)
        [reply, (Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).round(2)]
      end
      p results
    RUBY
    expect(status).to be_success
    results = eval(output.lines.last) # rubocop:disable Security/Eval
    expect(results.map(&:first)).to eq(Array.new(budgets.size, "second"))
    expect(results.map(&:last)).to all(be_between(1.9, 2.9))
  ensure
    fillers&.each(&:close)
    blackhole&.close
  end

  it "records a per-wait timeout as a lifecycle failure before its fixed phrase" do
    recorded = []
    lifecycle = Object.new
    lifecycle.define_singleton_method(:record_failure) { |error| recorded << error }
    request = ConnectRPC::StreamRequest.new(url: URI("#{peer['grpc_h2c']}/connectrpc.grpcinterop.v1.Peer/Bidi"),
                                            http_method: "POST", headers: { "content-type" => ["application/grpc"] },
                                            deadline: ConnectRPC::Deadline.new(10), lifecycle: lifecycle)
    error = error_of { hyper.open_grpc_stream(request) { |exchange| exchange.response_head(timeout: 0.2) } }
    expect([error.code, error.message, error.cause]).to eq(["unavailable", "HTTP transport failed: timed out", nil])
    expect(recorded.map { |failure| [failure.class.name, failure.kind] })
      .to eq([["ConnectRPC::Hyper::Native::Failure", :timeout]])
  end

  # The deadline's clock never advances, so the blocked write's native wait
  # times out while the deadline stays live. Core forgives a unary or
  # server-streaming request's failed write with the failures in its cause
  # chain, so the recorded native failure must be the write error's cause.
  it "keeps a streaming write's per-wait timeout as its error's cause" do
    recorded = []
    lifecycle = Object.new
    lifecycle.define_singleton_method(:record_failure) { |error| recorded << error }
    headers = { "content-type" => ["application/grpc"], "te" => ["trailers"], "x-scenario" => ["noread"] }
    request = ConnectRPC::StreamRequest.new(url: URI("#{peer['raw']}/raw.v1.Raw/Upload"), http_method: "POST",
                                            headers: headers, deadline: ConnectRPC::Deadline.new(0.3, clock: -> { 0 }),
                                            lifecycle: lifecycle)
    chunk = "x".b * 65_536
    # The stream window and h2's send buffer take fewer than 40 such writes.
    error = error_of { hyper.open_grpc_stream(request) { |exchange| 100.times { exchange.write(chunk) } } }
    expect([error.code, error.message]).to eq(["unavailable", "HTTP transport failed: timed out"])
    expect(recorded.map { |failure| [failure.class.name, failure.kind] })
      .to eq([["ConnectRPC::Hyper::Native::Failure", :timeout]])
    expect(error.cause).to be(recorded.first)
  end

  it "accepts an HTTP/1.1 response head larger than hyper's defaults, up to Go's 10 MiB bound" do
    big = Array.new(300) { |index| ["x-big-#{index}", "v" * 4096] }.to_h
    server = TinyHTTP.new { |_request, socket| TinyHTTP.ok(socket, headers: big) }
    request = ConnectRPC::TransportRequest.new(url: URI("#{server.origin}/svc/Method"), http_method: "POST",
                                               headers: { "content-type" => ["application/proto"] }, body: "",
                                               response_limit: 1024, deadline: ConnectRPC::Deadline.new(5))
    response = hyper(http2: false).call(request)
    expect(response.status).to eq(200)
    expect(response.headers.keys.grep(/\Ax-big-/).size).to eq(300)
    expect(response.headers["x-big-299"]).to eq(["v" * 4096])
  ensure
    server&.close
  end

  # hyper caps chunked trailer fields at max_headers (1,024 here): the
  # decoder rejects the 1,025th line with an InvalidData I/O error.
  it "accepts HTTP/1.1 chunked trailers up to 1,024 fields and reports more as a malformed response" do
    count = 0
    server = TinyHTTP.new do |_request, socket|
      trailers = Array.new(count) { |index| "x-trailer-#{index}: v\r\n" }.join
      socket.write("HTTP/1.1 200 OK\r\ncontent-type: application/proto\r\ntransfer-encoding: chunked\r\n\r\n" \
                   "0\r\n#{trailers}\r\n")
    end
    transport = hyper(http2: false)
    request = lambda do
      ConnectRPC::TransportRequest.new(url: URI("#{server.origin}/svc/Method"), http_method: "POST",
                                       headers: { "content-type" => ["application/proto"] }, body: "",
                                       response_limit: 1024, deadline: ConnectRPC::Deadline.new(5))
    end
    count = 1024
    expect(transport.call(request.call).status).to eq(200)
    count = 1025
    error = error_of { transport.call(request.call) }
    expect([error.code, error.message, error.cause.kind])
      .to eq(["unavailable", "HTTP transport failed: malformed response", :protocol])
  ensure
    server&.close
  end

  it "reports name resolution failures", :dns_shim do
    environment = stall_environment
    output, status = ruby_child(<<~RUBY, env: environment)
      events = File.open(ENV.fetch("STALL_EVENTS"), "r+")
      thread = Thread.new do
        client("http://peer.stall:1", ConnectRPC::Hyper::Transport.new).unary(MSG.new, timeout: 5)
      rescue ConnectRPC::Error => e
        [e.code, e.message, e.cause.kind]
      end
      events.gets
      File.write(ENV.fetch("STALL_RELEASE"), "x")
      p thread.value
    RUBY
    expect(status).to be_success
    expect(output.chomp).to eq('["unavailable", "HTTP transport failed: name resolution failed", :dns]')
  end

  describe "server RST_STREAM", :interop do
    { 3 => "resource_exhausted", 7 => "unavailable", 8 => "canceled", 11 => "resource_exhausted",
      12 => "permission_denied", 2 => "internal", 1 => "internal", 0 => "internal" }.each do |code, mapped|
      it "maps gRPC reset code #{code} to #{mapped}" do
        error = error_of do
          metadata = { "x-scenario" => "reset-after:#{code}" }
          core(peer["raw"], transport: hyper)
            .server_stream(HyperHelpers::RAW_SERVER_STREAM, MSG.new, metadata: metadata,
                                                                     timeout: 5) { |reader| values(reader) }
        end
        expect([error.code, error.message, error.cause&.reset_code]).to eq([mapped, "HTTP/2 stream reset", code])
      end
    end

    # connect-go 1.21.1's codes. Codes 5, 13 and 14 (unregistered) have none:
    # the transport's own error stands before the head, and after it a unary
    # call reports unknown and a stream internal. REFUSED_STREAM (7) keeps the
    # transport's error throughout.
    def connect_codes(unmapped)
      mapped = { 8 => "canceled", 11 => "resource_exhausted", 12 => "permission_denied" }
      (0..14).to_h do |code|
        own = code == 7 || (unmapped.nil? && [5, 13, 14].include?(code))
        next [code, ["unavailable", "HTTP transport failed: stream reset", code]] if own

        name = [5, 13, 14].include?(code) ? unmapped : mapped.fetch(code, "internal")
        [code, [name, "HTTP/2 stream reset", code]]
      end
    end

    def connect_outcome(scenario, kind, transport)
      client = core(peer["raw"], transport: transport, protocol: :connect)
      options = { metadata: { "x-scenario" => scenario }, timeout: 5 }
      error = error_of do
        case kind
        when :unary then client.call(HyperHelpers::RAW_UNARY, MSG.new, **options)
        when :server
          client.server_stream(HyperHelpers::RAW_SERVER_STREAM, MSG.new, **options) { |reader| values(reader) }
        else
          client.client_stream(HyperHelpers::RAW_CLIENT_STREAM, **options) { |writer| writer.send_message(MSG.new) }
        end
      end
      error && [error.code, error.message, error.cause&.reset_code]
    end

    %i[unary server client].each do |kind|
      { "before the head" => "reset-before:%d", "after the head" => "status-reset:200:%d",
        "after an interim head" => "status-reset:103:%d" }.each do |phase, scenario|
        it "reports each code #{phase} of a Connect #{kind} call" do
          transport = hyper
          unmapped = (kind == :unary ? "unknown" : "internal") if phase == "after the head"
          outcomes = (0..14).to_h { |code| [code, connect_outcome(format(scenario, code), kind, transport)] }
          expect(outcomes).to eq(connect_codes(unmapped))
        end
      end
    end

    # Core validates a stream's head itself, which may raise the same code
    # first with no cause.
    { 403 => "permission_denied", 503 => "unavailable" }.each do |status, code|
      it "reports an HTTP #{status} head over any Connect reset after it" do
        transport = hyper
        outcomes = %i[unary server client].product([0, 2, 5, 7, 8]).map do |kind, reset|
          connect_outcome("status-reset:#{status}:#{reset}", kind, transport).first(2)
        end
        expect(outcomes.uniq).to eq([[code, "HTTP #{status}"]])
      end

      it "keeps the reset as the cause of an exchange's HTTP #{status} error" do
        observed = [0, 2, 7, 8].map do |reset|
          connect_exchange("status-reset:#{status}:#{reset}") do |exchange|
            expect(exchange.response_head(timeout: 5).status).to eq(status)
            error = error_of { exchange.read(64, timeout: 5) }
            [error.code, error.message, error.cause.reset_code]
          end
        end
        expect(observed).to eq([0, 2, 7, 8].map { |reset| [code, "HTTP #{status}", reset] })
      end
    end

    def connect_exchange(scenario, deadline: ConnectRPC::Deadline.new(5), transport: hyper, &)
      headers = { "content-type" => ["application/connect+proto"], "x-scenario" => [scenario] }
      request = ConnectRPC::StreamRequest.new(url: URI("#{peer['raw']}/raw.v1.Raw/Upload"), http_method: "POST",
                                              headers: headers, deadline: deadline)
      transport.open_stream(request, &)
    end

    # h2 resets a malformed response itself, so no server sent that code.
    it "keeps unavailable for a Connect reset h2 made itself" do
      unavailable = ["unavailable", "HTTP transport failed: stream reset", 1]
      expect(connect_outcome("overrun", :unary, hyper)).to eq(unavailable)
      error = connect_exchange("overrun") { |exchange| error_of { exchange.read(64, timeout: 5) } }
      expect([error.code, error.message, error.cause.reset_code]).to eq(unavailable)
    end

    # The read parks under a 20-second native budget and the deadline's clock
    # passes while the peer holds the reset, so only the reset can end the
    # read well before that budget. The read's own error is checked, since the
    # call's scope reports an expired deadline whatever its block raised.
    it "reports an expired deadline over a Connect reset" do
      now = 0.0
      deadline = ConnectRPC::Deadline.new(20, clock: -> { now })
      tag = "expired-#{rand(1 << 30)}"
      error = nil
      read = Thread.new do
        error_of do
          connect_exchange("reset-after-on:#{tag}:8", deadline: deadline) do |exchange|
            exchange.response_head(timeout: 5)
            error = error_of { exchange.read(64) }
          end
        end
      end
      wait_parked(read, "Exchange#read")
      now = 20.0
      peer.command("release #{tag}")
      expect(read.join(5)).to be(read)
      expect([error.code, error.message, error.cause]).to eq(["deadline_exceeded", "Deadline exceeded", nil])
    end

    # The unary call shares the connection, so its reply shows that the client
    # has handled the reset before the exchange reads.
    [2, 8].each do |code|
      it "reads a whole Connect response that reset code #{code} followed" do
        tag = "whole-#{rand(1 << 30)}"
        from = peer.mark
        transport = hyper
        connect_exchange("script:#{tag}:head,reply,status=0,reset=#{code}", transport: transport) do |exchange|
          expect(exchange.response_head(timeout: 5).status).to eq(200)
          peer.wait_event(/\Araw script #{tag} reset=#{code}\z/, from: from, timeout: 4)
          raw_call(peer["raw"], "ok", transport: transport, protocol: :connect)
          expect(stats(transport).first).to eq(1)
          bytes = +"".b
          while (chunk = exchange.read(64, timeout: 5))
            bytes << chunk
          end
          expect(bytes).to eq([0, 7].pack("CN") + MSG.encode(MSG.new(value: "reply")) + [2, 2, "{}"].pack("CNa*"))
        end
      end
    end

    # hyper's send side never learns a reset hidden behind unread response
    # DATA, so the write raises the generic phrase, which core keeps; the
    # reader of the exchange still gets the message, then the reset.
    it "reports a write that found a Connect reset behind unread DATA as stream closed" do
      closed = ["unavailable", "HTTP transport failed: stream closed"]
      error = error_of do
        core(peer["raw"], transport: hyper, protocol: :connect)
          .client_stream(HyperHelpers::RAW_CLIENT_STREAM, metadata: { "x-scenario" => "end-on-data:data-reset:8" },
                                                          timeout: 5) do |writer|
          loop { writer.send_message(MSG.new) }
        end
      end
      expect([error.code, error.message]).to eq(closed)
      connect_exchange("end-on-data:data-reset:8") do |exchange|
        error = error_of { loop { exchange.write([0, 0].pack("CN")) } }
        expect([error.code, error.message]).to eq(closed)
        exchange.response_head(timeout: 5)
        expect(exchange.read(64, timeout: 5)).to eq([0, 7].pack("CN") + MSG.encode(MSG.new(value: "reply")))
        error = error_of { exchange.read(64, timeout: 5) }
        expect([error.code, error.message, error.cause.reset_code]).to eq(["canceled", "HTTP/2 stream reset", 8])
      end
    end

    # A NO_ERROR reset before the response's end cuts it short, which
    # connect-go reports as internal, before the head or after it. Core reads
    # a unary body to its end before it checks the head.
    { "reset-before:0" => "before", "reset-after:0" => "after" }.each do |scenario, phase|
      it "reports a Connect unary NO_ERROR reset #{phase} the head as internal" do
        error = error_of { raw_call(peer["raw"], scenario, transport: hyper, protocol: :connect) }
        expect([error.code, error.message, error.cause&.reset_code]).to eq(["internal", "HTTP/2 stream reset", 0])
      end
    end

    # A NO_ERROR reset before the end-stream message truncates the stream,
    # which connect-go reports as internal.
    it "reports a Connect NO_ERROR reset after a message as internal" do
      received = []
      metadata = { "x-scenario" => "end-on-data:data-reset:0" }
      error = error_of do
        client = core(peer["raw"], transport: hyper, protocol: :connect)
        request = MSG.new(value: "x")
        client.server_stream(HyperHelpers::RAW_SERVER_STREAM, request, metadata: metadata, timeout: 5) do |reader|
          reader.each { |message| received << message.value }
        end
      end
      expect([received, error.code, error.message, error.cause&.reset_code])
        .to eq([["reply"], "internal", "HTTP/2 stream reset", 0])
    end
  end
end
