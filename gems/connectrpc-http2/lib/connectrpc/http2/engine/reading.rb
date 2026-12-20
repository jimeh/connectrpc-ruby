# frozen_string_literal: true

module ConnectRPC
  module HTTP2
    class Engine
      # The reader. It applies whole frames, and never writes or waits for a
      # writer: the replies it owes go to the control queue.
      module Reading
        # The reader lets other tasks run after this many reads, or once this
        # many seconds passed since it last did. Input that is already there
        # would otherwise keep every other connection waiting.
        READS = 32
        SECONDS = 0.001

        private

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
        ensure
          @transport.shutdown
          join(@handshake)
        end

        def exchange_prefaces # rubocop:disable Metrics/MethodLength -- one sequence
          if read { @transport.read_preface }
            write_owed
            receive_frame
          end
          # The SETTINGS ACK, or the GOAWAY that says what was wrong.
          write_owed
          done = true
        rescue *Transport::ERRORS
          nil # The connection's error says it.
        ensure
          @shaken = true
          done || ended? ? @changes.wake : lose(IOError.new("The handshake was interrupted"))
        end

        def launch_reader(parent)
          launch(parent) do |task|
            @reader = task
            read_input
          end
        end

        def read_input
          start_turn
          until ended?
            receive_frame
            end_turn unless ended?
          end
          drop_input
        ensure
          # Also when this task was cancelled, as nothing is read from now on.
          @input_ended = true
          ended? ? @changes.wake : lose(IOError.new("The connection's reader stopped"))
        end

        # Closing a socket with unread input resets it, and the peer could lose
        # the final GOAWAY. After an error the framing is unknown, so this reads
        # bytes.
        def drop_input
          start_turn
          end_turn while @transport.discard
        rescue *Transport::ERRORS
          nil
        ensure
          @input_ended = true
          @changes.wake
        end

        def receive_frame
          frame = read { @transport.read_frame(@model.receive_frame_size) } or return
          @callbacks.isolate { @observer.frame_received(frame.type, frame.stream_id, frame.length) } if @observer
          step do
            @model.receive(frame)
            count_streams
          end
        rescue StandardError, ScriptError => e
          step { @model.abort(ErrorCode::INTERNAL_ERROR, message: "Could not apply a frame", cause: e) }
        end

        # Returns what the block read, or nil after ending the connection.
        def read
          yield || input_over
        rescue ::Protocol::HTTP2::Error => e
          step { @model.receive_error(e) }
          nil
        rescue *Transport::ERRORS => e
          # A peer that said goodbye may reset the connection instead of
          # closing it, also because our own GOAWAY arrived after it left.
          lose(busy? || @peer_goaway.nil? || @peer_goaway[1].positive? ? e : nil)
        end

        # Between two frames, and without a stream, this is a normal end.
        def input_over
          return lose(EOFError.new("The peer closed the connection")) if busy?

          # The peer may have ended only its own side, and still read the last frame
          # of a stream.
          @changes.wait { ended? || !@model.delivering? }
          lose(nil) unless ended?
        end

        def busy? = @model.state == :preface || @model.stream_count.positive?

        def start_turn
          @reads = 0
          @turn = Timing::Monotonic.now
        end

        # Counts a read and the time it took, with the wait for input.
        def end_turn
          return if (@reads += 1) < READS && Timing::Monotonic.now - @turn < SECONDS

          ::Async::Task.current.yield
          start_turn
        end
      end
    end
  end
end
