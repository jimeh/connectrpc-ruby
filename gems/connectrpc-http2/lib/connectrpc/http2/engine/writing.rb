# frozen_string_literal: true

module ConnectRPC
  module HTTP2
    class Engine
      # Every frame goes through one first-in first-out guard, so streams and
      # control frames take turns. A turn is one write: a frame or header block, or
      # a DATA frame together with its stream's own head and trailers.
      module Writing
        # Writes what the block commits, a frame or an Array of a stream's frames,
        # or nothing if it returns nil. Below, that is the frame in either case.
        # `stream` is the one a caller writes on, and `bound` its Timing::Bound, which
        # may end the wait for the guard, but nothing after it.
        #
        # A cancel before the guard is free abandons the frame, and one after
        # that waits until it is written. A second cancel, or an exception raised
        # into the fiber, can cut the frame, which ends the connection.
        #
        # Releasing the guard runs the next writer at once, so this one settles
        # before that.
        def transmit(stream = nil, bound = nil) # rubocop:disable Metrics/AbcSize, Metrics/MethodLength -- nested guards
          task = ::Async::Task.current
          @writers[task] = true if stream
          bound&.queued = true
          @guard.acquire do
            bound&.queued = false
            task.defer_cancel do
              @callbacks.writer = ::Fiber.current
              frame = yield
              write_frame(frame, stream) if frame
              frame
            ensure
              @callbacks.writer = nil
              @writers.delete(task)
              settle
            end
          end
        ensure
          # A cancel or the bound can end the wait for the guard.
          bound&.queued = false
          @writers.delete(task)
        end

        private

        def initialize_writing(limits)
          @guard = ::Async::Semaphore.new(1)
          @writers = {}.compare_by_identity
          @owed = ::Async::Condition.new
          @watchdog = WriteWatchdog.new(@transport, clock: @clock, limits: limits,
                                                    pending: -> { @model.queued - @model.settled })
        end

        # Runs the callbacks before whoever waits for a frame whose write failed
        # learns that it is lost. So they know the connection's end by then. What
        # a callback raises can leave from here.
        def settle
          @callbacks.run
        ensure
          @model.settle_failed
          @changes.wake
        end

        # The model already counts the frame as sent, so it is written or the
        # connection ends.
        def write_frame(frame, stream)
          announce(frame, stream) if stream
          put(frame, stream)
          @model.complete(frame)
          done = true
        rescue Exception => e # rubocop:disable Lint/RescueException -- a cancel can cut the frame too
          error = e
          raise
        ensure
          # There is no exception after a `throw` from the observer.
          @model.write_failed(frame, error || IOError.new("The write was abandoned")) unless done
        end

        def put(frame, stream)
          @watchdog.started(control: stream.nil?)
          @transport.write(frame)
        ensure
          @watchdog.finished
        end

        def announce(frame, stream)
          frames = frame.is_a?(Array) ? frame : [frame]
          if @observer
            frames.each { |one| @callbacks.isolate { @observer.stream_writing(stream, one.type, one.length) } }
          end
          # The model does not report this to others that write on the stream.
          @sends.wake if frames.last.flag_set?(::Protocol::HTTP2::END_STREAM)
        end

        def launch_control(parent)
          launch(parent) do |task|
            @control = task
            write_control
          end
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
        ensure
          # Also when this task was cancelled, as nothing writes replies from now on.
          lose(IOError.new("The connection's control writer stopped")) unless ended?
        end

        def write_owed
          while @model.queued?
            overdue = @watchdog.overdue and return time_out(overdue)

            transmit { publish }
          end
        end

        # The next control frame. Its write can block, so whoever waits for a
        # frame that is dropped on the way to it learns of that now.
        def publish
          settled = @model.settled
          @model.publish
        ensure
          @changes.wake if @model.settled != settled
        end

        def watch_writes(watch)
          time_out(watch.wait)
        ensure
          # Also when this task was cancelled, as nothing bounds a write from now on.
          lose(IOError.new("The connection's write watchdog stopped")) unless ended?
        end

        # Shuts the socket down, as a write can be blocked on it.
        def time_out(message)
          lose(TimeoutError.new(message))
        ensure
          @transport.shutdown
        end
      end
    end
  end
end
