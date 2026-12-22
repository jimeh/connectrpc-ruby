# frozen_string_literal: true

module ConnectRPC
  module HTTP2
    # The server's end of one HTTP/2 connection.
    #
    # `io` is a connected socket, an SSLSocket whose handshake is done, or an
    # IO::Stream on either. The connection owns it from here on. All calls must
    # come from one Async reactor.
    #
    # `run` does everything. Its parts are `handshake`, `start`, `accept` in a
    # loop, and `close`.
    class ServerConnection # rubocop:disable Metrics/ClassLength -- the whole API of a connection
      # The PING that `drain` waits for, as x/net's goAwayPing.
      DRAIN_PING = "\x01\x06\x01\x08\x00\x03\x03\x09".b.freeze
      # How long `drain` waits for its answer.
      DRAIN_SECONDS = 5
      private_constant :DRAIN_PING, :DRAIN_SECONDS

      # Decides about new streams, and holds those that `accept` did not return
      # yet. Internal.
      class Dispatch
        attr_writer :engine

        def initialize(admit, reject)
          @admit = admit
          @reject = reject
          @waiting = {}.compare_by_identity
        end

        def empty? = @waiting.empty?

        def admit(state) # rubocop:disable Naming/PredicateMethod -- the model asks
          stream = state.handle = ServerStream.new(@engine, state)
          return false unless @admit.nil? || @engine.callbacks.isolate { @admit.call(stream) }
          return false if state.closed?

          @waiting[state] = true
          @engine.observe(:stream_opened, stream)
          true
        end

        def reject(rejection)
          @engine.callbacks.isolate do
            reply = @reject&.call(rejection) or next
            # It is written later, when the caller may have changed it.
            reply = reply.map { |field| field.map { |text| text.dup.freeze } }
            Model.check_reply(reply, rejection.headers)
            reply
          end
        end

        # A stream that the application never got leaves nothing behind.
        def closed(state)
          @waiting.delete(state)
          @engine.model.release(state) unless state.accepted?
        end

        def take
          state, = @waiting.shift
          return unless state

          @engine.model.accept(state)
          state.handle
        end
      end
      private_constant :Dispatch

      # - `admit`: called with each new ServerStream. A false result refuses it
      #   with REFUSED_STREAM.
      # - `reject`: called with a Rejection for each request that is not
      #   delivered. May return the head of a response to it.
      # - `observer`: an Observer.
      # - `clock`: an object with `now` and `sleep(seconds)`.
      #
      # `admit`, `reject`, the observer's methods and the streams' callbacks must
      # not yield, sleep or do IO. If one raises, the connection ends with
      # INTERNAL_ERROR, and the exception is its error's `cause`.
      def initialize(io, settings: Settings::DEFAULT, limits: Limits.new, admit: nil, reject: nil, observer: nil,
                     clock: Timing::Monotonic)
        @dispatch = Dispatch.new(admit, reject)
        @engine = Engine.new(io, role: :server, settings: settings, limits: limits, dispatch: @dispatch,
                                 observer: observer, clock: clock)
        @dispatch.engine = @engine
      end

      # Serves the connection. Each stream gets a task of its own that runs the
      # block and then closes the stream. Returns nil, or the ConnectionError.
      #
      # No more blocks run at once than our `max_concurrent_streams`: a client
      # that resets its stream may open another, but the block can still run.
      #
      # Once no stream can come any more, waits for the blocks that still run.
      # They are cancelled if the connection ends first, or this task is
      # cancelled. Each gets the cancels it needs before this returns: a block
      # that defers one gets another once the connection is closed. Cancels of
      # this task wait for that close. Two cut it short, as its timeout would,
      # and end the wait for the blocks.
      #
      # If a block raises, its stream is reset with INTERNAL_ERROR and the
      # exception stays in that task, where Async logs it. Not so the
      # StreamError, ConnectionError and ContentLengthError that calls on its
      # own stream raise: the peer caused those.
      def run(&block) # rubocop:disable Metrics/MethodLength -- one sequence
        raise ArgumentError, "A block is required" unless block

        blocks = {}.compare_by_identity
        begin
          handshake
          start
          serve_streams(blocks, block)
        rescue ConnectionError => e
          # `handshake` has one of its own if the connection was closed without.
          raise unless e.equal?(error) || (error.nil? && @engine.ended?)
        ensure
          finish(blocks)
        end
        error
      end

      # Exchanges the connection prefaces. Raises the ConnectionError if that
      # fails or takes longer. `close` is still necessary then.
      def handshake(timeout: 10)
        @engine.handshake(Timing.check(timeout, :timeout))
        nil
      end

      # Starts the connection's own tasks under `parent`. They are transient.
      def start(parent: ::Async::Task.current)
        @engine.start(parent)
        nil
      end

      # Waits for the next stream. nil once there can be no more: the connection
      # ended, or `goaway` was called. A client that sent GOAWAY may still open
      # streams. When it has none left, this calls `goaway`.
      #
      # The stream limit counts open streams only. How many the caller works on,
      # with those that the client reset, is for the caller to bound.
      def accept = next_stream { true }

      # Takes no more streams, and tells the peer which was the last. Returns its
      # id, which the first call decides. The connection goes on, whatever the
      # code. Once it ended without such a call, the id still counts streams that
      # the peer opened before it left, until the reader is done.
      def goaway(code = ErrorCode::NO_ERROR, debug: "")
        @engine.step { @engine.model.goaway(code, debug) }
      end

      # Tells the peer that `goaway` will follow. Streams are still taken.
      def goaway_notice(debug: "")
        @engine.step { @engine.model.goaway_notice(debug) }
        nil
      end

      # Queues a PING with 8 bytes. Observer#ping_acknowledged gets the answer.
      def ping(payload)
        @engine.step { @engine.model.ping(payload) }
        nil
      end

      # Waits until each control frame queued before this call (GOAWAY, PING,
      # resets and so on) is written or no longer needed, such as a window update
      # for a stream that ended. Returns false if the connection ended first.
      #
      # To wait for one GOAWAY or PING, call this in a task started right after
      # it. Async runs a new task at once, before anything else can be queued.
      def flush(timeout: nil) # rubocop:disable Naming/PredicateMethod -- an action that reports its outcome
        flushed(@engine.changes.deadline(Timing.check(timeout, :timeout))) == :done
      end

      # Fails the connection: closes every stream, and queues a GOAWAY with the
      # code as the last frame. `close` is still necessary.
      def abort(code, debug: "")
        @engine.step { @engine.model.abort(code, debug) }
        nil
      end

      # Ends the connection without refusing requests that the peer sends
      # meanwhile: announces the GOAWAY, gives the peer a round trip to see
      # that, sends it, and waits for the streams and their last frames. `close`
      # is still necessary. Someone else has to `accept`.
      def drain(timeout:, debug: "") # rubocop:disable Metrics -- one sequence
        deadline = @engine.changes.deadline(Timing.check(timeout, :timeout))
        goaway_notice(debug: debug)
        @engine.expect_ping(DRAIN_PING)
        ping(DRAIN_PING)
        flushed(deadline)
        answer = [deadline, @engine.changes.deadline(DRAIN_SECONDS)].compact.min
        @engine.changes.wait(answer) { @engine.ended? || @engine.ping_answered? }
        goaway(debug: debug)
        flushed(deadline)
        # A stream ends before its last frame is written. A reset that ended one
        # is in the queue.
        @engine.changes.wait(deadline) { @engine.ended? || (stream_count.zero? && !@engine.model.writing?) } or
          raise TimeoutError, "The streams did not end in time"
        flushed(deadline)
        nil
      end

      # Ends the connection and closes the socket. Sends a GOAWAY and gives the
      # peer up to a second to leave, all within `timeout`, but does not wait
      # for streams. They end with the ConnectionError, whose `cause` is `error`.
      #
      # May be called at any time, also more than once, and from a stream's task.
      # A cancel of the caller waits until it is done. Two cancels of the task
      # in `run` cut it short, as `timeout` would.
      def close(error = nil, timeout: 1) = @engine.close(error, Timing.check(timeout, :timeout))

      # Only the part of `close` that does not touch the socket, for a caller that
      # closed it: ends every stream and cancels the connection's tasks.
      # Their end is for the caller to wait for, see `tasks` and `writers`.
      def stop(error = nil) = @engine.stop(error)

      # The task that reads the socket. nil before `start`.
      def reader = @engine.reader
      # The connection's own tasks that still run, with the reader.
      def tasks = @engine.tasks
      # The callers' tasks that write a frame, or wait for their turn to.
      def writers = @engine.writers
      # Whether the handshake is done and the connection did not end. Also true
      # after a `goaway`.
      def open? = %i[open goaway_received draining].include?(@engine.model.state)
      # The ConnectionError that ended the connection, or nil.
      def error = @engine.model.error
      # nil, or the last stream id, code and debug data of the peer's last GOAWAY.
      def goaway_received = @engine.peer_goaway
      def peer_settings = @engine.model.peer_settings
      # Streams that count towards the limit.
      def stream_count = @engine.model.stream_count

      private

      # Waits for a stream and for the block to say that there is room for it.
      def next_stream
        loop do
          if @dispatch.empty?
            break if last_stream?
          elsif yield
            return @dispatch.take
          end
          @engine.changes.wait { @dispatch.empty? ? last_stream? : yield }
        end
        goaway unless @engine.model.cutoff
        nil
      end

      # Whether no other can come. The end of the connection empties @dispatch.
      def last_stream?
        # Asked after nearly every step, so without a detour.
        model = @engine.model
        model.ended? || model.cutoff || (@engine.peer_goaway && model.stream_count.zero?)
      end

      def flushed(deadline)
        @engine.flush(deadline) or raise TimeoutError, "The control frames were not written in time"
      end

      # Returns once no stream can come any more and every block is done.
      def serve_streams(blocks, block)
        limit = @engine.model.settings.max_concurrent_streams || Float::INFINITY
        while (stream = next_stream { blocks.size < limit })
          serve(stream, blocks, block)
        end
        # A block can leave the last frame to a task that it started.
        @engine.changes.wait { (blocks.empty? && !@engine.model.writing?) || @engine.ended? }
      end

      def serve(stream, blocks, block)
        task = ::Async::Task.new(::Async::Task.current) do
          handle(stream, block)
        ensure
          blocks.delete(task)
          @engine.changes.wake
        end
        blocks[task] = true
        task.run
      end

      def handle(stream, block)
        block.call(stream)
        nil
      rescue StandardError, ScriptError => e
        return if stream.raised?(e)

        stream.reset(ErrorCode::INTERNAL_ERROR)
        raise
      ensure
        stream.close
      end

      # A block that is writing defers its first cancel, and only closing is sure
      # to end that write. The second cancel ends what else it deferred.
      #
      # Each cancel yields, and this task can be cancelled there any number of
      # times. So the closing task makes the first ones, which starts before
      # them. This task makes the second ones once the connection is closed,
      # and waits for that despite its own cancels. Leaving early would leave a
      # block that deferred running after `run`, and Async's cancel when this
      # task ends can be its first. A cancel raised here is at least the second,
      # which cuts the close short: a `close` that came first may have no
      # timeout. Two cancels also end the wait for the blocks.
      def finish(blocks)
        first = -> { blocks.keys.reject(&:cancel_deferred?).each(&:cancel) }
        ::Async::Task.current.defer_cancel do
          @engine.despite_cancels do
            # The first call makes the first cancels or leaves them to the
            # closing task. Another call would add to those it still makes, and
            # comes after a cancel, which cuts the close short.
            given = first or @engine.cut_close
            first = nil
            @engine.close(nil, 1, &given)
            blocks.keys.select(&:cancel_deferred?).each(&:cancel)
          end
          @engine.changes.wait { blocks.empty? }
        end
      end
    end
  end
end
