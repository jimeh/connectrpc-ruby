# frozen_string_literal: true

require_relative "http1_helpers"

# HTTP/1.1 uploads that request_body_timeout or request_body_deadline ends.
module RequestBodyHelpers
  include ConnectH1Helpers

  def error_name = "ConnectRPC::Async::Internal::RequestBodyTimeout"
  def encoded(name) = AsyncHelpers::MESSAGE.encode(AsyncHelpers::MESSAGE.new(name: name))
  def echo = AsyncHelpers::ECHO::ECHO
  def unary_head(framing, **) = request_head(echo, framing, media: "application/proto", **)
  def admitted(host) = host.instance_variable_get(:@session).instance_variable_get(:@admitted)

  # A response with a Content-Length.
  def unary_response(peer)
    status, headers = peer.head
    [status, headers, peer.socket.read(Integer(headers["content-length"].first))]
  end

  def whole_call(peer, name = "whole")
    peer.write(unary_head(:fixed, length: encoded(name).bytesize) + encoded(name))
    unary_response(peer).values_at(0, 2)
  end

  def instrumentation(completions)
    observer = Object.new
    observer.define_singleton_method(:finished) { |completion| completions << completion }
    subscriber = Object.new
    subscriber.define_singleton_method(:start) { |_call| observer }
    ConnectRPC::Instrumentation.new(subscribers: [subscriber])
  end
end
