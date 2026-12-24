# frozen_string_literal: true

require_relative "support/http1_cancellation"

# A Falcon HTTP/1.1 client that leaves while its handler runs cancels the
# handler's Context, as Go's net/http cancels a request context.
RSpec.describe "Falcon HTTP/1.1 disconnect cancellation" do
  include HTTP1CancellationHelpers

  [false, true].product(%i[close reset], %i[unary watch web], %i[fixed chunked]).each do |secure, how, kind, framing|
    label = "#{kind} #{framing} over #{secure ? 'TLS' : 'TCP'}"
    it "cancels Context when the client #{how}s mid-call, #{label}" do
      reactor do |task|
        probe = cancellation_probe
        watchers = observe_watchers
        with_cancellation_host(probe, secure: secure) do |_host, peer|
          name = "hold-#{how}"
          peer.write(call_bytes(kind, name, framing: framing))
          expect(probe[:entered].dequeue).to eq(name)
          wait_state(task, watchers, :waiting)
          depart(peer, how)
          wait_event(task, probe, [:listener, name])
          expect(watchers.first.state).to eq(:signalled)
          expect(probe[:contexts][name].cancellation_reason).to eq(:canceled)
          probe[:release][name].enqueue(true)
          wait_until(task, "processing finished") { probe[:outcomes].size == 1 }
          expect(call_trace(probe, name)).to eq(cancelled_first(name))
          expect(probe[:outcomes].first.code).to eq("canceled")
          # Delivery is observed on its own, whether or not the late write
          # reached the departed client.
          wait_until(task, "delivery observed") { probe[:deliveries].size == 1 }
          expect(probe[:errors]).to eq([])
        end
      end
    end
  end

  %i[unary watch].product(%i[fixed chunked]).each do |kind, framing|
    it "cancels Context on a client half-close and still delivers the response, #{kind} #{framing}" do
      reactor do |task|
        probe = cancellation_probe
        watchers = observe_watchers
        with_cancellation_host(probe) do |_host, peer|
          peer.write(call_bytes(kind, "hold-half", framing: framing))
          expect(probe[:entered].dequeue).to eq("hold-half")
          wait_state(task, watchers, :waiting)
          depart(peer, :half_close)
          wait_event(task, probe, [:listener, "hold-half"])
          expect(watchers.first.cause).to be_nil
          probe[:release]["hold-half"].enqueue(true)
          status, fields = peer.head
          if kind == :unary
            expect(status).to eq(499)
            expect(fixed_body(peer, fields)).to include("canceled")
          else
            expect(status).to eq(200)
            expect(peer.body).to include("canceled")
          end
          wait_until(task, "processing and delivery") { probe[:outcomes].size == 1 && probe[:deliveries].size == 1 }
          expect(call_trace(probe, "hold-half")).to eq(cancelled_first("hold-half"))
          expect(probe[:outcomes].first.code).to eq("canceled")
          expect(probe[:deliveries]).to eq([:completed])
        end
      end
    end
  end

  it "cancels Context when a TLS client sends close_notify and keeps its TCP connection" do
    reactor do |task|
      probe = cancellation_probe
      watchers = observe_watchers
      with_cancellation_host(probe, secure: true) do |_host, peer|
        peer.write(call_bytes(:unary, "hold-notify"))
        expect(probe[:entered].dequeue).to eq("hold-notify")
        wait_state(task, watchers, :waiting)
        peer.socket.send(:stop)
        expect(peer.raw).not_to be_closed
        wait_event(task, probe, [:listener, "hold-notify"])
        # close_notify reads as EOF, as it does for Go's crypto/tls.
        expect(watchers.first.cause).to be_nil
        probe[:release]["hold-notify"].enqueue(true)
        wait_until(task, "processing finished") { probe[:outcomes].size == 1 }
        expect(call_trace(probe, "hold-notify")).to eq(cancelled_first("hold-notify"))
        expect(probe[:outcomes].first.code).to eq("canceled")
      end
    end
  end

  it "cancels Context when a TLS client's TCP connection ends without close_notify" do
    reactor do |task|
      probe = cancellation_probe
      watchers = observe_watchers
      with_cancellation_host(probe, secure: true) do |_host, peer|
        peer.write(call_bytes(:watch, "hold-fin"))
        expect(probe[:entered].dequeue).to eq("hold-fin")
        wait_state(task, watchers, :waiting)
        # A FIN under the TLS session. Closing the socket would send RST
        # instead, since the client never read its session tickets.
        peer.raw.shutdown(Socket::SHUT_WR)
        wait_event(task, probe, [:listener, "hold-fin"])
        # OpenSSL 3 reports a FIN without close_notify as an unexpected EOF.
        expect(watchers.first.cause).to be_a(OpenSSL::SSL::SSLError)
        probe[:release]["hold-fin"].enqueue(true)
        wait_until(task, "processing finished") { probe[:outcomes].size == 1 }
        expect(call_trace(probe, "hold-fin")).to eq(cancelled_first("hold-fin"))
        expect(probe[:outcomes].first.code).to eq("canceled")
      end
    end
  end

  # tcpi_snd_wnd, the window the peer last advertised (Linux 5.4 and later).
  def send_window(raw)
    info = raw.getsockopt(Socket::IPPROTO_TCP, Socket::TCP_INFO).data
    info.byteslice(228, 4)&.unpack1("L")
  end

  # The watcher's SSL_read and the connection task's SSL_write share one
  # SSLSocket across fibers, as the HTTP/2 hosts' reader and writer do. Ruby's
  # OpenSSL has no KeyUpdate call to make a real read return :wait_writable;
  # http1_watcher_spec.rb drives that direction through a stub socket. The
  # client's close_notify leaves the blocked write blocked, so only the
  # watcher can signal.
  it "signals from the watcher while a TLS response write is blocked on a client that stops reading" do
    skip "TCP_INFO send window is Linux-only" unless RUBY_PLATFORM.include?("linux") && defined?(Socket::TCP_INFO)

    reactor do |task|
      probe = cancellation_probe
      watchers = observe_watchers
      with_cancellation_host(probe, secure: true) do |host, peer|
        name = "hold-flood-#{'x' * 16_000}"
        peer.raw.setsockopt(Socket::SOL_SOCKET, Socket::SO_RCVBUF, 4096)
        peer.write(call_bytes(:watch, name))
        expect(probe[:entered].dequeue).to eq(name)
        wait_state(task, watchers, :waiting)
        resource = resources(host).first
        skip "TCP_INFO has no send window" unless send_window(resource.raw)
        resource.raw.setsockopt(Socket::SOL_SOCKET, Socket::SO_SNDBUF, 4096)
        writing = false
        allow(resource.socket).to receive(:wait_writable).and_wrap_original do |wait, *args|
          writing = true
          begin
            wait.call(*args)
          ensure
            writing = false
          end
        end
        probe[:release][name].enqueue(:flood)
        # The flag is visible here only while the SSLSocket write has
        # yielded, and with the client's window closed that write cannot
        # finish until the client reads.
        wait_observed(task, "the TLS write suspended on a closed window", ->(state) { state == [true, 0] },
                      within: 5) do
          [writing, send_window(resource.raw)]
        end
        expect(watchers.first.state).to eq(:waiting)
        depart(peer, :close_notify)
        # The message name is too long for wait_event to print.
        wait_observed(task, "the listener, with the watcher state", lambda(&:first)) do
          [probe[:events].include?([:listener, name]), watchers.first.state]
        end
        expect(watchers.first.state).to eq(:signalled)
        # close_notify reads as EOF.
        expect(watchers.first.cause).to be_nil
        expect(writing).to be(true)
        expect(probe[:contexts][name].cancellation_reason).to eq(:canceled)
        # The client leaves with unread data, so the blocked write fails and
        # the handler unwinds.
        peer.raw.close
        wait_until(task, "Watch unwound") { probe[:events].include?([:unwound, name, true]) }
        expect(call_trace(probe, name)).to eq(cancelled_first(name))
        wait_until(task, "processing and delivery") { probe[:outcomes].size == 1 && probe[:deliveries].size == 1 }
        expect(probe[:outcomes].first.code).to eq("canceled")
        expect(probe[:deliveries]).to eq([:aborted])
      end
    end
  end

  it "keeps waiting through expired socket timeouts, then cancels Context when the client closes" do
    reactor do |task|
      probe = cancellation_probe
      watchers = observe_watchers
      bound = ConnectRPC::Falcon::Endpoint.parse("http://127.0.0.1:0", timeout: 0.02).bound
      host = ConnectRPC::Falcon::Server.new(server: cancellation_server(probe), endpoint: bound)
      host.run
      peer = ConnectH1Wire.new("http://127.0.0.1:#{bound.sockets.first.local_address.ip_port}")
      peer.write(call_bytes(:unary, "hold-timeout"))
      expect(probe[:entered].dequeue).to eq("hold-timeout")
      expect(resources(host).first.raw.timeout).to eq(0.02)
      wait_observed(task, "two expired watcher waits", ->(expired) { expired.to_i >= 2 }) do
        watchers.first&.expired
      end
      expect(watchers.first.state).to eq(:waiting)
      depart(peer, :close)
      wait_event(task, probe, [:listener, "hold-timeout"])
      probe[:release]["hold-timeout"].enqueue(true)
      wait_until(task, "processing finished") { probe[:outcomes].size == 1 }
      expect(call_trace(probe, "hold-timeout")).to eq(cancelled_first("hold-timeout"))
      expect(probe[:outcomes].first.code).to eq("canceled")
    ensure
      peer&.close
      host&.close(grace: 0)
      bound&.close
    end
  end

  it "starts no watcher while a client stream's input is open, and waits once it reaches EOF" do
    reactor do |task|
      probe = cancellation_probe
      watchers = observe_watchers
      with_cancellation_host(probe) do |host, peer|
        peer.write(call_bytes(:collect, "a", framing: :chunked, finish: false))
        expect(probe[:entered].dequeue).to eq("collect")
        probe[:release]["collect"].enqueue(true)
        wait_event(task, probe, [:received, "a"])
        peer.write("#{envelope('b').bytesize.to_s(16)}\r\n#{envelope('b')}\r\n")
        wait_event(task, probe, [:received, "b"])
        expect(watchers).to eq([])
        expect(resources(host).first.processing?).to be(true)
        peer.write("0\r\n\r\n")
        expect(probe[:entered].dequeue).to eq("collect-eof")
        wait_state(task, watchers, :waiting)
        probe[:release]["collect-eof"].enqueue(true)
        expect(peer.head.first).to eq(200)
        expect(peer.body).to include("a,b")
        wait_until(task, "processing finished") { probe[:outcomes].size == 1 }
        expect(probe[:outcomes].first.code).to eq("OK")
        expect(watchers.map(&:state)).to eq([:stopped_complete])
        expect(probe[:contexts]["collect"]).not_to be_cancelled
      end
    end
  end

  it "starts no watcher for a Rack fallback request that registers no listener" do
    reactor do |task|
      probe = cancellation_probe
      watchers = observe_watchers
      entered = Async::Queue.new
      release = Async::Queue.new
      app = lambda do |_env|
        entered.enqueue(true)
        release.dequeue
        [200, { "content-length" => "2" }, ["ok"]]
      end
      with_cancellation_host(probe, rack_app: app) do |host, peer|
        peer.write("GET /fallback HTTP/1.1\r\nHost: localhost\r\n\r\n")
        entered.dequeue
        resource = resources(host).first
        # The fallback holds a token, but nothing listens on it.
        expect(resource.processing?).to be(true)
        expect(watchers).to eq([])
        release.enqueue(true)
        status, fields = peer.head
        expect([status, fixed_body(peer, fields)]).to eq([200, "ok"])
        # The next native RPC on the same connection is watched.
        peer.write(call_bytes(:unary, "plain"))
        status, fields = peer.head
        expect(status).to eq(200)
        expect(fixed_body(peer, fields)).to include("plain")
        wait_until(task, "RPC processing finished") { probe[:outcomes].size == 1 }
        expect(watchers.map(&:state)).to eq([:stopped_complete])
      ensure
        release&.enqueue(true)
      end
    end
  end
end
