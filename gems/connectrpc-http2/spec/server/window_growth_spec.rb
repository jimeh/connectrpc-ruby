# frozen_string_literal: true

RSpec.describe ConnectRPC::HTTP2::ServerConnection, "window growth" do
  ping = ConnectRPC::HTTP2::BandwidthEstimator::PING
  window = 65_535

  # Fills the stream's window, and returns what the server sent up to the answer
  # to a PING after it.
  def fill(pair, bytes = 65_535)
    pair.peer.together do
      (bytes / 16_384).times { pair.peer.data(1, "x" * 16_384) }
      pair.peer.data(1, "x" * (bytes % 16_384))
      pair.peer.ping("filled!!")
    end
    pair.peer.take(:ping_ack)
  end

  it "does not happen by default, nor with a limit that is no larger than the window" do
    [{}, { receive_window_limit: window }, { receive_window_limit: 1 }].each do |limits|
      reactor do
        pair = connect(limits: limits)
        open_stream(pair)
        expect(fill(pair).map(&:first).uniq).to eq(%i[window_update ping_ack])
      end
    end
  end

  it "doubles the windows for a peer that fills them within a round trip, up to the limit" do
    clock = ManualClock.new
    events = RuntimeHelpers::Events.new
    reactor do
      pair = connect(clock: clock, observer: events,
                     limits: { receive_window_limit: 2 * window, connection_window: 100_000 })
      stream = open_stream(pair)
      frames = fill(pair)
      # The credit of the first DATA goes before the PING that measures.
      expect(frames.first(2)).to eq([[:window_update, 0, 16_384], [:ping, ping]])
      clock.advance(0.05)
      pair.peer.ping(ping, ack: true)
      *credit, settings = pair.peer.take(:settings)
      expect(settings).to eq([:settings, { 4 => 2 * window }])
      given = (frames + credit).sum { |name, _, bytes| name == :window_update ? bytes : 0 }
      expect(100_000 - window + given).to eq(2 * window)
      expect(events.named(:ping_acknowledged)).to eq([[:ping_acknowledged, ping]])

      # The open stream has the increase, and at the limit nothing is measured.
      pair.peer.settings_ack
      expect(fill(pair).map(&:first)).not_to include(:ping, :settings, :rst_stream)
      content = 0
      content += stream.read.bytesize while content < 2 * window
      expect([content, pair.connection.error]).to eq([2 * window, nil])
    end
  end

  it "measures from when the PING is written, so an answer before that means nothing" do
    clock = ManualClock.new
    events = RuntimeHelpers::Events.new
    reactor do
      pair = connect(clock: clock, observer: events, buffer: 16_384, peer_settings: { 4 => 1_000_000 },
                     limits: { receive_window_limit: 2 * window, frame_write_timeout: nil })
      open_windows(pair)
      stream = open_stream(pair)
      block_writer(pair, stream)
      3.times { pair.peer.data(1, "x" * 16_384) }
      pair.peer.ping(ping, ack: true)
      pair.peer.data(1, "x" * 16_383)
      pair.peer.ping("filled!!")
      # The server has the answer while its own PING still waits to be written.
      eventually("the PING after the early answer") { events.named(:ping_received).any? }
      expect(pair.peer.take(:ping).last).to eq([:ping, ping])
      clock.advance(0.05)
      expect(pair.peer.take(:ping_ack).map(&:first)).not_to include(:settings)
      pair.peer.ping(ping, ack: true)
      expect(pair.peer.take_last(:settings)).to eq([:settings, { 4 => 2 * window }])
    end
  end
end
