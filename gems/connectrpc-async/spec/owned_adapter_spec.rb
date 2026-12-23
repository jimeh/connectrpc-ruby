# frozen_string_literal: true

# What only the owned engine's adapter (lib/connectrpc/async/owned.rb) decides,
# without a Host around it. These run when CONNECTRPC_ASYNC_H2_ENGINE=owned
# selects it.
RSpec.describe "Owned HTTP/2 adapter" do
  # The resource of a connection that is not retiring: what a dispatch worker
  # reports to it, and the progress it waits on.
  # `aborted` resolves with the error the connection aborts it with.
  def stand_in_resource(aborted = Async::Promise.new)
    resource = Object.new
    progress = Async::Condition.new
    resource.define_singleton_method(:progress) { progress }
    resource.define_singleton_method(:changed) { progress.signal }
    resource.define_singleton_method(:abort) { |error = nil, **| aborted.resolve(error) unless aborted.resolved? }
    %i[track maintain].each { |name| resource.define_singleton_method(name) { |task, **| task } }
    %i[finished? raw_failed? finishing? outlives_peer? peer_departed? draining].each do |name|
      resource.define_singleton_method(name) { |*| false }
    end
    %i[retirement_error upkeep frame_read stream_opened ping_acknowledged].each do |name|
      resource.define_singleton_method(name) { |*| nil }
    end
    resource
  end

  # An owned server connection on `socket` and a stock client on `raw`, both
  # reading.
  def owned_pair(task, socket, raw, resource: stand_in_resource, clock: ConnectRPC::HTTP2::Timing::Monotonic,
                 control_timeout: nil, max_header_list_size: 65_536, client_settings: AsyncHelpers::INTERNAL.settings(128))
    connection = EngineProbe::Owned.adapter.server(
      IO::Stream(socket), resource: resource, admission: nil, stream_limit: 100,
                          max_header_list_size: max_header_list_size,
                          windows: { stream: 65_535, connection: 65_535 },
                          clock: clock, control_timeout: control_timeout, write_timeout: nil
    )
    setup = task.async { connection.setup }
    client = Async::HTTP::Protocol::HTTP2::Client.new(IO::Stream(raw))
    client.send_connection_preface(client_settings)
    client.read_in_background(parent: task)
    setup.wait
    connection.start_reading
    connection.start_control(task)
    [client, connection]
  end

  # Returns the stream id. With `fields`, a POST whose body follows.
  def send_request(client, path, fields = nil, method: fields ? "POST" : "GET")
    id = client.next_stream_id
    frame = Protocol::HTTP2::HeadersFrame.new(id, fields ? 0 : Protocol::HTTP2::END_STREAM)
    frame.pack(client.encode_headers([[":method", method], [":scheme", "http"],
                                      [":authority", "127.0.0.1"], [":path", path], *fields]))
    client.write_frame(frame)
    id
  end

  # A connected socket pair: [listener's endpoint, server socket, client socket].
  def socket_pair
    bound = IO::Endpoint.tcp("127.0.0.1", 0).bound
    listener = bound.sockets.first
    raw = IO::Endpoint.tcp("127.0.0.1", listener.local_address.ip_port).connect
    socket, = listener.accept
    [bound, socket, raw]
  end

  # What a body read raises, or nil.
  def read_error(body)
    body.read
    nil
  rescue StandardError => e
    e
  end

  # A Rack fallback's body, whose content and end are written apart, and an
  # RPC's of which nothing is still to come, which are written together.
  bodies = {
    "a response body" => -> { Protocol::HTTP::Body::Buffered.wrap(["page"]) },
    "a whole RPC response's body" => -> { AsyncHelpers::INTERNAL::UnaryBody.new(["page"]) }
  }

  # The session refuses at dispatch with REFUSAL. Its reset is the delivery,
  # so a reset that the connection could not write leaves it undelivered.
  it "reports a dispatch refusal undelivered when its reset is never written" do
    reactor do |task|
      bound, socket, raw = socket_pair
      client, connection = owned_pair(task, socket, raw)
      delivered = Async::Promise.new
      exchange = Object.new
      exchange.define_singleton_method(:finish) { |completed, _error = nil| delivered.resolve(completed) }
      serving = task.async do
        connection.each do |request|
          request.stream.exchange = exchange
          # Every frame written from here on fails.
          socket.shutdown(Socket::SHUT_WR)
          AsyncHelpers::INTERNAL::H2::REFUSAL
        end
      end
      send_request(client, "/refused")
      expect(task.with_timeout(2) { delivered.wait }).to be(false)
    ensure
      serving&.stop
      connection&.close
      client&.close
      AsyncHelpers::INTERNAL.raw_close(raw) if raw
      bound&.close
    end
  end

  # Serves one response with `body`, and yields what retires the connection's
  # resource with `reason`, and the request; with `lost: true`, the engine's
  # reader has found the socket's end when it returns. The request has a body
  # with `fields`, which ends after `content` if that is given, and the client
  # gives a stream `credit` bytes. Returns what closed the body, and the frames
  # written since retirement started.
  def retire_during(task, body, reason, fields: nil, content: nil, credit: 65_535, **)
    bound, socket, raw = socket_pair
    resource = stand_in_resource
    settings = { Protocol::HTTP2::Settings::INITIAL_WINDOW_SIZE => credit }
    client, connection = owned_pair(task, socket, raw, resource: resource, client_settings: settings)
    frames = []
    EngineProbe::Owned::ConnectionProbe.new(connection).after_flush { |frame| frames << frame if resource.finished? }
    closed = Async::Promise.new
    body.define_singleton_method(:close) { |error = nil| closed.resolve(error) }
    serving = task.async do
      connection.each do |request|
        start = lambda do |lost: false|
          resource.define_singleton_method(:finished?) { true }
          resource.define_singleton_method(:retirement_error) { reason }
          next unless lost

          socket.shutdown(Socket::SHUT_RDWR)
          wait_until(task, "the engine's reader to find the end") { request.stream.closed? }
          nil
        end
        yield start, request
        Protocol::HTTP::Response[200, {}, body]
      end
    end
    id = send_request(client, "/late", fields, **)
    if content
      frame = Protocol::HTTP2::DataFrame.new(id, Protocol::HTTP2::END_STREAM)
      frame.pack(content)
      client.write_frame(frame)
    end
    error = task.with_timeout(2) { closed.wait }
    # Everything queued until now is written, or was never queued.
    connection.goaway_notice("flush").wait
    [error, frames]
  ensure
    [serving, connection, client, raw, bound].compact.each { |owned| owned.is_a?(Async::Task) ? owned.stop : owned.close }
  end

  # The host fails the socket and marks its resource before it closes the
  # engine, whose reader may find the socket ended first. A response that goes on
  # in between writes no more of itself, and its body closes with the reason. The
  # reset that ends its stream goes nowhere.
  { "before the engine knows" => false, "after the engine's reader found the end" => true }.each do |moment, lost|
    [["another chunk", "late"], ["its end", nil]].each do |what, chunk|
      it "writes nothing for a response body that returns #{what} once retirement started, #{moment}" do
        reactor do |task|
          reason = IOError.new("retired")
          retire = nil
          reads = ["early", chunk]
          body = Protocol::HTTP::Body::Readable.new
          body.define_singleton_method(:read) do
            retire.call(lost: lost) if reads.size == 1
            reads.shift
          end
          error, frames = retire_during(task, body, reason) { |start, _| retire = start }
          expect(chunk ? error.class : error).to eq(chunk ? AsyncHelpers::INTERNAL::UnusableConnection : reason)
          expect(frames.grep(Protocol::HTTP2::DataFrame)).to eq([])
        end
      end
    end
  end

  it "closes a response body as today when the retirement has no error" do
    reactor do |task|
      retire = nil
      body = Protocol::HTTP::Body::Readable.new
      body.define_singleton_method(:read) { retire.call(lost: true) }
      error, = retire_during(task, body, nil) { |start, _| retire = start }
      expect(error).to be_a(Protocol::HTTP2::StreamClosed)
    end
  end

  # The engine takes the stream as complete once END_STREAM is committed. Another
  # task's step can report that while the write still blocks, before it fails.
  bodies.each do |name, make|
    it "closes #{name} with the socket's error when END_STREAM fails after its stream closed" do
      reactor do |task|
        bound, socket, raw = socket_pair
        client, connection = owned_pair(task, socket, raw)
        blocked = Async::Promise.new
        release = Async::Promise.new
        EngineProbe::Owned::ConnectionProbe.new(connection).around_frame do |frame, write|
          next write.call unless frame.is_a?(Protocol::HTTP2::DataFrame) && frame.end_stream?

          blocked.resolve(true)
          release.wait
          raise Errno::EPIPE
        end
        closes = []
        closed = Async::Promise.new
        body = make.call
        body.define_singleton_method(:close) { |error = nil| closes << error and closed.resolve(true) }
        stream = nil
        serving = task.async do
          connection.each do |request|
            stream = request.stream
            Protocol::HTTP::Response[200, {}, body]
          end
        end
        send_request(client, "/page")
        blocked.wait
        client.send_ping("nextstep")
        wait_until(task, "the stream's end") { stream.closed? }
        release.resolve(true)
        task.with_timeout(2) { closed.wait }
        expect(closes.map(&:class)).to eq([Errno::EPIPE])
      ensure
        serving&.stop
        connection&.close
        client&.close
        AsyncHelpers::INTERNAL.raw_close(raw) if raw
        bound&.close
      end
    end

    # Our own reset closes the stream first, so the engine reports the client's to
    # the connection only.
    it "closes #{name} with the client's reset that follows our own while END_STREAM is still being written" do
      reactor do |task|
        bound, socket, raw = socket_pair
        client, connection = owned_pair(task, socket, raw)
        blocked = Async::Promise.new
        release = Async::Promise.new
        EngineProbe::Owned::ConnectionProbe.new(connection).around_frame do |frame, write|
          if frame.is_a?(Protocol::HTTP2::DataFrame) && frame.end_stream?
            blocked.resolve(true)
            release.wait
          end
          write.call
        end
        closed = Async::Promise.new
        body = make.call
        body.define_singleton_method(:close) { |error = nil| closed.resolve([error]) }
        input = stream = nil
        serving = task.async do
          connection.each do |request|
            input = request.body
            stream = request.stream
            Protocol::HTTP::Response[200, {}, body]
          end
        end
        id = send_request(client, "/page", [])
        blocked.wait
        input.close(IOError.new("input failed"))
        expect(stream.closed?).to be(true)
        expect(connection.open_streams?).to be(true)
        reset = Protocol::HTTP2::ResetStreamFrame.new(id)
        reset.pack(Protocol::HTTP2::Error::CANCEL)
        client.write_frame(reset)
        wait_until(task, "the client's reset") { !connection.open_streams? }
        release.resolve(true)
        error, = task.with_timeout(2) { closed.wait }
        expect(error).to be_a(Protocol::HTTP2::StreamError)
        expect(error.code).to eq(Protocol::HTTP2::Error::CANCEL)
      ensure
        release&.resolve(true)
        serving&.stop
        connection&.close
        client&.close
        AsyncHelpers::INTERNAL.raw_close(raw) if raw
        bound&.close
      end
    end
  end

  # The response was complete by then, so the reset, which only crossed ours, does
  # not make it an undelivered one.
  it "reports a response delivered when the client's reset follows its END_STREAM and our own reset" do
    reactor do |task|
      bound, socket, raw = socket_pair
      client, connection = owned_pair(task, socket, raw)
      ours = Async::Promise.new
      client.define_singleton_method(:receive_reset_stream) { |frame| ours.resolve(frame.unpack) }
      theirs = Async::Promise.new
      EngineProbe::Owned::ConnectionProbe.new(connection).on_reset_received { theirs.resolve(true) }
      closing = Async::Promise.new
      body = Protocol::HTTP::Body::Buffered.wrap(["page"])
      body.define_singleton_method(:close) do |error = nil|
        closing.resolve([error])
        theirs.wait
      end
      delivered = Async::Promise.new
      exchange = Object.new
      exchange.define_singleton_method(:http_status=) { |_status| nil }
      exchange.define_singleton_method(:finish) { |sent, error| delivered.resolve([sent, error]) }
      serving = task.async do
        connection.each do |request|
          request.stream.exchange = exchange
          request.body.close
          Protocol::HTTP::Response[200, {}, body]
        end
      end
      id = send_request(client, "/page", [])
      expect(task.with_timeout(2) { ours.wait }).to eq(Protocol::HTTP2::Error::NO_ERROR)
      expect(task.with_timeout(2) { closing.wait }).to eq([nil])
      reset = Protocol::HTTP2::ResetStreamFrame.new(id)
      reset.pack(Protocol::HTTP2::Error::CANCEL)
      client.write_frame(reset)
      expect(task.with_timeout(2) { delivered.wait }).to eq([true, nil])
    ensure
      theirs&.resolve(true)
      serving&.stop
      connection&.close
      client&.close
      AsyncHelpers::INTERNAL.raw_close(raw) if raw
      bound&.close
    end
  end

  # The body's read returns in the turn that reads the reset, so its output finds
  # the stream closed, and closes the body, before the stop that the reset queued.
  it "lets a response body's close finish that a peer reset's stop comes too late for" do
    reactor do |task|
      bound, socket, raw = socket_pair
      client, connection = owned_pair(task, socket, raw)
      reading = Async::Promise.new
      chunk = Async::Promise.new
      release = Async::Promise.new
      EngineProbe::Owned::ConnectionProbe.new(connection).on_reset_received { chunk.resolve("page") }
      log = []
      body = Protocol::HTTP::Body::Readable.new
      body.define_singleton_method(:read) { reading.resolve(true) && chunk.wait }
      body.define_singleton_method(:close) do |error = nil|
        log << error.class
        release.wait
        log << :closed
      rescue Async::Cancel
        log << :cancelled
      end
      serving = task.async { connection.each { Protocol::HTTP::Response[200, {}, body] } }
      id = send_request(client, "/page")
      reading.wait
      reset = Protocol::HTTP2::ResetStreamFrame.new(id)
      reset.pack(Protocol::HTTP2::Error::CANCEL)
      client.write_frame(reset)
      wait_until(task, "the close") { log.any? }
      # Written after the turn that handles what the reset queued.
      connection.goaway_notice("flush").wait
      release.resolve(true)
      wait_until(task, "the close's end") { log.size == 2 }
      expect(log).to eq([Protocol::HTTP2::StreamError, :closed])
    ensure
      serving&.stop
      connection&.close
      client&.close
      AsyncHelpers::INTERNAL.raw_close(raw) if raw
      bound&.close
    end
  end

  # Both as on today's engine, where the failed output task would also fail a
  # shared example.
  bodies.to_a.product([["is open", 2], ["was closed", 0]]).each do |(name, make), (request, code)|
    it "resets a complete response with code #{code} when #{name} fails to close and the request #{request}" do
      reactor do |task|
        bound, socket, raw = socket_pair
        client, connection = owned_pair(task, socket, raw)
        resets = []
        client.define_singleton_method(:receive_reset_stream) { |frame| resets << frame.unpack }
        body = make.call
        body.define_singleton_method(:close) { |_error = nil| raise "close failed" }
        serving = task.async do
          connection.each do |incoming|
            incoming.body.close if code.zero?
            Protocol::HTTP::Response[200, {}, body]
          end
        end
        send_request(client, "/page", [])
        wait_until(task, "the reset") { resets.any? }
        expect(resets).to eq([code])
      ensure
        serving&.stop
        connection&.close
        client&.close
        AsyncHelpers::INTERNAL.raw_close(raw) if raw
        bound&.close
      end
    end
  end

  # The codes of today's engine, where the failed output task would also fail a
  # shared example.
  { "application/grpc" => { "a body that exhausts a resource" => 11, "trailers over gRPC's field limit" => 11 },
    "application/grpc-web" => { "a body that exhausts a resource" => 11, "trailers over gRPC's field limit" => 2 },
    "text/plain" => { "a body that exhausts a resource" => 2 } }.each do |content_type, responses|
    responses.each do |what, code|
      it "resets an #{content_type} response with #{what} with code #{code}" do
        reactor do |task|
          bound, socket, raw = socket_pair
          client, connection = owned_pair(task, socket, raw)
          reset = Async::Promise.new
          client.define_singleton_method(:receive_reset_stream) { |frame| reset.resolve(frame.unpack) }
          headers = Protocol::HTTP::Headers.new
          body = Protocol::HTTP::Body::Readable.new
          body.define_singleton_method(:read) do
            raise ConnectRPC::Error.new(:resource_exhausted, "full") if what.include?("body")

            headers.add("x-large", "p" * 65_536) && nil
          end
          serving = task.async { connection.each { Protocol::HTTP::Response[200, headers, body] } }
          send_request(client, "/page", [["content-type", content_type]])
          expect(task.with_timeout(2) { reset.wait }).to eq(code)
        ensure
          serving&.stop
          connection&.close
          client&.close
          AsyncHelpers::INTERNAL.raw_close(raw) if raw
          bound&.close
        end
      end
    end
  end

  # What waits on the engine then is woken with the engine's own error, the
  # reader's EOF.
  it "closes a response body whose write waits for credit with the retirement's error" do
    reactor do |task|
      reason = IOError.new("retired")
      waiting = false
      body = Protocol::HTTP::Body::Readable.new
      # Its write parks before another task runs.
      body.define_singleton_method(:read) { (waiting = true) && "chunk" }
      error, = retire_during(task, body, reason, credit: 0) do |start, _|
        task.async do
          wait_until(task, "the write") { waiting }
          start.call(lost: true)
        end
      end
      expect(error).to be(reason)
    end
  end

  it "ends a read that waits for the request body with the retirement's error" do
    reactor do |task|
      reason = IOError.new("retired")
      errors = nil
      retire_during(task, Protocol::HTTP::Body::Buffered.wrap("late"), reason, fields: []) do |start, request|
        # Runs once the read waits.
        task.async do |retiring|
          retiring.yield
          start.call(lost: true)
        end
        errors = [read_error(request.body), read_error(request.body)]
      end
      expect(errors).to eq([reason, reason])
    end
  end

  it "still says that a request body was short of its content-length once retirement started" do
    reactor do |task|
      error = nil
      retire_during(task, Protocol::HTTP::Body::Buffered.wrap("late"), IOError.new("retired"),
                    fields: [%w[content-length 10]], content: "four") do |start, request|
        expect(request.body.read).to eq("four")
        start.call(lost: true)
        error = read_error(request.body)
      end
      expect([error.class, error.message]).to eq([EOFError, "Expected 10 bytes, 6 bytes short!"])
    end
  end

  [["GET", bodies.values.first], ["HEAD", bodies.values.first], ["whole", bodies.values.last]].each do |kind, make|
    it "writes no head for a #{kind} response that a handler returns once retirement started" do
      reactor do |task|
        body = make.call
        method = kind == "HEAD" ? "HEAD" : "GET"
        error, frames = retire_during(task, body, IOError.new("retired"), method: method) { |start, _| start.call }
        expect(error).to be_a(AsyncHelpers::INTERNAL::UnusableConnection)
        expect(frames.grep(Protocol::HTTP2::HeadersFrame) + frames.grep(Protocol::HTTP2::DataFrame)).to eq([])
      end
    end
  end

  # Serves one request with the response that the block makes, and returns what
  # its exchange finished with: whether it was delivered, and an error.
  def exchange_result(task, resource: stand_in_resource, method: "GET")
    bound, socket, raw = socket_pair
    client, connection = owned_pair(task, socket, raw, resource: resource)
    finished = Async::Promise.new
    exchange = Struct.new(:http_status).new
    exchange.define_singleton_method(:finish) { |completed, error = nil| finished.resolve([completed, error]) }
    serving = task.async do
      connection.each do |request|
        request.stream.exchange = exchange
        yield request, client
      end
    end
    send_request(client, "/page", method: method)
    task.with_timeout(2) { finished.wait }
  ensure
    serving&.stop
    connection&.close
    client&.close
    AsyncHelpers::INTERNAL.raw_close(raw) if raw
    bound&.close
  end

  # Neither the application nor the connection failed then.
  bodies.each do |name, make|
    it "reports no error for #{name} whose END_STREAM retirement cuts" do
      reactor do |task|
        resource = stand_in_resource
        result = exchange_result(task, resource: resource) do |request, _|
          EngineProbe::Owned::ConnectionProbe.new(request.stream.connection).around_frame do |frame, write|
            next write.call unless frame.is_a?(Protocol::HTTP2::DataFrame) && frame.end_stream?

            resource.define_singleton_method(:finished?) { true }
            raise Errno::EPIPE
          end
          Protocol::HTTP::Response[200, {}, make.call]
        end
        expect(result).to eq([false, nil])
      end
    end
  end

  # The close of a HEAD response's body, before the HEADERS, waits for the reset.
  it "reports no error for a response whose stream the client resets before it starts" do
    reactor do |task|
      result = exchange_result(task, method: "HEAD") do |request, client|
        stream = request.stream
        body = Protocol::HTTP::Body::Buffered.wrap("page")
        body.define_singleton_method(:close) do |_error = nil|
          reset = Protocol::HTTP2::ResetStreamFrame.new(stream.id)
          reset.pack(Protocol::HTTP2::Error::CANCEL)
          client.write_frame(reset)
          Async::Task.current.yield until stream.closed?
        end
        Protocol::HTTP::Response[200, {}, body]
      end
      expect(result).to eq([false, nil])
    end
  end

  # Its head waits for the frame guard when the client's reset comes. As for a
  # response whose head goes alone, that is no failure of the application.
  it "reports no error for a whole response whose stream the client resets before its head is written" do
    reactor do |task|
      release = Async::Promise.new
      closes = []
      result = exchange_result(task) do |request, client|
        stream = request.stream
        probe = EngineProbe::Owned::ConnectionProbe.new(stream.connection)
        task.async { probe.hold_writes { release.wait } }
        task.async do
          wait_until(task, "the response to wait") { probe.waiting_writers.positive? }
          reset = Protocol::HTTP2::ResetStreamFrame.new(stream.id)
          reset.pack(Protocol::HTTP2::Error::CANCEL)
          client.write_frame(reset)
          wait_until(task, "the reset") { stream.closed? }
          release.resolve(true)
        end
        body = AsyncHelpers::INTERNAL::UnaryBody.new(["page"])
        body.define_singleton_method(:close) { |error = nil| closes << error }
        Protocol::HTTP::Response[200, {}, body]
      end
      expect(result).to eq([false, nil])
      expect(closes.map(&:class)).to eq([Protocol::HTTP2::StreamError])
      expect(closes.first.code).to eq(Protocol::HTTP2::Error::CANCEL)
    end
  end

  # What follows is checked with the content, so that a response which cannot
  # end does not begin.
  it "writes nothing of a whole gRPC response whose trailers are over gRPC's field limit" do
    reactor do |task|
      frames = []
      bound, socket, raw = socket_pair
      client, connection = owned_pair(task, socket, raw)
      reset = Async::Promise.new
      client.define_singleton_method(:receive_reset_stream) { |frame| reset.resolve(frame.unpack) }
      EngineProbe::Owned::ConnectionProbe.new(connection).after_flush { |frame| frames << frame }
      serving = task.async do
        connection.each do
          headers = Protocol::HTTP::Headers.new
          headers.trailer!
          headers.add("x-large", "p" * 65_536)
          Protocol::HTTP::Response[200, headers, AsyncHelpers::INTERNAL::UnaryBody.new(["page"])]
        end
      end
      send_request(client, "/page", [%w[content-type application/grpc]])
      expect(task.with_timeout(2) { reset.wait }).to eq(Protocol::HTTP2::Error::ENHANCE_YOUR_CALM)
      expect(frames.grep(Protocol::HTTP2::HeadersFrame) + frames.grep(Protocol::HTTP2::DataFrame)).to eq([])
    ensure
      serving&.stop
      connection&.close
      client&.close
      AsyncHelpers::INTERNAL.raw_close(raw) if raw
      bound&.close
    end
  end

  # The engine's write watchdog ends a connection whose control frame waits too
  # long, with an engine TimeoutError as the cause. The body and retirement get an
  # IOError, as from upstream's watchdog, never an engine error, and the body
  # lets go of its stream. A caller's own timeout of a read ends nothing.
  it "gives a body and retirement an IOError once the write watchdog ends the connection" do
    reactor do |task|
      bound, socket, raw = socket_pair
      clock = ConnectionPeer::FakeClock.new
      aborted = Async::Promise.new
      client, connection = owned_pair(task, socket, raw, resource: stand_in_resource(aborted), clock: clock,
                                                         control_timeout: 7)
      timed_out = Async::Promise.new
      outcome = Async::Promise.new
      serving = task.async do
        connection.each do |request|
          body = request.body
          probe = EngineProbe::Owned::BodyProbe.new(body)
          own = begin
            Async::Task.current.with_timeout(0.05) { body.read }
          rescue Async::TimeoutError => e
            e
          end
          timed_out.resolve([own.class, probe.detached?])
          error = read_error(body)
          outcome.resolve([error, probe.detached?, read_error(body)])
          nil
        end
      end
      send_request(client, "/upload", [%w[content-type application/proto]])
      expect(task.with_timeout(2) { timed_out.wait }).to eq([Async::TimeoutError, false])
      # A writer holds the frame guard, so the PING's ACK stays queued, and
      # its deadline is 7 s after it was queued.
      held = Async::Promise.new
      release = Async::Promise.new
      holder = task.async do
        EngineProbe::Owned::ConnectionProbe.new(connection).hold_writes do
          held.resolve(true)
          release.wait
        end
      end
      held.wait
      client.send_ping("watchdog")
      wait_until(task, "the write watchdog's sleep") { clock.sleepers.any? { |sleeper| sleeper.due == 7 } }
      clock.advance(7)
      error, detached, again = task.with_timeout(2) { outcome.wait }
      expect([error.class, error.message])
        .to eq([IOError, "A control frame was not written within the control timeout"])
      expect([detached, again]).to eq([true, error])
      expect(task.with_timeout(2) { aborted.wait }).to be_an_instance_of(IOError)
    ensure
      release&.resolve(true)
      holder&.stop
      serving&.stop
      connection&.close
      client&.close
      AsyncHelpers::INTERNAL.raw_close(raw) if raw
      bound&.close
    end
  end

  # Upstream's writer has only the drain's grace left then.
  it "keeps the bound of a control frame that is being written when the peer's GOAWAY ends a drain" do
    reactor do |task|
      bound, socket, raw = socket_pair
      clock = ConnectionPeer::FakeClock.new
      resource = stand_in_resource
      departed = false
      connection = nil
      resource.define_singleton_method(:outlives_peer?) { |_| !departed && connection.goaway_received? }
      resource.define_singleton_method(:peer_departed!) { departed = true }
      resource.define_singleton_method(:peer_departed?) { departed }
      resource.define_singleton_method(:finishing?) { departed }
      resource.define_singleton_method(:draining) { true }
      client, connection = owned_pair(task, socket, raw, resource: resource, clock: clock)
      serving = task.async { connection.each { nil } }
      gate = FrameGate.new(socket, frame_type: Protocol::HTTP2::ResetStreamFrame::TYPE)
      probe = EngineProbe::Owned::ConnectionProbe.new(connection)
      probe.socket = gate
      gate.armed = true
      probe.queue_refusal(99)
      gate.started.dequeue
      client.send_goaway
      wait_until(task, "the reader task's end") { connection.reader_task.finished? }
      expect([departed, gate.writer.finished?]).to eq([true, false])
      wait_until(task, "the write's bound") { clock.sleepers.any? { |sleeper| sleeper.due <= 0.1 } }
      clock.advance(0.1)
      expect(raw.wait_readable(2)).to be_truthy
    ensure
      gate&.release&.enqueue(true)
      serving&.stop
      connection&.close
      client&.close
      AsyncHelpers::INTERNAL.raw_close(raw) if raw
      bound&.close
    end
  end

  # The load soak's observer (bench/lib/load_soak/probes.rb) counts these on the
  # server too. A reset of a stream that already closed comes without one.
  it "tells the engine observer of credit waits and of each reset the peer sends" do
    internal = AsyncHelpers::INTERNAL
    seen = Async::Queue.new
    observer = Object.new.extend(internal::EngineObserver)
    observer.define_singleton_method(:credit_wait) { |stream| seen.enqueue([:credit_wait, stream]) }
    observer.define_singleton_method(:reset_received) { |*arguments| seen.enqueue([:reset_received, *arguments]) }
    allow(internal).to receive(:engine_observer).and_return(observer)
    reactor do |task|
      bound, socket, raw = socket_pair
      # Only the stream's credit runs out, and the client never returns it.
      settings = [[Protocol::HTTP2::Settings::INITIAL_WINDOW_SIZE, 1_000]]
      client, connection = owned_pair(task, socket, raw, client_settings: settings)
      served = Async::Promise.new
      serving = task.async do
        connection.each do |request|
          served.resolve(request.stream)
          Protocol::HTTP::Response[200, {}, ["x" * 2_000]]
        end
      end
      id = send_request(client, "/download")
      stream = task.with_timeout(2) { served.wait }
      expect(task.with_timeout(2) { seen.dequeue }).to eq([:credit_wait, stream])
      expect(stream.end_stream_sent?).to be(false)
      2.times do
        reset = Protocol::HTTP2::ResetStreamFrame.new(id)
        reset.pack(Protocol::HTTP2::Error::CANCEL)
        client.write_frame(reset)
      end
      resets = Array.new(2) { task.with_timeout(2) { seen.dequeue } }
      expect(resets).to eq([[:reset_received, connection, stream, Protocol::HTTP2::Error::CANCEL, false],
                            [:reset_received, connection, nil, Protocol::HTTP2::Error::CANCEL, false]])
    ensure
      serving&.stop
      connection&.close
      client&.close
      internal.raw_close(raw) if raw
      bound&.close
    end
  end

  # A request that ends short of its content-length with trailers that would
  # reset it: the short body's EOFError wins. The engine raises it before it
  # returns the fields, so they never reach the application and are not reset
  # (docs/plans/http2-engine.md).
  { "gRPC" => ["oversized", [%w[content-type application/grpc], %w[te trailers]],
               Array.new(70) { |index| ["x-trailer-#{index}", "p" * 1_000] }],
    "fallback" => ["forbidden", [], [%w[content-type text/plain]]] }.each do |kind, (what, head, fields)|
    it "fails a short #{kind} request body with EOFError and never exposes its #{what} trailers" do
      reactor do |task|
        bound, socket, raw = socket_pair
        client, connection = owned_pair(task, socket, raw, max_header_list_size: 131_072)
        answers = Async::Queue.new
        client.define_singleton_method(:receive_headers) { |_frame| answers.enqueue(:response) }
        client.define_singleton_method(:receive_reset_stream) { |_frame| answers.enqueue(:reset) }
        outcome = Async::Promise.new
        serving = task.async do
          connection.each do |request|
            chunks = []
            error = begin
              while (chunk = request.body.read)
                chunks << chunk
              end
            rescue StandardError => e
              e
            end
            exposed = request.headers.to_a.map(&:last) & fields.map(&:last)
            outcome.resolve([chunks, error, request.headers.trailer?, exposed])
            Protocol::HTTP::Response[200, {}, nil]
          end
        end
        id = send_request(client, "/upload", [*head, %w[content-length 10]])
        data = Protocol::HTTP2::DataFrame.new(id)
        data.pack("body")
        client.write_frame(data)
        trailers = Protocol::HTTP2::HeadersFrame.new(id, Protocol::HTTP2::END_STREAM)
        trailers.pack(client.encode_headers(fields), maximum_size: client.maximum_frame_size)
        client.write_frame(trailers)
        chunks, error, trailer, exposed = task.with_timeout(2) { outcome.wait }
        expect([chunks, error.class, error.message]).to eq([["body"], EOFError, "Expected 10 bytes, 6 bytes short!"])
        expect([trailer, exposed]).to eq([false, []])
        expect(task.with_timeout(2) { answers.dequeue }).to eq(:response)
      ensure
        serving&.stop
        connection&.close
        client&.close
        AsyncHelpers::INTERNAL.raw_close(raw) if raw
        bound&.close
      end
    end
  end

  # protocol-http joins the two and raises Encoding::CompatibilityError, which
  # ends the connection on today's engine.
  it "answers 400 for header fields that protocol-http cannot parse, and keeps the connection" do
    reactor do |task|
      bound, socket, raw = socket_pair
      client, connection = owned_pair(task, socket, raw)
      served = []
      serving = task.async do
        connection.each do |request|
          served << request.path
          Protocol::HTTP::Response[200, {}, nil]
        end
      end
      unparsable = [["authorization", "\u00e9"], ["authorization", "\xff"]]
      statuses = { "/unparsable" => unparsable, "/after" => [] }.map do |path, fields|
        response = client.call(Protocol::HTTP::Request["GET", path, Protocol::HTTP::Headers.new(fields), nil,
                                                       scheme: "http", authority: "127.0.0.1"])
        response.status
      ensure
        response&.close
      end
      expect(statuses).to eq([400, 200])
      expect(served).to eq(["/after"])
    ensure
      serving&.stop
      connection&.close
      client&.close
      AsyncHelpers::INTERNAL.raw_close(raw) if raw
      bound&.close
    end
  end
end
