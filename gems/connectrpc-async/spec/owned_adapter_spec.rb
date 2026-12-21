# frozen_string_literal: true

# What only the owned engine's adapter (lib/connectrpc/async/owned.rb) decides,
# without a Host around it. These run when CONNECTRPC_ASYNC_H2_ENGINE=owned
# selects it.
RSpec.describe "Owned HTTP/2 adapter" do
  # The resource of a connection that is not retiring: what a dispatch worker
  # reports to it, and the progress it waits on.
  def stand_in_resource
    resource = Object.new
    progress = Async::Condition.new
    resource.define_singleton_method(:progress) { progress }
    resource.define_singleton_method(:changed) { progress.signal }
    %i[track maintain].each { |name| resource.define_singleton_method(name) { |task, **| task } }
    %i[finished? finishing? outlives_peer?].each { |name| resource.define_singleton_method(name) { |*| false } }
    %i[retirement_error upkeep frame_read stream_opened ping_acknowledged abort].each do |name|
      resource.define_singleton_method(name) { |*| nil }
    end
    resource
  end

  # An owned server connection on `socket` and a stock client on `raw`, both
  # reading.
  def owned_pair(task, socket, raw)
    connection = EngineProbe::Owned.adapter.server(
      IO::Stream(socket), resource: stand_in_resource, admission: nil, stream_limit: 100,
                          max_header_list_size: 65_536, windows: { stream: 65_535, connection: 65_535 },
                          clock: ConnectRPC::HTTP2::Timing::Monotonic, control_timeout: nil, write_timeout: nil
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

  def send_request(client, path)
    frame = Protocol::HTTP2::HeadersFrame.new(client.next_stream_id, Protocol::HTTP2::END_STREAM)
    frame.pack(client.encode_headers([[":method", "GET"], [":scheme", "http"], [":authority", "127.0.0.1"],
                                      [":path", path]]))
    client.write_frame(frame)
  end

  # The session refuses at dispatch with REFUSAL. Its reset is the delivery,
  # so a reset that the connection could not write leaves it undelivered.
  it "reports a dispatch refusal undelivered when its reset is never written" do
    reactor do |task|
      bound = IO::Endpoint.tcp("127.0.0.1", 0).bound
      listener = bound.sockets.first
      raw = IO::Endpoint.tcp("127.0.0.1", listener.local_address.ip_port).connect
      socket, = listener.accept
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
end
