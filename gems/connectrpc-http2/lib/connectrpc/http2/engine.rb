# frozen_string_literal: true

require_relative "engine/events"
require_relative "engine/reading"
require_relative "engine/writing"
require_relative "engine/closing"
require_relative "engine/growing"

module ConnectRPC
  module HTTP2
    # Drives the protocol model over a socket: one task reads, the streams'
    # callers and one control task write. Internal, and the same for both roles.
    #
    # - `model` changes only inside `step`, or under the write guard in
    #   `transmit`. Neither yields before the change is complete.
    # - `changes` wakes whoever waits for the connection, and `sends` whoever
    #   waits for credit or for a stream's last frame.
    class Engine
      include Events
      include Reading
      include Writing
      include Closing
      include Growing

      attr_reader :model, :callbacks, :changes, :sends, :clock, :reader, :peer_goaway

      # `dispatch` decides about new streams: see ServerConnection::Dispatch.
      def initialize(io, role:, settings:, limits:, dispatch:, observer:, clock:) # rubocop:disable Metrics
        raise ArgumentError, "observer must be an Observer" unless observer.nil? || observer.is_a?(Observer)

        @dispatch = dispatch
        @observer = observer
        @clock = clock
        @model = Model::Connection.new(role: role, settings: settings, limits: limits, sink: self)
        @callbacks = Callbacks.new { |exception| callback_failed(exception) }
        @changes = Timing::Waits.new(clock)
        @sends = Timing::Waits.new(clock)
        @transport = Transport.new(io)
        @stream_count = 0
        @peer_goaway = @expected_ping = nil
        initialize_writing(limits)
        initialize_growing(settings, limits, clock)
        initialize_closing
      end

      # Runs the block, one change of the model, then what it caused.
      def step(&)
        @callbacks.step(&)
      ensure
        @changes.wake
      end

      # The same for a change that concerns only the content of a stream. Whoever
      # waits for the connection needs to look only if it ended that or a stream.
      def content_step(&)
        streams = @model.stream_count
        @callbacks.step(&)
      ensure
        @changes.wake if ended? || @model.stream_count != streams
      end

      def ended? = @model.ended?

      # The caller tasks that write, or wait to.
      def writers = @writers.keys

      # The engine's own tasks that still run.
      def tasks = [*@tasks, @closer].compact.reject(&:finished?)

      # Raises a ConnectionError unless the peer's preface and first SETTINGS
      # arrived, and ours were written, in time. It is not the connection's
      # error if that was closed without one.
      def handshake(timeout)
        raise StateError, "The handshake already started, or the connection ended" if @handshake || over?

        exchange_prefaces_by(@changes.deadline(timeout))
        return unless ended?

        error = @model.error || ConnectionError.new("The connection was closed")
        raise error, cause: error.cause
      end

      # Starting a task yields, and nothing more is started once the connection
      # ended or is closing.
      def start(parent)
        raise StateError, "The connection is not ready to start" if @started || @model.state == :preface

        @started = true
        launch_control(parent) unless over?
        @watchdog.watches.each { |watch| launch(parent) { watch_writes(watch) } unless over? }
        launch_reader(parent) unless over?
      end

      # :done once each frame queued before this call is written or no longer
      # needed, :lost if the connection ended before one was. nil at the deadline.
      def flush(deadline)
        pending = @model.pending
        result = @model.frames_lost? ? :lost : :done
        @changes.wait(deadline) do
          while (status = pending.first&.status)
            result = :lost if status == :lost
            pending.shift
          end
          result if pending.empty?
        end
      end
    end
  end
end
