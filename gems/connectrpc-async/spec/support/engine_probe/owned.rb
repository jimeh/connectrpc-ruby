# frozen_string_literal: true

module EngineProbe
  # The connectrpc-http2 engine under lib/connectrpc/async/owned.rb, which
  # CONNECTRPC_ASYNC_H2_ENGINE=owned selects for the server role. No other
  # spec file knows its instance variables. Upstream's file documents what each
  # method promises; a method that this engine has no equivalent for yet is
  # left out, so an example that needs it fails with NoMethodError and lands in
  # the phase 2 work list (docs/plans/http2-engine.md).
  #
  # Other packages load this file without the engine gem, so nothing here
  # names it before an owned connection exists.
  module Owned
    NAME = "owned"
    # The engine measures no bandwidth, so no PING is its own.
    BANDWIDTH_PING = nil
    # The engine's fixed bounds; see Upstream::BOUNDS. Owners are named, not
    # referenced, for the reason above. The engine has no constant for the
    # control frames it may owe: Limits#control_frames sets them.
    BOUNDS = {
      read_batch: ["ConnectRPC::HTTP2::Engine::Reading", :READS],
      read_slice: ["ConnectRPC::HTTP2::Engine::Reading", :SECONDS],
      write_progress: ["ConnectRPC::HTTP2::Transport", :LINUX]
    }.freeze
    # The approved changes of engine_inventory.yml that this engine makes.
    CHANGES = %w[content-length peer-reset-discard connection-credit credit-coalescing].freeze

    class << self
      def adapter = AsyncHelpers::INTERNAL::H2.const_get(:Owned)
      def loaded? = AsyncHelpers::INTERNAL::H2.const_defined?(:Owned, false)

      def connection?(object) = loaded? && object.is_a?(adapter::Connection)
      def stream?(object) = loaded? && object.is_a?(adapter::Stream)
      def body?(object) = loaded? && object.is_a?(adapter::Input)
      def server?(connection) = connection?(connection)

      # The connection Host would make on `io` with `settings`, without a
      # resource or admission, its reader started. Its connection window is
      # 65,536, the target of upstream's: the engine sends the byte above the
      # RFC's 65,535 in a WINDOW_UPDATE at once (the connection-credit change).
      def server(io, settings, parent:)
        values = settings.to_h
        ids = ::Protocol::HTTP2::Settings
        connection = adapter.server(
          IO::Stream(io), resource: nil, admission: nil,
                          stream_limit: values.fetch(ids::MAXIMUM_CONCURRENT_STREAMS, 100),
                          max_header_list_size: values.fetch(ids::MAXIMUM_HEADER_LIST_SIZE, 65_536),
                          windows: { stream: values.fetch(ids::INITIAL_WINDOW_SIZE, 65_535), connection: 65_536 },
                          clock: ::ConnectRPC::HTTP2::Timing::Monotonic, control_timeout: nil, write_timeout: nil
        )
        connection.setup
        connection.instance_variable_get(:@h2).start(parent: parent)
        connection
      end

      # A stream on a connection that never read its peer's preface has no
      # engine stream, so there is none to give.
      def server_stream(_io) = raise(NotImplementedError, "the owned engine makes streams only from a peer's HEADERS")

      # [:reader_starting, connection], [:reader_started, connection, reader]
      # or [:disposing, connection, error].
      def lifecycle(event)
        return unless loaded? && event.defined_class == adapter::Connection

        case event.method_id
        when :start_reading
          event.event == :call ? [:reader_starting, event.self] : [:reader_started, event.self, event.self.reader_task]
        when :finish_close
          [:disposing, event.self, event.binding.local_variable_get(:error)] if event.event == :call
        end
      end

      def intercept(object, &) = object.extend(Module.new(&))
    end

    # A server connection.
    class ConnectionProbe
      def initialize(connection)
        @connection = connection
      end

      def client? = false

      def streams = live.sort_by { |stream| stream.engine.id }
      def stream_ids = streams.map { |stream| stream.engine.id }
      def stream(id) = streams.find { |stream| stream.engine.id == id } || raise(KeyError, "no stream #{id}")
      def next_request = @connection.send(:accept_request)

      # Credit queued for a WINDOW_UPDATE counts as granted, as upstream's
      # reserved credit does; credit below the quarter that queues it does not.
      def send_window = model.instance_variable_get(:@send_window)
      def receive_window = model.instance_variable_get(:@receive_window) + queued_connection_credit
      def receive_window_target = model.instance_variable_get(:@limits).connection_window
      def stream_receive_window = model.settings.initial_window_size
      def peer_stream_window = model.peer_settings.initial_window_size
      def grows_windows? = false

      def withhold_connection_credit = Owned.intercept(model) { define_method(:return_connection_credit) { nil } }

      def writer_tasks = @connection.writer_tasks
      def waiting_writers = engine.instance_variable_get(:@guard).waiting.size

      # The block runs as a writer that commits no frame.
      def hold_writes
        engine.transmit do
          yield
          nil
        end
      end

      def socket=(io)
        engine.instance_variable_get(:@transport).instance_variable_set(:@io, io)
      end

      private

      def live = @connection.instance_variable_get(:@live).values
      def engine = @connection.instance_variable_get(:@h2).instance_variable_get(:@engine)
      def model = engine.model

      def queued_connection_credit
        model.instance_variable_get(:@receive_credit_queued) ? model.instance_variable_get(:@receive_credit) : 0
      end
    end

    # A server stream.
    class StreamProbe
      def initialize(stream)
        @stream = stream
      end

      def send_window = state.send_window
      def receive_window = state.receive_window + (state.credit_queued ? state.credit : 0)
      # Credit not yet written in a WINDOW_UPDATE, queued or not (the
      # credit-coalescing change).
      def pending_credit = state.credit
      def receive_window_capacity = @stream.engine.instance_variable_get(:@engine).model.settings.initial_window_size
      def open? = state.state == :open
      def peer_ended? = state.state == :half_closed_remote

      # A 200 without a body, after which the caller is done: the engine
      # resets a stream whose request did not end only once it is closed.
      def finish
        @stream.engine.write_headers([[":status", "200"]], end_stream: true)
        @stream.engine.close
      end

      def input = @stream.instance_variable_get(:@input)
      def output_task = @stream.output_task
      def stop_output = @stream.stop_output

      private

      def state = @stream.engine.instance_variable_get(:@state)
    end

    # A request body.
    class BodyProbe
      def initialize(body)
        @body = body
      end

      # A body that let go of its stream retains nothing.
      def chunks = engine_stream ? buffer.instance_variable_get(:@chunks) : []
      def detached? = @body.instance_variable_get(:@stream).nil?

      def reader_waiting?
        !engine_stream&.instance_variable_get(:@arrivals)&.instance_variable_get(:@waiting).to_h.empty?
      end

      private

      def engine_stream = @body.instance_variable_get(:@stream)&.engine
      def buffer = engine_stream.instance_variable_get(:@buffer)
    end
  end
end
