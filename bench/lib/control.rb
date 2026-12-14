# frozen_string_literal: true

require "json"

module Bench
  def self.now = Process.clock_gettime(Process::CLOCK_MONOTONIC, :nanosecond)

  def self.sleep_until(deadline)
    remaining = deadline - now
    sleep(remaining / 1e9) if remaining.positive?
  end

  # Window boundaries as absolute CLOCK_MONOTONIC nanoseconds, the clock
  # bench/peer reads with clock_gettime, classified on half-open intervals.
  Schedule = Data.define(:warmup_start, :window_start, :window_end) do
    def self.from(command)
      new(warmup_start: Integer(command.fetch("warmup_start")), window_start: Integer(command.fetch("window_start")),
          window_end: Integer(command.fetch("window_end")))
    end

    def phase(at)
      if at < warmup_start then :before
      elsif at < window_start then :warmup
      elsif at < window_end then :window
      else :after
      end
    end

    def in_window?(at) = at >= window_start && at < window_end
    def window_seconds = (window_end - window_start) / 1e9
  end

  # The side half of the control protocol (bench/peer/control.go has the Go
  # half): one JSON command per line on stdin, one JSON event per line on
  # stdout. Stray writes to $stdout go to stderr, so only events reach the
  # supervisor.
  class Control
    def self.attach
      output = $stdout.dup
      $stdout.reopen($stderr)
      new($stdin, output)
    end

    def initialize(input, output)
      @input = input
      @output = output
      @lock = Mutex.new
    end

    def each_command
      while (line = @input.gets)
        yield JSON.parse(line)
      end
    end

    def emit(event) = output_raw("#{JSON.generate(event)}\n")

    # Writes text as it is; the self-test's stub sides use it to plant
    # protocol faults.
    def output_raw(text)
      @lock.synchronize do
        @output.write(text)
        @output.flush
      end
    end
  end
end
