# frozen_string_literal: true

require_relative "support/fallback_cancellation"

# Falcon's Rack fallback injects the request's token as
# env["connectrpc.cancellation"], which ConnectRPC::Rack passes to core. On
# HTTP/1.1 a fallback request is watched only once a listener registered on
# that token and its body reached EOF, so ordinary Rack requests pay nothing.
RSpec.describe "Falcon Rack fallback cancellation over HTTP/1.1" do
  include FallbackCancellationHelpers

  [[false, :close], [false, :reset], [true, :close]].each do |secure, how|
    it "cancels a ConnectRPC::Rack call when the client #{how}s mid-call over #{secure ? 'TLS' : 'TCP'}" do
      reactor do |task|
        probe = fallback_probe
        watchers = observe_watchers
        with_cancellation_host(probe, secure: secure, rack_app: fallback_app(probe)) do |_host, peer|
          name = "hold-#{how}"
          peer.write(hold_bytes(name))
          expect(probe[:entered].dequeue).to eq(name)
          wait_state(task, watchers, :waiting)
          depart(peer, how)
          wait_event(task, probe, [:listener, name])
          expect(watchers.map(&:state)).to eq([:signalled])
          expect(probe[:contexts][name].cancellation_reason).to eq(:canceled)
          probe[:release][name].enqueue(true)
          wait_until(task, "processing finished") { probe[:outcomes].size == 1 }
          expect(call_trace(probe, name)).to eq(cancelled_first(name))
          expect(probe[:outcomes].first.code).to eq("canceled")
          wait_until(task, "delivery observed") { probe[:deliveries].size == 1 }
          expect(probe[:errors]).to eq([])
        end
      end
    end
  end

  %i[fixed chunked].each do |framing|
    it "starts watching a call whose listener registered before its body ended only at body EOF, #{framing}" do
      reactor do |task|
        probe = fallback_probe
        watchers = observe_watchers
        with_cancellation_host(probe, rack_app: fallback_app(probe)) do |_host, peer|
          bytes = hold_bytes("hold-lazy", framing: framing)
          # A fixed body lacks its last byte; a chunked one its last chunk.
          tail = framing == :fixed ? 1 : 5
          peer.write(bytes.byteslice(0, bytes.bytesize - tail))
          # Core registers its listener on the token before its first read.
          wait_event(task, probe, [:reading])
          expect(probe[:tokens].size).to eq(1)
          expect(probe[:tokens].first).not_to be_nil
          expect(watchers).to eq([])
          peer.write(bytes.byteslice(bytes.bytesize - tail, tail))
          expect(probe[:entered].dequeue).to eq("hold-lazy")
          wait_state(task, watchers, :waiting)
          depart(peer, :close)
          wait_event(task, probe, [:listener, "hold-lazy"])
          expect(watchers.map(&:state)).to eq([:signalled])
          probe[:release]["hold-lazy"].enqueue(true)
          wait_until(task, "processing finished") { probe[:outcomes].size == 1 }
          expect(call_trace(probe, "hold-lazy")).to eq(cancelled_first("hold-lazy"))
          expect(probe[:outcomes].first.code).to eq("canceled")
        end
      end
    end
  end

  it "watches a fallback request only once it listens, and stops at completion without signalling" do
    reactor do |task|
      probe = fallback_probe
      watchers = observe_watchers
      tokens = {}
      entered = Async::Queue.new
      release = Async::Queue.new
      app = lambda do |env|
        route = env["PATH_INFO"]
        token = tokens[route] = env["connectrpc.cancellation"]
        if route == "/listen"
          token.on_cancel { probe[:events] << [:listener, route] }
          entered.enqueue(true)
          release.dequeue
        end
        [200, { "content-length" => "2" }, ["ok"]]
      end
      with_cancellation_host(probe, rack_app: app) do |host, peer|
        peer.write("GET /plain HTTP/1.1\r\nHost: localhost\r\n\r\n")
        status, fields = peer.head
        expect([status, fixed_body(peer, fields)]).to eq([200, "ok"])
        resource = resources(host).first
        expect(tokens["/plain"]).not_to be_nil
        expect(watchers).to eq([])
        peer.write("GET /listen HTTP/1.1\r\nHost: localhost\r\n\r\n")
        entered.dequeue
        # A request without a body is complete, so its listener starts it.
        wait_state(task, watchers, :waiting)
        release.enqueue(true)
        status, fields = peer.head
        expect([status, fixed_body(peer, fields)]).to eq([200, "ok"])
        expect(watchers.map(&:state)).to eq([:stopped_complete])
        peer.write("GET /after HTTP/1.1\r\nHost: localhost\r\n\r\n")
        status, fields = peer.head
        expect([status, fixed_body(peer, fields)]).to eq([200, "ok"])
        depart(peer, :close)
        wait_until(task, "connection retired") { resource.send(:retirement_completed?) }
        expect(watchers.map(&:state)).to eq([:stopped_complete])
        expect(tokens["/listen"]).not_to be_cancelled
        expect(probe[:events]).not_to include([:listener, "/listen"])
      ensure
        release&.enqueue(true)
      end
    end
  end

  # tcpi_state, the first TCP_INFO byte. Linux enters TCP_CLOSE (7) on RST.
  def tcp_state(raw) = raw.getsockopt(Socket::IPPROTO_TCP, Socket::TCP_INFO).data.unpack1("C")

  it "cancels the injected token before a failed 103 interim write reaches the Rack app" do
    skip "TCP_INFO socket state is Linux-only" unless RUBY_PLATFORM.include?("linux") && defined?(Socket::TCP_INFO)

    reactor do |task|
      probe = fallback_probe
      watchers = observe_watchers
      entered = Async::Queue.new
      release = Async::Queue.new
      app = lambda do |env|
        token = env["connectrpc.cancellation"]
        token.on_cancel { probe[:events] << [:listener] }
        entered.enqueue(true)
        release.dequeue
        begin
          env["protocol.http.request"].send_interim_response(103, { "link" => "</app.css>; rel=preload" })
          probe[:events] << [:interim_sent]
        rescue StandardError => e
          probe[:events] << [:interim_failed, token.cancelled?]
          probe[:interim_error] = e
        end
        [200, { "content-length" => "2" }, ["ok"]]
      end
      with_cancellation_host(probe, rack_app: app) do |host, peer|
        resource = resources(host).first
        peer.write("GET /early-hints HTTP/1.1\r\nHost: localhost\r\n\r\n")
        entered.dequeue
        wait_state(task, watchers, :waiting)
        # A pipelined byte stops the watcher, so only the write can notice.
        peer.write("P")
        wait_state(task, watchers, :stopped_pipelined)
        depart(peer, :reset)
        wait_observed(task, "server socket reset (TCP_INFO state 7)", ->(state) { state == 7 }) do
          tcp_state(resource.raw)
        end
        release.enqueue(true)
        wait_until(task, "interim write outcome; events #{probe[:events]}") do
          probe[:events].any? { |event| event[0].to_s.start_with?("interim") }
        end
        expect(probe[:events]).to eq([[:listener], [:interim_failed, true]])
        expect(ConnectRPC::Falcon.const_get(:HTTP1Resource).transport_error?(probe[:interim_error])).to be(true)
      ensure
        release&.enqueue(true)
      end
    end
  end

  it "keeps the outcome of a ConnectRPC::Rack body read that fails on a reset" do
    reactor do |task|
      probe = fallback_probe
      watchers = observe_watchers
      with_cancellation_host(probe, rack_app: fallback_app(probe)) do |_host, peer|
        bytes = hold_bytes("hold-read")
        peer.write(bytes.byteslice(0, bytes.bytesize - 1))
        wait_event(task, probe, [:reading])
        depart(peer, :reset)
        wait_until(task, "processing finished; events #{probe[:events]}") { probe[:outcomes].size == 1 }
        failed = probe[:events].select { |event| event[0] == :read_failed }
        expect(failed.map(&:last)).to eq([false])
        expect(probe[:outcomes].first.code).to eq("internal")
        expect(probe[:errors].map(&:class)).to eq([Protocol::HTTP::RemoteError])
        expect(probe[:tokens].first).not_to be_cancelled
        expect(watchers).to eq([])
      end
    end
  end
end
