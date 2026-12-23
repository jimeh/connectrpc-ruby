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
          frame = committed(stream, data_frame(stream, bytes.byteslice(offset, size), end_stream))
          end_outgoing(stream) if end_stream
          frame
        end

        # The HEADERS frame that ends our side with trailers. Without fields it
        # is an empty DATA frame: the block could contain only an HPACK table
        # size update, which peers built on protocol-hpack reject.
        def commit_trailers(stream, fields)
          check_sending(stream, 0, true)
          check_untunnelled(stream.outgoing)
          return commit_data(stream, "", end_stream: true) if fields.empty?
          raise ArgumentError, "Invalid trailers" unless Fields.trailers?(fields, strict: true)

          frame = committed(stream, headers_frame(stream.id, fields, true))
          end_outgoing(stream)
          frame
        end

        # The Delivery of a response's final head, if given, then `bytes`, and then
        # what ends the stream, if it ends. Raises for what the stream does not
        # take now, all of it, and sends nothing.
        def deliver(stream, bytes, head: nil, trailers: nil, end_stream: false)
          message = response_message(stream, head) if head
          delivery = Delivery.new(head, message, bytes, trailers, end_stream)
          check_delivery(stream, delivery)
          if trailers&.any? && !Fields.trailers?(delivery.trailers, strict: true)
            raise ArgumentError, "Invalid trailers"
          end

          delivery
        end

        # The delivery's next frames, for one write: its head, one DATA frame of
        # the size that `commit_data` would give it, and its trailers once that has
        # the last byte. nil when the windows allow none.
        def commit_delivery(stream, delivery)
          check_delivery(stream, delivery)
          size = data_size(stream, delivery.rest)
          return unless size || delivery.message

          ended = delivery.ended? && size == delivery.rest
          frames = committed(stream, delivery_frames(stream, delivery, size || 0, ended))
          end_outgoing(stream) if ended
          frames
        end

        # Raises StateError unless the stream takes `size` bytes of content now,
        # the last of it if `ended`.
        def check_sending(stream, size, ended)
          raise StateError, "The stream does not accept content now" unless stream.sending?

          check_length(stream.outgoing, size, ended)
        end

        # Whether `commit_data` with content could return a frame now.
        def send_credit?(stream)
          stream.sending? && @send_window.positive? && stream.send_window.positive?
        end

        private

        def check_delivery(stream, delivery)
          message = delivery.message
          if message
            check_head_unsent(stream)
            check_length(message, delivery.rest, delivery.ended?)
          else
            check_sending(stream, delivery.rest, delivery.ended?)
          end
          check_untunnelled(message || stream.outgoing) if delivery.trailers
        end

        def delivery_frames(stream, delivery, size, ended)
          parts = delivery.parts(size, ended)
          frames = parts.map { |part| delivery_frame(stream, delivery, part, size, ended && part == parts.last) }
          delivery.finish if ended
          frames
        end

        def delivery_frame(stream, delivery, part, size, last)
          case part
          when :head
            apply_response(stream, delivery.message)
            delivery.head_sent
            headers_frame(stream.id, delivery.head, last)
          when :content then data_frame(stream, delivery.take(size), last)
          when :trailers then headers_frame(stream.id, delivery.trailers, last)
          end
        end

        def data_frame(stream, bytes, ended)
          size = bytes.bytesize
          @send_window -= size
          stream.send_data(size)
          ::Protocol::HTTP2::DataFrame.new(stream.id, ended ? ::Protocol::HTTP2::END_STREAM : 0,
                                           ::Protocol::HTTP2::DataFrame::TYPE, size, bytes)
        end

        def check_untunnelled(message)
          raise StateError, "A CONNECT tunnel has no trailers" if message.phase == :tunnel
        end

        def check_length(message, size, ended)
          raise StateError, "Content does not match its content-length" unless message.accepts?(size, ended)
        end

        def check_head_unsent(stream)
          return if !stream.closed? && stream.outgoing.phase == :head

          raise StateError, "The final response head was already sent, or the stream is closed"
        end

        # The message that a final response head starts.
        def response_message(stream, fields)
          head = response_head(fields)
          raise ArgumentError, "An interim response has no content" if head.interim?

          Message.start(head, stream.request_method)
        end

        def response_head(fields)
          Fields.response(fields, strict: true) or raise ArgumentError, "Invalid response fields"
        end

        def apply_response(stream, message)
          stream.tunnel! if message.phase == :tunnel
          stream.send_head(message)
        end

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
          stream.send_head(message)
          send_head(stream, fields, ended)
        end

        def commit_response(stream, fields, ended)
          check_head_unsent(stream)
          head = response_head(fields)
          if head.interim?
            raise ArgumentError, "An interim response cannot end the stream" if ended

            return committed(stream, headers_frame(stream.id, fields, false))
          end

          message = start_message(head, stream.request_method, ended)
          apply_response(stream, message)
          send_head(stream, fields, ended)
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
          check_length(message, 0, true) if ended
          message
        end

        def open_stream(stream, id, head)
          stream.open(id, head, send_window: @peer_settings.initial_window_size,
                                receive_window: @local.enforced(:initial_window_size))
          @open += 1
          @records[id] = stream
        end

        def send_head(stream, fields, ended)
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
