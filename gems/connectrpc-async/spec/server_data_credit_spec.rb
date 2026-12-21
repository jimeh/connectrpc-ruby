# frozen_string_literal: true

require_relative "support/flush_hold"
require_relative "support/keepalive_client"

RSpec.describe "HTTP/2 server DATA credit" do
  include FlushHold
  include KeepaliveClient

  let(:window) { "w" * 65_535 }
  let(:clock) { ConnectionPeer::FakeClock.new }

  def get(client, path)
    client.connection.call(Protocol::HTTP::Request["GET", path, {}, nil, scheme: "http", authority: "127.0.0.1"])
  end

  # Only explicit WINDOW_UPDATEs replenish connection credit. A later GET
  # that spends the entire initial window will expose even a one-byte leak.
  def with_client(task, bodies)
    streams = {}
    fallback = lambda do |request|
      streams[request.path] = request.stream
      Protocol::HTTP::Response[200, {}, bodies.fetch(request.path)]
    end
    host = ConnectRPC::Async::Host.new(server: server, fallback: fallback, idle_timeout: nil,
                                       keepalive: ConnectRPC::Async::ServerKeepalive.new(time: nil)).start
    host_session(host).instance_variable_set(:@clock, clock)
    client = keepalive_client(task, host.port, settings: { KeepaliveClient::INITIAL_WINDOW_SIZE => 65_535 })
    client.connection.define_singleton_method(:request_window_update) { nil }
    yield client, streams
  ensure
    close_keepalive_client(client)
    host&.close(grace: 0)
  end

  def holding_guard(task, connection)
    held = Async::Promise.new
    release = Async::Promise.new
    holder = task.async do
      engine_probe(connection).hold_writes do
        held.resolve(true)
        release.wait
      rescue Async::Cancel
        # Retirement cancels the holder too. Keep the output queued until
        # retirement has actually cancelled it.
        release.wait
        raise
      end
    end
    held.wait
    yield
  ensure
    release.resolve(true)
    task.with_timeout(2) { holder.wait }
  end

  def windows(stream) = [engine_probe(stream.connection).send_window, stream_probe(stream).send_window]

  def recorded_body(chunk, closes)
    body = Protocol::HTTP::Body::Buffered.wrap([chunk])
    body.define_singleton_method(:close) do |error = nil|
      closes << error
      super(error)
    end
    body
  end

  def paused_body(reading, send_chunk, closes)
    body = recorded_body("x" * 16_384, closes)
    body.define_singleton_method(:read) do
      reading.resolve(true) unless reading.resolved?
      send_chunk.wait
      super()
    end
    body
  end

  %i[peer_reset output_stop retirement].each do |cause|
    it "preserves both windows on #{cause.to_s.tr('_', ' ')} while DATA waits for the frame guard" do
      reactor do |task|
        reading = Async::Promise.new
        send_chunk = Async::Promise.new
        closes = []
        body = paused_body(reading, send_chunk, closes)
        with_client(task, "/queued" => body, "/next" => [window]) do |client, streams|
          response = get(client, "/queued")
          reading.wait
          stream = streams.fetch("/queued")
          connection = stream.connection
          writer = stream_probe(stream).output_task
          expect(windows(stream)).to eq([65_535, 65_535])
          queued = retiring = nil
          holding_guard(task, connection) do
            send_chunk.resolve(true)
            wait_until(task, "DATA writer queued") do
              engine_probe(connection).writer_tasks.include?(writer) && guard_waiters(connection).positive?
            end
            queued = windows(stream)
            case cause
            when :peer_reset then response.stream.send_reset_stream(KeepaliveClient::CANCEL)
            when :output_stop then stream_probe(stream).stop_output
            when :retirement then retiring = task.async { connection.resource.abort }
            end
            wait_until(task, "the cancelled body to close") { closes.any? }
            # A local stop still needs the guard to write its reset.
            wait_until(task, "the output to exit") { writer.finished? } unless cause == :output_stop
          end
          task.with_timeout(2) { retiring.wait } if retiring
          wait_until(task, "the stopped output to exit") { writer.finished? } if cause == :output_stop
          expect(writer).to be_cancelled
          expect(closes).to match([an_instance_of(Async::Cancel)])
          expect([queued, windows(stream)]).to eq([[65_535, 65_535], [65_535, 65_535]])
          if cause == :retirement
            wait_until(task, "the peer to see EOF") { client.eof? }
          else
            expect(task.with_timeout(2) { get(client, "/next").read }).to eq(window)
            expect(client.wire.resets[stream.id]).to eq(Protocol::HTTP2::Error::INTERNAL_ERROR) if cause == :output_stop
          end
          expect(client.wire.data[stream.id]).to eq(0)
        end
      end
    end
  end

  def credit_deadlines = clock.sleepers.select { |sleeper| sleeper.seconds == 60 }.map(&:due).sort

  def queue_outputs(task, client, streams, credit)
    wait_until(task, "both outputs waiting for credit") { credit_deadlines == [60, 60] }
    writers = streams.values_at("/one", "/two").map { |stream| stream_probe(stream).output_task }
    connection = streams.fetch("/one").connection
    clock.advance(30)
    holding_guard(task, connection) do
      client.connection.send_window_update(credit)
      wait_until(task, "both outputs queued for DATA") do
        writers.all? { |writer| engine_probe(connection).writer_tasks.include?(writer) }
      end
    end
    writers
  end

  it "keeps the original deadline and the unsent bytes when a sibling spends the credit under the guard" do
    reactor do |task|
      with_client(task, "/fill" => [window], "/one" => ["ab"], "/two" => ["cd"]) do |client, streams|
        expect(get(client, "/fill").read).to eq(window)
        responses = [get(client, "/one"), get(client, "/two")]
        queue_outputs(task, client, streams, 1)

        # Only the output that sent a byte starts a fresh wait.
        wait_until(task, "one byte of DATA") { responses.sum { |r| client.wire.data_bytes[r.stream.id] } == 1 }
        ping_through(task, client, "credit30")
        expect(credit_deadlines).to eq([60, 90])
        client.connection.send_window_update(3)
        expect(task.with_timeout(2) { responses.map(&:read) }).to eq(%w[ab cd])
        expect(credit_deadlines).to be_empty
        expect(client.wire.resets).to be_empty
      end
    end
  end

  { 1 => "times out", 2 => "preserves" }.each do |credit, outcome|
    it "#{outcome} the queued output at its deadline while a sibling holds the DATA flush" do
      reactor do |task|
        closes = { "/one" => [], "/two" => [] }
        bodies = closes.transform_values { |events| recorded_body("x", events) }
        with_client(task, bodies.merge("/fill" => [window])) do |client, streams|
          expect(get(client, "/fill").read).to eq(window)
          responses = bodies.keys.to_h { |name| [name, get(client, name)] }
          connection = streams.fetch("/one").connection
          gate = hold_after_flush(connection) { |frame| frame.is_a?(Protocol::HTTP2::DataFrame) }
          begin
            writers = queue_outputs(task, client, streams, credit)
            gate.started.dequeue
            wait_until(task, "the winning DATA byte") do
              bodies.keys.any? { |name| client.wire.data_bytes[streams[name].id] == 1 }
            end
            queued, winner = bodies.keys.sort_by { |name| client.wire.data_bytes[streams[name].id] }
            expect(engine_probe(connection).send_window).to eq(credit - 1)
            expect(guard_waiters(connection)).to be_positive
            expect(closes.values).to all(be_empty)

            # The clock releases both timers. Observe their exit before
            # checking either body, while the winner still holds the guard.
            clock.advance(30)
            wait_until(task, "both credit timers to finish") { writers.none?(&:children?) }
            expect(closes[winner]).to be_empty
            if credit == 1
              expect(closes[queued]).to match([an_instance_of(AsyncHelpers::INTERNAL::ResponseBodyTimeout)])
              clock.advance(10)
              client.connection.send_window_update(1)
              wait_until(task, "late credit before guard release") { engine_probe(connection).send_window == 1 }
            else
              expect(closes[queued]).to be_empty
            end
          ensure
            gate.release.enqueue(true)
          end

          expect(task.with_timeout(2) { responses[winner].read }).to eq("x")
          wait_until(task, "both outputs to exit") { writers.all?(&:finished?) }
          expect(closes[winner]).to eq([nil])
          if credit == 1
            id = streams[queued].id
            wait_until(task, "CANCEL for the timed-out output") { client.wire.resets[id] == KeepaliveClient::CANCEL }
            expect(client.wire.data[id]).to eq(0)
            expect(closes[queued].size).to eq(1)
          else
            expect(task.with_timeout(2) { responses[queued].read }).to eq("x")
            expect(closes[queued]).to eq([nil])
            expect(client.wire.resets).to be_empty
          end
        end
      end
    end
  end
end
