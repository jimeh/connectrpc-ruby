# frozen_string_literal: true

require_relative "keepalive_client"

# A fallback response whose body writes to the stream it is called with. The
# including group defines `with_streaming_host(body, probe, **options)`, which
# yields a host and its port. The host's fallback answers every request with
# `body`, and records in `probe` each close of that body and the error that each
# completion callback got.
module StreamingBodyHelpers
  include KeepaliveClient

  # `on_close` runs in the body's close, if any.
  Probe = Struct.new(:finished, :closes, :on_close) do
    def close!
      closes << :closed
      on_close&.call
    end
  end

  # The most writes that can return without credit: the output holds the first
  # chunk and one more is queued.
  AHEAD = 2

  def streaming_client(task, body, settings: { KeepaliveClient::INITIAL_WINDOW_SIZE => 5 }, clock: nil,
                       on_close: nil, **)
    probe = Probe.new([], [], on_close)
    with_streaming_host(body, probe, **) do |host, port|
      host.instance_variable_get(:@session).instance_variable_set(:@clock, clock) if clock
      client = keepalive_client(task, port, settings: settings)
      yield client, probe, host
    ensure
      close_keepalive_client(client)
    end
  end

  def open_page(client, content = nil, method: content ? "POST" : "GET")
    stream = client.connection.next_stream_id
    raw_headers(client, stream, [[":method", method], [":scheme", "http"],
                                 [":authority", "127.0.0.1"], [":path", "/page"]], end_stream: !content)
    raw_data(client, stream, content, end_stream: true) if content
    stream
  end

  def grant(client, stream, bytes)
    [0, stream].each do |id|
      frame = Protocol::HTTP2::WindowUpdateFrame.new(id)
      frame.pack(bytes)
      client.connection.write_frame(frame)
    end
  end

  def cancel_page(client, stream)
    frame = Protocol::HTTP2::ResetStreamFrame.new(stream)
    frame.pack(KeepaliveClient::CANCEL)
    client.connection.write_frame(frame)
  end

  # Writes 10 MB, which no example takes, and logs each write that returned, and
  # then what interrupted them.
  def write_on(stream, written, raised)
    10_000.times do
      stream.write("x" * 1_000)
      written << 1_000
    end
    raised << :nothing
  rescue Exception => e # rubocop:disable Lint/RescueException -- cancellation is one of the outcomes
    raised << e.class
    raise
  end

  # Returns once the client has taken its 5 bytes and the next write waits.
  def wait_for_stall(task, client, stream, written)
    wait_until(task, "5 bytes and #{AHEAD} writes; #{written.size} writes") do
      client.wire.data_bytes[stream] == 5 && written.size >= AHEAD
    end
    ping_through(task, client, "stalled!")
    expect(written.size).to eq(AHEAD)
  end

  def expect_a_free_slot(task, client)
    ping_through(task, client, "released")
    served = open_page(client)
    wait_until(task, "a served request; resets #{client.wire.resets}") { client.wire.data_bytes[served] == 5 }
  end

  # As `reactor`, but for a body that fails, which Async reports with a warning.
  def reporting_reactor(reported)
    allow(Console).to receive(:warn) { |*, exception: nil| reported << exception }
    Async(finished: false) do |task|
      task.with_timeout(10) { yield task }
    ensure
      task.children&.to_a&.each { |child| AsyncHelpers::INTERNAL.cancel(child) }
    end.wait
  end
end

RSpec.shared_examples "a streaming fallback body" do
  include StreamingBodyHelpers

  it "stops writing while the client gives no credit, and delivers the whole response once it does" do
    reactor do |task|
      written = []
      body = lambda do |stream|
        name = stream.read
        50.times do
          stream.write(name * 1_000)
          written << 1_000
        end
        stream.close
      end
      streaming_client(task, body) do |client, probe|
        stream = open_page(client, "y")
        wait_for_stall(task, client, stream, written)
        expect(probe.to_a.first(2)).to eq([[], []])
        grant(client, stream, 100_000)
        wait_until(task, "the response's end") { !probe.finished.empty? && !probe.closes.empty? }
        ping_through(task, client, "the end!")
        expect([written.size, client.wire.data_bytes[stream], client.wire.resets]).to eq([50, 50_000, {}])
        expect(probe.to_a.first(2)).to eq([[nil], [:closed]])
      end
    end
  end

  # The writer's cleanup is interrupted only once, and keeps the slot.
  {
    "the body's own" => lambda(&:call),
    "that of a task which the body left behind" => lambda { |writer|
      Async::Task.current.async do
        writer.call
      rescue IOError
        nil # the last page's, when the client leaves
      end
    }
  }.each do |name, start|
    it "interrupts a waiting write, #{name}, when the client resets the stream, and holds the slot until it ended" do
      reactor do |task|
        written = []
        raised = []
        cleaning = Async::Promise.new
        release = Async::Promise.new
        cleaned = []
        writer = lambda do |stream|
          write_on(stream, written, raised)
        ensure
          cleaning.resolve(true)
          cleaned << release.wait
          begin
            stream.write("late")
          rescue StandardError => e
            raised << e.class
          end
        end
        body = ->(stream) { start.call(-> { writer.call(stream) }) }
        streaming_client(task, body, max_requests: 1) do |client, probe|
          stream = open_page(client)
          wait_for_stall(task, client, stream, written)
          cancel_page(client, stream)
          cleaning.wait
          wait_until(task, "the completion callback") { !probe.closes.empty? }
          refused = open_page(client)
          wait_until(task, "a refusal") { client.wire.resets[refused] }
          expect([raised, cleaned]).to eq([[Async::Cancel], []])
          expect(client.wire.resets).to eq({ refused => KeepaliveClient::REFUSED_STREAM })
          release.resolve(:cleaned)
          wait_until(task, "the end of the body") { raised.size == 2 }
          expect([cleaned, raised.last]).to eq([[:cleaned], Protocol::HTTP::Body::Writable::Closed])
          expect(probe.finished).to match([be_a(Exception)])
          expect(probe.closes.size).to eq(1)
          expect_a_free_slot(task, client)
        end
      end
    end
  end

  # The close of the third runs before Async cancels the task that writes.
  {
    "the body defers cancellation" => [->(write) { Async::Task.current.defer_cancel(&write) }, ->(_ended) {}],
    "the body's close fails" => [lambda(&:call), ->(_ended) { raise "failed close" }],
    "the body's close waits for its call to return" => [lambda(&:call), lambda(&:wait)]
  }.each do |name, (around, on_close)|
    it "interrupts a waiting write on a reset when #{name}" do
      reporting_reactor([]) do |task|
        written = []
        raised = []
        ended = Async::Promise.new
        body = lambda do |stream|
          around.call(-> { write_on(stream, written, raised) })
        ensure
          ended.resolve(true)
        end
        streaming_client(task, body, on_close: -> { on_close.call(ended) }, max_requests: 1) do |client, probe|
          stream = open_page(client)
          wait_for_stall(task, client, stream, written)
          cancel_page(client, stream)
          wait_until(task, "the end of the write") { !raised.empty? && !probe.finished.empty? }
          expect(raised).to eq([Async::Cancel])
          expect(probe.closes.size).to eq(1)
          expect_a_free_slot(task, client)
        end
      end
    end
  end

  {
    "close(grace:)" => ->(host, _client) { host.close(grace: 0.05) },
    "an abort" => ->(host, _client) { host.instance_variable_get(:@session).abort },
    "a lost connection" => ->(_host, client) { AsyncHelpers::INTERNAL.raw_close(client.raw) }
  }.each do |name, ending|
    it "interrupts a waiting write on #{name}" do
      reactor do |task|
        written = []
        raised = []
        body = ->(stream) { write_on(stream, written, raised) }
        streaming_client(task, body) do |client, probe, host|
          stream = open_page(client)
          wait_for_stall(task, client, stream, written)
          ending.call(host, client)
          wait_until(task, "the end of the body; raised #{raised}, probe #{probe}") do
            raised.any? && !probe.finished.empty? && !probe.closes.empty?
          end
          expect(raised.size).to eq(1)
          expect(probe.finished).to match([be_a(Exception)])
          expect(probe.closes.size).to eq(1)
        end
      end
    end
  end

  it "resets a response that waits 60 s for credit with CANCEL, and its write raises why" do
    reactor do |task|
      written = []
      raised = []
      clock = ConnectionPeer::FakeClock.new
      body = ->(stream) { write_on(stream, written, raised) }
      streaming_client(task, body, clock: clock) do |client, probe|
        stream = open_page(client)
        wait_for_stall(task, client, stream, written)
        clock.advance(59)
        ping_through(task, client, "credit59")
        expect(client.wire.resets).to eq({})
        clock.advance(1)
        wait_until(task, "CANCEL") { client.wire.resets[stream] }
        wait_until(task, "the end of the body") { raised.any? && !probe.closes.empty? }
        timeout = AsyncHelpers::INTERNAL::ResponseBodyTimeout
        expect([client.wire.resets[stream], raised]).to eq([KeepaliveClient::CANCEL, [timeout]])
        expect(probe.finished).to match([be_a(timeout)])
        expect(probe.closes.size).to eq(1)
      end
    end
  end

  {
    "leaves its stream open" => lambda { |stream|
      stream.write("part")
      raise "failed body"
    },
    "closes its stream on the way" => lambda { |stream|
      begin
        stream.write("part")
        raise "failed body"
      ensure
        stream.close
      end
    }
  }.each do |name, body|
    it "resets the stream when the body raises and #{name}" do
      reported = []
      reporting_reactor(reported) do |task|
        streaming_client(task, body, settings: {}) do |client, probe|
          stream = open_page(client)
          wait_until(task, "a reset") { client.wire.resets[stream] && !probe.closes.empty? }
          expect(client.wire.resets[stream]).to eq(Protocol::HTTP2::Error::INTERNAL_ERROR)
          expect(probe.finished.map(&:message)).to eq(["failed body"])
          expect(probe.closes.size).to eq(1)
        end
      end
      expect(reported.map(&:message)).to eq(["failed body"])
    end
  end

  it "closes the body of a HEAD response without running it" do
    reactor do |task|
      ran = []
      streaming_client(task, ->(_stream) { ran << true }) do |client, probe|
        open_page(client, method: "HEAD")
        wait_until(task, "the body's close") { !probe.closes.empty? && !probe.finished.empty? }
        ping_through(task, client, "answered")
        expect([ran, probe.closes, client.wire.resets]).to eq([[], [:closed], {}])
      end
    end
  end

  it "keeps the response open when the body returns, for a task that goes on writing" do
    reactor do |task|
      go_on = Async::Promise.new
      body = lambda do |stream|
        stream.write("first ")
        task.async do
          go_on.wait
          stream.write("second")
          stream.close
        end
      end
      streaming_client(task, body, settings: {}) do |client, probe|
        stream = open_page(client)
        wait_until(task, "the first chunk") { client.wire.data_bytes[stream] == 6 }
        ping_through(task, client, "returned")
        expect([probe.to_a.first(2), client.wire.resets]).to eq([[[], []], {}])
        go_on.resolve(true)
        wait_until(task, "the response's end") { !probe.closes.empty? }
        ping_through(task, client, "the end!")
        expect([client.wire.data_bytes[stream], probe.to_a.first(2)]).to eq([12, [[nil], [:closed]]])
      end
    end
  end

  it "makes a thread that writes wait, and ends its write when the client resets the stream" do
    reactor do |task|
      written = []
      raised = []
      thread = nil
      body = lambda do |stream|
        thread = Thread.new do
          write_on(stream, written, raised)
        rescue StandardError
          nil
        end
      end
      streaming_client(task, body) do |client, probe|
        stream = open_page(client)
        wait_for_stall(task, client, stream, written)
        cancel_page(client, stream)
        wait_until(task, "the end of the thread's write") { raised.any? && !probe.closes.empty? }
        expect(raised).to eq([Protocol::HTTP::Body::Writable::Closed])
      ensure
        thread&.kill&.join
      end
    end
  end
end
