# frozen_string_literal: true

module ModelHelpers
  def server(**) = ModelPeer.new(role: :server, **)
  def client(**) = ModelPeer.new(role: :client, **)
  def local(**) = ConnectRPC::HTTP2::Settings::DEFAULT.with(**)

  # Expects the connection to be failing with `code`, and its GOAWAY to be
  # the last frame.
  def expect_connection_error(peer, code, last_id: nil)
    expect([peer.model.state, peer.model.error&.code]).to eq([:failing, code])
    name, last, sent = peer.drain.last
    expect([name, sent]).to eq([:goaway, code])
    expect(last).to eq(last_id) if last_id
    expect(peer.events(:ended).size).to eq(1)
  end

  def expect_open(peer)
    expect([peer.model.state, peer.model.error]).to eq([:open, nil])
  end

  # Expects exactly these RST_STREAM frames among the ones now due.
  def expect_resets(peer, *resets)
    expect(peer.drain.select { |name, *| name == :rst_stream }.map { |_, *rest| rest }).to eq(resets)
  end
end

RSpec.configure { |config| config.include ModelHelpers }
