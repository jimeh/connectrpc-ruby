# frozen_string_literal: true

module ConnectRPC
  module HTTP2
    class Engine
      # The reader. It applies whole frames, and never writes or waits for a
      # writer: the replies it owes go to the control queue. A field block is
      # decoded before the step that applies its frame, as that can take long.
      module Reading # rubocop:disable Metrics/ModuleLength -- the whole of one task
        # The reader lets other tasks run after this many reads, or once this
        # many seconds passed since it last did. Input that is already there
        # would otherwise keep every other connection waiting.
        READS = 32
        SECONDS = 0.001
        # A field list above this many bytes, or above our limit, costs the reactor
        # far more than it costs the client: 147 KB on the wire can take 48 ms to
        # decode, in turns of SECONDS. The connection that sent one then reads
        # nothing for PAUSE times as long, so that decoding takes at most a quarter
        # of the reactor's time.
        LARGE_LIST = 8_192
        PAUSE = 3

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
            pace unless ended?
          end
          read_on
          drop_input
        ensure
          end_input
        end

        # Also when this task was cancelled, as nothing is read from now on. A cancel
        # within a decode leaves a frame that the model has not received. That comes
        # last, whatever a callback raises: a host tells by an id that `goaway` returns
        # only after the end was reported that a stream was lost.
        def end_input
          @input_ended = true
          ended? ? @changes.wake : lose(IOError.new("The connection's reader stopped"))
        ensure
          step { @model.receive(@undecoded) } if @undecoded
        end

        # A write can find that the peer left before this task does. What the peer
        # sent before that is still there, and says which streams it opened.
        def read_on
          start_turn
          while @model.state == :closed && (frame = @transport.read_frame(@model.receive_frame_size))
            @model.receive(frame)
            end_turn
          end
        rescue ::Protocol::HTTP2::Error, *Transport::ERRORS
          nil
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
          @cost = nil
          frame = read { @transport.read_frame(@model.receive_frame_size) } or return
          fields = decode(frame) if frame.is_a?(::Protocol::HTTP2::HeadersFrame)
          # No other task runs from here on, so what the observer raises waits until
          # the frame is applied.
          report(frame) if @observer
          apply(frame, fields)
        rescue StandardError, ScriptError => e
          step { @model.abort(ErrorCode::INTERNAL_ERROR, message: "Could not apply a frame", cause: e) }
        end

        # `@cost` is the CPU time that a large field list took, without that of the
        # tasks that ran meanwhile.
        def apply(frame, fields)
          step do
            @model.receive(frame, fields)
            sample(frame)
            count_streams
          end
          @cost = @used + Timing::ThreadCPU.now if fields && @model.large_list?(LARGE_LIST)
        end

        def decode(frame)
          @decoding = nil
          @used = -Timing::ThreadCPU.now
          @undecoded = frame
          fields = @model.decode(frame) { share_turn }
          @undecoded = nil
          fields
        end

        # Lets other tasks run within a field block, each time SECONDS passed. They
        # see the connection as it was before the frame, and can end it. The time
        # counts from the first call, as `@turn` has the wait for the frame in it.
        def share_turn
          now = Timing::Monotonic.now
          return if now - (@decoding ||= now) < SECONDS

          @used += Timing::ThreadCPU.now
          ::Async::Task.current.yield
          @used -= Timing::ThreadCPU.now
          @decoding = start_turn
        end

        # The first callback can end the connection, and with it the observer.
        def report(frame)
          @callbacks.isolate { @observer.frame_received(frame.type, frame.stream_id, frame.length) }
          return unless frame.is_a?(::Protocol::HTTP2::ResetStreamFrame)

          @callbacks.isolate { @observer&.reset_received(frame.stream_id, frame.unpack) }
        end

        # Returns what the block read, or nil after ending the connection.
        def read
          value = yield and return value

          # Between two frames, and with nothing left to send, this is a normal end.
          # A peer that ended only its own side counts as gone too, as in x/net.
          lose(busy? ? EOFError.new("The peer closed the connection") : nil)
        rescue ::Protocol::HTTP2::Error => e
          step { @model.receive_error(e) }
          nil
        rescue *Transport::ERRORS => e
          # A peer that said goodbye may reset the connection instead of
          # closing it, also because our own GOAWAY arrived after it left.
          lose(busy? || @peer_goaway.nil? || @peer_goaway[1].positive? ? e : nil)
        end

        def busy? = @model.state == :preface || @model.unfinished?

        # Pauses after a large field list, but not while the connection closes:
        # `close` waits until this task saw the peer leave.
        def pace
          return end_turn if over? || !@cost&.positive?

          @changes.wait(@changes.deadline(PAUSE * @cost)) { over? }
          start_turn
        end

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
