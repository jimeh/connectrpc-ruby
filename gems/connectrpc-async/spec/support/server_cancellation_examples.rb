# frozen_string_literal: true

require "protocol/http/body/writable"

# Server Context cancellation over a native HTTP/2 host. Any peer reset, a
# lost connection and a hard stop cancel a running call's Context before its
# handler unwinds; a graceful drain, a client half-close and normal completion
# never do. The including group defines `cancellation_host(**options)`,
# returning a started host with `port` and `close(grace:)`, and
# `cancellation_session(host)`.
RSpec.shared_examples "HTTP/2 server cancellation" do
  def cancellation_watch
    @cancellation_watch ||= ConnectRPC::ServerStreamMethod.new(service: "test.Cancellation", name: "Watch",
                                                               request_type: AsyncHelpers::MESSAGE,
                                                               response_type: AsyncHelpers::MESSAGE)
  end

  def cancellation_collect
    @cancellation_collect ||= ConnectRPC::ClientStreamMethod.new(service: "test.Cancellation", name: "Collect",
                                                                 request_type: AsyncHelpers::MESSAGE,
                                                                 response_type: AsyncHelpers::MESSAGE)
  end

  def cancellation_stall
    @cancellation_stall ||= ConnectRPC::ClientStreamMethod.new(service: "test.Cancellation", name: "Stall",
                                                               request_type: AsyncHelpers::MESSAGE,
                                                               response_type: AsyncHelpers::MESSAGE)
  end

  def cancellation_probe
    { events: [], contexts: {}, outcomes: [], entered: Async::Queue.new, listeners: {},
      release: Hash.new { |hash, key| hash[key] = Async::Queue.new } }
  end

  # Unary calls named hold* and every Watch record their Context and a
  # listener run, then wait; Watch writes until a write blocks. Each records
  # whether its Context was cancelled when it unwound. Collect reads its
  # request to the end, waits for its release, then checks its Context. Stall
  # holds like a unary call before it reads anything.
  def cancellation_server(probe)
    held = lambda do |name, context|
      probe[:contexts][name] = context
      context.on_cancel do
        probe[:events] << [:listener, name]
        probe[:listeners][name]&.call
      end
      probe[:entered].enqueue(name)
    end
    echo = lambda do |message, context|
      next message unless message.name.start_with?("hold")

      begin
        held.call(message.name, context)
        probe[:release][message.name].dequeue
        message
      ensure
        probe[:events] << [:unwound, message.name, context.cancelled?]
      end
    end
    watch = lambda do |message, output, context|
      held.call(message.name, context)
      loop do
        probe[:events] << [:writing, message.name]
        output.send_message(message)
      end
    ensure
      probe[:events] << [:unwound, message.name, context.cancelled?]
    end
    collect = lambda do |reader, context|
      names = []
      while (message = reader.receive)
        names << message.name
      end
      probe[:contexts]["collect"] = context
      probe[:entered].enqueue("collect")
      probe[:release]["collect"].dequeue
      probe[:events] << [:checked, "collect", context.cancelled?]
      context.check!
      AsyncHelpers::MESSAGE.new(name: names.join(","))
    end
    stall = lambda do |reader, context|
      held.call("stall", context)
      probe[:release]["stall"].dequeue
      reader.receive
    ensure
      probe[:events] << [:unwound, "stall", context.cancelled?]
    end
    handlers = AsyncHelpers::ECHO.handlers(echo: echo, fail: ->(message, _context) { message })
    rpcs = [cancellation_watch, cancellation_collect, cancellation_stall]
    services = [AsyncHelpers::ECHO::SERVICE, ConnectRPC::Service.new(name: "test.Cancellation", rpcs: rpcs)]
    ConnectRPC::Server.new(
      services: services, binding: ConnectRPC::Bindings::GoogleProtobuf.new, protocol: %i[connect grpc],
      handlers: handlers.merge(cancellation_watch.path => watch, cancellation_collect.path => collect,
                               cancellation_stall.path => stall),
      instrumentation: cancellation_outcomes(probe[:outcomes])
    )
  end

  def cancellation_outcomes(outcomes)
    observer = Object.new
    observer.define_singleton_method(:processing_finished) { |outcome| outcomes << outcome }
    subscriber = Object.new
    subscriber.define_singleton_method(:start) { |_call| observer }
    ConnectRPC::Instrumentation.new(subscribers: [subscriber])
  end

  # The call's listener and unwind, in order.
  def call_trace(probe, name)
    probe[:events].select { |event| event[1] == name && event[0] != :writing }
  end

  def cancelled_first(name) = [[:listener, name], [:unwound, name, true]]

  def served(host) = cancellation_session(host).instance_variable_get(:@resources)

  # The drain's cutoff GOAWAY reached the wire, so the drain has done all it
  # does before its grace decides between completion and abort.
  def cutoff_written?(resource)
    resource.upkeep.instance_variable_get(:@cutoff_written).then { |written| written.resolved? && written.value }
  end

  def envelope(name)
    bytes = AsyncHelpers::MESSAGE.encode(AsyncHelpers::MESSAGE.new(name: name))
    [0, bytes.bytesize].pack("CN") + bytes
  end

  # A raw HTTP/2 client whose stream windows start at `stream_window`; it
  # never returns credit unless its response body is read.
  def raw_client(task, host, stream_window: 65_536)
    raw = IO::Endpoint.tcp("127.0.0.1", host.port).connect
    connection = AsyncHelpers::INTERNAL::ClientConnection.new(IO::Stream(raw))
    connection.send_connection_preface(AsyncHelpers::INTERNAL.settings(128, stream_window: stream_window))
    connection.read_in_background(parent: task)
    [raw, connection]
  end

  def raw_call(connection, host, path, body, content_type: "application/connect+proto")
    headers = { "content-type" => content_type }
    headers["te"] = "trailers" if content_type.start_with?("application/grpc")
    authority = "127.0.0.1:#{host.port}"
    request = Protocol::HTTP::Request["POST", path, headers, body, scheme: "http", authority: authority]
    response = connection.create_response
    connection.write_request(response, request)
    response
  end

  def typed_client(host)
    origin = "http://127.0.0.1:#{host.port}"
    transport = ConnectRPC::Async::Transport.new(origin: origin)
    [transport, client(transport, origin)]
  end

  [Protocol::HTTP2::Error::CANCEL, Protocol::HTTP2::Error::NO_ERROR, Protocol::HTTP2::Error::REFUSED_STREAM,
   Protocol::HTTP2::Error::INTERNAL_ERROR].each do |code|
    it "cancels Context on peer reset #{code} while the handler runs, which then ends canceled" do
      reactor do |task|
        probe = cancellation_probe
        host = cancellation_host(server: cancellation_server(probe))
        transport, typed = typed_client(host)
        call = task.async(finished: false) { typed.echo(AsyncHelpers::MESSAGE.new(name: "hold"), timeout: nil) }
        expect(probe[:entered].dequeue).to eq("hold")
        operation = transport.instance_variable_get(:@calls).keys.first
        operation.fetch(:response).stream.send_reset_stream(code)
        resource = served(host).first
        wait_until(task, "server reset stream closure") { resource.connection.streams.empty? }
        expect(call_trace(probe, "hold")).to eq([[:listener, "hold"]])
        expect(probe[:contexts]["hold"].cancellation_reason).to eq(:canceled)
        expect { call.wait }.to raise_error(ConnectRPC::Error)
        probe[:release]["hold"].enqueue(true)
        wait_until(task, "held processing finished") { probe[:outcomes].size == 1 }
        expect(call_trace(probe, "hold")).to eq(cancelled_first("hold"))
        expect(probe[:outcomes].first.code).to eq("canceled")
        expect(typed.echo(AsyncHelpers::MESSAGE.new(name: "after")).message.name).to eq("after")
      ensure
        transport&.close(grace: 0)
        host&.close(grace: 0)
      end
    end
  end

  it "cancels Context when the host resets a stream whose peer overruns its window" do
    reactor do |task|
      probe = cancellation_probe
      host = cancellation_host(server: cancellation_server(probe))
      raw, connection = raw_client(task, host)
      resets = []
      connection.define_singleton_method(:receive_reset_stream) do |frame|
        resets << frame.unpack
        super(frame)
      end
      body = Protocol::HTTP::Body::Writable.new
      response = raw_call(connection, host, cancellation_stall.path, body)
      expect(probe[:entered].dequeue).to eq("stall")
      stream = served(host).first.connection.streams.values.first
      window = stream.local_window.available
      # DATA written past the client's own flow control, beyond the stream's
      # whole receive window while the handler reads nothing.
      chunk = "x" * 16_384
      ((window / chunk.bytesize) + 1).times do
        frame = Protocol::HTTP2::DataFrame.new(response.stream.id)
        frame.pack(chunk)
        connection.write_frame(frame)
      end
      wait_until(task, "server reset; resets #{resets}") { stream.closed? }
      expect(call_trace(probe, "stall")).to eq([[:listener, "stall"]])
      wait_until(task, "FLOW_CONTROL_ERROR reset") { resets == [Protocol::HTTP2::Error::FLOW_CONTROL_ERROR] }
      probe[:release]["stall"].enqueue(true)
      wait_until(task, "Stall processing finished") { probe[:outcomes].size == 1 }
      expect(call_trace(probe, "stall")).to eq(cancelled_first("stall"))
      expect(probe[:outcomes].first.code).to eq("canceled")
    ensure
      body&.close
      connection&.close
      AsyncHelpers::INTERNAL.raw_close(raw)
      host&.close(grace: 0)
    end
  end

  it "cancels Context before a lost connection unwinds its handler" do
    reactor do |task|
      probe = cancellation_probe
      host = cancellation_host(server: cancellation_server(probe))
      transport, typed = typed_client(host)
      call = task.async(finished: false) { typed.echo(AsyncHelpers::MESSAGE.new(name: "hold-lost"), timeout: nil) }
      expect(probe[:entered].dequeue).to eq("hold-lost")
      # The client's TCP connection ends without a frame, as a crashed peer's.
      resource = served(host).first
      transport.instance_variable_get(:@resources).first.send(:fail_raw)
      wait_until(task, "handler unwound") { call_trace(probe, "hold-lost").any? { |event| event[0] == :unwound } }
      expect(call_trace(probe, "hold-lost")).to eq(cancelled_first("hold-lost"))
      expect { call.wait }.to raise_error(ConnectRPC::Error)
      wait_until(task, "lost connection retired") { resource.send(:retirement_completed?) }
    ensure
      transport&.close(grace: 0)
      host&.close(grace: 0)
    end
  end

  it "cancels every connection's Context before a hard stop unwinds its handler, a blocked write included" do
    reactor do |task|
      probe = cancellation_probe
      host = cancellation_host(server: cancellation_server(probe))
      transport, typed = typed_client(host)
      held = task.async(finished: false) { typed.echo(AsyncHelpers::MESSAGE.new(name: "hold-stop"), timeout: nil) }
      expect(probe[:entered].dequeue).to eq("hold-stop")
      raw, connection = raw_client(task, host, stream_window: 0)
      raw_call(connection, host, cancellation_watch.path, [envelope("watch-blocked")])
      expect(probe[:entered].dequeue).to eq("watch-blocked")
      # With no stream credit the output leaves the first message queued, so
      # the second write blocks: the handler suspends nowhere else.
      wait_until(task, "Watch blocked writing; events #{probe[:events]}") do
        probe[:events].count([:writing, "watch-blocked"]) == 2
      end
      expect(served(host).size).to eq(2)
      expect(host.close(grace: 0)).to be(false)
      expect(call_trace(probe, "hold-stop")).to eq(cancelled_first("hold-stop"))
      expect(call_trace(probe, "watch-blocked")).to eq(cancelled_first("watch-blocked"))
      expect { held.wait }.to raise_error(ConnectRPC::Error)
    ensure
      connection&.close
      AsyncHelpers::INTERNAL.raw_close(raw)
      transport&.close(grace: 0)
      host&.close(grace: 0)
    end
  end

  # The drain has no injectable clock, so its grace is real time; the
  # example still synchronizes only on the drain and the close's return.
  it "cancels Context once a drain's grace expires into an abort, not when the drain starts" do
    reactor do |task|
      probe = cancellation_probe
      host = cancellation_host(server: cancellation_server(probe))
      transport, typed = typed_client(host)
      call = task.async(finished: false) { typed.echo(AsyncHelpers::MESSAGE.new(name: "hold-grace"), timeout: nil) }
      expect(probe[:entered].dequeue).to eq("hold-grace")
      resource = served(host).first
      closing = task.async { host.close(grace: 1) }
      wait_until(task, "drain cutoff written") { cutoff_written?(resource) }
      expect(probe[:contexts]["hold-grace"]).not_to be_cancelled
      expect(closing.wait).to be(false)
      expect(call_trace(probe, "hold-grace")).to eq(cancelled_first("hold-grace"))
      expect { call.wait }.to raise_error(ConnectRPC::Error)
    ensure
      transport&.close(grace: 0)
      host&.close(grace: 0)
    end
  end

  it "keeps Context uncancelled through a graceful drain whose call finishes within grace" do
    reactor do |task|
      probe = cancellation_probe
      host = cancellation_host(server: cancellation_server(probe))
      transport, typed = typed_client(host)
      call = task.async(finished: false) { typed.echo(AsyncHelpers::MESSAGE.new(name: "hold-drain"), timeout: nil) }
      expect(probe[:entered].dequeue).to eq("hold-drain")
      resource = served(host).first
      closing = task.async { host.close(grace: 5) }
      wait_until(task, "drain cutoff written") { cutoff_written?(resource) }
      expect(probe[:contexts]["hold-drain"]).not_to be_cancelled
      probe[:release]["hold-drain"].enqueue(true)
      expect(call.wait.message.name).to eq("hold-drain")
      expect(closing.wait).to be(true)
      expect(call_trace(probe, "hold-drain")).to eq([[:unwound, "hold-drain", false]])
      expect(probe[:outcomes].map(&:code)).to eq(["OK"])
    ensure
      transport&.close(grace: 0)
      host&.close(grace: 0)
    end
  end

  it "keeps Context uncancelled after a client half-close while the handler still works" do
    reactor do |task|
      probe = cancellation_probe
      host = cancellation_host(server: cancellation_server(probe))
      raw, connection = raw_client(task, host)
      body = Protocol::HTTP::Body::Writable.new
      response = raw_call(connection, host, cancellation_collect.path, body)
      body.write(envelope("one"))
      body.close_write
      expect(probe[:entered].dequeue).to eq("collect")
      stream = served(host).first.connection.streams.values.first
      wait_until(task, "request END_STREAM") { stream.state == :half_closed_remote }
      expect(probe[:contexts]["collect"]).not_to be_cancelled
      probe[:release]["collect"].enqueue(true)
      connection.read_response(response)
      expect(response.status).to eq(200)
      expect(response.read).to include("one")
      expect(probe[:events]).to eq([[:checked, "collect", false]])
      wait_until(task, "Collect processing finished") { probe[:outcomes].size == 1 }
      expect(probe[:outcomes].first.code).to eq("OK")
    ensure
      body&.close
      connection&.close
      AsyncHelpers::INTERNAL.raw_close(raw)
      host&.close(grace: 0)
    end
  end

  it "keeps a gRPC Context uncancelled when its response ends while the request is still open" do
    reactor do |task|
      probe = cancellation_probe
      contexts = []
      early = ConnectRPC::ClientStreamMethod.new(service: "test.Early", name: "First",
                                                 request_type: AsyncHelpers::MESSAGE,
                                                 response_type: AsyncHelpers::MESSAGE)
      target = ConnectRPC::Server.new(
        services: [ConnectRPC::Service.new(name: early.service, rpcs: [early])],
        binding: ConnectRPC::Bindings::GoogleProtobuf.new, protocol: :grpc,
        handlers: { early.path => lambda { |reader, context|
          contexts << context
          reader.receive
        } }, instrumentation: cancellation_outcomes(probe[:outcomes])
      )
      host = cancellation_host(server: target)
      raw, connection = raw_client(task, host)
      body = Protocol::HTTP::Body::Writable.new
      response = raw_call(connection, host, early.path, body, content_type: "application/grpc")
      body.write(envelope("first"))
      connection.read_response(response)
      expect(response.status).to eq(200)
      expect(response.read).to include("first")
      expect(response.headers["grpc-status"]).to eq(["0"])
      stream = served(host).first.connection.streams.values.first
      expect(stream.state).not_to eq(:half_closed_remote) if stream
      wait_until(task, "early processing finished") { probe[:outcomes].size == 1 }
      expect(probe[:outcomes].first.code).to eq("OK")
      body.close_write
      wait_until(task, "early stream closed") { served(host).first.connection.streams.empty? }
      expect(contexts.first).not_to be_cancelled
    ensure
      body&.close
      connection&.close
      AsyncHelpers::INTERNAL.raw_close(raw)
      host&.close(grace: 0)
    end
  end

  # A listener's interruption during retirement is retained per stream, so it
  # skips neither its sibling's signal nor any later retirement step.
  it "signals a sibling and completes retirement when another call's listener is interrupted" do
    reactor do |task|
      probe = cancellation_probe
      probe[:listeners]["hold-escape"] = -> { raise Async::Cancel, "listener interrupted" }
      host = cancellation_host(server: cancellation_server(probe))
      transport, typed = typed_client(host)
      calls = %w[hold-escape hold-sibling].map do |name|
        call = task.async(finished: false) { typed.echo(AsyncHelpers::MESSAGE.new(name: name), timeout: nil) }
        expect(probe[:entered].dequeue).to eq(name)
        call
      end
      resource = served(host).first
      expect(resource.connection.streams.size).to eq(2)
      expect(host.close(grace: 0)).to be(false)
      expect(call_trace(probe, "hold-escape")).to eq(cancelled_first("hold-escape"))
      expect(call_trace(probe, "hold-sibling")).to eq(cancelled_first("hold-sibling"))
      expect(resource.send(:retirement_completed?)).to be(true)
      expect(resource.raw).to be_closed
      calls.each { |call| expect { call.wait }.to raise_error(ConnectRPC::Error) }
    ensure
      transport&.close(grace: 0)
      host&.close(grace: 0)
    end
  end
end
