# frozen_string_literal: true

require "objspace"

# What is decided when a control frame is queued, and what waits until it is
# published: the engine plan's publication table.
RSpec.describe ConnectRPC::HTTP2::Model::Connection, "publication" do
  codes = ConnectRPC::HTTP2::ErrorCode
  ok = ModelPeer::OK

  describe "RST_STREAM" do
    it "is dropped if the peer's own reset arrives first, and still settles" do
      peer = server
      stream = peer.headers(1)
      peer.model.reset(stream, codes::CANCEL)
      expect(peer.model.queued - peer.model.settled).to eq(1)
      peer.rst_stream(1, codes::NO_ERROR)
      expect([peer.drain, peer.model.queued - peer.model.settled]).to eq([[], 0])
      expect([stream.outcome.result, stream.outcome.code, stream.outcome.reset_written?])
        .to eq([:local_reset, codes::CANCEL, false])
    end

    it "is dropped in answer to late DATA too, if the reset arrives after the DATA" do
      peer = server
      stream = peer.headers(1, end_stream: true)
      peer.model.commit_headers(stream, ok, end_stream: true)
      peer.data(1, "late")
      peer.rst_stream(1)
      peer.data(1, "later")
      expect(peer.drain).to eq([])
    end

    it "is published in answer to DATA that came after the peer's reset" do
      peer = server
      peer.headers(1)
      peer.rst_stream(1)
      peer.data(1, "late")
      peer.rst_stream(1)
      expect(peer.drain).to eq([[:rst_stream, 1, codes::STREAM_CLOSED]])
    end

    it "is written only when complete says so" do
      peer = server
      stream = peer.headers(1)
      peer.model.reset(stream, codes::CANCEL)
      frame = peer.model.publish
      expect(stream.outcome.reset_written?).to be(false)
      peer.model.complete(frame)
      expect(stream.outcome.reset_written?).to be(true)
    end
  end

  describe "GOAWAY" do
    it "fixes the cutoff when queued, refuses later streams before it is written, and serves the others" do
      peer = server
      kept = peer.headers(3)
      expect([peer.model.cutoff, peer.model.goaway(codes::NO_ERROR, "bye")]).to eq([nil, 3])
      peer.headers(5)
      expect([peer.model.cutoff, peer.model.state, kept.state]).to eq([3, :draining, :open])
      expect(peer.model.goaway(codes::ENHANCE_YOUR_CALM, "")).to eq(3)
      expect(peer.drain).to eq([[:goaway, 3, 0, "bye"], [:rst_stream, 5, codes::REFUSED_STREAM],
                                [:goaway, 3, codes::ENHANCE_YOUR_CALM, ""]])
      peer.data(3, "x")
      expect(peer.events(:data)).to eq([[:data, 3, "x"]])
    end

    it "carries the lowest cutoff decided so far, also in a notice queued before it" do
      peer = server
      peer.headers(1)
      peer.model.goaway_notice("soon")
      expect([peer.model.cutoff, peer.model.state]).to eq([nil, :open])
      expect(peer.drain).to eq([[:goaway, 0x7fff_ffff, 0, "soon"]])
      expect(peer.headers(3).state).to eq(:open)

      peer.model.goaway_notice("again")
      peer.model.goaway
      expect(peer.drain).to eq([[:goaway, 3, 0, "again"], [:goaway, 3, 0, ""]])
    end

    it "never raises the cutoff in a later error" do
      peer = server
      peer.headers(1)
      peer.model.goaway
      peer.headers(3)
      peer.model.abort(codes::INTERNAL_ERROR, "broken")
      expect(peer.drain.last).to eq([:goaway, 1, codes::INTERNAL_ERROR, "broken"])
    end

    it "names the last stream that reached validation in an error" do
      peer = server(settings: local(max_concurrent_streams: 1))
      peer.headers(1)
      peer.headers(3)
      peer.window_update(0, 0)
      expect_connection_error(peer, codes::PROTOCOL_ERROR, last_id: 1)
      expect(peer.model.cutoff).to eq(1)

      peer = server(settings: local(max_header_list_size: 100))
      peer.headers(1, [%w[:method GET]])
      peer.headers(3, [["x-a", "v" * 90]])
      expect(peer.events(:reject).size).to eq(2)
      peer.window_update(0, 0)
      expect_connection_error(peer, codes::PROTOCOL_ERROR, last_id: 1)
    end

    it "is the last frame of a failing connection, after the ones already queued" do
      peer = server
      peer.ping("12345678")
      peer.model.abort(codes::ENHANCE_YOUR_CALM, "too_many_pings")
      peer.model.ping("87654321")
      peer.model.goaway
      peer.ping("ignored!")
      expect(peer.drain).to eq([[:ping_ack, "12345678"], [:goaway, 0, codes::ENHANCE_YOUR_CALM, "too_many_pings"]])
      expect([peer.model.state, peer.model.settled]).to eq([:failing, peer.model.queued])
    end

    it "has last stream id 0 from a client, whose reserved streams then cannot open" do
      peer = client
      peer.request
      reserved = peer.model.reserve
      expect(peer.model.goaway).to eq(0)
      expect([peer.model.reusable?, peer.model.available?, peer.model.state]).to eq([false, false, :draining])
      expect { peer.model.commit_headers(reserved, ModelPeer::REQUEST) }
        .to raise_error(ConnectRPC::HTTP2::UnavailableError)
      expect(peer.drain).to eq([[:goaway, 0, 0, ""]])
    end

    it "cuts debug data to what any peer accepts in a frame" do
      peer = server
      peer.model.goaway(codes::NO_ERROR, "é" * 10_000)
      frame = peer.model.publish
      expect([frame.length, frame.unpack.last.bytesize]).to eq([16_384, 16_376])
    end
  end

  describe "SETTINGS ACK" do
    it "applies windows, frame size and concurrency when the SETTINGS arrive" do
      peer = client
      stream = peer.request
      peer.settings(4 => 65_540, 5 => 20_000, 3 => 1)
      expect([stream.send_window, peer.model.available?]).to eq([65_540, false])
      expect(peer.model.peer_settings.to_h.slice(:initial_window_size, :max_frame_size, :max_concurrent_streams))
        .to eq(initial_window_size: 65_540, max_frame_size: 20_000, max_concurrent_streams: 1)
      expect(peer.drain).to eq([[:settings_ack]])
    end

    it "changes the HPACK encoder only when it is published, and answers each SETTINGS in order" do
      peer = server
      stream = peer.headers(1)
      peer.settings(1 => 0)
      before = peer.model.commit_headers(stream, [%w[:status 103], %w[x-indexed marker]])
      expect(before.payload.getbyte(0) & 0xe0).not_to eq(0x20)
      peer.describe(before)
      expect(peer.decoder.table).to include(%w[x-indexed marker])

      peer.ping("12345678")
      peer.settings
      expect(peer.drain).to eq([[:settings_ack], [:ping_ack, "12345678"], [:settings_ack]])
      after = peer.model.commit_headers(stream, [*ok, %w[x-indexed marker]])
      expect(after.payload.getbyte(0)).to eq(0x20)
      expect(peer.describe(after)).to eq([:headers, 1, [*ok, %w[x-indexed marker]], false])
      expect(peer.decoder.table).to eq([])
    end
  end

  describe "our SETTINGS" do
    it "expects one ACK for each that was published, and none before" do
      peer = server(handshake: false)
      peer.settings
      peer.settings_ack
      expect_connection_error(peer, codes::PROTOCOL_ERROR)

      peer = server
      peer.settings_ack
      expect_connection_error(peer, codes::PROTOCOL_ERROR)
    end

    it "accepts a larger window from publication, and enforces a smaller one from its ACK" do
      peer = server(settings: local(initial_window_size: 10))
      stream = peer.headers(1)
      peer.model.change_settings(local(initial_window_size: 30))
      expect(stream.receive_window).to eq(10)
      expect(peer.drain).to eq([[:settings, { 4 => 30 }]])
      expect(stream.receive_window).to eq(30)

      peer.model.change_settings(local(initial_window_size: 5))
      peer.drain
      peer.settings_ack
      expect(stream.receive_window).to eq(30)
      peer.data(1, "x" * 20)
      peer.settings_ack
      expect(stream.receive_window).to eq(-15)
      peer.data(1, "x")
      expect(stream.outcome.code).to eq(codes::FLOW_CONTROL_ERROR)
      expect(peer.headers(3).receive_window).to eq(5)
    end
  end

  describe "WINDOW_UPDATE for a stream" do
    it "takes the credit and raises the window when published, with what was added meanwhile" do
      peer = server
      stream = peer.headers(1)
      peer.data(1, "x" * 16_384)
      peer.drain
      peer.data(1, "x" * 10_000)
      peer.model.consume(stream, 16_383)
      peer.model.consume(stream, 101)
      expect(stream.receive_window).to eq(65_535 - 26_384)
      expect(peer.drain).to eq([[:window_update, 1, 16_484]])
      expect(stream.receive_window).to eq(65_535 - 26_384 + 16_484)
    end

    it "is dropped if the stream closed or the peer ended it while it was queued" do
      [->(peer) { peer.data(1, "", end_stream: true) }, ->(peer) { peer.rst_stream(1) }].each do |finish|
        peer = server
        stream = peer.headers(1)
        peer.data(1, "x" * 16_383)
        peer.drain
        peer.model.consume(stream, 16_383)
        expect(peer.model.queued - peer.model.settled).to eq(1)
        finish.call(peer)
        expect([peer.drain, peer.model.queued - peer.model.settled]).to eq([[], 0])
      end
    end
  end

  it "coalesces connection credit into one pending WINDOW_UPDATE that takes it when published" do
    peer = server
    stream = peer.headers(1)
    peer.data(1, "x" * 16_383)
    queued = peer.model.queued
    peer.data(1, "x" * 16_384)
    peer.data(1, "x")
    expect(peer.model.queued).to eq(queued)
    expect(peer.drain).to eq([[:window_update, 0, 32_768]])
    expect(stream.state).to eq(:open)
  end

  it "publishes PING and PING ACK in order and reports them" do
    peer = server
    peer.model.ping("engine!!")
    peer.ping("12345678")
    expect(peer.take_events).to eq([[:ping, "12345678"]])
    expect(peer.drain).to eq([[:ping, "engine!!"], [:ping_ack, "12345678"]])
    peer.ping("engine!!", ack: true)
    expect(peer.take_events).to eq([[:ping_acknowledged, "engine!!"]])
    expect { peer.model.ping("short") }.to raise_error(ArgumentError)
  end

  describe "a full queue" do
    it "fails the connection without a GOAWAY at the first frame over the limit" do
      peer = server(limits: ConnectRPC::HTTP2::Limits.new(control_frames: 3))
      stream = peer.headers(1)
      3.times { peer.ping("12345678") }
      expect_open(peer)
      peer.ping("12345678")
      expect([peer.model.state, peer.model.error.code, peer.model.cutoff])
        .to eq([:failing, codes::ENHANCE_YOUR_CALM, nil])
      expect(peer.model.publish).to be_nil
      expect(peer.model.settled).to eq(peer.model.queued)
      expect(stream.outcome.result).to eq(:connection_lost)
      expect(peer.events(:ended).size).to eq(1)
    end

    # The writer already has the frame, and still reports what became of it.
    %i[server client].each do |role|
      it "leaves open whether a #{role}'s reset in flight was written" do
        [[true, ->(peer, frame) { peer.model.complete(frame) }],
         [false, lambda do |peer, frame|
           peer.model.write_failed(frame, IOError.new("gone"))
           peer.model.settle_failed
         end]].each do |written, report|
          peer = public_send(role, limits: ConnectRPC::HTTP2::Limits.new(control_frames: 1))
          stream = role == :server ? peer.headers(1) : peer.request
          peer.model.reset(stream, codes::CANCEL)
          frame = peer.model.publish
          2.times { peer.ping("12345678") }
          expect([peer.model.state, peer.model.queued - peer.model.settled]).to eq([:failing, 1])
          report.call(peer, frame)
          expect([stream.outcome.reset_written?, peer.model.queued - peer.model.settled, peer.model.stream_count])
            .to eq([written, 0, 0])
        end
      end
    end

    it "keeps a stream that the failing reset itself closed consistent" do
      peer = server(limits: ConnectRPC::HTTP2::Limits.new(control_frames: 1))
      streams = [1, 3].map { |id| peer.headers(id) }
      peer.model.reset(streams.first, codes::CANCEL)
      peer.model.reset(streams.last, codes::CANCEL)
      expect(peer.events(:stream_closed)).to contain_exactly([:stream_closed, 1], [:stream_closed, 3])
      expect([peer.model.state, peer.model.stream_count]).to eq([:failing, 0])

      peer = client(limits: ConnectRPC::HTTP2::Limits.new(control_frames: 1))
      streams = [peer.request, peer.request]
      streams.each { |stream| peer.model.reset(stream, codes::CANCEL) }
      expect([peer.model.state, peer.model.stream_count, peer.model.settled]).to eq([:failing, 0, peer.model.queued])
    end
  end

  describe "a frame that the peer does not let us write" do
    large = [["x-large", "v" * 8_000]]
    table_sizes = Array.new(2_000) { |index| [1, index] }.flatten.pack("nN" * 2_000)
    # Each leaves one frame in the queue, or two, for what the peer sent.
    causes = {
      "SETTINGS ACK" => ->(peer, _) { peer.raw(0x4, 0, 0, table_sizes) },
      "PING ACK" => ->(peer, _) { peer.ping("12345678") },
      "reply to a rejected request" => ->(peer, id) { peer.headers(id, [%w[:method GET], *large], end_stream: true) },
      "reset of a rejected request" => ->(peer, id) { peer.headers(id, [%w[:method GET], *large]) },
      "reset of a stream" => lambda do |peer, id|
        peer.headers(id, [*ModelPeer::REQUEST, *large])
        peer.window_update(id, 0)
      end,
      "reset that answers late DATA" => lambda do |peer, id|
        peer.headers(id, [*ModelPeer::REQUEST, *large])
        peer.rst_stream(id)
        peer.data(id)
      end,
      "window update of a stream that closed" => lambda do |peer, id|
        stream = peer.headers(id, [*ModelPeer::REQUEST, *large])
        peer.data(id, "x" * 16_384)
        peer.model.consume(stream, 16_384)
        peer.rst_stream(id)
      end
    }

    def occupied
      3.times { GC.start }
      ObjectSpace.memsize_of_all
    end

    causes.each do |name, cause|
      it "keeps less than 2 KiB for a #{name}" do
        peer = server(limits: ConnectRPC::HTTP2::Limits.new(connection_window: 10_000_000))
        peer.drain
        peer.sink.handlers[:reject] = ->(_) { [%w[:status 431]] } if name.start_with?("reply")
        peer.sink.handlers[:stream_closed] = ->(stream) { peer.model.release(stream) }
        settle = lambda do |ids|
          ids.each { |id| cause.call(peer, (2 * id) + 1) }
          peer.sink.events.clear
          peer.streams.clear
        end
        settle.call(0...20)
        before = [peer.model.queued, occupied]
        settle.call(20...80)
        queued = peer.model.queued - before.first
        expect(queued).to be >= 60
        expect((occupied - before.last) / queued).to be < 2_048
      end
    end
  end

  it "counts settled entries when they complete, not when they are published" do
    peer = server
    2.times { peer.ping("12345678") }
    due = -> { peer.model.queued - peer.model.settled }
    expect(due.call).to eq(2)
    first = peer.model.publish
    second = peer.model.publish
    expect(due.call).to eq(2)
    peer.model.complete(first)
    peer.model.complete(first)
    expect(due.call).to eq(1)
    peer.model.complete(second)
    expect([due.call, peer.events(:queued).size]).to eq([0, 2])
  end
end
