# frozen_string_literal: true

module ConnectRPC
  module HTTP2
    module Model
      # Connection's receiving half: the dispatch, and the frames that carry a
      # stream's message or end it. Each frame is applied in one step; replies
      # go to the control queue. An event for a released stream is not reported.
      module Receiving
        # Applies one whole frame from Framer#read_frame. Once the connection
        # ended, only the id of a stream that the peer opened counts. `fields` is
        # what `decode` returned for the frame.
        def receive(frame, fields = decode(frame))
          return note_stream(frame) if ended?

          apply(frame, fields)
          enforce_budgets unless client? || ended?
        end

        # A HEADERS frame arrived, which `decode` and then `receive` get next. Notes
        # what holds even if the connection ends meanwhile: that a response began, or
        # which stream the peer opened.
        def arrive(frame)
          client? ? note_headers(frame.stream_id) : note_stream(frame)
        end

        # The part of `receive` that can take long: decodes the field block of a
        # HEADERS frame. Returns its Fields, or the error that makes it undecodable,
        # for `receive`, which must get this frame before any other is received.
        #
        # Calls the block, if any, again and again meanwhile. Others may use the
        # connection there, as if the frame had not arrived yet: only the HPACK
        # state of what is received changes in here. Stops once the connection ended,
        # and then returns nil, as for a frame without fields or one that `receive`
        # refuses for something else.
        def decode(frame)
          return if ended? || !frame.is_a?(::Protocol::HTTP2::HeadersFrame)
          return if !@peer_preface || FrameRules.violation(frame)

          @decoder.decode(frame, limit: @local.enforced(:max_header_list_size),
                                 table_size_limit: @local.enforced(:header_table_size)) do
            yield if block_given?
            return nil if ended?
          end
        rescue ::Protocol::HPACK::Error, ::Protocol::HTTP2::ProtocolError => e
          e
        end

        # Framer#read_frame, or read_connection_preface, raised `error`. `type`
        # and `stream_id` are those that Framer#read_header returned, if it did.
        def receive_error(error, type: nil, stream_id: nil)
          return if ended?

          note_headers(stream_id) if type == ::Protocol::HTTP2::HeadersFrame::TYPE
          case error
          when ::Protocol::HTTP2::ProtocolError then fail_connection(error.code, error.message, cause: error)
          when ::Protocol::HTTP2::Error
            fail_connection(ErrorCode::PROTOCOL_ERROR, error.message, cause: error)
          else lose(error)
          end
        end

        private

        def apply(frame, fields)
          # Also here, as the stream can have opened while the block was decoded.
          note_headers(frame.stream_id) if frame.is_a?(::Protocol::HTTP2::HeadersFrame)
          return receive_preface(frame) unless @peer_preface

          code, message = FrameRules.violation(frame)
          return fail_connection(code, message) if code

          case frame
          when ::Protocol::HTTP2::DataFrame then receive_data(frame)
          when ::Protocol::HTTP2::HeadersFrame then receive_headers(frame, fields)
          when ::Protocol::HTTP2::WindowUpdateFrame then receive_window_update(frame)
          when ::Protocol::HTTP2::ResetStreamFrame then receive_reset(frame)
          when ::Protocol::HTTP2::SettingsFrame then receive_settings(frame)
          when ::Protocol::HTTP2::PingFrame then receive_ping(frame)
          when ::Protocol::HTTP2::GoawayFrame then receive_goaway(frame)
          # Unknown types are ignored (section 5.5), and so are priorities.
          else receive_priority(frame) if frame.type == FrameRules::PRIORITY && frame.length != 5
          end
        end

        # Last, so that the frame has its whole effect and nothing is queued after
        # the GOAWAY.
        def enforce_budgets
          message, debug = @budgets.exceeded(@local.stream_limit)
          fail_connection(ErrorCode::ENHANCE_YOUR_CALM, message, debug: debug) if message
        end

        def note_stream(frame)
          return if client? || !frame.is_a?(::Protocol::HTTP2::HeadersFrame) || frame.stream_id.even?

          @arrived_id = [@arrived_id, frame.stream_id].max
        end

        # HEADERS from the server are evidence against a retry, also on a closed
        # stream or in a frame that ends the connection.
        def note_headers(id)
          @records[id]&.record&.headers_received = true if client?
        end

        def receive_preface(frame)
          if frame.is_a?(::Protocol::HTTP2::SettingsFrame) && !frame.acknowledgement?
            @peer_preface = true
            receive_settings(frame)
          else
            fail_connection(ErrorCode::PROTOCOL_ERROR, "The first frame is not SETTINGS")
          end
        end

        # The connection window covers every DATA frame, whatever becomes of it
        # (section 6.9), and gets its credit back at once: only a stream's
        # credit waits for the application.
        def receive_data(frame)
          length = frame.length
          if length > @receive_window
            return fail_connection(ErrorCode::FLOW_CONTROL_ERROR, "DATA exceeds the connection window")
          end

          @receive_window -= length
          @receive_credit += length
          stream = @records[frame.stream_id]
          if stream && !stream.closed?
            receive_stream_data(stream, frame, length)
          else
            receive_on_closed(frame.stream_id, :data)
          end
          return_connection_credit
        end

        def receive_stream_data(stream, frame, length)
          if stream.remote_ended?
            return stream_error(stream, ErrorCode::STREAM_CLOSED, "DATA after the end of the stream")
          end
          # Our own SETTINGS can make the window negative, where empty DATA is
          # still allowed.
          if length > stream.receive_window && length.positive?
            return stream_error(stream, ErrorCode::FLOW_CONTROL_ERROR, "DATA exceeds the stream window")
          end

          # `unpack` strips padding. A frame without a payload has nil.
          content = frame.unpack || ""
          size = content.bytesize
          ended = frame.end_stream?
          return malformed(stream, "DATA before the response head") unless stream.incoming.streaming?
          # Content that ends short of its content-length is not reset, as in
          # x/net: reading it raises the error that `finish` records.
          return malformed(stream, "Content exceeds its content-length") unless stream.incoming.fits?(size)

          stream.receive_data(length, size)
          closed = ended && end_incoming(stream)
          @sink.data(stream, content) unless size.zero? || stream.discarding?
          ended ? report_end(stream, closed) : return_stream_credit(stream)
        end

        def receive_headers(frame, fields)
          return undecodable(fields) if fields.is_a?(::StandardError)

          @list_size = fields.list_size
          @list_exceeded = fields.exceeded?
          id = frame.stream_id
          stream = @records[id]
          if stream && !stream.closed?
            receive_stream_headers(stream, frame, fields)
          elsif !client? && id.odd? && id > @highest_id
            receive_request(frame, fields)
          else
            receive_on_closed(id, :headers)
          end
        end

        def undecodable(error)
          code = error.is_a?(::Protocol::HPACK::Error) ? ErrorCode::COMPRESSION_ERROR : error.code
          fail_connection(code, error.message, cause: error)
        end

        def receive_stream_headers(stream, frame, fields)
          if stream.remote_ended?
            stream_error(stream, ErrorCode::STREAM_CLOSED, "HEADERS after the end of the stream")
          elsif fields.exceeded?
            close_with_reset(stream, ErrorCode::ENHANCE_YOUR_CALM, "Header list exceeds the limit")
          elsif stream.incoming.phase == :head
            receive_response(stream, fields, frame.end_stream?)
          else
            receive_trailers(stream, fields, frame.end_stream?)
          end
        end

        def receive_response(stream, fields, ended)
          head = Fields.response(fields)
          return malformed(stream, "Malformed response head") if head.nil? || (head.interim? && ended)

          if head.interim?
            @sink.interim(stream, fields) unless stream.released?
            return
          end

          message = Message.start(head, stream.request_method)
          return malformed(stream, "Response without its content") unless !ended || message.accepts?(0, true)

          stream.receive_head(fields, message, ended)
          stream.tunnel! if message.phase == :tunnel
          closed = ended && end_incoming(stream)
          @sink.headers(stream) unless stream.released?
          report_end(stream, closed) if ended
        end

        def receive_trailers(stream, fields, ended)
          unless ended && stream.incoming.phase == :content && Fields.trailers?(fields)
            return malformed(stream, "Malformed trailers")
          end

          stream.trailers = fields.freeze
          report_end(stream, end_incoming(stream))
        end

        # The stream opens here, before its message is judged, so that a
        # malformed one can be answered (an idle stream cannot be reset).
        def receive_request(frame, fields)
          id = frame.stream_id
          @closed_streams.skip(@highest_id.zero? ? 1 : @highest_id + 2, id - 2, memory_limit)
          @highest_id = id
          return refuse(id) if @cutoff

          if stream_limit_reached?
            @budgets.stream_error if stream_limit_broken?
            return refuse(id)
          end

          ended = frame.end_stream?
          return reject(id, ended, :header_list_size, fields) if fields.exceeded?

          @validated_id = id
          head = Fields.request(fields)
          message = head && Message.start(head)
          return reject(id, ended, :malformed, fields) unless message && (!ended || message.accepts?(0, true))
          return reject(id, ended, :extended_connect, fields) if head.protocol

          admit(id, head, message, fields, ended)
        end

        # Our limit applies before the peer acknowledged it.
        def stream_limit_reached?
          limit = @local.stream_limit
          limit && stream_count >= limit
        end

        # Whether the client had to know that it opens a stream too many. It may
        # not have read a refusal that is still queued, nor a lower limit, nor any.
        def stream_limit_broken?
          limit = @local.enforced(:max_concurrent_streams)
          limit && @local.seen? && @open >= limit
        end

        def admit(id, head, message, fields, ended)
          stream = open_stream(Stream.new, id, head)
          stream.receive_head(fields, message, ended)
          message.finish if ended
          admitted = @sink.admit(stream)
          return if stream.closed?
          return close_with_reset(stream, ErrorCode::REFUSED_STREAM, "Stream refused") unless admitted

          report_end(stream, false) if ended
        end

        def refuse(id)
          closing = Closing.new(:reset)
          @closed_streams.add(id, closing, memory_limit)
          enqueue_reset(id, closing, ErrorCode::REFUSED_STREAM, holds_slot: true)
        end

        # Section 8.1.1 allows a response to a malformed request. It ends the
        # stream if the request had ended; otherwise a reset follows.
        def reject(id, ended, reason, fields)
          closing = Closing.new(:reset)
          @closed_streams.add(id, closing, memory_limit)
          reply = @sink.reject(Rejection.new(reason: reason, headers: fields.freeze,
                                             content_type: fields.content_type&.freeze))
          over_limit = reason == :header_list_size
          @budgets.stream_error unless over_limit
          unless reply
            code = over_limit ? ErrorCode::ENHANCE_YOUR_CALM : ErrorCode::PROTOCOL_ERROR
            return enqueue_reset(id, closing, code)
          end

          Model.check_reply(reply, fields)
          closing.complete! if ended
          enqueue_reply(id, closing, reply)
          enqueue_reset(id, closing, over_limit ? ErrorCode::NO_ERROR : ErrorCode::PROTOCOL_ERROR) unless ended
        end

        # Apart from `reject`, so that the queued block does not keep `fields`.
        def enqueue_reply(id, closing, reply)
          @replies[closing] = true
          enqueue_on_closed(id, closing, ->(_) { @replies.delete(closing) }) { headers_frame(id, reply, true) }
        end

        def malformed(stream, message) = stream_error(stream, ErrorCode::PROTOCOL_ERROR, message)

        # The peer broke the protocol on an open stream.
        def stream_error(stream, code, message)
          @budgets.stream_error
          close_with_reset(stream, code, message)
        end

        def end_incoming(stream)
          stream.incoming.finish
          apply_end(stream)
        end

        # After the sink saw what came with END_STREAM, when it may have closed
        # or released the stream. `closed` is whether END_STREAM closed it.
        def report_end(stream, closed)
          return notify_completed(stream) if closed

          report_remote_end(stream) unless stream.closed?
        end

        # A frame on an id without an open stream: idle, or closed. Returns
        # the Closing of an id that is remembered, if the frame is allowed.
        def receive_on_closed(id, frame)
          return fail_connection(ErrorCode::PROTOCOL_ERROR, "Frame on an idle stream") if idle?(id)

          closing = @records[id]&.closing || @closed_streams.fetch(id)
          case ClosedStreams.rule(@role, closing, frame)
          when :stream_closed then return fail_connection(ErrorCode::STREAM_CLOSED, "Frame on a closed stream")
          when :protocol_error then return fail_connection(ErrorCode::PROTOCOL_ERROR, "Stream id was skipped")
          when :answer
            if @closed_streams.answer?(id, closing, memory_limit)
              # Some clients send DATA after their own reset in normal use.
              @budgets.stream_error unless closing.how == :peer_reset
              enqueue_reset(id, closing, ErrorCode::STREAM_CLOSED, record: @records[id]&.record)
            end
          end
          closing
        end

        def receive_reset(frame)
          id = frame.stream_id
          code = frame.unpack
          stream = @records[id]
          return receive_late_reset(stream, id, code) unless stream && !stream.closed?

          @budgets.reset_early unless stream.accepted?
          refused = client? && code == ErrorCode::REFUSED_STREAM
          error = StreamError.new("Stream reset by the peer with code #{code}", code: code, remote: true)
          stream.record.peer_reset(refused ? :refused : :peer_reset, code, error)
          close(stream, :peer_reset, error)
          @sink.stream_reset(stream, code) unless stream.released?
          notify_closed([stream])
        end

        # The first reset after a normal end still reaches the application.
        def receive_late_reset(stream, id, code)
          closing = receive_on_closed(id, :rst_stream) or return

          completed = closing.how == :complete
          closing.peer_reset!
          @sink.stream_reset(stream, code) if completed && stream
        end

        # Section 6.3: a PRIORITY of the wrong size is an error of its stream.
        # An idle stream cannot be reset, so there it fails the connection.
        def receive_priority(frame)
          stream = @records[frame.stream_id]
          if stream && !stream.closed?
            stream_error(stream, ErrorCode::FRAME_SIZE_ERROR, "Invalid PRIORITY size")
          elsif idle?(frame.stream_id)
            fail_connection(ErrorCode::FRAME_SIZE_ERROR, "Invalid PRIORITY size")
          end
        end
      end
    end
  end
end
