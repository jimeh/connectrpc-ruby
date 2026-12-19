# frozen_string_literal: true

require_relative "support/keepalive_client"

RSpec.describe "HTTP/2 server header list size" do
  include KeepaliveClient

  # 3,900 bytes keeps the bomb entry, the request's :authority and a short
  # :path together in the 4,096-byte HPACK dynamic table, so a later request
  # references the bomb's entry by index.
  let(:bomb_value) { "b" * 3_900 }
  let(:seen) { [] }
  let(:fallback) do
    seen = self.seen
    lambda do |request|
      seen << [request.path, request.headers.to_h.except("content-length")]
      request.read
      Protocol::HTTP::Response[200, {}, ["ok"]]
    end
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

  def bomb(count) = Array.new(count) { ["x-bomb", bomb_value] }

  # The encoded block and its HEADERS plus CONTINUATION frames, encoded with
  # the client's own HPACK context ahead of the write.
  def bomb_frames(client, stream_id, fields)
    connection = client.connection
    frame = Protocol::HTTP2::HeadersFrame.new(stream_id, Protocol::HTTP2::END_STREAM)
    frame.pack(connection.encode_headers(fields), maximum_size: connection.maximum_frame_size)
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
        fields = bomb(12_000)
        encoded = Protocol::HPACK::Compressor.new(String.new.b, Protocol::HPACK::Context.new).encode(fields)
        expect(encoded.bytesize).to be < 16_000
        encoder = client.connection.instance_variable_get(:@encoder)

        expect(get(client, "/bomb", fields)).to eq([431, nil])
        expect(seen).to be_empty

        # The bomb inserted this entry; the next request refers to it by index.
        expect(encoder.table).to include(["x-bomb", bomb_value])
        expect(get(client, "/after", [["x-bomb", bomb_value], %w[x-after yes]])).to eq([200, "ok"])
        expect(seen).to eq([["/after", { "x-bomb" => [bomb_value], "x-after" => ["yes"] }]])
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
        wait_until(task, "the bomb's GOAWAY or response", within: 8) do
          client.wire.goaways.first || client.wire.headers.any?
        end
        expect(client.wire.goaways.first&.[](1)).to eq(Protocol::HTTP2::Error::PROTOCOL_ERROR)
        expect(seen).to be_empty
      end
    end
  end

  it "keeps another connection's latency bounded while a bomb is refused" do
    reactor do |task|
      with_host(task) do |host, client|
        other = keepalive_client(task, host.port)
        expect(get(other, "/warm", [])).to eq([200, "ok"])
        frame = bomb_frames(client, client.connection.next_stream_id, request_headers("/bomb", *bomb(140_000)))

        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        write_frame_group(client, frame)
        expect(get(other, "/other", [])).to eq([200, "ok"])
        wait_until(task, "the bomb's GOAWAY or response", within: 8) do
          client.wire.goaways.first || client.wire.headers.any?
        end
        elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started

        expect(elapsed).to be < 0.5
        expect(seen.map(&:first)).to eq(%w[/warm /other])
      ensure
        close_keepalive_client(other)
      end
    end
  end

  it "resets an over-limit gRPC request with ENHANCE_YOUR_CALM" do
    reactor do |task|
      with_host(task, max_header_list_size: 8_192) do |_host, client|
        stream_id = client.connection.next_stream_id
        headers = [[":method", "POST"], [":scheme", "http"], [":authority", "127.0.0.1"],
                   [":path", "/example.v1.EchoService/Echo"], ["content-type", "application/grpc+proto"],
                   %w[te trailers]] + Array.new(10) { |index| ["x-pad-#{index}", "p" * 1_000] }
        raw_headers(client, stream_id, headers, end_stream: true)
        wait_until(task, "a reset of or response to stream #{stream_id}") do
          client.wire.resets[stream_id] || client.wire.headers[stream_id].positive?
        end
        expect(client.wire.resets[stream_id]).to eq(KeepaliveClient::ENHANCE_YOUR_CALM)
        expect(client.wire.goaways).to be_empty
      end
    end
  end

  it "resets a request whose trailers exceed the limit with ENHANCE_YOUR_CALM" do
    reactor do |task|
      with_host(task, max_header_list_size: 8_192) do |_host, client|
        stream_id = client.connection.next_stream_id
        raw_headers(client, stream_id, [[":method", "POST"], [":scheme", "http"], [":authority", "127.0.0.1"],
                                        [":path", "/upload"]])
        raw_data(client, stream_id, "body")
        wait_until(task, "the fallback call") { seen.any? }
        raw_headers(client, stream_id, Array.new(10) { |index| ["x-trailer-#{index}", "t" * 1_000] },
                    end_stream: true)
        wait_until(task, "a reset of or response to stream #{stream_id}") do
          client.wire.resets[stream_id] || client.wire.headers[stream_id].positive?
        end
        expect(client.wire.resets[stream_id]).to eq(KeepaliveClient::ENHANCE_YOUR_CALM)
        expect(client.wire.goaways).to be_empty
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
