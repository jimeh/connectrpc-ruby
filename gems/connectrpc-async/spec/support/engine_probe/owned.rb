# frozen_string_literal: true

require "socket"

module EngineProbe
  # The connectrpc-http2 engine under lib/connectrpc/async/owned.rb, which
  # CONNECTRPC_ASYNC_H2_ENGINE=owned selects for the server role. No other
  # spec file knows its instance variables. Upstream's file documents what each
  # method promises, and a method here notes only where it differs. A method
  # that this engine has no equivalent for yet is left out, so an example that
  # needs it fails with NoMethodError and lands in the phase 2 work list
  # (docs/plans/http2-engine.md).
  #
  # Hooks extend the adapter's objects or the engine's, as Upstream's do. The
  # one change to a class, RecordOutput below, only records what `respond`
  # gets. The blocks of on_stream_created, on_body_data, on_credit_returned
  # and the hooks on the engine's model run inside one of its steps, where
  # nothing may yield.
  #
  # Other packages load this file without the engine gem, so nothing here
  # names it before an owned connection exists.
  module Owned
    NAME = "owned"
    # What the engine measures bandwidth with, written out for the reason above.
    BANDWIDTH_PING = [2, 4, 16, 16, 9, 14, 7, 7].pack("C*").freeze
    # The engine's fixed bounds; see Upstream::BOUNDS. Owners are named, not
    # referenced, for the reason above. The engine has no constant for the
    # control frames it may owe: Limits#control_frames sets them, so
    # `stub_bound` replaces the value the adapter passes.
    BOUNDS = {
      read_batch: ["ConnectRPC::HTTP2::Engine::Reading", :READS],
      read_slice: ["ConnectRPC::HTTP2::Engine::Reading", :SECONDS],
      queued_control_frames: :control_frames,
      write_progress: ["ConnectRPC::HTTP2::Transport", :LINUX]
    }.freeze
    # The control writer sends it, and the adapter's reader task waits for that.
    READER_WRITES_GOAWAY = false
    # Whether the server sends its own GOAWAY before it closes a connection that
    # the peer's GOAWAY ended with no stream open.
    ANSWERS_GOAWAY = true
    # The approved changes of engine_inventory.yml that this engine makes.
    CHANGES = %w[content-length peer-reset-discard peer-reset-code connection-credit credit-coalescing
                 abandoned-request header-list-pause].freeze
    # The request whose HEADERS `server_stream` writes for its peer.
    REQUEST = [[":method", "POST"], [":scheme", "http"], [":authority", "localhost"], [":path", "/"]].freeze

    class << self
      def adapter = AsyncHelpers::INTERNAL::H2.const_get(:Owned)
      def loaded? = AsyncHelpers::INTERNAL::H2.const_defined?(:Owned, false)

      def connection?(object) = loaded? && object.is_a?(adapter::Connection)
      def stream?(object) = loaded? && (object.is_a?(adapter::Stream) || object.is_a?(Refused))
      def body?(object) = loaded? && object.is_a?(adapter::Input)
      def server?(connection) = connection?(connection)

      # The value of a bound, and its replacement in `example`.
      def bound(name)
        owner, constant = BOUNDS.fetch(name)
        constant ? Object.const_get(owner).const_get(constant) : ::ConnectRPC::HTTP2::Limits.new.public_send(owner)
      end

      def stub_bound(example, name, value)
        owner, constant = BOUNDS.fetch(name)
        return example.stub_const("#{owner}::#{constant}", value) if constant

        limits = ::ConnectRPC::HTTP2::Limits
        example.allow(limits).to example.receive(:new).and_wrap_original do |make, **values|
          make.call(**values, owner => value)
        end
      end

      def without_header_list_pause(example) = example.stub_const("ConnectRPC::HTTP2::Engine::Reading::PAUSE", 0)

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

      # The engine makes a stream only from a peer's HEADERS, so this one comes
      # from a connection on a socket pair whose other end has sent the preface
      # and REQUEST, without END_STREAM. `io` gets nothing: the connection
      # keeps that other end, which never reads. Outside a reactor, the
      # connection ends with the one this starts.
      def server_stream(io)
        return Sync { server_stream(io) } unless Async::Task.current?

        local, peer = UNIXSocket.pair
        request(peer)
        connection = server(local, {}, parent: Async::Task.current)
        connection.instance_variable_set(:@probe_peer, peer)
        connection.send(:accept_request).stream
      end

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

      # The frames of one write.
      def frames(written) = written.is_a?(Array) ? written : [written]

      private

      def request(socket)
        framer = ::Protocol::HTTP2::Framer.new(IO::Stream(socket))
        framer.write_connection_preface
        framer.write_frame(::Protocol::HTTP2::SettingsFrame.new.tap { |settings| settings.pack([]) })
        block = String.new.b
        ::Protocol::HPACK::Compressor.new(block).encode(REQUEST)
        headers = ::Protocol::HTTP2::HeadersFrame.new(1, ::Protocol::HTTP2::END_HEADERS)
        headers.pack(block)
        framer.write_frame(headers)
        framer.flush
      end
    end

    # A server connection.
    class ConnectionProbe # rubocop:disable Metrics/ClassLength -- one probe per engine
      CODES = ::Protocol::HTTP2::Error

      def initialize(connection)
        @connection = connection
      end

      def client? = false

      def streams = live.sort_by { |stream| stream.engine.id }
      def stream_ids = streams.map { |stream| stream.engine.id }
      def stream(id) = streams.find { |stream| stream.engine.id == id } || raise(KeyError, "no stream #{id}")
      def highest_peer_stream_id = model.instance_variable_get(:@highest_id)
      def next_request = @connection.send(:accept_request)
      # Streams the engine admitted that `accept` has not returned yet.
      def queued_requests = h2.instance_variable_get(:@dispatch).instance_variable_get(:@waiting).size

      # Credit queued for a WINDOW_UPDATE counts as granted, as upstream's
      # reserved credit does; credit below the quarter that queues it does not.
      def send_window = model.instance_variable_get(:@send_window)
      def receive_window = model.instance_variable_get(:@receive_window) + queued_connection_credit
      def receive_window_target = model.instance_variable_get(:@connection_window)
      # The engine has one value for both: what it last wrote in SETTINGS.
      def announced_stream_window = model.settings.initial_window_size
      def stream_receive_window = announced_stream_window
      def peer_stream_window = model.peer_settings.initial_window_size

      def grows_windows? = !bandwidth.nil?
      def bandwidth_estimate = bandwidth.estimate
      def receive_window_limit = bandwidth.instance_variable_get(:@limit)
      def freeze_bandwidth_clock = bandwidth.instance_variable_set(:@clock, Struct.new(:now).new(0.0))

      def withhold_connection_credit = Owned.intercept(model) { define_method(:return_connection_credit) { nil } }

      def writer_tasks = @connection.writer_tasks
      def waiting_writers = engine.instance_variable_get(:@guard).waiting.size

      # The block runs as a writer that commits no frame. Passing a stream
      # registers the task among the engine's writers, as upstream's
      # `synchronize` does; with no frame committed it is never written to.
      # The writer holding the guard enters again at once, since the engine's
      # guard is not reentrant. Unlike upstream's, nothing refuses a writer
      # after retirement: the engine has no such entry for callers. What a real
      # writer meets there is `late_write`'s to say.
      def hold_writes
        return yield if engine.instance_variable_get(:@callbacks).writer.equal?(Fiber.current)

        engine.transmit(:hold_writes) do
          yield
          nil
        end
      end

      # Every way to a frame: what a response writes, by the adapter and by the
      # engine's stream under it, and the host's control frames. The adapter's
      # end of a response is left out, as it does nothing after retirement.
      # None of the frames reaches the socket. A write is refused with what ended the
      # connection, such as the socket's error.
      def late_write(stream)
        started = []
        Owned.intercept(transport) { define_method(:write) { |frame| started << frame } }
        refusals = late_writes(stream).map do |write|
          write.call
          nil
        rescue IOError, SystemCallError, ::Protocol::HTTP2::Error, ::ConnectRPC::HTTP2::Error => e
          e
        end
        return yield if started.any?
        raise "a late write was neither refused nor started" unless refusals.all?

        raise IOError, "refused: #{refusals.map(&:class).uniq.join(', ')}"
      end

      # The engine ends by itself once its reader finds the socket ended.
      def stopped? = engine.instance_variable_get(:@stopping)

      # The control frames that wait for the control writer. The one it waits to
      # write, which the engine takes only under the guard, is not one of them.
      def queued_control_frames
        entries = model.instance_variable_get(:@control).instance_variable_get(:@entries)
        writer = engine.instance_variable_get(:@control).fiber
        waiting = engine.instance_variable_get(:@guard).waiting.to_a.map { |node| node.instance_variable_get(:@fiber) }
        entries.size - waiting.count(writer)
      end

      # Queued in the engine's control queue as a RST_STREAM it owes, written
      # in turn with the others. Resolves false if the connection ends first.
      # The model drops a frame queued after its end without settling it, so
      # that case resolves here.
      def queue_refusal(stream_id)
        written = Async::Promise.new
        engine.step do
          next written.resolve(false) if model.ended?

          model.send(:enqueue, ->(sent) { written.resolve(sent) }) do
            ::Protocol::HTTP2::ResetStreamFrame.new(stream_id).tap { |frame| frame.pack(CODES::REFUSED_STREAM) }
          end
        end
        written
      end

      # The transport reads through an IO::Stream on the socket, and writes
      # each frame to the socket itself, so both take the replacement.
      def socket=(io)
        transport.instance_variable_get(:@input).instance_variable_set(:@io, io)
        transport.instance_variable_get(:@writer).instance_variable_get(:@stream).instance_variable_set(:@io, io)
        transport.instance_variable_set(:@io, io)
      end

      # Control frames as well as DATA, inside the write guard. A header block
      # passes unseen, as on upstream, also one that shares the write of a DATA
      # frame. The block runs where the engine writes
      # to the transport, so what it raises fails the frame as a socket's
      # error would. Unlike upstream's, a write it holds counts against the
      # write timeout, and the stream's observer has already seen the frame.
      def around_frame(&block)
        Owned.intercept(transport) do
          define_method(:write) do |frame|
            seen = Owned.frames(frame).find { |one| !one.is_a?(::Protocol::HTTP2::HeadersFrame) }
            next super(frame) unless seen

            block.call(seen, -> { super(frame) })
          end
        end
      end

      # The final GOAWAY of a retiring connection, and the keepalive PING.
      def around_goaway(&) = around(:final_goaway, &)
      def around_keepalive_ping(&) = around(:send_ping, &)

      def after_flush(&block)
        Owned.intercept(transport) do
          define_method(:write) do |frame|
            super(frame).tap { Owned.frames(frame).each { |one| block.call(one) } }
          end
        end
      end

      # The frames of each write, before it.
      def on_write(&block)
        Owned.intercept(transport) do
          define_method(:write) { |frame| block.call(Owned.frames(frame)).then { super(frame) } }
        end
      end

      def around_read(&block)
        hook_engine { define_method(:receive_frame) { block.call(-> { super() }) } }
      end

      def on_frame_read(&block)
        Owned.intercept(transport) do
          define_method(:read_frame) { |maximum| super(maximum).tap { |frame| frame && block.call(frame) } }
        end
      end

      # This and around_ping see frames as the reader applies them, so also
      # one that a read already waiting when they were added returns.
      def on_reset_received(&block)
        around_apply do |frame, apply|
          block.call(frame.unpack) if frame.is_a?(::Protocol::HTTP2::ResetStreamFrame)
          apply.call
        end
      end

      # The block runs before the frame's step, where it may yield.
      def around_ping(&block)
        around_apply do |frame, apply|
          frame.is_a?(::Protocol::HTTP2::PingFrame) ? block.call(frame, apply) : apply.call
        end
      end

      # The adapter's stream for each request the engine admits, and a
      # Refused one for each it refuses, before any of its DATA. The engine
      # holds the adapter's `admit` as a Method, so this hooks the engine's
      # side of the call.
      def on_stream_created(&block)
        live = @connection.instance_variable_get(:@live)
        Owned.intercept(h2.instance_variable_get(:@dispatch)) do
          define_method(:admit) do |state|
            super(state).tap do
              block.call(live[state.handle.id] || Refused.new(state.handle)) if state.handle
            end
          end
        end
      end

      def around_request_cleanup(&block)
        hook do
          define_method(:finish_request) { |*arguments| block.call(-> { super(*arguments) }) }
        end
      end

      def on_dispose(&block)
        hook { define_method(:finish_close) { |error = nil| block.call(error).then { super(error) } } }
      end

      def fail_close(error) = hook { define_method(:close!) { |*| raise error } }
      def fail_disposal(error) = hook { define_method(:finish_close) { |*| raise error } }

      private

      def live = @connection.instance_variable_get(:@live).values
      def h2 = @connection.instance_variable_get(:@h2)
      def engine = h2.instance_variable_get(:@engine)
      def model = engine.model
      def transport = engine.instance_variable_get(:@transport)

      def hook(&) = Owned.intercept(@connection, &)
      def hook_engine(&) = Owned.intercept(engine, &)

      def late_writes(stream)
        head = [[":status", "200"]]
        trailer = [%w[x-late 1]]
        [-> { stream.send(:write_head, head, false) }, -> { stream.send(:write, "late") },
         -> { stream.engine.write_headers(head) }, -> { stream.engine.write("late") },
         -> { stream.engine.write_trailers(trailer) }, -> { stream.engine.close_write },
         -> { @connection.send_ping("too late") }, -> { @connection.goaway("late").wait or raise IOError, "dropped" }]
      end

      # Yields each frame the reader read and a proc that applies it. The
      # engine reports each frame to its observer, then applies it in the
      # reader's next step, a block whose `frame` is that frame. A step that
      # follows a report without one fails the connection, so a renamed
      # variable cannot leave these probes silently blind.
      def around_apply(&block)
        reader = -> { engine.reader }
        read = false
        Owned.intercept(engine.instance_variable_get(:@observer)) do
          define_method(:frame_received) do |*arguments|
            read = true if Async::Task.current.equal?(reader.call)
            super(*arguments)
          end
        end
        hook_engine do
          define_method(:step) do |&change|
            next super(&change) unless read && Async::Task.current.equal?(reader.call)

            read = false
            scope = change.binding
            raise "the reader's step names no frame" unless scope.local_variable_defined?(:frame)

            block.call(scope.local_variable_get(:frame), -> { super(&change) })
          end
        end
      end

      def around(name, &block)
        hook { define_method(name) { |*args, **options| block.call(-> { super(*args, **options) }) } }
      end

      def bandwidth = engine.instance_variable_get(:@bandwidth)

      # In frames of a fixed amount, and in the one that takes all there is.
      def queued_connection_credit
        due = model.instance_variable_get(:@receive_credit_queued) ? model.instance_variable_get(:@receive_credit) : 0
        due + model.instance_variable_get(:@granted_credit)
      end
    end

    # The engine's stream of a request that the adapter refused, which has no
    # adapter stream. Its probe sees what the engine gives that stream.
    Refused = Struct.new(:engine) do
      def id = engine.id
    end

    # A server stream.
    class StreamProbe # rubocop:disable Metrics/ClassLength -- one probe per engine
      def initialize(stream)
        @stream = stream
      end

      def send_window = state.send_window
      def receive_window = state.receive_window + (state.credit_queued ? state.credit : 0)
      # Credit not yet written in a WINDOW_UPDATE, queued or not (the
      # credit-coalescing change).
      def pending_credit = state.credit
      def receive_window_capacity = engine_model.settings.initial_window_size

      # The engine queues credit once a quarter of the window is due, so
      # reading the unread input queues it once that and the credit not yet
      # written reach the quarter.
      def receive_credit_due?
        return false if state.credit_queued || !state.receiving?

        state.credit + state.instance_variable_get(:@unconsumed) >= receive_window_capacity / 4
      end

      def open? = state.state == :open
      def peer_ended? = state.state == :half_closed_remote

      # A 200 without a body, after which the caller is done: the engine
      # resets a stream whose request did not end only once it is closed.
      def finish
        @stream.engine.write_headers([[":status", "200"]], end_stream: true)
        @stream.engine.close
      end

      def grpc! = @stream.instance_variable_set(:@grpc, :grpc)
      # Only request trailers over the limit leave one. Oversized request
      # headers never make a stream, and a response's own raise to its writer.
      def grpc_error = @stream.instance_variable_get(:@trailer_error)

      # A block with a :status goes through the adapter's head write, and one
      # without, trailers, through its output of an empty body, which `respond`
      # gives a closing promise first. Each checks gRPC fields as a response's.
      def send_fields(fields, end_stream: false)
        return @stream.send(:write_head, fields, end_stream) if fields.any? { |name, _| name == ":status" }
        raise ArgumentError, "trailers end the stream" unless end_stream

        @stream.instance_variable_set(:@closing, ::Async::Promise.new)
        @stream.send(:output, ::Protocol::HTTP::Body::Buffered.new([]), fields)
      end

      def input = @stream.instance_variable_get(:@input)
      def output_task = @stream.output_task
      def stop_output = @stream.stop_output
      def output_body = OUTPUTS[@stream]

      # What an unsent response body would close with once the stream closed, or
      # nil.
      def on_closed(&block)
        hook { define_method(:closed) { |outcome| super(outcome).tap { block.call(unsent_cause) } } }
      end

      def on_dispatched(&block) = hook { define_method(:dispatched!) { super().tap { block.call } } }

      # The engine hands the stream content without padding.
      def on_body_data(&block)
        hook_engine { define_method(:receive) { |content| block.call(content.bytesize).then { super(content) } } }
      end

      # Each read that consumes content, and a close that discards what is
      # still buffered, in the engine's step. Credit that a stream's release
      # returns without that close goes unseen, as upstream's reclaim skips
      # an input that ended with an error.
      def on_credit_returned(&block)
        target = state
        Owned.intercept(engine_model) do
          define_method(:consume) do |stream, bytes|
            block.call if stream.equal?(target)
            super(stream, bytes)
          end
          define_method(:discard) do |stream|
            block.call if stream.equal?(target) && !stream.discarding? &&
                          stream.instance_variable_get(:@unconsumed).positive?
            super(stream)
          end
        end
      end

      def after_headers(&block) = after_frame(::Protocol::HTTP2::HeadersFrame) { block.call }

      def after_data(&block)
        after_frame(::Protocol::HTTP2::DataFrame) do |frame|
          block.call unless frame.flag_set?(::Protocol::HTTP2::END_STREAM)
        end
      end

      # The response body's end: END_STREAM, trailers, or the reset of a body
      # that failed, which follows its close as on upstream. The last content is
      # part of the end when they share a write.
      def around_finish(&block)
        hook_engine do
          define_method(:write) do |bytes, trailers: nil, **options|
            next super(bytes, **options) unless trailers

            block.call(-> { super(bytes, trailers: trailers, **options) })
          end
          define_method(:close_write) { block.call(-> { super() }) }
          define_method(:write_trailers) { |fields| block.call(-> { super(fields) }) }
        end
        output = -> { @stream.output_task }
        hook do
          define_method(:fail) do |error, **options|
            next super(error, **options) unless output.call&.current?

            block.call(-> { super(error, **options) })
          end
        end
      end

      def fail_write(error) = hook { define_method(:write) { |*| raise error } }

      # Collects each header or trailer block the adapter gives the engine,
      # and writes none.
      def capture_header_blocks
        blocks = []
        hook_engine do
          define_method(:write_headers) do |fields, **|
            blocks << fields
            nil
          end
          define_method(:write_trailers) do |fields|
            blocks << fields
            nil
          end
          define_method(:write) do |_bytes, head: nil, trailers: nil, **|
            blocks.push(*[head, trailers].compact)
            nil
          end
        end
        blocks
      end

      # Before a body write waits for credit: a write that finds none to start
      # with. A write that loses the credit to a sibling waits unseen.
      def on_credit_wait(&block)
        hook_engine do
          define_method(:write_next) do |delivery, timeout|
            block.call unless delivery.free? || model.send_credit?(@state) || !@state.sending?
            super(delivery, timeout)
          end
        end
      end

      # Before a worker that retirement stopped waits for the body's close to
      # start, which follows the first stop of its output.
      def on_close_wait(&block)
        waiting = false
        hook do
          define_method(:force_output) do
            waiting = true
            super()
          end
          define_method(:stop_once) do |task|
            super(task).tap do
              block.call if waiting
              waiting = false
            end
          end
        end
      end

      private

      def state = @stream.engine.instance_variable_get(:@state)
      def engine = @stream.engine.instance_variable_get(:@engine)
      def engine_model = engine.model

      # The block runs under the write guard.
      def after_frame(type, &block)
        target = @stream.engine
        Owned.intercept(engine) do
          define_method(:write_frame) do |frame, stream|
            super(frame, stream).tap do
              Owned.frames(frame).each { |one| block.call(one) if one.is_a?(type) } if stream.equal?(target)
            end
          end
        end
      end

      def hook(&) = Owned.intercept(@stream, &)
      def hook_engine(&) = Owned.intercept(@stream.engine, &)
    end

    # The response body each stream's output reads, as `respond` gets it.
    OUTPUTS = ObjectSpace::WeakKeyMap.new

    # Records it.
    module RecordOutput
      def respond(response, head)
        OUTPUTS[self] = response&.body
        super
      end
    end
    adapter::Stream.prepend(RecordOutput) if loaded?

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
