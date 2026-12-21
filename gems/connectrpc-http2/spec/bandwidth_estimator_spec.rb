# frozen_string_literal: true

RSpec.describe ConnectRPC::HTTP2::BandwidthEstimator do
  let(:clock) { Struct.new(:now).new(0.0) }

  def estimator(limit: 16_777_216) = described_class.new(window: 65_536, limit: limit, clock: clock)

  # A sample of `bytes`, whose PING is answered after `round_trip` seconds.
  def sample(bandwidth, bytes, round_trip: 0.05)
    expect(bandwidth.starts_sample?(bytes)).to be(true)
    bandwidth.sent
    clock.now += round_trip
    bandwidth.answered(described_class::PING)
  end

  it "grows to twice what came in one round trip, if that is two thirds of the estimate" do
    bandwidth = estimator
    expect(sample(bandwidth, 43_000)).to be_nil
    expect(bandwidth.starts_sample?(16_384)).to be(true)
    3.times { expect(bandwidth.starts_sample?(16_384)).to be(false) }
    bandwidth.sent
    clock.now += 0.05
    expect([bandwidth.answered(described_class::PING), bandwidth.estimate]).to eq([131_072, 131_072])
  end

  it "grows only for the highest bandwidth so far" do
    bandwidth = estimator
    expect(sample(bandwidth, 65_536, round_trip: 0.01)).to eq(131_072)
    expect(sample(bandwidth, 100_000, round_trip: 1.0)).to be_nil
    expect(bandwidth.estimate).to eq(131_072)
  end

  it "stops at the limit, where no sample starts any more" do
    bandwidth = estimator(limit: 100_000)
    expect(sample(bandwidth, 65_536)).to eq(100_000)
    expect(bandwidth.starts_sample?(65_536)).to be(false)
  end

  # Empty DATA needs no credit, so it can come to a window of zero.
  it "reports growth only when the estimate rises" do
    bandwidth = described_class.new(window: 0, limit: 100, clock: clock)
    expect([sample(bandwidth, 0), bandwidth.estimate]).to eq([nil, 0])
    expect([sample(bandwidth, 10), sample(bandwidth, 0), bandwidth.estimate]).to eq([20, nil, 20])
  end

  it "takes one answer for each PING, which comes after its write" do
    bandwidth = estimator
    ping = described_class::PING
    expect(bandwidth.answered(ping)).to be_nil
    bandwidth.starts_sample?(65_536)
    expect(bandwidth.answered(ping)).to be_nil
    bandwidth.sent
    clock.now += 0.05
    expect(%w[another!].push(ping, ping).map { |payload| bandwidth.answered(payload) }).to eq([nil, 131_072, nil])
    expect(bandwidth.starts_sample?(1)).to be(true)
  end
end
