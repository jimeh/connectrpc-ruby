# frozen_string_literal: true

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
          raise(@error || IOError.new("Output is closed")) if @closed || @ended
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

        def response
          tag, value = @head.wait
          raise value if tag == :error

          value
        end

        def wait
          error = @completion.wait
          raise error if error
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
      # without a limit. Here a write waits until the output took the one before
      # it, so that the body writes as fast as its client reads.
      class StreamingBody < ::Protocol::HTTP::Body::Wrapper
        # Extends the tasks of a body whose response ended early. The output cancels
        # them, and so does each of their ancestors as its own cancellation ends it.
        # Only the first of these counts, as the next would interrupt the task's
        # cleanup. Any other cancellation, such as that of the connection's
        # retirement, still does.
        module CancelledOnce
          attr_writer :response_output

          def response_cancelled? = !!@response_cancelled

          def cancel(...)
            if ends_with?(::Async::Task.current?)
              return if @response_cancelled

              @response_cancelled = true
            end
            super
          end

          private

          def ends_with?(task)
            return true if task.equal?(@response_output)
            return false unless task&.cancelled?

            ancestor = parent
            ancestor = ancestor.parent until ancestor.nil? || [task, @response_output].include?(ancestor)
            task.equal?(ancestor)
          end
        end
        private_constant :CancelledOnce

        # At most one chunk waits here. A thread can write, too.
        class Queue < ::Protocol::HTTP::Body::Writable
          # The tasks that write.
          attr_reader :writers

          def initialize
            super(queue: @slot = Thread::SizedQueue.new(1))
            @writers = []
          end

          # What was written before an error is still read.
          def read
            chunk = @slot.pop
            raise @error if chunk.nil? && @error

            chunk
          end

          # The writer may reuse its buffer, as IO.copy_stream does.
          def write(chunk)
            raise @error if @error

            task = ::Async::Task.current?
            @writers << task if task
            super(chunk.dup)
          rescue ClosedQueueError
            # A task that defers its cancellation still waited.
            raise ::Async::Cancel if task.is_a?(CancelledOnce) && task.response_cancelled?

            raise @error || Closed
          ensure
            @writers.delete(task) if task
          end

          # Later writes raise the error. Those that wait go on until close_write.
          def refuse(error)
            @error ||= error # rubocop:disable Naming/MemoizedInstanceVariableName
          end

          def close_write(error = nil)
            refuse(error)
            super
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

        # If the response ends early, the body's tasks are cancelled. That, and the
        # end of other writes that wait, comes before the application's own close and
        # its callbacks, which may wait for whoever writes. Retirement can interrupt
        # this, but not skip the close.
        def close(error = nil)
          @started = true
          @ended = error.is_a?(StandardError) ? error : Queue::Closed.new("Response body has ended")
          @queue.refuse(@ended)
          cancel_tasks if @call && error
        ensure
          @queue.close_write
          super
        end

        private

        # Cancels the body's call, each task below it that waits in a write, and the
        # tasks between, which may wait for that one. It cannot wait for its parent
        # to end first, as Async would have it, since the parent's cleanup may wait
        # for it. Async cancels the others, each when its parent has ended.
        def cancel_tasks
          tasks = [@call, *@queue.writers.flat_map { |task| path_to(task) }].uniq
          tasks.each do |task|
            task.extend(CancelledOnce)
            task.response_output = ::Async::Task.current
          end
          tasks.each(&:cancel)
        end

        # The tasks from below the call to this one, or none if it is elsewhere.
        def path_to(task)
          path = []
          until task.nil? || task.equal?(@call)
            path.unshift(task)
            task = task.parent
          end
          task ? path : []
        end

        # The output task counts as running until the body's tasks have ended, and
        # so holds the admission slot. A body that returns can still leave its
        # stream to a task or a thread. One that raises fails the response, unless
        # its end was already read.
        def start
          @started = true
          stream = ::Protocol::HTTP::Body::Stream.new(@streaming.instance_variable_get(:@input), @queue)
          @call = ::Async::Task.new(::Async::Task.current) do
            @streaming.call(stream)
          rescue Exception => e # rubocop:disable Lint/RescueException -- a body cut short never ends the response
            @queue.close_write(e.is_a?(StandardError) ? e : Queue::Closed.new("Response body was cut short"))
            # What ended the response is no failure of the body.
            raise unless e.equal?(@ended)
          end
          @call.run
        end
      end

      class ServerOutput
        def initialize(body)
          @body = body
        end

        def write(bytes, timeout: nil) = @body.write(bytes, timeout: timeout)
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

        def close(error = nil)
          @terminal = nil
          super
        end
      end

      class GRPCWebServerOutput < ServerOutput
        def finish(terminal:)
          @body.stage_terminal(terminal)
        end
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
