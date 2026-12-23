# frozen_string_literal: true

require_relative "support/keepalive_client"

# How a Host's HTTP/2 streams end on each engine: what a stream leaves behind
# on its connection, when its response body's close runs, and what error the
# connection retires with.
RSpec.describe "HTTP/2 server stream ends" do
  include KeepaliveClient

  # Records [path, outcome] for each body close, and holds "/close"'s close
  # until `release`: a body close may yield after END_STREAM, as a Rack
  # fallback's completion callbacks do.
  let(:events) { [] }
  let(:release) { Async::Promise.new }
  let(:fallback) do
    events = self.events
    release = self.release
    lambda do |request|
      request.stream.exchange = recorder(events)
      body = Protocol::HTTP::Body::Buffered.new(["ok"])
      if request.path == "/close"
        body.define_singleton_method(:close) do |error = nil|
          events << :close_started
          begin
            release.wait
          rescue Async::Cancel
            events << :close_cancelled
            raise
          end
          events << :close_finished
          super(error)
        end
      end
      Protocol::HTTP::Response[200, {}, body]
    end
  end

  # Stands in for the session's exchange, which a fallback request has none of.
  def recorder(events)
    exchange = Object.new
    exchange.define_singleton_method(:http_status=) { |_status| nil }
    exchange.define_singleton_method(:finish) { |completed, _error = nil| events << [:delivered, completed] }
    exchange
  end

  # Yields the first client's resource, that client, and the host's port.
  def with_host(task)
    host = ConnectRPC::Async::Host.new(server: server, fallback: fallback, idle_timeout: nil,
                                       keepalive: ConnectRPC::Async::ServerKeepalive.new(time: nil)).start
    client = keepalive_client(task, host.port)
    ping_through(task, client, "connectd")
    yield host_session(host).instance_variable_get(:@resources).first, client, host.port
  ensure
    release.resolve(true) unless release.resolved?
    close_keepalive_client(client)
    host&.close(grace: 0)
  end

  def get(client, path)
    request = Protocol::HTTP::Request["GET", path, Protocol::HTTP::Headers.new, nil,
                                      scheme: "http", authority: "127.0.0.1"]
    response = client.connection.call(request)
    [response.status, response.read]
  ensure
    response&.close
  end

  # Each stream's HEADERS and RST_STREAM in one write, so the server reads the
  # reset before any dispatch takes the stream. Returns the stream ids.
  def rapid_reset(client, count)
    connection = client.connection
    ids = Array.new(count) { connection.next_stream_id }
    connection.write_frames do |framer|
      ids.each do |id|
        headers = Protocol::HTTP2::HeadersFrame.new(id, Protocol::HTTP2::END_STREAM)
        headers.pack(connection.encode_headers([[":method", "GET"], [":scheme", "http"],
                                                [":authority", "127.0.0.1"], [":path", "/reset"]]))
        reset = Protocol::HTTP2::ResetStreamFrame.new(id)
        reset.pack(KeepaliveClient::CANCEL)
        [headers, reset].each { |frame| framer.write_frame(frame) }
      end
    end
    ids
  end

  it "keeps nothing of streams that the peer reset before dispatch" do
    reactor do |task|
      with_host(task) do |resource, client|
        ids = rapid_reset(client, 200)
        expect(get(client, "/after")).to eq([200, "ok"])
        probe = engine_probe(resource.connection)
        barrier = ids.last + 2
        wait_until(task, "the barrier stream's end; streams #{probe.stream_ids.size}") do
          !probe.stream_ids.include?(barrier)
        end
        expect(probe.stream_ids).to be_empty
      end
    end
  end

  # The stream is complete once END_STREAM is written, which must not cut
  # short the body's close that follows it.
  it "finishes a response body's close after END_STREAM before it reports delivery" do
    reactor do |task|
      with_host(task) do |_resource, client|
        expect(get(client, "/close")).to eq([200, "ok"])
        wait_until(task, "the body's close") { events.include?(:close_started) }
        # The request and response have both ended, so the stream closes; a
        # PING's round trip lets the server act on that before the release.
        ping_through(task, client, "complete")
        release.resolve(true)
        wait_until(task, "delivery") { events.any?(Array) }
        expect(events).to eq([:close_started, :close_finished, [:delivered, true]])
      end
    end
  end

  # A WINDOW_UPDATE that takes the connection's send window past 2^31-1 is
  # a connection FLOW_CONTROL_ERROR, which retirement reports in the error
  # class that today's engine raises.
  it "retires a connection that failed flow control with protocol-http2's error" do
    reactor do |task|
      with_host(task) do |resource, client|
        raw_window_update(client, 0, KeepaliveClient::MAXIMUM_WINDOW)
        wait_until(task, "GOAWAY or EOF") { client.wire.goaways.any? || client.eof? }
        wait_until(task, "retirement") { resource.finished? }
        expect(resource.retirement_error).to be_a(Protocol::HTTP2::FlowControlError)
      end
    end
  end

  # The owned engine allows 1,000 such resets with 100 streams, and takes one back
  # for each stream that a dispatch gets first, as the reader yields in between.
  it "retires only the connection whose client resets too many streams before their dispatch" do
    reactor do |task|
      with_host(task) do |resource, client, port|
        sibling = keepalive_client(task, port)
        expect(get(sibling, "/before")).to eq([200, "ok"])
        rapid_reset(client, 2_000)
        wait_until(task, "GOAWAY") { client.wire.goaways.any? }
        wait_until(task, "retirement") { resource.finished? }
        expect(resource.retirement_error).to be_a(Protocol::HTTP2::ProtocolError)
          .and have_attributes(message: "Too many streams reset before they were accepted",
                               code: Protocol::HTTP2::ENHANCE_YOUR_CALM)
        expect(get(sibling, "/after")).to eq([200, "ok"])
      ensure
        close_keepalive_client(sibling)
      end
    end
  end
end
