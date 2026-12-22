# frozen_string_literal: true

require_relative "support/flush_hold"
require_relative "support/keepalive_client"

# A fallback response body closes once its stream has written END_STREAM, or
# with why the stream did not, so a body's close, such as protocol-rack's
# rack.response_finished callbacks, learns whether the client can have had the
# whole response. Its host admission slot is held until that close returns.
RSpec.describe "HTTP/2 fallback body close and END_STREAM" do
  include FlushHold

  def h2c(host)
    raw = IO::Endpoint.tcp("127.0.0.1", host.port).connect
    [raw, Async::HTTP::Protocol::HTTP2.client(raw)]
  end

  def page(path = "/page", body = nil)
    Protocol::HTTP::Request["GET", path, {}, body, scheme: "http", authority: "127.0.0.1"]
  end

  # The status and body of a GET on `connection`, or nil when it was refused.
  def admitted(connection, path)
    response = connection.call(page(path))
    [response.status, response.read]
  rescue Protocol::HTTP::RefusedError
    nil
  end

  # Records each close's error and announces it, then waits for `release`.
  def held_close(body, closes, closing, release)
    body.define_singleton_method(:close) do |error = nil|
      closes << error
      closing.enqueue(true)
      release.wait
      super(error)
    end
    body
  end

  def held_body(closes, closing, release)
    held_close(Protocol::HTTP::Body::Buffered.wrap(["page"]), closes, closing, release)
  end

  # Logs the class of the close's error, and then how that close, which waits
  # for `release`, ended.
  def logged_close(body, log, release)
    body.define_singleton_method(:close) do |error = nil|
      log << error.class.name
      release.wait
      log << :closed
      super(error)
    rescue Async::Cancel
      log << :cancelled
      raise
    end
    body
  end

  # A HEAD response's body, whose close holds the connection's frame guard until
  # `released`.
  def guarding_body(stream, closing, released)
    probe = engine_probe(stream.connection)
    body = Protocol::HTTP::Body::Buffered.wrap(["unused"])
    body.define_singleton_method(:close) do |error = nil|
      probe.hold_writes do
        closing.enqueue(true)
        released.wait
      end
      super(error)
    end
    body
  end

  def with_host(fallback, **)
    host = ConnectRPC::Async::Host.new(server: server, fallback: fallback, **).start
    clients = []
    yield host, lambda {
      clients << h2c(host)
      clients.last.last
    }
  ensure
    clients&.each do |raw, connection|
      connection.close
      AsyncHelpers::INTERNAL.raw_close(raw)
    end
    host&.close(grace: 0)
  end

  # Once the body's DATA frame is written, a task of the example's own takes
  # the connection's frame guard and keeps it until the stream closes, whose
  # error it records in `closed_with`. The output then announces that it is
  # finishing, and waits for the guard to write END_STREAM. With
  # `output_cancelled`, the holder instead keeps the guard until the output's
  # wait for it is cancelled, even if the holder is cancelled first.
  def hold_guard(parent, stream, entered, closed_with = [], output_cancelled: nil)
    closed = Async::Promise.new
    holder = nil
    probe = stream_probe(stream)
    probe.on_closed do |error|
      closed_with << error
      closed.resolve(true)
    end
    probe.after_data do
      holder ||= parent.async do
        engine_probe(stream.connection).hold_writes do
          entered.enqueue(:guard_held)
          (output_cancelled || closed).wait
        rescue Async::Cancel
          raise unless output_cancelled

          output_cancelled.wait
        end
      end
    end
    probe.around_finish do |finish|
      entered.enqueue(:finishing)
      finish.call
    rescue Async::Cancel
      output_cancelled&.resolve(true)
      raise
    end
  end

  it "closes a fallback body with no error once the client has read END_STREAM" do
    reactor do |task|
      closes = []
      closing = Async::Queue.new
      release = Async::Promise.new
      with_host(->(_) { Protocol::HTTP::Response[200, {}, held_body(closes, closing, release)] }) do |_, connect|
        response = connect.call.call(page)
        read = task.async { response.read }
        closing.dequeue
        wait_until(task, "the client to read END_STREAM while the body's close waits") { read.finished? }
        expect(read.wait).to eq("page")
        expect(closes).to eq([nil])
      ensure
        release.resolve(true)
      end
    end
  end

  it "closes a fallback body with the reset's error when the client resets before END_STREAM" do
    reactor do |task|
      closes = []
      closing = Async::Queue.new
      entered = Async::Queue.new
      release = Async::Promise.new
      release.resolve(true)
      fallback = lambda do |request|
        hold_guard(task, request.stream, entered)
        Protocol::HTTP::Response[200, {}, held_body(closes, closing, release)]
      end
      with_host(fallback) do |_, connect|
        connection = connect.call
        response = connection.call(page)
        expect(response.body.read).to eq("page")
        expect(entered.dequeue).to eq(:guard_held)
        expect(entered.dequeue).to eq(:finishing)
        response.stream.send_reset_stream(Protocol::HTTP2::Error::CANCEL)
        closing.dequeue
        expect(closes.size).to eq(1)
        expect(closes.first).to be_a(Protocol::HTTP2::StreamError)
        expect(closes.first.code).to eq(Protocol::HTTP2::Error::CANCEL)
      end
    end
  end

  # Retirement stops the output while END_STREAM waits for the frame guard,
  # or the output finds the connection retiring once it holds the guard.
  # Either way the body closes with the error the connection closes its
  # streams with, not that cancellation or a closed-stream error.
  { "once it holds the frame guard" => false, "while it waits for the frame guard" => true }.each do |name, stopped|
    it "closes a fallback body with the connection's error when the client disconnects before END_STREAM (#{name})" do
      reactor do |task|
        closes = []
        closing = Async::Queue.new
        entered = Async::Queue.new
        release = Async::Promise.new
        release.resolve(true)
        output_cancelled = Async::Promise.new if stopped
        streams = []
        closed_with = []
        fallback = lambda do |request|
          streams << request.stream
          hold_guard(task, request.stream, entered, closed_with, output_cancelled: output_cancelled)
          Protocol::HTTP::Response[200, {}, held_body(closes, closing, release)]
        end
        with_host(fallback) do |host|
          raw, connection = h2c(host)
          response = connection.call(page)
          expect(response.body.read).to eq("page")
          expect(entered.dequeue).to eq(:guard_held)
          expect(entered.dequeue).to eq(:finishing)
          raw.shutdown(Socket::SHUT_RDWR)
          closing.dequeue
          wait_until(task, "the connection to close the stream") { streams.first.closed? }
          expect(output_cancelled).to be_resolved if stopped
          expect(closed_with.size).to eq(1)
          expect(closed_with.first).to be_a(EOFError)
          expect(closes).to eq(closed_with)
        ensure
          connection&.close
          AsyncHelpers::INTERNAL.raw_close(raw) if raw
        end
      end
    end
  end

  # A reset stream's output closes its body without waiting for the frame
  # guard, so a sibling HEAD body whose close holds the guard and waits for that
  # body cannot stall both.
  it "closes a reset fallback body while a sibling HEAD body's close holds the frame guard" do
    reactor do |task|
      closes = []
      reading = Async::Queue.new
      head_closing = Async::Queue.new
      get_closed = Async::Promise.new
      stalled = Protocol::HTTP::Body::Buffered.wrap([])
      stalled.define_singleton_method(:read) do
        reading.enqueue(true)
        Async::Promise.new.wait
      end
      stalled.define_singleton_method(:close) do |error = nil|
        closes << error
        get_closed.resolve(true)
        super(error)
      end
      fallback = lambda do |request|
        body = request.method == "HEAD" ? guarding_body(request.stream, head_closing, get_closed) : stalled
        Protocol::HTTP::Response[200, {}, body]
      end
      with_host(fallback) do |_, connect|
        connection = connect.call
        response = connection.call(page)
        reading.dequeue
        head = task.async do
          connection.call(Protocol::HTTP::Request["HEAD", "/page", {}, nil, scheme: "http", authority: "127.0.0.1"])
        end
        head_closing.dequeue
        response.stream.send_reset_stream(Protocol::HTTP2::Error::CANCEL)
        wait_until(task, "the reset stream's body to close") { closes.any? }
        expect(closes.size).to eq(1)
        expect(closes.first).to be_a(Async::Cancel)
        expect(task.with_timeout(2) { head.wait }.status).to eq(200)
      ensure
        get_closed.resolve(true) unless get_closed.resolved?
      end
    end
  end

  # A body whose read or write fails closes with that failure before its
  # output waits for the frame guard to reset the stream, so a sibling HEAD
  # body whose close holds the guard and waits for that body cannot stall
  # both. The stream is still reset afterwards.
  failures = {
    "read" => [RuntimeError, "body read failed", lambda { |body, _stream|
      body.define_singleton_method(:read) { raise "body read failed" }
    }],
    "write" => [IOError, "body write failed", lambda { |_body, stream|
      EngineProbe.for_stream(stream).fail_write(IOError.new("body write failed"))
    }]
  }
  failures.each do |name, (error_class, message, fail_on)|
    it "closes a fallback body whose #{name} failed while a sibling HEAD body's close holds the frame guard" do
      reactor do |task|
        closes = []
        reading = Async::Queue.new
        gate = Async::Promise.new
        head_closing = Async::Queue.new
        get_closed = Async::Promise.new
        failing = Protocol::HTTP::Body::Buffered.wrap(["page"])
        failing.define_singleton_method(:close) do |error = nil|
          closes << error
          get_closed.resolve(true)
          super(error)
        end
        fallback = lambda do |request|
          if request.method == "HEAD"
            next Protocol::HTTP::Response[200, {}, guarding_body(request.stream, head_closing, get_closed)]
          end

          fail_on.call(failing, request.stream)
          gated = failing.method(:read)
          failing.define_singleton_method(:read) do
            reading.enqueue(true)
            gate.wait
            gated.call
          end
          Protocol::HTTP::Response[200, {}, failing]
        end
        with_host(fallback) do |_, connect|
          connection = connect.call
          response = connection.call(page)
          reading.dequeue
          head = task.async do
            connection.call(Protocol::HTTP::Request["HEAD", "/page", {}, nil, scheme: "http", authority: "127.0.0.1"])
          end
          head_closing.dequeue
          gate.resolve(true)
          wait_until(task, "the failed body to close") { closes.any? }
          expect(closes.size).to eq(1)
          expect(closes.first).to be_a(error_class)
          expect(closes.first.message).to eq(message)
          expect(task.with_timeout(2) { head.wait }.status).to eq(200)
          # The stream is still reset once the body has closed.
          expect { task.with_timeout(2) { response.read } }.to raise_error(Protocol::HTTP2::StreamError) { |error|
            expect(error.code).to eq(Protocol::HTTP2::Error::INTERNAL_ERROR)
          }
        ensure
          get_closed.resolve(true) unless get_closed.resolved?
        end
      end
    end
  end

  # A body that waits too long for credit closes with ResponseBodyTimeout
  # before its stream's CANCEL waits for the frame guard, here held by a
  # sibling HEAD body's close that waits for that body.
  describe "response write progress" do
    include KeepaliveClient

    def page_request(client, method)
      stream = client.connection.next_stream_id
      raw_headers(client, stream, [[":method", method], [":scheme", "http"], [":authority", "127.0.0.1"],
                                   [":path", "/page"]], end_stream: true)
      stream
    end

    it "closes a fallback body that timed out on credit while a sibling HEAD body's close holds the frame guard" do
      reactor do |task|
        closes = []
        head_closing = Async::Queue.new
        get_closed = Async::Promise.new
        stalled = Protocol::HTTP::Body::Buffered.wrap(["page"])
        stalled.define_singleton_method(:close) do |error = nil|
          closes << error
          get_closed.resolve(true)
          super(error)
        end
        fallback = lambda do |request|
          body = request.method == "HEAD" ? guarding_body(request.stream, head_closing, get_closed) : stalled
          Protocol::HTTP::Response[200, {}, body]
        end
        host = ConnectRPC::Async::Host.new(server: server, fallback: fallback, idle_timeout: nil,
                                           keepalive: ConnectRPC::Async::ServerKeepalive.new(time: nil)).start
        clock = ConnectionPeer::FakeClock.new
        host_session(host).instance_variable_set(:@clock, clock)
        client = keepalive_client(task, host.port, settings: { KeepaliveClient::INITIAL_WINDOW_SIZE => 0 })
        get = page_request(client, "GET")
        wait_until(task, "GET response HEADERS") { client.wire.headers[get].positive? }
        ping_through(task, client, "credit00")
        expect(clock.sleepers.select { |sleeper| sleeper.seconds == 60 }.map(&:due)).to eq([60])
        head = page_request(client, "HEAD")
        head_closing.dequeue
        clock.advance(60)
        wait_until(task, "the timed-out body to close") { closes.any? }
        expect(closes.size).to eq(1)
        expect(closes.first.class.name).to eq("ConnectRPC::Async::Internal::ResponseBodyTimeout")
        wait_until(task, "HEAD response HEADERS") { client.wire.headers[head].positive? }
        wait_until(task, "CANCEL") { client.wire.resets[get] == KeepaliveClient::CANCEL }
      ensure
        get_closed.resolve(true) unless get_closed.resolved?
        close_keepalive_client(client) if client
        host&.close(grace: 0)
      end
    end

    # What ended the stream has ended the body's write, and does not stop the
    # close that follows as well.
    { "timed out" => nil, "the client reset" => KeepaliveClient::CANCEL }.each do |event, code|
      it "lets the close of a body that #{event} finish, and holds its admission slot until then" do
        reactor do |task|
          log = []
          release = Async::Promise.new
          body = logged_close(Protocol::HTTP::Body::Buffered.wrap(["page"]), log, release)
          fallback = ->(request) { Protocol::HTTP::Response[200, {}, (body if request.method == "GET")] }
          host = ConnectRPC::Async::Host.new(server: server, fallback: fallback, idle_timeout: nil, max_requests: 1,
                                             keepalive: ConnectRPC::Async::ServerKeepalive.new(time: nil)).start
          clock = ConnectionPeer::FakeClock.new
          host_session(host).instance_variable_set(:@clock, clock)
          client = keepalive_client(task, host.port, settings: { KeepaliveClient::INITIAL_WINDOW_SIZE => 0 })
          get = page_request(client, "GET")
          await_due(task, clock, 60)
          ping_through(task, client, "waiting0")
          code ? raw_reset(client, get, code) : clock.advance(60)
          wait_until(task, "the close") { log.any? }
          refused = page_request(client, "DELETE")
          wait_until(task, "a refusal") { client.wire.resets[refused] == KeepaliveClient::REFUSED_STREAM }
          expect(log.size).to eq(1)
          unless code
            expect([log.first, client.wire.resets[get]])
              .to eq(["ConnectRPC::Async::Internal::ResponseBodyTimeout", KeepaliveClient::CANCEL])
          end
          release.resolve(true)
          wait_until(task, "an admitted request") do
            ping_through(task, client, format("next%04d", page_request(client, "DELETE")))
            client.wire.headers.keys.max > refused
          end
          expect(log.last).to eq(:closed)
        ensure
          release.resolve(true)
          close_keepalive_client(client) if client
          host&.close(grace: 0)
        end
      end
    end
  end

  # A body that adds a trailer once read to its end, so the stream ends with
  # a trailer HEADERS frame rather than an empty DATA frame.
  def trailing_body(headers, closes, closing, release)
    body = held_body(closes, closing, release)
    body.define_singleton_method(:read) do
      super().tap { |chunk| headers.add("digest", "sha-256=X48E9qOokqqrvdts8nOJRJN3OWDUoyWxBf7kbu9DBPE=") unless chunk }
    end
    body
  end

  # The reader takes the reset while the writer flushes END_STREAM. Once the
  # write returns, protocol-http2 would move a stream whose request is still
  # open to half-closed (local), and close one whose request ended a second
  # time, without the reset's error. The END_STREAM is an empty DATA frame,
  # or a trailer HEADERS frame.
  ends = {
    "DATA" => [Protocol::HTTP2::DataFrame, ->(_headers, *held) { held_body(*held) }],
    "trailer HEADERS" => [Protocol::HTTP2::HeadersFrame, ->(headers, *held) { trailing_body(headers, *held) }]
  }
  requests = { "ended" => nil, "open" => -> { Protocol::HTTP::Body::Writable.new } }
  ends.to_a.product(requests.to_a).each do |(frame_name, (frame_class, body_for)), (name, request_body)|
    it "keeps a stream closed with a reset that arrives while its END_STREAM #{frame_name} flushes (#{name} request)" do
      reactor do |task|
        closes = []
        closing = Async::Queue.new
        release = Async::Promise.new
        release.resolve(true)
        streams = []
        gates = []
        reset_read = Async::Promise.new
        fallback = lambda do |request|
          stream = request.stream
          streams << stream
          engine_probe(stream.connection).on_reset_received { reset_read.resolve(true) }
          gates << hold_after_flush(stream.connection) do |frame|
            frame.is_a?(frame_class) && frame.end_stream? && frame.stream_id == stream.id
          end
          headers = Protocol::HTTP::Headers.new
          Protocol::HTTP::Response[200, headers, instance_exec(headers, closes, closing, release, &body_for)]
        end
        with_host(fallback) do |_, connect|
          connection = connect.call
          body = request_body&.call
          response = connection.call(page("/page", body))
          gates.first.started.dequeue
          reset = Protocol::HTTP2::ResetStreamFrame.new(response.stream.id)
          reset.pack(Protocol::HTTP2::Error::CANCEL)
          connection.write_frame(reset)
          reset_read.wait
          wait_until(task, "the reset to close the stream") { streams.first.closed? }
          gates.first.release.enqueue(true)
          closing.dequeue
          expect(closes.size).to eq(1)
          expect(closes.first).to be_a(Protocol::HTTP2::StreamError)
          expect(closes.first.code).to eq(Protocol::HTTP2::Error::CANCEL)
          expect(streams.first).to be_closed
        ensure
          body&.close
        end
      end
    end
  end

  # A field that the close adds, such as one for what the body did, still goes
  # out, as the HEADERS follow the close.
  it "sends a header field that the close of a HEAD response's body adds" do
    reactor do
      headers = Protocol::HTTP::Headers.new
      body = Protocol::HTTP::Body::Buffered.wrap(["page"])
      body.define_singleton_method(:close) do |error = nil|
        headers.add("x-closed", "yes")
        super(error)
      end
      with_host(->(_) { Protocol::HTTP::Response[200, headers, body] }) do |_, connect|
        head = Protocol::HTTP::Request["HEAD", "/page", {}, nil, scheme: "http", authority: "127.0.0.1"]
        expect(connect.call.call(head).headers.to_a).to include(%w[x-closed yes])
      end
    end
  end

  # What the client is sent while a body's close waits, up to the ACK of a PING.
  describe "resets around the close" do
    include KeepaliveClient

    def with_raw_client(task, fallback)
      host = ConnectRPC::Async::Host.new(server: server, fallback: fallback).start
      client = keepalive_client(task, host.port)
      yield client, host
    ensure
      close_keepalive_client(client)
      host&.close(grace: 0)
    end

    # The request's content follows, unless this ends it.
    def raw_request(client, end_stream: false)
      id = client.connection.next_stream_id
      raw_headers(client, id, request_headers("/page"), end_stream: end_stream)
      id
    end

    # RFC 9113 section 8.1: the client need not send the rest of a request that
    # the application closed, once it has the whole response. The body's close
    # may itself wait for that client.
    moments = { "before its response ends" => true, "while its response's body closes" => false }
    ends.to_a.product(moments.to_a).each do |(frame_name, (_, body_for)), (moment, early)|
      it "resets a request that the application closed #{moment} with NO_ERROR at once (END_STREAM #{frame_name})" do
        reactor do |task|
          closes = []
          closing = Async::Queue.new
          release = Async::Promise.new
          input = nil
          fallback = lambda do |request|
            input = request.body
            input.close if early
            headers = Protocol::HTTP::Headers.new
            Protocol::HTTP::Response[200, headers, instance_exec(headers, closes, closing, release, &body_for)]
          end
          with_raw_client(task, fallback) do |client|
            id = raw_request(client)
            closing.dequeue
            unless early
              ping_through(task, client, "endstrea")
              expect(client.wire.resets).to eq({})
              input.close
            end
            ping_through(task, client, "finished")
            expect([client.wire.resets, closes]).to eq([{ id => KeepaliveClient::NO_ERROR }, [nil]])
          ensure
            release.resolve(true)
          end
        end
      end
    end

    # The response is whole then, but its stream is open until the client ends
    # the request, or the server resets it. A client that leaves a drain before
    # that lost a stream.
    { "its request is open" => false, "its reset is unwritten" => false, "its reset is written" => true }
      .each do |state, drained|
      it "ends a drain with #{drained} when the client leaves after END_STREAM while #{state}" do
        reactor do |task|
          closes = []
          closing = Async::Queue.new
          release = Async::Promise.new
          held = Async::Promise.new
          proceed = Async::Promise.new
          request = nil
          fallback = lambda do |incoming|
            request = incoming
            Protocol::HTTP::Response[200, {}, held_body(closes, closing, release)]
          end
          with_raw_client(task, fallback) do |client, host|
            id = raw_request(client)
            closing.dequeue
            connection = request.stream.connection
            case state
            when "its reset is unwritten"
              engine_probe(connection).around_frame do |frame, write|
                if frame.is_a?(Protocol::HTTP2::ResetStreamFrame)
                  held.resolve(true)
                  proceed.wait
                end
                write.call
              end
              task.async do
                request.body.close
              rescue IOError
                nil # Today's engine writes the reset here, to a retired connection.
              end
              held.wait
            when "its reset is written"
              request.body.close
              wait_until(task, "the reset") { client.wire.resets == { id => KeepaliveClient::NO_ERROR } }
            end
            expect([connection.open_streams?, connection.open_stream_count]).to eq(drained ? [false, 0] : [true, 1])
            resource = connection.resource
            draining = task.async { host.close(grace: 5) }
            wait_until(task, "the drain") { resource.draining }
            AsyncHelpers::INTERNAL.raw_close(client.raw)
            wait_until(task, "the client's departure") { resource.peer_departed? || resource.finished? }
            proceed.resolve(true)
            release.resolve(true)
            expect(draining.wait).to be(drained)
          ensure
            proceed.resolve(true)
            release.resolve(true)
          end
        end
      end
    end

    failures.each do |name, (error_class, _, fail_on)|
      it "resets the stream of a body whose #{name} failed only once its close returned" do
        reactor do |task|
          closes = []
          closing = Async::Queue.new
          release = Async::Promise.new
          fallback = lambda do |request|
            body = held_body(closes, closing, release)
            fail_on.call(body, request.stream)
            Protocol::HTTP::Response[200, {}, body]
          end
          with_raw_client(task, fallback) do |client|
            id = raw_request(client, end_stream: true)
            closing.dequeue
            ping_through(task, client, "closing0")
            expect([client.wire.resets, closes.map(&:class)]).to eq([{}, [error_class]])
            release.resolve(true)
            wait_until(task, "the reset") { client.wire.resets == { id => Protocol::HTTP2::Error::INTERNAL_ERROR } }
          ensure
            release.resolve(true)
          end
        end
      end
    end

    # The body was read to its end, so there is no output left to stop.
    it "lets the close of a body whose trailers were refused finish after the client's reset" do
      reactor do |task|
        log = []
        release = Async::Promise.new
        fallback = lambda do |request|
          stream_probe(request.stream).grpc!
          headers = Protocol::HTTP::Headers.new
          body = logged_close(Protocol::HTTP::Body::Buffered.wrap(["page"]), log, release)
          # Over the limit of a gRPC field block.
          body.define_singleton_method(:read) do
            super().tap { |chunk| headers.add("large", "x" * 65_536) unless chunk }
          end
          Protocol::HTTP::Response[200, headers, body]
        end
        with_raw_client(task, fallback) do |client|
          id = raw_request(client, end_stream: true)
          wait_until(task, "the close") { log.any? }
          raw_reset(client, id)
          ping_through(task, client, "wasreset")
          release.resolve(true)
          wait_until(task, "the close's end") { log.size == 2 }
          expect(log).to eq(["ConnectRPC::Error", :closed])
        ensure
          release.resolve(true)
        end
      end
    end
  end

  describe "host admission" do
    # A second connection proves the host-wide limit, not the first
    # connection's stream limit.
    def expect_slot_held(task, connect, release)
      second = connect.call
      expect { second.call(page("/next")) }.to raise_error(Protocol::HTTP::RefusedError)
      release.resolve(true)
      wait_until(task, "a new call to be admitted") { admitted(second, "/next") }
      expect(admitted(second, "/next")).to eq([200, "next"])
    end

    def next_or(body)
      ->(request) { Protocol::HTTP::Response[200, {}, request.path == "/next" ? ["next"] : body.call] }
    end

    it "holds a fallback's slot while its body closes after END_STREAM" do
      reactor do |task|
        closes = []
        closing = Async::Queue.new
        release = Async::Promise.new
        with_host(next_or(-> { held_body(closes, closing, release) }), max_requests: 1) do |_, connect|
          expect(connect.call.call(page).read).to eq("page")
          closing.dequeue
          expect_slot_held(task, connect, release)
          expect(closes).to eq([nil])
        ensure
          release.resolve(true) unless release.resolved?
        end
      end
    end

    # Retirement stops the dispatch worker while it waits for the output of a
    # stream the peer reset, whose body's close defers cancellation. The
    # worker forces that cancellation through the deferral, so the close ends
    # and the slot is released without the body's own release. The slot is
    # held until then: the worker reports its dispatch finished only after
    # the output.
    it "releases a reset fallback's slot once retirement interrupts its deferring body close" do
      reactor do |task|
        events = []
        reading = Async::Queue.new
        closing = Async::Queue.new
        release = Async::Promise.new
        dispatched = Async::Promise.new
        resources = []
        stalled = lambda do
          body = Protocol::HTTP::Body::Buffered.wrap([])
          body.define_singleton_method(:read) do
            reading.enqueue(true)
            Async::Promise.new.wait
          end
          body.define_singleton_method(:close) do |error = nil|
            Async::Task.current.defer_cancel do
              closing.enqueue(true)
              release.wait
            rescue Async::Cancel
              events << [:interrupted, dispatched.resolved?]
              raise
            end
            super(error)
          end
          body
        end
        fallback = lambda do |request|
          next Protocol::HTTP::Response[200, {}, ["next"]] if request.path == "/next"

          resources << request.stream.connection.resource
          stream_probe(request.stream).on_dispatched { dispatched.resolve(true) }
          Protocol::HTTP::Response[200, {}, stalled.call]
        end
        with_host(fallback, max_requests: 1) do |_, connect|
          response = connect.call.call(page)
          reading.dequeue
          response.stream.send_reset_stream(Protocol::HTTP2::Error::CANCEL)
          closing.dequeue
          second = connect.call
          expect { second.call(page("/next")) }.to raise_error(Protocol::HTTP::RefusedError)
          retiring = task.async { resources.first.abort }
          dispatched.wait
          expect(events).to eq([[:interrupted, false]])
          task.with_timeout(2) { retiring.wait }
          wait_until(task, "a new call to be admitted") { admitted(second, "/next") }
          expect(admitted(second, "/next")).to eq([200, "next"])
          expect(release).not_to be_resolved
        ensure
          release.resolve(true) unless release.resolved?
        end
      end
    end

    it "holds a reset fallback's slot while its body closes" do
      reactor do |task|
        closes = []
        reading = Async::Queue.new
        closing = Async::Queue.new
        release = Async::Promise.new
        stalled = lambda do
          body = Protocol::HTTP::Body::Buffered.wrap([])
          body.define_singleton_method(:read) do
            reading.enqueue(true)
            Async::Promise.new.wait
          end
          held_close(body, closes, closing, release)
        end
        with_host(next_or(stalled), max_requests: 1) do |_, connect|
          response = connect.call.call(page)
          reading.dequeue
          response.stream.send_reset_stream(Protocol::HTTP2::Error::CANCEL)
          closing.dequeue
          expect_slot_held(task, connect, release)
          expect(closes.size).to eq(1)
        ensure
          release.resolve(true) unless release.resolved?
        end
      end
    end
  end
end
