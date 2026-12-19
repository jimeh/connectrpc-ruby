# frozen_string_literal: true

require_relative "../../connectrpc-async/spec/support/keepalive_client"

RSpec.describe "Falcon HTTP/2 header list size" do
  include KeepaliveClient

  def advertised(client)
    Async::Task.current.with_timeout(2) { Async::Task.current.yield until client.wire.settings.first }
    client.wire.settings.first.to_h[Protocol::HTTP2::Settings::MAXIMUM_HEADER_LIST_SIZE]
  end

  # Thousands of indexed references to one 3,900-byte entry: under 16 KiB
  # encoded, over 40 MB decoded. protocol-rack would join every value into one
  # HTTP_X_BOMB entry.
  it "answers a bomb to the Rack fallback with 431 before calling the Rack app" do
    reactor do |task|
      calls = []
      rack = lambda do |env|
        calls << env.fetch("PATH_INFO")
        [200, {}, ["rack"]]
      end
      falcon(rack_app: rack) do |_host, origin|
        client = keepalive_client(task, URI(origin).port)
        expect(advertised(client)).to eq(65_536)
        bomb = Array.new(12_000) { ["x-bomb", "b" * 3_900] }
        request = Protocol::HTTP::Request["GET", "/app", Protocol::HTTP::Headers.new(bomb), nil,
                                          scheme: "http", authority: "127.0.0.1"]
        response = client.connection.call(request)
        expect([response.status, response.read]).to eq([431, nil])

        after = Protocol::HTTP::Request["GET", "/after", nil, nil, scheme: "http", authority: "127.0.0.1"]
        response = client.connection.call(after)
        expect([response.status, response.read]).to eq([200, "rack"])
        expect(calls).to eq(["/after"])
      ensure
        close_keepalive_client(client)
      end
    end
  end

  it "advertises a configured max_header_list_size and rejects an invalid one" do
    reactor do |task|
      falcon(max_header_list_size: 8_192) do |_host, origin|
        client = keepalive_client(task, URI(origin).port)
        expect(advertised(client)).to eq(8_192)
      ensure
        close_keepalive_client(client)
      end
      expect { falcon(max_header_list_size: 0) { nil } }
        .to raise_error(ArgumentError, "max_header_list_size must be an integer from 1 to 4294967295")
    end
  end
end
