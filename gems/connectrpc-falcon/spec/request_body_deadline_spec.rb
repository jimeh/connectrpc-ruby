# frozen_string_literal: true

require_relative "../../connectrpc-async/spec/support/keepalive_client"
require_relative "support/http1_helpers"

# `request_body_deadline` on HTTP/1.1, where it bounds the reads of a body.
# These run on real time: the deadline cuts off a real socket read. A trickle
# sends a byte every 10 ms, so no `request_body_timeout` ends it.
RSpec.describe "Falcon request body deadline" do
  include ConnectH1Helpers
  include KeepaliveClient

  let(:deadline) { 0.2 }
  let(:error_name) { "ConnectRPC::Async::Internal::RequestBodyTimeout" }

  def encoded(name) = AsyncHelpers::MESSAGE.encode(AsyncHelpers::MESSAGE.new(name: name))
  def echo = AsyncHelpers::ECHO::ECHO
  def unary_head(framing, **) = request_head(echo, framing, media: "application/proto", **)
  def admitted(host) = host.instance_variable_get(:@session).instance_variable_get(:@admitted)

  # Yields with a task that keeps the upload going, one byte at a time.
  def trickling(task, peer, framing)
    sender = task.async do
      loop do
        peer.write(upload("\0", framing))
        task.sleep(0.01)
      end
    rescue IOError, SystemCallError, OpenSSL::SSL::SSLError
      nil
    end
    yield
  ensure
    AsyncHelpers::INTERNAL.cancel(sender)
    AsyncHelpers::INTERNAL.join(sender)
  end

  def expect_at_deadline
    started = AsyncHelpers::INTERNAL.now
    yield.tap { expect(AsyncHelpers::INTERNAL.now - started).to be_between(deadline - 0.05, 1.5) }
  end

  def whole_call(peer, name = "whole")
    peer.write(unary_head(:fixed, length: encoded(name).bytesize) + encoded(name))
    status, headers = peer.head
    [status, peer.socket.read(Integer(headers["content-length"].first))]
  end

  def instrumentation(completions)
    observer = Object.new
    observer.define_singleton_method(:finished) { |completion| completions << completion }
    subscriber = Object.new
    subscriber.define_singleton_method(:start) { |_call| observer }
    ConnectRPC::Instrumentation.new(subscribers: [subscriber])
  end

  [false, true].product(%i[fixed chunked]).each do |secure, framing|
    it "answers a trickling unary call with canceled and frees its slot on #{secure ? 'TLS' : 'TCP'}/#{framing}" do
      reactor do |task|
        completions = []
        reported = []
        core = server(instrumentation: instrumentation(completions), on_error: ->(error) { reported << error })
        with_host(core, secure, max_requests: 1, request_body_deadline: deadline) do |host, peer, origin|
          status, headers, body = expect_at_deadline do
            peer.write(unary_head(framing))
            trickling(task, peer, framing) do
              status, headers = task.with_timeout(5) { peer.head }
              [status, headers, peer.socket.read(Integer(headers["content-length"].first))]
            end
          end
          expect([status, headers["connection"]]).to eq([499, ["close"]])
          expect(body).to include('"code":"canceled"')
          wait_until(task, "admission released") { admitted(host).empty? }
          outcome = completions.first.outcome
          expect([outcome.code, outcome.error.class.name, outcome.error.message])
            .to eq(["canceled", error_name, "HTTP/1.1 request body did not end within request_body_deadline"])
          expect(reported).to eq([])
          other = ConnectH1Wire.new(origin, context: secure ? tls_context : nil)
          expect(whole_call(other)).to eq([200, encoded("whole")])
        ensure
          other&.close
        end
      end
    end
  end

  { "a gRPC-Web unary call" => ["application/grpc-web+proto", "grpc-status: 1\r\n"],
    "a Connect server stream" => ["application/connect+proto", '"code":"canceled"'] }.each do |name, (media, error)|
    it "answers #{name} with canceled" do
      reactor do |task|
        core = target({ methods.first.path => ->(*) {} }, protocol: %i[connect grpc_web])
        with_host(core, false, request_body_deadline: deadline) do |_host, peer|
          expect_at_deadline do
            peer.write(request_head(methods.first, :chunked, media: media))
            peer.write(upload([0, 1000].pack("CN"), :chunked))
            trickling(task, peer, :chunked) do
              status, headers = task.with_timeout(5) { peer.head }
              expect([status, headers["connection"]]).to eq([200, ["close"]])
              expect(peer.body).to include(error)
            end
          end
        end
      end
    end
  end

  # Core answers before it read the whole body, and the rest is read first.
  { "a Connect unary" => ["application/proto", 429, "resource_exhausted"],
    "a gRPC-Web" => ["application/grpc-web+proto", 200, "grpc-status: 8\r\n"] }.each do |name, (media, code, error)|
    it "bounds the unread remainder of #{name} rejection, which is still delivered" do
      reactor do |task|
        core = server(request_limit: 100, protocol: %i[connect grpc_web])
        with_host(core, false, request_body_deadline: deadline) do |_host, peer|
          expect_at_deadline do
            peer.write(request_head(echo, :fixed, media: media))
            peer.write([0, 1000].pack("CN"))
            peer.write("x" * 200)
            trickling(task, peer, :fixed) do
              status, headers = task.with_timeout(5) { peer.head }
              expect([status, headers["connection"]]).to eq([code, ["close"]])
              body = code == 200 ? peer.body : peer.socket.read(Integer(headers["content-length"].first))
              expect(body).to include(error)
            end
          end
        end
      end
    end
  end

  it "answers 503 within the deadline when a streaming upload trickles at full admission" do
    reactor do |task|
      entered = Async::Queue.new
      release = Async::Queue.new
      handler = lambda do |*|
        entered.enqueue(true)
        release.dequeue
        nil
      end
      with_host(target({ methods.first.path => handler }), false,
                max_requests: 1, request_body_deadline: deadline) do |_host, holder, origin|
        bytes = frame("holder")
        holder.write(request_head(methods.first, :fixed, length: bytes.bytesize) + bytes)
        entered.dequeue
        peer = ConnectH1Wire.new(origin)
        expect_at_deadline do
          peer.write(request_head(methods.first, :chunked))
          trickling(task, peer, :chunked) do
            status, headers = task.with_timeout(5) { peer.head }
            expect([status, headers["connection"]]).to eq([503, ["close"]])
          end
        end
      ensure
        release.enqueue(true)
        peer&.close
      end
    end
  end

  it "leaves uploads that end in time and their connection alone" do
    reactor do |task|
      # Long enough that a busy machine cannot make an upload late.
      ample = 1.5
      with_host(server, false, request_body_deadline: ample) do |_host, peer|
        # The second request would be late if the first one's deadline applied.
        [ample, 0].each do |pause|
          bytes = encoded("paused")
          peer.write(unary_head(:chunked) + upload(bytes.byteslice(0, 2), :chunked))
          task.sleep(0.05)
          peer.write(upload(bytes.byteslice(2..), :chunked, finish: true))
          status, headers = task.with_timeout(5) { peer.head }
          expect([status, headers["connection"]]).to eq([200, []])
          expect(peer.socket.read(bytes.bytesize)).to eq(bytes)
          task.sleep(pause)
        end
        expect(whole_call(peer)).to eq([200, encoded("whole")])
      end
    end
  end

  it "never bounds a client stream's input" do
    reactor do |task|
      _, collect, = methods
      core = target({ collect.path => ->(reader, _context) { reader.receive } })
      with_host(core, false, request_body_deadline: deadline) do |_host, peer|
        peer.write(request_head(collect, :chunked))
        # The stimulus: the first message comes after the whole deadline.
        task.sleep(deadline + 0.1)
        peer.write(upload(frame("late"), :chunked, finish: true))
        expect(task.with_timeout(5) { peer.head }.first).to eq(200)
        expect(peer.body).to include("late")
      end
    end
  end

  it "raises from a Rack fallback's read, whose response and token stay its own" do
    reactor do |task|
      seen = []
      rack = lambda do |env|
        env.fetch("rack.input").read
      rescue IOError => e
        seen << e.class.name << env.fetch("connectrpc.cancellation").cancelled?
        [408, { "content-length" => "4" }, ["late"]]
      end
      with_host(server, false, rack_app: rack, request_body_deadline: deadline) do |_host, peer|
        expect_at_deadline do
          peer.write("POST /upload HTTP/1.1\r\nHost: localhost\r\nTransfer-Encoding: chunked\r\n\r\n")
          trickling(task, peer, :chunked) do
            status, headers = task.with_timeout(5) { peer.head }
            expect([status, headers["connection"]]).to eq([408, ["close"]])
          end
        end
        expect(seen).to eq([error_name, false])
      end
    end
  end

  it "lets a fallback read the end of a body that arrived in time after the deadline" do
    reactor do |task|
      seen = []
      rack = lambda do |env|
        input = env.fetch("rack.input")
        seen << input.read(2)
        # The stimulus: nothing read the end of the body before the deadline.
        task.sleep(deadline + 0.05)
        seen << input.read
        [200, {}, []]
      end
      with_host(server, false, rack_app: rack, request_body_deadline: deadline) do |_host, peer|
        peer.write("POST /upload HTTP/1.1\r\nHost: localhost\r\nContent-Length: 2\r\n\r\nab")
        expect(task.with_timeout(5) { peer.head }.first).to eq(200)
        expect(seen).to eq(["ab", ""])
      end
    end
  end

  # No Async task runs there, so nothing can interrupt a read in progress.
  it "bounds an application thread's reads between them" do
    reactor do |task|
      seen = []
      rack = lambda do |env|
        input = env.fetch("rack.input")
        read = lambda do
          input.read(2)
        rescue IOError => e
          e.class.name
        end
        seen << Thread.new(&read).value
        task.sleep(deadline + 0.05)
        seen << Thread.new(&read).value
        [200, {}, []]
      end
      with_host(server, false, rack_app: rack, request_body_deadline: deadline) do |_host, peer|
        peer.write("POST /upload HTTP/1.1\r\nHost: localhost\r\nContent-Length: 1000\r\n\r\nab")
        expect(task.with_timeout(5) { peer.head }.first).to eq(200)
        expect(seen).to eq(["ab", error_name])
      end
    end
  end

  it "ends the connection of a fallback that left a trickling body unread" do
    reactor do |task|
      registry = Async::Utilization::Registry.new
      with_host(server, false, rack_app: ->(_env) { [200, { "content-length" => "2" }, ["ok"]] },
                               utilization_registry: registry, request_body_deadline: deadline) do |host, peer|
        expect_at_deadline do
          peer.write("POST /upload HTTP/1.1\r\nHost: localhost\r\nTransfer-Encoding: chunked\r\n\r\n")
          trickling(task, peer, :chunked) do
            expect(task.with_timeout(5) { peer.head }.first).to eq(200)
            wait_until(task, "slot freed") { admitted(host).empty? }
            wait_until(task, "connection ended") { registry.metric(:connections_active).value.zero? }
          end
        end
      end
    end
  end

  it "bounds HTTP/2 bodies too" do
    reactor do |task|
      falcon(request_body_deadline: 0.05, request_body_timeout: nil) do |_host, origin|
        client = keepalive_client(task, URI(origin).port)
        id = client.connection.next_stream_id
        raw_headers(client, id, request_headers(echo.path))
        wait_until(task, "CANCEL") { client.wire.resets[id] == KeepaliveClient::CANCEL }
      ensure
        close_keepalive_client(client)
      end
    end
  end

  it "rejects anything but finite positive seconds" do
    reactor do
      expect { falcon(request_body_deadline: 0) { nil } }
        .to raise_error(ArgumentError, "request_body_deadline must be finite positive seconds")
    end
  end
end
