# frozen_string_literal: true

module ConnectRPC
  module HTTP2
    class Engine
      # Every frame goes through one first-in first-out guard, which is held for
      # one frame or header block, so streams and control frames take turns.
      module Writing
        # Writes the frame that the block commits, or nothing if it returns nil.
        # `stream` is the one a caller writes on.
        #
        # A cancel before the guard is free abandons the frame, and one after
        # that waits until it is written. A second cancel, or an exception raised
        # into the fiber, can cut the frame, which ends the connection.
        def transmit(stream = nil) # rubocop:disable Metrics/MethodLength -- nested guards
          task = ::Async::Task.current
          @writers[task] = true if stream
          @guard.acquire do
            task.defer_cancel do
              @callbacks.writer = ::Fiber.current
              frame = yield
              write_frame(frame, stream) if frame
              frame
            ensure
              @callbacks.writer = nil
            end
          end
        ensure
          @writers.delete(task)
          @callbacks.run
          @changes.wake
        end

        private

        def initialize_writing(timeout)
          @guard = ::Async::Semaphore.new(1)
          @writers = {}.compare_by_identity
          @owed = ::Async::Condition.new
          return unless timeout

          @watchdog = WriteWatchdog.new(@transport, clock: @clock, timeout: timeout,
                                                    pending: -> { @model.queued - @model.settled })
        end

        def write_frame(frame, stream)
          announce(frame, stream) if stream
          @watchdog&.started
          @transport.write(frame)
          @model.complete(frame)
        rescue Exception => e # rubocop:disable Lint/RescueException -- a cancel can cut the frame too
          @model.write_failed(frame, e)
          raise
        ensure
          # Before the guard is released, which runs the next writer at once.
          @watchdog&.finished
        end

        def announce(frame, stream)
          @callbacks.isolate { @observer.stream_writing(stream, frame.type, frame.length) } if @observer
          # The model does not report this to others that write on the stream.
          @sends.wake if frame.flag_set?(::Protocol::HTTP2::END_STREAM)
        end

        # The control writer. After an error the GOAWAY is the last frame.
        def write_control
          loop do
            @owed.wait until @model.queued? || ended?
            write_owed
            break if ended?
          end
        rescue *Transport::ERRORS
          nil # The connection's error says it.
        end

        def write_owed
          transmit { @model.publish } while @model.queued?
        end

        def watch_writes
          @watchdog.wait
          lose(TimeoutError.new("A frame was not written within the frame write timeout"))
          @transport.shutdown
        end
      end
    end
  end
end
