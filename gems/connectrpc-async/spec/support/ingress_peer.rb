# frozen_string_literal: true

# Real localhost wire fixture. Only observations live here; parsing, HPACK,
# stream states and application bodies remain the pinned native stack.
require_relative "ingress_client"
require_relative "ingress_ends"
require_relative "ingress_wire"

module IngressPeer
  include IngressClient
  include IngressEnds

  # `pings` holds ACK payloads, `probes` the peer's own PING payloads and
  # `settings` its SETTINGS values; see IngressWire for resets and ends. `control` orders the peer's stream-0
  # WINDOW_UPDATEs, SETTINGS and PINGs; `data` sums DATA lengths per stream.
  def observe_ingress_wire(connection)
    observations = IngressWire.observations
    connection.define_singleton_method(:read_frame) do
      super() { |frame| IngressWire.record(observations, frame) }
    end
    observations
  end

  def ingress_barrier(task, connection, observations)
    token = format("%08d", observations[:pings].size + 1)
    frame = Protocol::HTTP2::PingFrame.new
    frame.pack(token)
    connection.write_frame(frame)
    ingress_wait(task, "PING acknowledgement #{token}", state: -> { observations }) do
      observations[:pings].include?(token)
    end
  end

  # DATA in 16 KiB frames per [stream id, bytes], flushed once: the receiver
  # reads all of it before any reply this peer writes afterwards, such as the
  # ACK of a PING that the first frame prompts.
  def ingress_burst(connection, *bursts)
    connection.write_frames do |framer|
      bursts.each do |id, bytes|
        bytes.fdiv(16_384).ceil.times do |index|
          frame = Protocol::HTTP2::DataFrame.new(id)
          frame.pack("a" * [16_384, bytes - (index * 16_384)].min)
          framer.write_frame(frame)
        end
      end
    end
  end

  # The SETTINGS_INITIAL_WINDOW_SIZE values the peer sent alone, as receive
  # window growth does.
  def ingress_growth(observations)
    window = Protocol::HTTP2::Settings::INITIAL_WINDOW_SIZE
    observations[:settings].select { |values| values.map(&:first) == [window] }.map { |((_, value))| value }
  end

  def ingress_data(connection, id, bytes, padding: nil, finish: false)
    frame = Protocol::HTTP2::DataFrame.new(id, finish ? Protocol::HTTP2::END_STREAM : 0)
    frame.pack(bytes, padding_size: padding)
    connection.write_frame(frame)
  end

  # A connection of ours at the receiving end and async-http's stock one at
  # the sending end, whose wire the observations are.
  def ingress_pair(task, direction)
    bound = IO::Endpoint.tcp("127.0.0.1", 0).bound
    listener = bound.sockets.first
    accepted, accepting = ingress_accept(task, listener, direction)
    raw = IO::Endpoint.tcp("127.0.0.1", listener.local_address.ip_port).connect
    client_connection, client_wire = ingress_client_end(raw, task, direction)
    server_connection, server_wire = accepted.dequeue
    sender, receiver, observations = ingress_direction(direction, client_connection, server_connection,
                                                       client_wire, server_wire)
    ingress_barrier(task, sender, observations)
    yield client_connection, server_connection, sender, receiver, observations
  ensure
    AsyncHelpers::INTERNAL.raw_close(raw)
    client_connection&.close
    server_connection&.close
    accepting&.wait
    bound&.close
  end

  def ingress_direction(direction, client_connection, server_connection, client_wire, server_wire)
    if direction == :request
      [client_connection, server_connection, client_wire]
    else
      [server_connection, client_connection, server_wire]
    end
  end

  def ingress_accept(task, listener, direction)
    accepted = Async::Queue.new
    accepting = task.async do
      socket, = listener.accept
      accepted.enqueue(ingress_server_end(socket, task, direction))
    end
    [accepted, accepting]
  end

  # The sending stream, the receiving one and its body. A request that the
  # receiver should never dispatch has neither: `dispatched: false`.
  def ingress_stream(client_connection, server_connection, direction, length: nil, dispatched: true)
    response = client_connection.create_response
    headers = [[":method", "POST"], [":scheme", "http"], [":authority", "localhost"], [":path", "/body"]]
    headers << ["content-length", length.to_s] if length && direction == :request
    response.instance_variable_set(:@request, Protocol::HTTP::Request["POST", "/body", {}, nil])
    response.stream.send_headers(headers)
    if direction == :response
      incoming = server_connection.requests.dequeue
      headers = [[":status", "200"]]
      headers << ["content-length", length.to_s] if length
      incoming.stream.send_headers(headers)
      client_connection.read_response(response)
      [incoming.stream, response.stream, response.body]
    elsif !dispatched
      [response.stream, nil, nil]
    else
      incoming = engine_probe(server_connection).next_request
      [response.stream, incoming.stream, incoming.body]
    end
  end
end
