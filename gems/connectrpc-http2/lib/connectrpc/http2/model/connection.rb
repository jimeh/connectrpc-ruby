# frozen_string_literal: true

require_relative "message"
require_relative "record"
require_relative "stream"
require_relative "closed_streams"
require_relative "field_coding"
require_relative "local_settings"
require_relative "control_queue"
require_relative "frame_rules"
require_relative "receiving"
require_relative "connection_frames"
require_relative "sending"

module ConnectRPC
  module HTTP2
    # The protocol as a state machine without IO: frames in, frames out, and
    # calls to a sink. It never waits, reads a clock or starts a task, so each
    # method is one step that nothing can interrupt. Internal API.
    module Model
      MAX_STREAM_ID = 0x7fff_ffff
      MAX_WINDOW = 0x7fff_ffff

      # A request head the server will not deliver. `reason` is `:malformed`,
      # `:header_list_size` or `:extended_connect`. `headers` holds the fields
      # as received, up to the header list limit.
      Rejection = Data.define(:reason, :headers)

      # One HTTP/2 connection in either role.
      #
      # The caller writes each frame that `publish` or a `commit_*` method
      # returns before it asks for another, then reports it with `complete` or
      # `write_failed`. HPACK state follows the order of those calls.
      #
      # `sink` receives the events, after the state change is complete. It may
      # call back into the model. What it raises reaches the caller of the
      # method that caused the event.
      class Connection
        include Receiving
        include ConnectionFrames
        include Sending

        attr_reader :role, :error, :cutoff, :peer_settings

        def initialize(role:, settings:, limits:, sink:)
          raise ArgumentError, "role must be :server or :client" unless %i[server client].include?(role)

          @role = role
          @sink = sink
          @limits = limits
          @local = LocalSettings.new(settings)
          @peer_settings = Settings.new
          @peer_preface = @failing = @closed = false
          @error = @cutoff = @peer_cutoff = @peer_error_code = nil
          initialize_streams
          initialize_windows
          # The sink may not be ready yet, so it is not told about these.
          @control = ControlQueue.new(limits.control_frames)
          changes = queue_settings(settings)
          @control.push { settings_frame(settings, changes) }
          @control.push { connection_credit_frame } if (@receive_credit_queued = @receive_credit.positive?)
        end

        # When several hold, the last of open, goaway_received, draining,
        # preface, failing and closed.
        def state
          if @closed then :closed
          elsif @failing then :failing
          elsif !@peer_preface then :preface
          elsif @cutoff then :draining
          elsif @peer_cutoff then :goaway_received
          else :open
          end
        end

        # Our settings, as last queued.
        def settings = @local.latest

        # The largest frame payload the peer may send now, for Framer#read_frame.
        def receive_frame_size = @local.enforced(:max_frame_size)

        def queued = @control.queued
        def settled = @control.settled

        # Streams that hold a concurrency slot.
        def stream_count = @open + @reserved.size + @closed_with_slot

        # Whether a client can ever open another stream.
        def reusable?
          client? && !ended? && !@cutoff && !@peer_cutoff && @next_id <= MAX_STREAM_ID
        end

        # Whether `reserve` would return a stream now.
        def available?
          reusable? && stream_count < peer_stream_limit && @next_id + (2 * @reserved.size) <= MAX_STREAM_ID
        end

        # A stream without an id. It holds a slot until it closes. The hint is
        # not used: the method is known once the request head is committed.
        def reserve(_method_hint = nil)
          raise UnavailableError, "The connection cannot take another stream now" unless available?

          stream = Stream.new
          @reserved[stream] = true
          stream
        end

        # The application has the stream, so it can no longer be refused.
        def accept(stream) = stream.accept

        # Closes `stream` now and queues RST_STREAM. Returns whether this call
        # closed it.
        def reset(stream, code) # rubocop:disable Naming/PredicateMethod -- an action that reports its effect
          if code == ErrorCode::REFUSED_STREAM && stream.accepted?
            raise ArgumentError, "An accepted stream cannot be refused"
          end
          return false if stream.closed?

          if stream.id
            close_with_reset(stream, code, "Stream reset")
          else
            stream.record.decide(:unsent)
            close(stream, :reset)
            notify_closed([stream])
          end
          true
        end

        # The application took `bytes` of content.
        def consume(stream, bytes)
          raise ArgumentError, "bytes must not be negative" if bytes.negative?

          stream.consume(bytes)
          return_stream_credit(stream)
        end

        # The application wants no more content from `stream`.
        def discard(stream)
          stream.discard
          return_stream_credit(stream)
        end

        # The caller is done with `stream`: only `stream_closed` still reaches
        # it, if it was not closed yet.
        def release(stream)
          stream.release
          stream.closed? ? @records.delete(stream.id) : return_stream_credit(stream)
        end

        # Stops taking streams and queues a GOAWAY. Returns the last stream id,
        # which the first call decides. A client's is 0, as servers open none.
        def goaway(code = ErrorCode::NO_ERROR, debug = "")
          return @cutoff if ended?

          @cutoff ||= @highest_id
          enqueue { goaway_frame(code, debug) }
          @cutoff
        end

        # Announces a shutdown without deciding the last stream id.
        def goaway_notice(debug = "")
          enqueue { goaway_frame(ErrorCode::NO_ERROR, debug) }
        end

        def ping(payload)
          raise ArgumentError, "A PING payload has 8 bytes" unless payload.bytesize == 8

          enqueue do
            frame = ::Protocol::HTTP2::PingFrame.new
            frame.pack(payload)
            frame
          end
        end

        # Queues settings to replace the current ones. Internal: the public API
        # fixes them at construction.
        def change_settings(settings)
          changes = queue_settings(settings)
          enqueue { settings_frame(settings, changes) }
        end

        # Fails the connection by our decision.
        def abort(code, debug = "")
          fail_connection(code, "Connection aborted", debug: debug)
        end

        # The transport is gone, or was closed if `error` is nil.
        def lose(error) = close_connection(error && lost_error(error))

        # The next control frame to write, or nil. Its effects that follow wire
        # order apply here. It, `complete` and `write_failed` can call `writable`,
        # where the sink may only wake writers: a frame committed there would
        # have to reach the wire before this one.
        def publish = @control.take

        # `frame` was written and flushed.
        def complete(frame)
          return if !frame.is_a?(::Protocol::HTTP2::DataFrame) && @control.complete(frame)

          record = @records[frame.stream_id]&.record or return
          record.head_written = true if frame.is_a?(::Protocol::HTTP2::HeadersFrame)
          record.end_written = true if frame.flag_set?(::Protocol::HTTP2::END_STREAM)
        end

        # Writing `frame` raised `error`. It may be partly on the wire, so the
        # connection is lost.
        def write_failed(frame, error)
          lost = lost_error(error)
          unless @control.writing?(frame)
            request_head = client? && frame.is_a?(::Protocol::HTTP2::HeadersFrame)
            @records[frame.stream_id]&.record&.write_failed(lost, request_head: request_head)
          end
          close_connection(lost)
          @control.complete(frame, written: false)
        end

        private

        def initialize_streams
          # Streams with an id, until they are closed and released.
          @records = {}
          @closed_streams = ClosedStreams.new
          @reserved = {}.compare_by_identity
          @open = 0
          # Closed streams that keep their slot until our RST_STREAM is written
          # or dropped. A client's, because the peer counts them until it reads
          # that frame (RFC 9113 section 5.1.2), and those a server refused,
          # which bounds the resets it owes.
          @closed_with_slot = 0
          # The highest stream id the peer opened, and the highest that passed
          # every check up to its header list size.
          @highest_id = @validated_id = 0
          @next_id = 1
        end

        def initialize_windows
          @send_window = @receive_window = 65_535
          @receive_credit = @limits.connection_window - @receive_window
          @encoder = FieldEncoder.new
          @decoder = FieldDecoder.new
        end

        def client? = @role == :client
        def ended? = @failing || @closed
        def peer_stream_limit = @peer_settings.max_concurrent_streams || Float::INFINITY
        def live_streams = @records.each_value.reject(&:closed?)

        # RFC 9113 section 5.1.1. Push is off, so only clients open streams.
        def idle?(id)
          id.even? || (client? ? id >= @next_id : id > @highest_id)
        end

        # h2's rule for how many closed ids to remember: twice the stream
        # limit, but at least 50.
        def memory_limit
          limit = @local.stream_limit
          limit ? [2 * limit, 50].max : 200
        end

        def enqueue(settled = nil, &)
          return if ended?

          @control.push(settled, &)
          # Without room for the replies it owes, the connection cannot be sure
          # to write a GOAWAY either.
          if @control.over_limit?
            return fail_connection(ErrorCode::ENHANCE_YOUR_CALM, "Too many queued control frames", goaway: false)
          end

          @sink.queued
        end

        def close(stream, how)
          closing = stream.close(how)
          return @reserved.delete(stream) unless stream.id

          @open -= 1
          @closed_streams.add(stream.id, closing, memory_limit)
          @records.delete(stream.id) if stream.released?
        end

        # A server refuses a request with REFUSED_STREAM. A client that resets
        # with that code proves nothing about what the server did.
        def close_with_reset(stream, code, message)
          result = !client? && code == ErrorCode::REFUSED_STREAM ? :refused : :local_reset
          stream.record.decide(result, code: code, error: StreamError.new(message, code: code))
          close(stream, :reset)
          holds_slot = client? || result == :refused
          enqueue_reset(stream.id, stream.closing, code, holds_slot: holds_slot, record: stream.record)
          notify_closed([stream])
        end

        def enqueue_reset(id, closing, code, holds_slot: false, record: nil)
          @closed_with_slot += 1 if holds_slot
          settled = lambda do |written|
            record.reset_written = true if record && written
            free_slot if holds_slot
          end
          enqueue_on_closed(id, closing, settled) do
            frame = ::Protocol::HTTP2::ResetStreamFrame.new(id)
            frame.pack(code)
            frame
          end
        end

        def free_slot
          @closed_with_slot -= 1
          @sink.writable unless ended?
        end

        # Queues a frame on the closed stream `id`. RFC 9113 section 6.4: it is
        # dropped if the peer's RST_STREAM arrives first, unless it answers a
        # frame that came after that one.
        def enqueue_on_closed(id, closing, settled = nil)
          after_peer_reset = closing.peer_reset?
          @closed_streams.hold(id, closing)
          let_go = lambda do |written|
            @closed_streams.let_go(id)
            settled&.call(written)
          end
          enqueue(let_go) { yield if after_peer_reset || !closing.peer_reset? }
        end

        # Settles the outcome and state after either side's END_STREAM.
        # Returns whether the stream closed.
        def apply_end(stream)
          request = client? ? stream.outgoing : stream.incoming
          response = client? ? stream.incoming : stream.outgoing
          both = response.done? && request.done?
          if stream.tunnel?
            stream.record.complete(early: false) if both
          elsif response.done?
            stream.record.complete(early: !request.done?)
          end
          close(stream, :complete) if both
          both
        end

        def report_remote_end(stream)
          @sink.remote_ended(stream) if !stream.released? && stream.report_end?
        end

        # Our END_STREAM can complete the stream while the sink is still told
        # what came with the peer's.
        def notify_completed(stream)
          report_remote_end(stream)
          notify_closed([stream])
        end

        def notify_closed(streams)
          streams.each { |stream| @sink.stream_closed(stream) }
          @sink.writable
        end

        # Every other failure than a full queue ends with a GOAWAY, after the
        # frames already queued. Returns nil.
        def fail_connection(code, message, debug: "", goaway: true, cause: nil)
          return if ended?

          @failing = true
          @error = connection_error(message, cause, code: code)
          if goaway
            @cutoff ||= @validated_id
            @control.push { goaway_frame(code, debug) }
          else
            @control.clear
          end
          end_streams(@error, goaway: goaway)
          nil
        end

        def close_connection(error)
          return if @closed

          failed = @failing
          @closed = true
          @control.clear
          return if failed

          @error = error
          end_streams(error || lost_error(nil))
        end

        # A stream without an id never reached the peer, so it stays unsent.
        def end_streams(error, goaway: false)
          streams = live_streams.concat(@reserved.keys)
          streams.each do |stream|
            stream.record.decide(stream.id ? :connection_lost : :unsent, error: error)
            close(stream, :reset)
          end
          @sink.queued if goaway
          streams.each { |stream| @sink.stream_closed(stream) }
          @sink.ended(@error)
          @sink.writable
        end

        # A peer that announced an error with GOAWAY and then left gives its
        # reason that way.
        def lost_error(cause)
          code = @peer_error_code
          return connection_error("The connection was lost", cause) unless code

          connection_error("The peer ended the connection with code #{code}", cause, code: code, remote: true)
        end

        # Only `raise` sets an exception's cause.
        def connection_error(message, cause, **)
          raise ConnectionError.new(message, **), cause: cause
        rescue ConnectionError => e
          e
        end

        def goaway_frame(code, debug)
          frame = ::Protocol::HTTP2::GoawayFrame.new
          # Any peer accepts a payload of 16,384 bytes.
          frame.pack(@cutoff || MAX_STREAM_ID, code, debug.b.byteslice(0, 16_376))
          frame
        end

        def queue_settings(settings)
          if settings.enable_push
            raise ArgumentError, "Server push is not supported; derive settings from Settings::DEFAULT"
          end

          @local.queue(settings, @role)
        end

        def settings_frame(settings, changes)
          adjust_receive_windows { @local.publish(settings) }
          frame = ::Protocol::HTTP2::SettingsFrame.new
          frame.pack(changes)
          frame
        end

        # RFC 9113 section 6.9.2, for our own window: it can become negative.
        # Returns the difference.
        def adjust_receive_windows
          before = @local.enforced(:initial_window_size)
          yield
          change = @local.enforced(:initial_window_size) - before
          live_streams.each { |stream| stream.adjust_receive_window(change) } unless change.zero?
          change
        end
      end
    end
  end
end
