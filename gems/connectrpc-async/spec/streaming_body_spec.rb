# frozen_string_literal: true

require "protocol/http/body/completable"
require "protocol/http/body/streamable"
require_relative "support/streaming_body_examples"

RSpec.describe "Host streaming fallback body" do
  # protocol-http's wrappers, such as Completable, hide that a body streams.
  def with_streaming_host(body, probe, **)
    fallback = lambda do |request|
      streaming = Protocol::HTTP::Body::Streamable.response(request, &body)
      streaming.define_singleton_method(:close) do |error = nil|
        probe.close!
        super(error)
      end
      finished = ->(error) { probe.finished << error }
      Protocol::HTTP::Response[200, {}, Protocol::HTTP::Body::Completable.new(streaming, finished)]
    end
    host = ConnectRPC::Async::Host.new(server: server, fallback: fallback, **).start
    yield host, host.port
  ensure
    host&.close(grace: 0)
  end

  include_examples "a streaming fallback body"
end
