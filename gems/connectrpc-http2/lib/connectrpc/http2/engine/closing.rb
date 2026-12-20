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
        # A task that is writing defers its first cancel.
        def stop(error)
          @stopping = true
          lose(error)
          running = @tasks.reject { |task| task.finished? || task.current? }
          running.each(&:cancel)
          running.each { |task| task.cancel if task.cancel_deferred? }
          nil
        end

        # A task of its own does the work, so it finishes whatever happens to the
        # callers. They defer a cancel until it is done.
        def close(error, timeout)
          caller = ::Async::Task.current
          deadline = @changes.deadline(timeout)
          started = !@closer
          @reason = error if started
          @closer ||= ::Async::Task.new(caller, transient: true, finished: false) { shut_down(deadline) }
          caller.defer_cancel do
            @closer.run if started
            @closer.wait
          end
          nil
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

        def launch_control(parent)
          launch(parent) do |task|
            @control = task
            write_control
          end
        end

        def launch_reader(parent)
          launch(parent) do |task|
            @reader = task
            read_input
          end
        end

        # In a task, so that closing the connection can end it as well.
        def exchange_prefaces_by(deadline)
          launch(::Async::Task.current) do |task|
            @handshake = task
            exchange_prefaces
          end
          @changes.wait(deadline) { @shaken }
        ensure
          abandon_handshake unless @shaken
        end

        # It can be blocked on the socket, so shut that down.
        def abandon_handshake
          lose(TimeoutError.new("The handshake did not finish"))
          @transport.shutdown
          join(@handshake)
        end

        def shut_down(deadline)
          say_goodbye(deadline) unless @model.state == :closed || (@handshake && !@shaken)
        ensure
          stop(nil)
          leave
        end

        def say_goodbye(deadline)
          step { @model.goaway } unless ended? || @model.cutoff
          # `start` may not have run, or not got far.
          parent = ::Async::Task.current
          launch_control(parent) unless @control
          launch(parent) { drop_input } unless @reader
          return unless %i[written obsolete].include?(flush(deadline))

          linger = @changes.deadline(LINGER)
          @changes.wait([deadline, linger].compact.min) { @input_ended }
        end

        # Closes the socket once no fiber uses it.
        def leave
          @tasks.each { |task| join(task) }
          # A caller may still be writing.
          if @callbacks.writer
            @transport.shutdown
            @changes.wait { @callbacks.writer.nil? }
          end
        ensure
          @transport.close
        end

        def join(task)
          task&.wait
        rescue StandardError
          nil # Its own task reports it.
        end
      end
    end
  end
end
