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
    %i[finished? finishing? outlives_peer?].each { |name| resource.define_singleton_method(name) { |*| false } }
    %i[retirement_error upkeep frame_read stream_opened ping_acknowledged].each do |name|
      resource.define_singleton_method(name) { |*| nil }
    end
    resource
  end

  # An owned server connection on `socket` and a stock client on `raw`, both
  # reading.
  def owned_pair(task, socket, raw, resource: stand_in_resource, clock: ConnectRPC::HTTP2::Timing::Monotonic,
                 write_timeout: nil, max_header_list_size: 65_536)
    connection = EngineProbe::Owned.adapter.server(
      IO::Stream(socket), resource: resource, admission: nil, stream_limit: 100,
                          max_header_list_size: max_header_list_size,
                          windows: { stream: 65_535, connection: 65_535 },
                          clock: clock, control_timeout: nil, write_timeout: write_timeout
    )
    setup = task.async { connection.setup }
    client = Async::HTTP::Protocol::HTTP2::Client.new(IO::Stream(raw))
    client.send_connection_preface(AsyncHelpers::INTERNAL.settings(128))
    client.read_in_background(parent: task)
    setup.wait
    connection.start_reading
    connection.start_control(task)
    [client, connection]
  end

  # Returns the stream id. With `fields`, a POST whose body follows.
  def send_request(client, path, fields = nil)
    id = client.next_stream_id
    frame = Protocol::HTTP2::HeadersFrame.new(id, fields ? 0 : Protocol::HTTP2::END_STREAM)
    frame.pack(client.encode_headers([[":method", fields ? "POST" : "GET"], [":scheme", "http"],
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

  # The engine's write watchdog ends a connection whose frame write stalls,
  # with an engine TimeoutError as the cause. The body and retirement get an
  # IOError, as from upstream's watchdog, never an engine error, and the body
  # lets go of its stream. A caller's own timeout of a read ends nothing.
  it "gives a body and retirement an IOError once the write watchdog ends the connection" do
    reactor do |task|
      bound, socket, raw = socket_pair
      clock = ConnectionPeer::FakeClock.new
      aborted = Async::Promise.new
      client, connection = owned_pair(task, socket, raw, resource: stand_in_resource(aborted), clock: clock,
                                                         write_timeout: 7)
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
      expect([error.class, error.message]).to eq([IOError, "A frame was not written within the frame write timeout"])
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

  # A gRPC request that ends short of its content-length with trailers over
  # gRPC's field limit: the short body's EOFError wins. The engine raises it
  # before it returns the fields, so they never reach the application and are
  # not reset with ENHANCE_YOUR_CALM (docs/plans/http2-engine.md).
  it "fails a short gRPC request body with EOFError and never exposes its oversized trailers" do
    reactor do |task|
      bound, socket, raw = socket_pair
      client, connection = owned_pair(task, socket, raw, max_header_list_size: 131_072)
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
          outcome.resolve([chunks, error, request.headers.trailer?, request.headers.include?("x-trailer-0")])
          nil
        end
      end
      id = send_request(client, "/upload", [%w[content-type application/grpc], %w[te trailers],
                                            %w[content-length 10]])
      data = Protocol::HTTP2::DataFrame.new(id)
      data.pack("body")
      client.write_frame(data)
      trailers = Protocol::HTTP2::HeadersFrame.new(id, Protocol::HTTP2::END_STREAM)
      fields = Array.new(70) { |index| ["x-trailer-#{index}", "p" * 1_000] }
      trailers.pack(client.encode_headers(fields), maximum_size: client.maximum_frame_size)
      client.write_frame(trailers)
      chunks, error, trailer, exposed = task.with_timeout(2) { outcome.wait }
      expect([chunks, error.class, error.message]).to eq([["body"], EOFError, "Expected 10 bytes, 6 bytes short!"])
      expect([trailer, exposed]).to eq([false, false])
    ensure
      serving&.stop
      connection&.close
      client&.close
      AsyncHelpers::INTERNAL.raw_close(raw) if raw
      bound&.close
    end
  end
end
