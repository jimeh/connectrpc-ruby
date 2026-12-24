# frozen_string_literal: true

require_relative "support/half_open_peer"
require_relative "support/per_call_helpers"
require_relative "../../../spec/support/lifecycle_recorder"

# A peer that answers with frames an example writes itself, and the codes
# connect-go 1.21.1 reports for its resets.
module ConnectResetPeer # rubocop:disable Metrics/ModuleLength
  include HalfOpenPeer

  RESET = "HTTP/2 stream reset"
  PROTOCOL_ERROR = "HTTP/2 transport failed: HTTP/2 protocol error"
  MAPPED = { 0 => "internal", 1 => "internal", 2 => "internal", 3 => "internal", 4 => "internal", 6 => "internal",
             8 => "canceled", 9 => "internal", 10 => "internal", 11 => "resource_exhausted",
             12 => "permission_denied" }.transform_values { |code| [code, RESET] }.freeze
  # REFUSED_STREAM; then STREAM_CLOSED, HTTP_1_1_REQUIRED and an unregistered
  # code, which connect-go does not map.
  REFUSED = { 7 => ["unavailable", "HTTP/2 transport failed"] }.freeze
  BEFORE_HEAD = { **MAPPED, **REFUSED, **[5, 13, 14].to_h { |code| [code, ["unavailable", PROTOCOL_ERROR]] } }.freeze
  AFTER_HEAD = { unary: "unknown", server: "internal", client: "internal", bidi: "internal" }.transform_values do |code|
    { **MAPPED, **REFUSED, **[5, 13, 14].to_h { |reset| [reset, [code, RESET]] } }.freeze
  end.freeze
  METHODS = { unary: ConnectRPC::Method, server: ConnectRPC::ServerStreamMethod,
              client: ConnectRPC::ClientStreamMethod, bidi: ConnectRPC::BidiStreamMethod }.freeze

  def message(name) = AsyncHelpers::MESSAGE.new(name: name)
  def reply = AsyncHelpers::MESSAGE.encode(message("reply"))
  def complete_stream = half_open_envelope(0, reply) + half_open_envelope(2, "{}")

  # Runs `steps` in the peer with each request, its stream and the code its
  # x-reset header names. Without `wait_data: false` that is after the
  # request's first DATA arrived, so its HEADERS flush returned.
  def with_reset_peer(steps, settings: {}, wait_data: true)
    peer = threaded_recording_peer(settings: settings) do |incoming|
      incoming.body.read if wait_data
      steps.call(incoming.stream, Array(incoming.headers["x-reset"]).first.to_i, incoming)
    rescue Protocol::HTTP2::Error, IOError
      nil
    end
    yield "http://127.0.0.1:#{peer.peer.port}", peer.peer
  ensure
    peer&.stop
  end

  # Writes a response head in the request's protocol; a GET is unary.
  def head(incoming, status: 200, flags: 0, **fields)
    type = Array(incoming.headers["content-type"]).first || HalfOpenPeer::CONTENT_TYPES.fetch(:unary)
    incoming.stream.send_headers([[":status", status.to_s], ["content-type", type],
                                  *fields.map { |name, value| [name.to_s.tr("_", "-"), value.to_s] }], flags)
  end

  # Writes the block's frames in one flush, so the client's reader handles
  # them all before the call resumes.
  def in_one_write(stream)
    framer = stream.connection.instance_variable_get(:@framer)
    framer.define_singleton_method(:flush) { nil }
    begin
      yield
    ensure
      framer.singleton_class.remove_method(:flush)
      framer.flush
    end
  end

  def core_client(origin, transport, **)
    ConnectRPC::Client.new(base_url: origin, transport: transport, binding: ConnectRPC::Bindings::GoogleProtobuf.new,
                           **)
  end

  # One call of the kind, whose reset code the peer takes from its metadata;
  # returns the names of the replies.
  def invoke(client, kind, code, value: "x")
    method = half_open_method(METHODS.fetch(kind))
    options = { metadata: { "x-reset" => code.to_s }, timeout: 10 }
    received = []
    case kind
    when :unary then received << client.call(method, message(value), **options).message.name
    when :server
      client.server_stream(method, message(value), **options) { |reader| reader.each { received << it.name } }
    when :client then client.client_stream(method, **options) { |writer| writer.send_message(message(value)) }
    else
      client.bidi_stream(method, **options) do |duplex|
        duplex.send_message(message(value))
        duplex.each { received << it.name }
      end
    end
    received
  end

  # The error a call of this kind raises for each code.
  def resets(origin, transport, kind, codes)
    client = core_client(origin, transport)
    codes.to_h { |code| [code, error_of { invoke(client, kind, code) }] }
  end

  def error_of
    result = yield
    raise "Expected a ConnectRPC::Error, got #{result.inspect}"
  rescue ConnectRPC::Error => e
    e
  end

  def outcome(error) = [error.code, error.message]

  # The HTTP/2 code on the error's cause chain.
  def wire_code(error)
    error = error.cause until error.nil? || error.is_a?(Protocol::HTTP2::StreamError)
    error&.code
  end

  def stream_request(origin, path: "/half/stream", code: 0, deadline: nil, protocol: :connect)
    ConnectRPC::StreamRequest.new(
      url: URI("#{origin}#{path}"), http_method: "POST", deadline: deadline,
      headers: { "content-type" => [HalfOpenPeer::CONTENT_TYPES.fetch(protocol)], "x-reset" => [code.to_s] }
    )
  end

  def unary_request(origin, code: 0, **)
    request("#{origin}/half/unary", headers: { "content-type" => ["application/proto"], "x-reset" => [code.to_s] }, **)
  end

  # A Transport to the peer inside a reactor.
  def on_reactor(origin, **)
    reactor do |task|
      transport = ConnectRPC::Async::Transport.new(origin: origin, **)
      yield transport, task
    ensure
      transport&.close(grace: 0)
    end
  end

  # The same for each HTTP/2 client and the threads it runs calls on.
  def on_client(name, origin, &)
    case name
    when :transport then on_reactor(origin, &)
    when :threaded
      transport = threaded(origin: origin)
      begin
        yield transport
      ensure
        transport.close(grace: 0)
      end
    when :per_call_threaded then yield per_call
    else reactor { yield per_call }
    end
  end

  def read_all(exchange)
    bytes = +"".b
    while (chunk = exchange.read(16_384))
      bytes << chunk
    end
    bytes
  end

  # Wraps the client connection's socket; FrameGate options select the frame.
  def wrap_client(transport, **)
    resource = transport.instance_variable_get(:@resources).first
    gate = FrameGate.new(resource.socket, **)
    resource.connection.stream.instance_variable_set(:@io, gate)
    gate
  end

  # Runs the block while a sibling stream's first DATA is held mid-write, so
  # the sibling owns the connection's frame guard; its call then completes.
  def holding_guard(transport, task, origin)
    gate = wrap_client(transport, frame_type: Protocol::HTTP2::DataFrame::TYPE)
    gate.armed = true
    sibling = task.async(finished: false) do
      transport.open_stream(stream_request(origin, path: "/half/sibling")) do |exchange|
        exchange.write("sibling")
        exchange.close_send
        read_all(exchange)
      end
    end
    gate.started.dequeue
    yield
  ensure
    gate.release.enqueue(true)
    expect(sibling.wait).to eq(complete_stream)
  end

  def answer_sibling(incoming)
    incoming.body.join
    head(incoming)
    incoming.stream.send_data(complete_stream, Protocol::HTTP2::END_STREAM)
  end

  # Answers a call in its protocol with `reply` once its request ended. With
  # `early`, the response head goes first, before the request body is read.
  def answer(incoming, early: false)
    head(incoming) if early
    incoming.body&.join
    head(incoming) unless early
    stream = incoming.stream
    case Array(incoming.headers["content-type"]).first
    when HalfOpenPeer::CONTENT_TYPES.fetch(:grpc)
      stream.send_data(half_open_envelope(0, reply))
      stream.send_headers([%w[grpc-status 0]], Protocol::HTTP2::END_STREAM)
    when HalfOpenPeer::CONTENT_TYPES.fetch(:connect) then stream.send_data(complete_stream, Protocol::HTTP2::END_STREAM)
    else stream.send_data(reply, Protocol::HTTP2::END_STREAM)
    end
  end

  # A GOAWAY with `code`, graceful by default, whose last stream ID is below
  # the stream, or with `last` instead.
  def goaway_below(stream, code = Protocol::HTTP2::Error::NO_ERROR, last: stream.id - 2)
    frame = Protocol::HTTP2::GoawayFrame.new
    frame.pack(last, code, "")
    stream.connection.write_frame(frame)
  end

  # Runs `call` on a Transport while the client's write of the call's request
  # head is held after the whole head reached the peer, as a full socket holds
  # its flush, until the client's reader has run the connection's `hook` for
  # the peer's answer. A sibling stream is in flight on the same connection
  # throughout and completes. Yields the call's result or ConnectRPC::Error,
  # the Transport and the call's first stream ID. Options go to the Transport.
  def answered_during_head(origin, peer, hook, call, inline: false, **)
    on_reactor(origin, **) do |transport, task|
      close_sibling = Async::Queue.new
      sibling = task.async(finished: false) do
        transport.open_stream(stream_request(origin, path: "/half/sibling")) do |exchange|
          exchange.write("sibling")
          close_sibling.dequeue
          exchange.close_send
          read_all(exchange)
        end
      end
      wait_until(task, "sibling HEADERS") { peer.headers_frames.any? }
      connection = transport.instance_variable_get(:@resources).first.connection
      # The nine-byte frame header stays buffered, then writing the payload
      # drains the whole frame inside Framer#write_frame, before flush.
      connection.stream.minimum_write_size = 10 if inline
      handled = []
      connection.define_singleton_method(hook) do |frame|
        super(frame)
      ensure
        handled << frame
      end
      gate = wrap_client(transport, frame_type: Protocol::HTTP2::HeadersFrame::TYPE, whole: true)
      gate.armed = true
      result = task.async(finished: false) do
        call.call(transport)
      rescue ConnectRPC::Error => e
        e
      end
      gate.started.dequeue
      # Until the sibling's request ends, the peer sends nothing else.
      wait_until(task, "#{hook} handled during the head") { handled.any? }
      gate.release.enqueue(true)
      id = peer.headers_frames[1][1]
      outcome = result.wait
      close_sibling.enqueue(true)
      expect(sibling.wait).to eq(complete_stream)
      yield outcome, transport, id
    ensure
      gate&.release&.enqueue(true)
      close_sibling&.enqueue(true)
    end
  end

  # A call held in its request head or final DATA on an otherwise idle connection;
  # see #refused_alone. `frames` lists the selected frames the client's reader
  # has handled, and `result` is the call's task.
  LoneHead = Struct.new(:transport, :task, :resource, :gate, :result, :frames)

  # Runs `call` on a Transport whose only connection already carried one
  # finished call, with no other stream open, and yields a LoneHead once the
  # client's request head (or final DATA with final_data: true) is held after
  # reaching the peer. The call's task returns its result or ConnectRPC::Error.
  # Options go to the Transport. Its receive windows stay static: io-stream
  # flushes pending writes before each socket read, so a BDP PING ACK read
  # after the head write started would leave the reader waiting behind the
  # held write, before it reads the GOAWAY.
  def refused_alone(origin, call, final_data: false, observe: :receive_goaway, **)
    on_reactor(origin, dynamic_receive_windows: false, **) do |transport, task|
      expect(invoke(core_client(origin, transport), :unary, 0)).to eq(["reply"])
      resource = transport.instance_variable_get(:@resources).first
      frames = []
      resource.connection.define_singleton_method(observe) do |frame|
        super(frame)
      ensure
        frames << frame
      end
      frame = if final_data
                { frame_type: Protocol::HTTP2::DataFrame::TYPE, flags: Protocol::HTTP2::END_STREAM }
              else
                { frame_type: Protocol::HTTP2::HeadersFrame::TYPE }
              end
      gate = wrap_client(transport, **frame, whole: true)
      gate.armed = true
      result = task.async(finished: false) do
        call.call(transport)
      rescue ConnectRPC::Error => e
        e
      end
      gate.started.dequeue
      yield LoneHead.new(transport, task, resource, gate, result, frames)
    ensure
      gate&.release&.enqueue(true)
    end
  end

  # Peer steps that answer each call but the second, whose stream a GOAWAY
  # with `code` refuses.
  def refusing_second(code = Protocol::HTTP2::Error::NO_ERROR)
    attempts = 0
    lambda do |stream, _, incoming|
      next goaway_below(stream, code) if (attempts += 1) == 2

      answer(incoming)
    end
  end

  # Resets the stream with `code`, then sends a GOAWAY below it, in one flush,
  # so the client's reader handles both while the call's head is held.
  def reset_then_goaway(stream, code)
    in_one_write(stream) do
      stream.send_reset_stream(code)
      goaway_below(stream)
    end
  end

  # A reset the peer sent before its GOAWAY decides the call as when both
  # arrive after the request head: [call, reset code, retry_refused] map to
  # whether the call is resent.
  HELD_RESETS = { ["Connect unary", 8, true] => false, ["Connect GET", 8, true] => false,
                  ["Connect unary", 0, true] => false, ["Connect unary", 7, true] => true,
                  ["Connect GET", 7, true] => true, ["Connect unary", 7, false] => false,
                  ["gRPC unary", 8, true] => false, ["gRPC unary", 0, true] => false }.freeze
  # What a gRPC call reports for a reset before its response head.
  GRPC_RESETS = { 8 => ["canceled", "HTTP/2 stream reset"],
                  0 => ["internal", "HTTP/2 NO_ERROR reset without gRPC status"] }.freeze
  # The cause chain of a call the peer refused, by the refusal's frame.
  REFUSALS = { reset: [[Protocol::HTTP::RefusedError, "Stream refused."]],
               goaway: [[Protocol::HTTP::RefusedError, "GOAWAY: request not processed."]] }.freeze

  # A call that HELD_RESETS does not resend fails as for a reset before the
  # response head: with the reset's code on its cause chain, none for an
  # orderly close, and a refused call's cause is the reset's refusal, not the
  # GOAWAY's.
  def expect_reset_outcome(outcome, code, name = "Connect unary")
    expect(outcome).to be_a(ConnectRPC::Error)
    return expect(outcome(outcome)).to(eq(GRPC_RESETS.fetch(code))) if name.start_with?("gRPC")

    expect(outcome(outcome)).to eq(BEFORE_HEAD.fetch(code))
    if code == Protocol::HTTP2::Error::REFUSED_STREAM
      expect(causes(outcome)).to eq([[Protocol::HTTP::RefusedError, "Stream refused."]])
    else
      expect(wire_code(outcome)).to eq(code.zero? ? nil : code)
    end
  end

  def goaway_handled(run) = wait_until(run.task, "GOAWAY handled during the head") { run.frames.any? }

  # The call's result or ConnectRPC::Error, once its task finished.
  def settled(run, within: 2)
    wait_until(run.task, "call settled", within: within) { run.result.finished? }
    run.result.wait
  end

  # The error's class and message, and those of each cause.
  def causes(error)
    found = []
    found << [error.class, error.message] while (error = error.cause)
    found
  end

  # The first connection retired with its leases returned. The peer's reader
  # for it has ended, so it read every frame the client sent, and it saw
  # `headers` HEADERS in all and no reset of the held stream.
  def expect_lone_retired(peer, run, headers:)
    wait_until(run.task, "peer's first connection reader ended") { peer.connections.first.closed? }
    expect(client_resets(peer, peer.headers_frames[1][1])).to be_empty
    expect(peer.headers_frames.size).to eq(headers)
    expect(run.resource.send(:retirement_completed?)).to be(true)
    expect(lease_usage(run.transport)).to eq(0)
  end
end

RSpec.describe "Connect calls reset by the peer" do
  include PerCallHelpers
  include ConnectResetPeer

  def reset_at_once = ->(stream, code, _) { stream.send_reset_stream(code) }

  # `status` heads carry no body.
  def reset_after_head(status: 200)
    lambda do |stream, code, incoming|
      head(incoming, status: status)
      stream.send_reset_stream(code)
    end
  end

  def outcomes(errors) = errors.transform_values { |error| outcome(error) }
  def wire_codes(errors) = errors.transform_values { |error| wire_code(error) }

  %i[unary server].each do |kind|
    it "reports each code before the head of a #{kind} call" do
      with_reset_peer(reset_at_once) do |origin, _|
        errors = on_reactor(origin) { |transport, _| resets(origin, transport, kind, 0..14) }
        expect(outcomes(errors)).to eq(ConnectResetPeer::BEFORE_HEAD)
        # An orderly or refused close carries no code before the head.
        expect(wire_codes(errors)).to eq((0..14).to_h { |code| [code, (code unless [0, 7].include?(code))] })
      end
    end

    it "reports each code after the head of a #{kind} call" do
      with_reset_peer(reset_after_head) do |origin, _|
        errors = on_reactor(origin) { |transport, _| resets(origin, transport, kind, 0..14) }
        expect(outcomes(errors)).to eq(ConnectResetPeer::AFTER_HEAD.fetch(kind))
        expect(wire_codes(errors)).to eq((0..14).to_h { |code| [code, (code unless code == 7)] })
      end
    end
  end

  { transport: %i[unary server client bidi], threaded: %i[unary server], per_call_threaded: %i[unary server],
    per_call_inline: %i[unary server] }.each do |name, kinds|
    it "reports resets on every kind of call the #{name} client makes" do
      codes = [0, 2, 8, 5]
      observed = [reset_at_once, reset_after_head].map do |steps|
        with_reset_peer(steps) do |origin, _|
          on_client(name, origin) do |transport|
            kinds.to_h { |kind| [kind, outcomes(resets(origin, transport, kind, codes))] }
          end
        end
      end
      expected = [kinds.to_h { |kind| [kind, ConnectResetPeer::BEFORE_HEAD.slice(*codes)] },
                  ConnectResetPeer::AFTER_HEAD.slice(*kinds).transform_values { |table| table.slice(*codes) }]
      expect(observed).to eq(expected)
    end
  end

  # NO_ERROR closes the body as if it had ended, so nothing but the recorded
  # reset tells a cut response from a whole one. `missing` counts the bytes the
  # Content-Length announces beyond the body, nil without that header.
  {
    "after the head" => [false, nil],
    "after a whole message" => [true, nil],
    "after a whole message with its Content-Length" => [true, 0],
    "inside its Content-Length" => [true, 1]
  }.each do |cut, (body, missing)|
    it "fails a unary response a NO_ERROR reset cut #{cut}" do
      steps = lambda do |stream, code, incoming|
        fields = missing ? { content_length: reply.bytesize + missing } : {}
        head(incoming, **fields)
        stream.send_data(reply) if body
        stream.send_reset_stream(code)
      end
      with_reset_peer(steps) do |origin, _|
        error = on_reactor(origin) { |transport, _| resets(origin, transport, :unary, [0]).fetch(0) }
        expect(outcome(error)).to eq(["internal", ConnectResetPeer::RESET])
        # The short body failed by itself; otherwise the cause is the reset.
        expect(error.cause).to be_a(missing == 1 ? EOFError : Protocol::HTTP2::StreamError)
      end
    end
  end

  {
    "between messages" => ->(bytes) { bytes.byteslice(0, bytes.bytesize - 7) },
    "inside an envelope" => ->(bytes) { bytes.byteslice(0, 8) },
    "after the end-stream message" => ->(bytes) { bytes }
  }.each do |cut, slice|
    it "fails a server stream a NO_ERROR reset cut #{cut}" do
      steps = lambda do |stream, code, incoming|
        head(incoming)
        stream.send_data(slice.call(complete_stream))
        stream.send_reset_stream(code)
      end
      with_reset_peer(steps) do |origin, _|
        error = on_reactor(origin) { |transport, _| resets(origin, transport, :server, [0]).fetch(0) }
        expect([*outcome(error), wire_code(error)]).to eq(["internal", ConnectResetPeer::RESET, 0])
      end
    end
  end

  # A stream reset that protocol-http2 or async-http makes itself, for a frame
  # it rejects, closes the body as if it had ended.
  {
    "a stream WINDOW_UPDATE of 0" => lambda do |stream|
      frame = Protocol::HTTP2::WindowUpdateFrame.new(stream.id)
      frame.pack(0)
      stream.write_frame(frame)
    end,
    "a second, non-final HEADERS with a connection field" => lambda do |stream|
      stream.send_headers([[":status", "200"], %w[connection close]])
    end,
    "trailers with a connection field" => lambda do |stream|
      stream.send_headers([%w[connection close]], Protocol::HTTP2::END_STREAM)
    end
  }.each do |trigger, violate|
    { "a unary call without a body" => [:unary, nil], "a unary call with a whole reply" => %i[unary reply],
      "a server stream with its whole body" => %i[server complete_stream],
      "a bidi stream with its whole body" => %i[bidi complete_stream] }.each do |call, (kind, body)|
      it "fails #{call} that the client reset over #{trigger}" do
        steps = lambda do |stream, _, incoming|
          head(incoming)
          stream.send_data(send(body)) if body
          violate.call(stream)
        end
        with_reset_peer(steps) do |origin, _|
          error = on_reactor(origin) { |transport, _| resets(origin, transport, kind, [0]).fetch(0) }
          expect(outcome(error)).to eq(["unavailable", ConnectResetPeer::PROTOCOL_ERROR])
        end
      end
    end
  end

  # The other ways a response can end, before a reset that follows. An interim
  # head's content-type does not make the call a gRPC one.
  {
    "its head" => ["", ->(_, incoming) { head(incoming, flags: Protocol::HTTP2::END_STREAM) }],
    "trailers" => ["reply", lambda do |stream, incoming|
      head(incoming)
      stream.send_data(reply)
      stream.send_headers([%w[x-trailer 1]], Protocol::HTTP2::END_STREAM)
    end],
    "DATA after an interim gRPC head" => ["reply", lambda do |stream, incoming|
      stream.send_headers([[":status", "103"], %w[content-type application/grpc]])
      head(incoming)
      stream.send_data(reply, Protocol::HTTP2::END_STREAM)
    end]
  }.each do |frame, (name, answer)|
    it "returns a whole unary reply that ended with #{frame}" do
      steps = lambda do |stream, code, incoming|
        in_one_write(stream) do
          instance_exec(stream, incoming, &answer)
          stream.send_reset_stream(code)
        end
      end
      with_reset_peer(steps, settings: { HalfOpenPeer::WINDOW => 16_384 }) do |origin, _|
        on_reactor(origin) do |transport, _|
          expect(invoke(core_client(origin, transport), :unary, 8, value: "x" * 65_536)).to eq([name])
        end
      end
    end
  end

  # The last DATA frame's padding makes stream credit due, so the client's
  # reader waits for the frame guard after the body's end woke the consumer.
  it "reads a whole stream while credit for its last frame waits for the frame guard" do
    window = 65_535
    body = "x" * ((window / 4) - 100)
    go = Thread::Queue.new
    steps = lambda do |stream, _, incoming|
      next answer_sibling(incoming) if incoming.path == "/half/sibling"

      incoming.body.join
      head(incoming)
      stream.send_data(body)
      go.pop
      stream.send_data("", Protocol::HTTP2::END_STREAM, padding_size: 255)
    end
    with_reset_peer(steps) do |origin, _|
      reactor do |task|
        transport = ConnectRPC::Async::Transport.new(origin: origin, stream_receive_window: window,
                                                     dynamic_receive_windows: false)
        transport.open_stream(stream_request(origin)) do |exchange|
          exchange.write("first")
          exchange.close_send
          received = exchange.read(body.bytesize)
          received << exchange.read(body.bytesize) while received.bytesize < body.bytesize
          stream = half_open_operation(transport).fetch(:response).stream
          holding_guard(transport, task, origin) do
            go << true
            expect(exchange.read(1)).to be_nil
            expect(guard_waiters(stream.connection)).to eq(1)
          end
          expect(received).to eq(body)
        end
      ensure
        transport&.close(grace: 0)
      end
    end
  end

  # The upload is larger than the window the peer never reopens, so it is
  # still open when the response ends and the reset follows it.
  [0, 2, 8].each do |code|
    it "returns a whole unary reply that reset code #{code} followed while the upload was open" do
      steps = lambda do |stream, reset, incoming|
        in_one_write(stream) do
          head(incoming)
          stream.send_data(reply, Protocol::HTTP2::END_STREAM)
          stream.send_reset_stream(reset)
        end
      end
      with_reset_peer(steps, settings: { HalfOpenPeer::WINDOW => 16_384 }) do |origin, _|
        on_reactor(origin) do |transport, _|
          client = core_client(origin, transport)
          expect(invoke(client, :unary, code, value: "x" * 65_536)).to eq(["reply"])
        end
      end
    end

    it "reads a whole stream that reset code #{code} followed while the producer was open" do
      steps = lambda do |stream, reset, incoming|
        head(incoming)
        stream.send_data(complete_stream, Protocol::HTTP2::END_STREAM)
        stream.send_reset_stream(reset)
      end
      with_reset_peer(steps) do |origin, _|
        on_reactor(origin) do |transport, task|
          transport.open_stream(stream_request(origin, code: code)) do |exchange|
            exchange.write("first")
            stream = half_open_operation(transport).fetch(:response).stream
            wait_until(task, "peer reset read") { stream.closed? }
            expect(read_all(exchange)).to eq(complete_stream)
            expect(exchange.finish).to be_nil
          end
        end
      end
    end

    # The producer closed first, so its END_STREAM is committed and waits
    # behind a sibling's frame with the DATA before it.
    it "reads a whole stream that reset code #{code} followed while committed DATA waited for the frame guard" do
      go = Thread::Queue.new
      main_read = Thread::Queue.new
      steps = lambda do |stream, reset, incoming|
        next answer_sibling(incoming) if incoming.path == "/half/sibling"

        main_read << true
        go.pop
        head(incoming)
        stream.send_data(complete_stream, Protocol::HTTP2::END_STREAM)
        stream.send_reset_stream(reset)
      end
      with_reset_peer(steps) do |origin, _|
        on_reactor(origin) do |transport, task|
          transport.open_stream(stream_request(origin, path: "/half/main", code: code)) do |exchange|
            exchange.write("first")
            main_read.pop
            stream = half_open_operation(transport).fetch(:response).stream
            holding_guard(transport, task, origin) do
              exchange.write("second")
              wait_until(task, "DATA waits for the guard") { guard_waiters(stream.connection) == 1 }
              exchange.close_send
              go << true
              wait_until(task, "peer reset read") { stream.closed? }
              expect(read_all(exchange)).to eq(complete_stream)
              expect(exchange.finish).to be_nil
            end
          end
        end
      end
    end

    it "reads a whole stream that reset code #{code} followed after its END_STREAM crossed the response's" do
      go = Thread::Queue.new
      steps = lambda do |stream, reset, incoming|
        go.pop
        head(incoming)
        stream.send_data(complete_stream, Protocol::HTTP2::END_STREAM)
        go.pop
        frame = Protocol::HTTP2::ResetStreamFrame.new(stream.id)
        frame.pack(reset)
        stream.connection.write_frame(frame)
      end
      with_reset_peer(steps) do |origin, _|
        on_reactor(origin) do |transport, task|
          transport.open_stream(stream_request(origin, code: code)) do |exchange|
            exchange.write("first")
            stream = half_open_operation(transport).fetch(:response).stream
            gate = wrap_client(transport, frame_type: Protocol::HTTP2::DataFrame::TYPE,
                                          flags: Protocol::HTTP2::END_STREAM)
            gate.armed = true
            received = []
            %i[receive_data receive_reset_stream].each do |hook|
              stream.connection.define_singleton_method(hook) do |frame|
                super(frame).tap { received << hook if frame.stream_id == stream.id }
              end
            end
            exchange.close_send
            gate.started.dequeue
            go << true
            wait_until(task, "response end read") { received.include?(:receive_data) }
            gate.release.enqueue(true)
            wait_until(task, "END_STREAM flushed") { gate.written? && stream.output_task.finished? }
            go << true
            wait_until(task, "peer reset read") { received.include?(:receive_reset_stream) }
            expect(stream).to be_closed
            expect(read_all(exchange)).to eq(complete_stream)
          end
        end
      end
    end
  end

  # The peer reopens no window: the first fragment is sent, the second waits
  # for credit in the output, the third is queued and the fourth blocks.
  {
    "before the head" => [nil, { 2 => "internal", 8 => "canceled", 5 => "unavailable" }],
    "after the head" => [200, { 0 => "internal", 8 => "canceled", 5 => "internal" }],
    "after a 403 head" => [403, { 0 => "permission_denied", 2 => "permission_denied", 7 => "permission_denied" }]
  }.each do |phase, (status, codes)|
    it "reports a reset #{phase} from a blocked write, a later write and a read" do
      go = Thread::Queue.new
      steps = lambda do |stream, code, incoming|
        go.pop
        head(incoming, status: status) if status
        stream.send_reset_stream(code)
      end
      with_reset_peer(steps, settings: { HalfOpenPeer::WINDOW => 16_384 }) do |origin, _|
        on_reactor(origin) do |transport, task|
          observed = codes.to_h do |code, _|
            errors = transport.open_stream(stream_request(origin, code: code)) do |exchange|
              body = exchange.instance_variable_get(:@body)
              3.times { exchange.write("x" * 16_384) }
              blocked = task.async(finished: false) { error_of { exchange.write("x" * 16_384) } }
              wait_until(task, "write waits to queue") { body.instance_variable_get(:@changed).waiting? }
              go << true
              [blocked.wait, error_of { exchange.write("late") }, error_of { read_all(exchange) }]
            end
            [code, errors.map(&:code)]
          end
          expect(observed).to eq(codes.transform_values { |expected| [expected] * 3 })
        end
      end
    end
  end

  it "counts an interim head as before the head" do
    steps = lambda do |stream, code, _|
      stream.send_headers([[":status", "103"]])
      stream.send_reset_stream(code)
    end
    with_reset_peer(steps) do |origin, _|
      errors = on_reactor(origin) { |transport, _| resets(origin, transport, :unary, [5, 8]) }
      expect(outcomes(errors)).to eq(ConnectResetPeer::BEFORE_HEAD.slice(5, 8))
    end
  end

  # The client's write of the request head is held after the whole head
  # reached the peer, as a full socket holds its flush, until the client's
  # reader has handled the peer's reset of the call. A sibling stream is in
  # flight on the same connection throughout. A large head spans CONTINUATION
  # frames.
  { [7, :small] => false, [8, :small] => false, [7, :large] => true, [2, :large] => true }
    .each do |(code, size), continued|
      it "fails only the call reset with #{code} during its #{size} request head" do
        steps = lambda do |stream, reset, incoming|
          next answer_sibling(incoming) if incoming.path == "/half/sibling"

          stream.send_reset_stream(reset)
        end
        # async-http's own limit is 32 KiB, less than the large head.
        settings = { Protocol::HTTP2::Settings::MAXIMUM_HEADER_LIST_SIZE => 65_536 }
        with_reset_peer(steps, settings: settings, wait_data: false) do |origin, peer|
          on_reactor(origin) do |transport, task|
            close_sibling = Async::Queue.new
            sibling = task.async(finished: false) do
              transport.open_stream(stream_request(origin, path: "/half/sibling")) do |exchange|
                exchange.write("sibling")
                close_sibling.dequeue
                exchange.close_send
                read_all(exchange)
              end
            end
            wait_until(task, "sibling HEADERS") { peer.headers_frames.any? }
            connection = transport.instance_variable_get(:@resources).first.connection
            # Stream IDs whose RST_STREAM the reader handled, or failed on.
            handled = []
            connection.define_singleton_method(:receive_reset_stream) do |frame|
              super(frame)
            ensure
              handled << frame.stream_id
            end
            gate = wrap_client(transport, frame_type: Protocol::HTTP2::HeadersFrame::TYPE, whole: true)
            gate.armed = true
            metadata = { "x-reset" => code.to_s }
            metadata["x-large"] = SecureRandom.hex(20_000) if size == :large
            call = task.async(finished: false) do
              error_of do
                core_client(origin, transport).call(half_open_method(ConnectRPC::Method), message("x"),
                                                    metadata: metadata, timeout: 10)
              end
            end
            gate.started.dequeue
            id = connection.streams.keys.max
            wait_until(task, "reset handled during the head") { handled.include?(id) }
            gate.release.enqueue(true)
            error = call.wait
            close_sibling.enqueue(true)
            expect(sibling.wait).to eq(complete_stream)
            expect(outcome(error)).to eq(ConnectResetPeer::BEFORE_HEAD.fetch(code))
            expect(wire_code(error)).to eq(code == 7 ? nil : code)
            # A refused call is sent once more, on a new stream.
            expect(peer.sent_resets.map { it[1] }).to eq(code == 7 ? [id, id + 2] : [id])
            # A later call still opens a stream on the same connection.
            later = resets(origin, transport, :unary, [8]).fetch(8)
            expect(outcome(later)).to eq(ConnectResetPeer::BEFORE_HEAD.fetch(8))
            expect(peer.goaways).to be_empty
            expect(peer.accepted).to eq(1)
            # The peer read the reset call's head as one HEADERS frame or with CONTINUATION frames.
            head_flags = peer.headers_frames[1].last
            expect(head_flags.anybits?(Protocol::HTTP2::END_HEADERS)).to eq(!continued)
          ensure
            gate&.release&.enqueue(true)
            close_sibling&.enqueue(true)
          end
        end
      end
    end

  # Calls whose request head the peer answers while the client still writes
  # it. A GET's head carries END_STREAM; the others open the stream.
  def early_calls(origin)
    get = ConnectRPC::Method.new(service: "half", name: "Stream", request_type: AsyncHelpers::MESSAGE,
                                 response_type: AsyncHelpers::MESSAGE, idempotency: :no_side_effects)
    { "Connect unary" => ->(transport) { invoke(core_client(origin, transport), :unary, 0) },
      "Connect GET" => lambda do |transport|
        [core_client(origin, transport, use_get: true).call(get, message("x"), timeout: 10).message.name]
      end,
      "gRPC unary" => ->(transport) { invoke(core_client(origin, transport, protocol: :grpc), :unary, 0) },
      "Connect server stream" => ->(transport) { invoke(core_client(origin, transport), :server, 0) } }
  end

  # A GET has no body to wait for, so its whole response arrives at once.
  { "Connect unary" => :receive_headers, "gRPC unary" => :receive_headers,
    "Connect server stream" => :receive_headers, "Connect GET" => :receive_data }.each do |name, hook|
    it "reads the response to a #{name} call whose response #{hook == :receive_data ? 'ended' : 'head arrived'} " \
       "during its request head" do
      steps = lambda do |_, _, incoming|
        next answer_sibling(incoming) if incoming.path == "/half/sibling"

        answer(incoming, early: true)
      end
      with_reset_peer(steps, wait_data: false) do |origin, peer|
        call = early_calls(origin).fetch(name)
        answered_during_head(origin, peer, hook, call) do |outcome, transport, id|
          expect(outcome).to eq(["reply"])
          # Neither reset nor sent again.
          expect(client_resets(peer, id)).to be_empty
          expect(peer.headers_frames.size).to eq(2)
          expect(call.call(transport)).to eq(["reply"])
          expect(peer.goaways).to be_empty
          expect(peer.accepted).to eq(1)
        end
      end
    end
  end

  # Only a Connect unary call is sent again after a refusal, and only with
  # retry_refused.
  { ["Connect unary", true] => true, ["Connect GET", true] => true, ["Connect GET", false] => false,
    ["Connect server stream", true] => false }.each do |(name, retry_refused), resent|
    it "treats a #{name} call that a GOAWAY refused during its request head as refused " \
       "(retry_refused: #{retry_refused})" do
      attempts = 0
      steps = lambda do |stream, _, incoming|
        next answer_sibling(incoming) if incoming.path == "/half/sibling"
        next goaway_below(stream) if (attempts += 1) == 1

        answer(incoming)
      end
      with_reset_peer(steps, wait_data: false) do |origin, peer|
        call = early_calls(origin).fetch(name)
        policy = ConnectRPC::Async::ConnectionPolicy.new(retry_refused: retry_refused)
        answered_during_head(origin, peer, :receive_goaway, call,
                             connection_policy: policy) do |outcome, transport, id|
          if resent
            expect(outcome).to eq(["reply"])
          else
            # As for a GOAWAY refusal after the request head.
            expect(outcome(outcome)).to eq(["unavailable", "HTTP/2 transport failed"])
            causes = []
            error = outcome
            causes << [error.class, error.message] while (error = error.cause)
            expect(causes).to eq([[Protocol::HTTP::RefusedError, "GOAWAY: request not processed."]])
          end
          expect(client_resets(peer, id)).to be_empty
          expect(peer.headers_frames.size).to eq(resent ? 3 : 2)
          expect(call.call(transport)).to eq(["reply"])
          expect(peer.accepted).to eq(2)
        end
      end
    end
  end

  # The peer resets the call's stream, then refuses it with a GOAWAY, while
  # its head is held. The reset still decides the outcome.
  ConnectResetPeer::HELD_RESETS.each do |(name, code, retry_refused), resent|
    it "decides a #{name} call by the reset code #{code} the peer sent before a GOAWAY refused its request head " \
       "(retry_refused: #{retry_refused})" do
      attempts = 0
      steps = lambda do |stream, _, incoming|
        next answer_sibling(incoming) if incoming.path == "/half/sibling"
        next reset_then_goaway(stream, code) if (attempts += 1) == 1

        answer(incoming)
      end
      with_reset_peer(steps, wait_data: false) do |origin, peer|
        call = early_calls(origin).fetch(name)
        policy = ConnectRPC::Async::ConnectionPolicy.new(retry_refused: retry_refused)
        answered_during_head(origin, peer, :receive_goaway, call,
                             connection_policy: policy) do |outcome, transport, id|
          resent ? expect(outcome).to(eq(["reply"])) : expect_reset_outcome(outcome, code, name)
          expect(client_resets(peer, id)).to be_empty
          expect(peer.headers_frames.size).to eq(resent ? 3 : 2)
          expect(call.call(transport)).to eq(["reply"])
          expect(peer.accepted).to eq(2)
        end
      end
    end
  end

  [7, 8].each do |code|
    it "keeps reset #{code} and never retries contradictory HEADERS during the request head" do
      steps = lambda do |stream, _, incoming|
        next answer_sibling(incoming) if incoming.path == "/half/sibling"

        # A broken peer answers a reset stream. The sibling's response must
        # still decode against this header block's HPACK table.
        in_one_write(stream) do
          stream.send_reset_stream(code)
          frame = Protocol::HTTP2::HeadersFrame.new(stream.id, Protocol::HTTP2::END_STREAM)
          fields = [[":status", "200"], ["content-type", "application/connect+proto"]]
          frame.pack(stream.connection.encode_headers(fields))
          stream.connection.write_frame(frame)
        end
      end
      with_reset_peer(steps, wait_data: false) do |origin, peer|
        call = early_calls(origin).fetch("Connect GET")
        answered_during_head(origin, peer, :receive_headers, call, inline: true) do |result, transport, id|
          expect_reset_outcome(result, code)
          expect(peer.headers_frames.size).to eq(2)
          expect(client_resets(peer, id)).to be_empty
          expect(lease_usage(transport)).to eq(0)
        end
      end
    end
  end

  %i[goaway reset].each do |refusal|
    it "never replays a POST after #{refusal} and contradictory HEADERS during the request head" do
      attempts = []
      steps = lambda do |stream, _, incoming|
        next answer_sibling(incoming) if incoming.path == "/half/sibling"

        attempts << incoming.method
        next answer(incoming) if attempts.size > 1

        in_one_write(stream) do
          refusal == :goaway ? goaway_below(stream) : stream.send_reset_stream(7)
          # The sibling's response reuses this block's dynamic HPACK entry.
          frame = Protocol::HTTP2::HeadersFrame.new(stream.id, Protocol::HTTP2::END_STREAM)
          fields = [[":status", "200"], ["content-type", HalfOpenPeer::CONTENT_TYPES.fetch(:connect)]]
          frame.pack(stream.connection.encode_headers(fields))
          stream.connection.write_frame(frame)
        end
      end
      with_reset_peer(steps, wait_data: false) do |origin, peer|
        call = early_calls(origin).fetch("Connect unary")
        policy = ConnectRPC::Async::ConnectionPolicy.new(retry_refused: true)
        answered_during_head(origin, peer, :receive_headers, call, connection_policy: policy) do |result, transport, id|
          expect(attempts).to eq(["POST"])
          expect(result).to be_a(ConnectRPC::Error)
          expect(result.code).to eq("unavailable")
          expect(causes(result)).to eq(ConnectResetPeer::REFUSALS.fetch(refusal))
          expect(peer.headers_frames.size).to eq(2)
          expect(client_resets(peer, id)).to be_empty
          expect(lease_usage(transport)).to eq(0)
        end
      end
    end
  end

  it "keeps invalid informational gRPC END_STREAM and closes once when the request head fails" do
    steps = lambda do |stream, _, incoming|
      next answer(incoming) if stream.id == 1

      head(incoming, status: 103, flags: Protocol::HTTP2::END_STREAM)
    end
    with_reset_peer(steps, wait_data: false) do |origin, _|
      refused_alone(origin, early_calls(origin).fetch("gRPC unary")) do |run|
        stream = run.resource.connection.streams.values.first
        closes = []
        stream.define_singleton_method(:closed) do |error|
          closes << error
          super(error)
        end
        wait_until(run.task, "gRPC header rejection") { stream.grpc_error }
        run.gate.release.enqueue(Errno::EPIPE.new)
        result = settled(run)
        aggregate_failures do
          expect(outcome(result)).to eq(["internal", "Informational gRPC HEADERS ended the stream"])
          expect(closes).to eq([nil])
          expect(stream).to be_closed
          expect(lease_usage(run.transport)).to eq(0)
        end
      end
    end
  end

  ["Connect unary", "Connect GET", "Connect server stream", "gRPC unary"].each do |name|
    it "keeps an unproven head write failure after a reset on #{name}" do
      attempts = 0
      steps = lambda do |stream, _, incoming|
        next stream.send_reset_stream(8) if (attempts += 1) == 2

        answer(incoming)
      end
      with_reset_peer(steps, wait_data: false) do |origin, peer|
        call = early_calls(origin).fetch(name)
        refused_alone(origin, call, observe: :receive_reset_stream) do |run|
          wait_until(run.task, "reset handled during the head") { run.frames.any? }
          run.gate.release.enqueue(Errno::EPIPE.new)
          result = settled(run)
          expected = name == "Connect GET" ? [Errno::EPIPE] : [Protocol::HTTP::RefusedError, Errno::EPIPE]
          expect(result.code).to eq("unavailable")
          expect(causes(result).map(&:first)).to eq(expected)
          expect(call.call(run.transport)).to eq(["reply"])
          expect(peer.headers_frames.size).to eq(3)
          expect(client_resets(peer, peer.headers_frames[1][1])).to be_empty
          expect(lease_usage(run.transport)).to eq(0)
        end
      end
    end
  end

  it "does not excuse a failed head write when a graceful GOAWAY accepts the reset stream" do
    steps = lambda do |stream, _, incoming|
      next answer(incoming) if stream.id == 1

      in_one_write(stream) do
        stream.send_reset_stream(8)
        goaway_below(stream, last: stream.id)
      end
    end
    with_reset_peer(steps, wait_data: false) do |origin, peer|
      refused_alone(origin, early_calls(origin).fetch("Connect unary")) do |run|
        goaway_handled(run)
        run.gate.release.enqueue(Errno::EPIPE.new)
        result = settled(run)
        expect(result.code).to eq("unavailable")
        expect(causes(result).map(&:first)).to eq([Protocol::HTTP::RefusedError, Errno::EPIPE])
        expect_lone_retired(peer, run, headers: 2)
      end
    end
  end

  # The peer accepts the held stream. Its GOAWAY and the response together
  # drain the connection while the request writer still owns the guard.
  %i[get reset data].each do |ending|
    it "lets a graceful drain finish the accepted #{ending} write" do
      attempts = 0
      steps = lambda do |stream, _, incoming|
        next answer(incoming) unless (attempts += 1) == 2

        incoming.body.join if ending == :data
        in_one_write(stream) do
          if ending == :reset
            stream.send_reset_stream(8)
          else
            head(incoming)
            stream.send_data(reply, Protocol::HTTP2::END_STREAM)
          end
          goaway_below(stream, last: stream.id)
        end
      end
      with_reset_peer(steps, wait_data: false) do |origin, peer|
        call = early_calls(origin).fetch(ending == :get ? "Connect GET" : "Connect unary")
        refused_alone(origin, call, final_data: ending == :data) do |run|
          goaway_handled(run)
          run.gate.release.enqueue(true)
          result = settled(run)
          ending == :reset ? expect_reset_outcome(result, 8) : expect(result).to(eq(["reply"]))
          expect(run.gate).to be_written
          expect(peer.wire[:ended]).to include(peer.headers_frames[1][1]) if ending == :data
          expect_lone_retired(peer, run, headers: 2)
        end
      end
    end
  end

  # A GOAWAY removes the streams it refuses before it closes them, and its
  # reader can yield in between, as when closing an earlier refused stream
  # stops that stream's output task. A head write that returns in that gap
  # leaves the refusal to the close.
  it "resends a Connect GET whose request head write returned while a GOAWAY refused it" do
    attempts = 0
    # The peer sends its GOAWAY once the example has hooked the reader.
    hooked = Thread::Queue.new
    steps = lambda do |stream, _, incoming|
      next answer_sibling(incoming) if incoming.path == "/half/sibling"
      next goaway_below(stream) if (attempts += 1) == 1 && hooked.pop

      answer(incoming)
    end
    with_reset_peer(steps, wait_data: false) do |origin, peer|
      on_reactor(origin) do |transport, task|
        close_sibling = Async::Queue.new
        sibling = task.async(finished: false) do
          transport.open_stream(stream_request(origin, path: "/half/sibling")) do |exchange|
            exchange.write("sibling")
            close_sibling.dequeue
            exchange.close_send
            read_all(exchange)
          end
        end
        wait_until(task, "sibling HEADERS") { peer.headers_frames.any? }
        connection = transport.instance_variable_get(:@resources).first.connection
        gate = wrap_client(transport, frame_type: Protocol::HTTP2::HeadersFrame::TYPE, whole: true)
        gate.armed = true
        call = early_calls(origin).fetch("Connect GET")
        returned = Async::Promise.new
        connection.define_singleton_method(:write_request) do |*arguments|
          super(*arguments).tap { returned.resolve(true) }
        end
        result = task.async(finished: false) { call.call(transport) }
        gate.started.dequeue
        stream = connection.streams.values.max_by(&:id)
        written = ->(reader) { wait_until(reader, "head write returned") { returned.resolved? } }
        connection.define_singleton_method(:close_if_drained!) do
          super()
          next if streams.key?(stream.id) || returned.resolved?

          gate.release.enqueue(true)
          written.call(Async::Task.current)
        end
        hooked << true
        expect(result.wait).to eq(["reply"])
        close_sibling.enqueue(true)
        expect(sibling.wait).to eq(complete_stream)
        expect(client_resets(peer, stream.id)).to be_empty
        expect([peer.headers_frames.size, peer.accepted]).to eq([3, 2])
      ensure
        hooked << true
        gate&.release&.enqueue(true)
        close_sibling&.enqueue(true)
      end
    end
  end

  # The same refusals on a connection with no other stream, which the GOAWAY
  # drains, by an error GOAWAY too: the reader waits for the head write to
  # return before it retires the connection.
  internal_error = Protocol::HTTP2::Error::INTERNAL_ERROR
  { ["Connect unary", true, 0] => true, ["Connect unary", true, internal_error] => true,
    ["Connect GET", true, 0] => true, ["Connect GET", false, 0] => false,
    ["Connect server stream", true, 0] => false }.each do |(name, retry_refused, code), resent|
    goaway = code.zero? ? "a GOAWAY" : "an INTERNAL_ERROR GOAWAY"
    it "treats a lone #{name} call that #{goaway} refused during its request head as refused " \
       "(retry_refused: #{retry_refused})" do
      with_reset_peer(refusing_second(code), wait_data: false) do |origin, peer|
        call = early_calls(origin).fetch(name)
        policy = ConnectRPC::Async::ConnectionPolicy.new(retry_refused: retry_refused)
        refused_alone(origin, call, connection_policy: policy) do |run|
          goaway_handled(run)
          run.gate.release.enqueue(true)
          outcome = settled(run)
          if resent
            expect(outcome).to eq(["reply"])
          else
            expect(outcome(outcome)).to eq(["unavailable", "HTTP/2 transport failed"])
            expect(causes(outcome)).to eq([[Protocol::HTTP::RefusedError, "GOAWAY: request not processed."]])
          end
          expect_lone_retired(peer, run, headers: resent ? 3 : 2)
          expect(call.call(run.transport)).to eq(["reply"])
          expect(peer.accepted).to eq(2)
        end
      end
    end
  end

  # The same on a connection the GOAWAY drains: the reader still waits for
  # the head write, and the call reads the reset.
  ConnectResetPeer::HELD_RESETS.each do |(name, code, retry_refused), resent|
    it "decides a lone #{name} call by the reset code #{code} the peer sent before a GOAWAY refused its request " \
       "head (retry_refused: #{retry_refused})" do
      attempts = 0
      steps = lambda do |stream, _, incoming|
        next reset_then_goaway(stream, code) if (attempts += 1) == 2

        answer(incoming)
      end
      with_reset_peer(steps, wait_data: false) do |origin, peer|
        call = early_calls(origin).fetch(name)
        policy = ConnectRPC::Async::ConnectionPolicy.new(retry_refused: retry_refused)
        refused_alone(origin, call, connection_policy: policy) do |run|
          goaway_handled(run)
          run.gate.release.enqueue(true)
          outcome = settled(run)
          resent ? expect(outcome).to(eq(["reply"])) : expect_reset_outcome(outcome, code, name)
          expect_lone_retired(peer, run, headers: resent ? 3 : 2)
          expect(call.call(run.transport)).to eq(["reply"])
          expect(peer.accepted).to eq(2)
        end
      end
    end
  end

  # A failed head write after the GOAWAY's proof is abandoned as below, and
  # the earlier reset still decides the call.
  it "fails a lone call by the reset sent before a GOAWAY refused its request head whose held write fails" do
    attempts = 0
    steps = lambda do |stream, _, incoming|
      next reset_then_goaway(stream, Protocol::HTTP2::Error::CANCEL) if (attempts += 1) == 2

      answer(incoming)
    end
    with_reset_peer(steps, wait_data: false) do |origin, peer|
      call = early_calls(origin).fetch("Connect unary")
      refused_alone(origin, call) do |run|
        goaway_handled(run)
        run.gate.release.enqueue(Errno::EPIPE.new)
        expect_reset_outcome(settled(run), Protocol::HTTP2::Error::CANCEL)
        expect_lone_retired(peer, run, headers: 2)
        expect(peer.accepted).to eq(1)
      end
    end
  end

  it "keeps the earlier reset when an error GOAWAY drains the connection during a failed head write" do
    steps = lambda do |stream, _, incoming|
      next answer(incoming) if stream.id == 1

      in_one_write(stream) do
        stream.send_reset_stream(8)
        goaway_below(stream, Protocol::HTTP2::Error::INTERNAL_ERROR)
      end
    end
    with_reset_peer(steps, wait_data: false) do |origin, peer|
      refused_alone(origin, early_calls(origin).fetch("Connect unary")) do |run|
        goaway_handled(run)
        run.gate.release.enqueue(Errno::EPIPE.new)
        expect_reset_outcome(settled(run), 8)
        expect_lone_retired(peer, run, headers: 2)
      end
    end
  end

  # The GOAWAY already proved the peer never processes the stream, so the
  # unsent rest of the head is abandoned with the drained connection.
  it "resends a lone Connect unary call whose held request head write fails after a GOAWAY refused it" do
    with_reset_peer(refusing_second, wait_data: false) do |origin, peer|
      call = early_calls(origin).fetch("Connect unary")
      refused_alone(origin, call) do |run|
        goaway_handled(run)
        run.gate.release.enqueue(Errno::EPIPE.new)
        expect(settled(run)).to eq(["reply"])
        expect_lone_retired(peer, run, headers: 3)
        expect(peer.accepted).to eq(2)
      end
    end
  end

  # Without the GOAWAY's proof a failed head write fails the call: before
  # any GOAWAY, or after one whose last stream ID includes the stream.
  { "before any GOAWAY" => nil, "after a GOAWAY that accepted the stream" => true }.each do |moment, goaway|
    it "never resends a lone call whose held request head write fails #{moment}" do
      attempts = 0
      steps = lambda do |stream, _, incoming|
        next goaway_below(stream, last: stream.id) if (attempts += 1) == 2 && goaway
        next if attempts == 2

        answer(incoming)
      end
      with_reset_peer(steps, wait_data: false) do |origin, peer|
        call = early_calls(origin).fetch("Connect unary")
        refused_alone(origin, call) do |run|
          goaway ? goaway_handled(run) : wait_until(run.task, "peer read the head") { peer.headers_frames.size == 2 }
          run.gate.release.enqueue(Errno::EPIPE.new)
          outcome = settled(run)
          # The pinned async-http reports the failed write as a refusal.
          expect(outcome(outcome)).to eq(["unavailable", "HTTP/2 transport failed"])
          expect(causes(outcome).map(&:first)).to eq([Protocol::HTTP::RefusedError, Errno::EPIPE])
          expect(peer.headers_frames.size).to eq(2)
          expect(call.call(run.transport)).to eq(["reply"])
          expect(peer.headers_frames.size).to eq(3)
          expect(client_resets(peer, peer.headers_frames[1][1])).to be_empty
          expect(peer.accepted).to eq(goaway ? 2 : 1)
          expect(lease_usage(run.transport)).to eq(0)
        end
      end
    end
  end

  # A frame that stays stuck still fails its connection, bounded by the
  # cleanup allowance. Our own raw-first shutdown can instead wake the held
  # write with EPIPE, which proves nothing.
  { "stays stuck" => false, "fails on the client's own raw shutdown" => true }.each do |ending, raw|
    it "fails without resending a lone refused call whose held request head #{ending}" do
      stub_const("ConnectRPC::Async::Internal::CLEANUP_SECONDS", 0.2)
      with_reset_peer(refusing_second, wait_data: false) do |origin, peer|
        call = early_calls(origin).fetch("Connect unary")
        refused_alone(origin, call) do |run|
          if raw
            gate = run.gate
            run.resource.define_singleton_method(:fail_raw) do
              super()
              gate.release.enqueue(Errno::EPIPE.new)
            end
          end
          goaway_handled(run)
          outcome = settled(run)
          expect(outcome).to be_a(ConnectRPC::Error)
          if raw
            expect(outcome(outcome)).to eq(["unavailable", "HTTP/2 transport failed"])
            expect(causes(outcome).map(&:first)).to eq([Protocol::HTTP::RefusedError, Errno::EPIPE])
          else
            expect(outcome(outcome)).to eq(["unavailable", "HTTP/2 connection closed"])
          end
          expect_lone_retired(peer, run, headers: 2)
          expect(call.call(run.transport)).to eq(["reply"])
          expect(peer.accepted).to eq(2)
        end
      end
    end
  end

  # A second call waits for the frame guard behind the held head. It finds
  # the connection unusable once the guard is free, before any stream ID, and
  # returns to acquisition.
  it "reroutes a call queued behind a lone request head that a GOAWAY refused" do
    attempts = 0
    queued = Thread::Queue.new
    steps = lambda do |stream, _, incoming|
      next goaway_below(stream) if (attempts += 1) == 2 && queued.pop

      answer(incoming)
    end
    with_reset_peer(steps, wait_data: false) do |origin, peer|
      call = early_calls(origin).fetch("Connect unary")
      refused_alone(origin, call) do |run|
        second = run.task.async(finished: false) { call.call(run.transport) }
        wait_until(run.task, "second call waits for the frame guard") do
          guard_waiters(run.resource.connection).positive?
        end
        queued << true
        goaway_handled(run)
        run.gate.release.enqueue(true)
        expect(settled(run)).to eq(["reply"])
        wait_until(run.task, "second call settled") { second.finished? }
        expect(second.wait).to eq(["reply"])
        expect_lone_retired(peer, run, headers: 4)
        expect(peer.accepted).to eq(2)
      ensure
        queued << true
      end
    end
  end

  # The reader waits for the held head; a close or the caller's cancellation
  # in that wait ends the call without a resend, and the connection retires.
  %i[close cancellation].each do |ending|
    it "ends a lone refused call held in its request head on #{ending} without resending" do
      source = ConnectRPC::CancellationSource.new
      with_reset_peer(refusing_second, wait_data: false) do |origin, peer|
        call = lambda do |transport|
          outgoing = unary_request(origin)
          outgoing.cancellation = source.token
          transport.call(outgoing)
        end
        refused_alone(origin, call) do |run|
          goaway_handled(run)
          if ending == :close
            closer = run.task.async { run.transport.close(grace: 0) }
            expect(outcome(settled(run)).first).to eq("unavailable")
            closer.wait
          else
            source.cancel
            expect(outcome(settled(run)).first).to eq("canceled")
          end
          expect_lone_retired(peer, run, headers: 2)
          expect(peer.accepted).to eq(1)
        end
      end
    end
  end

  # An error GOAWAY that leaves an accepted stream fails it at once, without
  # waiting for the refused stream's held head.
  it "fails an accepted sibling at once when an error GOAWAY refuses a held request head" do
    # A wait for the held head would outlast the sibling's wait below.
    stub_const("ConnectRPC::Async::Internal::CLEANUP_SECONDS", 30)
    steps = lambda do |stream, _, incoming|
      next if incoming.path == "/half/sibling"

      goaway_below(stream, Protocol::HTTP2::Error::INTERNAL_ERROR)
    end
    with_reset_peer(steps, wait_data: false) do |origin, peer|
      on_reactor(origin, dynamic_receive_windows: false) do |transport, task|
        sibling = task.async(finished: false) do
          transport.open_stream(stream_request(origin, path: "/half/sibling")) do |exchange|
            exchange.write("sibling")
            read_all(exchange)
          end
        rescue ConnectRPC::Error => e
          e
        end
        wait_until(task, "sibling HEADERS") { peer.headers_frames.any? }
        resource = transport.instance_variable_get(:@resources).first
        goaways = []
        resource.connection.define_singleton_method(:receive_goaway) do |frame|
          super(frame)
        ensure
          goaways << frame
        end
        gate = wrap_client(transport, frame_type: Protocol::HTTP2::HeadersFrame::TYPE, whole: true)
        gate.armed = true
        result = task.async(finished: false) do
          early_calls(origin).fetch("Connect unary").call(transport)
        rescue ConnectRPC::Error => e
          e
        end
        gate.started.dequeue
        wait_until(task, "GOAWAY handled during the head") { goaways.any? }
        wait_until(task, "sibling failed while the head is held") { sibling.finished? }
        expect(outcome(sibling.wait).first).to eq("unavailable")
        gate.release.enqueue(true)
        expect(outcome(result.wait)).to eq(["unavailable", "HTTP/2 connection closed"])
        expect(peer.headers_frames.size).to eq(2)
        expect(lease_usage(transport)).to eq(0)
      ensure
        gate&.release&.enqueue(true)
      end
    end
  end

  # A one-off call's connection usually carries no other stream.
  { "resends a refused POST on a second connection" => :refused,
    "lets a graceful drain finish the accepted GET with DATA" => :data,
    "lets a graceful drain finish the accepted GET with HEADERS only" => :empty }.each do |behavior, ending|
    it "PerCallTransport #{behavior} during the request head" do
      dials = ending == :refused ? 2 : 1
      attempts = 0
      steps = lambda do |stream, _, incoming|
        if (attempts += 1) == 1
          next goaway_below(stream, last: 0) if ending == :refused

          next in_one_write(stream) do
            ending == :empty ? head(incoming, flags: Protocol::HTTP2::END_STREAM) : answer(incoming)
            goaway_below(stream, last: stream.id)
          end
        end

        answer(incoming)
      end
      with_reset_peer(steps, wait_data: false) do |origin, peer|
        gates = []
        goaways = []
        allow_any_instance_of(ConnectRPC::Async::Transport).to receive(:setup_connection)
          .and_wrap_original do |original, resource|
          connection = original.call(resource)
          if gates.empty?
            # Then the peer sends nothing more until its GOAWAY; see #refused_alone.
            wait_until(Async::Task.current, "SETTINGS acknowledged") do
              connection.local_settings.instance_variable_get(:@queue).empty?
            end
            connection.define_singleton_method(:receive_goaway) do |frame|
              super(frame)
            ensure
              goaways << frame
            end
            gate = FrameGate.new(resource.socket, frame_type: Protocol::HTTP2::HeadersFrame::TYPE, whole: true)
            connection.stream.instance_variable_set(:@io, gate)
            gate.armed = true
            gates << gate
          end
          connection
        end
        with_boundaries do |boundaries|
          reactor do |task|
            result = task.async(finished: false) do
              per_call.call(unary_request(origin, method: ending == :refused ? "POST" : "GET"))
            rescue ConnectRPC::Error => e
              e
            end
            wait_until(task, "request head held") { gates.any? }
            gates.first.started.dequeue
            wait_until(task, "GOAWAY handled during the head") { goaways.any? }
            gates.first.release.enqueue(true)
            response = result.wait
            expect(response).not_to be_a(ConnectRPC::Error)
            expect([response.status, response.body]).to eq([200, ending == :empty ? "" : reply])
          ensure
            gates.each { |gate| gate.release.enqueue(true) }
          end
          expect([peer.accepted, peer.headers_frames.size]).to eq([dials, dials])
          expect_released(boundaries.take.first, dials: dials)
        end
      end
    end
  end

  it "reports the second code when a refused unary call's retry is reset" do
    attempts = [Protocol::HTTP2::Error::REFUSED_STREAM, Protocol::HTTP2::Error::CANCEL]
    with_reset_peer(->(stream, *) { stream.send_reset_stream(attempts.shift) }) do |origin, peer|
      error = on_reactor(origin) { |transport, _| resets(origin, transport, :unary, [0]).fetch(0) }
      expect([*outcome(error), wire_code(error)]).to eq(["canceled", ConnectResetPeer::RESET, 8])
      expect(peer.headers_frames.size).to eq(2)
    end
  end

  { 403 => "permission_denied", 503 => "unavailable" }.each do |status, code|
    %i[unary server].each do |kind|
      it "reports a #{kind} call's HTTP #{status} head over any reset after it" do
        with_reset_peer(reset_after_head(status: status)) do |origin, peer|
          errors = on_reactor(origin) { |transport, _| resets(origin, transport, kind, [0, 2, 5, 7, 8]) }
          expect(outcomes(errors).values.uniq).to eq([[code, "HTTP #{status}"]])
          # A refusal after the head is not retried.
          expect(peer.headers_frames.size).to eq(5)
        end
      end

      it "reports a #{kind} call's HTTP #{status} head over a reset while the upload is open" do
        with_reset_peer(reset_after_head(status: status), settings: { HalfOpenPeer::WINDOW => 16_384 }) do |origin, _|
          on_reactor(origin) do |transport, _|
            client = core_client(origin, transport)
            observed = [0, 2, 8].map { |reset| outcome(error_of { invoke(client, kind, reset, value: "x" * 65_536) }) }
            expect(observed).to eq([[code, "HTTP #{status}"]] * 3)
          end
        end
      end
    end
  end

  it "keeps the reset as the cause of the status error an exchange raises" do
    with_reset_peer(reset_after_head(status: 403)) do |origin, _|
      on_reactor(origin) do |transport, _|
        observed = [0, 2, 8].map do |code|
          transport.open_stream(stream_request(origin, code: code)) do |exchange|
            exchange.write("first")
            expect(exchange.response_head.status).to eq(403)
            error = error_of { read_all(exchange) }
            [*outcome(error), wire_code(error)]
          end
        end
        expect(observed).to eq([0, 2, 8].map { |code| ["permission_denied", "HTTP 403", code] })
      end
    end
  end

  it "reports an expired deadline over a reset" do
    now = 0
    steps = lambda do |stream, code, _|
      now = 100
      stream.send_reset_stream(code)
    end
    with_reset_peer(steps) do |origin, _|
      on_reactor(origin) do |transport, _|
        now = 0
        deadline = ConnectRPC::Deadline.new(50, clock: -> { now })
        unary = error_of { transport.call(unary_request(origin, code: 8, body: "x", deadline: deadline)) }
        now = 0
        stream = error_of do
          transport.open_stream(stream_request(origin, code: 8, deadline: deadline)) do |exchange|
            exchange.write("first")
            exchange.response_head
          end
        end
        expect([unary, stream].map(&:code)).to eq(%w[deadline_exceeded deadline_exceeded])
      end
    end
  end

  it "reports a response over the limit before the reset that cut it" do
    steps = lambda do |stream, code, incoming|
      in_one_write(stream) do
        head(incoming)
        stream.send_data("x" * 100)
        stream.send_reset_stream(code)
      end
    end
    with_reset_peer(steps) do |origin, _|
      error = on_reactor(origin) do |transport, _|
        error_of { transport.call(unary_request(origin, body: "x", limit: 10)) }
      end
      expect(outcome(error)).to eq(["resource_exhausted", "Response exceeds byte limit"])
    end
  end

  # A gRPC status that ended the response never outranked a later reset.
  it "keeps gRPC's own codes, also for a reset after the response ended" do
    ended = lambda do |stream, code, _|
      half_open_response(stream, protocol: :grpc, message: reply, code: 0, reset_after: code)
    end
    { reset_at_once => { 3 => "resource_exhausted", 5 => "internal", 8 => "canceled" },
      ended => { 2 => "internal", 8 => "canceled" } }.each do |steps, codes|
      with_reset_peer(steps) do |origin, _|
        on_reactor(origin) do |transport, task|
          observed = codes.to_h do |code, _|
            error = transport.open_grpc_stream(stream_request(origin, code: code, protocol: :grpc)) do |exchange|
              exchange.write(half_open_envelope(0, "first"))
              stream = half_open_operation(transport).fetch(:response).stream
              wait_until(task, "peer reset read") { stream.closed? }
              error_of { read_all(exchange) }
            end
            [code, outcome(error)]
          end
          expect(observed).to eq(codes.transform_values { |code| [code, ConnectResetPeer::RESET] })
        end
      end
    end
  end

  # The request's end is committed while its DATA waits for the frame guard,
  # so the response's end does not latch and the reset fails the pending read.
  it "keeps the raw reset as a gRPC call's first failure after its response ended" do
    recorder = LifecycleRecorder.new
    go = Thread::Queue.new
    steps = lambda do |stream, code, incoming|
      next answer_sibling(incoming) if incoming.path == "/half/sibling"

      head(incoming)
      stream.send_data(half_open_envelope(0, reply))
      go.pop
      stream.send_headers([%w[grpc-status 0]], Protocol::HTTP2::END_STREAM)
      stream.send_reset_stream(code)
    end
    with_reset_peer(steps) do |origin, _|
      error = on_reactor(origin) do |transport, task|
        client = core_client(origin, transport, protocol: :grpc, instrumentation: recorder.instrumentation)
        error_of do
          client.bidi_stream(half_open_method(ConnectRPC::BidiStreamMethod), metadata: { "x-reset" => "8" },
                                                                             timeout: 10) do |duplex|
            duplex.send_message(message("first"))
            expect(duplex.receive.name).to eq("reply")
            stream = half_open_operation(transport).fetch(:response).stream
            holding_guard(transport, task, origin) do
              duplex.send_message(message("second"))
              wait_until(task, "DATA waits for the guard") { guard_waiters(stream.connection) == 1 }
              duplex.close_send
              go << true
              wait_until(task, "peer reset read") { stream.closed? }
              duplex.receive
            end
          end
        end
      end
      expect(outcome(error)).to eq(["canceled", ConnectResetPeer::RESET])
      recorder.await(:client)
      recorded = recorder.completion(:client).outcome
      expect([recorded.code, recorded.error.class]).to eq(["canceled", Protocol::HTTP2::StreamError])
    end
  end

  # The abandoned upload resets the stream, which ends the waiting read's body.
  # Its task fails with the abort's IOError by design, which #reactor rejects.
  it "fails a read that waits when the caller abandons the stream as a closed scope" do
    steps = lambda do |stream, _, incoming|
      head(incoming)
      stream.send_data(half_open_envelope(0, reply))
    end
    with_reset_peer(steps) do |origin, _|
      error = nil
      Async(finished: false) do |task|
        transport = ConnectRPC::Async::Transport.new(origin: origin)
        method = half_open_method(ConnectRPC::BidiStreamMethod)
        core_client(origin, transport).bidi_stream(method, timeout: 10) do |duplex|
          duplex.send_message(message("first"))
          expect(duplex.receive.name).to eq("reply")
          reading = task.async(finished: false) do
            duplex.receive
          rescue StandardError => e
            e
          end
          wait_until(task, "read waits") { half_open_operation(transport).fetch(:tasks).any? }
          duplex.abandon
          error = reading.wait
        end
      ensure
        transport&.close(grace: 0)
      end.wait
      expect(error).to be_a(ConnectRPC::StreamStateError)
    end
  end

  it "reports the mapped error as the outcome and the raw failure as its first error" do
    recorder = LifecycleRecorder.new
    with_reset_peer(reset_after_head) do |origin, _|
      raised = on_reactor(origin) do |transport, _|
        client = core_client(origin, transport, instrumentation: recorder.instrumentation)
        %i[unary server].map { |kind| error_of { invoke(client, kind, 8) } }
      end
      recorder.await(:client, 2)
      raised.each_with_index do |error, index|
        completion = recorder.completion(:client, index)
        expect([completion.outcome.code, completion.outcome.normalized_error]).to eq(["canceled", error])
        expect(completion.outcome.error).to be_a(Protocol::HTTP2::StreamError)
      end
    end
  end

  it "forgives the request write that a reset after the response's end failed" do
    recorder = LifecycleRecorder.new
    steps = lambda do |stream, code, incoming|
      in_one_write(stream) do
        head(incoming)
        stream.send_data(complete_stream, Protocol::HTTP2::END_STREAM)
        stream.send_reset_stream(code)
      end
    end
    with_reset_peer(steps, settings: { HalfOpenPeer::WINDOW => 16_384 }) do |origin, _|
      received = on_reactor(origin) do |transport, _|
        client = core_client(origin, transport, instrumentation: recorder.instrumentation)
        invoke(client, :server, 8, value: "x" * 200_000)
      end
      expect(received).to eq(["reply"])
      recorder.await(:client)
      completion = recorder.completion(:client)
      expect([completion.outcome.code, completion.outcome.error]).to eq(["OK", nil])
    end
  end
end

# Client-streaming and bidi calls are never resent, so a refused one fails
# unavailable with the refusal as its cause, whichever side meets it first:
# the producer writing its next message or the call's reader.
RSpec.describe "Streaming calls the peer refused" do
  include PerCallHelpers
  include ConnectResetPeer

  # Calls that send one message, close the request and read the replies. A
  # send that fails appends its error to `failed_sends`.
  def streaming_calls(origin, failed_sends = [], protocol: :connect)
    client = ->(transport) { core_client(origin, transport, protocol: protocol) }
    send = lambda do |io|
      io.send_message(message("x"))
    rescue ConnectRPC::Error => e
      failed_sends << e
      raise
    end
    client_stream = lambda do |transport|
      method = half_open_method(ConnectRPC::ClientStreamMethod)
      [client.call(transport).client_stream(method, timeout: 10) { send.call(it) }.message.name]
    end
    bidi = lambda do |transport|
      received = []
      client.call(transport).bidi_stream(half_open_method(ConnectRPC::BidiStreamMethod), timeout: 10) do |duplex|
        send.call(duplex)
        duplex.close_send
        duplex.each { received << it.name }
      end
      received
    end
    { client: client_stream, bidi: bidi }
  end

  def expect_refused(error, refusal)
    expect(outcome(error)).to eq(["unavailable", "HTTP/2 transport failed"])
    expect(causes(error)).to eq(ConnectResetPeer::REFUSALS.fetch(refusal))
  end

  # Runs a `kind` call whose stream the peer ends with `frame` once its first
  # message arrived, so after its request head: a reset with `code`, or a
  # GOAWAY below the stream. Once the client's reader has closed the stream,
  # the call meets the end on `side`: a second message (:write) or the
  # response (:read). Yields the call's error, the second message's error,
  # nil for :read, the peer and the Transport.
  def ended_after_head(kind, frame, side, protocol: :connect, code: Protocol::HTTP2::Error::REFUSED_STREAM)
    steps = lambda do |stream, _, _|
      next stream.send_reset_stream(code) if frame == :reset

      goaway_below(stream, last: 0)
    end
    with_reset_peer(steps) do |origin, peer|
      on_reactor(origin) do |transport, task|
        client = core_client(origin, transport, protocol: protocol)
        method = half_open_method(ConnectResetPeer::METHODS.fetch(kind))
        written = nil
        meet = lambda do |io|
          io.send_message(message("x"))
          stream = half_open_operation(transport).fetch(:response).stream
          wait_until(task, "refusal closed the stream") { stream.closed? }
          next unless side == :write

          # The write itself must fail, not only the call's later read.
          written = error_of { io.send_message(message("y")) }
          raise written
        end
        error = error_of do
          if kind == :client
            client.client_stream(method, timeout: 10) { meet.call(it) }
          else
            client.bidi_stream(method, timeout: 10) do |duplex|
              meet.call(duplex)
              duplex.each { nil }
            end
          end
        end
        yield error, written, peer, transport
      end
    end
  end

  %i[client bidi].each do |kind|
    it "reports a GOAWAY refusal during the request head as the cause of a #{kind} stream" do
      attempts = 0
      steps = lambda do |stream, _, incoming|
        next answer_sibling(incoming) if incoming.path == "/half/sibling"
        next goaway_below(stream) if (attempts += 1) == 1

        answer(incoming)
      end
      with_reset_peer(steps, wait_data: false) do |origin, peer|
        failed_sends = []
        call = streaming_calls(origin, failed_sends).fetch(kind)
        answered_during_head(origin, peer, :receive_goaway, call) do |outcome, transport, id|
          expect_refused(outcome, :goaway)
          # The first send meets the refusal.
          expect(failed_sends.size).to eq(1)
          expect_refused(failed_sends.first, :goaway)
          expect(client_resets(peer, id)).to be_empty
          # Never resent.
          expect(peer.headers_frames.size).to eq(2)
          expect(call.call(transport)).to eq(["reply"])
        end
      end
    end
  end

  [%i[connect client], %i[connect bidi], %i[grpc bidi]].each do |protocol, kind|
    it "reports a GOAWAY refusal during the request head as the cause of a lone #{protocol} #{kind} stream" do
      with_reset_peer(refusing_second, wait_data: false) do |origin, peer|
        failed_sends = []
        call = streaming_calls(origin, failed_sends, protocol: protocol).fetch(kind)
        refused_alone(origin, call) do |run|
          goaway_handled(run)
          run.gate.release.enqueue(true)
          expect_refused(settled(run), :goaway)
          expect(failed_sends.size).to eq(1)
          expect_refused(failed_sends.first, :goaway)
          expect_lone_retired(peer, run, headers: 2)
          expect(call.call(run.transport)).to eq(["reply"])
          expect(peer.accepted).to eq(2)
        end
      end
    end
  end

  # The producer's write must report the refusal, not the cancellation of the
  # stream's output task, which also closes the producer's side.
  %i[client bidi].product(%i[reset goaway], %i[write read]).each do |kind, refusal, side|
    frame = refusal == :reset ? "REFUSED_STREAM reset" : "GOAWAY"
    it "reports a #{frame} refusal after the request head as the cause of a #{kind} stream's next #{side}" do
      ended_after_head(kind, refusal, side) do |error, written, peer, transport|
        expect_refused(error, refusal)
        expect_refused(written, refusal) if side == :write
        expect(peer.headers_frames.size).to eq(1)
        expect(lease_usage(transport)).to eq(0)
      end
    end
  end

  # Any error that closes the stream before the response ended reaches the
  # producer's next write the same way.
  it "reports a CANCEL reset after the request head as the cause of a bidi stream's next write" do
    ended_after_head(:bidi, :reset, :write, code: Protocol::HTTP2::Error::CANCEL) do |_, written, _, _|
      expect(outcome(written)).to eq(["canceled", ConnectResetPeer::RESET])
      expect(causes(written).map(&:first)).to eq([Protocol::HTTP2::StreamError])
      expect(wire_code(written)).to eq(Protocol::HTTP2::Error::CANCEL)
    end
  end

  # gRPC keeps its own status for a REFUSED_STREAM reset.
  it "reports a GOAWAY refusal after the request head as the cause of a gRPC bidi stream's next write" do
    ended_after_head(:bidi, :goaway, :write, protocol: :grpc) do |error, written, peer, _|
      expect_refused(error, :goaway)
      expect_refused(written, :goaway)
      expect(peer.headers_frames.size).to eq(1)
    end
  end
end
