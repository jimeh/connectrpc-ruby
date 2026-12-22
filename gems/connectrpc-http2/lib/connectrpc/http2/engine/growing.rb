# frozen_string_literal: true

module ConnectRPC
  module HTTP2
    class Engine
      # Receive windows that grow with the bandwidth, if Limits allow it.
      module Growing
        private

        def initialize_growing(settings, limits, clock)
          window = settings.initial_window_size
          limit = limits.receive_window_limit
          return unless limit && limit > window

          @bandwidth = BandwidthEstimator.new(window: window, limit: limit, clock: clock)
        end

        # Counts DATA that the model applied, whatever became of its stream.
        def sample(frame)
          return unless @bandwidth && frame.is_a?(::Protocol::HTTP2::DataFrame) && !ended?
          return unless @bandwidth.starts_sample?(frame.length)

          @model.probe(BandwidthEstimator::PING) { @bandwidth.sent }
        end

        def grow(payload)
          window = @bandwidth&.answered(payload) and @model.grow_receive_windows(window)
        end
      end
    end
  end
end
