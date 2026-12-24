# frozen_string_literal: true

require_relative "support/keepalive_client"

RSpec.describe "HTTP/2 server request fields" do
  include KeepaliveClient

  let(:calls) { [] }
  let(:streams) { {} }
  let(:reading) { Async::Promise.new }
  let(:finished) { Async::Promise.new }
  let(:release) { Async::Promise.new }
  let(:protocol_error) { Protocol::HTTP2::Error::PROTOCOL_ERROR }

  def read_upload(request)
    token = request.stream.processing_cancellation
    reading.resolve(request.body.read)
    result = begin
      request.body.read
    rescue StandardError => e
      e
    end
    finished.resolve([result, token.cancelled?, request.headers.trailer.to_a, request.stream.closed?])
  end

  # Reads only once `release` is resolved.
  def read_held(request)
    release.wait
    finished.resolve(request.body.read)
  rescue StandardError => e
    finished.resolve(e)
  end

  def fallback(request)
    calls << [request.path, request.headers.header.to_a]
    streams[request.path] = request.stream
    read_held(request) if request.path == "/held"
    read_upload(request) if request.path == "/upload"
    Protocol::HTTP::Response[200, {}, ["ok"]]
  end

  def with_peer(**)
    reactor do |task|
      rpc = server(echo: lambda { |message, _context|
        calls << :rpc
        message
      })
      host = ConnectRPC::Async::Host.new(server: rpc, fallback: method(:fallback), **).start
      peer = keepalive_client(task, host.port)
      yield task, peer
    ensure
      close_keepalive_client(peer)
      host&.close(grace: 0)
    end
  end

  # The client allocates the ID but sends the block outside its stream state.
  def start_request(peer, fields, end_stream: true)
    id = peer.connection.next_stream_id
    raw_headers(peer, id, fields, end_stream: end_stream)
    id
  end

  def expect_reset(task, peer, id, code = protocol_error)
    wire = peer.wire
    wait_until(task, "response, reset or EOF for stream #{id}") do
      wire.resets.key?(id) || wire.headers[id].positive? || peer.eof?
    end
    expect(wire.resets[id]).to eq(code)
    expect(wire.headers[id]).to eq(0)
  end

  # Reuse the dynamic table entry from the rejected block, then wait for
  # application dispatch and the complete response before checking the log.
  def healthy_sibling(peer)
    request = Protocol::HTTP::Request["GET", "/healthy", { "x-indexed" => "marker" }, nil,
                                      scheme: "http", authority: "127.0.0.1"]
    response = peer.connection.call(request)
    expect([response.status, response.read]).to eq([200, "ok"])
    expect(calls.last).to eq(["/healthy", [%w[x-indexed marker]]])
    expect(peer.wire.goaways).to be_empty
  ensure
    response&.close
  end

  method = %w[:method POST]
  scheme = %w[:scheme http]
  target = %w[:path /bad]
  authority = %w[:authority localhost]
  normal = [method, scheme, target, authority]
  connect = [%w[:method CONNECT], authority]
  protocol = %w[:protocol websocket]
  malformed = {
    "missing method" => [scheme, target],
    "missing scheme" => [method, target],
    "missing path" => [method, scheme],
    "empty method" => [[":method", ""], scheme, target],
    "invalid method" => [[":method", "P OST"], scheme, target],
    "empty scheme" => [method, [":scheme", ""], target],
    "invalid scheme" => [method, %w[:scheme 1http], target],
    "empty path" => [method, scheme, [":path", ""]],
    "control in pseudo value" => [method, scheme, [":path", "/bad\r"]],
    "response pseudo" => [*normal, %w[:status 200]],
    "unknown pseudo" => [*normal, %w[:other no]],
    "repeated pseudo" => [*normal, authority],
    "late pseudo" => [method, scheme, %w[x-a b], target],
    "protocol without CONNECT" => [*normal, protocol],
    "plain CONNECT with scheme" => [*connect, scheme],
    "plain CONNECT with path" => [*connect, target],
    "CONNECT without authority" => [connect.first],
    "extended CONNECT with empty authority" => [connect.first, [":authority", ""], scheme, target, protocol],
    "extended CONNECT without authority" => [connect.first, scheme, target, protocol],
    "extended CONNECT without path" => [*connect, scheme, protocol],
    "extended CONNECT without scheme" => [*connect, target, protocol],
    "extended CONNECT with empty protocol" => [*connect, scheme, target, [":protocol", ""]],
    "extended CONNECT with invalid protocol" => [*connect, scheme, target, %w[:protocol bad/name]],
    "duplicate TE" => [*normal, %w[te trailers], %w[te trailers]],
    "negative length" => [*normal, %w[content-length -1]],
    "length too long to convert" => [*normal, ["content-length", "1" * 21]],
    "duplicate length" => [*normal, %w[content-length 0], %w[content-length 0]]
  }
  regular = {
    "uppercase" => %w[X-Test a], "space" => ["x y", "a"], "colon" => %w[x:y a],
    "empty name" => ["", "a"], "separator" => %w[x/y a], "non-ASCII name" => ["x-\xff".b, "a"],
    "CR" => ["x", "a\rb"], "LF" => ["x", "a\n b"],
    "NUL" => ["x", "a\0b"],
    "control" => ["x", "\x1f"], "DEL" => ["x", "\x7f"],
    "bad TE" => %w[te gzip], "empty TE" => ["te", ""], "list TE" => ["te", "trailers, trailers"],
    "invalid length" => %w[content-length garbage], "non-ASCII TE" => ["te", "trailer\xff".b]
  }
  %w[connection transfer-encoding keep-alive proxy-connection upgrade].each { |name| regular[name] = [name, "close"] }
  regular.each { |rule, field| malformed[rule] = [*normal, field] }

  malformed["connection field on RPC"] = [method, scheme, [":path", AsyncHelpers::ECHO::ECHO.path],
                                          %w[content-type application/proto], %w[upgrade h2c]]
  malformed.each do |rule, fields|
    it "rejects #{rule} before dispatch" do
      with_peer do |task, peer|
        id = start_request(peer, [*fields, %w[x-indexed marker]])
        expect_reset(task, peer, id)
        healthy_sibling(peer)
        expect(calls.size).to eq(1)
        expect(peer.wire.reset_counts).to eq(id => 1)
      end
    end
  end

  it "resets a plain CONNECT without scheme or path and never calls the fallback" do
    with_peer do |task, peer|
      id = start_request(peer, connect)
      expect_reset(task, peer, id)
      healthy_sibling(peer)
      expect(calls.size).to eq(1)
    end
  end

  it "dispatches a valid RPC with an empty message" do
    with_peer do |task, peer|
      id = start_request(peer, request_headers(AsyncHelpers::ECHO::ECHO.path))
      wait_until(task, "RPC response") { peer.wire.headers[id].positive? }
      expect(calls).to eq([:rpc])
    end
  end

  it "accepts token punctuation, mixed case TE trailers, whitespace and opaque field bytes" do
    with_peer do |task, peer|
      fields = [%w[te TrAiLeRs], ["x!#$%&'*+-.^_`|~", " \ta\tb\t "], ["x-opaque", "\xff".b],
                ["content-type", "text/\xff".b]]
      id = start_request(peer, [%w[:method M-SEARCH], %w[:scheme x+1.-], target, *fields])
      wait_until(task, "fallback response or EOF") { peer.wire.headers[id].positive? || peer.eof? }
      expect(calls).to eq([["/bad", fields]])
      healthy_sibling(peer)
    end
  end

  trailers = regular.merge("pseudo" => target, "forbidden trailer" => %w[content-type text/plain],
                           "nonfinal second HEADERS" => %w[x-field value])
  trailers.each do |rule, field|
    it "fails the dispatched reader and publishes no trailers for #{rule}" do
      with_peer do |task, peer|
        id = start_request(peer, request_headers("/upload"), end_stream: false)
        raw_data(peer, id, "started")
        expect(reading.wait).to eq("started")
        final = rule != "nonfinal second HEADERS"
        block = final ? [%w[x-indexed marker], field] : request_headers("/bad", %w[x-indexed marker], field)
        raw_headers(peer, id, block, end_stream: final)
        expect_reset(task, peer, id)
        error, cancelled, received, closed = finished.wait
        expect(error).to be_a(Protocol::HTTP2::StreamError)
        expect(error.code).to eq(protocol_error)
        expect([cancelled, received, closed]).to eq([true, [], true])
        healthy_sibling(peer)
        expect(calls.map(&:first)).to eq(%w[/upload /healthy])
        expect(peer.wire.reset_counts).to eq(id => 1)
      end
    end
  end

  { "a second HEADERS without END_STREAM" => ["application/proto", "/bad", false, :protocol_error],
    "oversized gRPC trailers" => ["application/grpc", "p" * 65_536, true, :calm] }
    .each do |name, (type, value, final, code)|
    it "resets a request with #{name} without holding the reader behind a blocked write" do
      with_peer(max_header_list_size: 131_072) do |task, peer|
        head = [method, scheme, authority, ["content-type", type]]
        sibling, id = %w[/held /upload].map do |path|
          start_request(peer, [*head.first(3), [":path", path], head.last], end_stream: false)
        end
        raw_data(peer, id, "started")
        expect(reading.wait).to eq("started")
        wait_until(task, "both fallback calls") { streams.size == 2 }
        held = Async::Promise.new
        written = Async::Promise.new
        holder = task.async do
          engine_probe(streams["/upload"].connection).hold_writes do
            held.resolve(true)
            written.wait
          end
        end
        held.wait
        raw_headers(peer, id, [["x-large", value]], end_stream: final)
        # The reader applies this reset only once it is done with the block.
        raw_reset(peer, sibling)
        wait_until(task, "the sibling's reset to close its stream") { streams["/held"].closed? }
        error, cancelled, = finished.wait
        expect([error.class, cancelled]).to eq([Protocol::HTTP2::StreamError, true])
        written.resolve(true)
        expect_reset(task, peer, id, code == :calm ? KeepaliveClient::ENHANCE_YOUR_CALM : protocol_error)
      ensure
        written&.resolve(true)
        release.resolve(true)
        holder&.wait
      end
    end
  end

  it "reads a content-length with a leading zero as decimal" do
    with_peer do |task, peer|
      id = start_request(peer, request_headers("/upload", %w[content-length 010]), end_stream: false)
      raw_data(peer, id, "0123456789", end_stream: true)
      wait_until(task, "upload response or reset") { peer.wire.data[id].positive? || peer.wire.resets.key?(id) }
      expect([reading.wait, finished.wait.first(2)]).to eq(["0123456789", [nil, false]])
    end
  end

  # The limit counts the length's bytes as they arrived, not as a decimal.
  it "refuses a gRPC head one byte over its field limit whose length has a leading zero" do
    with_peer(max_header_list_size: 131_072) do |task, peer|
      head = [method, scheme, authority, %w[:path /upload], %w[content-type application/grpc], %w[content-length 05]]
      left = 65_537 - head.sum { |name, value| name.bytesize + value.bytesize + 32 } - 39
      id = start_request(peer, [*head, ["x-large", "p" * left]], end_stream: false)
      expect_reset(task, peer, id, KeepaliveClient::ENHANCE_YOUR_CALM)
      expect(calls).to be_empty
    end
  end

  it "gives a reader that comes after oversized gRPC trailers' reset none of the content" do
    with_peer(max_header_list_size: 131_072) do |task, peer|
      head = [method, scheme, authority, %w[:path /held], %w[content-type application/grpc]]
      id = start_request(peer, head, end_stream: false)
      raw_data(peer, id, "buffered")
      wait_until(task, "the fallback call") { calls.any? }
      raw_headers(peer, id, [["x-large", "p" * 65_536]], end_stream: true)
      expect_reset(task, peer, id, KeepaliveClient::ENHANCE_YOUR_CALM)
      release.resolve(true)
      error = finished.wait
      expect(error).to be_a(Protocol::HTTP2::StreamError)
      expect(error.code).to eq(KeepaliveClient::ENHANCE_YOUR_CALM)
    ensure
      release.resolve(true)
    end
  end

  it "gives a reader that comes after a forbidden trailer's reset none of the content" do
    with_peer do |task, peer|
      id = start_request(peer, request_headers("/held"), end_stream: false)
      raw_data(peer, id, "buffered")
      wait_until(task, "the fallback call") { calls.any? }
      raw_headers(peer, id, [%w[content-type text/plain]], end_stream: true)
      expect_reset(task, peer, id)
      release.resolve(true)
      error = finished.wait
      expect(error).to be_a(Protocol::HTTP2::StreamError)
      expect(error.code).to eq(protocol_error)
    ensure
      release.resolve(true)
    end
  end

  [[5, 3], [3, 1]].each do |high, low|
    it "sends a connection error when stream #{low} opens after #{high}" do
      with_peer do |task, peer|
        1.step(high, 2) { peer.connection.next_stream_id }
        raw_headers(peer, high, request_headers("/upload"))
        raw_data(peer, high, "started")
        expect(reading.wait).to eq("started")
        raw_headers(peer, low, request_headers("/bad"), end_stream: true)
        send_ping(peer, "ordering")
        wire = peer.wire
        wait_until(task, "GOAWAY, EOF or subsequent PING ACK") do
          wire.goaways.any? || peer.eof? || wire.acks.include?("ordering")
        end
        expect(wire.goaways.map { |id, code, _| [id, code] }).to eq([[high, protocol_error]])
        expect(calls.map(&:first)).to eq(["/upload"])
      end
    end
  end

  it "accepts trailers on an open lower stream and decodes late trailers on a refused one" do
    with_peer(max_concurrent_streams: 1) do |task, peer|
      open = start_request(peer, request_headers("/upload"), end_stream: false)
      raw_data(peer, open, "started")
      expect(reading.wait).to eq("started")
      refused = start_request(peer, request_headers("/bad"), end_stream: false)
      expect_reset(task, peer, refused, KeepaliveClient::REFUSED_STREAM)
      later = start_request(peer, request_headers("/later"))
      expect_reset(task, peer, later, KeepaliveClient::REFUSED_STREAM)
      raw_headers(peer, refused, [%w[x-indexed marker]], end_stream: true)
      raw_headers(peer, open, [%w[x-good trailer]], end_stream: true)
      expect(finished.wait.first(3)).to eq([nil, false, [%w[x-good trailer]]])
      wait_until(task, "upload response") { peer.wire.data[open].positive? }
      healthy_sibling(peer)
      expect(calls.map(&:first)).to eq(%w[/upload /healthy])
    end
  end
end
