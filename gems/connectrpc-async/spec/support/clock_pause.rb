# frozen_string_literal: true

# Pauses the process between two clock reads without letting real time pass.
# `Process.clock_gettime(CLOCK_MONOTONIC)` gets an offset, which moves the
# transports' clock, core's default deadline clock and Async's timers together,
# as a real pause does.
module ClockPause
  # What a pause leaves of the deadline.
  LEFT = 0.1
  CLOCKS = %i[default custom].freeze

  # Pauses just before the transport method it is armed for reads its remaining
  # time or its expiry, once. The checks that decide a call's outcome never
  # pause: a later clock there would hide a wait that ended early.
  class PausedDeadline < ConnectRPC::Deadline
    CHECKS = %w[expired? timeout_ms].freeze

    def initialize(timeout, advance:, **)
      super(timeout, **)
      @advance = advance
    end

    # `site` is the method that starts the wait. The block runs with the pause.
    def pause_in(site, &with)
      @paused = false
      @with = with
      @site = "##{site}"
    end

    def paused? = @paused

    def remaining
      pause
      super
    end

    def monotonic_expiry
      pause
      super
    end

    private

    def pause
      return unless @site && at_site?(caller_locations(2).map(&:label))

      @site = nil
      @paused = true
      @with&.call
      @advance.call(expires_at - clock.call - LEFT)
    end

    # Blocks are left out, since a child task's stack starts with its parent
    # method's block.
    def at_site?(labels)
      methods = labels.reject { |label| label.start_with?("block ") }
      methods.any? { |label| label.end_with?(@site) } && methods.none? { |label| label.end_with?(*CHECKS) }
    end
  end

  # A deadline on core's default clock, or on an application's own clock that
  # runs at the same rate.
  def pausable_deadline(kind, timeout = 5)
    options = kind == :custom ? { clock: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) } } : {}
    PausedDeadline.new(timeout, advance: method(:advance_clock), **options)
  end

  def advance_clock(seconds)
    offset = @clock_offset ||= [0.0].tap { |installed| install_clock_offset(installed) }
    offset[0] += seconds
  end

  def install_clock_offset(offset)
    allow(Process).to receive(:clock_gettime).and_wrap_original do |original, id, *unit|
      now = original.call(id, *unit)
      id == Process::CLOCK_MONOTONIC && unit.empty? ? now + offset.first : now
    end
  end

  # An application clock that stopped with `left` seconds before the deadline
  # and counts its reads.
  class StoppedClock
    attr_reader :reads, :deadline

    def initialize(left: 0.001)
      @reads = 0
      now = 0.0
      @deadline = ConnectRPC::Deadline.new(1, clock: lambda {
        @reads += 1
        now
      })
      now = 1 - left
    end
  end

  # The code of the ConnectRPC error that ends the block, and what is left of
  # the deadline then.
  def deadline_outcome(deadline)
    yield
    [nil, deadline.remaining]
  rescue ConnectRPC::Error => e
    [e.code, deadline.remaining]
  end

  def expect_deadline_exceeded(deadline, &)
    expect(deadline_outcome(deadline, &)).to eq(["deadline_exceeded", 0.0])
  end
end
