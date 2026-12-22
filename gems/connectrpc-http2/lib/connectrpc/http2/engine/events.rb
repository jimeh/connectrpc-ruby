# frozen_string_literal: true

module ConnectRPC
  module HTTP2
    class Engine
      # The model's sink: called inside its steps. What the runtime itself needs
      # happens at once. Application callbacks are queued, except the inline ones.
      module Events
        def admit(state) = @dispatch.admit(state)
        def reject(rejection) = @dispatch.reject(rejection)
        def data(state, content) = state.handle.receive(content)
        def remote_ended(state) = state.handle.peer_ended
        def stream_reset(state, code) = state.handle.peer_reset(code)

        def stream_closed(state)
          state.handle.ended
          @dispatch.closed(state)
        end

        def stream_settled = @sends.wake

        def writable
          count_streams
          @sends.wake
        end

        # Wakes the control writer first: once it wrote the frame, the watchdog has
        # nothing to wait for.
        def queued
          @owed.signal
          @watchdog.queued
        end

        def ping(payload) = observe(:ping_received, payload.dup.freeze)

        def ping_acknowledged(payload)
          @expected_ping = nil if payload == @expected_ping
          grow(payload)
          observe(:ping_acknowledged, payload.dup.freeze)
        end

        def goaway(last_id, code, debug)
          debug = debug.b.freeze
          @peer_goaway = [last_id, code, debug].freeze
          observe(:goaway_received, last_id, code, debug)
        end

        def ended(error)
          @owed.signal
          return unless @observer

          @callbacks.last(lambda do
            observer = @observer
            @observer = nil
            observer.ended(error)
          end)
        end

        # Queues an event for the observer, which gets none after `ended`.
        def observe(event, *)
          @callbacks.push(->(*values) { @observer&.public_send(event, *values) }, *) if @observer
        end

        # A caller's write has no credit. Not under the write guard, so the observer
        # is called at once.
        def credit_waiting(stream)
          step { observe(:credit_waiting, stream) } if @observer
        end

        # `ping_answered?` is false until an answer with this payload comes.
        def expect_ping(payload) = @expected_ping = payload
        def ping_answered? = @expected_ping.nil?

        private

        # A refused stream takes a slot without a call of `writable`, so this
        # also runs after each frame.
        def count_streams
          count = @model.stream_count
          observe(:capacity_changed, count) if count < @stream_count
          @stream_count = count
        end

        def callback_failed(exception)
          if ended?
            warn "connectrpc-http2: a callback raised after the connection ended: " \
                 "#{exception.message} (#{exception.class}) #{exception.backtrace&.first}"
          else
            @model.abort(ErrorCode::INTERNAL_ERROR, message: "A callback raised #{exception.class}", cause: exception)
          end
        end
      end
    end
  end
end
