# frozen_string_literal: true

require "protocol/http2"

module EngineProbe
  # Today's engine: async-http's connection and protocol-http2 under the
  # wrappers in lib/connectrpc/async/connection.rb. No other spec file knows
  # their instance variables, private methods or classes. Every hook adds to
  # the ones already on its object and runs on the fiber that reached it.
  module Upstream
    INTERNAL = AsyncHelpers::INTERNAL
    NAME = "upstream"
    BANDWIDTH_PING = INTERNAL::BDPEstimator::PING
    # Frames and seconds a reader applies before it yields, control frames
    # that may wait to be written, and whether a blocked write's progress can
    # be sampled on this platform.
    BOUNDS = {
      read_batch: [INTERNAL::ServerConnection, :READ_BATCH],
      read_slice: [INTERNAL::ServerConnection, :READ_SLICE],
      queued_control_frames: [INTERNAL::ControlWriter, :MAX_PENDING],
      write_progress: [INTERNAL::WriteWatchdog, :TCP_INFO]
    }.freeze

    class << self
      def connection?(object) = INTERNAL::Connection === object # rubocop:disable Style/CaseEquality -- any traced self
      def stream?(object) = object.is_a?(INTERNAL::Stream)
      def server?(connection) = connection.is_a?(INTERNAL::ServerConnection)
      def body?(_object) = false

      def server(io, settings, parent:)
        connection = INTERNAL::ServerConnection.new(IO::Stream(io))
        connection.read_connection_preface(settings)
        connection.read_in_background(parent: parent)
        connection
      end

      def client(io, settings, parent:)
        connection = INTERNAL::ClientConnection.new(IO::Stream(io))
        connection.send_connection_preface(settings)
        connection.read_in_background(parent: parent)
        connection
      end

      # The value of a bound, and its replacement in `example`.
      def bound(name) = BOUNDS.fetch(name).then { |owner, constant| owner.const_get(constant) }
      def stub_bound(example, name, value) = example.stub_const(BOUNDS.fetch(name).join("::"), value)

      # This engine's reader never pauses.
      def without_header_list_pause(_example) = nil

      def server_stream(io) = INTERNAL::RequestStream.create(INTERNAL::ServerConnection.new(IO::Stream(io)), 1)
      def client_stream(io) = INTERNAL::ClientConnection.new(IO::Stream(io)).create_response.stream

      # [:reader_starting, connection], [:reader_started, connection, reader]
      # or [:disposing, connection, error].
      def lifecycle(event)
        case event.method_id
        when :read_in_background
          return unless event.defined_class == INTERNAL::Connection

          event.event == :call ? [:reader_starting, event.self] : [:reader_started, event.self, event.return_value]
        when :finish_close
          return unless event.event == :call && connection?(event.self)

          [:disposing, event.self, event.binding.local_variable_get(:error)]
        end
      end

      # Overrides methods of one object. Unlike define_singleton_method, a
      # second hook wraps the first rather than replacing it.
      def intercept(object, &) = object.extend(Module.new(&))
    end

    # Whether the reader itself writes the GOAWAY for an error it found, so that
    # it can retire the connection before `start_reading` returns.
    READER_WRITES_GOAWAY = true
    # Whether the server sends its own GOAWAY before it closes a connection that
    # the peer's GOAWAY ended with no stream open.
    ANSWERS_GOAWAY = false

    # Today's engine has no CHANGES: every expectation is its own.
    CHANGES = [].freeze

    # A connection of either role.
    class ConnectionProbe
      def initialize(connection)
        @connection = connection
      end

      def client? = !Upstream.server?(@connection)

      # The open streams, oldest first.
      def streams = @connection.streams.values.sort_by(&:id)
      def stream_ids = streams.map(&:id)
      def stream(id) = @connection.streams.fetch(id)
      # The highest stream id the peer has opened, refused ones included.
      def highest_peer_stream_id = @connection.remote_stream_id
      # The next request the reader queued for dispatch, and how many wait.
      def next_request = @connection.requests.dequeue
      def queued_requests = @connection.requests.size

      # Flow control, in bytes. The target is what the connection's receive
      # window is refilled to.
      def send_window = @connection.remote_window.available
      def receive_window = @connection.local_window.available
      def receive_window_target = @connection.local_window.desired
      # The stream window last written to the peer in SETTINGS, the one new
      # streams get, and the peer's own.
      def announced_stream_window = @connection.local_settings.pending.initial_window_size
      def stream_receive_window = @connection.stream_receive_window
      def peer_stream_window = @connection.remote_settings.initial_window_size

      # Window growth: the bandwidth estimate, nil before a sample, and its
      # ceiling. `frozen` samples all measure the same bandwidth, so growth
      # depends only on their sizes.
      def grows_windows? = !bandwidth.nil?
      def bandwidth_estimate = bandwidth.estimate
      def receive_window_limit = bandwidth.instance_variable_get(:@limit)
      def freeze_bandwidth_clock = bandwidth.instance_variable_set(:@clock, Struct.new(:now).new(0.0))

      # Stops returning connection credit for DATA the reader applies.
      def withhold_connection_credit = hook { define_method(:request_window_update) { nil } }

      # The tasks writing or waiting to write frames, and how many wait for
      # another to finish its frame.
      def writer_tasks = @connection.writers.keys
      def waiting_writers = @connection.instance_variable_get(:@frame_guard).waiting.size
      # Runs the block as one of those tasks: no other frame is written
      # meanwhile. Raises IOError once the connection retires.
      def hold_writes(&) = @connection.synchronize(&)
      # Control frames queued behind the one being written.
      def queued_control_frames = control_writer.instance_variable_get(:@queue).size
      # Queues a REFUSED_STREAM reset for a stream the peer has not opened, as
      # for one above a drain's cutoff. `wait` on the result is true once it is
      # written, and false if it was dropped.
      def queue_refusal(stream_id) = control_writer.refuse(stream_id)

      # Tries to write, as the response on `stream` or the host would. Yields if
      # a frame could start, and raises IOError if the connection refuses it, as
      # it does once it retires. The connection may be no use after it.
      def late_write(_stream, &) = hold_writes(&)
      # Whether retirement closed the connection's protocol state. A socket that
      # ended is not enough.
      def stopped? = @connection.closed?

      # Reads from and writes to `io` from now on.
      def socket=(io)
        @connection.stream.instance_variable_set(:@io, io)
      end

      # Yields each frame written on its own and a proc that writes it, at the
      # point its task hands it to the connection and nothing is encoded. That
      # includes DATA but no header block. The control writer already holds
      # the connection then.
      def around_frame(&block)
        hook { define_method(:write_frame) { |frame| block.call(frame, -> { super(frame) }) } }
      end

      # Yields a proc that writes the GOAWAY or keepalive PING about to be sent.
      def around_goaway(&) = around(:send_goaway, &)
      def around_keepalive_ping(&) = around(:send_ping, &)

      # Yields each frame once it is in the socket, while its writer still
      # holds the connection.
      def after_flush(&block)
        written = []
        Upstream.intercept(@connection.framer) do
          define_method(:write_frame) { |frame| super(frame).tap { written << frame } }
          define_method(:flush) do
            super().tap { block.call(written.shift) until written.empty? }
          end
        end
      end

      # Yields a proc that reads and applies the next frame. This and
      # on_frame_read start with the reader's next read: a read that is already
      # waiting for its frame goes unseen.
      def around_read(&block) = hook { define_method(:read_frame) { |&apply| block.call(-> { super(&apply) }) } }

      # Yields each frame the reader read, before it is applied.
      def on_frame_read(&block)
        hook do
          define_method(:read_frame) do |&apply|
            super() do |frame|
              block.call(frame)
              apply&.call(frame)
            end
          end
        end
      end

      # Yields the error code of each RST_STREAM received, before it is applied.
      def on_reset_received(&block)
        hook { define_method(:receive_reset_stream) { |frame| block.call(frame.unpack).then { super(frame) } } }
      end

      # Yields each PING the reader read and a proc that applies it.
      def around_ping(&block) = hook { define_method(:receive_ping) { |frame| block.call(frame, -> { super(frame) }) } }

      # Yields each stream the connection creates from now on.
      def on_stream_created(&block)
        hook do
          define_method(:create_stream) { |*args, &make| super(*args, &make).tap { |stream| block.call(stream) } }
        end
      end

      # Yields a proc that does a finished request's post-delivery work.
      def around_request_cleanup(&) = around(:finish_request, &)

      # Yields the error the connection is disposed of with, once per disposal.
      def on_dispose(&block)
        hook { define_method(:finish_close) { |error = nil| block.call(error).then { super(error) } } }
      end

      # Makes the connection's close, or its disposal after that, raise.
      def fail_close(error) = hook { define_method(:close!) { |*| raise error } }
      def fail_disposal(error) = hook { define_method(:finish_close) { |*| raise error } }

      private

      def hook(&) = Upstream.intercept(@connection, &)

      def around(name, &block)
        hook do
          define_method(name) { |*args, **options| block.call(-> { super(*args, **options) }) }
        end
      end

      def bandwidth = @connection.instance_variable_get(:@bandwidth)
      def control_writer = @connection.control_writer
    end

    # A stream of either role.
    class StreamProbe
      def initialize(stream)
        @stream = stream
      end

      def send_window = @stream.remote_window.available
      def receive_window = @stream.local_window.available
      def receive_window_capacity = @stream.local_window.capacity
      # Whether the peer has spent over half the window, so that reading all
      # its input returns credit.
      def receive_credit_due? = @stream.local_window.limited?
      # Whether neither half has ended, and whether only the peer's has.
      def open? = @stream.state == :open
      def peer_ended? = @stream.state == :half_closed_remote

      # Ends our half with nothing more to send: a 200 without a body, or the
      # end of a request body.
      def finish
        if @stream.is_a?(INTERNAL::RequestStream)
          send_fields([[":status", "200"]], end_stream: true)
        else
          @stream.send_data(nil, ::Protocol::HTTP2::END_STREAM)
        end
      end

      # Marks the call as gRPC, which checks each field block we send.
      def grpc! = @stream.grpc_mark!

      # The gRPC failure the stream's own checks recorded, or nil.
      def grpc_error = @stream.grpc_error

      # Checks and sends one block of header or trailer fields.
      def send_fields(fields, end_stream: false)
        @stream.send_headers(fields, end_stream ? ::Protocol::HTTP2::END_STREAM : 0)
      end

      # The body the peer's DATA is queued in.
      def input = @stream.instance_variable_get(:@input)
      # The task writing our body.
      def output_task = @stream.is_a?(INTERNAL::RequestStream) ? @stream.response_task : @stream.output_task
      def stop_output = @stream.response_output.stop(nil)
      # The body that task reads.
      def output_body = @stream.instance_variable_get(:@output).instance_variable_get(:@body)

      # Yields the error a stream closed with, or nil.
      def on_closed(&block) = hook { define_method(:closed) { |error| super(error).tap { block.call(error) } } }
      # Yields once a request's dispatch has finished with the stream.
      def on_dispatched(&block) = hook { define_method(:dispatched!) { super().tap { block.call } } }

      # Yields the byte count of each DATA frame taken as body, before it is.
      def on_body_data(&block)
        hook { define_method(:process_data) { |frame| block.call(frame.length).then { super(frame) } } }
      end

      # Yields before input the application took returns its credit.
      def on_credit_returned(&block)
        hook { define_method(:reclaim_input) { |amount| block.call.then { super(amount) } } }
      end

      # Yields once the stream's HEADERS are written, while their writer still
      # holds the connection.
      def after_headers(&block) = hook { define_method(:send_headers) { |*args| super(*args).tap { block.call } } }

      # Yields once a DATA frame without END_STREAM is written, while its
      # writer still holds the connection.
      def after_data(&block)
        hook do
          define_method(:write_data) do |data, flags = 0, **options|
            super(data, flags, **options).tap { block.call unless flags.anybits?(::Protocol::HTTP2::END_STREAM) }
          end
        end
      end

      # Yields a proc that ends the body's output: END_STREAM, or a reset.
      def around_finish(&block) = hook { define_method(:finish_output) { |*args| block.call(-> { super(*args) }) } }

      # Makes the body's next write raise before it waits for the connection.
      def fail_write(error) = hook { define_method(:available_frame_size) { |*| raise error } }

      # Collects each header block given to the serializer, and writes none.
      def capture_header_blocks
        blocks = []
        hook do
          define_method(:write_headers) do |fields, *|
            blocks << fields
            ::Protocol::HTTP2::HeadersFrame.new(id)
          end
        end
        blocks
      end

      # Yields before the body waits for send credit, or before a dispatch
      # worker that retirement stopped waits for the body's close to start.
      def on_credit_wait(&block)
        hook_output { define_method(:await_credit) { |stream| block.call.then { super(stream) } } }
      end

      def on_close_wait(&block) = hook_output { define_method(:await_closing) { block.call.then { super() } } }

      private

      def hook(&) = Upstream.intercept(@stream, &)

      # The output is built when the response is sent, so hook its class.
      def hook_output(&)
        hook { define_method(:output_class) { Class.new(super(), &) } }
      end
    end

    # A request or response body: async-http's Writable, or one of ours.
    class BodyProbe
      def initialize(body)
        @body = body
      end

      # The chunks queued and not read yet.
      def chunks
        queue = @body.instance_variable_get(:@queue)
        # Stock Writable uses Thread::Queue. Drain/requeue only in this intended-red
        # observation, after a wire barrier and with no consumer running.
        return queue.instance_variable_get(:@chunks) unless queue.is_a?(Thread::Queue)

        Array.new(queue.size) { queue.pop(true) }.tap { |values| values.each { |value| queue.push(value) } }
      end

      # Whether the body let go of its stream, so nothing can return credit on it.
      def detached? = @body.instance_variable_get(:@stream).nil?

      def reader_waiting?
        @body.instance_variable_get(:@queue).instance_variable_get(:@changed).waiting?
      end
    end
  end
end
