# frozen_string_literal: true

require "connectrpc/rack"
require "stringio"
require_relative "http1_cancellation"

# A ConnectRPC::Rack fallback on Falcon: a separate core Server whose paths the
# native server does not handle. Its unary Hold method holds calls named hold*
# as the native probe's do. The Rack app records each request's injected
# env["connectrpc.cancellation"] and every rack.input read, and whether that
# token was cancelled when a read failed.
module FallbackCancellationHelpers
  include HTTP1CancellationHelpers

  HOLD = ConnectRPC::Method.new(service: "test.Fallback", name: "Hold", request_type: AsyncHelpers::MESSAGE,
                                response_type: AsyncHelpers::MESSAGE)

  # The reading fiber appends :reading and enters the wrapped read without
  # yielding, so a spec that polls until it sees :reading runs again only
  # once that read has blocked.
  class InputProbe
    def initialize(input, probe, token)
      @input = input
      @probe = probe
      @token = token
    end

    def read(...)
      @probe[:events] << [:reading]
      @input.read(...)
    rescue StandardError => e
      @probe[:events] << [:read_failed, e.class, @token&.cancelled?]
      raise
    end

    def gets(...) = @input.gets(...)
    def each(...) = @input.each(...)
    def rewind = @input.rewind
    def close = @input.close
  end

  def fallback_probe = cancellation_probe.merge(tokens: [], rack_errors: StringIO.new)

  def fallback_hold(probe)
    lambda do |message, context|
      next message unless message.name.start_with?("hold")

      begin
        held(probe, message.name, context)
        probe[:release][message.name].dequeue
        message
      ensure
        probe[:events] << [:unwound, message.name, context.cancelled?]
      end
    end
  end

  def fallback_service = ConnectRPC::Service.new(name: HOLD.service, rpcs: [HOLD])

  def fallback_server(probe)
    ConnectRPC::Server.new(services: [fallback_service], binding: ConnectRPC::Bindings::GoogleProtobuf.new,
                           handlers: { HOLD.path => fallback_hold(probe) },
                           instrumentation: cancellation_instrumentation(probe),
                           on_error: ->(error) { probe[:errors] << error })
  end

  # Records the request's token and probes rack.input, then runs `app`.
  # ConnectRPC::Rack logs internal errors to rack.errors, kept here.
  def probed(probe, app)
    lambda do |env|
      token = env["connectrpc.cancellation"]
      probe[:tokens] << token
      env["rack.errors"] = probe[:rack_errors]
      env["rack.input"] = InputProbe.new(env["rack.input"], probe, token) if env["rack.input"]
      app.call(env)
    end
  end

  def fallback_app(probe) = probed(probe, ConnectRPC::Rack.new(server: fallback_server(probe)))

  # Starts a prior-knowledge h2c POST of `body` in its own task and returns
  # the client connection and that task.
  def h2_post(task, origin, body)
    uri = URI(origin)
    raw = IO::Endpoint.tcp(uri.hostname, uri.port).connect
    client = Async::HTTP::Protocol::HTTP2.client(raw)
    request = Protocol::HTTP::Request["POST", HOLD.path, { "content-type" => "application/proto" }, body,
                                      scheme: uri.scheme, authority: uri.authority]
    call = task.async(finished: false) { client.call(request) }
    [raw, client, call]
  end

  def reset_stream(client) = client.streams.each_value.first.send_reset_stream(Protocol::HTTP2::Error::CANCEL)

  def close_h2(raw, client, call)
    call&.stop
    client&.close
    AsyncHelpers::INTERNAL.raw_close(raw) if raw
  end

  # A Connect unary Hold request as wire bytes.
  def hold_bytes(name, framing: :fixed, path: HOLD.path)
    body = message_bytes(name)
    head = "POST #{path} HTTP/1.1\r\nHost: localhost\r\nContent-Type: application/proto\r\n"
    if framing == :fixed
      "#{head}Content-Length: #{body.bytesize}\r\n\r\n#{body}"
    else
      "#{head}Transfer-Encoding: chunked\r\n\r\n#{body.bytesize.to_s(16)}\r\n#{body}\r\n0\r\n\r\n"
    end
  end
end
