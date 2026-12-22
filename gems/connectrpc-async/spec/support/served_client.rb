# frozen_string_literal: true

require_relative "keepalive_client"

# A stock HTTP/2 client that a ServerSession serves, without a listener.
module ServedClient
  include KeepaliveClient

  # A session that serves one connection, and a client on it. Yields both, and
  # the server's socket.
  def with_served_client(task, application, **)
    bound = IO::Endpoint.tcp("127.0.0.1", 0).bound
    listener = bound.sockets.first
    session = ConnectRPC::Async::ServerSession.new(application: application, idle_timeout: nil, **).start
    # The client waits for the server's preface.
    acceptor = task.async do
      raw, = listener.accept
      accepted = session.accept(raw)
      session.schedule { accepted.serve }
      raw
    end
    client = keepalive_client(task, listener.local_address.ip_port)
    yield session, client, acceptor.wait
  ensure
    session&.abort
    close_keepalive_client(client)
    bound&.close
  end

  # Returns the client's stream.
  def send_get(client, path)
    response = client.connection.create_response
    response.send_request(Protocol::HTTP::Request["GET", path, {}, nil, scheme: "http", authority: "localhost"])
    response.stream
  end
end
