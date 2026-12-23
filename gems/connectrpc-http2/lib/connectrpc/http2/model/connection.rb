# frozen_string_literal: true

require_relative "message"
require_relative "record"
require_relative "stream"
require_relative "closed_streams"
require_relative "field_coding"
require_relative "local_settings"
require_relative "budgets"
require_relative "control_queue"
require_relative "frame_rules"
require_relative "receiving"
require_relative "connection_frames"
require_relative "delivery"
require_relative "sending"

module ConnectRPC
  module HTTP2
    # The protocol as a state machine without IO: frames in, frames out, and
    # calls to a sink. It never waits, reads a clock or starts a task, so each
    # method is one step that nothing can interrupt. Internal API.
    module Model
      MAX_STREAM_ID = 0x7fff_ffff
      MAX_WINDOW = 0x7fff_ffff

      # An error code is 32 bits on the wire.
      def self.check_code(code)
        return if code.is_a?(Integer) && code.between?(0, 0xffff_ffff)

        raise ArgumentError, "An error code must be an integer from 0 to 4294967295"
      end

      # A reply to a rejected request is a whole response. `fields` are the
      # request's.
      def self.check_reply(reply, fields)
        head = Fields.response(reply, strict: true)
        return if head && !head.interim? && Message.start(head, fields.assoc(":method")&.last).accepts?(0, true)

        raise ArgumentError, "The reply to a rejected request is not a valid response without content"
      end

      # One HTTP/2 connection in either role.
      #
      # The caller writes each frame that `publish` or a `commit_*` method
      # returns before it asks for another, then reports it with `complete` or
      # `write_failed`, which `settle_failed` follows. HPACK state follows the
      # order of those calls.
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
          @local = LocalSettings.new(settings)
          @peer_settings = Settings.new
          @peer_preface = @failing = @closed = false
          @error = @cutoff = @peer_cutoff = @peer_error_code = nil
          # The frame from a `commit_*` method that is being written, and its
          # stream. The stream can be released before the write ends.
          @committed = @committing = nil
          # The frame whose write failed, with its stream, until it is settled.
          @failed = nil
          initialize_streams
          initialize_windows(limits.connection_window)
          @budgets = Budgets.new(limits.stream_errors)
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

        # Our settings, as last written.
        def settings = @local.current

        # The largest frame payload the peer may send now, for Framer#read_frame.
        def receive_frame_size = @local.enforced(:max_frame_size)

        # Whether the field list that a client sent last was larger than `bytes`, or
        # than our limit. A client does not hold a server's lists against it.
        def large_list?(bytes) = !client? && (@list_exceeded || @list_size > bytes)

        def queued = @control.queued
        def settled = @control.settled
        def queued? = queued > settled
        # What is queued and not settled, in order. See ControlQueue::Entry.
        def pending = @control.pending
        def frames_lost? = @control.lost?
        # Whether a frame from a `commit_*` method is being written.
        def writing? = !@committed.nil?
        # Whether a peer that leaves now misses something: the rest of a stream, or
        # the reply to a rejected request. It needs no reset any more.
        def unfinished? = @open.positive? || writing? || @replies.each_key.any? { |closing| !closing.peer_reset? }
        # Whether the connection ended, by an error (its GOAWAY may still be
        # queued) or with its transport.
        def ended? = @failing || @closed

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
        def accept(stream)
          @budgets.accepted
          stream.accept
        end

        # Closes `stream` now and queues RST_STREAM. Returns whether this call
        # closed it.
        def reset(stream, code) # rubocop:disable Naming/PredicateMethod -- an action that reports its effect
          Model.check_code(code)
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
        # which the first call decides, or the end of the connection. A client's
        # is 0, as servers open none.
        def goaway(code = ErrorCode::NO_ERROR, debug = "")
          Model.check_code(code)
          return @cutoff || [@highest_id, @arrived_id].max if ended?

          @cutoff ||= @highest_id
          debug = debug.b.freeze
          enqueue { goaway_frame(code, debug) }
          @cutoff
        end

        # Announces a shutdown without deciding the last stream id.
        def goaway_notice(debug = "")
          debug = debug.b.freeze
          enqueue { goaway_frame(ErrorCode::NO_ERROR, debug) }
        end

        # The block, if any, runs when the frame is about to be written.
        def ping(payload, &writing)
          raise ArgumentError, "A PING payload is a String of 8 bytes" unless payload.is_a?(String) &&
                                                                              payload.bytesize == 8

          payload = payload.b.freeze
          enqueue do
            writing&.call
            frame = ::Protocol::HTTP2::PingFrame.new
            frame.pack(payload)
            frame
          end
        end

        # Queues a PING that measures the bandwidth. The connection credit that is
        # due goes first, as Go's peers do: one that polices PINGs counts them
        # against such frames.
        def probe(payload, &)
          grant_connection_credit(@receive_credit) unless @receive_credit_queued || @granted_credit.positive?
          ping(payload, &)
        end

        # Raises every stream's receive window to `window`, and the connection's
        # if it is smaller. That goes first, so that the peer can use the others.
        def grow_receive_windows(window)
          if window > @connection_window
            increase = window - @connection_window
            @connection_window = window
            @receive_credit += increase
            # A frame that is queued already takes the rest when it is written.
            grant_connection_credit(@receive_credit_queued ? increase : @receive_credit)
          end
          change_settings(@local.latest.with(initial_window_size: window))
        end

        # Queues settings to replace the current ones. Internal: the public API
        # fixes them at construction, but for the growing window.
        def change_settings(settings)
          changes = queue_settings(settings)
          enqueue { settings_frame(settings, changes) }
        end

        # Fails the connection by our decision.
        def abort(code, debug = "", message: "Connection aborted", cause: nil)
          Model.check_code(code)
          fail_connection(code, message, debug: debug.b.freeze, cause: cause)
        end

        # The transport is gone, or was closed if `error` is nil. Then `error`
        # becomes the one that the peer gave with GOAWAY, if it gave one.
        def lose(error) = close_connection(error && lost_error(error))

        # The next control frame to write, or nil. Its effects that follow wire
        # order apply here. It, `complete` and `write_failed` can call `writable`,
        # where the sink may only wake writers: a frame committed there would
        # have to reach the wire before this one.
        def publish = @control.take

        # `frame` was written and flushed. It is what `publish` or a `commit_`
        # method returned: a frame, or the frames of one write.
        def complete(frame)
          stream = take_committed(frame)
          return @control.complete(frame) unless stream

          frames = frame.is_a?(Array) ? frame : [frame]
          stream.record.head_written = true if frames.first.is_a?(::Protocol::HTTP2::HeadersFrame)
          stream.record.end_written = true if frames.last.flag_set?(::Protocol::HTTP2::END_STREAM)
          settle_frame(stream)
        end

        # Writing `frame` raised `error`. It may be partly on the wire, so the
        # connection is lost. The frame counts as unsettled until `settle_failed`.
        def write_failed(frame, error)
          lost = lost_error(error)
          if !@control.writing?(frame) && (stream = take_committed(frame))
            request_head = client? && frame.is_a?(::Protocol::HTTP2::HeadersFrame)
            stream.record.write_failed(lost, request_head: request_head)
          end
          @failed = [frame, stream]
          close_connection(lost)
        end

        # Settles the frame whose write failed, if any.
        def settle_failed
          frame, stream = @failed
          return unless frame

          @failed = nil
          @control.complete(frame, written: false)
          settle_frame(stream) if stream
        end

        private

        def initialize_streams
          # Streams with an id, until they are closed and released.
          @records = {}
          @closed_streams = ClosedStreams.new
          @reserved = {}.compare_by_identity
          @open = 0
          # How the streams closed whose rejection has a reply to be written.
          @replies = {}.compare_by_identity
          # Closed streams that keep their slot until our RST_STREAM is written
          # or dropped. A client's, because the peer counts them until it reads
          # that frame (RFC 9113 section 5.1.2), and those a server refused,
          # which bounds the resets it owes.
          @closed_with_slot = 0
          # The highest stream id the peer opened, the highest that passed every
          # check up to its header list size, and the highest whose HEADERS arrived.
          @highest_id = @validated_id = @arrived_id = 0
          @next_id = 1
        end

        def initialize_windows(connection_window)
          @send_window = @receive_window = 65_535
          # The peer's window, the credit it has not been given yet, and what is
          # in queued frames of a fixed amount add up to this.
          @connection_window = connection_window
          @receive_credit = @connection_window - @receive_window
          @granted_credit = 0
          @encoder = FieldEncoder.new
          @decoder = FieldDecoder.new
          @list_size = 0
          @list_exceeded = false
        end

        # Remembers which stream `frame` is for until it is written.
        def committed(stream, frame)
          stream.record.add_frame
          @committing = stream
          @committed = frame
        end

        def take_committed(frame)
          return unless @committed.equal?(frame)

          stream = @committing
          @committed = @committing = nil
          stream
        end

        def settle_frame(stream)
          @sink.stream_settled if stream.record.settle_frame && stream.closed?
        end

        def client? = @role == :client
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
          return @control.lost! if ended?

          @control.push(settled, &)
          # Without room for the replies it owes, the connection cannot be sure
          # to write a GOAWAY either.
          if @control.over_limit?
            return fail_connection(ErrorCode::ENHANCE_YOUR_CALM, "Too many queued control frames", goaway: false)
          end

          @sink.queued
        end

        def close(stream, how, error = nil)
          closing = stream.close(how, error)
          return @reserved.delete(stream) unless stream.id

          @open -= 1
          @closed_streams.add(stream.id, closing, memory_limit)
          @records.delete(stream.id) if stream.released?
        end

        # A server refuses a request with REFUSED_STREAM. A client that resets
        # with that code proves nothing about what the server did.
        def close_with_reset(stream, code, message)
          result = !client? && code == ErrorCode::REFUSED_STREAM ? :refused : :local_reset
          error = StreamError.new(message, code: code)
          stream.record.decide(result, code: code, error: error)
          close(stream, :reset, error)
          holds_slot = client? || result == :refused
          enqueue_reset(stream.id, stream.closing, code, holds_slot: holds_slot, record: stream.record)
          notify_closed([stream])
        end

        # `record` is that of a stream that someone may still hold. The frame can
        # wait for long, so it does not keep the stream, with its headers.
        def enqueue_reset(id, closing, code, holds_slot: false, record: nil)
          @closed_with_slot += 1 if holds_slot
          record&.add_frame
          settled = lambda do |written|
            record.reset_written = true if record && written
            free_slot if holds_slot
            @sink.stream_settled if record&.settle_frame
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

          lost = error || lost_error(nil)
          # Without an error of ours, the peer's still stands.
          @error = error || (lost if @peer_error_code)
          end_streams(lost)
        end

        # A stream without an id never reached the peer, so it stays unsent.
        def end_streams(error, goaway: false)
          streams = live_streams.concat(@reserved.keys)
          streams.each do |stream|
            stream.record.decide(stream.id ? :connection_lost : :unsent, error: error)
            close(stream, :reset, error)
          end
          # Also those that closed before and that nobody released.
          @records.clear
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
