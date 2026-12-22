# frozen_string_literal: true

RSpec.describe ConnectRPC::HTTP2::WriteWatchdog do
  # `progress` is what the socket says it acknowledged, and did not send yet.
  # Bounds of 5 seconds, unless `limits` has others.
  def watch(**limits)
    clock = ManualClock.new
    transport = Struct.new(:progress).new([0, 1])
    pending = 0
    reactor do |task|
      watchdog = described_class.new(transport, clock: clock, pending: -> { pending },
                                                limits: ConnectRPC::HTTP2::Limits.new(frame_write_timeout: 5, **limits))
      expired = false
      watchdog.watches.each { |bound| task.async(transient: true) { expired = bound.wait } }
      advance = lambda do |seconds|
        clock.advance(seconds)
        3.times { Async::Task.current.yield }
        !!expired
      end
      yield watchdog, advance, transport, ->(count) { pending = count }
    end
  end

  it "expires for a write without progress, whose first look is the baseline" do
    watch do |watchdog, advance, transport|
      transport.progress = [100, 1]
      watchdog.started(control: false)
      expect([advance.call(4.9), advance.call(0.1)]).to eq([false, true])
    end
  end

  it "gives a write that progresses the same time again, if more is waiting" do
    watch do |watchdog, advance, transport|
      watchdog.started(control: false)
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
        watchdog.started(control: false)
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
      watchdog.started(control: false)
      advance.call(0)
      queue.call(1)
      watchdog.queued
      transport.progress = [1, 1]
      expect([advance.call(5), advance.call(4)]).to eq([false, false])
      watchdog.finished
      expect([advance.call(4.9), advance.call(0.1)]).to eq([false, true])
    end
  end

  # The writer asks `overdue` before it takes the next frame from the queue.
  describe "with a shorter bound for control frames" do
    it "expires for a queued frame at its own bound, unless a write that has one is running" do
      watch(control_timeout: 2) do |watchdog, advance, _, queue|
        queue.call(1)
        watchdog.queued
        expect([advance.call(1.9), watchdog.overdue, advance.call(0.1)]).to eq([false, nil, true])
      end
      watch(control_timeout: 2) do |watchdog, advance, _, queue|
        watchdog.started(control: false)
        advance.call(0)
        queue.call(1)
        watchdog.queued
        expect([advance.call(4.9), watchdog.overdue, advance.call(0.1)]).to eq([false, nil, true])
      end
    end

    it "does not wait out a write without a bound" do
      watch(frame_write_timeout: nil, control_timeout: 2) do |watchdog, advance, _, queue|
        watchdog.started(control: false)
        queue.call(1)
        watchdog.queued
        expect([advance.call(1.9), advance.call(0.1)]).to eq([false, true])
      end
    end

    it "starts the frames that waited for a late write again, from its end" do
      watch(control_timeout: 2) do |watchdog, advance, _, queue|
        watchdog.started(control: false)
        advance.call(0)
        queue.call(2)
        2.times { watchdog.queued }
        advance.call(4)
        watchdog.finished
        expect([watchdog.overdue, advance.call(1.9), watchdog.overdue]).to eq([nil, false, nil])
        # The first is written, and the second waits on.
        watchdog.started(control: true)
        watchdog.finished
        queue.call(1)
        expect(advance.call(0.1)).to be(true)
      end
    end

    it "keeps the next frame's own deadline if the write ends just as the oldest frame is due" do
      watch(control_timeout: 2) do |watchdog, advance, _, queue|
        watchdog.started(control: false)
        [1, 2].each do |count|
          queue.call(count)
          watchdog.queued
          advance.call(1)
        end
        watchdog.finished
        queue.call(1)
        expect([advance.call(0.9), advance.call(0.1)]).to eq([false, true])
      end
    end

    it "says at once that the next frame is out of time, though its watch has not run since" do
      watch(control_timeout: 2) do |watchdog, _, _, queue|
        clock = watchdog.watches.first.instance_variable_get(:@clock)
        queue.call(1)
        watchdog.queued
        clock.advance(2)
        expect(watchdog.overdue).to match(/control timeout/)
      end
    end

    it "bounds a control frame's own write apart from a stream's" do
      watch(control_write_timeout: 1, control_timeout: 2) do |watchdog, advance, _, queue|
        watchdog.started(control: false)
        expect(advance.call(3)).to be(false)
        watchdog.finished
        queue.call(1)
        watchdog.queued
        watchdog.started(control: true)
        expect([advance.call(0.9), advance.call(0.1)]).to eq([false, true])
      end
    end
  end

  describe "with a bound of zero" do
    # Fails a task that sleeps on and on without the clock moving.
    def count_sleeps(watchdog)
      sleeps = 0
      clock = watchdog.watches.first.instance_variable_get(:@clock)
      sleep = clock.method(:sleep)
      clock.define_singleton_method(:sleep) do |seconds|
        raise "Slept for #{seconds} s again" if (sleeps += 1) > 5

        sleep.call(seconds)
      end
      -> { sleeps }
    end

    it "sleeps until the longer write that a queued frame waits for is due" do
      watch(control_timeout: 0) do |watchdog, advance, _, queue|
        sleeps = count_sleeps(watchdog)
        watchdog.started(control: false)
        queue.call(1)
        watchdog.queued
        expect([advance.call(0), sleeps.call, advance.call(4.9), advance.call(0.1)]).to eq([false, 2, false, true])
      end
    end

    it "expires at once for a queued frame, or for a write, that nothing else delays" do
      watch(control_timeout: 0) do |watchdog, advance, _, queue|
        queue.call(1)
        watchdog.queued
        expect([watchdog.overdue, advance.call(0)]).to match([/control timeout/, true])
      end
      watch(frame_write_timeout: 0) do |watchdog, advance|
        watchdog.started(control: false)
        expect(advance.call(0)).to be(true)
      end
    end

    it "does not miss a control frame's own bound while a queued one waits for a longer write" do
      watch(control_timeout: 0, control_write_timeout: 0) do |watchdog, advance, _, queue|
        count_sleeps(watchdog)
        watchdog.started(control: false)
        queue.call(1)
        watchdog.queued
        expect(advance.call(1)).to be(false)
        watchdog.finished
        watchdog.started(control: true)
        expect(advance.call(0)).to be(true)
      end
    end
  end

  it "needs a task for each length of its bounds" do
    limits = ConnectRPC::HTTP2::Limits
    bounds = [limits.new, limits.new(control_timeout: 20), limits.new(control_timeout: 20, control_write_timeout: 0.1),
              limits.new(control_timeout: nil, control_write_timeout: nil), limits.new(frame_write_timeout: nil)]
    counts = bounds.map do |limits_given|
      described_class.new(nil, clock: ManualClock.new, limits: limits_given, pending: nil).watches.size
    end
    expect(counts).to eq([1, 2, 3, 1, 0])
  end
end
