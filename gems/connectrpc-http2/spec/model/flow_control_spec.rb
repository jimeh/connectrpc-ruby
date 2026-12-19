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

    it "takes the least of the windows, 16,384 bytes and what there is, and ends only with all of it" do
      peer, stream = sending(stream_window: 40_000)
      peer.settings(5 => 100_000)
      bytes = "x" * 30_000
      first = peer.model.commit_data(stream, bytes, end_stream: true)
      expect([first.length, first.end_stream?]).to eq([16_384, false])
      last = peer.model.commit_data(stream, bytes.byteslice(16_384..), end_stream: true)
      expect([last.length, last.end_stream?, stream.state]).to eq([13_616, true, :half_closed_local])
      expect(stream.send_window).to eq(10_000)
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
