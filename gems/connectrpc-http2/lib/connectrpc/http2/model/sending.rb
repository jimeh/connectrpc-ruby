# frozen_string_literal: true

module ConnectRPC
  module HTTP2
    module Model
      # Connection's sending half. Each method checks the whole call before it
      # changes anything, so a call that raises had no effect.
      module Sending
        # Other streams and control frames get a turn after this much DATA, or
        # after a frame of the peer's SETTINGS_MAX_FRAME_SIZE if that is less.
        DATA_SIZE = 262_144

        # The HEADERS frame of a request, or of an interim or final response.
        def commit_headers(stream, fields, end_stream: false)
          if client?
            commit_request(stream, fields, end_stream)
          else
            commit_response(stream, fields, end_stream)
          end
        end

        # One DATA frame with as much of `bytes` from `offset` on as the windows
        # and the frame size allow, or nil when the windows allow none.
        # END_STREAM is set only on a frame that has the last of `bytes`.
        def commit_data(stream, bytes, offset = 0, end_stream: false)
          rest = bytes.bytesize - offset
          check_sending(stream, rest, end_stream)
          raise ArgumentError, "Empty DATA must end the stream" unless rest.positive? || end_stream

          size = data_size(stream, rest) or return
          end_stream &&= size == rest
          bytes = bytes.byteslice(offset, size)
          @send_window -= size
          stream.send_data(size)
          frame = ::Protocol::HTTP2::DataFrame.new(stream.id, end_stream ? ::Protocol::HTTP2::END_STREAM : 0,
                                                   ::Protocol::HTTP2::DataFrame::TYPE, size, bytes)
          committed(stream, frame)
          end_outgoing(stream) if end_stream
          frame
        end

        # The HEADERS frame that ends our side with trailers. Without fields it
        # is an empty DATA frame: the block could contain only an HPACK table
        # size update, which peers built on protocol-hpack reject.
        def commit_trailers(stream, fields)
          check_sending(stream, 0, true)
          raise StateError, "A CONNECT tunnel has no trailers" if stream.outgoing.phase == :tunnel
          return commit_data(stream, "", end_stream: true) if fields.empty?
          raise ArgumentError, "Invalid trailers" unless Fields.trailers?(fields, strict: true)

          frame = committed(stream, headers_frame(stream.id, fields, true))
          end_outgoing(stream)
          frame
        end

        # Raises StateError unless the stream takes `size` bytes of content now,
        # the last of it if `ended`.
        def check_sending(stream, size, ended)
          raise StateError, "The stream does not accept content now" unless stream.sending?
          return if stream.outgoing.accepts?(size, ended)

          raise StateError, "Content does not match its content-length"
        end

        # Whether `commit_data` with content could return a frame now.
        def send_credit?(stream)
          stream.sending? && @send_window.positive? && stream.send_window.positive?
        end

        private

        # How much of `rest` bytes can go in one frame, or nil if none can yet.
        # Read when the frame is committed, so the peer's last SETTINGS count.
        def data_size(stream, rest)
          raise ArgumentError, "The offset is past the end" if rest.negative?
          return 0 if rest.zero?

          size = [rest, stream.send_window, @send_window, @peer_settings.max_frame_size, DATA_SIZE].min
          size if size.positive?
        end

        def commit_request(stream, fields, ended)
          raise UnavailableError, "The connection can no longer take the stream" if stream.id.nil? && !can_open?
          raise StateError, "The request head was already sent, or the stream is closed" if stream.id || stream.closed?

          head = Fields.request(fields, strict: true)
          raise ArgumentError, "Invalid request fields" unless head
          raise ArgumentError, "Extended CONNECT is not supported" if head.protocol

          check_header_list(fields)
          message = start_message(head, head.request_method, ended)
          @reserved.delete(stream)
          open_stream(stream, @next_id, head)
          @next_id += 2
          send_head(stream, message, fields, ended)
        end

        def commit_response(stream, fields, ended)
          unless !stream.closed? && stream.outgoing.phase == :head
            raise StateError, "The final response head was already sent, or the stream is closed"
          end

          head = Fields.response(fields, strict: true)
          raise ArgumentError, "Invalid response fields" unless head

          if head.interim?
            raise ArgumentError, "An interim response cannot end the stream" if ended

            return committed(stream, headers_frame(stream.id, fields, false))
          end

          message = start_message(head, stream.request_method, ended)
          stream.tunnel! if message.phase == :tunnel
          send_head(stream, message, fields, ended)
        end

        # A reserved stream already holds a slot, but the peer may have lowered
        # its limit or sent GOAWAY since.
        def can_open? = reusable? && stream_count - @reserved.size < peer_stream_limit

        # As Go's clients do, refuse a request that the server
        # said it would not accept.
        def check_header_list(fields)
          limit = @peer_settings.max_header_list_size or return
          size = fields.sum { |name, value| name.bytesize + value.bytesize + HeaderList::FIELD_OVERHEAD }
          raise ArgumentError, "Request fields exceed the peer's header list limit" if size > limit
        end

        def start_message(head, method, ended)
          message = Message.start(head, method)
          raise StateError, "Content does not match its content-length" unless !ended || message.accepts?(0, true)

          message
        end

        def open_stream(stream, id, head)
          stream.open(id, head, send_window: @peer_settings.initial_window_size,
                                receive_window: @local.enforced(:initial_window_size))
          @open += 1
          @records[id] = stream
        end

        def send_head(stream, message, fields, ended)
          stream.send_head(message)
          frame = committed(stream, headers_frame(stream.id, fields, ended))
          end_outgoing(stream) if ended
          frame
        end

        def end_outgoing(stream)
          stream.outgoing.finish
          notify_completed(stream) if apply_end(stream)
        end

        # A large block continues in CONTINUATION frames, which the frame
        # writes itself.
        def headers_frame(id, fields, ended)
          frame = ::Protocol::HTTP2::HeadersFrame.new(id, ended ? ::Protocol::HTTP2::END_STREAM : 0)
          frame.pack(@encoder.encode(fields), maximum_size: @peer_settings.max_frame_size)
          frame
        end
      end
    end
  end
end
