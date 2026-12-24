# frozen_string_literal: true

require_relative "support/keepalive_client"

# A response that fails inside a message resets its stream at once, also while its
# client grants no credit, and never puts a status after the part it sent.
RSpec.describe "HTTP/2 responses that fail inside a message" do
  include KeepaliveClient

  let(:unary) do
    ConnectRPC::Method.new(service: "test.Parts", name: "Get", request_type: AsyncHelpers::MESSAGE,
                           response_type: AsyncHelpers::MESSAGE)
  end
  let(:watch) do
    ConnectRPC::ServerStreamMethod.new(service: "test.Parts", name: "Watch", request_type: AsyncHelpers::MESSAGE,
                                       response_type: AsyncHelpers::MESSAGE)
  end
  # Three fragments.
  let(:large) { AsyncHelpers::MESSAGE.new(name: "x" * 40_000) }
  let(:completions) { [] }
  let(:reported) { [] }
  let(:window) { 1_000 }
  let(:outcomes) { [] }
  # A promise that the observer waits for before it records a completion.
  let(:cleanup) { nil }

  def media = { connect: "application/connect+proto", grpc: "application/grpc", grpc_web: "application/grpc-web" }
  def enveloped(message) = AsyncHelpers::MESSAGE.encode(message).then { |bytes| [0, bytes.bytesize].pack("CN") + bytes }

  # Serves Watch with the handler on a host that has room for one request, to a
  # client that grants each stream `window` bytes.
  def with_parts_host(task, handler, max_requests: 1, client_tls: nil, **)
    observer = Object.new
    log = completions
    processed = outcomes
    observer.define_singleton_method(:processing_finished) { |outcome| processed << outcome }
    clean_up = cleanup
    observer.define_singleton_method(:finished) do |completion|
      clean_up&.wait
      log << completion
    end
    subscriber = Object.new
    subscriber.define_singleton_method(:start) { |_| observer }
    core = ConnectRPC::Server.new(
      services: [ConnectRPC::Service.new(name: watch.service, rpcs: [watch, unary])],
      handlers: { watch.path => handler, unary.path => ->(_, _) { large } },
      binding: ConnectRPC::Bindings::GoogleProtobuf.new, protocol: %i[connect grpc grpc_web],
      instrumentation: ConnectRPC::Instrumentation.new(subscribers: [subscriber]),
      on_error: ->(error) { reported << error }
    )
    host = ConnectRPC::Async::Host.new(server: core, max_requests: max_requests, idle_timeout: nil, **).start
    client = keepalive_client(task, host.port, tls: client_tls,
                                               settings: { KeepaliveClient::INITIAL_WINDOW_SIZE => window })
    yield client, host_session(host), host
  ensure
    close_keepalive_client(client)
    host&.close(grace: 0)
  end

  def call(client, protocol, *extra, path: watch.path, name: "go", whole: true)
    id = client.connection.next_stream_id
    raw_headers(client, id, [[":method", "POST"], [":scheme", "http"], [":authority", "127.0.0.1"],
                             [":path", path], ["content-type", media.fetch(protocol)], %w[te trailers], *extra])
    raw_data(client, id, enveloped(AsyncHelpers::MESSAGE.new(name: name)), end_stream: whole)
    id
  end

  def raw_goaway(client)
    frame = Protocol::HTTP2::GoawayFrame.new
    frame.pack(0, 0, "")
    client.connection.write_frame(frame)
  end

  def timeout(protocol, milliseconds)
    protocol == :connect ? ["connect-timeout-ms", milliseconds.to_s] : ["grpc-timeout", "#{milliseconds}m"]
  end

  def await_completion(task) = wait_until(task, "the call's completion", within: 4) { completions.any? }

  # The end of a stream whose client granted no more than `window`: a head, that
  # many bytes, one reset and nothing else.
  def expect_reset(task, client, id, code)
    wait_until(task, "the reset; #{client.wire.resets}", within: 4) { client.wire.resets.key?(id) }
    await_completion(task)
    ping_through(task, client, "afterend")
    expect([client.wire.reset_counts[id], client.wire.resets[id]]).to eq([1, code])
    expect([client.wire.headers[id], client.wire.data_bytes[id]]).to eq([1, window])
  end

  def expect_aborted(code)
    expect(completions.map { |completion| [completion.outcome.code, completion.delivery] }).to eq([[code, :aborted]])
    # The very error that failed the call, not what ended its output.
    expect(completions.first.error).to be_a(ConnectRPC::Error)
    expect(completions.first.error).to equal(completions.first.outcome.normalized_error)
  end

  def codes = Protocol::HTTP2::Error

  { connect: :INTERNAL_ERROR, grpc: :CANCEL, grpc_web: :INTERNAL_ERROR }.each do |protocol, code|
    it "resets a #{protocol} stream with #{code} at the deadline, without credit, and serves the next call" do
      reactor do |task|
        messages = [large, AsyncHelpers::MESSAGE.new(name: "small")]
        with_parts_host(task, ->(_, writer, _) { writer.send_message(messages.shift) }) do |client, session|
          expect_reset(task, client, call(client, protocol, timeout(protocol, 200)), codes.const_get(code))
          expect_aborted("deadline_exceeded")
          expect(reported).to be_empty
          # The host has one admission slot, and the connection goes on.
          wait_until(task, "the slot") { session.instance_variable_get(:@admitted).empty? }
          id = call(client, protocol)
          wait_until(task, "the next response") { completions.size == 2 }
          expect(completions.last.delivery).to eq(:completed)
          expect(client.wire.resets.keys).not_to include(id)
        end
      end
    end
  end

  { connect: :INTERNAL_ERROR, grpc: :ENHANCE_YOUR_CALM, grpc_web: :ENHANCE_YOUR_CALM }.each do |protocol, code|
    it "resets a #{protocol} stream whose handler ran out of a resource with #{code}" do
      reactor do |task|
        handler = lambda do |_, writer, _|
          Async::Task.current.with_timeout(0.1) { writer.send_message(large) }
        rescue StandardError
          raise ConnectRPC::Error.new(:resource_exhausted, "too much")
        end
        with_parts_host(task, handler) do |client|
          expect_reset(task, client, call(client, protocol), codes.const_get(code))
          expect(completions.map { |completion| [completion.outcome.code, completion.delivery] })
            .to eq([["resource_exhausted", :aborted]])
        end
      end
    end
  end

  it "resets a stream whose processing is cancelled inside a message" do
    reactor do |task|
      processor = nil
      handler = lambda do |_, writer, _|
        processor = Async::Task.current
        writer.send_message(large)
      end
      with_parts_host(task, handler) do |client|
        id = call(client, :grpc)
        wait_until(task, "the window to fill") { client.wire.data_bytes[id] == window }
        processor.cancel
        expect_reset(task, client, id, codes::INTERNAL_ERROR)
        expect(completions.map(&:delivery)).to eq([:aborted])
        expect(completions.first.error).to be_a(Async::Cancel)
      end
    end
  end

  # The output has credit then, but cannot write yet.
  it "resets a stream once while its output waits for another frame's write" do
    reactor do |task|
      go = Async::Promise.new
      held = Async::Promise.new
      release = Async::Promise.new
      handler = lambda do |_, writer, _|
        writer.send_headers
        go.wait
        writer.send_message(large)
      end
      with_parts_host(task, handler) do |client, session|
        id = call(client, :grpc, timeout(:grpc, 400))
        wait_until(task, "the head") { client.wire.headers[id] == 1 }
        probe = engine_probe(session.instance_variable_get(:@resources).first.connection)
        holder = task.async do
          probe.hold_writes do
            held.resolve(true)
            release.wait
          end
        end
        held.wait
        go.resolve(true)
        wait_until(task, "the output at the guard") { probe.waiting_writers.positive? }
        wait_until(task, "the deadline") { outcomes.any? }
        release.resolve(true)
        holder.wait
        wait_until(task, "the reset") { client.wire.resets.key?(id) }
        await_completion(task)
        ping_through(task, client, "afterend")
        expect_aborted("deadline_exceeded")
        expect([client.wire.reset_counts[id], client.wire.resets[id]]).to eq([1, codes::CANCEL])
        expect([client.wire.headers[id], client.wire.data_bytes[id]]).to eq([1, 0])
      ensure
        release.resolve(true) unless release.resolved?
      end
    end
  end

  it "leaves another stream of the connection to finish" do
    reactor do |task|
      go = Async::Promise.new
      small = AsyncHelpers::MESSAGE.new(name: "small")
      handler = lambda do |request, writer, _|
        next writer.send_message(large) if request.name == "go"

        writer.send_message(small)
        go.wait
        writer.send_message(small)
      end
      with_parts_host(task, handler, max_requests: 2) do |client|
        sibling = call(client, :grpc, name: "sibling")
        wait_until(task, "the sibling's first message") { client.wire.data_bytes[sibling].positive? }
        expect_reset(task, client, call(client, :grpc, timeout(:grpc, 200)), codes::CANCEL)
        expect(completions.size).to eq(1)
        go.resolve(true)
        wait_until(task, "the sibling's trailers") { client.wire.headers[sibling] == 2 }
        wait_until(task, "the sibling's completion") { completions.size == 2 }
        expect([completions.last.outcome.code, completions.last.delivery]).to eq(["OK", :completed])
        expect(client.wire.data_bytes[sibling]).to eq(2 * enveloped(small).bytesize)
        expect(client.wire.resets.keys).not_to include(sibling)
      end
    end
  end

  # The peer's GOAWAY ends the connection with its last stream, which these end.
  # The last two reset in the same way.
  {
    "the call's deadline" => {},
    "the request body's deadline" => { request_body_deadline: 0.2 },
    "the response body's wait for credit" => { response_body_timeout: 0.2 }
  }.each do |cause, options|
    [false, true].each do |draining|
      it "resets the last stream of a peer that sent GOAWAY, #{'in a drain, ' if draining}by #{cause}" do
        reactor do |task|
          handler = ->(_, writer, _) { writer.send_message(large) }
          with_parts_host(task, handler, **options) do |client, session, host|
            fields = options.empty? ? [timeout(:grpc, 200)] : []
            path = options.key?(:response_body_timeout) ? unary.path : watch.path
            id = call(client, :grpc, *fields, path: path, whole: !options.key?(:request_body_deadline))
            raw_goaway(client)
            ping_through(task, client, "received")
            connection = session.instance_variable_get(:@resources).first
            closing = task.async { host.close(grace: 5) } if draining
            wait_until(task, "the end", within: 4) { client.eof? }
            expect([client.wire.reset_counts[id], client.wire.resets[id]]).to eq([1, codes::CANCEL])
            wait_until(task, "retirement") { connection.send(:retirement_completed?) }
            expect(closing.wait).to be(true) if draining
            await_completion(task)
            expect(completions.map(&:delivery)).to eq([:aborted])
          ensure
            closing&.cancel
          end
        end
      end
    end
  end

  it "resets a stream that fails while its connection drains" do
    reactor do |task|
      with_parts_host(task, ->(_, writer, _) { writer.send_message(large) }) do |client, _, host|
        id = call(client, :grpc, timeout(:grpc, 400))
        wait_until(task, "the window to fill") { client.wire.data_bytes[id] == window }
        closing = task.async { host.close(grace: 5) }
        wait_until(task, "the drain's cutoff") { client.wire.goaways.any? { |last, *| last == id } }
        expect(client.wire.resets).to eq({})
        wait_until(task, "the end", within: 4) { client.eof? }
        expect([client.wire.reset_counts[id], client.wire.resets[id]]).to eq([1, codes::CANCEL])
        # A notice, the cutoff, and the last one, which nothing follows.
        expect(client.wire.goaways.map(&:first)).to eq([KeepaliveClient::MAX_STREAM_ID, id, id])
        expect(closing.wait).to be(true)
        expect_aborted("deadline_exceeded")
      ensure
        closing&.cancel
      end
    end
  end

  # The writer is busy with another frame, so the streams have failed before their
  # resets are written.
  describe "when the resets have to queue" do
    # Runs the block once the resets are queued, and then lets them go.
    def with_queued_resets(task, client, connection)
      probe = engine_probe(connection.connection)
      release = Async::Promise.new
      held = false
      holder = task.async do
        probe.hold_writes do
          held = true
          release.wait
        end
      end
      wait_until(task, "the held writer") { held }
      send_ping(client, "inqueue!")
      # The writer holds the ACK, and three resets wait behind it.
      wait_until(task, "the queued resets") { probe.queued_control_frames == 3 && outcomes.size == 3 }
      # A drain goes on from here, except on the owned engine, which counts a
      # stream as open until its reset is written.
      wait_until(task, "the empty connection") { connection.empty? } unless connection.connection.engine == :owned
      yield
      release.resolve(true)
      holder.wait
      wait_until(task, "the end", within: 4) { client.eof? }
    ensure
      release.resolve(true) unless release.resolved?
    end

    { "a peer that listens" => false, "a peer that has stopped sending" => true }.each do |peer, leaves|
      it "writes them before the end of a drain to #{peer}" do
        reactor do |task|
          handler = ->(_, writer, _) { writer.send_message(large) }
          with_parts_host(task, handler, max_requests: 3) do |client, session, host|
            connection = session.instance_variable_get(:@resources).first
            eof = false
            engine_probe(connection.connection).around_read do |read|
              read.call
            rescue EOFError
              eof = true
              raise
            end
            ping_through(task, client, "observed")
            ids = Array.new(3) { call(client, :grpc, timeout(:grpc, 600)) }
            wait_until(task, "the windows to fill") { ids.all? { |id| client.wire.data_bytes[id] == window } }
            closing = task.async { host.close(grace: 5) }
            wait_until(task, "the drain's cutoff") { client.wire.goaways.any? { |last, *| last == ids.last } }
            with_queued_resets(task, client, connection) do
              next unless leaves

              client.raw.shutdown(Socket::SHUT_WR)
              wait_until(task, "the end of its frames") { eof }
            end
            frames = client.wire.sequence.drop_while { |frame| frame != [:ack, "inqueue!"] }
            expect(frames[1, 3]).to match_array(ids.map { |id| [:reset, id, codes::CANCEL] })
            # Nothing but the last GOAWAY follows.
            expect(frames.drop(4).map { |frame| frame.first(2) }).to eq([[:goaway, ids.last]])
            expect(closing.wait).to be(true)
          ensure
            closing&.cancel
          end
        end
      end
    end
  end

  describe "when a TLS client is lost during a drain" do
    let(:cleanup) { Async::Promise.new }

    def lose(client, clean)
      # Without a close_notify, as when the client's process dies.
      return AsyncHelpers::INTERNAL.raw_close(client.raw) unless clean

      client.connection.stream.io.close
    end

    { "without a close_notify" => false, "after a clean TLS close" => true }.each do |how, clean|
      it "leaves the end to the drain, whose local work finishes, #{how}" do
        reactor do |task|
          release = Async::Promise.new
          trust = OpenSSL::SSL::SSLContext.new.tap do |context|
            context.verify_mode = OpenSSL::SSL::VERIFY_NONE
            context.alpn_protocols = ["h2"]
          end
          handler = ->(_, writer, _) { writer.send_message(large) }
          options = { max_requests: 3, tls: host_tls, client_tls: trust }
          with_parts_host(task, handler, **options) do |client, session, host|
            connection = session.instance_variable_get(:@resources).first
            probe = engine_probe(connection.connection)
            ended = nil
            probe.around_read do |read|
              read.call
            rescue StandardError => e
              ended = e
              raise
            end
            ping_through(task, client, "observed")
            # The first write to a closed peer can still succeed.
            ids = Array.new(3) { call(client, :grpc, timeout(:grpc, 600)) }
            wait_until(task, "the windows to fill") { ids.all? { |id| client.wire.data_bytes[id] == window } }
            closing = task.async { host.close(grace: 5) }
            wait_until(task, "the drain's cutoff") { client.wire.goaways.any? { |last, *| last == ids.last } }
            held = false
            holder = task.async do
              probe.hold_writes do
                held = true
                release.wait
              end
            end
            wait_until(task, "the held writer") { held }
            wait_until(task, "the closed streams") { outcomes.size == 3 && !connection.connection.open_streams? }
            # Resolves once the writer has come to it or stopped.
            last = probe.queue_refusal(ids.last + 2)
            lose(client, clean)
            wait_until(task, "the lost client") { ended }
            expect(ended).to be_a(clean ? EOFError : Errno::ECONNRESET)
            release.resolve(true)
            last.wait
            cleanup.resolve(true)
            expect(closing.wait).to be(true)
            expect(completions.map(&:delivery)).to eq(%i[aborted] * 3)
            holder.wait
          ensure
            [release, cleanup].each { |promise| promise.resolve(true) unless promise.resolved? }
            closing&.cancel
          end
        end
      end
    end
  end

  it "does not wait for a queued reset once the host closes without grace" do
    reactor do |task|
      release = Async::Promise.new
      with_parts_host(task, ->(_, writer, _) { writer.send_message(large) }) do |client, session, host|
        id = call(client, :grpc, timeout(:grpc, 400))
        raw_goaway(client)
        ping_through(task, client, "received")
        wait_until(task, "the window to fill") { client.wire.data_bytes[id] == window }
        connection = session.instance_variable_get(:@resources).first
        held = false
        holder = task.async do
          engine_probe(connection.connection).hold_writes do
            held = true
            release.wait
          end
        rescue IOError
          nil
        end
        wait_until(task, "the held writer") { held }
        wait_until(task, "the deadline") { outcomes.any? }
        task.yield
        expect([client.eof?, connection.finished?]).to eq([false, false])
        closing = task.async { host.close(grace: 0) }
        wait_until(task, "the failed connection") { client.eof? }
        expect(client.wire.resets).to eq({})
        release.resolve(true)
        [holder, closing].each(&:wait)
        expect(connection.send(:retirement_completed?)).to be(true)
      ensure
        release.resolve(true) unless release.resolved?
      end
    end
  end

  # A task that outlives the handler, such as a broadcast hub, keeps the writer.
  describe "in another task that is still sending" do
    # Runs the hub's send, and yields once the response waits for credit.
    def with_hub(task, finish)
      writers = Async::Promise.new
      ended = Async::Promise.new
      handler = lambda do |_, writer, _|
        writers.resolve(writer)
        ended.wait
        raise "handler failed" if finish == :raises
      end
      with_parts_host(task, handler) do |client|
        id = call(client, :grpc)
        raised = nil
        hub = task.async do
          writers.wait.send_message(large)
        rescue Exception => e # rubocop:disable Lint/RescueException -- a cancellation is what must not arrive
          raised = e
          raise unless e.is_a?(StandardError)
        end
        wait_until(task, "the window to fill") { client.wire.data_bytes[id] == window }
        # The hub waits in its next write by the time the server has read this.
        ping_through(task, client, "blocked1")
        yield client, id, hub, ended
        wait_until(task, "the hub's end") { hub.finished? }
        raised
      ensure
        ended.resolve(true) unless ended.resolved?
      end
    end

    { returns: "returned", raises: "failed" }.each do |finish, word|
      it "raises an error once the handler has #{word}" do
        reactor do |task|
          error = with_hub(task, finish) do |client, id, _, ended|
            ended.resolve(true)
            wait_until(task, "the reset") { client.wire.resets.key?(id) }
          end
          expect(error).to be_a(StandardError)
        end
      end
    end

    it "raises an error once the client has reset the stream" do
      reactor do |task|
        error = with_hub(task, :returns) { |client, id, *| raw_reset(client, id) }
        expect(error).to be_a(StandardError)
      end
    end

    it "raises the cancellation of that task itself" do
      reactor do |task|
        error = with_hub(task, :returns) { |_, _, hub, _| hub.cancel }
        expect(error).to be_a(Async::Cancel)
      end
    end
  end

  it "sends no reset of its own to a client that reset the stream first" do
    reactor do |task|
      with_parts_host(task, ->(_, writer, _) { writer.send_message(large) }) do |client|
        id = call(client, :grpc)
        wait_until(task, "the window to fill") { client.wire.data_bytes[id] == window }
        raw_reset(client, id)
        await_completion(task)
        ping_through(task, client, "afterend")
        expect(client.wire.resets).to eq({})
        expect(completions.map(&:delivery)).to eq([:aborted])
      end
    end
  end

  # Nothing of the second message was taken when the deadline passed.
  it "still ends with trailers when the deadline passes while a message waits for its turn" do
    reactor do |task|
      first = AsyncHelpers::MESSAGE.new(name: "x" * 20_000)
      handler = ->(_, writer, _) { 2.times { writer.send_message(first) } }
      with_parts_host(task, handler) do |client|
        id = call(client, :grpc, timeout(:grpc, 200))
        wait_until(task, "the window to fill") { client.wire.data_bytes[id] == window }
        wait_until(task, "the deadline") { outcomes.any? }
        raw_window_update(client, id, 100_000)
        await_completion(task)
        wait_until(task, "the trailers") { client.wire.headers[id] == 2 }
        expect(client.wire.data_bytes[id]).to eq(enveloped(first).bytesize)
        expect(client.wire.decoded_headers(id).last).to include(%w[grpc-status 4])
        expect(completions.map { |completion| [completion.outcome.code, completion.delivery] })
          .to eq([["deadline_exceeded", :completed]])
      end
    end
  end
end
