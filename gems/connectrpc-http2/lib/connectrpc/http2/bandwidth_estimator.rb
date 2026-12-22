# frozen_string_literal: true

module ConnectRPC
  module HTTP2
    # Estimates how much content is under way at once, the bandwidth-delay
    # product, as Go's bdpEstimator does. Internal.
    #
    # A sample is the DATA that arrives between the write of a PING and its
    # answer. When it is at least BETA of the current estimate and gives the
    # highest bandwidth seen so far, the estimate becomes GAMMA times the sample,
    # up to `limit`.
    #
    # A sample starts with the first DATA after the one before it ended, and only
    # the answer to its own PING ends it. An answer that comes before the PING
    # was written, or once more, means nothing.
    class BandwidthEstimator
      PING = [2, 4, 16, 16, 9, 14, 7, 7].pack("C*").freeze
      ALPHA = 0.9
      BETA = 0.66
      GAMMA = 2
      # The first round trips count equally, and later ones by ALPHA.
      BOOTSTRAP_SAMPLES = 10

      # In bytes.
      attr_reader :estimate

      def initialize(window:, limit:, clock:)
        @estimate = window
        @limit = limit
        @clock = clock
        @sample = @samples = 0
        @round_trip = @highest = 0.0
        @state = @sent_at = nil
      end

      # Counts `bytes` of DATA. Returns whether they start a sample, for which the
      # caller has to send PING. None starts once the estimate reached the limit.
      def starts_sample?(bytes)
        if @state
          @sample += bytes
          return false
        end
        return false if @estimate >= @limit

        @state = :pending
        @sample = bytes
        @samples += 1
        true
      end

      # The sample's PING is being written now.
      def sent
        @state = :sent
        @sent_at = @clock.now
      end

      # A PING was answered. Returns the new estimate if that made it grow.
      def answered(payload)
        return unless @state == :sent && payload == PING

        @state = nil
        bandwidth = @sample / (average(@clock.now - @sent_at) * 1.5)
        @highest = bandwidth if bandwidth > @highest
        return unless @sample >= BETA * @estimate && bandwidth == @highest

        # A sample can meet a small or zero estimate and still not raise it.
        grown = [GAMMA * @sample, @limit].min
        @estimate = grown if grown > @estimate
      end

      private

      def average(round_trip)
        weight = @samples < BOOTSTRAP_SAMPLES ? 1.0 / @samples : ALPHA
        @round_trip += (round_trip - @round_trip) * weight
      end
    end
  end
end
