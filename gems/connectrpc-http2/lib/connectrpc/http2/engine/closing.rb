# frozen_string_literal: true

module ConnectRPC
  module HTTP2
    class Engine
      # The engine's tasks and their end.
      module Closing
        # How long `close` waits for the peer to leave, as x/net's goAwayTimeout.
        LINGER = 1

        # The transport is gone, or given up if `error` is nil. While closing, it
        # no longer matters how the peer leaves. Returns nil.
        def lose(error)
          step { @model.lose(@closer ? @reason : error) }
          nil
        end

        # Ends the connection and cancels the engine's tasks, without a GOAWAY.
        def stop(error)
          @stopping = true
          lose(error)
        ensure
          cancel_tasks
        end

        # A task of its own does the work, so it finishes whatever happens to the
        # callers. They defer a cancel until it is done. The block, if any, comes
        # first.
        def close(error, timeout, &first)
          caller = ::Async::Task.current
          deadline = @changes.deadline(timeout)
          started = !@closer
          @reason = error if started
          @closer ||= ::Async::Task.new(caller, transient: true, finished: false) { shut_down(deadline, first) }
          caller.defer_cancel do
            started ? @closer.run : despite_cancels { first&.call }
            @closer.wait
          end
          nil
        end

        # Ends a `close` that is in progress as its deadline would: the closing
        # task leaves the rest of its goodbye and stops the connection, which
        # ends any write. Returns nil.
        def cut_close
          @closer.cancel if @closer&.running?
          nil
        end

        # Cancelling or joining a task yields, and this task can be cancelled
        # there any number of times. Repeats the block until it got to its end,
        # and then passes the cancel on.
        def despite_cancels
          begin
            yield
          rescue ::Async::Cancel => e
            cancel = e
            retry
          end
          raise cancel if cancel
        end

        private

        def initialize_closing
          @tasks = []
          @closer = @reason = @handshake = @control = @reader = nil
          @started = @stopping = @shaken = @input_ended = false
        end

        # Whether the connection ended or is being closed.
        def over? = ended? || @stopping || !@closer.nil?

        # The task is transient, and in `tasks` before it runs.
        def launch(parent, &)
          task = ::Async::Task.new(parent, transient: true, finished: false, &)
          @tasks << task
          task.run
        end

        # What a callback raises in here passes through, and skips no step.
        def shut_down(deadline, first)
          # The reader may be pausing, and after a GOAWAY nothing below wakes it.
          @changes.wake
          despite_cancels(&first) if first
          say_goodbye(deadline) unless @model.state == :closed || (@handshake && !@shaken)
        ensure
          begin
            stop(nil)
          ensure
            leave
          end
        end

        def say_goodbye(deadline)
          step { @model.goaway } unless ended? || @model.cutoff
          # `start` may not have run, or not got far.
          parent = ::Async::Task.current
          launch_control(parent) unless @control&.running?
          launch(parent) { drop_input } unless @reader
          return unless flush(deadline) == :done

          linger = @changes.deadline(LINGER)
          @changes.wait([deadline, linger].compact.min) { @input_ended }
        end

        # A task that is writing defers its first cancel.
        def cancel_tasks
          despite_cancels do
            running = @tasks.reject { |task| task.finished? || task.current? }
            running.reject(&:cancel_deferred?).each(&:cancel)
            running.select(&:cancel_deferred?).each(&:cancel)
          end
        end

        # Closes the socket once no fiber uses it.
        def leave
          despite_cancels do
            @tasks.each { |task| join(task) }
            # A caller may still be writing.
            if @callbacks.writer
              @transport.shutdown
              @changes.wait { @callbacks.writer.nil? }
            end
          end
        ensure
          @transport.close
        end

        def join(task)
          task&.wait
        rescue ::Async::Cancel
          raise # This task's: waiting for a cancelled one raises nothing.
        rescue Exception # rubocop:disable Lint/RescueException -- its own task reports it
          nil
        end
      end
    end
  end
end
