# frozen_string_literal: true

require "connectrpc/rack"
require "openssl"
require "puma"
require "puma/server"
require "puma/minissl"
require "socket"
require "tmpdir"
require_relative "../../../examples/echo_schema"

# Specs build the middleware with MANUAL, an interval its thread never reaches
# during a run, and drive sweeps through the private poll seam, which returns
# the number of predicates it called. Examples that need the real thread use a
# short interval of their own.
module PumaDisconnectHarness
  MANUAL = 3600
  # TIME_WAIT, CLOSE, CLOSE_WAIT, LAST_ACK and CLOSING, as Puma reads them.
  CLOSED_TCP_STATES = [6, 7, 8, 9, 11].freeze
  ESTABLISHED = 1
  LINUX_TCP = RUBY_PLATFORM.include?("linux") && Socket.const_defined?(:TCP_INFO)
  THREAD_NAME = "connectrpc-puma-disconnect"

  # An in-process Puma server on an ephemeral loopback port or a UNIX socket.
  class Host
    attr_reader :port, :path

    def initialize(app, listener, ssl_context: nil, directory: nil)
      @server = Puma::Server.new(app, nil, min_threads: 0, max_threads: 4, log_writer: Puma::LogWriter.strings)
      case listener
      when :tcp then @port = @server.add_tcp_listener("127.0.0.1", 0).addr[1]
      when :ssl then @port = @server.add_ssl_listener("127.0.0.1", 0, ssl_context).addr[1]
      when :unix
        @path = File.join(directory, "puma.sock")
        @server.add_unix_listener(@path)
      end
      @server.run
    end

    def stop = @server.stop(true)
  end

  def self.certificate
    @certificate ||= begin
      key = OpenSSL::PKey::RSA.new(2048)
      name = OpenSSL::X509::Name.parse("/CN=localhost")
      cert = OpenSSL::X509::Certificate.new
      cert.version = 2
      cert.serial = 1
      cert.subject = name
      cert.issuer = name
      cert.public_key = key
      cert.not_before = Time.now - 60
      cert.not_after = Time.now + 3600
      cert.sign(key, OpenSSL::Digest.new("SHA256"))
      [key, cert]
    end
  end

  def monotonic = Process.clock_gettime(Process::CLOCK_MONOTONIC)

  # Polls until the block returns [true, observed]; reports the last observed
  # state on timeout.
  def eventually(label, within: 5)
    deadline = monotonic + within
    loop do
      met, observed = yield
      return observed if met
      raise "Timed out waiting for #{label}; last observed: #{observed.inspect}" if monotonic > deadline

      sleep 0.001
    end
  end

  def take(queue, label, within: 5)
    value = queue.pop(timeout: within)
    raise "Timed out waiting for #{label}" if value.nil?

    value
  end

  # Joins a thread that may be blocked on a gate, under a bounded deadline, so
  # a deadlock fails the example instead of hanging the suite. A thread that
  # raised re-raises here.
  def joined(thread, label, within: 5)
    raise "Timed out waiting for #{label}; status: #{thread.status.inspect}" unless thread.join(within)

    thread
  end

  def tick(middleware = self.middleware) = middleware.send(:poll)

  # Ticks until a Context or token observes cancellation.
  def tick_until_cancelled(observer, middleware = self.middleware)
    eventually("cancellation") do
      polled = tick(middleware)
      [observer.cancelled?, { polled: polled, cancelled: observer.cancelled? }]
    end
  end

  def tcp_state(io)
    io.getsockopt(Socket::IPPROTO_TCP, Socket::TCP_INFO).data.unpack1("C")
  rescue IOError, SystemCallError
    :closed
  end

  def readable?(io) = !io.wait_readable(0).nil?

  def rpc_bytes(name = "hello")
    body = EchoExample::BINDING.encode(EchoExample::Message.new(name: name), type: EchoExample::Message, codec: :proto)
    head = "POST #{EchoExample::ECHO.path} HTTP/1.1\r\nHost: localhost\r\nContent-Type: application/proto\r\n" \
           "Content-Length: #{body.bytesize}\r\n\r\n"
    head.b + body
  end

  # Reads one content-length framed response from a keep-alive connection.
  def read_response(io, within: 5)
    buffer = +"".b
    deadline = monotonic + within
    loop do
      head, rest = buffer.split("\r\n\r\n", 2)
      if rest
        length = head[/^content-length:\s*(\d+)/i, 1].to_i
        return [head[%r{\AHTTP/1\.1 (\d+)}, 1].to_i, rest.byteslice(0, length)] if rest.bytesize >= length
      end
      remaining = deadline - monotonic
      raise "Timed out reading a response; read #{buffer.inspect}" unless remaining.positive? &&
                                                                          io.wait_readable(remaining)

      buffer << io.readpartial(4096)
    end
  end

  def read_to_eof(io, within: 5)
    bytes = +"".b
    deadline = monotonic + within
    loop do
      remaining = deadline - monotonic
      raise "Timed out waiting for EOF; read #{bytes.inspect}" unless remaining.positive? &&
                                                                      io.wait_readable(remaining)

      bytes << io.readpartial(4096)
    rescue EOFError
      return bytes
    end
  end

  def poller_threads = Thread.list.count { |thread| thread.name == THREAD_NAME && thread.alive? }
end

RSpec.describe ConnectRPC::Rack::PumaDisconnect do
  include PumaDisconnectHarness

  let(:key) { "connectrpc.cancellation" }
  let(:events) { Thread::Queue.new }
  let(:started) { Thread::Queue.new }
  let(:release) { Thread::Queue.new }
  let(:unwound) { Thread::Queue.new }
  let(:outcomes) { Thread::Queue.new }
  let(:envs) { Thread::Queue.new }
  let(:hosts) { [] }
  let(:clients) { [] }
  let(:gates) { [] }
  let(:handler) do
    lambda do |request, context|
      context.on_cancel { events << :listener }
      started << context
      release.pop
      unwound << context.cancelled?
      request
    end
  end
  let(:rpc_server) do
    observer = Object.new
    observer.define_singleton_method(:start) { |_call| observer }
    recorded = outcomes
    observer.define_singleton_method(:processing_finished) { |outcome| recorded << outcome.code }
    ConnectRPC::Server.new(services: [EchoExample::SERVICE], binding: EchoExample::BINDING,
                           handlers: { EchoExample::ECHO.path => handler },
                           instrumentation: ConnectRPC::Instrumentation.new(subscribers: [observer]))
  end
  let(:interval) { PumaDisconnectHarness::MANUAL }
  let(:middleware) do
    rack = ConnectRPC::Rack.new(server: rpc_server)
    seen = envs
    described_class.new(lambda { |env|
      seen << env
      rack.call(env)
    }, interval: interval)
  end

  after do
    release.close
    gates.each(&:close)
    clients.each { |client| client.close unless client.closed? }
    hosts.each(&:stop)
  end

  # A queue that blocks a thread until the example opens it; the after hook
  # closes it, so a failed example leaves no thread waiting.
  def gate_queue = Thread::Queue.new.tap { |queue| gates << queue }

  def serve(listener = :tcp, **)
    PumaDisconnectHarness::Host.new(middleware, listener, **).tap { |host| hosts << host }
  end

  def connect(host)
    TCPSocket.new("127.0.0.1", host.port).tap { |client| clients << client }
  end

  # Sends one RPC and returns its env and Context once the handler holds it.
  def hold(client, payload = rpc_bytes)
    client.write(payload)
    [take(envs, "the request env"), take(started, "the handler")]
  end

  describe "under real Puma over TCP" do
    before { skip "Puma's predicate needs Linux TCP_INFO" unless PumaDisconnectHarness::LINUX_TCP }

    it "cancels a held call when its client half-closes, and Puma writes no response" do
      client = connect(serve)
      _env, context = hold(client)
      expect(tick).to eq(1)
      expect(context).not_to be_cancelled

      client.shutdown(Socket::SHUT_WR)
      tick_until_cancelled(context)
      expect(take(events, "the listener")).to eq(:listener)
      release << true
      expect(take(unwound, "the handler's unwind")).to be(true)
      expect(take(outcomes, "the processing outcome")).to eq("canceled")
      expect(read_to_eof(client)).to eq("")
    end

    it "cancels a held call when its client closes the socket" do
      client = connect(serve)
      _env, context = hold(client)
      client.close
      tick_until_cancelled(context)
      expect(take(events, "the listener")).to eq(:listener)
      release << true
      expect(take(unwound, "the handler's unwind")).to be(true)
      expect(take(outcomes, "the processing outcome")).to eq("canceled")
    end

    it "cancels a held call when its client resets the connection" do
      client = connect(serve)
      _env, context = hold(client)
      client.setsockopt(Socket::SOL_SOCKET, Socket::SO_LINGER, [1, 0].pack("ii"))
      client.close
      tick_until_cancelled(context)
      expect(take(events, "the listener")).to eq(:listener)
      release << true
      expect(take(unwound, "the handler's unwind")).to be(true)
      expect(take(outcomes, "the processing outcome")).to eq("canceled")
    end

    it "unenrols before Puma writes the response, keeping Puma's closed-socket checks on" do
      host = serve
      client = connect(host)
      env, = hold(client)
      token = env.fetch(key)
      expect(tick).to eq(1)
      release << true
      expect(read_response(client).first).to eq(200)
      expect(tick).to eq(0)

      server_io = env.fetch("puma.socket").to_io
      client.close
      eventually("the server-side socket to close") do
        state = tcp_state(server_io)
        [state == :closed || PumaDisconnectHarness::CLOSED_TCP_STATES.include?(state), state]
      end
      expect(tick).to eq(0)
      expect(token).not_to be_cancelled
      expect(take(outcomes, "the first outcome")).to eq("OK")

      fresh = connect(host)
      _fresh_env, fresh_context = hold(fresh)
      fresh.shutdown(Socket::SHUT_WR)
      tick_until_cancelled(fresh_context)
      release << true
      expect(take(outcomes, "the fresh outcome")).to eq("canceled")
    end

    it "cancels the second call on a keep-alive connection after the first completed" do
      client = connect(serve)
      hold(client)
      release << true
      expect(read_response(client).first).to eq(200)
      expect(take(outcomes, "the first outcome")).to eq("OK")

      _env, context = hold(client)
      client.shutdown(Socket::SHUT_WR)
      tick_until_cancelled(context)
      release << true
      expect(take(outcomes, "the second outcome")).to eq("canceled")
    end

    context "with the real poller thread" do
      let(:interval) { 0.01 }

      it "cancels a held call after its client closes without manual ticks" do
        client = connect(serve)
        _env, context = hold(client)
        client.close
        expect(take(events, "the listener")).to eq(:listener)
        expect(context).to be_cancelled
        expect(context.cancellation_reason).to eq(:canceled)
        release << true
        expect(take(outcomes, "the processing outcome")).to eq("canceled")
      end
    end
  end

  describe "under real Puma over TLS" do
    before { skip "Puma's predicate needs Linux TCP_INFO" unless PumaDisconnectHarness::LINUX_TCP }

    let(:host) do
      key, cert = PumaDisconnectHarness.certificate
      context = Puma::MiniSSL::Context.new
      context.key_pem = key.to_pem
      context.cert_pem = cert.to_pem
      context.verify_mode = Puma::MiniSSL::VERIFY_NONE
      serve(:ssl, ssl_context: context)
    end

    def tls(host)
      tcp = connect(host)
      context = OpenSSL::SSL::SSLContext.new
      context.verify_mode = OpenSSL::SSL::VERIFY_NONE
      ssl = OpenSSL::SSL::SSLSocket.new(tcp, context)
      ssl.connect
      [tcp, ssl]
    end

    it "cancels a held call when its client closes TLS and TCP" do
      _tcp, ssl = tls(host)
      ssl.sync_close = true
      _env, context = hold(ssl)
      ssl.close
      tick_until_cancelled(context)
      expect(take(events, "the listener")).to eq(:listener)
      release << true
      expect(take(outcomes, "the processing outcome")).to eq("canceled")
    end

    it "does not cancel on a close_notify that leaves TCP open" do
      tcp, ssl = tls(host)
      env, context = hold(ssl)
      ssl.sync_close = false
      ssl.sysclose
      server_io = env.fetch("puma.socket").to_io
      eventually("the server to see the alert on an established connection") do
        state = tcp_state(server_io)
        [readable?(server_io) && state == PumaDisconnectHarness::ESTABLISHED, state]
      end
      expect(tick).to eq(1)
      expect(context).not_to be_cancelled
      expect(env.fetch(key)).not_to be_cancelled
      release << true
      expect(take(unwound, "the handler's unwind")).to be(false)
      expect(take(outcomes, "the processing outcome")).to eq("OK")
      expect(tcp).not_to be_closed
    end
  end

  describe "under real Puma over a UNIX socket" do
    around do |example|
      Dir.mktmpdir("connectrpc-puma-") do |directory|
        @directory = directory
        example.run
      end
    end

    it "does not cancel after the peer closes, because the predicate sees TCP only" do
      host = serve(:unix, directory: @directory)
      client = UNIXSocket.new(host.path)
      clients << client
      env, context = hold(client)
      server_io = env.fetch("puma.socket")
      client.close
      eventually("the server socket to see the peer close") { [readable?(server_io), :unreadable] }
      expect(tick).to eq(1)
      expect(context).not_to be_cancelled
      release << true
      expect(take(unwound, "the handler's unwind")).to be(false)
      expect(take(outcomes, "the processing outcome")).to eq("OK")
    end
  end

  describe "without a socket" do
    # A Puma-like env whose predicate the spec controls.
    def puma_env(predicate = -> { false }, **extra)
      { "REQUEST_METHOD" => "POST", "PATH_INFO" => "/", "puma.connection_closed?" => predicate }.merge(extra)
    end

    def call_in_thread(middleware, env)
      Thread.new { middleware.call(env) }.tap { |thread| thread.report_on_exception = false }
    end

    it "passes env through untouched without Puma's predicate" do
      received = nil
      app = lambda { |env|
        received = env
        [204, {}, []]
      }
      env = { "REQUEST_METHOD" => "GET", "PATH_INFO" => "/" }
      expect(described_class.new(app).call(env)).to eq([204, {}, []])
      expect(received).to equal(env)
      expect(env).not_to have_key(key)

      env = { "puma.connection_closed?" => true }
      described_class.new(app).call(env)
      expect(env).not_to have_key(key)
    end

    it "keeps an existing token" do
      existing = ConnectRPC::CancellationSource.new.token
      received = nil
      env = puma_env(key => existing)
      described_class.new(lambda { |inner|
        received = inner[key]
        [204, {}, []]
      }).call(env)
      expect(received).to equal(existing)
      expect(env.fetch(key)).to equal(existing)
    end

    it "injects a token satisfying _Cancellation" do
      token = nil
      described_class.new(lambda { |env|
        token = env.fetch(key)
        [204, {}, []]
      }).call(puma_env)
      expect(token).not_to be_cancelled
      expect(token.reason).to be_nil
      expect { token.check! }.not_to raise_error
      expect(token.on_cancel { nil }).to be_a(ConnectRPC::CancellationRegistration)
    end

    it "starts no poller thread for a request that never listens" do
      before = poller_threads
      lazy = described_class.new(->(_env) { [204, {}, []] }, interval: 1799.25)
      lazy.call(puma_env)
      expect(poller_threads).to eq(before)

      listening = described_class.new(lambda { |env|
        env.fetch(key).on_cancel { nil }
        [204, {}, []]
      }, interval: 1799.25)
      listening.call(puma_env)
      expect(poller_threads).to eq(before + 1)
    end

    it "enrols on a registration from another thread, never after the call returned" do
      inside = nil
      token = nil
      middleware = nil
      app = lambda { |env|
        token = env.fetch(key)
        joined(Thread.new { token.on_cancel { nil } }, "the cross-thread registration")
        inside = tick(middleware)
        [204, {}, []]
      }
      middleware = described_class.new(app, interval: PumaDisconnectHarness::MANUAL)
      middleware.call(puma_env)
      expect(inside).to eq(1)
      expect(tick(middleware)).to eq(0)
      joined(Thread.new { token.on_cancel { nil } }, "the registration after return")
      expect(tick(middleware)).to eq(0)
    end

    it "unenrols when the app raises or throws" do
      raising = described_class.new(lambda { |env|
        env.fetch(key).on_cancel { nil }
        raise ArgumentError, "app failed"
      }, interval: PumaDisconnectHarness::MANUAL)
      expect { raising.call(puma_env) }.to raise_error(ArgumentError, "app failed")
      expect(tick(raising)).to eq(0)

      throwing = described_class.new(lambda { |env|
        env.fetch(key).on_cancel { nil }
        throw :halt
      }, interval: PumaDisconnectHarness::MANUAL)
      catch(:halt) { throwing.call(puma_env) }
      expect(tick(throwing)).to eq(0)
    end

    it "completes unenrolment when an interrupt lands while it waits for a running sweep" do
      predicate_entered = Thread::Queue.new
      predicate_release = gate_queue
      returning = Thread::Queue.new
      app_release = gate_queue
      gated = false
      # Blocks the first sweep only, so a later tick reports a leftover entry.
      predicate = lambda {
        unless gated
          gated = true
          predicate_entered << true
          predicate_release.pop
        end
        false
      }
      app = lambda { |env|
        env.fetch(key).on_cancel { nil }
        returning << :listening
        app_release.pop
        returning << :returning
        [204, {}, []]
      }
      middleware = described_class.new(app, interval: PumaDisconnectHarness::MANUAL)
      request = call_in_thread(middleware, puma_env(predicate))
      take(returning, "the app's listener")
      sweep = Thread.new { tick(middleware) }
      take(predicate_entered, "the sweep's predicate")
      app_release << true
      take(returning, "the app's return")
      eventually("the request thread to block on unenrolment") { [request.status == "sleep", request.status] }

      request.raise(Puma::ThreadPool::ForceShutdown, "force shutdown")
      predicate_release << true
      expect(joined(sweep, "the sweep").value).to eq(1)
      expect { joined(request, "the request") }.to raise_error(Puma::ThreadPool::ForceShutdown, "force shutdown")
      expect(tick(middleware)).to eq(0)
    end

    it "unenrols a token an interrupt hits after publication and before the app runs" do
      middleware = described_class.new(->(_env) { [204, {}, []] }, interval: PumaDisconnectHarness::MANUAL)
      spec = self
      enrolled = []
      # As soon as the token is published, another thread registers a listener
      # on it, which enrols it, and a third raises into the request thread as
      # Puma's force shutdown does.
      publishing = Class.new(Hash) do
        define_method(:[]=) do |name, value|
          super(name, value)
          return value unless name == "connectrpc.cancellation"

          request = Thread.current
          spec.joined(Thread.new { value.on_cancel { nil } }, "the registration at publication")
          enrolled << spec.tick(middleware)
          spec.joined(Thread.new { request.raise(Puma::ThreadPool::ForceShutdown, "force shutdown") }, "the raise")
          value
        end
      end
      env = publishing.new.merge!(puma_env)
      request = call_in_thread(middleware, env)
      expect { joined(request, "the request") }.to raise_error(Puma::ThreadPool::ForceShutdown, "force shutdown")
      expect(enrolled).to eq([1])
      expect(tick(middleware)).to eq(0)
    end

    it "unenrols a token whose publication raises after a listener enrolled it" do
      middleware = described_class.new(->(_env) { [204, {}, []] }, interval: PumaDisconnectHarness::MANUAL)
      spec = self
      enrolled = []
      # An env from upstream middleware whose setter lets a listener enrol the
      # token and then raises on the request's own thread.
      raising = Class.new(Hash) do
        define_method(:[]=) do |name, value|
          super(name, value)
          return value unless name == "connectrpc.cancellation"

          value.on_cancel { nil }
          enrolled << spec.tick(middleware)
          raise ArgumentError, "env setter failed"
        end
      end
      env = raising.new.merge!(puma_env)
      expect { middleware.call(env) }.to raise_error(ArgumentError, "env setter failed")
      expect(enrolled).to eq([1])
      expect(tick(middleware)).to eq(0)
    end

    it "parks the poller thread without a timer once the last request unenrols" do
      waits = Thread::Queue.new
      recording = Class.new(ConditionVariable) do
        define_method(:wait) do |mutex, timeout = nil|
          waits << (timeout ? :timed : :untimed)
          super(mutex, timeout)
        end
      end
      app_release = gate_queue
      app = lambda { |env|
        env.fetch(key).on_cancel { nil }
        app_release.pop
        [204, {}, []]
      }
      middleware = described_class.new(app, interval: 1799.875)
      middleware.instance_variable_get(:@poller).instance_variable_set(:@wake, recording.new)
      request = call_in_thread(middleware, puma_env)
      expect(take(waits, "the poller's timed wait")).to eq(:timed)

      app_release << true
      joined(request, "the request")
      after_unenrol = []
      loop do
        after_unenrol << waits.pop(timeout: 5)
        break if after_unenrol.last.nil? || after_unenrol.last == :untimed
      end
      expect(after_unenrol).to end_with(:untimed)
    end

    it "cancels every token a sweep closed when a listener raises a non-StandardError" do
      fatal = Class.new(Exception) # rubocop:disable Lint/InheritException
      closed = false
      tokens = Thread::Queue.new
      app_release = gate_queue
      app = lambda { |env|
        tokens << env.fetch(key)
        app_release.pop
        [204, {}, []]
      }
      middleware = described_class.new(app, interval: 0.004)
      poller = middleware.instance_variable_get(:@poller)
      requests = [call_in_thread(middleware, puma_env(-> { closed }))]
      first = take(tokens, "the first token")
      first.on_cancel do
        events << :first
        raise fatal, "listener failed"
      end
      requests << call_in_thread(middleware, puma_env(-> { closed }))
      second = take(tokens, "the second token")
      second.on_cancel { events << :second }
      thread = poller.instance_variable_get(:@thread)
      # A sweep holds this mutex while it calls predicates, so both report
      # closed in the same sweep.
      poller.instance_variable_get(:@mutex).synchronize { closed = true }

      eventually("both closed tokens to cancel") do
        [first.cancelled? && second.cancelled?, { first: first.cancelled?, second: second.cancelled? }]
      end
      expect(Array.new(2) { take(events, "a listener") }).to eq(%i[first second])
      expect(thread).to be_alive

      requests << call_in_thread(middleware, puma_env(-> { true }))
      take(tokens, "the later token").on_cancel { events << :later }
      expect(take(events, "the later listener")).to eq(:later)
      expect(poller.instance_variable_get(:@thread)).to equal(thread)
      3.times { app_release << true }
      requests.each { |request| joined(request, "a request") }
    end

    it "never enrols a token again once the poller or the call is done with it" do
      in_gap = Thread::Queue.new
      gate = gate_queue
      tokens = Thread::Queue.new
      app_release = gate_queue
      registrations = []
      app = lambda { |env|
        token = env.fetch(key)
        token.on_cancel { events << :first }
        removed = token.on_cancel { events << :removed }
        registrations << removed.unregister
        token.on_cancel { token.on_cancel { events << :nested } }
        tokens << token
        app_release.pop
        [204, {}, []]
      }
      middleware = described_class.new(app, interval: PumaDisconnectHarness::MANUAL)
      request = call_in_thread(middleware, puma_env(-> { true }))
      token = take(tokens, "the token")
      allow(token).to receive(:cancel).and_wrap_original do |original|
        in_gap << true
        gate.pop
        original.call
      end

      sweep = Thread.new { tick(middleware) }
      take(in_gap, "the sweep's cancel")
      joined(Thread.new { token.on_cancel { events << :gap } }, "the registration in the gap")
      expect(tick(middleware)).to eq(0)
      gate << true
      expect(joined(sweep, "the sweep").value).to eq(1)
      expect(token).to be_cancelled
      expect(tick(middleware)).to eq(0)
      observed = Array.new(3) { take(events, "the listeners") }
      expect(observed).to contain_exactly(:first, :nested, :gap)
      expect(events).to be_empty
      app_release << true
      joined(request, "the request")

      token.on_cancel { events << :retained }
      expect(tick(middleware)).to eq(0)
      expect(registrations).to eq([true])
    end

    it "drops a predicate that raises without a signal and keeps polling later enrolments" do
      tokens = Thread::Queue.new
      app_release = gate_queue
      app = lambda { |env|
        token = env.fetch(key)
        token.on_cancel { nil }
        tokens << token
        app_release.pop
        [204, {}, []]
      }
      middleware = described_class.new(app, interval: PumaDisconnectHarness::MANUAL)
      failing = call_in_thread(middleware, puma_env(-> { raise IOError, "predicate failed" }))
      token = take(tokens, "the failing token")
      expect(tick(middleware)).to eq(1)
      expect(tick(middleware)).to eq(0)
      expect(token).not_to be_cancelled

      later = call_in_thread(middleware, puma_env)
      take(tokens, "the later token")
      expect(tick(middleware)).to eq(1)
      2.times { app_release << true }
      [failing, later].each { |request| joined(request, "a request") }
    end

    it "keeps the poller thread alive after a predicate raises" do
      tokens = Thread::Queue.new
      app_release = gate_queue
      app = lambda { |env|
        token = env.fetch(key)
        token.on_cancel { nil }
        tokens << token
        app_release.pop
        [204, {}, []]
      }
      middleware = described_class.new(app, interval: 0.005)
      failing = call_in_thread(middleware, puma_env(-> { raise IOError, "predicate failed" }))
      take(tokens, "the failing token")
      closing = call_in_thread(middleware, puma_env(-> { true }))
      token = take(tokens, "the closing token")
      eventually("the poller thread's cancellation") { [token.cancelled?, token.cancelled?] }
      2.times { app_release << true }
      [failing, closing].each { |request| joined(request, "a request") }
    end

    it "shares one thread per interval across middleware instances" do
      tokens = Thread::Queue.new
      app_release = gate_queue
      app = lambda { |env|
        env.fetch(key).on_cancel { nil }
        tokens << env.fetch(key)
        app_release.pop
        [204, {}, []]
      }
      before = poller_threads
      first = described_class.new(app, interval: 1799.5)
      second = described_class.new(app, interval: 1799.5)
      other = described_class.new(app, interval: 1799.75)
      requests = [first, second].map { |middleware| call_in_thread(middleware, puma_env) }
      2.times { take(tokens, "a shared token") }
      expect(poller_threads).to eq(before + 1)
      expect(tick(first)).to eq(2)

      requests << call_in_thread(other, puma_env)
      take(tokens, "the other token")
      expect(poller_threads).to eq(before + 2)
      expect(tick(other)).to eq(1)
      3.times { app_release << true }
      requests.each { |request| joined(request, "a request") }
    end

    it "validates interval" do
      [0, -1, 0.0009, 3600.001, 3601, Float::INFINITY, Float::NAN, Float::MAX, 10**400, "1", Rational(1, 10),
       nil].each do |bad|
        expect { described_class.new(->(_env) {}, interval: bad) }.to raise_error(ArgumentError, /interval/)
      end
      [0.001, 3600, 1, 0.1].each do |good|
        expect { described_class.new(->(_env) {}, interval: good) }.not_to raise_error
      end
    end

    describe "across fork" do
      before { skip "fork needs a platform that supports it" unless Process.respond_to?(:fork) }

      # Runs in the child: a fresh request whose predicate reports closed must
      # cancel through the child's own poller thread.
      def child_cancels?(interval)
        cancelled = Thread::Queue.new
        probe = lambda { |env|
          env.fetch(key).on_cancel { cancelled << true }
          [cancelled.pop(timeout: 5) ? 204 : 500, {}, []]
        }
        described_class.new(probe, interval: interval).call(puma_env(-> { true })).first == 204
      end

      def reap(child)
        eventually("the child to exit") do
          reaped = Process.waitpid2(child, Process::WNOHANG)
          [reaped, reaped]
        end.last
      rescue StandardError
        Process.kill(:KILL, child)
        Process.wait(child)
        raise
      end

      # The parent holds a request enrolled with a predicate that writes the
      # calling pid to a pipe; the child must never call it. The parent's
      # first sweep blocks on the gate, which is open unless the fork must
      # happen while that sweep holds the poll mutex.
      def fork_scenario(interval, gate_parent_sweep:)
        reader, writer = IO.pipe
        parent = Process.pid
        report_closed = false
        gated = false
        entered = Thread::Queue.new
        gate = gate_queue
        gate << true unless gate_parent_sweep
        parent_predicate = lambda {
          writer.write("#{Process.pid}\n")
          unless gated || Process.pid != parent
            gated = true
            entered << true
            gate.pop
          end
          report_closed
        }
        tokens = Thread::Queue.new
        app_release = gate_queue
        app = lambda { |env|
          tokens << env.fetch(key)
          env.fetch(key).on_cancel { nil }
          app_release.pop
          [204, {}, []]
        }
        held = call_in_thread(described_class.new(app, interval: interval), puma_env(parent_predicate))
        parent_token = take(tokens, "the parent token")
        take(entered, "the parent's first sweep")

        child = fork do
          reader.close
          exit!(child_cancels?(interval) ? 0 : 1)
        end
        gate << true
        expect(reap(child).exitstatus).to eq(0)

        report_closed = true
        eventually("the parent's poller to cancel") { [parent_token.cancelled?, parent_token.cancelled?] }
        app_release << true
        joined(held, "the parent's request")
        writer.close
        expect(reader.read.split("\n").uniq).to eq([parent.to_s])
      ensure
        [reader, writer].each { |io| io.close unless io.closed? }
      end

      it "retires inherited enrolments and restarts the poller in the child" do
        fork_scenario(0.007, gate_parent_sweep: false)
      end

      it "recovers when the parent's sweep held the poll mutex at fork" do
        fork_scenario(0.006, gate_parent_sweep: true)
      end

      # Kernel#exit in a listener on the poller thread raises SystemExit there,
      # which Ruby re-raises in the main thread to end the process. The shared
      # thread's listener isolation must not swallow it. The child exits with
      # exit! so it skips the parent's at_exit hooks.
      it "lets a listener's exit end the process" do
        child = fork do
          release = Thread::Queue.new
          app = lambda { |env|
            env.fetch(key).on_cancel { exit(42) }
            release.pop(timeout: 3)
            [204, {}, []]
          }
          described_class.new(app, interval: 0.003).call(puma_env(-> { true }))
          exit!(0)
        rescue SystemExit => e
          exit!(e.status)
        end
        expect(reap(child).exitstatus).to eq(42)
      end
    end
  end
end
