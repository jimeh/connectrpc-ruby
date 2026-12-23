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
    # - `stream_errors`: how many streams a client may break the protocol on over
    #   the whole connection before a server ends it. A proxy that puts many
    #   users on one long connection can need more.
    # - `frame_write_timeout`: how many seconds one write of a stream may take to
    #   reach the socket before the connection fails, or nil. A write is one
    #   frame, or one DATA frame with the response's head or trailers. On Linux a
    #   TCP peer that still takes bytes gets the same time again.
    # - `control_write_timeout`: the same for one control frame.
    # - `control_timeout`: how many seconds a control frame may take to be
    #   written from when it was queued, or nil. While it waits for a frame that
    #   has a bound of its own, that one counts instead.
    # - `receive_window_limit`: lets the receive windows grow up to this many
    #   bytes, as far as the measured bandwidth can use them. They stay as they
    #   are with nil, or a value not above Settings#initial_window_size.
    #
    # The two control timeouts are `frame_write_timeout` unless given. That is
    # decided in `new`, so `with(frame_write_timeout:)` leaves them as they were.
    Limits = Data.define(:connection_window, :control_frames, :stream_errors, :frame_write_timeout, :control_timeout,
                         :control_write_timeout, :receive_window_limit) do
      def initialize(connection_window: 65_535, control_frames: 1_024, stream_errors: 1_024, frame_write_timeout: 60,
                     control_timeout: frame_write_timeout, control_write_timeout: frame_write_timeout,
                     receive_window_limit: nil)
        check_window(connection_window, :connection_window, 65_535)
        check_window(receive_window_limit, :receive_window_limit, 1) unless receive_window_limit.nil?
        check_count(control_frames, :control_frames)
        check_count(stream_errors, :stream_errors)
        Timing.check(frame_write_timeout, :frame_write_timeout)
        Timing.check(control_timeout, :control_timeout)
        Timing.check(control_write_timeout, :control_write_timeout)
        super
      end

      private

      def check_window(value, name, least)
        return if value.is_a?(Integer) && value.between?(least, 0x7fff_ffff)

        raise ArgumentError, "#{name} must be an integer from #{least} to 2147483647"
      end

      def check_count(value, name)
        raise ArgumentError, "#{name} must be a positive integer" unless value.is_a?(Integer) && value.positive?
      end
    end
  end
end
