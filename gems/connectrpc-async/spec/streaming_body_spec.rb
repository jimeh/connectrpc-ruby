# frozen_string_literal: true

require "protocol/http/body/completable"
require "protocol/http/body/streamable"
require_relative "support/streaming_body_examples"

RSpec.describe "Host streaming fallback body" do
  # protocol-http's wrappers, such as Completable, hide that a body streams.
  # `input` replaces the request's body, and `middleware` gets the streaming body.
  def with_streaming_host(body, probe, input: nil, middleware: nil, **)
    fallback = lambda do |request|
      streaming = Protocol::HTTP::Body::Streamable::ResponseBody.new(body, input || request.body)
      middleware&.call(streaming)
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

  # Neither body's close nor callback waits, so Async's cancellation is the only
  # interruption. On Falcon the close waits for the request's task.
  {
    "the body" => lambda(&:call),
    "a task of the body" => ->(write) { Async::Task.current.async { write.call }.wait }
  }.each do |name, start|
    it "lets the cleanup of #{name} finish after the client resets the stream, if nothing else writes" do
      expect_cleanups_to_finish(1, start, &:call)
    end
  end

  it "gives the body the input it was built with" do
    reactor do |task|
      body = lambda do |stream|
        stream.write(stream.read)
        stream.close
      end
      input = Protocol::HTTP::Body::Buffered.wrap("decoded")
      streaming_client(task, body, settings: {}, input: input) do |client, probe|
        stream = open_page(client, "y")
        wait_until(task, "the response's end") { !probe.closes.empty? }
        ping_through(task, client, "the end!")
        expect([client.wire.data_bytes[stream], probe.finished]).to eq([7, [nil]])
      end
    end
  end

  it "serves the rest of a body that middleware has begun to read" do
    reactor do |task|
      body = lambda do |stream|
        stream.write("first")
        stream.write("the rest")
        stream.close
      end
      streaming_client(task, body, settings: {}, middleware: :read.to_proc) do |client, probe|
        stream = open_page(client)
        wait_until(task, "the response's end") { !probe.closes.empty? }
        ping_through(task, client, "the end!")
        expect([client.wire.data_bytes[stream], client.wire.resets, probe.finished]).to eq([8, {}, [nil]])
      end
    end
  end
end
