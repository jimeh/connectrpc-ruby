# frozen_string_literal: true

# RFC 9113 sections 5.2, 6.5 and 6.9, in both directions.
RSpec.describe ConnectRPC::HTTP2::Model::Connection, "flow control" do
  codes = ConnectRPC::HTTP2::ErrorCode
  limits = ConnectRPC::HTTP2::Limits

  describe "sending" do
    # A server stream that can send content, with the peer's windows.
    def sending(stream_window: 65_535, **)
      peer = server(**)
      peer.settings(4 => stream_window)
      stream = peer.headers(1)
      peer.model.commit_headers(stream, ModelPeer::OK)
      peer.drain
      [peer, stream]
    end

    it "takes the least of the windows, the frame size and what there is, and ends only with all of it" do
      peer, stream = sending(stream_window: 40_000)
      bytes = ("a" * 16_384) + ("b" * 13_616)
      first = peer.model.commit_data(stream, bytes, end_stream: true)
      expect(peer.describe(first)).to eq([:data, 1, "a" * 16_384, false])
      last = peer.model.commit_data(stream, bytes, 16_384, end_stream: true)
      expect(peer.describe(last)).to eq([:data, 1, "b" * 13_616, true])
      expect([stream.state, stream.send_window]).to eq([:half_closed_local, 10_000])
    end

    it "checks what is left from the offset on against the content-length" do
      peer = server
      peer.model.commit_headers(stream = peer.headers(1), [*ModelPeer::OK, %w[content-length 20000]])
      commit = ->(bytes, offset) { peer.model.commit_data(stream, bytes, offset, end_stream: true) }
      bytes = "x" * 20_000
      expect(commit.call(bytes, 0).length).to eq(16_384)
      error = [ConnectRPC::HTTP2::StateError, /content-length/]
      expect { commit.call(bytes, 16_383) }.to raise_error(*error)
      expect { commit.call(bytes, 16_385) }.to raise_error(*error)
      expect(peer.describe(commit.call(bytes, 16_384))).to eq([:data, 1, "x" * 3616, true])
    end

    it "refuses an offset past the end" do
      peer, stream = sending
      [true, false].each do |ended|
        expect { peer.model.commit_data(stream, "abc", 4, end_stream: ended) }.to raise_error(ArgumentError)
      end
      expect(stream.state).to eq(:open)
    end

    it "follows the peer's last frame size, up to 256 KiB" do
      peer, stream = sending(stream_window: 0x7fff_ffff)
      peer.window_update(0, 0x7fff_ffff - 65_535)
      bytes = "x" * 1_000_000
      commit = -> { peer.model.commit_data(stream, bytes, end_stream: true).length }
      sizes = [16_385, 262_143, 262_144, 262_145, 16_777_215, 16_384].map do |size|
        peer.settings(5 => size)
        commit.call
      end
      expect(sizes).to eq([16_385, 262_143, 262_144, 262_144, 262_144, 16_384])
    end

    it "returns nil without credit on the stream, until the peer returns some" do
      peer, stream = sending(stream_window: 5)
      expect(peer.describe(peer.model.commit_data(stream, "1234567",
                                                  end_stream: true))).to eq([:data, 1, "12345", false])
      expect([peer.model.commit_data(stream, "67", end_stream: true),
              peer.model.send_credit?(stream)]).to eq([nil, false])
      peer.take_events
      peer.window_update(1, 1)
      expect([peer.events(:writable).size, peer.model.send_credit?(stream)]).to eq([1, true])
      expect(peer.describe(peer.model.commit_data(stream, "67", end_stream: true))).to eq([:data, 1, "6", false])
      # END_STREAM alone needs no credit.
      expect(peer.describe(peer.model.commit_data(stream, "", end_stream: true))).to eq([:data, 1, "", true])
    end

    it "shares the connection window among streams" do
      peer, stream = sending(stream_window: 100_000)
      other = peer.headers(3)
      peer.model.commit_headers(other, ModelPeer::OK)
      sent = 0
      while (frame = peer.model.commit_data(stream, "x" * 20_000))
        sent += frame.length
      end
      expect(sent).to eq(65_535)
      expect([peer.model.commit_data(other, "x"), peer.model.send_credit?(other)]).to eq([nil, false])
      peer.window_update(0, 3)
      expect(peer.describe(peer.model.commit_data(other, "abcd"))).to eq([:data, 3, "abc", false])
    end

    it "applies a changed SETTINGS_INITIAL_WINDOW_SIZE by difference, below zero if need be (section 6.9.2)" do
      peer, stream = sending(stream_window: 100)
      peer.model.commit_data(stream, "x" * 80)
      peer.settings(4 => 30)
      expect([stream.send_window, peer.model.send_credit?(stream)]).to eq([-50, false])
      expect(peer.model.commit_data(stream, "x")).to be_nil
      peer.window_update(1, 50)
      expect(peer.model.commit_data(stream, "x")).to be_nil
      peer.settings(4 => 31)
      expect(peer.describe(peer.model.commit_data(stream, "xy"))).to eq([:data, 1, "x", false])
      expect(peer.headers(3).send_window).to eq(31)
    end

    describe "several SETTINGS_INITIAL_WINDOW_SIZE in one frame" do
      max = 0x7fff_ffff

      # The peer raised the window of stream 1 by 10, and spent 20 of stream 3.
      def send_settings(*pairs)
        peer, spent = sending
        peer.window_update(1, 10)
        peer.model.commit_headers(other = peer.headers(3), ModelPeer::OK)
        peer.model.commit_data(other, "x" * 20)
        peer.raw(0x4, 0, 0, pairs.flatten.pack("nN" * pairs.size))
        [peer, spent, other]
      end

      it "leaves only the last, also after ones that take a window to its limit and below zero" do
        peer, *streams = send_settings([4, max - 10], [4, 0], [4, max - 10], [4, 100])
        expect_open(peer)
        expect(streams.map(&:send_window)).to eq([110, 80])
        expect(peer.model.peer_settings.initial_window_size).to eq(100)
      end

      {
        "a value that overflows a window before a smaller one" => [[4, max - 9], [4, 100]],
        "an overflow before another invalid value" => [[4, max], [5, 1]],
        "a value over 2^31-1" => [[4, 100], [4, max + 1], [5, 1]]
      }.each do |name, pairs|
        it "ends the connection with FLOW_CONTROL_ERROR for #{name}" do
          expect_connection_error(send_settings(*pairs).first, codes::FLOW_CONTROL_ERROR)
        end
      end

      it "reports another invalid value that comes before an overflow" do
        peer, = send_settings([4, 100], [5, 1], [4, max])
        expect_connection_error(peer, codes::PROTOCOL_ERROR)
        expect(peer.model.peer_settings.initial_window_size).to eq(100)
      end
    end
  end

  describe "receiving" do
    it "accepts DATA up to the stream window, padding included, and resets the stream over it" do
      peer = server(settings: local(initial_window_size: 100))
      stream = peer.headers(1)
      peer.data(1, "x" * 89, padding: 10)
      expect([stream.state, stream.receive_window]).to eq([:open, 0])
      peer.data(1)
      expect(stream.state).to eq(:open)
      peer.data(1, "", padding: 0)
      expect(stream.outcome.code).to eq(codes::FLOW_CONTROL_ERROR)
      expect_resets(peer, [1, codes::FLOW_CONTROL_ERROR])
      expect_open(peer)
    end

    it "fails the connection for DATA over the connection window, before it looks at the stream" do
      peer = server(settings: local(initial_window_size: 1_000_000))
      peer.headers(1)
      3.times { peer.data(1, "x" * 16_384) }
      peer.data(1, "x" * 16_383)
      expect_open(peer)
      peer.data(1, "", padding: 0)
      expect_connection_error(peer, codes::FLOW_CONTROL_ERROR)
    end

    it "enforces the larger RFC window until the peer acknowledged a smaller one" do
      peer = server(settings: local(initial_window_size: 10), handshake: false)
      peer.drain
      peer.settings
      stream = peer.headers(1)
      peer.data(1, "x" * 100)
      expect([stream.state, stream.receive_window]).to eq([:open, 65_435])
      peer.settings_ack
      expect(stream.receive_window).to eq(-90)
      peer.model.consume(stream, 100)
      expect(peer.drain).to eq([[:settings_ack], [:window_update, 1, 100]])
      expect(stream.receive_window).to eq(10)
    end

    it "accepts empty DATA while the stream window is negative (section 6.9.1)" do
      peer = server(settings: local(initial_window_size: 100))
      stream = peer.headers(1)
      peer.data(1, "x" * 50)
      peer.model.change_settings(local(initial_window_size: 10))
      peer.drain
      peer.settings_ack
      expect(stream.receive_window).to eq(-40)
      peer.data(1)
      peer.data(1, "", end_stream: true)
      expect([stream.state, stream.outcome.code]).to eq([:half_closed_remote, nil])
    end

    it "returns stream credit at a quarter of the window, once the application took it" do
      peer = server(settings: local(initial_window_size: 400))
      stream = peer.headers(1)
      peer.data(1, "x" * 200)
      expect(peer.drain).to eq([])
      peer.model.consume(stream, 99)
      expect(peer.drain).to eq([])
      peer.model.consume(stream, 1)
      expect(peer.drain).to eq([[:window_update, 1, 100]])
      expect { peer.model.consume(stream, 101) }.to raise_error(ArgumentError)
      expect { peer.model.consume(stream, -1) }.to raise_error(ArgumentError)
      peer.model.consume(stream, 100)
      expect(peer.drain).to eq([[:window_update, 1, 100]])
      expect(stream.receive_window).to eq(400)
    end

    describe "an acknowledged smaller window" do
      # A stream that received `received` bytes of a window of 400, of which
      # the application took `consumed`.
      def receiving(received, consumed, **)
        peer = server(settings: local(initial_window_size: 400), **)
        stream = peer.headers(1)
        peer.data(1, "x" * received)
        peer.model.consume(stream, consumed)
        [peer, stream]
      end

      def change(peer, *windows)
        windows.each { |window| peer.model.change_settings(local(initial_window_size: window)) }
        peer.drain
      end

      it "returns credit that was too little for the larger one" do
        peer, stream = receiving(50, 50)
        change(peer, 50)
        expect([peer.drain, stream.receive_window]).to eq([[], 350])
        peer.settings_ack
        expect([peer.drain, stream.receive_window]).to eq([[[:window_update, 1, 50]], 50])
      end

      it "returns it once, whichever of several acknowledged SETTINGS lowers the window" do
        { [100, 50] => [[[:window_update, 1, 50]], 50], [300, 60, 50] => [[[:window_update, 1, 50]], 50],
          [50, 400] => [[], 350], [50, 400, 50] => [[[:window_update, 1, 50]], 50] }.each do |windows, expected|
          peer, stream = receiving(50, 50)
          change(peer, *windows)
          windows.each { peer.settings_ack }
          expect([windows, peer.drain, stream.receive_window]).to eq([windows, *expected])
        end
      end

      it "returns it as soon as one ACK lowers the window" do
        peer, stream = receiving(50, 50)
        change(peer, 50, 30)
        peer.settings_ack
        expect([peer.drain, stream.receive_window]).to eq([[[:window_update, 1, 50]], 50])
        peer.settings_ack
        expect([peer.drain, stream.receive_window]).to eq([[], 30])
      end

      it "returns what was consumed of a negative window, and the rest when it is consumed" do
        peer, stream = receiving(90, 50)
        change(peer, 30)
        peer.settings_ack
        expect([stream.receive_window, peer.drain, stream.receive_window]).to eq([-60, [[:window_update, 1, 50]], -10])
        peer.model.consume(stream, 40)
        expect([peer.drain, stream.receive_window]).to eq([[[:window_update, 1, 40]], 30])
      end

      it "adds no second WINDOW_UPDATE to one that is queued, and none for a stream the peer ended" do
        peer, stream = receiving(100, 99)
        change(peer, 50)
        peer.model.consume(stream, 1)
        peer.settings_ack
        expect([peer.drain, stream.receive_window]).to eq([[[:window_update, 1, 100]], 50])

        peer, = receiving(50, 50)
        peer.data(1, "", end_stream: true)
        change(peer, 50)
        peer.settings_ack
        expect(peer.drain).to eq([])
      end

      it "fails once if the credit of many streams overflows the queue" do
        peer, = receiving(50, 50, limits: limits.new(control_frames: 2))
        (3..9).step(2) do |id|
          stream = peer.headers(id)
          peer.data(id, "x" * 50)
          peer.model.consume(stream, 50)
        end
        change(peer, 50)
        peer.take_events
        peer.settings_ack
        expect([peer.model.state, peer.model.error&.code]).to eq([:failing, codes::ENHANCE_YOUR_CALM])
        expect(peer.take_events.map(&:first)).to eq([*[:stream_closed] * 5, :ended])
      end
    end

    it "returns the credit of padding without the application" do
      peer = server(settings: local(initial_window_size: 400))
      peer.headers(1)
      peer.data(1, "", padding: 49)
      expect(peer.drain).to eq([])
      peer.data(1, "", padding: 49)
      expect(peer.drain).to eq([[:window_update, 1, 100]])
      expect(peer.events(:data)).to eq([])
    end

    it "returns unread and future content after discard, and reports none of it" do
      peer = server(settings: local(initial_window_size: 400))
      stream = peer.headers(1)
      peer.data(1, "x" * 120)
      peer.take_events
      peer.model.discard(stream)
      expect(peer.drain).to eq([[:window_update, 1, 120]])
      peer.data(1, "x" * 110)
      expect(peer.drain).to eq([[:window_update, 1, 110]])
      # The reader may still hold content from before.
      peer.model.consume(stream, 120)
      expect(peer.drain).to eq([])
      peer.data(1, "", end_stream: true)
      expect(peer.take_events).to eq([[:remote_ended, 1]])
    end

    it "sends no stream credit once the peer ended the stream" do
      peer = server(settings: local(initial_window_size: 400))
      stream = peer.headers(1)
      peer.data(1, "x" * 200, end_stream: true)
      peer.model.consume(stream, 200)
      expect(peer.drain).to eq([])
    end

    it "raises the connection window at the start, and returns its credit on receipt at a quarter" do
      peer = server(limits: limits.new(connection_window: 200_000), handshake: false)
      expect(peer.drain).to eq([[:settings, { 3 => 100, 6 => 65_536 }], [:window_update, 0, 134_465]])
      peer.settings
      peer.drain
      peer.headers(1)
      3.times { peer.data(1, "x" * 16_384) }
      expect(peer.drain).to eq([])
      peer.data(1, "x" * 848)
      expect(peer.drain).to eq([[:window_update, 0, 50_000]])
    end

    it "returns connection credit for DATA that resets its stream" do
      peer = server(settings: local(initial_window_size: 10))
      peer.headers(1)
      peer.data(1, "x" * 16_384)
      expect(peer.drain).to eq([[:rst_stream, 1, codes::FLOW_CONTROL_ERROR], [:window_update, 0, 16_384]])
    end
  end
end
