# frozen_string_literal: true

# Time that only moves when a spec moves it.
class ManualClock
  attr_reader :now
  # The seconds of every sleep so far.
  attr_reader :sleeps

  def initialize
    @now = 1_000.0
    @sleeps = []
    @sleeping = {}.compare_by_identity
  end

  # When each sleeper wakes up, in seconds from now.
  def pending = @sleeping.values.map { |time| time - @now }.sort

  def sleep(seconds)
    @sleeps << seconds
    condition = Async::Condition.new
    @sleeping[condition] = @now + seconds
    condition.wait while @now < @sleeping.fetch(condition)
  ensure
    @sleeping.delete(condition)
  end

  def advance(seconds)
    @now += seconds
    @sleeping.each_key(&:signal)
  end
end
