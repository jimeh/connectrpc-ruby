# frozen_string_literal: true

module ConnectRPC
  module HTTP2
    # One request and its response, from ServerConnection#accept or #run.
    #
    # Any task of the connection's reactor may use it, also several at once. A
    # call on a stream that was reset, or lost with its connection, raises that
    # StreamError or ConnectionError. A call that the stream's state does not
    # allow raises StateError and changes nothing. `timeout:` is in seconds, and
    # raises TimeoutError.
    #
    # `close` it when done: an unfinished stream counts towards the stream limit
    # until then.
    class ServerStream # rubocop:disable Metrics/ClassLength -- the whole API of a stream
      # `state` is the stream in the protocol model.
      def initialize(engine, state)
        @engine = engine
        @state = state
        @buffer = InputBuffer.new
        @arrivals = nil
        @callbacks = {}
        @happened = {}
        @closed = @unwanted = false
      end

      def id = @state.id
      # The request's header fields, as pairs of frozen strings.
      def headers = @state.headers
      # Whether the request was only a head. Does not change later.
      def headers_only? = @state.headers_only?
      def outcome = @state.outcome
      # Whether the final response head was sent, or is being written.
      def head_sent? = @state.outgoing.phase != :head

      # Up to 16 KiB of content, or nil at its end. Lets the peer send as much
      # again. Content that arrived before the peer's END_STREAM is still
      # returned after a reset, and dropped if the reset came first. Content
      # that ended short of its content-length raises ContentLengthError after
      # its last byte, and the stream goes on, as in Go.
      def read(timeout: nil)
        await_content(timeout)
        raise StateError, "The stream's content is no longer read" if @unwanted

        if (bytes = @buffer.shift)
          @engine.step { model.consume(@state, bytes.bytesize) }
          return bytes
        end
        raise_error unless @state.remote_ended?
        raise_error(short) if short
      end

      # The request's trailers, or nil if it had none. They are known once its
      # last frame arrived, also before its content was read. Raises what `read`
      # does for content that ended short.
      def trailers
        raise_error(short) if short
        return @state.trailers if @state.remote_ended?

        raise_error if @state.error
        raise StateError, "The request has not ended"
      end

      # Any number of interim heads (status 1xx, but not 101), then a final one.
      def write_headers(fields, end_stream: false)
        transmit { model.commit_headers(@state, fields, end_stream: end_stream) }
        nil
      end

      # Returns once all of `bytes` is in the socket. `timeout` bounds each wait
      # for the peer to take more: from the first moment without credit until a
      # frame goes out, also when other streams take the credit in between. It
      # never ends the writing of a frame: see Limits#frame_write_timeout.
      #
      # `head` is the final response head, sent before `bytes`, and `trailers` end
      # the response after them. What is ready of a response goes out together:
      # the head and the trailers each share the write of the DATA frame next to
      # them. The head does not wait for credit. What the stream does not take, such
      # as invalid trailers, raises before anything is sent.
      def write(bytes, head: nil, trailers: nil, end_stream: false, timeout: nil)
        Timing.check(timeout, :timeout)
        # The caller may change its string while this waits for credit, and
        # methods of its own on it could wait while a frame is committed.
        bytes = String.new(bytes).freeze
        delivery = check { model.deliver(@state, bytes, head: head, trailers: trailers, end_stream: end_stream) }
        write_next(delivery, timeout) until delivery.done?
      end

      # Ends the response. A CONNECT tunnel has no trailers.
      def write_trailers(fields)
        transmit { model.commit_trailers(@state, fields) }
        nil
      end

      # Ends the response without trailers.
      def close_write
        transmit { model.commit_data(@state, "", end_stream: true) }
        nil
      end

      # Drops the request's unread and later content, so that the peer can send
      # the rest of it. `read` raises StateError from now on.
      def close_read
        @unwanted = true
        @buffer.clear
        @arrivals&.wake
        @engine.step { model.discard(@state) }
        nil
      end

      # Ends the stream now, in both directions. Returns whether this call did.
      # A stream that `accept` returned cannot be REFUSED_STREAM, because the
      # peer takes that to mean that nothing was processed.
      def reset(code = ErrorCode::CANCEL) = @engine.step { model.reset(@state, code) }

      # The caller is done. An unfinished stream is reset: with NO_ERROR after a
      # complete response, as RFC 9113 section 8.1 says, or else with CANCEL.
      def close
        return if @closed

        @closed = true
        @engine.step do
          model.reset(@state, @state.record.result == :complete ? ErrorCode::NO_ERROR : ErrorCode::CANCEL)
          model.release(@state)
          close_read
          @callbacks.clear
        end
        nil
      end

      # Waits until the stream is closed and our last frame on it is written or
      # dropped. Returns the Outcome.
      def wait(timeout: nil)
        deadline = @engine.sends.deadline(Timing.check(timeout, :timeout))
        @engine.sends.wait(deadline) { @state.settled? } or raise TimeoutError, "The stream did not end in time"
        outcome
      end

      # Runs the block when the peer's END_STREAM arrives. Blocks must not yield,
      # sleep or do IO, and run at once if the event already happened.
      def on_end(&) = register(:end, &)

      # Runs the block with the code of the peer's RST_STREAM, also if that comes
      # after the stream ended normally, until `close`.
      def on_reset(&) = register(:reset, &)

      # Runs the block with the Outcome when the stream closes for any reason.
      def on_close(&) = register(:close, &)

      # The methods below are internal.

      # The model's events for this stream, called inside its steps.
      def receive(content)
        @buffer << content
        @arrivals&.wake
      end

      def peer_ended
        happened(:end)
        @arrivals&.wake
      end

      def peer_reset(code) = happened(:reset, code)

      def ended
        @buffer.clear unless @state.remote_ended?
        happened(:close)
        @arrivals&.wake
      end

      # Whether a call on this stream raised `error`.
      def raised?(error) = [@state.error, model.error, @lost, short].any? { |own| error.equal?(own) }

      private

      def model = @engine.model
      def short = @state.incoming.error
      def readable? = @unwanted || !@buffer.empty? || @state.remote_ended? || @state.closed?

      def await_content(timeout)
        deadline = nil
        until readable?
          @arrivals ||= Timing::Waits.new(@engine.clock)
          deadline ||= @arrivals.deadline(Timing.check(timeout, :timeout))
          # Another reader can take the content before this one goes on.
          @arrivals.wait(deadline) { readable? } or raise TimeoutError, "No content arrived in time"
        end
      end

      # Makes the next write of `delivery`. A sibling can take the connection's credit
      # before it is this writer's turn. It then waits again, with the same bound.
      def write_next(delivery, timeout) # rubocop:disable Metrics -- one loop with its bound
        ready = -> { delivery.free? || model.send_credit?(@state) || !@state.sending? }
        bound = nil
        loop do
          return if ready.call && transmit(bound) { model.commit_delivery(@state, delivery) }

          if timeout && !bound
            bound = Timing::Bound.new(@engine.clock, timeout, &ready)
            bound.start
          end
          await_credit(bound, ready)
        end
      ensure
        bound&.stop
      end

      def await_credit(bound, ready)
        @engine.credit_waiting(self) unless ready.call
        @engine.sends.wait(condition: bound&.condition) { ready.call || bound&.expired? }
        raise bound.error unless ready.call
      end

      def transmit(bound = nil, &)
        @engine.transmit(self, bound) { check(&) }
      rescue *Transport::ERRORS
        # The write failed. If it was the stream's last frame, only the
        # connection has the error.
        raise_error(@state.error || model.error || (@lost ||= ConnectionError.new("The connection was lost")))
      end

      def check
        raise_error if @state.error
        yield
      end

      # The same error every time, with the cause it has.
      def raise_error(error = @state.error)
        raise error, cause: error.cause
      end

      def register(event, &block)
        raise ArgumentError, "A block is required" unless block

        if @happened.key?(event)
          notify(event, block)
          @engine.step { nil }
        elsif !@closed
          (@callbacks[event] ||= []) << block
        end
        nil
      end

      def happened(event, *arguments)
        return if @happened.key?(event)

        @happened[event] = arguments
        @callbacks.delete(event)&.each { |block| notify(event, block) }
      end

      # The outcome can still gain facts until the callback runs.
      def notify(event, block)
        callable = event == :close ? -> { block.call(outcome) } : block
        @engine.callbacks.push(callable, *@happened.fetch(event))
      end
    end
  end
end
