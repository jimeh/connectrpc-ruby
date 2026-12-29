# frozen_string_literal: true

require "English"

module ConnectRPC
  module Async
    module Internal
      # One queued fragment and the output task's one in-flight fragment. Queue
      # ownership transfers before waking the producer; no wire-flush promise.
      class OutputBody < ::Protocol::HTTP::Body::Readable
        # The size of an envelope's prefix, which core writes on its own.
        PREFIX = 5

        attr_reader :queued_bytes, :maximum_queued_bytes

        # `join`: whether a payload is added to its envelope's prefix while that is
        # still queued, so that they are one fragment. Any fragment of the prefix's
        # size counts as one, also an empty message, which has no payload: the next
        # prefix then joins it.
        def initialize(join: false)
          super()
          @join = join
          @changed = ::Async::Condition.new
          @fragment = nil
          @queued_bytes = @maximum_queued_bytes = 0
          @ended = @closed = @retired = false
        end

        # Whether the producer closed its side, committing END_STREAM.
        def write_closed? = @ended

        # Whether the rest can be read without waiting for the producer.
        def rpc_complete? = @ended

        def write(bytes, timeout: nil)
          raise ArgumentError, "Output fragments must fit one frame" if bytes.bytesize > 16_384

          return queue(@fragment.b.append_as_bytes(bytes)) if joins?(bytes)

          expires = Internal.now + timeout if timeout
          while @fragment && !@closed && !@retired
            if expires
              waiter = ::Async::Task.current.async(finished: false) { @changed.wait }
              begin
                Internal.wait(waiter, expires)
              ensure
                Internal.cancel(waiter)
                Internal.join(waiter)
              end
            else
              @changed.wait
            end
          end
          # A cancellation that closed the output is not one of the writing task.
          raise(@error.is_a?(StandardError) ? @error : IOError.new("Output is closed")) if @closed || @ended
          raise IOError, "HTTP/2 response ended before the request" if @retired

          queue(bytes.dup)
          @changed.signal
          nil
        end

        def read
          @changed.wait until @fragment || @ended || @closed || @retired
          raise @error if @error

          fragment = @fragment
          @fragment = nil
          @queued_bytes = 0
          @changed.signal
          fragment
        end

        def close_write
          @ended = true
          @changed.signal
          nil
        end

        # The response ended while the producer's side was open. The queued
        # fragment is dropped, the output reads the end, and later writes
        # raise. Never yields: the stream's reader calls it.
        def retire
          @retired = true
          @fragment = nil
          @queued_bytes = 0
          @changed.signal
          nil
        end

        def close(error = nil)
          return if @closed

          @closed = true
          @error = error
          @fragment = nil
          @queued_bytes = 0
          @changed.signal
          nil
        end

        private

        def joins?(bytes)
          @join && !@ended && @fragment&.bytesize == PREFIX && bytes.bytesize <= 16_384 - PREFIX
        end

        def queue(fragment)
          @fragment = fragment.freeze
          @queued_bytes = fragment.bytesize
          @maximum_queued_bytes = [@maximum_queued_bytes, @queued_bytes].max
          nil
        end
      end

      # The content of a unary Connect response, all of it there from the start.
      class UnaryBody < ::Protocol::HTTP::Body::Buffered
        def rpc_complete? = true
      end

      # Publication and processing completion are independent single-assignment
      # events. The processing task owns both, including exceptional cleanup.
      class Publication
        def initialize
          @head = ::Async::Promise.new
          @completion = ::Async::Promise.new
        end

        def publish(response)
          raise LifecycleError, "Response head already published" if @published

          @published = true
          @transform&.call(response)
          @body = response&.body
          response.body = CompletionBody.new(@body, self) if response
          @head.resolve([:response, response])
          @head_ready = true
          nil
        rescue StandardError => e
          @body = response&.body
          complete(e)
          raise
        else
          abandon(@abandoned) if @abandoned
        end

        def complete(error = nil)
          return if @completed

          @completed = true
          @succeeded = error.nil?
          begin
            @body&.close(error) if error
          rescue StandardError => e
            error ||= e
          ensure
            unless @head_ready
              @head_ready = true
              @head.resolve([:error, error || IOError.new("Processing ended without a response")])
            end
            @completion.resolve(error)
          end
          nil
        end

        def on_publish(&transform)
          raise LifecycleError, "Response head already published" if @published

          previous = @transform
          @transform = lambda { |response|
            previous&.call(response)
            transform.call(response)
          }
          nil
        end

        def published? = @published
        # Whether processing has completed, without an error.
        def succeeded? = !!@succeeded

        # Whoever stops waiting here never reads the body, also not one that is
        # published later. It is closed then, so that writes to it raise instead of
        # waiting for a reader.
        def response
          begin
            tag, value = @head.wait
          rescue Exception => e # rubocop:disable Lint/RescueException -- a cancellation ends the wait too
            abandon(e)
            raise
          end
          raise value if tag == :error

          value
        end

        def wait
          error = @completion.wait
          raise error if error
        end

        private

        # Gives up the body before it closes, so that `complete` does not close one
        # again whose close raises.
        def abandon(error)
          @abandoned = error
          body = @body
          @body = nil
          body&.close(error)
          nil
        end
      end

      class CompletionBody < ::Protocol::HTTP::Body::Wrapper
        def initialize(body, publication)
          super(body || ::Protocol::HTTP::Body::Buffered.wrap([]))
          @publication = publication
        end

        # Even an empty body must retain this completion boundary.
        def empty? = false
        def length = nil

        # Whether the rest of an RPC's response can be read without waiting, and no
        # error can follow it. Only the bodies of RPCs have this method. Another, such
        # as a fallback application's, may wait between any two of its chunks.
        def rpc_complete?
          @publication.succeeded? && @body.respond_to?(:rpc_complete?) && @body.rpc_complete?
        end

        def read
          bytes = super
          @publication.wait unless bytes
          bytes
        end
      end

      # The response of a fallback application whose body streams: one that writes
      # to a stream it is called with, as a Rack body without `each` does.
      # protocol-http runs such a body from its `read` and queues what it writes
      # without a limit. Here a write waits while eight chunks are queued, so that
      # the body writes as fast as its client reads.
      class StreamingBody < ::Protocol::HTTP::Body::Wrapper
        # Only for steps that do not wait: all fibers of a thread share this.
        UNINTERRUPTED = { Object => :never }.freeze
        private_constant :UNINTERRUPTED

        # Lets the wake-up that a write is still due pass, by coming after it. Whoever
        # interrupts a wait that has just been woken leaves one behind, which would end
        # the fiber's next wait: a sleep returns, and a wait for a process never does.
        class Wakeups
          # Another scheduler than Async's need not have the queue that this takes.
          def self.flush(turn)
            new(turn).flush if ::Fiber.current_scheduler.is_a?(::Async::Scheduler)
          end

          def initialize(turn)
            @turn = turn
            @fiber = ::Fiber.current
          end

          # Another interruption that comes meanwhile takes the place of the first,
          # unless that is a cancellation. The first goes on by itself, also if it is
          # the end of the thread, which is no exception.
          def flush
            interruption = $ERROR_INFO
            begin
              pass until @sent && !@queued
            rescue Exception => e # rubocop:disable Lint/RescueException -- raised again below
              interruption = e unless interruption.is_a?(::Async::Cancel)
              retry
            end
            raise interruption unless interruption.equal?($ERROR_INFO)
          end

          # The scheduler's side, which takes this for a fiber.
          def alive? = @fiber.alive?

          def transfer
            @queued = false
            @fiber.transfer
          end

          private

          # Another thread may still be about to send the wake-up. The turn is closed
          # once it has, and only a place in the scheduler's queue taken after that
          # comes after the wake-up.
          def pass
            unless @queued
              @sent = @turn.closed?
              ::Thread.pass unless @sent
              Thread.handle_interrupt(UNINTERRUPTED) do
                ::Fiber.scheduler.push(self)
                @queued = true
              end
            end
            ::Fiber.scheduler.transfer
          end
        end
        private_constant :Wakeups

        # A few chunks wait here, since each change between a thread that writes and
        # the output can take 100 ms beside a busy thread.
        #
        # Ruby can crash when it wakes several waiters of one queue in one call, as
        # closing or resizing it does, if one of them leaves meanwhile. So only the
        # output waits for `@chunks`, and each write waits in a queue of its own, its
        # turn. Nothing waits for `@lock`: a task that is cancelled while it does can
        # leave the others waiting. Whoever has it does the work of all.
        class Queue < ::Protocol::HTTP::Body::Writable
          CHUNKS = 8

          def initialize
            super(queue: @chunks = Thread::Queue.new)
            @writes = {}.compare_by_identity
            @lock = Thread::Mutex.new
            @closed = false
          end

          def closed? = @closed

          # What was written before an error is still read.
          def read
            chunk = @chunks.pop
            advance
            raise @error if chunk.nil? && @error

            chunk
          end

          # The writer may reuse its buffer, as IO.copy_stream does. A write that is
          # interrupted takes its chunk back, unless its turn has come.
          def write(chunk)
            raise ended if closed?

            chunk = chunk.dup
            turn = nil
            begin
              advance { @writes[turn = Thread::Queue.new] = chunk }
              written = turn.pop
            ensure
              Wakeups.flush(turn) if turn && written.nil? && !withdraw(turn)
            end
            raise failed unless written
          end

          def close_write(error = nil)
            advance do
              @error ||= error
              @closed = true
            end
          end

          def close(error = nil)
            close_write(error)
            @chunks.clear
          end

          private

          # Takes back the chunk of a write, unless that has had its turn.
          def withdraw(turn)
            Thread.handle_interrupt(UNINTERRUPTED) do
              @writes.delete(turn) { return false }
              true
            end
          end

          # What a write raises that waited for the end. After a cancellation it
          # fails, so that whoever waits for its task does not go on as if it had
          # succeeded.
          def failed = @error.is_a?(StandardError) ? @error : Closed

          # What a later write raises. In a task that is the cancellation, as
          # protocol-http has it: the write may be in a cleanup, and Async goes on to
          # the tasks below one that ends cancelled.
          def ended = @error && ::Async::Task.current? ? @error : failed

          # Gives writes their turns. If another thread is at it, that one looks again
          # after it has released the lock, and so sees what was left to it. No fiber
          # switch happens in here, and a thread is not interrupted before the end.
          def advance
            Thread.handle_interrupt(UNINTERRUPTED) do
              yield if block_given?
              while behind? && @lock.try_lock
                begin
                  step while behind?
                ensure
                  @lock.unlock
                end
              end
            end
          end

          def behind?
            return true if @closed && !@chunks.closed?

            !@writes.empty? && (@closed || @chunks.size < CHUNKS)
          end

          def step
            if @closed
              @chunks.close
              turn, = @writes.shift
              give(turn, false) if turn
            elsif (turn, chunk = @writes.shift)
              @chunks.push(chunk)
              give(turn, true)
            end
          end

          def give(turn, written)
            turn.push(written)
          ensure
            turn.close
          end
        end
        private_constant :Queue

        # Returns the response, with its body wrapped if it is one that streams,
        # also below the wrappers of middleware, which hide `stream?` and `call`.
        # A body that was read before runs already, and keeps its own queue.
        def self.bound(response)
          streaming = response&.body
          streaming = streaming.body while streaming.is_a?(::Protocol::HTTP::Body::Wrapper)
          if streaming.is_a?(::Protocol::HTTP::Body::Streamable::Body) && streaming.instance_variable_get(:@block)
            response.body = new(response.body, streaming)
          end
          response
        end

        def initialize(body, streaming)
          super(body)
          @streaming = streaming
          @queue = queue = Queue.new
          streaming.define_singleton_method(:read) { queue.read }
        end

        def read
          start unless @started
          super
        end

        # Ends the writes that wait before the application's own close and its
        # callbacks run, which may wait for the writer. Async cancels the body's
        # tasks when it cancels the output, but not when the output fails. HTTP/1
        # closes the body without the cancellation.
        def close(error = nil)
          @started = true
          @cut = error || ::Async::Cancel.new("Response body was cut short") if error || !@queue.closed?
          @queue.close_write(@cut)
          @call&.cancel if error.is_a?(StandardError)
        ensure
          super
        end

        private

        # The output task counts as running until the body's tasks have ended, and
        # so holds the admission slot. A body that returns can still leave its
        # stream to a task or a thread. One that raises fails the response, unless
        # its end was already read.
        def start
          @started = true
          stream = ::Protocol::HTTP::Body::Stream.new(@streaming.instance_variable_get(:@input), @queue)
          @call = ::Async::Task.new(::Async::Task.current) do |call|
            @streaming.call(stream)
            cancel_children(call)
          rescue StandardError => e
            @queue.close_write(e)
            cancel_children(call)
            # What cut the response short is no failure of the body.
            raise unless @cut && (e.equal?(@cut) || e.is_a?(Queue::Closed))
          rescue Exception # rubocop:disable Lint/RescueException -- a body cut short never ends the response
            @queue.close_write(Queue::Closed.new("Response body was cut short"))
            raise
          end
          @call.run
        end

        # Async cancels the tasks below a call only if that ends cancelled. When the
        # response was cut short, its cleanup can end the call in another way.
        def cancel_children(call)
          call.children&.each { |child| child.cancel unless child.transient? } if @cut
        end
      end

      class ServerOutput
        def initialize(body)
          @body = body
        end

        def write(bytes, timeout: nil) = @body.write(bytes, timeout: timeout)

        # A write that raises has queued nothing.
        def atomic_writes? = true
        def abort = @body.close(IOError.new("Processing abandoned"))
      end

      class GRPCInput < Input
        def read(length, timeout: nil)
          super
        rescue ::Async::TimeoutError
          raise Error.new(:unavailable, "gRPC input operation expired"), cause: nil
        end
      end

      class GRPCServerOutput < ServerOutput
        attr_writer :headers

        def initialize(body, _trailers)
          super(body)
        end

        def write(bytes, timeout: nil)
          super
        rescue ::Async::TimeoutError
          raise Error.new(:unavailable, "gRPC output operation expired"), cause: nil
        end

        def finish(headers:)
          GRPCProtocol.check_fields!(headers)
          headers.each { |key, values| values.each { |value| @headers.add(key, value, trailer: true) } }
          @body.close_write
          nil
        end
      end

      # ALL terminal bytes wait for the original processor, including an outer
      # application's ensure. The consumer only slices already prepared bytes.
      class GRPCWebBody < OutputBody
        def initialize(publication, **)
          super(**)
          @publication = publication
          @terminal_offset = 0
        end

        def stage_terminal(bytes)
          @terminal = bytes.dup.freeze
          close_write
          nil
        end

        def read
          bytes = super
          return bytes if bytes

          @publication.wait
          return unless @terminal && @terminal_offset < @terminal.bytesize

          bytes = @terminal.byteslice(@terminal_offset, 16_384)
          @terminal_offset += bytes.bytesize
          bytes
        end

        def discard_terminal = @terminal = nil

        def close(error = nil)
          discard_terminal
          super
        end
      end

      class GRPCWebServerOutput < ServerOutput
        def finish(terminal:)
          @body.stage_terminal(terminal)
        end

        # Publication closes the body, with the error that failed processing.
        def abort = @body.discard_terminal
      end

      class StreamExchange
        def initialize(transport, operation, body)
          @transport = transport
          @operation = operation
          @body = body
          @response = operation.fetch(:response)
        end

        def response_head(timeout: nil)
          @response_head ||= perform(timeout: timeout) do
            @operation.fetch(:connection).read_response(@response)
            @input = Input.new(@response.body)
            StreamHead.new(status: @response.status, headers: Internal.headers(@response))
          end
        end

        def read(length, timeout: nil)
          response_head(timeout: timeout)
          perform(timeout: timeout) do
            bytes = @input.read(length)
            # An abort resets the stream, which ends the body of a waiting read.
            @response.stream.check_complete! unless bytes || @aborted || @operation[:grpc]
            bytes
          end
        end

        def write(bytes)
          perform { @body.write(bytes) }
          nil
        end

        def close_send
          perform { @body.close_write }
          nil
        end

        # A response that ended while the request was open does not wait for
        # the output's reset, which completes or fails within cleanup's
        # allowance.
        def finish(timeout: nil)
          stream = @response.stream
          perform(timeout: timeout) { stream.output_task&.wait unless stream.response_ended? }
          nil
        end

        def abort
          @aborted = true
          @body.close(IOError.new("Stream abandoned"))
          nil
        end

        private

        def perform(timeout: nil, &)
          @transport.send(:stream_operation, @operation, timeout: timeout, &)
        end
      end

      class GRPCStreamExchange < StreamExchange
        def response_head(timeout: nil)
          @response_head ||= perform(timeout: timeout) do
            @operation.fetch(:connection).read_response(@response)
            @input = Input.new(@response.body)
            stream = @response.stream
            raise stream.grpc_error if stream.grpc_error

            GRPCHead.new(status: @response.status, headers: stream.grpc_initial_headers,
                         end_stream: stream.grpc_initial_end_stream)
          end
        end

        def read(length, timeout: nil)
          bytes = super
          @read_eof = true if bytes.nil? || bytes.empty?
          raise @response.stream.grpc_error if @response.stream.grpc_error

          bytes
        end

        def response_trailers
          raise StreamStateError, "Trailers require response EOF" unless @read_eof

          @response.stream.grpc_trailers
        end

        def finish(timeout: nil)
          super
          stream = @response.stream
          raise stream.grpc_error if stream.grpc_error
          unless stream.grpc_initial_end_stream || stream.grpc_trailers
            raise Error.new(:internal, "Missing final gRPC HEADERS"), cause: nil
          end

          nil
        end
      end
    end
  end
end
