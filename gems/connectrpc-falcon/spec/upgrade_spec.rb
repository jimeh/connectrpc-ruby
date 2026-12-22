# frozen_string_literal: true

require_relative "support/http1_wire"

RSpec.describe "Falcon HTTP/1.1 Upgrade offers" do
  def h2c_offer = "Connection: Upgrade, HTTP2-Settings\r\nUpgrade: h2c\r\nHTTP2-Settings: AAMAAABkAAQAoAAAAAIAAAAA\r\n"
  def websocket_offer = "Connection: Upgrade\r\nUpgrade: websocket\r\n"

  def read_response(peer)
    status, fields = peer.head
    body = if fields["content-length"].any?
             peer.socket.read(Integer(fields["content-length"].first))
           elsif fields["transfer-encoding"].any?
             peer.body
           end
    [status, fields, body]
  end

  # Sends one request on a fresh connection. `closed` is true when the server
  # announced and performed a close after the response, so no later bytes on
  # the connection were parsed as a request.
  def offered(origin, bytes)
    peer = ConnectH1Wire.new(origin)
    peer.write(bytes)
    status, fields, body = read_response(peer)
    [status, body, fields["connection"] == ["close"] && peer.socket.read == ""]
  ensure
    peer&.close
  end

  def echo_body(name) = AsyncHelpers::MESSAGE.encode(AsyncHelpers::MESSAGE.new(name: name))

  it "serves Rack routes and unary POST and GET RPCs that carry an h2c offer, then closes" do
    reactor do
      seen = []
      rack = lambda do |env|
        seen << env["PATH_INFO"]
        [200, { "content-type" => "text/plain" }, ["ordinary"]]
      end
      falcon(rack_app: rack) do |_host, origin|
        request = "GET /ordinary HTTP/1.1\r\nHost: localhost\r\nAccept-Encoding: identity\r\n#{h2c_offer}\r\n"
        expect(offered(origin, request)).to eq([200, "ordinary", true])

        bytes = echo_body("offered")
        request = "POST #{AsyncHelpers::ECHO::ECHO.path} HTTP/1.1\r\nHost: localhost\r\n" \
                  "Content-Type: application/proto\r\nContent-Length: #{bytes.bytesize}\r\n#{h2c_offer}\r\n#{bytes}"
        status, body, closed = offered(origin, request)
        expect([status, AsyncHelpers::MESSAGE.decode(body).name, closed]).to eq([200, "offered", true])

        query = "encoding=proto&base64=1&message=#{[echo_body('get')].pack('m0').tr('+/', '-_').delete('=')}"
        status, body, closed = offered(origin, "GET #{AsyncHelpers::ECHO::ECHO.path}?#{query} HTTP/1.1\r\n" \
                                               "Host: localhost\r\n#{h2c_offer}\r\n")
        expect([status, AsyncHelpers::MESSAGE.decode(body).name, closed]).to eq([200, "get", true])
        expect(seen).to eq(["/ordinary"])
      end
    end
  end

  it "never parses bytes after an offering request as another request" do
    reactor do
      seen = []
      rack = lambda do |env|
        seen << env["PATH_INFO"]
        [200, { "content-type" => "text/plain" }, ["served"]]
      end
      falcon(rack_app: rack) do |_host, origin|
        # A proxy that tunnels on the client's offer alone forwards this
        # second request without inspecting it.
        smuggled = "GET /admin HTTP/1.1\r\nHost: localhost\r\n\r\n"
        expect(offered(origin, "GET /chat HTTP/1.1\r\nHost: localhost\r\nAccept-Encoding: identity\r\n" \
                               "#{websocket_offer}\r\n#{smuggled}")).to eq([200, "served", true])
        chunked = "POST /upload HTTP/1.1\r\nHost: localhost\r\nAccept-Encoding: identity\r\n" \
                  "Transfer-Encoding: chunked\r\n#{websocket_offer}\r\n5\r\nhello\r\n0\r\n\r\n"
        expect(offered(origin, "#{chunked}#{smuggled}")).to eq([200, "served", true])
        expect(seen).to eq(%w[/chat /upload])
      end
    end
  end

  # RFC 9112 section 6.1. protocol-http1 checks it since 0.42, given the version.
  it "rejects a transfer coding in an HTTP/1.0 request that carries an offer",
     if: Protocol::HTTP1.const_defined?(:DEFAULT_HEAD_SIZE_LIMIT) do
    reactor do
      seen = []
      rack = ->(env) { [200, {}, [seen.push(env["PATH_INFO"]).last]] }
      falcon(rack_app: rack) do |_host, origin|
        request = "POST /upload HTTP/1.0\r\nHost: localhost\r\nTransfer-Encoding: chunked\r\n" \
                  "#{websocket_offer}\r\n5\r\nhello\r\n0\r\n\r\n"
        expect(offered(origin, request).values_at(0, 2)).to eq([400, true])
        expect(seen).to be_empty
      end
    end
  end

  it "exposes a WebSocket offer to Rack and rejects every way of accepting it" do
    reactor do
      offers = []
      rack = lambda do |env|
        offers << [env["PATH_INFO"], env["HTTP_UPGRADE"], Array(env["rack.protocol"])]
        request = env["protocol.http.request"]
        switch = { "upgrade" => "websocket" }
        case env["PATH_INFO"]
        when "/protocol" then next [200, { "rack.protocol" => "websocket" }, []]
        when "/101" then next [101, switch, []]
        when "/send-interim" then request.send_interim_response(101, switch)
        when "/write-interim" then request.write_interim_response(101, switch)
        when "/interim-callback" then request.interim_response.call(101, switch)
        when "/string-interim" then request.send_interim_response("101", switch)
        when "/connection-interim" then request.connection.write_interim_response(request.version, 101, switch)
        when "/connection-response" then request.connection.write_response(request.version, 101, switch)
        end
        [200, { "content-type" => "text/plain" }, ["accepted"]]
      end
      falcon(rack_app: rack) do |_host, origin|
        routes = %w[/protocol /101 /send-interim /write-interim /interim-callback /string-interim
                    /connection-interim /connection-response]
        routes.each do |route|
          request = "POST #{route} HTTP/1.1\r\nHost: localhost\r\nContent-Length: 5\r\n#{websocket_offer}\r\nhello"
          expect(offered(origin, request).values_at(0, 2)).to eq([501, true]), route
        end
        expect(offers).to eq(routes.map { |route| [route, "websocket", ["websocket"]] })
      end
    end
  end

  it "still sends non-switching interim responses from Rack" do
    reactor do
      rack = lambda do |env|
        request = env["protocol.http.request"]
        request.send_interim_response(103, { "link" => "</app.css>; rel=preload" })
        request.interim_response.call(100)
        request.connection.write_interim_response(request.version, 103)
        [200, { "content-type" => "text/plain" }, ["hinted"]]
      end
      falcon(rack_app: rack) do |_host, origin|
        peer = ConnectH1Wire.new(origin)
        peer.write("GET /hinted HTTP/1.1\r\nHost: localhost\r\nAccept-Encoding: identity\r\n#{websocket_offer}\r\n")
        status, fields = peer.head
        expect([status, fields["link"]]).to eq([103, ["</app.css>; rel=preload"]])
        expect(peer.head).to eq([100, {}])
        expect(peer.head).to eq([103, {}])
        expect(read_response(peer).values_at(0, 2)).to eq([200, "hinted"])
      ensure
        peer&.close
      end
    end
  end

  it "resets malformed HTTP/2 requests and answers extended CONNECT with 501 before fallback" do
    reactor do
      seen = []
      rack = lambda do |env|
        seen << env["PATH_INFO"]
        [200, { "content-type" => "text/plain" }, ["h2"]]
      end
      falcon(rack_app: rack) do |_host, origin|
        protocol_error = Protocol::HTTP2::Error::PROTOCOL_ERROR
        expect { h2(origin, "/upgrade", headers: { "upgrade" => "websocket" }) }
          .to raise_error(Protocol::HTTP2::StreamError) { |error| expect(error.code).to eq(protocol_error) }
        expect { h2(origin, "/protocol", protocol: "websocket") }
          .to raise_error(Protocol::HTTP2::StreamError) { |error| expect(error.code).to eq(protocol_error) }
        expect(h2(origin, "/chat", method: "CONNECT", protocol: "websocket").first).to eq(501)
        expect(h2(origin, "/plain", headers: { "accept-encoding" => "identity" }).values_at(0, 2)).to eq([200, "h2"])
        expect(seen).to eq(["/plain"])
      end
    end
  end
end
