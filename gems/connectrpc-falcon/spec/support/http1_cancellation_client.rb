# frozen_string_literal: true

require_relative "http1_wire"

# The client side of the HTTP/1.1 cancellation specs: request bytes, a TLS
# client context, a started host with its raw peer, and client departures.
module HTTP1CancellationClient
  WATCH = ConnectRPC::ServerStreamMethod.new(service: "test.Cancellation", name: "Watch",
                                             request_type: AsyncHelpers::MESSAGE,
                                             response_type: AsyncHelpers::MESSAGE)
  COLLECT = ConnectRPC::ClientStreamMethod.new(service: "test.Cancellation", name: "Collect",
                                               request_type: AsyncHelpers::MESSAGE,
                                               response_type: AsyncHelpers::MESSAGE)
  UNARY = AsyncHelpers::ECHO::ECHO

  def message_bytes(name) = AsyncHelpers::MESSAGE.encode(AsyncHelpers::MESSAGE.new(name: name))

  def envelope(name)
    bytes = message_bytes(name)
    [0, bytes.bytesize].pack("CN") + bytes
  end

  # One request as wire bytes. `kind` is :unary (Connect), :watch (Connect
  # server stream), :web (gRPC-Web server stream) or :collect (Connect client
  # stream, whose messages are `names`). `finish: false` leaves a body open.
  def call_bytes(kind, name, framing: :fixed, finish: true, names: [name], extra: "")
    path, media, body = call_parts(kind, name, names)
    if framing == :fixed
      length = finish ? body.bytesize : body.bytesize + 1_000
      "POST #{path} HTTP/1.1\r\nHost: localhost\r\nContent-Type: #{media}\r\nContent-Length: #{length}\r\n" \
        "#{extra}\r\n#{body}"
    else
      "POST #{path} HTTP/1.1\r\nHost: localhost\r\nContent-Type: #{media}\r\nTransfer-Encoding: chunked\r\n" \
        "#{extra}\r\n#{body.bytesize.to_s(16)}\r\n#{body}\r\n#{"0\r\n\r\n" if finish}"
    end
  end

  def call_parts(kind, name, names)
    case kind
    when :unary then [UNARY.path, "application/proto", message_bytes(name)]
    when :watch then [WATCH.path, "application/connect+proto", envelope(name)]
    when :web then [WATCH.path, "application/grpc-web+proto", envelope(name)]
    when :collect then [COLLECT.path, "application/connect+proto", names.map { envelope(it) }.join]
    end
  end

  def tls_client_context
    context = OpenSSL::SSL::SSLContext.new
    context.set_params(verify_mode: OpenSSL::SSL::VERIFY_PEER)
    store = OpenSSL::X509::Store.new
    store.add_cert(tls_material[:root].first)
    context.cert_store = store
    context.alpn_protocols = ["http/1.1"]
    context
  end

  # A started Falcon host serving the probe, its raw peer and its session.
  def with_cancellation_host(probe, secure: false, server: cancellation_server(probe), **)
    falcon(server: server, scheme: secure ? "https" : "http", tls: secure ? host_tls : nil, **) do |host, origin|
      peer = ConnectH1Wire.new(origin, context: secure ? tls_client_context : nil)
      yield host, peer, origin
    ensure
      peer&.close
    end
  end

  def resources(host) = host.instance_variable_get(:@session).instance_variable_get(:@resources)

  # Client departures. Reset sends RST through SO_LINGER 0.
  def depart(peer, how)
    case how
    when :close
      peer.socket.close
      peer.raw.close unless peer.raw.closed?
    when :reset
      peer.raw.setsockopt(Socket::SOL_SOCKET, Socket::SO_LINGER, [1, 0].pack("ii"))
      peer.raw.close
    when :half_close then peer.raw.shutdown(Socket::SHUT_WR)
    # A TLS client's half-close: close_notify, with TCP still open both ways.
    when :close_notify then peer.socket.send(:stop)
    end
  end

  # A fixed-length response body after its head.
  def fixed_body(peer, fields)
    peer.socket.read(Integer(fields.fetch("content-length").first))
  end
end
