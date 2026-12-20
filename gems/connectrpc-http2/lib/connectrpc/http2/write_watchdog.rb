# frozen_string_literal: true

module ConnectRPC
  module HTTP2
    # Bounds how long a frame may take to reach the socket. Internal.
    #
    # One task serves a connection for its lifetime, and starting or finishing a
    # write only sets a deadline. A write past its deadline gets another
    # `timeout` if the peer acknowledged bytes since the last look while more
    # were waiting. It fails one to two timeouts after the peer stopped reading.
    #
    # A queued control frame has the same time from when it was queued. While
    # another frame is being written, only that one's deadline counts. Once such
    # a write ends late, the frames that waited for it start again.
    class WriteWatchdog
      # `pending` returns how many control frames are unwritten.
      def initialize(transport, clock:, timeout:, pending:)
        @transport = transport
        @clock = clock
        @timeout = timeout
        @pending = pending
        @wake = ::Async::Condition.new
        @queued = []
        @restarted = @deadline = @acknowledged = nil
        @serial = 0
      end

      # A control frame was queued.
      def queued
        @queued << (@clock.now + @timeout)
        @wake.signal
      end

      def started
        @serial += 1
        @deadline = @clock.now + @timeout
        @wake.signal
      end

      def finished
        @deadline = nil
        return unless (oldest = oldest_queued)

        now = @clock.now
        @restarted = now + @timeout if now > oldest
      end

      # Returns once a deadline passed.
      def wait # rubocop:disable Metrics/CyclomaticComplexity, Metrics/MethodLength -- one loop
        seen = nil
        loop do
          @wake.wait until (due = @deadline || oldest_queued)
          if @deadline && seen != @serial
            # The first look at a write is what the next one compares with.
            seen = @serial
            due = renew(due)
          end
          left = due - @clock.now
          # Every deadline set meanwhile is later than this one.
          next @clock.sleep(left) if left.positive?

          return unless @deadline && renew(nil)
        end
      end

      private

      def oldest_queued
        @queued.shift while @queued.size > @pending.call
        oldest = @queued.first or return

        @restarted ? [oldest, @restarted].max : oldest
      end

      # Extends the current write if the peer made progress. Returns the new
      # deadline, or else `otherwise`.
      def renew(otherwise)
        acknowledged, unsent = @transport.progress
        previous = @acknowledged
        @acknowledged = acknowledged
        return otherwise unless previous && acknowledged && acknowledged > previous && unsent.positive?

        @deadline = @clock.now + @timeout
      end
    end
  end
end
