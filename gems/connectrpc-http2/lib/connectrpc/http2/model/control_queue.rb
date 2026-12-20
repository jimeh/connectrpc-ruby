# frozen_string_literal: true

module ConnectRPC
  module HTTP2
    module Model
      # The frames the connection owes the peer outside the stream writers.
      # Each entry builds its frame when it is taken, because what it says, or
      # whether it is still needed, can change while it waits.
      class ControlQueue
        # `status` is nil until the frame is `:written`, `:obsolete` (dropped
        # because what happened meanwhile made it unnecessary) or `:lost` (the
        # connection ended first).
        Entry = Struct.new(:build, :settled, :status)

        # Entries ever queued, and those written or dropped. Both only grow.
        attr_reader :queued, :settled

        def initialize(limit)
          @limit = limit
          @entries = []
          @writing = {}.compare_by_identity
          @queued = @settled = 0
          @lost = false
        end

        # Whether a frame was lost with the connection, or came after its end.
        def lost? = @lost
        def lost! = @lost = true

        def over_limit? = @entries.size > @limit

        # Whether `frame` came from `take` and is not settled yet.
        def writing?(frame) = @writing.key?(frame)

        # `build` returns the frame, or nil when it is obsolete. `settled` is
        # called once, with whether it was written.
        def push(settled = nil, &build)
          @entries << Entry.new(build, settled)
          @queued += 1
        end

        # The next frame to write, or nil.
        def take
          while (entry = @entries.shift)
            if (frame = entry.build.call)
              @writing[frame] = entry
              return frame
            end
            settle(entry, :obsolete)
          end
        end

        # The entries that are not settled yet, oldest first.
        def pending = [*@writing.values, *@entries]

        # `frame` was written, or failed to be. Returns what `writing?` did before.
        def complete(frame, written: true) # rubocop:disable Naming/PredicateMethod -- an action that reports its effect
          entry = @writing.delete(frame) or return false

          settle(entry, written ? :written : :lost)
          true
        end

        # Drops every entry that was not taken. What became of the others is for
        # their writer to say.
        def clear
          dropped = @entries
          @entries = []
          dropped.each { |entry| settle(entry, :lost) }
        end

        private

        def settle(entry, status)
          @settled += 1
          entry.status = status
          lost! if status == :lost
          entry.settled&.call(status == :written)
        end
      end
    end
  end
end
