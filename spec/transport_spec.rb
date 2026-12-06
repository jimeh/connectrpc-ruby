# frozen_string_literal: true

require "connectrpc/transports/net_http"
require_relative "support/socket_peer"

RSpec.describe ConnectRPC::Transports::NetHTTP do
  include SocketPeer

  let(:transport) { described_class.new }

  def owned_threads
    # Ruby 3.4 Net::HTTP lazily starts Timeout's process-wide service thread.
    # It is not a call-owned watchdog; every other new worker must disappear.
    Thread.list.reject { |thread| thread.name == "Timeout stdlib thread" }
  end

  it "sends actual GET without synthetic content headers or any body bytes" do
    observed = Queue.new
    peer = lambda do |socket|
      headers = read_request(socket)
      observed << headers
      socket.write("HTTP/1.1 200 OK\r\nContent-Type: application/proto\r\nContent-Length: 0\r\n\r\n")
      # The owned connection closes after response completion. Every byte after
      # the header terminator would be an unwanted request body.
      expect(socket.read).to eq("")
    end
    with_peer(peer) do |url|
      outgoing = ConnectRPC::TransportRequest.new(url: URI("#{url}/read?encoding=proto&message="), http_method: "GET",
                                                  headers: { "accept-encoding" => ["identity"] }, body: "",
                                                  response_limit: 100, deadline: ConnectRPC::Deadline.new(1))
      expect(transport.call(outgoing).status).to eq(200)
      headers = observed.pop(timeout: 1)
      expect(headers).to start_with("GET /read?encoding=proto&message= HTTP/1.1\r\n")
      expect(headers).not_to match(/^(?:Content-Type|Content-Encoding|Content-Length|Connect-Protocol-Version):/i)
    end
  end

  it "captures separate repeated raw fields and explicitly asks for identity" do
    observed = Queue.new
    peer = lambda do |socket|
      observed << read_request(socket)
      socket.write("HTTP/1.1 200 OK\r\nContent-Type: application/proto\r\nX-Repeat: one,two\r\nX-Repeat: three\r\n" \
                   "Trailer-X-End: a\r\nTrailer-X-End: b\r\nContent-Length: 2\r\n\r\nok")
      expect(socket.read).to eq("")
    end
    with_peer(peer) do |url|
      result = transport.call(transport_request(url))
      expect(result.body).to eq("ok")
      expect(result.headers["x-repeat"]).to eq(["one,two", "three"])
      expect(result.headers["trailer-x-end"]).to eq(%w[a b])
      expect(observed.pop(timeout: 1)).to include("Accept-Encoding: identity\r\n", "Connection: close\r\n")
    end
  end

  it "dispatches without a deadline/header/watchdog and closes its socket" do
    before = owned_threads
    expect(described_class::Watchdog).not_to receive(:new)
    peer = lambda do |socket|
      expect(read_request(socket).downcase).not_to include("connect-timeout-ms:")
      socket.write("HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok")
      expect(socket.read).to eq("")
    end
    with_peer(peer) do |url|
      request = transport_request(url)
      request.deadline = nil
      expect(transport.call(request).body).to eq("ok")
    end
    expect(owned_threads - before).to be_empty
    http = transport.send(:connection, URI("https://example.invalid"), nil)
    expect([http.open_timeout, http.read_timeout, http.write_timeout]).to eq([9_999_999.999] * 3)
  end

  it "allows sustained no-deadline progress beyond an independently capped native wait" do
    stub_const("ConnectRPC::Deadline::MAX_NATIVE_WAIT", 0.2)
    before = owned_threads
    peer = lambda do |socket|
      read_request(socket)
      socket.write("HTTP/1.1 200 OK\r\nContent-Length: 4\r\n\r\n")
      # Elapsed I/O progress is the behavior under test: each chunk arrives
      # before the native read cap, while the aggregate call outlasts it.
      4.times do
        raise "Client closed before the next body chunk" if socket.wait_readable(0.07)

        socket.write("x")
      end
      expect(socket.read).to eq("")
    end
    with_peer(peer) do |url|
      request = transport_request(url)
      request.deadline = nil
      expect(transport.call(request).body).to eq("xxxx")
    end
    expect(owned_threads - before).to be_empty
  end

  it "maps a native timeout without a logical deadline to unavailable and closes without retry" do
    stub_const("ConnectRPC::Deadline::MAX_NATIVE_WAIT", 0.05)
    before = owned_threads
    peer = lambda do |socket|
      read_request(socket)
      socket.write("HTTP/1.1 200 OK\r\nContent-Length: 10\r\n\r\nx")
      # The actual native read timeout is the behavior being measured. EOF
      # proves cleanup after the client has started receiving this body.
      expect(socket.read).to eq("")
    end
    with_peer(peer) do |url, listener|
      request = transport_request(url)
      request.deadline = nil
      expect { transport.call(request) }.to raise_error(ConnectRPC::Error) do |error|
        expect(error.code).to eq("unavailable")
      end
      expect(listener.wait_readable(0)).to be_nil
    end
    expect(owned_threads - before).to be_empty
  end

  ["Content-Length: 9\r\n", "Connection: close\r\n"].each do |header|
    it "bounds a no-deadline response with #{header.strip} and closes its socket" do
      before = owned_threads
      peer = lambda do |socket|
        read_request(socket)
        socket.write("HTTP/1.1 200 OK\r\n#{header}\r\noversized")
        expect(socket.read).to eq("")
      end
      with_peer(peer) do |url|
        request = transport_request(url, limit: 3)
        request.deadline = nil
        expect { transport.call(request) }.to raise_error(ConnectRPC::Error) do |error|
          expect(error.code).to eq("resource_exhausted")
        end
      end
      expect(owned_threads - before).to be_empty
    end
  end

  it "keeps TLS peer/hostname verification enabled, routes through a proxy env snapshot, and disables retries" do
    keys = %w[http_proxy https_proxy HTTP_PROXY HTTPS_PROXY no_proxy NO_PROXY]
    previous = keys.to_h { |key| [key, ENV.fetch(key, nil)] }
    begin
      keys.each { |key| ENV[key] = key.downcase == "no_proxy" ? "" : "http://hostile.invalid:1234" }
      environment = described_class.new
      direct = described_class.new(proxy: nil)
      # Transports without TLS options share the default context.
      context = described_class.const_get(:ClientTLS).default
      expect(environment.instance_variable_get(:@tls_context)).to be_nil
      expect([context.verify_mode, context.verify_hostname]).to eq([OpenSSL::SSL::VERIFY_PEER, true])
      expect(context.session_cache_mode).to eq(OpenSSL::SSL::SSLContext::SESSION_CACHE_OFF)
      expect(context.options & OpenSSL::SSL::OP_NO_TICKET).to eq(OpenSSL::SSL::OP_NO_TICKET)
      %w[http https].each do |scheme|
        url = URI("#{scheme}://example.invalid")
        http = environment.send(:connection, url, ConnectRPC::Deadline.new(1), environment.send(:proxy_for, url))
        if scheme == "http"
          expect([http.proxy?, http.proxy_address, http.proxy_port,
                  http.tunnel]).to eq([true, "hostile.invalid", 1234, nil])
        else
          expect([http.proxy?, http.tunnel.host, http.tunnel.port]).to eq([false, "hostile.invalid", 1234])
        end
        unproxied = direct.send(:connection, url, nil, direct.send(:proxy_for, url))
        expect([unproxied.proxy?, unproxied.tunnel]).to eq([false, nil])
        expect(http.max_retries).to eq(0)
        expect(http.ignore_eof).to be(false)
      end
    ensure
      previous.each { |key, value| value.nil? ? ENV.delete(key) : ENV[key] = value }
    end
  end

  it "recomputes the wire timeout after request preparation and connection from the original budget" do
    now = 0.0
    observed = Queue.new
    peer = lambda do |socket|
      observed << read_request(socket)
      socket.write("HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok")
      expect(socket.read).to eq("")
    end
    allow(transport).to receive(:outgoing_request).and_wrap_original do |original, request|
      outgoing = original.call(request)
      now += 0.25
      outgoing
    end
    allow(transport).to receive(:connection).and_wrap_original do |original, *args|
      http = original.call(*args)
      allow(http).to receive(:start).and_wrap_original do |start|
        start.call
        now += 0.5
        http
      end
      http
    end
    with_peer(peer) do |url|
      request = transport_request(url)
      request.headers["connect-timeout-ms"] = ["1000"]
      request.deadline = ConnectRPC::Deadline.new(1, clock: -> { now })
      expect(transport.call(request).body).to eq("ok")
      expect(observed.pop(timeout: 1)).to include("Connect-Timeout-Ms: 250\r\n")
    end
  end

  it "does not open a connection when synchronous request preparation consumes the budget" do
    now = 0.0
    request = transport_request("http://example.invalid")
    request.deadline = ConnectRPC::Deadline.new(1, clock: -> { now })
    allow(transport).to receive(:outgoing_request).and_wrap_original do |original, value|
      outgoing = original.call(value)
      now = 2.0
      outgoing
    end
    expect(transport).not_to receive(:connection)
    expect { transport.call(request) }.to raise_error(ConnectRPC::Error) { |error| expect(error.code).to eq("deadline_exceeded") }
  end

  [true, false].each do |expired|
    it "never reconnects or sends a POST after the owned socket closes before dispatch (expired=#{expired})" do
      now = 0.0
      closed = Queue.new
      peer = lambda do |socket|
        # Completion of this read proves the first connection was accepted,
        # closed, and carried no request before dispatch is allowed to resume.
        closed << socket.read
      end
      allow(transport).to receive(:connection).and_wrap_original do |original, *args|
        http = original.call(*args)
        allow(http).to receive(:request).and_wrap_original do |dispatch, *values, &block|
          if expired
            now = 1.0
          else
            http.instance_variable_get(:@socket).io.to_io.close
          end
          expect(closed.pop(timeout: 2)).to eq("")
          dispatch.call(*values, &block)
        end
        http
      end
      before = owned_threads
      with_peer(peer) do |url, listener|
        request = transport_request(url)
        request.deadline = ConnectRPC::Deadline.new(0.05, clock: -> { now })
        expect { transport.call(request) }.to raise_error(ConnectRPC::Error) do |error|
          expect(error.code).to eq(expired ? "deadline_exceeded" : "unavailable")
        end
        # The completed call is the ordering boundary. Any second TCP handshake
        # would already be queued even if its POST had no accepting peer.
        expect(listener.wait_readable(0)).to be_nil
      end
      expect(owned_threads - before).to be_empty
    end
  end

  [1e20, Float::MAX].each do |timeout|
    it "completes a real localhost call with finite timeout #{timeout} without leaking workers" do
      before = owned_threads
      peer = lambda do |socket|
        headers = socket.gets("\r\n\r\n")
        next unless headers

        expect(headers).to include("Connect-Timeout-Ms: 9999999999\r\n")
        socket.read(headers[/Content-Length: ([0-9]+)/i, 1].to_i)
        socket.write("HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok")
        expect(socket.read).to eq("")
      end
      with_peer(peer) do |url|
        expect(transport.call(transport_request(url, timeout: timeout)).body).to eq("ok")
      end
      expect(owned_threads - before).to be_empty
    end
  end

  it "rechecks logical expiry after each capped watchdog wait" do
    stub_const("ConnectRPC::Deadline::MAX_NATIVE_WAIT", 500)
    now = 0.0
    deadline = ConnectRPC::Deadline.new(600, clock: -> { now })
    closed = Queue.new
    owner = double("socket owner")
    condition = ConditionVariable.new
    allow(ConditionVariable).to receive(:new).and_return(condition)
    expect(condition).to receive(:wait).with(instance_of(Mutex), 500).ordered do
      now += 500
    end
    expect(condition).to receive(:wait).with(instance_of(Mutex), 100).ordered do
      now += 100
    end
    expect(owner).to receive(:close) do
      expect(deadline).to be_expired
      closed << true
    end
    watchdog = described_class::Watchdog.new(owner, deadline)
    expect(closed.pop(timeout: 1)).to be(true)
  ensure
    watchdog&.stop
  end

  [[30, 0.05, "unavailable", false], [0.05, 1, "deadline_exceeded", true]].each do |budget, cap, code, expired|
    it "reports #{code} when a native wait ends with logical expiry #{expired}" do
      stub_const("ConnectRPC::Deadline::MAX_NATIVE_WAIT", cap)
      progress = Queue.new
      peer = lambda do |socket|
        read_request(socket)
        socket.write("HTTP/1.1 200 OK\r\nContent-Length: 100\r\n\r\nx")
        progress << :body_started
        # The native read timeout and logical deadline are the elapsed I/O
        # behavior under test. Peer EOF proves closure after that boundary.
        expect(socket.read).to eq("")
      end
      before = owned_threads
      with_peer(peer) do |url, listener|
        request = transport_request(url, timeout: budget)
        expect { transport.call(request) }.to raise_error(ConnectRPC::Error) do |error|
          expect(error.code).to eq(code)
          expect(error.message).to eq(expired ? "Deadline exceeded" : "HTTP transport failed: timed out")
          expect(request.deadline.expired?).to eq(expired)
        end
        expect(progress.pop(timeout: 1)).to eq(:body_started)
        expect(listener.wait_readable(0)).to be_nil
      end
      expect(owned_threads - before).to be_empty
    end
  end

  it "closes and stops reading an unknown-length response at its byte limit" do
    peer = lambda do |socket|
      read_request(socket)
      socket.write("HTTP/1.1 200 OK\r\nContent-Type: application/proto\r\nConnection: close\r\n\r\noversized")
      expect(socket.read).to eq("")
    end
    with_peer(peer) do |url|
      expect { transport.call(transport_request(url, limit: 3)) }.to raise_error(ConnectRPC::Error) do |error|
        expect(error.code).to eq("resource_exhausted")
      end
    end
  end

  it "rejects truncated bodies and does not follow redirects" do
    ["HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nx",
     "HTTP/1.1 302 Found\r\nLocation: http://example.invalid\r\nContent-Length: 0\r\n\r\n"].each do |wire|
      peer = lambda do |socket|
        read_request(socket)
        socket.write(wire)
      end
      with_peer(peer) do |url|
        if wire.include?("302")
          expect(transport.call(transport_request(url)).status).to eq(302)
        else
          expect { transport.call(transport_request(url)) }.to raise_error(ConnectRPC::Error) do |error|
            expect(error.code).to eq("unavailable")
          end
        end
      end
    end
  end

  it "expires a stalled response body and closes its connection and watchdog" do
    progress = Queue.new
    peer = lambda do |socket|
      read_request(socket)
      socket.write("HTTP/1.1 200 OK\r\nContent-Length: 100\r\n\r\nx")
      progress << :body_started
      expect(socket.read).to eq("")
    end
    before = owned_threads
    with_peer(peer) do |url|
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      expect { transport.call(transport_request(url, timeout: 0.2)) }.to raise_error(ConnectRPC::Error) do |error|
        expect(error.code).to eq("deadline_exceeded")
      end
      expect(progress.pop(timeout: 1)).to eq(:body_started)
      expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to be < 1.0
    end
    expect(owned_threads - before).to be_empty
  end

  it "bounds aggregate response-header trickle under one deadline" do
    progress = Queue.new
    peer = lambda do |socket|
      read_request(socket)
      socket.write("HTTP/1.1 200 OK\r\n")
      progress << :headers_started
      # Elapsed time is the external I/O behavior under test. Readability here
      # detects client closure; its timeout paces real network header delivery.
      20.times do |index|
        break if socket.wait_readable(0.04)

        socket.write("X-Trickle-#{index}: value\r\n")
      end
      socket.write("Content-Length: 2\r\n\r\nok") unless socket.wait_readable(0)
      expect(socket.read).to eq("")
    end
    before = owned_threads
    with_peer(peer) do |url|
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      expect { transport.call(transport_request(url, timeout: 0.2)) }.to raise_error(ConnectRPC::Error) do |error|
        expect(error.code).to eq("deadline_exceeded")
      end
      expect(progress.pop(timeout: 1)).to eq(:headers_started)
      expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to be < 0.65
    end
    expect(owned_threads - before).to be_empty
  end

  it "bounds an outbound write blocked by a peer that has started reading" do
    progress = Queue.new
    release = Queue.new
    peer = lambda do |socket|
      socket.readpartial(1024)
      progress << :request_started
      raise "Client never released peer" unless release.pop(timeout: 3)

      socket.read
    end
    before = owned_threads
    begin
      with_peer(peer) do |url|
        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        expect do
          transport.call(transport_request(url, timeout: 0.2, body: "x" * (32 * 1024 * 1024)))
        end.to raise_error(ConnectRPC::Error) { |error| expect(error.code).to eq("deadline_exceeded") }
        expect(progress.pop(timeout: 1)).to eq(:request_started)
        expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to be < 1.0
        release << true
      end
    ensure
      release << true
    end
    expect(owned_threads - before).to be_empty
  end

  describe "classified connection failures" do
    def failure(url)
      transport.call(transport_request(url, timeout: 5))
      raise "Expected a transport failure"
    rescue ConnectRPC::Error => e
      e
    end

    def expect_failure(error, reason, cause)
      expect([error.code, error.message]).to eq(["unavailable", "HTTP transport failed: #{reason}"])
      expect(error.cause).to be_a(cause)
      expect(error.message).not_to include("127.0.0.1", ".invalid", "certificate", "SSL")
    end

    it "names a refused connection and keeps the original cause" do
      # Binding without listening reserves a port whose connections are refused.
      reserved = Socket.new(Socket::AF_INET, Socket::SOCK_STREAM, 0)
      reserved.bind(Socket.sockaddr_in(0, "127.0.0.1"))
      error = failure("http://127.0.0.1:#{reserved.local_address.ip_port}")
      expect_failure(error, "connection refused", Errno::ECONNREFUSED)
    ensure
      reserved&.close
    end

    it "names a failed name resolution" do
      expect_failure(failure("http://connectrpc-ruby-client-failure.invalid"), "name resolution failed", SocketError)
    end

    it "names an untrusted server certificate" do
      key = OpenSSL::PKey::EC.generate("prime256v1")
      certificate = OpenSSL::X509::Certificate.new
      certificate.version = 2
      certificate.serial = 1
      certificate.subject = certificate.issuer = OpenSSL::X509::Name.parse("/CN=untrusted")
      certificate.public_key = key
      certificate.not_before = Time.now - 60
      certificate.not_after = Time.now + 3600
      certificate.sign(key, "SHA256")
      context = OpenSSL::SSL::SSLContext.new
      context.add_certificate(certificate, key)
      listener = TCPServer.new("127.0.0.1", 0)
      worker = Thread.new do
        raw = listener.accept
        ssl = OpenSSL::SSL::SSLSocket.new(raw, context)
        ssl.sync_close = true
        ssl.accept
      rescue OpenSSL::SSL::SSLError, IOError, SystemCallError
        nil
      ensure
        raw&.close unless raw&.closed?
      end
      error = failure("https://127.0.0.1:#{listener.addr[1]}")
      expect_failure(error, "TLS verification failed", OpenSSL::SSL::SSLError)
      expect(worker.join(5)).to be(worker)
    ensure
      listener&.close
      worker&.kill
    end

    # Net::HTTP rejects a bare CR in a response header value with a plain
    # ArgumentError while it parses the head.
    it "names a bare CR in a response header value as a malformed response and records it" do
      recorded = Struct.new(:errors) { def record_failure(error) = errors << error }.new([])
      peer = lambda do |socket|
        read_request(socket)
        socket.write("HTTP/1.1 200 OK\r\nX-Bad: hunter2\rcanary\r\nContent-Length: 2\r\n\r\nok")
      end
      with_peer(peer) do |url|
        request = transport_request(url, timeout: 5)
        request.lifecycle = recorded
        expect { described_class.new(proxy: nil).call(request) }.to raise_error(ConnectRPC::Error) { |error|
          expect_failure(error, "malformed response", Net::HTTPBadResponse)
          expect(error.cause.cause).to be_a(ArgumentError)
          expect(recorded.errors).to eq([error.cause])
          causes = [error.cause, error.cause.cause]
          expect(causes.flat_map { [it.message, it.inspect] }.join).not_to include("hunter2", "canary")
        }
      end
    end
  end

  # Only an ArgumentError raised while the response head is parsed is a
  # malformed response; the connection's other ArgumentErrors stay as raised.
  describe "argument errors outside the response head" do
    def with_connection(url)
      uri = URI(url)
      http = described_class::Connection.new(uri.host, uri.port, nil, nil, nil, nil)
      http.socket_lifecycle = sockets = described_class::SocketLifecycle.new(nil)
      http.open_timeout = http.read_timeout = http.write_timeout = 5
      http.max_retries = 0
      http.start
      yield http
    ensure
      sockets&.retire
      http.finish if http&.started?
    end

    it "propagates one raised while the request is written" do
      with_peer(lambda(&:read)) do |url|
        with_connection(url) do |http|
          request = Net::HTTP::Post.new("/svc")
          # Net::HTTP refuses a body stream without a length when it writes it.
          request.body_stream = StringIO.new("body")
          expect { http.request(request) }.to raise_error(ArgumentError, /Content-Length not given/)
        end
      end
    end

    it "propagates one raised by the response block" do
      peer = lambda do |socket|
        read_request(socket)
        socket.write("HTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\n")
        socket.read
      end
      with_peer(peer) do |url|
        with_connection(url) do |http|
          expect { http.request(Net::HTTP::Post.new("/svc"), "body") { raise ArgumentError, "from the block" } }
            .to raise_error(ArgumentError, "from the block")
        end
      end
    end

    it "propagates a request header value with a bare CR from the call" do
      request = transport_request("http://127.0.0.1:9")
      request.headers = request.headers.merge("x-bad" => ["a\rb"])
      expect(Socket).not_to receive(:new)
      expect { described_class.new(proxy: nil).call(request) }
        .to raise_error(ArgumentError, "header field value cannot include CR/LF")
    end

    it "propagates one raised into the call while it waits for the response head" do
      application_timeout = Class.new(ArgumentError)
      received = Queue.new
      release = Queue.new
      peer = lambda do |socket|
        read_request(socket)
        received << true
        release.pop(timeout: 5)
      end
      with_peer(peer) do |url|
        call = Thread.new { described_class.new(proxy: nil).call(transport_request(url, timeout: 5)) }
        call.report_on_exception = false
        raise "Peer never received the request" unless received.pop(timeout: 5)

        # Once the request has arrived, a sleeping caller is waiting for the head.
        limit = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5
        Thread.pass until call.status == "sleep" || Process.clock_gettime(Process::CLOCK_MONOTONIC) > limit
        expect(call.status).to eq("sleep")
        call.raise(application_timeout, "application timeout")
        expect { call.value }.to raise_error(application_timeout, "application timeout")
      ensure
        release << true
      end
    end
  end
end
