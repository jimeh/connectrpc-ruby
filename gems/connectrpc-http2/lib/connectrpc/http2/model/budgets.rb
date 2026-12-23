# frozen_string_literal: true

module ConnectRPC
  module HTTP2
    module Model
      # What one client may make a server do for nothing. It only counts: the
      # connection asks for `exceeded` once a frame is applied in full.
      #
      # - Early resets: the client's resets of streams that the application has
      #   not accepted yet, less the streams that it accepted since. A client
      #   that cancels in bursts, or whose requests wait for an application that
      #   is briefly busy, stays far below the limit.
      # - Stream errors: the streams that the client broke the protocol on, over
      #   the whole connection. h2 has the same limit.
      class Budgets
        # Early resets for each stream that may be open at once, the least they
        # come to, and how many there are without a stream limit.
        EARLY_RESETS_PER_STREAM = 10
        LEAST_EARLY_RESETS = 100
        EARLY_RESETS_WITHOUT_LIMIT = 1_000

        def initialize(stream_errors)
          @stream_error_limit = stream_errors
          @early_resets = @stream_errors = 0
        end

        def reset_early = @early_resets += 1
        def stream_error = @stream_errors += 1

        # The application took a stream.
        def accepted
          @early_resets -= 1 if @early_resets.positive?
        end

        # The error message and the GOAWAY's debug data once a budget is used up,
        # or nil. The debug data for early resets is x/net's.
        def exceeded(stream_limit)
          if @stream_errors > @stream_error_limit
            ["Too many stream errors", "too_many_stream_errors"]
          elsif @early_resets > early_reset_limit(stream_limit)
            ["Too many streams reset before they were accepted", "too_many_early_resets"]
          end
        end

        private

        def early_reset_limit(stream_limit)
          return EARLY_RESETS_WITHOUT_LIMIT unless stream_limit

          [EARLY_RESETS_PER_STREAM * stream_limit, LEAST_EARLY_RESETS].max
        end
      end
    end
  end
end
