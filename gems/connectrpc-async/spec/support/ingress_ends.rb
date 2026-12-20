# frozen_string_literal: true

# The two connections of an ingress pair and their wire observations: ours
# receives, so it has none, and async-http's stock one sends.
module IngressEnds
  def ingress_client_end(socket, task, direction)
    settings = AsyncHelpers::INTERNAL.settings(128)
    return [engine_client(socket, settings, parent: task), nil] if direction == :response

    ingress_stock_end(task, Async::HTTP::Protocol::HTTP2::Client.new(IO::Stream(socket))) do |connection|
      connection.send_connection_preface(settings)
    end
  end

  def ingress_server_end(socket, task, direction)
    settings = AsyncHelpers::INTERNAL.settings(128)
    return [engine_server(socket, settings, parent: task), nil] if direction == :request

    ingress_stock_end(task, Async::HTTP::Protocol::HTTP2::Server.new(IO::Stream(socket))) do |connection|
      connection.read_connection_preface(settings)
    end
  end

  def ingress_stock_end(task, connection)
    yield connection
    wire = observe_ingress_wire(connection)
    connection.read_in_background(parent: task)
    [connection, wire]
  end
end
