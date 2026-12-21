# frozen_string_literal: true

module ConnectRPC
  module HTTP2
    module Model
      # The checks protocol-http2's frame classes leave to their user, made on
      # a whole frame before anything else reads its payload. Framer has
      # already checked the stream id and length of SETTINGS and PING, and the
      # length of RST_STREAM and WINDOW_UPDATE.
      module FrameRules
        # protocol-http2 reads PRIORITY as a plain Frame.
        PRIORITY = 0x2

        # The connection error a frame deserves, as a code and a message, or
        # nil. PUSH_PROMISE is never allowed, because push is off, and Framer
        # consumes every CONTINUATION that belongs to a HEADERS frame.
        def self.violation(frame)
          case frame
          when ::Protocol::HTTP2::DataFrame then on_stream(frame) || padding(frame, 0)
          when ::Protocol::HTTP2::HeadersFrame then on_stream(frame) || padding(frame, frame.priority? ? 5 : 0)
          when ::Protocol::HTTP2::ResetStreamFrame then on_stream(frame)
          when ::Protocol::HTTP2::GoawayFrame then on_connection(frame) || shorter(frame, 8)
          when ::Protocol::HTTP2::PriorityUpdateFrame then priority_update(frame)
          when ::Protocol::HTTP2::PushPromiseFrame then protocol_error("PUSH_PROMISE while push is disabled")
          when ::Protocol::HTTP2::ContinuationFrame then protocol_error("CONTINUATION without HEADERS")
          else on_stream(frame) if frame.type == PRIORITY
          end
        end

        def self.on_stream(frame)
          protocol_error("#{frame.class.name.split('::').last} on stream 0") if frame.stream_id.zero?
        end

        def self.on_connection(frame)
          protocol_error("#{frame.class.name.split('::').last} on a stream") unless frame.stream_id.zero?
        end

        def self.shorter(frame, size)
          [ErrorCode::FRAME_SIZE_ERROR, "Frame too short for its mandatory fields"] if frame.length < size
        end

        # `fields` is the size of the mandatory fields after the pad length.
        def self.padding(frame, fields)
          return shorter(frame, fields) unless frame.padded?

          error = shorter(frame, fields + 1) and return error
          return if frame.payload.getbyte(0) + fields + 1 <= frame.length

          protocol_error("The padding exceeds the frame")
        end

        # RFC 9218 section 7.1.
        def self.priority_update(frame)
          error = on_connection(frame) || shorter(frame, 4) and return error

          protocol_error("PRIORITY_UPDATE for stream 0") if frame.unpack.first.nobits?(0x7fff_ffff)
        end

        def self.protocol_error(message) = [ErrorCode::PROTOCOL_ERROR, message]
        private_class_method :on_stream, :on_connection, :shorter, :padding, :priority_update, :protocol_error
      end
    end
  end
end
