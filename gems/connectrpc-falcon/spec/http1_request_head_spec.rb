# frozen_string_literal: true

require_relative "support/http1_helpers"

RSpec.describe "Falcon HTTP/1 request head limit" do
  include ConnectH1Helpers

  let(:seen) { [] }
  let(:rack) do
    lambda do |env|
      seen << env.fetch("PATH_INFO")
      [204, {}, []]
    end
  end
  let(:limit) { 1_048_576 }
  let(:prefix) { "GET /app HTTP/1.1\r\nHost: localhost\r\n" }
  let(:rejection) do
    "HTTP/1.1 431 Request Header Fields Too Large\r\nconnection: close\r\ncontent-length: 0\r\n\r\n"
  end

  # Every field fits the upstream line limit. Leave the blank line to the caller.
  def fields(bytes)
    line = "X-Pad: #{'x' * 7991}\r\n"
    count, tail = bytes.divmod(line.bytesize)
    padding = tail - "X-Pad: \r\n".bytesize
    "#{line * count}X-Pad: #{'y' * padding}\r\n"
  end

  def through_close(peer)
    Async::Task.current.with_timeout(2) { peer.socket.read }
  rescue Async::TimeoutError
    :no_close_before_deadline
  end

  it "sends one 431 and closes at the first field over 1 MiB without waiting for the blank line" do
    reactor do
      with_host(server, false) do |_host, peer|
        # Stop writing exactly one byte over the limit, keeping both halves open.
        peer.write(prefix + fields(limit + 1 - prefix.bytesize))
        expect(through_close(peer)).to eq(rejection)
      end
    end
  end

  it "dispatches many large fields one byte under the default to Rack" do
    reactor do
      with_host(server, false, rack_app: rack) do |_host, peer|
        peer.write("#{prefix}#{fields(limit - 1 - prefix.bytesize - 2)}\r\n")
        expect(peer.head.first).to eq(204)
        expect(seen).to eq(["/app"])
      end
    end
  end

  it "dispatches more than 1,024 small fields to Rack" do
    reactor do
      with_host(server, false, rack_app: rack) do |_host, peer|
        peer.write("#{prefix}#{Array.new(1_500) { |index| "X-#{index}: y\r\n" }.join}\r\n")
        expect(peer.head.first).to eq(204)
        expect(seen).to eq(["/app"])
      end
    end
  end

  it "counts through the final CRLF, excluding chunks, trailers and subsequent pipeline bytes" do
    reactor do
      core = server(echo: lambda do |message, _context|
        seen << message.name
        message
      end)
      head = request_head(AsyncHelpers::ECHO::ECHO, :chunked, media: "application/proto", extra: "X-Pad: \t value\r\n")
      bytes = AsyncHelpers::MESSAGE.encode(AsyncHelpers::MESSAGE.new(name: "echo"))
      body = "#{upload(bytes, :chunked)}0\r\n#{"X-Tail: #{'y' * 4_000}\r\n" * 2}\r\n"
      # One more space makes the final blank line cross the limit.
      oversized = head.sub("X-Pad:", "X-Pad: ")
      with_host(core, false, rack_app: rack, http1_max_request_head_bytes: head.bytesize) do |_host, peer|
        peer.write("#{(head + body) * 2}#{oversized}#{body}#{prefix}\r\n")
        2.times do
          status, headers = peer.head
          expect(status).to eq(200)
          expect(peer.socket.read(Integer(headers.fetch("content-length").first))).to eq(bytes)
        end
        expect(through_close(peer)).to eq(rejection)
        expect(seen).to eq(%w[echo echo])
      end
    end
  end

  it "rejects a Rack request over TLS before dispatch" do
    reactor do
      with_host(server, true, rack_app: rack, http1_max_request_head_bytes: prefix.bytesize) do |_host, peer|
        peer.write("#{prefix}\r\n")
        expect(peer.head).to eq([431, { "connection" => ["close"], "content-length" => ["0"] }])
        expect(seen).to be_empty
      end
    end
  end

  it "rejects a request line alone when its CRLF crosses the limit" do
    reactor do
      line = "GET /long-request-target HTTP/1.1\r\n"
      with_host(server, false, http1_max_request_head_bytes: line.bytesize - 1) do |_host, peer|
        peer.write(line)
        expect(through_close(peer)).to eq(rejection)
      end
    end
  end

  it "keeps the upstream line length failure when a line exceeds both limits" do
    # A BadRequest since protocol-http1 0.42, which async-http answers.
    answered = Protocol::HTTP1::LineLengthError.include?(Protocol::HTTP::BadRequest)
    reactor do
      with_host(server, false, http1_max_request_head_bytes: 100) do |_host, peer|
        peer.write("#{prefix}X-Pad: #{'x' * 8192}\r\n")
        expect(through_close(peer)).to answered ? start_with("HTTP/1.1 400 ") : eq("")
      end
    end
  end

  it "keeps upstream's 400 for a malformed field within the limit" do
    reactor do
      with_host(server, false) do |_host, peer|
        peer.write("#{prefix}broken\r\n\r\n")
        expect(peer.head.first).to eq(400)
      end
    end
  end

  it "requires a positive Integer before binding" do
    endpoint = ConnectRPC::Falcon::Endpoint.parse("http://127.0.0.1:0")
    expect(endpoint).not_to receive(:bound)
    [0, -1, 1.5, "100", nil].each do |value|
      expect do
        ConnectRPC::Falcon::Server.new(server: server, endpoint: endpoint, http1_max_request_head_bytes: value)
      end.to raise_error(ArgumentError, /http1_max_request_head_bytes/)
    end
  end
end
