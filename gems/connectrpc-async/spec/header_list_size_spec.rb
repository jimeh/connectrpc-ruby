# frozen_string_literal: true

require_relative "support/keepalive_client"

RSpec.describe "HTTP/2 server header list size" do
  include KeepaliveClient

  # 3,900 bytes keeps the bomb entry, the request's :authority and a short
  # :path together in the 4,096-byte HPACK dynamic table, so a later request
  # references the bomb's entry by index.
  let(:bomb_value) { "b" * 3_900 }
  let(:seen) { [] }
  let(:streams) { {} }
  let(:release) { Async::Promise.new }
  let(:closing) { Async::Promise.new }
  let(:close_release) { Async::Promise.new }
  # Records each call and its stream. "/hold" waits for `release`. "/close"
  # answers with a body whose close resolves `closing`, then waits for
  # `close_release`; a HEAD response closes it inside the frame guard. A body
  # read that fails, as on a reset stream, still returns a response, so a
  # response written after a reset would show on the wire.
  let(:fallback) do
    seen = self.seen
    streams = self.streams
    release = self.release
    held_close = method(:held_close)
    lambda do |request|
      seen << [request.path, request.headers.to_h.except("content-length")]
      streams[request.path] = request.stream
      release.wait if request.path == "/hold"
      begin
        request.read
      rescue StandardError
        nil
      end
      Protocol::HTTP::Response[200, {}, request.path == "/close" ? held_close.call : ["ok"]]
    end
  end

  def held_close
    body = Protocol::HTTP::Body::Buffered.new(["held"])
    closing = self.closing
    close_release = self.close_release
    body.define_singleton_method(:close) do |error = nil|
      closing.resolve(true) unless closing.resolved?
      close_release.wait
      super(error)
    end
    body
  end

  def with_host(task, **)
    host = ConnectRPC::Async::Host.new(server: server, fallback: fallback, idle_timeout: nil,
                                       keepalive: ConnectRPC::Async::ServerKeepalive.new(time: nil), **).start
    client = keepalive_client(task, host.port)
    yield host, client
  ensure
    close_keepalive_client(client)
    host&.close(grace: 0)
  end

  def get(client, path, fields)
    request = Protocol::HTTP::Request["GET", path, Protocol::HTTP::Headers.new(fields), nil,
                                      scheme: "http", authority: "127.0.0.1"]
    response = client.connection.call(request)
    [response.status, response.read]
  ensure
    response&.close
  end

  # The result, or the error of a request the connection could not carry.
  def attempt
    yield
  rescue StandardError => e
    e
  end

  def pseudo(path, method = "POST")
    [[":method", method], [":scheme", "http"], [":authority", "127.0.0.1"], [":path", path]]
  end

  def pads(count, name = "x-pad", size: 1_000) = Array.new(count) { |index| ["#{name}-#{index}", "p" * size] }

  def bomb(count) = Array.new(count) { ["x-bomb", bomb_value] }

  # A field the client's encoder inserts into the dynamic table after a
  # bomb has taken the list over the limit.
  def tail = %w[x-tail after-limit]

  # The encoded block and its HEADERS plus CONTINUATION frames, encoded with
  # the client's own HPACK context ahead of the write.
  def bomb_frames(client, stream_id, fields)
    connection = client.connection
    frame = Protocol::HTTP2::HeadersFrame.new(stream_id, Protocol::HTTP2::END_STREAM)
    frame.pack(connection.encode_headers(fields), maximum_size: connection.maximum_frame_size)
    frame
  end

  # A raw block, split into HEADERS plus CONTINUATION frames.
  def raw_frames(stream_id, block)
    frame = Protocol::HTTP2::HeadersFrame.new(stream_id, Protocol::HTTP2::END_STREAM)
    frame.pack(block, maximum_size: 16_384)
    frame
  end

  def write_frame_group(client, frame)
    client.connection.write_frames { |framer| framer.write_frame(frame) }
  end

  def fragments(frame)
    count = 0
    while frame
      count += 1
      frame = frame.continuation
    end
    count
  end

  def header_list_size(fields) = fields.sum { |name, value| name.bytesize + value.bytesize + 32 }

  def wait_for_stream(task, client, id)
    wire = client.wire
    wait_until(task, "a response to, or reset of, stream #{id}, or GOAWAY") do
      wire.headers[id].positive? || wire.resets.key?(id) || wire.goaways.any?
    end
  end

  def wait_for_goaway(task, client)
    wait_until(task, "GOAWAY or a response", within: 8) { client.wire.goaways.first || client.wire.headers.any? }
  end

  # How long, once `frame` is written on the first connection, until a
  # request on a second connection has completed and the first connection
  # has its verdict, GOAWAY or a response. Counting the verdict too keeps a
  # schedule that serves the second connection before a stalled decode from
  # passing.
  def latency_beside(task, host, client, frame)
    other = keepalive_client(task, host.port)
    expect(get(other, "/warm", [])).to eq([200, "ok"])
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    write_frame_group(client, frame)
    expect(get(other, "/other", [])).to eq([200, "ok"])
    wait_for_goaway(task, client)
    Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
  ensure
    close_keepalive_client(other)
  end

  # A connection that fails without GOAWAY ends at EOF instead.
  def wait_for_verdict(task, client, id)
    wire = client.wire
    wait_until(task, "GOAWAY, EOF or a response to stream #{id}") do
      wire.goaways.any? || client.eof? || wire.headers[id].positive?
    end
  end

  # Records each call of the host session's lifecycle factory, by request
  # path, and of its rejection hook, as :rejected.
  def observe_hooks(host)
    session = host.instance_variable_get(:@session)
    calls = []
    factory = session.instance_variable_get(:@lifecycle_factory)
    session.instance_variable_set(:@lifecycle_factory, lambda do |request|
      calls << request.path
      factory&.call(request)
    end)
    hook = session.instance_variable_get(:@on_request_rejected)
    session.instance_variable_set(:@on_request_rejected, lambda do
      calls << :rejected
      hook&.call
    end)
    calls
  end

  # A unique 8-byte PING's ACK proves the server read and answered everything
  # before it, unless the connection ended first.
  def ping_or_end(task, client, payload)
    send_ping(client, payload)
    wire = client.wire
    wait_until(task, "ACK for #{payload.inspect}, GOAWAY or EOF") do
      wire.acks.include?(payload) || wire.goaways.any? || client.eof?
    end
  end

  it "advertises SETTINGS_MAX_HEADER_LIST_SIZE, 64 KiB by default or as configured" do
    reactor do |task|
      with_host(task) do |_host, client|
        wait_until(task, "server SETTINGS") { client.wire.settings.first }
        expect(client.wire.settings.first.to_h[Protocol::HTTP2::Settings::MAXIMUM_HEADER_LIST_SIZE]).to eq(65_536)
      end
      with_host(task, max_header_list_size: 8_192) do |_host, client|
        wait_until(task, "server SETTINGS") { client.wire.settings.first }
        expect(client.wire.settings.first.to_h[Protocol::HTTP2::Settings::MAXIMUM_HEADER_LIST_SIZE]).to eq(8_192)
      end
    end
  end

  it "answers a single-fragment bomb with 431 and keeps HPACK in sync for the next request" do
    reactor do |task|
      with_host(task) do |_host, client|
        fields = [*bomb(12_000), tail]
        encoded = Protocol::HPACK::Compressor.new(String.new.b, Protocol::HPACK::Context.new).encode(fields)
        expect(encoded.bytesize).to be < 16_000
        encoder = client.connection.instance_variable_get(:@encoder)

        expect(get(client, "/bomb", fields)).to eq([431, nil])
        expect(seen).to be_empty

        # The bomb inserted these entries, the tail's past the limit; the next
        # request refers to them by index.
        expect(encoder.table).to include(["x-bomb", bomb_value], tail)
        expect(attempt { get(client, "/after", [["x-bomb", bomb_value], tail]) }).to eq([200, "ok"])
        expect(seen).to eq([["/after", { "x-bomb" => [bomb_value], "x-tail" => ["after-limit"] }]])
        expect(client.wire.goaways).to be_empty
      end
    end
  end

  it "passes a list exactly at the limit and answers one byte over with 431" do
    reactor do |task|
      limit = 8_192
      with_host(task, max_header_list_size: limit) do |_host, client|
        sent = []
        client.connection.define_singleton_method(:encode_headers) do |headers, *rest|
          sent << headers.to_a
          super(headers, *rest)
        end
        expect(get(client, "/exact", [%w[x-pad p]])).to eq([200, "ok"])
        overhead = header_list_size(sent.last) - 1
        padding = "p" * (limit - overhead)

        expect(get(client, "/exact", [["x-pad", padding]])).to eq([200, "ok"])
        expect(header_list_size(sent.last)).to eq(limit)
        expect(seen.last).to eq(["/exact", { "x-pad" => [padding] }])

        expect(get(client, "/exact", [["x-pad", "#{padding}p"]])).to eq([431, nil])
        expect(header_list_size(sent.last)).to eq(limit + 1)
        expect(seen.size).to eq(2)
      end
    end
  end

  it "fails the connection with PROTOCOL_ERROR for a multi-fragment bomb" do
    reactor do |task|
      with_host(task) do |_host, client|
        frame = bomb_frames(client, client.connection.next_stream_id, request_headers("/bomb", *bomb(140_000)))
        expect(fragments(frame)).to eq(9)

        write_frame_group(client, frame)
        wait_for_goaway(task, client)
        expect(client.wire.goaways.first&.[](1)).to eq(Protocol::HTTP2::Error::PROTOCOL_ERROR)
        expect(seen).to be_empty
      end
    end
  end

  # The CONTINUATION boundary decides this: decoded as one fragment, the
  # whole block would be within the first fragment's bound and get 431.
  it "fails the connection with PROTOCOL_ERROR for any CONTINUATION after a list exceeded in HEADERS" do
    reactor do |task|
      with_host(task) do |_host, client|
        frame = bomb_frames(client, client.connection.next_stream_id, request_headers("/bomb", *bomb(13_600)))
        expect(fragments(frame)).to eq(2)
        expect(frame.continuation.length).to be < 1_000

        write_frame_group(client, frame)
        wait_for_goaway(task, client)
        expect(client.wire.goaways.first&.[](1)).to eq(Protocol::HTTP2::Error::PROTOCOL_ERROR)
        expect(seen).to be_empty
      end
    end
  end

  # 420 raw 150-byte values ("~" is longer Huffman-coded) encode to four
  # fragments. About 60 KB of the list precedes the last fragment, which is
  # larger than twice the remaining 5 KB but within x/net's bound, which adds
  # the trailer budget, so the list crosses the limit there and gets 431.
  it "answers a list that crosses the limit in its last fragment with 431, keeping the connection" do
    reactor do |task|
      with_host(task) do |_host, client|
        sibling = client.connection.next_stream_id
        raw_headers(client, sibling, pseudo("/upload"))
        raw_data(client, sibling, "started")
        wait_until(task, "the sibling's fallback call") { streams["/upload"] }
        encoded = []
        client.connection.define_singleton_method(:encode_headers) do |headers, *rest|
          super(headers, *rest).tap { |block| encoded << block.bytesize }
        end

        fields = Array.new(420) { |index| ["x-pad", "#{'~' * 146}#{format('%04d', index)}"] }
        expect(attempt { get(client, "/spread", fields) }).to eq([431, nil])
        expect(encoded.last).to be_between((3 * 16_384) + 1, 4 * 16_384)
        expect(header_list_size(fields)).to be_between(70_000, 80_000)

        raw_data(client, sibling, "", end_stream: true)
        wait_until(task, "the sibling's response") { client.wire.data[sibling].positive? }
        expect(client.wire.goaways).to be_empty
        expect(seen.map(&:first)).to eq(["/upload"])
      end
    end
  end

  it "keeps another connection's latency bounded while a bomb is refused" do
    reactor do |task|
      with_host(task) do |host, client|
        frame = bomb_frames(client, client.connection.next_stream_id, request_headers("/bomb", *bomb(140_000)))
        expect(latency_beside(task, host, client, frame)).to be < 1
        wait_for_goaway(task, client)
        expect(seen.map(&:first)).to eq(%w[/warm /other])
      end
    end
  end

  # One indexed field whose integer runs on for every byte of a
  # HEADERS frame and its eight CONTINUATION frames.
  it "fails the connection with COMPRESSION_ERROR for an HPACK integer bomb, keeping other latency bounded" do
    reactor do |task|
      with_host(task) do |host, client|
        frame = raw_frames(client.connection.next_stream_id, ("\xff" * (9 * 16_384)).b)
        expect(fragments(frame)).to eq(9)

        expect(latency_beside(task, host, client, frame)).to be < 1
        wait_for_goaway(task, client)
        expect(client.wire.goaways.first&.[](1)).to eq(Protocol::HTTP2::Error::COMPRESSION_ERROR)
        expect(seen.map(&:first)).to eq(%w[/warm /other])
      end
    end
  end

  # protocol-hpack resolves an index cut off mid-integer to the entry its
  # bytes so far name. The first request fills the dynamic table, so index
  # 127 names an entry and only the truncation can fail the second.
  it "fails the connection with COMPRESSION_ERROR for a block that ends inside an HPACK integer" do
    reactor do |task|
      with_host(task) do |_host, client|
        context = Protocol::HPACK::Context.new
        encode = ->(fields) { Protocol::HPACK::Compressor.new(String.new.b, context).encode(fields) }
        fill = client.connection.next_stream_id
        fields = pseudo("/fill", "GET") + Array.new(70) { |index| [format("x-f%02d", index), "v"] }
        write_frame_group(client, raw_frames(fill, encode.call(fields)))
        wait_for_stream(task, client, fill)

        truncated = client.connection.next_stream_id
        write_frame_group(client, raw_frames(truncated, encode.call(pseudo("/truncated", "GET")) + "\xff\x80".b))
        wait_for_verdict(task, client, truncated)
        expect(client.wire.goaways.first&.[](1)).to eq(Protocol::HTTP2::Error::COMPRESSION_ERROR)
        expect(seen.map(&:first)).to eq(["/fill"])
      end
    end
  end

  # Nine continuation bytes can carry a value past a C long, which
  # protocol-hpack's table lookup raises RangeError for.
  it "fails the connection with COMPRESSION_ERROR for an HPACK index above 32 bits" do
    reactor do |task|
      with_host(task) do |_host, client|
        stream_id = client.connection.next_stream_id
        write_frame_group(client, raw_frames(stream_id, [0xff, *[0xff] * 8, 0x7f].pack("C*")))
        wait_for_verdict(task, client, stream_id)
        expect(client.wire.goaways.first&.[](1)).to eq(Protocol::HTTP2::Error::COMPRESSION_ERROR)
        expect(seen).to be_empty
      end
    end
  end

  it "resets an over-limit gRPC request with ENHANCE_YOUR_CALM" do
    reactor do |task|
      with_host(task, max_header_list_size: 8_192) do |_host, client|
        stream_id = client.connection.next_stream_id
        headers = [*pseudo("/example.v1.EchoService/Echo"), ["content-type", "application/grpc+proto"],
                   %w[te trailers], *pads(10)]
        raw_headers(client, stream_id, headers, end_stream: true)
        wait_for_stream(task, client, stream_id)
        expect(client.wire.resets[stream_id]).to eq(KeepaliveClient::ENHANCE_YOUR_CALM)
        expect(client.wire.goaways).to be_empty
      end
    end
  end

  # The content-type that marks gRPC can be among the dropped fields.
  %w[application/grpc application/grpc-web+proto].each do |content_type|
    it "resets an over-limit #{content_type} request whose content-type follows the limit" do
      reactor do |task|
        with_host(task, max_header_list_size: 8_192) do |_host, client|
          stream_id = client.connection.next_stream_id
          headers = [*pseudo("/example.v1.EchoService/Echo"), *pads(10), ["content-type", content_type],
                     %w[te trailers]]
          raw_headers(client, stream_id, headers, end_stream: true)
          wait_for_stream(task, client, stream_id)
          expect([client.wire.resets[stream_id], client.wire.headers[stream_id]])
            .to eq([KeepaliveClient::ENHANCE_YOUR_CALM, 0])
          expect(seen).to be_empty
        end
      end
    end
  end

  # The size check comes first: the dropped :path would otherwise make the
  # block a malformed request.
  it "resets an over-limit request whose kept pseudo-header fields are incomplete with ENHANCE_YOUR_CALM" do
    reactor do |task|
      with_host(task, max_header_list_size: 8_192) do |_host, client|
        stream_id = client.connection.next_stream_id
        headers = [*pseudo("/")[0, 3], [":path", "/#{'p' * 8_100}"]]
        expect(header_list_size(headers)).to be > 8_192
        raw_headers(client, stream_id, headers, end_stream: true)
        wait_for_stream(task, client, stream_id)
        expect([client.wire.resets[stream_id], client.wire.headers[stream_id]])
          .to eq([KeepaliveClient::ENHANCE_YOUR_CALM, 0])
        expect(client.wire.goaways).to be_empty
      end
    end
  end

  it "answers 431 while the request body is open and frees the stream's slot" do
    reactor do |task|
      with_host(task, max_header_list_size: 8_192, max_concurrent_streams: 1) do |_host, client|
        wire = client.wire
        stream_id = client.connection.next_stream_id
        raw_headers(client, stream_id, [*pseudo("/open"), *pads(10)])
        wait_until(task, "the 431 stream's reset") { wire.resets.key?(stream_id) || wire.goaways.any? }
        expect([wire.headers[stream_id], wire.resets[stream_id]]).to eq([1, KeepaliveClient::NO_ERROR])

        expect(attempt { get(client, "/later", []) }).to eq([200, "ok"])
        expect(seen.map(&:first)).to eq(["/later"])
      end
    end
  end

  # Today's engine writes a 431 from a worker, which this and the next example
  # hold. The HEAD response's body close holds the frame guard, so the 431
  # worker waits for it after the client resets the 431 stream. That worker
  # still counts toward the stream limit, as host admission would count it.
  it "counts a reset 431 stream toward the stream limit until its worker finishes" do
    reactor do |task|
      with_host(task, max_header_list_size: 8_192, max_concurrent_streams: 2) do |_host, client|
        wire = client.wire
        head = client.connection.next_stream_id
        raw_headers(client, head, pseudo("/close", "HEAD"), end_stream: true)
        wait_until(task, "the HEAD body's close") { closing.resolved? }
        connection = streams["/close"].connection
        expect(guard_waiters(connection).positive?).to be(false)

        held = client.connection.next_stream_id
        raw_headers(client, held, [*pseudo("/held"), *pads(10)], end_stream: true)
        wait_until(task, "the 431 worker to wait for the frame guard") { guard_waiters(connection).positive? }
        stream = engine_probe(connection).stream(held)
        raw_reset(client, held)
        wait_until(task, "the 431 stream's reset") { !engine_probe(connection).stream_ids.include?(held) }

        refused = client.connection.next_stream_id
        raw_headers(client, refused, [*pseudo("/refused"), *pads(10)], end_stream: true)
        wait_until(task, "the server to read the next HEADERS") do
          engine_probe(connection).highest_peer_stream_id == refused
        end
        close_release.resolve(true)
        wait_for_stream(task, client, refused)
        wait_until(task, "the 431 worker to finish") { stream.dispatch_finished? }
        expect([wire.resets[refused], wire.headers[refused], wire.headers[held]])
          .to eq([KeepaliveClient::REFUSED_STREAM, 0, 0])

        # The HEAD stream is closed and the 431 worker finished: two new
        # streams fit.
        wait_until(task, "the HEAD response") { wire.headers[head].positive? }
        uploads = { "/upload-a" => client.connection.next_stream_id, "/upload-b" => client.connection.next_stream_id }
        uploads.each { |path, id| raw_headers(client, id, pseudo(path)) }
        wait_until(task, "both fallback calls, or a reset") do
          uploads.all? { |path, _| streams[path] } || uploads.values.any? { |id| wire.resets.key?(id) }
        end
        expect(uploads.values.map { |id| wire.resets[id] }).to eq([nil, nil])
        expect(seen.map(&:first)).to eq(%w[/close /upload-a /upload-b])
      end
    ensure
      close_release.resolve(true) unless close_release.resolved?
    end
  end

  # A 431 worker whose stream is still open counts once, through the open
  # stream: with the HEAD and 431 streams open, a third stream fits a limit
  # of three.
  it "counts a held 431 stream once while it is still open" do
    reactor do |task|
      with_host(task, max_header_list_size: 8_192, max_concurrent_streams: 3) do |_host, client|
        wire = client.wire
        head = client.connection.next_stream_id
        raw_headers(client, head, pseudo("/close", "HEAD"), end_stream: true)
        wait_until(task, "the HEAD body's close") { closing.resolved? }
        connection = streams["/close"].connection

        held = client.connection.next_stream_id
        raw_headers(client, held, [*pseudo("/held"), *pads(10)], end_stream: true)
        wait_until(task, "the 431 worker to wait for the frame guard") { guard_waiters(connection).positive? }

        fits = client.connection.next_stream_id
        raw_headers(client, fits, pseudo("/fits"), end_stream: true)
        wait_until(task, "the server to read the next HEADERS") do
          engine_probe(connection).highest_peer_stream_id == fits
        end
        expect(engine_probe(connection).stream_ids).to include(head, held, fits)

        close_release.resolve(true)
        wait_for_stream(task, client, fits)
        wait_until(task, "the HEAD and 431 responses") { wire.headers[head].positive? && wire.headers[held].positive? }
        expect([wire.resets[fits], wire.headers[held]]).to eq([nil, 1])
        expect(seen.map(&:first)).to eq(%w[/close /fits])
        expect(attempt { get(client, "/after", []) }).to eq([200, "ok"])
      end
    ensure
      close_release.resolve(true) unless close_release.resolved?
    end
  end

  # Runs the block while a writer of `connection` holds the frame guard.
  def holding_writes(task, connection)
    held = Async::Promise.new
    release = Async::Promise.new
    holder = task.async do
      engine_probe(connection).hold_writes do
        held.resolve(true)
        release.wait
      end
    end
    held.wait
    yield
  ensure
    release.resolve(true)
    holder&.wait
  end

  # The owned engine writes a 431 as a control frame, without a worker. So a
  # 431 that waits takes no place in the stream limit, and is dropped once the
  # client reset its stream.
  it "keeps no stream for a 431 that waits to be written, and drops it once the client resets it" do
    reactor do |task|
      connection = nil
      on_server_connection { |made| connection = made }
      with_host(task, max_header_list_size: 8_192, max_concurrent_streams: 1) do |_host, client|
        wire = client.wire
        ping_through(task, client, "settled1")
        dropped, answered, served = Array.new(3) { client.connection.next_stream_id }
        holding_writes(task, connection) do
          [dropped, answered].each do |id|
            raw_headers(client, id, [*pseudo("/oversized"), *pads(10)], end_stream: true)
          end
          raw_reset(client, dropped)
          raw_headers(client, served, pseudo("/served"), end_stream: true)
          wait_until(task, "the request after the rejected ones") { streams["/served"] }
          expect(wire.headers).to be_empty
        end
        wait_for_stream(task, client, served)
        wait_for_stream(task, client, answered)
        expect(wire.resets).to eq({})
        expect(wire.headers).to eq(answered => 1, served => 1)
      end
    end
  end

  it "ends a connection whose 431s wait past the engine's control frame limit" do
    stub_engine_bound(:queued_control_frames, 8)
    reactor do |task|
      connection = nil
      on_server_connection { |made| connection = made }
      with_host(task, max_header_list_size: 8_192) do |_host, client|
        ping_through(task, client, "settled1")
        holding_writes(task, connection) do
          12.times do
            raw_headers(client, client.connection.next_stream_id, [*pseudo("/oversized"), *pads(10)], end_stream: true)
          end
          wait_until(task, "the connection to end") { connection.closed? }
        end
        wait_until(task, "client EOF") { client.eof? }
        expect(client.wire.headers).to be_empty
      end
    end
  end

  # max_requests: 1 also limits each connection to one stream, so the
  # second connection carries the requests that host admission sees full.
  it "answers 431 without host admission or its hooks while every max_requests slot is held" do
    reactor do |task|
      with_host(task, max_header_list_size: 8_192, max_requests: 1) do |host, client|
        calls = observe_hooks(host)
        raw_headers(client, client.connection.next_stream_id, pseudo("/hold", "GET"), end_stream: true)
        wait_until(task, "the held fallback call") { streams["/hold"] }
        other = keepalive_client(task, host.port)
        refused = other.connection.next_stream_id
        raw_headers(other, refused, pseudo("/refused", "GET"), end_stream: true)
        wait_for_stream(task, other, refused)
        expect(other.wire.resets[refused]).to eq(KeepaliveClient::REFUSED_STREAM)

        expect(attempt { get(other, "/oversized", pads(10)) }).to eq([431, nil])
        expect(calls).to eq(["/hold", :rejected, "/refused"])
      ensure
        release.resolve(true)
        close_keepalive_client(other)
      end
    end
  end

  # protocol-http finds the repeated singleton invalid.
  it "answers 400 without host admission or its hooks while every max_requests slot is held" do
    reactor do |task|
      with_host(task, max_requests: 1) do |host, client|
        calls = observe_hooks(host)
        raw_headers(client, client.connection.next_stream_id, pseudo("/hold", "GET"), end_stream: true)
        wait_until(task, "the held fallback call") { streams["/hold"] }
        other = keepalive_client(task, host.port)
        malformed = [%w[content-type text/plain], %w[content-type text/html]]
        expect(attempt { get(other, "/malformed", malformed).first }).to eq(400)
        expect(calls).to eq(["/hold"])
        expect(seen.map(&:first)).to eq(["/hold"])
      ensure
        release.resolve(true)
        close_keepalive_client(other)
      end
    end
  end

  it "reports a 431 to neither the lifecycle factory nor the rejection hook" do
    reactor do |task|
      with_host(task, max_header_list_size: 8_192) do |host, client|
        calls = observe_hooks(host)
        expect(attempt { get(client, "/oversized", pads(10)) }).to eq([431, nil])
        expect(attempt { get(client, "/after", []) }).to eq([200, "ok"])
        expect(calls).to eq(["/after"])
        expect(seen.map(&:first)).to eq(["/after"])
      end
    end
  end

  it "keeps HPACK in sync after an over-limit block on a stream refused over the stream limit" do
    reactor do |task|
      with_host(task, max_concurrent_streams: 1) do |_host, client|
        open = client.connection.next_stream_id
        raw_headers(client, open, pseudo("/upload"))
        raw_data(client, open, "started")
        wait_until(task, "the open stream's fallback call") { streams["/upload"] }

        refused = client.connection.next_stream_id
        frame = bomb_frames(client, refused, [*pseudo("/bomb"), *bomb(3_000), tail])
        expect(fragments(frame)).to eq(1)
        write_frame_group(client, frame)
        wait_for_stream(task, client, refused)
        expect(client.wire.resets[refused]).to eq(KeepaliveClient::REFUSED_STREAM)

        raw_data(client, open, "", end_stream: true)
        wait_until(task, "the open stream's response") { client.wire.data[open].positive? }
        expect(attempt { get(client, "/after", [["x-bomb", bomb_value], tail]) }).to eq([200, "ok"])
        expect(seen.last).to eq(["/after", { "x-bomb" => [bomb_value], "x-tail" => ["after-limit"] }])
      end
    end
  end

  it "resets a running request whose trailers exceed the limit once, writing no response" do
    reactor do |task|
      with_host(task, max_header_list_size: 8_192) do |_host, client|
        wire = client.wire
        stream_id = client.connection.next_stream_id
        raw_headers(client, stream_id, pseudo("/upload"))
        raw_data(client, stream_id, "body")
        wait_until(task, "the fallback call") { streams["/upload"] }
        raw_headers(client, stream_id, pads(10, "x-trailer"), end_stream: true)
        stream = streams["/upload"]
        wait_until(task, "the dispatch to finish") { stream.dispatch_finished? }
        ping_through(task, client, "trailers")
        expect([wire.reset_counts, wire.resets[stream_id], wire.headers[stream_id], wire.data[stream_id]])
          .to eq([{ stream_id => 1 }, KeepaliveClient::ENHANCE_YOUR_CALM, 0, 0])
        expect(wire.goaways).to be_empty
      end
    end
  end

  # A raised header list limit admits field blocks that core's 64 KiB gRPC field
  # limit still rejects, for native gRPC and gRPC-Web alike.
  %w[application/grpc application/grpc-web+proto].each do |content_type|
    describe "a #{content_type} request over core's field limit under a higher limit" do
      let(:fallback) do
        super_fallback = super()
        lambda do |request|
          next super_fallback.call(request) unless request.path == "/large"

          Protocol::HTTP::Response[200, { "x-large" => "p" * 65_536 }, ["ok"]]
        end
      end

      def grpc_request(path, content_type)
        [*pseudo(path), ["content-type", content_type], %w[te trailers]]
      end

      it "is reset for its headers without a dispatch, keeping the connection" do
        reactor do |task|
          with_host(task, max_header_list_size: 131_072) do |_host, client|
            stream_id = client.connection.next_stream_id
            raw_headers(client, stream_id, [*grpc_request("/upload", content_type), *pads(70)], end_stream: true)
            wait_for_stream(task, client, stream_id)
            expect([client.wire.resets[stream_id], client.wire.headers[stream_id]])
              .to eq([KeepaliveClient::ENHANCE_YOUR_CALM, 0])
            expect(attempt { get(client, "/after", []) }).to eq([200, "ok"])
            expect(seen.map(&:first)).to eq(["/after"])
          end
        end
      end

      # async-http itself sends that reset, after which protocol-http2 would mark
      # the closed stream half-closed again.
      it "is reset for its trailers once, writing no response" do
        reactor do |task|
          with_host(task, max_header_list_size: 131_072) do |_host, client|
            wire = client.wire
            stream_id = client.connection.next_stream_id
            raw_headers(client, stream_id, grpc_request("/upload", content_type))
            raw_data(client, stream_id, "body")
            wait_until(task, "the fallback call") { streams["/upload"] }
            trailers = pads(70, "x-trailer")
            expect(header_list_size(trailers)).to be_between(65_537, 131_072)
            raw_headers(client, stream_id, trailers, end_stream: true)
            stream = streams["/upload"]
            wait_until(task, "the dispatch to finish") { stream.dispatch_finished? }
            ping_through(task, client, "grpctail")
            expect([wire.reset_counts, wire.resets[stream_id], wire.headers[stream_id], wire.data[stream_id]])
              .to eq([{ stream_id => 1 }, KeepaliveClient::ENHANCE_YOUR_CALM, 0, 0])
          end
        end
      end

      # Before the response starts, only native gRPC gets the code that says why.
      it "is reset for the headers of its response" do
        code = content_type == "application/grpc" ? KeepaliveClient::ENHANCE_YOUR_CALM : Protocol::HTTP2::Error::INTERNAL_ERROR
        reactor do |task|
          with_host(task, max_header_list_size: 131_072) do |_host, client|
            stream_id = client.connection.next_stream_id
            raw_headers(client, stream_id, grpc_request("/large", content_type), end_stream: true)
            wait_for_stream(task, client, stream_id)
            expect([client.wire.resets[stream_id], client.wire.headers[stream_id]]).to eq([code, 0])
          end
        end
      end
    end
  end

  # The block arrives with its HEADERS and DATA in one write, so the
  # reader resets the stream before dispatch dequeues its request.
  it "resets a queued request whose trailers exceed the limit, never dispatching it" do
    # Pins that precondition: the reader applies the whole write before it yields.
    stub_engine_bound(:read_batch, 1_000)
    stub_engine_bound(:read_slice, 60)
    reactor do |task|
      with_host(task, max_header_list_size: 8_192) do |_host, client|
        connection = client.connection
        wire = client.wire
        stream_id = connection.next_stream_id
        request = Protocol::HTTP2::HeadersFrame.new(stream_id)
        body = Protocol::HTTP2::DataFrame.new(stream_id)
        trailers = Protocol::HTTP2::HeadersFrame.new(stream_id, Protocol::HTTP2::END_STREAM)
        connection.write_frames do |framer|
          request.pack(connection.encode_headers(pseudo("/queued")))
          body.pack("body")
          trailers.pack(connection.encode_headers(pads(10, "x-trailer")), maximum_size: connection.maximum_frame_size)
          [request, body, trailers].each { |frame| framer.write_frame(frame) }
        end
        wait_for_stream(task, client, stream_id)
        ping_or_end(task, client, "queued!!")
        expect([seen, wire.reset_counts, wire.resets[stream_id], wire.headers[stream_id], wire.data[stream_id]])
          .to eq([[], { stream_id => 1 }, KeepaliveClient::ENHANCE_YOUR_CALM, 0, 0])
        expect(wire.goaways).to be_empty
      end
    end
  end

  it "still resets malformed trailers under the limit with PROTOCOL_ERROR" do
    reactor do |task|
      with_host(task, max_header_list_size: 8_192) do |_host, client|
        stream_id = client.connection.next_stream_id
        raw_headers(client, stream_id, pseudo("/upload"))
        raw_data(client, stream_id, "body")
        wait_until(task, "the fallback call") { streams["/upload"] }
        raw_headers(client, stream_id, [%w[x-trailer ok], %w[X-Upper bad]], end_stream: true)
        wait_for_stream(task, client, stream_id)
        expect([client.wire.resets[stream_id], client.wire.headers[stream_id]])
          .to eq([Protocol::HTTP2::Error::PROTOCOL_ERROR, 0])
      end
    end
  end

  # protocol-http2 resets HEADERS on a half-closed (remote) stream with
  # STREAM_CLOSED; the block must still be decoded for HPACK.
  it "decodes HEADERS on a half-closed stream before resetting it, keeping HPACK in sync" do
    reactor do |task|
      with_host(task) do |_host, client|
        stream_id = client.connection.next_stream_id
        raw_headers(client, stream_id, pseudo("/hold", "GET"), end_stream: true)
        wait_until(task, "the held fallback call") { streams["/hold"] }
        raw_headers(client, stream_id, [%w[x-late late-value]], end_stream: true)
        wait_for_stream(task, client, stream_id)
        expect(client.wire.resets[stream_id]).to eq(Protocol::HTTP2::Error::STREAM_CLOSED)
        release.resolve(true)

        # The client's encoder now refers to x-late by its dynamic table index.
        status = attempt { get(client, "/after", [%w[x-late late-value]]) }
        expect([status, seen.last]).to eq([[200, "ok"], ["/after", { "x-late" => ["late-value"] }]])
      end
    end
  end

  it "fails the connection when a lower stream opens with pseudo-header fields past the limit" do
    reactor do |task|
      with_host(task, max_header_list_size: 8_192) do |_host, client|
        low = client.connection.next_stream_id
        high = client.connection.next_stream_id
        raw_headers(client, high, pseudo("/upload"))
        raw_data(client, high, "started")
        wait_until(task, "the fallback call") { streams["/upload"] }

        raw_headers(client, low, [*pads(10), *pseudo("/late")], end_stream: true)
        send_ping(client, "ordering")
        wait_until(task, "GOAWAY or the PING ACK") { client.wire.goaways.any? || client.wire.acks.include?("ordering") }
        expect(client.wire.goaways.map { |id, code, _| [id, code] }).to eq([[high, Protocol::HTTP2::Error::PROTOCOL_ERROR]])
      end
    end
  end

  [0, 4_294_967_296, -1, 1.5, "65536", nil].each do |value|
    it "rejects max_header_list_size #{value.inspect}" do
      reactor do
        expect { ConnectRPC::Async::Host.new(server: server, max_header_list_size: value) }
          .to raise_error(ArgumentError, "max_header_list_size must be an integer from 1 to 4294967295")
      end
    end
  end
end
