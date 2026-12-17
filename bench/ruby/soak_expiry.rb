# frozen_string_literal: true

# Loaded only by soak_controls.rb after the Async wire fixtures.
RSpec.describe "Load soak retirement counters" do
  def with_held_body(method, counts)
    entered = Async::Promise.new
    release = Async::Promise.new
    body = Protocol::HTTP::Body::Buffered.wrap(["held"])
    body.define_singleton_method(method) do |*args|
      entered.resolve(true)
      release.wait
      super(*args)
    end
    fallback = ->(_) { Protocol::HTTP::Response[200, {}, body] }
    host = ConnectRPC::Async::Host.new(server: server, fallback: fallback).start
    session = Bench::LoadSoak::Probes.attach(host, counts)
    raw = IO::Endpoint.tcp("127.0.0.1", host.port).connect
    connection = Async::HTTP::Protocol::HTTP2.client(raw)
    connection.call(Protocol::HTTP::Request["GET", "/soak", {}, nil, scheme: "http", authority: "127.0.0.1"])
    entered.wait
    yield host, session, release
  ensure
    release&.resolve(true)
    connection&.close
    AsyncHelpers::INTERNAL.raw_close(raw) if raw
    host&.close(grace: 0)
  end

  { read: 0, close: 1 }.each do |method, closing|
    it "observes a fallback held in #{method} through grace expiry and cleanup" do
      reactor do
        counts = Bench::LoadSoak::Probes.current
        before = counts.dup
        with_held_body(method, counts) do |host|
          expect(counts["pending"]).to eq(1)
          expect(counts["closing"]).to eq(closing)
          expect(host.close(grace: 0.05)).to be(false)
          %w[drain expiry].each do |phase|
            expect(counts["pending_at_#{phase}"] - before["pending_at_#{phase}"]).to eq(1)
            expect(counts["closing_at_#{phase}"] - before["closing_at_#{phase}"]).to eq(closing)
          end
          expect(counts.values_at("pending", "closing")).to eq([0, 0])
          expect(counts["closed"]).to eq(before["closed"] + 1)
        end
      end
    end
  end

  it "waits for a warm-up close after END_STREAM before resetting the listener" do
    reactor do |task|
      counts = Hash.new(0)
      with_held_body(:close, counts) do |_host, session, release|
        reset = task.async { Bench::LoadSoak::Probes.reset_warmup(session, counts) }
        expect(reset).not_to be_finished
        expect(counts["pending"]).to eq(1)
        release.resolve(true)
        reset.wait
        expect(counts).to be_empty
      end
    end
  end
end

RSpec.describe "Load soak retry counters" do
  include ConnectResetPeer

  it "pairs the decision with the refused attempt across a switch" do
    probes = Bench::LoadSoak::Probes
    original = probes.current
    first = probes.current = Hash.new(0)
    with_reset_peer(refusing_second, wait_data: false) do |origin, _peer|
      call = ->(transport) { invoke(core_client(origin, transport), :unary, 0) }
      refused_alone(origin, call) do |run|
        goaway_handled(run)
        second = probes.current = Hash.new(0)
        run.gate.release.enqueue(true)
        expect(settled(run)).to eq(["reply"])
        expect(first.values_at("refused", "retry_decisions", "retry_heads")).to eq([1, 1, 0])
        expect(second.values_at("refused", "retry_decisions", "retry_heads")).to eq([0, 0, 1])
      end
    end
  ensure
    probes.current = original
  end
end
