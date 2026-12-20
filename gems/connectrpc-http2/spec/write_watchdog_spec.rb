# frozen_string_literal: true

RSpec.describe ConnectRPC::HTTP2::WriteWatchdog do
  # `progress` is what the socket says it acknowledged, and did not send yet.
  def watch
    clock = ManualClock.new
    transport = Struct.new(:progress).new([0, 1])
    pending = 0
    reactor do |task|
      watchdog = described_class.new(transport, clock: clock, timeout: 5, pending: -> { pending })
      expired = false
      task.async(transient: true) do
        watchdog.wait
        expired = true
      end
      advance = lambda do |seconds|
        clock.advance(seconds)
        3.times { Async::Task.current.yield }
        expired
      end
      yield watchdog, advance, transport, ->(count) { pending = count }
    end
  end

  it "expires for a write without progress, whose first look is the baseline" do
    watch do |watchdog, advance, transport|
      transport.progress = [100, 1]
      watchdog.started
      expect([advance.call(4.9), advance.call(0.1)]).to eq([false, true])
    end
  end

  it "gives a write that progresses the same time again, if more is waiting" do
    watch do |watchdog, advance, transport|
      watchdog.started
      advance.call(0)
      3.times do |index|
        transport.progress = [index + 1, 1]
        expect(advance.call(5)).to be(false)
      end
      transport.progress = [10, 0]
      expect(advance.call(5)).to be(true)
    end
  end

  it "does not count the time between writes" do
    watch do |watchdog, advance|
      3.times do
        watchdog.started
        advance.call(4)
        watchdog.finished
        expect(advance.call(20)).to be(false)
      end
    end
  end

  it "expires for a queued control frame that nothing writes" do
    watch do |watchdog, advance, _, queue|
      queue.call(1)
      watchdog.queued
      expect([advance.call(4.9), advance.call(0.1)]).to eq([false, true])
    end
  end

  it "keeps the deadline of the oldest queued frame, not of one that was written" do
    watch do |watchdog, advance, _, queue|
      queue.call(1)
      watchdog.queued
      advance.call(3)
      queue.call(2)
      watchdog.queued
      queue.call(1)
      expect([advance.call(4), advance.call(1)]).to eq([false, true])
    end
  end

  it "waits with a queued frame for the write before it, and then starts again" do
    watch do |watchdog, advance, transport, queue|
      watchdog.started
      advance.call(0)
      queue.call(1)
      watchdog.queued
      transport.progress = [1, 1]
      expect([advance.call(5), advance.call(4)]).to eq([false, false])
      watchdog.finished
      expect([advance.call(4.9), advance.call(0.1)]).to eq([false, true])
    end
  end
end
