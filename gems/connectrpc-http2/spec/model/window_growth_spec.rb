# frozen_string_literal: true

# How receive windows grow: RFC 9113 sections 6.5.3 and 6.9.
RSpec.describe ConnectRPC::HTTP2::Model::Connection, "window growth" do
  codes = ConnectRPC::HTTP2::ErrorCode

  def growing(connection_window: 65_535, initial_window_size: 65_535)
    server(settings: local(initial_window_size: initial_window_size),
           limits: ConnectRPC::HTTP2::Limits.new(connection_window: connection_window))
  end

  # What the peer may send now, and what it is still to be given.
  def windows(peer)
    values = %i[@receive_window @receive_credit @granted_credit].map { |name| peer.model.instance_variable_get(name) }
    [values.first, values.drop(1).sum]
  end

  describe "#probe" do
    it "queues the credit that is due, and then the PING, which reports when it is written" do
      peer = growing
      peer.headers(1)
      peer.data(1, "x" * 10_000)
      written = false
      peer.model.probe("bandwid!") { written = true }
      # This credit came later, and is too little to be returned yet.
      peer.data(1, "x" * 5_000)
      expect([windows(peer), written]).to eq([[50_535, 15_000], false])
      expect(peer.write(peer.model.publish)).to eq([:window_update, 0, 10_000])
      expect([windows(peer), written]).to eq([[60_535, 5_000], false])
      expect(peer.write(peer.model.publish)).to eq([:ping, "bandwid!"])
      expect([written, peer.drain]).to eq([true, []])
    end

    it "queues no credit without any, or behind a WINDOW_UPDATE that takes it" do
      peer = growing
      peer.model.probe("bandwid!")
      expect(peer.drain).to eq([[:ping, "bandwid!"]])
      peer.headers(1)
      peer.data(1, "x" * 16_384)
      peer.model.probe("bandwid!")
      peer.data(1, "x" * 100)
      expect(peer.drain).to eq([[:window_update, 0, 16_484], [:ping, "bandwid!"]])
    end
  end

  describe "#grow_receive_windows" do
    it "raises a smaller connection window first, by the increase and the credit that is due" do
      peer = growing
      peer.headers(1)
      peer.data(1, "x" * 1_000)
      peer.model.grow_receive_windows(131_070)
      expect(peer.drain).to eq([[:window_update, 0, 66_535], [:settings, { 4 => 131_070 }]])
      expect(windows(peer)).to eq([131_070, 0])
      # A quarter of the window is now more.
      peer.data(1, "x" * 16_384)
      peer.data(1, "x" * 16_382)
      expect(peer.drain).to eq([])
      peer.data(1, "x")
      expect(peer.drain).to eq([[:window_update, 0, 32_767]])
    end

    it "leaves the credit that is due to a WINDOW_UPDATE that is queued already" do
      peer = growing
      peer.headers(1)
      peer.data(1, "x" * 16_384)
      peer.model.grow_receive_windows(131_070)
      expect(peer.drain).to eq([[:window_update, 0, 16_384], [:window_update, 0, 65_535],
                                [:settings, { 4 => 131_070 }]])
    end

    it "leaves a larger connection window as it is" do
      peer = growing(connection_window: 200_000)
      peer.model.grow_receive_windows(131_070)
      expect(peer.drain).to eq([[:settings, { 4 => 131_070 }]])
    end

    it "accepts what fits the new window once its SETTINGS are written, and returns stream credit at its quarter" do
      peer = growing(connection_window: 200_000, initial_window_size: 100)
      stream = peer.headers(1)
      late = peer.headers(3)
      peer.model.grow_receive_windows(400)
      expect([stream.receive_window, peer.model.settings.initial_window_size]).to eq([100, 100])
      peer.data(3, "x" * 101)
      expect(late.outcome.code).to eq(codes::FLOW_CONTROL_ERROR)
      expect(peer.drain).to eq([[:settings, { 4 => 400 }], [:rst_stream, 3, codes::FLOW_CONTROL_ERROR]])
      expect([stream.receive_window, peer.model.settings.initial_window_size]).to eq([400, 400])
      peer.data(1, "x" * 400)
      peer.model.consume(stream, 99)
      expect([stream.state, peer.drain]).to eq([:open, []])
      peer.model.consume(stream, 1)
      expect(peer.drain).to eq([[:window_update, 1, 100]])
    end
  end

  # The peer's own count: what it was given, less what it sent.
  it "gives back every byte once, and never more than the window, whatever overlaps" do
    random = Random.new(1)
    20.times do
      peer = growing
      peer.headers(1)
      target = given = 65_535
      send_data = lambda do
        given -= size = [random.rand(16_385), given].min
        peer.data(1, "x" * size)
      end
      write = lambda do
        name, id, credit = peer.write(peer.model.publish)
        given += credit if name == :window_update && id.zero?
      end
      grow = ->(window) { peer.model.grow_receive_windows(target = [window, 0x7fff_ffff].min) }
      actions = [send_data, send_data, write, write, -> { peer.model.probe("bandwid!") },
                 -> { grow[target + random.rand(200_000)] }]
      100.times do
        actions.sample(random: random).call
        expect([windows(peer).first, windows(peer).sum]).to eq([given, target])
      end
      grow[0x7fff_ffff]
      write.call while peer.model.queued?
      expect_open(peer)
      expect(given).to eq(0x7fff_ffff)
    end
  end
end
