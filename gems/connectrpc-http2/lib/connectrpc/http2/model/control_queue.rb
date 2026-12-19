# frozen_string_literal: true

module ConnectRPC
  module HTTP2
    module Model
      # The frames the connection owes the peer outside the stream writers.
      # Each entry builds its frame when it is taken, because what it says, or
      # whether it is still needed, can change while it waits.
      class ControlQueue
        Entry = Data.define(:build, :settled)

        # Entries ever queued, and those written or dropped. Both only grow.
        attr_reader :queued, :settled

        def initialize(limit)
          @limit = limit
          @entries = []
          @writing = {}.compare_by_identity
          @queued = @settled = 0
        end

        def full? = @entries.size >= @limit

        # `build` returns the frame, or nil when it is obsolete. `settled` is
        # called with whether it was written.
        def push(settled = nil, &build)
          @entries << Entry.new(build: build, settled: settled)
          @queued += 1
        end

        # The next frame to write, or nil.
        def take
          while (entry = @entries.shift)
            if (frame = entry.build.call)
              @writing[frame] = entry
              return frame
            end
            settle(entry, false)
          end
        end

        # Whether `frame` came from `take` and was not settled before.
        def complete(frame, written: true) # rubocop:disable Naming/PredicateMethod -- an action that reports its effect
          entry = @writing.delete(frame) or return false

          settle(entry, written)
          true
        end

        def clear
          @entries.clear
          @writing.clear
          @settled = @queued
        end

        private

        def settle(entry, written)
          @settled += 1
          entry.settled&.call(written)
        end
      end
    end
  end
end
