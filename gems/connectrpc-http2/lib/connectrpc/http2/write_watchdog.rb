# frozen_string_literal: true

module ConnectRPC
  module HTTP2
    # Bounds how long a frame may take to reach the socket. Internal.
    #
    # There are up to three bounds: for writing one frame of a stream, for writing
    # one control frame, and for a control frame from when it was queued. Starting
    # or finishing a write, or queueing a frame, only sets a deadline. The tasks
    # that run `watches` serve the connection for its lifetime. Bounds of the same
    # length share one, because a task that sleeps can miss only a deadline that
    # is set later and is due earlier. A bound of zero has its own: its task can
    # sleep until a write ends, and would miss any other.
    class WriteWatchdog
      # Watches bounds of the same length. One task calls `wait`.
      class Watch
        def initialize(clock, bounds)
          @clock = clock
          @bounds = bounds
          @timeout = bounds.first.timeout
          @wake = ::Async::Condition.new
          bounds.each { |bound| bound.watch = self }
        end

        # A deadline was set.
        def wake = @wake.signal

        # Returns what to say about it once a deadline passed.
        def wait
          loop do
            @wake.wait until (due = @bounds.filter_map(&:due).min)
            left = due - @clock.now
            # Once a frame that waited past its bound is written, the next one
            # can be due before it, but not sooner than a whole bound from then.
            # With a bound of zero, the writer finds that one `overdue`.
            next @clock.sleep(@timeout.zero? ? left : [left, @timeout].min) if left.positive?

            expired = @bounds.find(&:expired?) and return expired.message
          end
        end
      end

      # The writes of one kind of frame, of which only one runs at a time.
      #
      # A write past its deadline gets the same time again if the peer
      # acknowledged bytes since the last look while more were waiting. It fails
      # one to two bounds after the peer stopped reading.
      class Writes
        attr_reader :timeout
        attr_writer :watch

        def initialize(transport, clock, timeout)
          @transport = transport
          @clock = clock
          @timeout = timeout
          @deadline = @acknowledged = nil
          @seen = true
        end

        def message = "A frame was not written within the frame write timeout"

        def started
          @seen = false
          @deadline = @clock.now + @timeout
          @watch.wake
        end

        def finished = @deadline = nil

        def due
          # The first look at a write is what the next one compares with.
          renew if @deadline && !@seen
          @seen = true
          @deadline
        end

        # Seconds until the write that is running is out of time.
        def remaining
          return unless @deadline

          renew if @deadline <= @clock.now
          @deadline - @clock.now
        end

        def expired? = !@deadline.nil? && !remaining.positive?

        private

        def renew
          acknowledged, unsent = @transport.progress
          previous = @acknowledged
          @acknowledged = acknowledged
          return unless previous && acknowledged && acknowledged > previous && unsent.positive?

          @deadline = @clock.now + @timeout
        end
      end

      # The control frames that are not written yet. Only the oldest one's
      # deadline counts, as the others wait for it.
      #
      # While a write that has a bound of its own is running, that one counts
      # instead. If it ends late, the frames that waited for it start again.
      class Queue
        attr_reader :timeout
        attr_writer :watch

        # `pending` returns how many frames are unwritten, and `running` the
        # Writes of the one that is being written, if it has a bound.
        def initialize(clock, timeout, pending, running)
          @clock = clock
          @timeout = timeout
          @pending = pending
          @running = running
          @queued = []
          @restarted = @extended = nil
        end

        def message = "A control frame was not written within the control timeout"

        def queued
          @queued << (@clock.now + @timeout)
          @watch.wake
        end

        # A write with a bound of its own ended.
        def write_finished
          return if @queued.empty?

          own = oldest or return
          now = @clock.now
          @restarted = now + @timeout if now > own
        end

        # When to look next. While the oldest frame waits out a write, that is
        # also the next deadline of another one: it counts if the write ends in
        # time after all.
        def due
          last = deadline or return
          return last unless @extended

          now = @clock.now
          [last, @queued.find { |queued| queued > now }].compact.min
        end

        def expired?
          now = @clock.now
          return false unless (last = deadline) && last <= now

          left = @running.call&.remaining
          return true unless left&.positive?

          @extended = now + left
          false
        end

        private

        # When the oldest frame is out of time.
        def deadline
          own = oldest or return
          @extended ? [own, @extended].max : own
        end

        # The same without the write that it waits out.
        def oldest
          while @queued.size > @pending.call
            @queued.shift
            @extended = nil
          end
          own = @queued.first or return

          @restarted ? [own, @restarted].max : own
        end
      end
      private_constant :Watch, :Writes, :Queue

      # What the connection's tasks have to `wait` for, one each.
      attr_reader :watches

      # `pending` returns how many control frames are unwritten.
      def initialize(transport, clock:, limits:, pending:)
        @frames, @controls = [limits.frame_write_timeout, limits.control_write_timeout].map do |timeout|
          Writes.new(transport, clock, timeout) if timeout
        end
        @running = nil
        timeout = limits.control_timeout
        @queue = Queue.new(clock, timeout, pending, -> { @running }) if timeout
        bounds = [@frames, @controls, @queue].compact
        @watches = share(bounds).map { |group| Watch.new(clock, group) }
      end

      # A control frame was queued.
      def queued = @queue&.queued

      # A frame is about to be written.
      def started(control:)
        @running = control ? @controls : @frames
        @running&.started
      end

      # It was written, or failed to be. A control frame still counts as pending.
      def finished
        return unless @running

        @running.finished
        @running = nil
        @queue&.write_finished
      end

      # What to say about it if the next control frame is out of time already.
      # Its Watch may not have run since.
      def overdue = (@queue.message if @queue&.expired?)

      private

      # The groups of bounds that share a Watch.
      def share(bounds) = bounds.group_by { |bound| bound.timeout.zero? ? bound : bound.timeout }.values
    end
  end
end
