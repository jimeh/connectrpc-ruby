# frozen_string_literal: true

# Response header blocks that the HTTP/2 client refuses. Each fails its own
# call, which is not sent again, and the connection keeps serving others.
RSpec.describe "HTTP/2 client response fields" do
  let(:end_stream) { Protocol::HTTP2::END_STREAM }
  let(:limit) { 10_485_760 }
  # Past the limit once decoded: a repeated field takes one byte each time, so
  # the whole block fits in one frame.
  let(:oversized) { [["x-large", "x" * 4_000]] * 2_700 }
  let(:reply) { AsyncHelpers::MESSAGE.encode(AsyncHelpers::MESSAGE.new(name: "reply")) }

  # A client for `protocol` whose first call `steps` answers with its stream,
  # head and message. Later calls get a valid response.
  def with_answers(kind, steps)
    reactor do |task|
      bound = IO::Endpoint.tcp("127.0.0.1", 0).bound
      listener = bound.sockets.first
      peer = ConnectionPeer::RecordingServer.new(task, listener) do |incoming|
        head = [[":status", "200"], ["content-type", incoming.headers["content-type"].to_s]]
        answer = peer.headers_frames.size == 1 ? steps : method(:valid_answer)
        answer.call(incoming.stream, head, message_frame(kind), kind)
      rescue Protocol::HTTP2::Error
        nil # The client reset the stream in between.
      end
      origin = "http://127.0.0.1:#{listener.local_address.ip_port}"
      policy = ConnectRPC::Async::ConnectionPolicy.new(retry_refused: true)
      transport = ConnectRPC::Async::Transport.new(origin: origin, connection_policy: policy)
      yield core_client(origin, transport, kind), peer, task
    ensure
      transport&.close(grace: 0)
      peer&.stop
      bound&.close
    end
  end

  def core_client(origin, transport, kind)
    ConnectRPC::Client.new(base_url: origin, transport: transport, protocol: kind == :grpc ? :grpc : :connect,
                           binding: ConnectRPC::Bindings::GoogleProtobuf.new)
  end

  def message_frame(kind) = kind == :unary ? reply : [0, reply.bytesize].pack("CN") + reply

  def valid_answer(stream, head, message, kind)
    stream.send_headers(head)
    stream.send_data(message, kind == :unary ? end_stream : 0)
    stream.send_data("#{[2, 2].pack('CN')}{}", end_stream) if kind == :connect
    stream.send_headers([%w[grpc-status 0]], end_stream) if kind == :grpc
  end

  # Calls once with the kind's method and returns the reply names.
  def invoke(client, kind)
    type = kind == :unary ? ConnectRPC::Method : ConnectRPC::ServerStreamMethod
    method = type.new(service: "wire.Fields", name: "Get", request_type: AsyncHelpers::MESSAGE,
                      response_type: AsyncHelpers::MESSAGE)
    request = AsyncHelpers::MESSAGE.new(name: "x")
    return [client.call(method, request, timeout: 5).message.name] if kind == :unary

    names = []
    client.server_stream(method, request, timeout: 5) { |stream| stream.each { |message| names << message.name } }
    names
  end

  def expect_refused(kind, steps, error, reset)
    with_answers(kind, steps) do |client, peer, task|
      expect { invoke(client, kind) }.to raise_error(ConnectRPC::Error) { |raised|
        expect([raised.code, raised.message]).to eq(error)
      }
      wait_until(task, "the client's reset") { peer.wire.fetch(:resets).any? }
      expect(peer.wire.fetch(:resets).values).to eq([reset])
      expect(invoke(client, kind)).to eq(["reply"])
      expect([peer.accepted, peer.headers_frames.size, peer.goaways]).to eq([1, 2, []])
    end
  end

  it "advertises its header list limit" do
    with_answers(:unary, method(:valid_answer)) do |client, peer|
      invoke(client, :unary)
      expect(peer.connections.first.remote_settings.maximum_header_list_size).to eq(limit)
    end
  end

  # `head` with fields that bring its list to `size` bytes.
  def padded(head, size)
    left = size - head.sum { |name, value| name.bytesize + value.bytesize + 32 }
    repeats = (left / 4_039) - 1
    [*head, *[["x-large", "x" * 4_000]] * repeats, ["x-large", "x" * (left - (repeats * 4_039) - 39)]]
  end

  it "takes a response head of exactly the header list limit" do
    steps = ->(stream, head, message, kind) { valid_answer(stream, padded(head, limit), message, kind) }
    with_answers(:unary, steps) { |client, _| expect(invoke(client, :unary)).to eq(["reply"]) }
  end

  it "fails a call whose response head is one byte over the header list limit" do
    steps = ->(stream, head, message, kind) { valid_answer(stream, padded(head, limit + 1), message, kind) }
    expect_refused(:unary, steps, ["resource_exhausted", "Response header list exceeds #{limit} bytes"],
                   Protocol::HTTP2::Error::ENHANCE_YOUR_CALM)
  end

  # async-http alone would read 8 bytes, as octal.
  it "reads a repeated content-length with a leading zero as one decimal length" do
    ten = AsyncHelpers::MESSAGE.encode(AsyncHelpers::MESSAGE.new(name: "ten-byte"))
    steps = ->(stream, head, _, kind) { valid_answer(stream, head + ([%w[content-length 010]] * 2), ten, kind) }
    with_answers(:unary, steps) { |client, _| expect(invoke(client, :unary)).to eq(["ten-byte"]) }
  end

  # The peer answers while the request is still open. The upload sees only its
  # stream close, so either side has to report the refused response.
  { "exceeds the header list limit" => [->(head, large) { head + large }, "resource_exhausted", /exceeds/],
    "is malformed" => [->(head, _) { head.drop(1) }, "unavailable", %r{HTTP/2 protocol error}] }
    .each do |name, (fields, code, message)|
    { "send" => ->(stream) { stream.send_message(AsyncHelpers::MESSAGE.new(name: "more")) },
      "receive" => :receive.to_proc }.each do |step, act|
      it "tells an open upload's #{step} that its response head #{name}" do
        steps = ->(stream, head, _, _) { stream.send_headers(fields.call(head, oversized)) }
        with_answers(:connect, steps) do |client, peer, task|
          method = ConnectRPC::BidiStreamMethod.new(service: "wire.Fields", name: "Chat",
                                                    request_type: AsyncHelpers::MESSAGE,
                                                    response_type: AsyncHelpers::MESSAGE)
          refused = raise_error(ConnectRPC::Error) do |error|
            expect([error.code, error.message]).to match([code, message])
          end
          expect do
            client.bidi_stream(method, timeout: 5) do |stream|
              stream.send_message(AsyncHelpers::MESSAGE.new(name: "first"))
              wait_until(task, "the client's reset") { peer.wire.fetch(:resets).any? }
              expect { act.call(stream) }.to refused
            end
          end.to refused
          expect(invoke(client, :connect)).to eq(["reply"])
          expect(peer.accepted).to eq(1)
        end
      end
    end
  end

  %i[unary connect grpc].each do |kind|
    { "head" => ->(stream, head, _, fields) { stream.send_headers(head + fields) },
      "trailers" => lambda { |stream, head, message, fields|
        stream.send_headers(head)
        stream.send_data(message)
        stream.send_headers(fields, Protocol::HTTP2::END_STREAM)
      } }.each do |place, write|
      it "fails only a #{kind} call whose response #{place} exceeds the header list limit" do
        steps = ->(stream, head, message, _) { write.call(stream, head, message, oversized) }
        expect_refused(kind, steps, ["resource_exhausted", "Response header list exceeds #{limit} bytes"],
                       Protocol::HTTP2::Error::ENHANCE_YOUR_CALM)
      end
    end

    it "takes #{kind} response fields larger than async-http's own limit" do
      steps = lambda do |stream, head, message, which|
        valid_answer(stream, head + [["x-large", "x" * 40_000]], message, which)
      end
      with_answers(kind, steps) { |client, _| expect(invoke(client, kind)).to eq(["reply"]) }
    end

    # RFC 9110 section 6.5.1 lets a recipient drop such a field, and gRPC
    # allows any metadata name in trailers.
    it "takes a #{kind} response whose trailers carry a field that is no trailer" do
      steps = lambda do |stream, head, message, _|
        stream.send_headers(head)
        stream.send_data(message)
        stream.send_data("#{[2, 2].pack('CN')}{}") if kind == :connect
        stream.send_headers([%w[server peer], %w[grpc-status 0]], Protocol::HTTP2::END_STREAM)
      end
      with_answers(kind, steps) { |client, _| expect(invoke(client, kind)).to eq(["reply"]) }
    end

    # RFC 9110 section 15: a client treats an invalid status as a 5xx one.
    it "maps a #{kind} response with a status above 599 to unknown" do
      steps = ->(stream, _, _, _) { stream.send_headers([[":status", "800"]], Protocol::HTTP2::END_STREAM) }
      with_answers(kind, steps) do |client, _|
        expect { invoke(client, kind) }.to raise_error(ConnectRPC::Error) { |error|
          expect([error.code, error.message]).to match(["unknown", kind == :grpc ? /content type/ : "HTTP 800"])
        }
      end
    end

    malformed = { "no status" => ->(stream, head, _) { stream.send_headers(head.drop(1), Protocol::HTTP2::END_STREAM) },
                  "status 101" => ->(stream, _, _) { stream.send_headers([[":status", "101"]]) },
                  "an invalid length" => ->(stream, head, _) { stream.send_headers(head + [%w[content-length abc]]) },
                  "two different lengths" => lambda { |stream, head, _|
                    stream.send_headers(head + [%w[content-length 7], %w[content-length 8]])
                  },
                  "an interim head with two statuses" => lambda { |stream, _, _|
                    stream.send_headers([[":status", "103"], [":status", "200"]])
                  },
                  "a second head" => lambda { |stream, head, message|
                    stream.send_headers(head)
                    stream.send_data(message)
                    stream.send_headers(head)
                  },
                  "an uppercase trailer" => lambda { |stream, head, message|
                    stream.send_headers(head)
                    stream.send_data(message)
                    stream.send_headers([%w[X-Bad a]], Protocol::HTTP2::END_STREAM)
                  } }
    malformed.each do |name, write|
      it "fails only a #{kind} call whose response has #{name}" do
        error = if kind == :grpc then ["internal", "Malformed gRPC response HEADERS"]
                else ["unavailable", "HTTP/2 transport failed: HTTP/2 protocol error"]
                end
        expect_refused(kind, ->(stream, head, message, _) { write.call(stream, head, message) }, error,
                       Protocol::HTTP2::Error::PROTOCOL_ERROR)
      end
    end
  end

  status = %w[:status 200]
  type = %w[content-type application/proto]
  length = %w[content-length 7]
  { "a late status" => [length, status], "a status after a field" => [type, status, length],
    "another pseudo-header first" => [%w[:path /], status], "a request pseudo-header" => [status, %w[:path /]],
    "a control character in the length" => [status, type, ["content-length", "7\r\n"]],
    "a control character in a value" => [status, type, ["x-a", "b\0"]],
    "a control character in the status" => [[":status", "200\n"], type],
    "an invalid name" => [status, type, ["x y", "a"]], "an uppercase name" => [status, type, %w[X-A a]],
    "a connection field" => [status, type, %w[connection close]],
    "a negative length" => [status, type, %w[content-length -7]],
    "a length too long to convert" => [status, type, ["content-length", "#{'0' * 20}7"]] }.each do |name, fields|
    it "refuses a response head with #{name}" do
      steps = lambda do |stream, _, message, _|
        stream.send_headers(fields)
        stream.send_data(message, Protocol::HTTP2::END_STREAM)
      end
      expect_refused(:unary, steps, ["unavailable", "HTTP/2 transport failed: HTTP/2 protocol error"],
                     Protocol::HTTP2::Error::PROTOCOL_ERROR)
    end
  end

  { "connection" => "close", "keep-alive" => "timeout=5", "proxy-connection" => "close", "te" => "trailers",
    "transfer-encoding" => "chunked", "upgrade" => "h2c", ":status" => "200", "x-control" => "a\x01",
    "x y" => "a" }.each do |name, value|
    it "refuses response trailers with #{name.inspect} set to #{value.inspect}" do
      steps = lambda do |stream, head, message, _|
        stream.send_headers(head)
        stream.send_data(message)
        stream.send_headers([[name, value]], Protocol::HTTP2::END_STREAM)
      end
      expect_refused(:unary, steps, ["unavailable", "HTTP/2 transport failed: HTTP/2 protocol error"],
                     Protocol::HTTP2::Error::PROTOCOL_ERROR)
    end
  end

  # As Go's client does.
  it "takes a response head with a connection-specific field other than connection" do
    steps = lambda do |stream, head, message, kind|
      valid_answer(stream, head + [%w[keep-alive timeout=5], %w[transfer-encoding chunked]], message, kind)
    end
    with_answers(:unary, steps) { |client, _| expect(invoke(client, :unary)).to eq(["reply"]) }
  end

  it "gives a gRPC caller trailing metadata whose name is no defined trailer" do
    steps = lambda do |stream, head, message, _|
      stream.send_headers(head)
      stream.send_data(message)
      stream.send_headers([%w[server peer], %w[grpc-status 0]], end_stream)
    end
    with_answers(:grpc, steps) do |client, _|
      method = ConnectRPC::Method.new(service: "wire.Fields", name: "Get", request_type: AsyncHelpers::MESSAGE,
                                      response_type: AsyncHelpers::MESSAGE)
      expect(client.call(method, AsyncHelpers::MESSAGE.new(name: "x"), timeout: 5).trailers["server"]).to eq(["peer"])
    end
  end

  # The limit counts the fields that arrived, not the one length that is left.
  it "counts each repeated content-length towards the gRPC field limit" do
    lengths = [%w[content-length 0000000012]] * 1_200
    steps = ->(stream, head, message, kind) { valid_answer(stream, head + lengths, message, kind) }
    expect_refused(:grpc, steps, ["resource_exhausted", "gRPC field block exceeds byte limit"],
                   Protocol::HTTP2::Error::ENHANCE_YOUR_CALM)
  end
end
