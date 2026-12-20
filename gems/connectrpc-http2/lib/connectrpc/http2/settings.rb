# frozen_string_literal: true

module ConnectRPC
  module HTTP2
    # One side's SETTINGS (RFC 9113 section 6.5.2). `Settings.new` is the RFC's
    # initial values, which is what a peer that omits a setting means. nil is
    # "no limit" for `max_concurrent_streams` and `max_header_list_size`.
    #
    # The engine does not support server push. Because the RFC's initial value
    # is true, a connection refuses local settings with `enable_push: true`
    # with ArgumentError. Derive local settings from DEFAULT, which has it off:
    # `Settings::DEFAULT.with(max_concurrent_streams: 250)`.
    Settings = Data.define(:header_table_size, :enable_push, :max_concurrent_streams, :initial_window_size,
                           :max_frame_size, :max_header_list_size) do
      def initialize(header_table_size: 4_096, enable_push: true, max_concurrent_streams: nil,
                     initial_window_size: 65_535, max_frame_size: 16_384, max_header_list_size: nil)
        raise ArgumentError, "enable_push must be true or false" unless [true, false].include?(enable_push)

        super
        check(:header_table_size, 0..0xffff_ffff)
        check(:max_concurrent_streams, 0..0xffff_ffff) if max_concurrent_streams
        check(:initial_window_size, 0..0x7fff_ffff)
        check(:max_frame_size, 16_384..16_777_215)
        check(:max_header_list_size, 0..0xffff_ffff) if max_header_list_size
      end

      private

      def check(name, range)
        value = public_send(name)
        return if value.is_a?(Integer) && range.cover?(value)

        raise ArgumentError, "#{name} must be an integer from #{range.begin} to #{range.end}"
      end
    end

    # What a connection advertises unless told otherwise.
    Settings::DEFAULT = Settings.new(enable_push: false, max_concurrent_streams: 100, max_header_list_size: 65_536)

    # Local limits that are not SETTINGS.
    #
    # - `connection_window`: the connection's receive window in bytes. The RFC
    #   has no setting for it, so it is raised with a WINDOW_UPDATE and cannot
    #   be below the initial 65,535.
    # - `control_frames`: how many frames the engine may owe the peer (SETTINGS
    #   and PING replies, resets, window updates) before the connection fails.
    # - `frame_write_timeout`: how many seconds one frame may take to reach the
    #   socket before the connection fails, or nil. On Linux a TCP peer that
    #   still takes bytes gets the same time again. Queued control frames have
    #   to be written within it as well.
    Limits = Data.define(:connection_window, :control_frames, :frame_write_timeout) do
      def initialize(connection_window: 65_535, control_frames: 1_024, frame_write_timeout: 60)
        unless connection_window.is_a?(Integer) && connection_window.between?(65_535, 0x7fff_ffff)
          raise ArgumentError, "connection_window must be an integer from 65535 to 2147483647"
        end
        unless control_frames.is_a?(Integer) && control_frames.positive?
          raise ArgumentError, "control_frames must be a positive integer"
        end

        Timing.check(frame_write_timeout, :frame_write_timeout)
        super
      end
    end
  end
end
