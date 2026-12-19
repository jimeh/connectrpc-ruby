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

          table_sizes = []
          frame.unpack.each do |identifier, value|
            code, message = apply_setting(identifier, value)
            return fail_connection(code, message) if code

            table_sizes << value if identifier == LocalSettings::IDENTIFIERS[:header_table_size]
          end
          # The peer expects our encoder to change after the ACK.
          enqueue do
            table_sizes.each { |size| @encoder.resize(size) }
            ::Protocol::HTTP2::SettingsFrame.new.acknowledge
          end
          @sink.writable
        end

        def receive_settings_ack
          settings = adjust_receive_windows { @local.acknowledge }
          return @decoder.acknowledge(settings.header_table_size) if settings

          fail_connection(ErrorCode::PROTOCOL_ERROR, "SETTINGS ACK without SETTINGS")
        end

        # Returns the connection error of an invalid value (section 6.5.2).
        def apply_setting(identifier, value)
          case name = LocalSettings::IDENTIFIERS.key(identifier)
          when nil then return
          when :enable_push
            # A server must not enable it (section 8.4).
            invalid = value > (client? ? 0 : 1)
            return [ErrorCode::PROTOCOL_ERROR, "Invalid SETTINGS_ENABLE_PUSH"] if invalid

            value = value == 1
          when :initial_window_size
            error = apply_initial_window(value)
            return error if error
          when :max_frame_size
            unless value.between?(16_384, 16_777_215)
              return [ErrorCode::PROTOCOL_ERROR, "Invalid SETTINGS_MAX_FRAME_SIZE"]
            end
          end
          @peer_settings = @peer_settings.with(name => value)
          nil
        end

        # Section 6.9.2: open streams change by the difference, below zero if
        # they spent more than the new value.
        def apply_initial_window(value)
          return [ErrorCode::FLOW_CONTROL_ERROR, "Invalid SETTINGS_INITIAL_WINDOW_SIZE"] if value > MAX_WINDOW

          change = value - @peer_settings.initial_window_size
          streams = live_streams
          if streams.any? { |stream| stream.send_window + change > MAX_WINDOW }
            return [ErrorCode::FLOW_CONTROL_ERROR, "SETTINGS overflow a stream window"]
          end

          streams.each { |stream| stream.adjust_send_window(change) }
          nil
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
            stream.record.refused_by_goaway(
              StreamError.new("Refused by GOAWAY", code: ErrorCode::REFUSED_STREAM, remote: true)
            )
            # The peer may have sent frames before it decided, as with a
            # stream we reset.
            close(stream, :reset)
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
          enqueue do
            stream.credit_queued = false
            window_update_frame(stream.id, stream.take_credit) if stream.receiving?
          end
        end

        def return_connection_credit
          return if @receive_credit_queued || @receive_credit < @limits.connection_window / 4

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

        def window_update_frame(id, increment)
          frame = ::Protocol::HTTP2::WindowUpdateFrame.new(id)
          frame.pack(increment)
          frame
        end
      end
    end
  end
end
