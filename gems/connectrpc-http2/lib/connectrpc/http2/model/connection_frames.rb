# frozen_string_literal: true

module ConnectRPC
  module HTTP2
    module Model
      # Connection's frames outside the messages: SETTINGS, PING, GOAWAY, and
      # WINDOW_UPDATE in both directions.
      module ConnectionFrames
        private

        def receive_window_update(frame)
          id = frame.stream_id
          # `unpack` keeps the reserved bit.
          increment = frame.unpack & MAX_WINDOW
          return receive_connection_credit(increment) if id.zero?

          stream = @records[id]
          return receive_on_closed(id, :window_update) unless stream && !stream.closed?
          return malformed(stream, "WINDOW_UPDATE of 0") if increment.zero?

          if stream.send_window + increment > MAX_WINDOW
            return close_with_reset(stream, ErrorCode::FLOW_CONTROL_ERROR, "Stream window overflow")
          end

          stream.adjust_send_window(increment)
          @sink.writable
        end

        def receive_connection_credit(increment)
          return fail_connection(ErrorCode::PROTOCOL_ERROR, "WINDOW_UPDATE of 0") if increment.zero?

          if @send_window + increment > MAX_WINDOW
            return fail_connection(ErrorCode::FLOW_CONTROL_ERROR, "Connection window overflow")
          end

          @send_window += increment
          @sink.writable
        end

        def receive_settings(frame)
          return receive_settings_ack if frame.acknowledgement?

          changes, table_sizes, error = read_settings(frame.unpack)
          window = @peer_settings.initial_window_size
          @peer_settings = @peer_settings.with(**changes)
          change = @peer_settings.initial_window_size - window
          live_streams.each { |stream| stream.adjust_send_window(change) } unless change.zero?
          return fail_connection(*error) if error

          enqueue_settings_ack([table_sizes.min, table_sizes.last].compact)
          @sink.writable
        end

        # The peer expects our encoder to change after the ACK, which depends
        # only on the smallest and the last size. Apart from `receive_settings`,
        # so that the queued block does not keep the frame.
        def enqueue_settings_ack(table_sizes)
          enqueue do
            table_sizes.each { |size| @encoder.resize(size) }
            ::Protocol::HTTP2::SettingsFrame.new.acknowledge
          end
        end

        def receive_settings_ack
          settings = nil
          change = adjust_receive_windows { settings = @local.acknowledge }
          return fail_connection(ErrorCode::PROTOCOL_ERROR, "SETTINGS ACK without SETTINGS") unless settings

          @decoder.acknowledge(settings.header_table_size)
          # Credit that was too little to return may be all of a smaller window.
          live_streams.each { |stream| return_stream_credit(stream) } if change.negative?
        end

        # The last value of each setting, every HPACK table size, and the
        # connection error of the first invalid value, which ends the reading.
        def read_settings(pairs)
          changes = {}
          table_sizes = []
          window_limit = nil
          pairs.each do |identifier, value|
            name = LocalSettings::IDENTIFIERS.key(identifier) or next
            window_limit ||= initial_window_limit if name == :initial_window_size
            error = setting_error(name, value, window_limit)
            return [changes, table_sizes, error] if error

            changes[name] = name == :enable_push ? value == 1 : value
            table_sizes << value if name == :header_table_size
          end
          [changes, table_sizes]
        end

        # Section 6.5.2.
        def setting_error(name, value, window_limit)
          case name
          when :enable_push
            # A server must not enable it (section 8.4).
            [ErrorCode::PROTOCOL_ERROR, "Invalid SETTINGS_ENABLE_PUSH"] if value > (client? ? 0 : 1)
          when :initial_window_size
            if value > MAX_WINDOW
              [ErrorCode::FLOW_CONTROL_ERROR, "Invalid SETTINGS_INITIAL_WINDOW_SIZE"]
            elsif value > window_limit
              [ErrorCode::FLOW_CONTROL_ERROR, "SETTINGS overflow a stream window"]
            end
          when :max_frame_size
            return if value.between?(16_384, 16_777_215)

            [ErrorCode::PROTOCOL_ERROR, "Invalid SETTINGS_MAX_FRAME_SIZE"]
          end
        end

        # Section 6.9.2: open streams change by the difference, below zero if
        # they spent more than the new value. The largest value that overflows
        # none of them does not depend on the values before it.
        def initial_window_limit
          largest = live_streams.map(&:send_window).max || 0
          MAX_WINDOW - largest + @peer_settings.initial_window_size
        end

        def receive_ping(frame)
          return @sink.ping_acknowledged(frame.unpack) if frame.acknowledgement?

          enqueue { frame.acknowledge }
          @sink.ping(frame.unpack)
        end

        # x/net also tolerates a later GOAWAY with a higher last id, and keeps
        # the lower one.
        def receive_goaway(frame)
          last_id, code, debug = frame.unpack
          @peer_cutoff = last_id = [last_id, @peer_cutoff || last_id].min
          @peer_error_code = code unless code == ErrorCode::NO_ERROR
          refused = client? ? live_streams.select { |stream| stream.id > last_id } : []
          refused.each do |stream|
            error = StreamError.new("Refused by GOAWAY", code: ErrorCode::REFUSED_STREAM, remote: true)
            stream.record.refused_by_goaway(error)
            # The peer may have sent frames before it decided, as with a
            # stream we reset.
            close(stream, :reset, error)
          end
          notify_closed(refused)
          @sink.goaway(last_id, code, debug)
        end

        # Stream credit returns as the application consumes content, at a
        # quarter of the window as Go's peers do, while the peer can still send.
        def return_stream_credit(stream)
          return if stream.credit_queued || stream.credit.zero? || !stream.receiving?
          return if stream.credit < @local.latest.initial_window_size / 4

          stream.credit_queued = true
          enqueue_stream_credit(stream.id)
        end

        # The frame can outlast its stream, so it keeps only the id.
        def enqueue_stream_credit(id)
          enqueue do
            stream = @records[id]
            stream&.credit_queued = false
            window_update_frame(id, stream.take_credit) if stream&.receiving?
          end
        end

        def return_connection_credit
          return if @receive_credit_queued || @receive_credit < @connection_window / 4

          @receive_credit_queued = true
          enqueue { connection_credit_frame }
        end

        # Takes all the credit that became due while the frame was queued.
        def connection_credit_frame
          @receive_credit_queued = false
          credit = @receive_credit
          @receive_credit = 0
          @receive_window += credit
          window_update_frame(0, credit)
        end

        # Queues a WINDOW_UPDATE of `credit` bytes and no more, unlike the one
        # above. The window grows when it is written, as with any other.
        def grant_connection_credit(credit)
          return if credit.zero?

          @receive_credit -= credit
          @granted_credit += credit
          enqueue do
            @granted_credit -= credit
            @receive_window += credit
            window_update_frame(0, credit)
          end
        end

        def window_update_frame(id, increment)
          frame = ::Protocol::HTTP2::WindowUpdateFrame.new(id)
          frame.pack(increment)
          frame
        end
      end
    end
  end
end
