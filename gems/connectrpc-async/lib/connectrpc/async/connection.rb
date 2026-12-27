# frozen_string_literal: true

require_relative "engine_observer"
require_relative "request_fields"
require_relative "response_fields"

module ConnectRPC
  module Async
    module Internal
      # A server advertises its per-connection stream limit, which can be
      # lower than its host-wide request admission. Without a header list
      # limit, none is advertised.
      def self.settings(max_requests, max_concurrent_streams: max_requests, stream_window: 65_536,
                        max_header_list_size: nil)
        settings = {
          ::Protocol::HTTP2::Settings::ENABLE_PUSH => 0,
          ::Protocol::HTTP2::Settings::MAXIMUM_CONCURRENT_STREAMS => max_concurrent_streams,
          ::Protocol::HTTP2::Settings::MAXIMUM_FRAME_SIZE => 16_384,
          ::Protocol::HTTP2::Settings::INITIAL_WINDOW_SIZE => stream_window
        }
        settings[::Protocol::HTTP2::Settings::MAXIMUM_HEADER_LIST_SIZE] = max_header_list_size if max_header_list_size
        settings
      end

      # From the RFC 9113 initial window, 65,535, to the largest it allows.
      # The stream window is also each stream's retained ingress bound.
      # Connection credit returns on receipt, so the connection window bounds
      # bytes in flight; retained bytes stay within the stream windows.
      def self.receive_window(value, name)
        unless value.is_a?(Integer) && value.between?(65_535, ::Protocol::HTTP2::MAXIMUM_ALLOWED_WINDOW_SIZE)
          raise ArgumentError, "#{name} must be an integer from 65535 to 2147483647"
        end

        value
      end

      # The ceiling for dynamic receive windows, or nil when they stay static.
      def self.receive_window_limit(dynamic, max)
        raise ArgumentError, "dynamic_receive_windows must be true or false" unless [true, false].include?(dynamic)

        max = receive_window(max, "max_receive_window")
        max if dynamic
      end

      # A retiring connection refused a write before it started, either
      # before guard acquisition or at the recheck inside the guard.
      class UnusableConnection < IOError; end

      # Keepalive's view of a connection: frame reads, PING ACKs and the work
      # a dead peer would leave stuck. Shared by client and server connections.
      module Liveness
        # Tasks waiting to acquire the frame guard, including unsent dispatchers.
        def guard_waiting? = !@frame_guard.waiting.empty?

        # Stream output tasks, retained past their stream's removal: a reset
        # stream's output can still be inside a deferred frame write.
        def output_started(task)
          outputs = @outputs ||= {}.compare_by_identity
          outputs.delete_if { |output, _| output.finished? }
          outputs[task] = true
        end

        def outputs_pending? = !!@outputs&.each_key&.any? { |output| !output.finished? }

        # Timestamped before the frame is applied: a blocked synchronous reply,
        # such as a PING ACK, cannot hide that the frame arrived.
        def read_frame
          super do |frame|
            @resource&.frame_read
            yield frame if block_given?
          end
        end

        def receive_ping(frame)
          if frame.acknowledgement?
            payload = frame.unpack
            @resource&.ping_acknowledged(payload)
            bandwidth_acknowledged(payload)
          end
          super
        end
      end

      # Receive windows of a client or server connection.
      #
      # With a `limit` above the stream window, the windows grow at run time
      # from a BDPEstimator, as grpc-go's do. Every received DATA frame counts,
      # at connection level and including padding, refused and closed streams.
      # A sample sends a stream-0 WINDOW_UPDATE for pending connection credit,
      # then a PING. Growth sends a stream-0 WINDOW_UPDATE when the estimate
      # exceeds the connection window, then SETTINGS_INITIAL_WINDOW_SIZE.
      # Windows never shrink. Effects the peer can observe happen inside the
      # frame guard just before each frame is encoded: the PING's send time is
      # stamped, and a SETTINGS frame's window is appended to the pending local
      # settings and raised on every live stream, so append order is wire
      # order. The reader reserves connection credit when it queues the
      # frames, and never writes them: client and server connections hand
      # them to a writer task through `send_bandwidth_frames`, and the
      # credit returned at a quarter of the window through `queue_credit`.
      module ReceiveWindows # rubocop:disable Metrics/ModuleLength
        SETTINGS_WINDOW = ::Protocol::HTTP2::Settings::INITIAL_WINDOW_SIZE

        # Set before the preface. Streams use the stream window before the
        # peer acknowledges SETTINGS: accepting more than the peer may yet
        # send is safe, and a peer may spend the larger window before its ACK.
        def receive_windows(stream:, connection:, limit: nil)
          @stream_receive_window = stream
          @connection_receive_window = connection
          return unless limit && limit > stream

          @bandwidth = BDPEstimator.new(window: stream, limit: limit)
          @bandwidth_settings = {}.compare_by_identity
        end

        attr_reader :stream_receive_window

        # Grows the connection window from the RFC 9113 initial 65,535 with
        # one WINDOW_UPDATE on stream 0, as net/http2 does, instead of waiting
        # for the first DATA. Credit is reserved before the write, as for
        # stream updates.
        def grow_connection_window
          target = @connection_receive_window
          return unless target

          local_window.desired = target
          increment = target - local_window.available
          return unless increment.positive?

          local_window.expand(increment)
          frame = ::Protocol::HTTP2::WindowUpdateFrame.new(0)
          frame.pack(increment)
          write_frame(frame)
        end

        # protocol-http2 retargets connection replenishment to the stream
        # window when the peer acknowledges SETTINGS. It also sets every
        # stream's window to the acknowledged one, which is older and smaller
        # than a grown window published while that ACK was in flight.
        def update_local_settings(changes)
          super
          local_window.desired = @connection_receive_window if @connection_receive_window
          raise_stream_windows(@stream_receive_window) if @bandwidth
        end

        # Returns connection credit once a quarter of the connection window
        # has arrived, as grpc-go does (`trInFlow.onData`). protocol-http2
        # waits for half, which leaves concurrent streams, or a stream window
        # as large as the connection window, short of connection credit.
        #
        # The reader calls this for every DATA frame, so, as grpc-go queues
        # it on its writer, it reserves the credit and hands it to the
        # connection's writer task without yielding: a frame write that holds
        # the guard never stops it applying DATA. Without a writer that can
        # take it, such as on a raw connection or a retiring or finishing one,
        # the reader writes it itself through protocol-http2.
        def request_window_update
          wanted = local_window.wanted
          return unless wanted.positive? && wanted >= receive_window_target / 4

          if receive_window_writer?
            queue_credit(reserve_credit(wanted))
          else
            send_window_update(wanted)
          end
        end

        # Counts a received DATA frame of `bytes`, padding included.
        def sample_bandwidth(bytes)
          bandwidth = @bandwidth or return
          send_bandwidth_frames(true, nil) if bandwidth.starts_sample?(bytes)
        end

        # A PING ACK `payload`, which may end the outstanding sample. Growth
        # is sent at once.
        def bandwidth_acknowledged(payload)
          window = @bandwidth&.acknowledged(payload) or return
          send_bandwidth_frames(false, window)
        end

        private

        def receive_window_target = local_window.desired || local_window.capacity

        # The frames for growth to `window` and for a probe, each in grpc-go's
        # order: connection credit, then the SETTINGS or the PING.
        def bandwidth_frames(probe, window)
          frames = []
          frames.push(credit_frame(growth_credit(window)), settings_frame(window)) if window
          frames.push(credit_frame(probe_credit), ping_frame) if probe
          frames.compact
        end

        # An estimate past the connection window raises its target, and
        # reserves the increment that reaches it.
        def growth_credit(window)
          return 0 unless window > @connection_receive_window

          @connection_receive_window = window
          local_window.desired = window
          reserve_credit(window - local_window.available)
        end

        # Pending connection credit precedes a BDP PING, as in grpc-go, so an
        # intermediary that polices PINGs sees a WINDOW_UPDATE first.
        def probe_credit = reserve_credit(local_window.wanted)

        # Reserved by the reader, before its frame is written: accepting more
        # before the peer reads it is safe, and the reader's own connection
        # WINDOW_UPDATEs then never count the same credit again.
        def reserve_credit(amount)
          return 0 unless amount.positive?

          local_window.expand(amount)
          amount
        end

        def credit_frame(amount)
          return unless amount.positive?

          frame = ::Protocol::HTTP2::WindowUpdateFrame.new(0)
          frame.pack(amount)
          frame
        end

        # Adds reserved `amount` to the one pending stream-0 WINDOW_UPDATE.
        # Returns a new pending frame for the caller to queue, or nil when the
        # amount joined a frame still queued. The frame's increment is packed
        # when it is encoded, so credit added up to then goes with it.
        def pending_credit_frame(amount)
          return unless amount.positive?

          @pending_credit = (@pending_credit || 0) + amount
          return if @pending_credit_frame

          @pending_credit_frame = ::Protocol::HTTP2::WindowUpdateFrame.new(0)
        end

        # Called once the pending frame is encoded, or when a client writer
        # that stopped drops it. A host's stopped control writer drops its
        # queued frame without clearing it, which is harmless: a writer stops
        # only as its connection ends, so the dropped credit is not needed,
        # and later credit goes inline.
        def clear_pending_credit
          @pending_credit_frame = nil
          @pending_credit = 0
        end

        def settings_frame(window)
          frame = ::Protocol::HTTP2::SettingsFrame.new
          frame.pack([[SETTINGS_WINDOW, window]])
          @bandwidth_settings[frame] = window
          frame
        end

        def ping_frame
          frame = @bandwidth_ping = ::Protocol::HTTP2::PingFrame.new
          frame.pack(BDPEstimator::PING)
          frame
        end

        # Runs inside the frame guard, just before `frame` is encoded. The
        # pending WINDOW_UPDATE takes all credit reserved for it so far, and
        # stops being pending, with no yield before it is encoded.
        def publish_receive_window(frame)
          if frame.equal?(@pending_credit_frame)
            frame.pack(@pending_credit)
            return clear_pending_credit
          end
          return unless @bandwidth

          if frame.equal?(@bandwidth_ping)
            @bandwidth_ping = nil
            @bandwidth.sent
          elsif !@bandwidth_settings.empty? && (window = @bandwidth_settings.delete(frame))
            local_settings.append([[SETTINGS_WINDOW, window]])
            @stream_receive_window = window if window > @stream_receive_window
            raise_stream_windows(window)
          end
        end

        # Never lowers a window, and never raises one past the RFC maximum.
        def raise_stream_windows(window)
          streams.each_value do |stream|
            local = stream.local_window
            next unless window > local.capacity

            headroom = ::Protocol::HTTP2::MAXIMUM_ALLOWED_WINDOW_SIZE - local.available
            local.capacity = [window, local.capacity + headroom].min
          end
        end
      end

      # How much a connection reader reads before it yields to the reactor: a
      # number of reads or a slice of time, whichever is spent first. The
      # slice counts every read, however many socket reads a frame took, and
      # also time the reader spent waiting for input, so the first read after
      # an idle wait can end it.
      class ReadBudget
        def initialize(frames:, seconds:)
          @frames = frames
          @seconds = seconds
          restart
        end

        # Starts a new budget once the reader has yielded.
        def restart
          @read = 0
          @started = Internal.now
        end

        # Counts one completed read; true once the budget is spent.
        def spent? = (@read += 1) >= @frames || Internal.now - @started >= @seconds
      end

      # Lets a connection reader refill its input without flushing output
      # first, as io-stream's fill_read_buffer otherwise does. That flush
      # waits for a response writer that holds the write lock through a
      # blocked write, and a reader waiting there cannot read the peer's
      # resets or window updates. A reader that yields lets such a writer
      # start before its next refill. Every HTTP/2 frame write flushes its
      # own output, so skipping the reader's flush leaves nothing unsent.
      module UnflushedRefill
        def flush
          super unless @refilling.equal?(::Fiber.current)
        end

        private

        def fill_read_buffer(...)
          @refilling = ::Fiber.current
          super
        ensure
          @refilling = nil
        end
      end

      # Version-coupled wrappers around the selected stack, not a frame codec.
      module Connection # rubocop:disable Metrics/ModuleLength
        include Liveness
        include ReceiveWindows

        attr_accessor :resource, :defer_close
        attr_reader :writers, :reader_task, :observer

        # The advertised SETTINGS_MAX_HEADER_LIST_SIZE, enforced on every
        # decoded header block whether or not the peer has acknowledged it.
        # Nil decodes without a header list limit.
        attr_reader :max_header_list_size

        def initialize(...)
          super
          @observer = Internal.engine_observer
          # Every frame write reaches this guard through #synchronize.
          @frame_guard = ::Async::Semaphore.new(1)
          @writers = {}
          @writer = nil
          # Only a hosted server connection bounds its frame writes.
          @write_watchdog = nil
        end

        # The HTTP/2 engine behind the seam H2 describes.
        def engine = :upstream

        # A dispatcher has allocated and written nothing while it waits, so it
        # is not a retirement writer until it holds the guard. It then rechecks
        # before registering, without yielding, and returns to acquisition.
        def synchronize(dispatch: false)
          task = ::Async::Task.current
          return yield if @writer.equal?(task)

          raise UnusableConnection, "HTTP/2 connection closed" if @resource&.finished?

          @writers[task] = true unless dispatch
          begin
            @frame_guard.acquire do
              if dispatch
                raise UnusableConnection, "HTTP/2 connection closed" if @resource&.finished?

                @writers[task] = true
              end
              @writer = task
              begin
                yield
              ensure
                @writer = nil
              end
            end
          ensure
            @writers.delete(task)
            # After the delete: releasing the guard can already have resumed a
            # queued dispatcher.
            writer_left(task)
          end
        end

        # Acquire while cancellable. Once a frame starts, encode/flush/state
        # must finish together; a second cancellation is reserved for raw abort.
        def write_frame(frame)
          synchronize do
            ::Async::Task.current.defer_cancel do
              timed_write do
                encoding(frame)
                super
              end
            end
          end
        end

        def write_frames(&)
          synchronize do
            ::Async::Task.current.defer_cancel do
              timed_write do
                encoding_frames
                super(&)
              end
            end
          end
        end

        # Mirror async-http 0.107.0 and Async 2.46's eager Task#async, publishing
        # the actual transient reader before EOF/error can reenter retirement.
        # With a `read_budget`, the reader yields to the reactor once it is
        # spent, after a frame was read and applied in full, so buffered input
        # cannot keep every other fiber waiting. Such a reader refills without
        # flushing (see UnflushedRefill), and never yields once the connection
        # closed.
        def read_in_background(parent: ::Async::Task.current)
          raise "Connection is closed!" if closed?
          raise ::Async::Task::FinishedError if parent.finished?

          budget = read_budget
          @stream.extend(UnflushedRefill) if budget
          reader = @reader_task = ::Async::Task.new(parent, transient: true) do |task|
            @reader = task
            task.annotate("#{version} reading data for #{self.class}.")
            begin
              until closed?
                consume_window
                read_frame
                next unless budget&.spent?

                task.yield unless closed?
                budget.restart
              end
            rescue StandardError => e
              # Upstream forwards the original reader failure through close.
            ensure
              if @reader
                @reader = nil
                begin
                  @resource&.reader_ended!
                  # A peer that ends its side once no stream is open, by its
                  # GOAWAY or in a drain, can still wait for a queued reset.
                  # After a reset, a TLS alert or a truncated TLS stream, it
                  # waits for nothing.
                  await_reset if e.nil? || (e.is_a?(EOFError) && @resource&.outlives_peer?(e))
                ensure
                  close(e)
                end
              end
            end
          end
          reader.run
          reader
        end

        # Every block, including those of refused and closed streams, is
        # decoded within the header list limit, using the fragments of the
        # HEADERS frame being received. This replaces protocol-http2's own
        # limit, which fails the whole connection.
        def decode_headers(data)
          fragments = @header_frame ? HeaderList.fragments(data.bytesize, @header_frame) : [data.bytesize]
          HeaderList.decode(data, @decoder, limit: max_header_list_size || Float::INFINITY,
                                            table_size_limit: @local_settings.header_table_size, fragments: fragments)
        end

        def consume_local_window(frame)
          if frame.length > local_window.available
            raise ::Protocol::HTTP2::FlowControlError, "DATA exceeds connection receive window"
          end

          super
          sample_bandwidth(frame.length)
        end

        def delete(id)
          super
        ensure
          @resource&.changed
        end

        def open_stream_count = streams.size
        def open_streams? = !streams.empty?

        # Work that a dead peer would leave stuck: open streams, frame writers
        # and guard waiters, or stream output still finishing a frame.
        def busy? = !streams.empty? || !writers.empty? || guard_waiting? || outputs_pending?

        # Signals each open stream separately, so one listener's escape skips
        # no sibling, and returns the escapes. Never yields itself.
        def cancel_processing
          streams.values.filter_map { |stream| Internal::Teardown.capture { stream.cancel_processing } }
        end

        # The output tasks of the open streams.
        def output_tasks
          streams.values.flat_map do |stream|
            [stream.respond_to?(:response_task) ? stream.response_task : nil,
             stream.respond_to?(:output_task) ? stream.output_task : nil]
          end.compact
        end

        # The tasks writing a frame or waiting to, except unsent dispatchers.
        def writer_tasks = writers.keys

        # Writes the GOAWAY that ends a drain, and closes the connection state.
        def final_goaway = send_goaway

        # Only server connections queue their resets.
        def await_reset = nil

        def receive_reset_stream(frame)
          if @observer
            stream = streams[frame.stream_id]
            @observer.reset_received(self, stream, frame.unpack, !stream.nil? && stream.equal?(@head))
          end
          super
        end

        # The reader closes with its failure, or with nil once a GOAWAY closed
        # the connection. A drain may keep the resource after the peer left.
        # The reader's abort first waits for a refused request head to leave
        # the frame guard; an interrupted wait still aborts.
        def close(error = nil)
          close_requests
          if @defer_close
            @resource&.changed
          elsif @resource && @reader_task&.current? && @resource.outlives_peer?(error)
            @resource.peer_departed!
          elsif @resource
            begin
              await_refused_head if @reader_task&.current?
            ensure
              @resource.abort(error)
            end
          else
            super
          end
        end

        def finish_close(error = nil)
          close_requests
          # Skip our override while retaining upstream queue/reader/framer cleanup.
          super_method = method(:close).super_method
          super_method.call(error)
        end

        # Retirement fails raw TCP, and abort marks the resource finished,
        # before close! marks this connection closed. Session retirement fails
        # every raw socket before it aborts each resource.
        def retiring? = closed? || retirement_started?

        # Whether this side has started retiring the connection, unlike a
        # connection only closed by protocol state.
        def retirement_started? = !!@resource&.finished? || !!@resource&.raw_failed?

        # A new ReadBudget for the reader; nil never yields.
        def read_budget = nil

        private

        # Only server connections have a request queue.
        def close_requests = nil

        # Only client connections hold a refused request head; see
        # ClientConnection#refused_head.
        def writer_left(_task) = nil
        def await_refused_head = nil

        # Run inside the frame guard, just before a frame or a header block
        # is encoded.
        def encoding(frame) = publish_receive_window(frame)
        def encoding_frames = nil

        # Times each outermost frame write, from holding the guard to its
        # flush, so the watchdog never counts guard waits or application
        # cleanup that runs under the guard.
        def timed_write
          watchdog = @write_watchdog
          return yield if @timing || !watchdog

          @timing = true
          watchdog.write_started
          begin
            yield
          ensure
            watchdog.write_finished
            @timing = false
          end
        end
      end

      class HeaderBlockError < ::Protocol::HTTP2::HeaderError
        def initialize(message, code)
          super(message)
          @code = code
        end
      end

      # A response header block over the client's header list limit. It fails
      # only its own call.
      class HeaderListError < HeaderBlockError
        def initialize
          super("Response header list exceeds #{HeaderList::CLIENT_LIMIT} bytes",
                ::Protocol::HTTP2::Error::ENHANCE_YOUR_CALM)
        end
      end

      # A server response body waited longer than response_body_timeout for
      # flow-control credit.
      class ResponseBodyTimeout < IOError; end

      # Publish ownership before the pinned output's eager first body read.
      class Output < ::Async::HTTP::Protocol::HTTP2::Output
        CREDIT_TIMEOUT = "HTTP/2 response body received no flow-control credit within response_body_timeout"
        private_constant :CREDIT_TIMEOUT

        def start(parent: ::Async::Task.current)
          raise "Task already started!" if @task

          work = method(@body.stream? ? :stream : :passthrough)
          # A streaming body's call can return what it wrote; drop it.
          task = @task = ::Async::Task.new(parent) do |owned|
            work.call(owned)
            nil
          end
          yield task
          task.run
          task
        end

        # Bounds each wait for flow-control credit to `seconds` on `clock`.
        # A grant that a sibling spends before admission does not restart
        # the wait. Expiry with credit available never interrupts a writer.
        def bound_progress(clock, seconds)
          @progress_clock = clock
          @progress_seconds = seconds
        end

        # Wait for credit outside the frame guard. A sibling woken by the
        # same WINDOW_UPDATE can spend the credit before we get the guard.
        # In that case retry the same chunk with the original timer.
        def write(chunk)
          timer = nil
          until chunk.empty?
            stream = @stream or raise IOError, "HTTP/2 stream is closed!"
            unless stream.available_frame_size.positive?
              timer ||= credit_timer if @progress_seconds
              next await_credit(stream)
            end

            @admission_timer = timer
            remainder = admit(stream, chunk)
            next if remainder.equal?(chunk)

            if timer
              Internal.cancel(timer)
              timer = nil
            end
            chunk = remainder or break
          end
        rescue ResponseBodyTimeout
          # The timer may still be delivering this exception to us.
          timer = nil
          stream.output_stalled
          @stream = nil
          raise
        ensure
          Internal.cancel(timer)
        end

        private

        # protocol-http2 debits both windows before write_frame takes the
        # guard. Acquire it here while cancellation can still abandon the
        # frame. Return the original chunk if no credit remains, otherwise
        # send_data returns a shorter remainder or nil.
        def admit(stream, chunk)
          stream.connection.synchronize do
            @admission_timer = nil
            raise IOError, "HTTP/2 stream is closed!" if !@stream.equal?(stream) || stream.closed?
            raise UnusableConnection, "HTTP/2 connection closed" if stream.connection.retiring?

            size = stream.available_frame_size
            next chunk unless size.positive?

            send_data(stream, chunk, size)
          end
        ensure
          @admission_timer = nil
        end

        # Returns when credit appears, subject to a recheck under the frame
        # guard. Raises ResponseBodyTimeout if the wait expires without credit.
        def await_credit(stream)
          stream.connection.observer&.credit_wait(stream)
          credited = @guard.synchronize do
            size = stream.available_frame_size
            until size.positive? || @stalled
              @window_updated.wait(@guard)
              stream = @stream or raise IOError, "HTTP/2 stream is closed!"
              size = stream.available_frame_size
            end
            size.positive?
          end
          raise ResponseBodyTimeout, CREDIT_TIMEOUT unless credited
        end

        # A broadcast cannot wake a writer queued on the frame semaphore.
        # Only the timer for that admission may interrupt it. The writer
        # clears the timer before sending DATA or unwinding into cleanup. Resume
        # the writer outside @guard because the scheduler runs it immediately.
        def credit_timer
          @stalled = false
          writer = Fiber.current
          timer = ::Async::Task.new(::Async::Task.current, finished: false) do
            @progress_clock.sleep(@progress_seconds)
            @guard.synchronize do
              @stalled = true
              @window_updated.broadcast
            end
            if @admission_timer.equal?(timer) && @stream && !@stream.available_frame_size.positive?
              Fiber.scheduler.raise(writer, ResponseBodyTimeout, CREDIT_TIMEOUT)
            end
          end
          timer.run
          timer
        end
      end

      # A server response body. async-http 0.107.0 closes the body before it
      # writes END_STREAM; this output writes END_STREAM first, so the body's
      # close, such as a Rack fallback's rack.response_finished callbacks,
      # learns whether the stream carried the whole response. A body whose
      # read or write failed closes first, as upstream's does, and streaming
      # bodies keep upstream's order.
      class ResponseOutput < Output
        def initialize(...)
          super
          @closing = ::Async::Promise.new
        end

        # Whether the body's close has started.
        def closing? = @closing.value == :closing

        # Waits until the body's close has started or the output has ended
        # without one, as a streaming body's does.
        def await_closing = @closing.wait

        private

        def passthrough(task)
          task.annotate("Writing #{@body} to #{@stream}.")
          stream = @stream
          while (chunk = @body&.read)
            write(chunk)
          end
        rescue ::Async::Cancel, StandardError => e
          error = e
          raise
        ensure
          begin
            error ? close_failed(error) : finish_body(stream)
          ensure
            @closing.resolve(:ended)
          end
        end

        def stream(...)
          super
        ensure
          @closing.resolve(:ended)
        end

        def close_body(body, error)
          @closing.resolve(:closing)
          body&.close(error)
        end

        # The failure is the body's close reason whatever the reset does, so
        # the body closes before the reset waits for the frame guard, whose
        # holder may itself wait for this body to close. The body stays set
        # until the reset returns, as in finish_body. An escape of the reset
        # wins over one of the close.
        def close_failed(error)
          close_body(@body, error)
        ensure
          begin
            close_write(error)
          ensure
            @body = nil
          end
        end

        # The body stays set while END_STREAM waits for the frame guard: a
        # stream closed meanwhile without an error reads it in close_stream.
        # The body always closes; an escape of the END_STREAM write wins over
        # one of the close.
        def finish_body(stream)
          close_write
        rescue Exception => e # rubocop:disable Lint/RescueException -- the body still closes before it propagates
          failure = e
          raise
        ensure
          body = @body
          @body = nil
          begin
            close_body(body, close_reason(stream, failure))
          rescue Exception # rubocop:disable Lint/RescueException -- the END_STREAM write's escape propagates instead
            raise unless failure
          end
        end

        # Nil once the stream wrote END_STREAM, else why it did not: the
        # error the stream closed with or its retiring connection's error,
        # the END_STREAM write's own failure on a stream still open, or a
        # closed-stream error.
        def close_reason(stream, failure)
          return if stream.end_stream_sent?

          stream.unsent_cause || (failure unless stream.closed?) || stream.unsent_error
        end
      end

      # A client request body. A response that ends while the body is open
      # stops it at the next frame boundary: DATA admission holds the frame
      # guard while it rechecks the response's end, the stream and its credit,
      # then debits and writes the frame, so no DATA follows the end and an
      # abandoned frame debits no credit. Credit waits happen outside the guard
      # and end with the response too. The output then reads the producer's end
      # and its stream resets the stream (ResponseStream#finish_output).
      class ClientOutput < Output
        def write(chunk)
          until chunk.empty?
            stream = @stream or raise IOError, "HTTP/2 stream is closed!"
            return if stream.response_ended?
            next await_credit(stream) unless stream.available_frame_size.positive?

            chunk = admit(stream, chunk) or break
          end
        end

        # Whether the producer closed its side before the response ended.
        def committed? = !@body || (@body.respond_to?(:write_closed?) && @body.write_closed?)

        # Called by the stream's reader once the response ended, without
        # yielding: retires the producer and wakes a credit wait.
        def response_ended
          @body.retire if @body.respond_to?(:retire)
          @guard.synchronize { @window_updated.broadcast }
        end

        # Called by the stream's reader when the stream closed with `error`
        # before the response ended, without yielding: the producer's next
        # write raises `error`. A producer body's first close decides.
        def stream_closed(error)
          @body.close(error) if @body.respond_to?(:write_closed?)
        end

        private

        # Returns the unsent remainder, or nil once the chunk was sent or the
        # response ended.
        def admit(stream, chunk)
          stream.connection.synchronize do
            next if stream.response_ended?
            raise IOError, "HTTP/2 stream is closed!" if stream.closed? || stream.outcome.reset_committed?

            size = stream.available_frame_size
            next chunk unless size.positive?

            send_data(stream, chunk, size)
          end
        end

        def await_credit(stream)
          stream.connection.observer&.credit_wait(stream)
          @guard.synchronize do
            until stream.available_frame_size.positive? || stream.response_ended?
              @window_updated.wait(@guard)
              stream = @stream or raise IOError, "HTTP/2 stream is closed!"
            end
          end
        end
      end

      module Stream # rubocop:disable Metrics/ModuleLength
        attr_reader :grpc_initial_headers, :grpc_initial_end_stream, :grpc_trailers, :grpc_error, :grpc_reset,
                    :declared_length

        def initialize(...)
          super
          window = connection.stream_receive_window
          local_window.capacity = window if window && window > local_window.capacity
        end

        def grpc_mark! = @grpc = true
        def grpc? = !!@grpc

        def grpc_fields(headers)
          if GRPCFields.oversized?(headers)
            @grpc_error = Error.new(:resource_exhausted, "gRPC field block exceeds byte limit")
            raise HeaderBlockError.new("gRPC field block exceeds byte limit", ::Protocol::HTTP2::Error::ENHANCE_YOUR_CALM)
          end
          values = {}
          headers.each { |key, value| (values[key] ||= []) << value unless key.start_with?(":") }
          GRPCProtocol.snapshot(values)
        end

        def receive_initial_headers(headers, end_stream)
          @grpc_web ||= headers.any? do |key, value|
            key.casecmp?("content-type") && value.downcase.start_with?("application/grpc-web")
          end
          @grpc ||= !@grpc_web && headers.any? do |key, value|
            key.casecmp?("content-type") && value.downcase.start_with?("application/grpc")
          end
          grpc_fields(headers) if @grpc_web
          if @grpc
            fields = grpc_fields(headers)
            status = headers.find { |key, _value| key == ":status" }&.last.to_i
            informational = status.between?(100, 199)
            if informational && end_stream
              @grpc_error = Error.new(:internal, "Informational gRPC HEADERS ended the stream")
              raise HeaderBlockError.new("Informational END_STREAM", ::Protocol::HTTP2::Error::PROTOCOL_ERROR)
            end
            unless informational
              @grpc_initial_headers = fields
              @grpc_initial_end_stream = end_stream
            end
          end
          super(head_fields(headers), end_stream)
        ensure
          @declared_length = @length
        end

        def receive_trailing_headers(headers, end_stream)
          grpc_fields(headers) if @grpc_web
          @grpc_trailers = grpc_fields(headers) if @grpc
          self.headers.trailer!
          super(trailer_fields(headers), end_stream)
        end

        # What async-http gets of a valid block, once every check has seen the
        # block as it arrived. It converts each content-length with Integer,
        # which reads a leading zero as octal, so it gets one plain decimal.
        def head_fields(headers)
          length = headers.assoc("content-length") or return headers

          headers.reject { |field| field.first == "content-length" } <<
            ["content-length", RequestFields.length(length.last).to_s]
        end

        def trailer_fields(headers) = headers

        def header_list_exceeds?(headers) = headers.is_a?(HeaderList::Fields) && headers.exceeded?

        # protocol-http2 resets HEADERS on a half-closed (remote) stream with
        # STREAM_CLOSED without decoding them; the block is decoded and dropped
        # first to keep HPACK in sync.
        def receive_headers(frame)
          connection.decode_headers(frame.unpack) if state == :half_closed_remote
          super
        end

        def prepare_input(length)
          raise ArgumentError, "Input body already prepared!" if @input

          @reclaimed_input = 0
          @input = Ingress.new(self, length)
        end

        def receive_data(frame)
          if %i[open half_closed_local].include?(state) && frame.length > local_window.available
            cancelling(true) do
              @input&.retire(::Protocol::HTTP2::StreamError.for(::Protocol::HTTP2::Error::FLOW_CONTROL_ERROR))
              send_reset_stream(::Protocol::HTTP2::Error::FLOW_CONTROL_ERROR)
            end
            return
          end

          super
        end

        def receive_reset_stream(frame)
          record_grpc_reset(frame.unpack) if @grpc
          @input&.retire(nil, discard: true) unless state == :idle || frame.unpack == ::Protocol::HTTP2::Error::NO_ERROR
          super
        end

        def process_data(frame)
          @grpc_data_end_stream = true if @grpc && frame.end_stream?
          data = frame.unpack
          if (input = @input)
            input.write(data) unless data.empty?
            discarded = frame.length - data.bytesize
          else
            discarded = frame.length
          end
          if frame.end_stream?
            data_ended
            input&.close_write
          end
          # Receipt alone owes no stream credit, which counts only consumed or
          # discarded bytes. Reclaiming nothing would still send credit an
          # application read owes, and wait behind that read for the guard.
          reclaim_input(discarded) if discarded.positive?
          data
        rescue ::Protocol::HTTP2::ProtocolError
          raise
        rescue StandardError
          send_reset_stream(::Protocol::HTTP2::Error::INTERNAL_ERROR)
        end

        # Credit cannot help a retiring connection, whose guard or closed
        # socket would fail a consumer that is only reading buffered input.
        def reclaim_input(amount)
          return if closed? || state == :half_closed_remote || connection.retiring?

          @reclaimed_input = (@reclaimed_input || 0) + amount
          request_window_update
        end

        def request_window_update
          return unless credit_due?

          connection.synchronize do
            next if closed? || state == :half_closed_remote || connection.retiring?
            next unless credit_due?

            ::Async::Task.current.defer_cancel do
              amount = @reclaimed_input
              @reclaimed_input = 0
              # Reserve credit before flush can yield to the reader. A peer
              # may spend the update as soon as it reaches the socket.
              local_window.expand(amount)
              frame = ::Protocol::HTTP2::WindowUpdateFrame.new(id)
              frame.pack(amount)
              write_frame(frame)
            end
          end
        end

        def closed(error)
          @reclaimed_input = 0
          @input&.retire(error)
          super
        end

        def finish_output(error = nil)
          if (@grpc || @grpc_web) && error.is_a?(ConnectRPC::Error) && error.code == "resource_exhausted"
            @output = nil
            send_reset_stream(::Protocol::HTTP2::Error::ENHANCE_YOUR_CALM) unless closed?
            return
          end
          super
        end

        def send_headers(headers, flags = 0)
          if @grpc || @grpc_web
            values = {}
            headers.each { |key, value| (values[key] ||= []) << value.to_s }
            begin
              GRPCProtocol.check_fields!(values)
            rescue Error => e
              @grpc_error = e
              raise
            end
          end
          super
        end

        def send_body(body, trailer = nil, &)
          # A peer reset can close the stream while deferred headers flush.
          # Upstream otherwise starts an output task on the closed stream.
          return body.close if closed?

          @output = output_class.new(self, body, trailer)
          @output.bound_progress(*@output_bound) if @output_bound
          @output.start do |task|
            connection.output_started(task)
            yield task if block_given?
          end
        end

        # Only a server request stream has processing to signal.
        def cancel_processing = nil

        private

        def output_class = Output

        # The gRPC status a peer reset with `code` gives the call.
        def record_grpc_reset(code)
          @grpc_reset = code
          if code == ::Protocol::HTTP2::Error::NO_ERROR
            fields = @grpc_initial_end_stream ? @grpc_initial_headers : @grpc_trailers
            statuses = fields && fields["grpc-status"]
            unless statuses && statuses.size == 1 && !GRPCProtocol.status_number(statuses.first).nil?
              @grpc_error ||= Error.new(:internal, "HTTP/2 NO_ERROR reset without gRPC status")
            end
          else
            status = { 3 => :resource_exhausted, 7 => :unavailable, 8 => :canceled,
                       11 => :resource_exhausted, 12 => :permission_denied }.fetch(code, :internal)
            @grpc_error ||= Error.new(status, "HTTP/2 stream reset")
          end
        end

        # Called for an accepted DATA frame with END_STREAM, before its reader
        # can see the body end. Only a client response stream records it.
        def data_ended = nil

        # Signals processing when `signal` is truthy, then runs the step. A
        # listener's escape never skips the step, and is raised after it.
        def cancelling(signal)
          cancel_processing if signal
        rescue Exception => e # rubocop:disable Lint/RescueException -- the step still runs before the escape
          yield
          raise e
        else
          yield
        end

        # Stream credit returns once the application has consumed or
        # discarded a quarter of the window, as grpc-go does (`inFlow.onRead`),
        # so a stream whose reader keeps up has at least three quarters of its
        # window in flight. protocol-http2 waits until half the window is
        # unavailable, which keeps a lone stream's BDP samples near the
        # two-thirds growth threshold. Credit cannot stall: a peer out of
        # credit has a full window of bytes here, and every byte the
        # application reads or discards counts.
        def credit_due?
          reclaimed = @reclaimed_input or return false
          reclaimed.positive? && reclaimed >= local_window.capacity / 4
        end
      end

      # A HEAD response's body, which upstream closes on the dispatch worker
      # before it writes the HEADERS. It records on its stream when that
      # close starts, so the worker never repeats it.
      class HeadBody < ::Protocol::HTTP::Body::Wrapper
        def initialize(body, stream)
          super(body)
          @stream = stream
        end

        def close(error = nil)
          @stream.response_body_taken!
          super
        end
      end

      class RequestStream < ::Async::HTTP::Protocol::HTTP2::Request::Stream
        include Stream
        include H2::ServerStream

        attr_accessor :exchange
        attr_reader :response_task

        def initialize(...)
          @cancellation_source = CancellationSource.new
          @signalled = @cancellation_source.token
          super
        end

        def processing_cancellation = @cancellation_source&.token

        # A header block this stream rejects before upstream applies it, and
        # the code of the reset that answers it.
        class RejectedFields < StandardError
          attr_reader :code

          def initialize(message = "Malformed request header block", code = ::Protocol::HTTP2::Error::PROTOCOL_ERROR)
            super(message)
            @code = code
          end
        end

        # The control writer closes a rejected block's stream with the error's
        # code, so a blocked read fails too, and the reader never waits to
        # write that reset.
        def receive_headers(frame)
          super
        rescue RejectedFields => e
          connection.control_writer.reset(self, e.code)
        end

        # Upstream enqueues a valid request for dispatch at the end of this
        # call, right after it assigns the request's headers. A rejected
        # header block leaves them unset, or raises.
        def receive_initial_headers(headers, end_stream)
          if header_list_exceeds?(headers)
            headers = exceeded_request(headers)
          elsif RequestFields.validate(headers) != :valid
            # Plain CONNECT has no routing path and remains unsupported.
            raise RejectedFields
          end

          result = super(request_values(headers), end_stream)
          @request_enqueued = true if @request&.headers
          result
        end

        # Trailers over the connection's header list limit reset the stream
        # with ENHANCE_YOUR_CALM, before field validation.
        def receive_trailing_headers(headers, end_stream)
          header_list_exceeded! if header_list_exceeds?(headers)
          raise RejectedFields unless end_stream && RequestFields.validate(headers, trailers: true) == :valid

          # Headers#add checks trailer policy one field at a time. Check
          # the whole block before exposing even the first field.
          headers.each do |field|
            raise RejectedFields unless (rule = self.headers.policy[field.first]) && rule.trailer?
          end

          super(request_values(headers), end_stream)
        end

        def enqueued? = !!@request_enqueued

        # Answered with 431 without dispatch or host admission.
        def header_list_exceeded? = !!@header_list_exceeded

        # Called as the stream's dispatch worker ends. The worker waits for the
        # response's output, whose body closes after END_STREAM, unless it was
        # interrupted first.
        def dispatched! = @dispatched = true

        # Whether the dispatch worker and any response output it started have
        # finished.
        def dispatch_finished? = !!@dispatched && (!@response_task || @response_task.finished?)

        def detach_cancellation
          @cancellation_source = nil
        end

        # Signals the processing Context while processing still owns it. Any
        # abnormal end of the stream does so before its input or output is
        # retired, as grpc-go's and net/http's servers cancel the request
        # context; a signal after the call committed changes nothing.
        def cancel_processing = @cancellation_source&.cancel

        # Bounds each handler wait for request body progress.
        def bound_input(clock, seconds) = @input&.bound_progress(clock, seconds)

        # Whether the request body has yet to end and is still wanted. A
        # stream that is ending signals its processing first, whose listeners
        # can yield, and the processing detach, before the stream closes.
        def input_pending? = !closed? && !@signalled.cancelled? && !!@input&.pending?

        # The whole request body took too long, whether or not anybody reads it.
        def expire_input
          @input.expire("HTTP/2 request body did not end within request_body_deadline") if input_pending?
        end

        # The request body took too long. The control writer sends CANCEL and
        # the stream closes without yielding.
        def input_stalled
          connection.control_writer&.reset(self, ::Protocol::HTTP2::Error::CANCEL) unless closed?
        end

        # Bounds each wait of the response body for flow-control credit.
        def bound_output(clock, seconds)
          @output_bound = [clock, seconds]
        end

        # Called by the output task itself, whose response waited too long
        # for credit. Detaching the output first keeps the close from
        # stopping that task; the control writer sends CANCEL.
        def output_stalled
          @output = nil
          connection.control_writer&.reset(self, ::Protocol::HTTP2::Error::CANCEL) unless closed?
        end

        # The control writer sends the reset, and the stream closes without
        # yielding, which stops its output.
        def fail_response(error)
          return if closed? || @signalled.cancelled?

          exchange&.failure = error
          connection.control_writer&.reset(self, H2.failure_code(error, grpc: @grpc, web: @grpc_web))
        end

        def response_written? = end_stream_sent? && (!@grpc || @grpc_terminal_written)

        # Whether this stream wrote END_STREAM before any peer reset.
        def end_stream_sent? = !!@response_written && !@response_reset

        # A body that reaches a closed stream, as when a peer reset arrives
        # while its HEADERS flush, was never sent, so it closes with why.
        def send_body(body, trailer = nil)
          if closed?
            response_body_taken!
            return body.close(unsent_error)
          end

          super do |task|
            @response_task = task
            @response_output = @output
            response_body_taken!
          end
        end

        # Whether the response's body has left the dispatch worker: its
        # output owns it, or its close has started.
        def response_body_taken? = !!@response_body_taken

        def response_body_taken! = @response_body_taken = true

        # The response's output, while its body is written and closed.
        attr_reader :response_output

        # Why a response this stream did not carry was not sent: its unsent
        # cause, or a closed-stream error for a stream that closed without
        # one, as by RST_STREAM(NO_ERROR).
        def unsent_error
          unsent_cause || ::Protocol::HTTP2::StreamClosed.new("HTTP/2 stream closed before the response was sent")
        end

        # The error that closed this stream or, while it is still open, the
        # error its retiring connection closes its streams with. Retirement
        # stops the stream's output before it closes the stream.
        def unsent_cause = closed? ? @close_error : connection.resource&.retirement_error

        # A peer reset of any code ends the call for the peer.
        def receive_reset_stream(frame)
          cancelling(true) do
            @response_reset = true
            super
          end
        end

        # NO_ERROR is upstream's orderly reset once both directions finished
        # locally, which never cancels the call.
        def send_reset_stream(error_code = 0)
          cancelling(error_code != ::Protocol::HTTP2::Error::NO_ERROR) { super }
        end

        # A local reset by code, such as a stalled body's, or a connection
        # that closed with the stream open.
        def closed(error)
          @close_error = error
          cancelling(error) { super }
        end

        def send_headers(headers, flags = 0)
          super
          @grpc_terminal_written = true if @grpc && flags.anybits?(::Protocol::HTTP2::END_STREAM)
          @response_written = true if flags.anybits?(::Protocol::HTTP2::END_STREAM) && !@response_reset
        end

        # Owned output of a retiring connection, or of a closed stream, must
        # finish locally rather than attempt another write or reset. It never
        # waits for the frame guard, whose holder may itself wait for this
        # output's body to close, as a HEAD response's body closes under it.
        # The end is decided inside the frame guard: protocol-http2 checks the
        # stream state before a frame write waits for the guard, so a stream
        # that closed during that wait would otherwise still get a frame. A
        # guard the retiring connection refuses has written nothing. A failed
        # output's reset signals processing first, so cancellation listeners
        # never run under the guard; the reset's own signal is then a no-op.
        def finish_output(error = nil)
          return if connection.retiring? || closed?

          cancelling(error) do
            connection.synchronize do
              next if connection.retiring?

              writable = !closed? && !@response_reset && error.nil?
              super
              @response_written = true if writable && !@response_reset
            end
          end
        rescue UnusableConnection
          nil
        end

        private

        # async-http resets the stream of a block it rejects itself, such as a
        # second one without END_STREAM, on the reader. The control writer does
        # it instead, as in receive_headers.
        def reset_stream(error) = connection.control_writer.reset(self, error.code)

        def header_list_exceeded!
          raise RejectedFields.new("Header list exceeds SETTINGS_MAX_HEADER_LIST_SIZE",
                                   ::Protocol::HTTP2::Error::ENHANCE_YOUR_CALM)
        end

        # A header list over the connection's limit is rejected before field
        # validation, so a block that is also malformed is still reported as
        # too large. A gRPC or gRPC-Web request, by the block's first
        # content-type whether kept or dropped, is reset with
        # ENHANCE_YOUR_CALM, as an oversized gRPC field block is, and so is a
        # request whose kept pseudo-header fields are incomplete or invalid.
        # Any other request keeps only those fields, so upstream still builds
        # and enqueues it, and is answered with 431.
        def exceeded_request(fields)
          pseudo = fields.select { |name, _value| name.start_with?(":") }
          if GRPCFields.content_type(fields.content_type) || RequestFields.validate(pseudo) != :valid
            header_list_exceeded!
          end

          @header_list_exceeded = true
          pseudo
        end

        # Preserve opaque bytes for the gRPC content-type check and HTTP
        # parsers without mutating table entries.
        def request_values(headers)
          headers.map! { |field| field.last.valid_encoding? ? field : [field.first, field.last.b] }
        end

        def output_class = ResponseOutput

        # The reader can take a peer reset, or the connection's close, while a
        # frame that ends the stream flushes. Once the write returns,
        # protocol-http2 would move that closed stream to half-closed (local),
        # or close it again without the reset's error. The frame it is handed
        # back then no longer ends the stream, which stays closed as it was.
        def write_data(...) = closed_during_write(super)
        def write_headers(...) = closed_during_write(super)

        def closed_during_write(frame)
          frame.clear_flags(::Protocol::HTTP2::END_STREAM) if closed?
          frame
        end
      end

      # The response belongs to the call even after the connection forgets
      # its stream. Decide here without yielding, before waking either side.
      # HEADERS are independent evidence against replay, even after a reset.
      class ClientOutcome
        attr_reader :error, :peer_reset

        def headers!
          @headers ||= @peer_reset ? :late : :received
        end

        def headers? = !!@headers
        def reset_before_headers? = @peer_reset && @headers != :received
        def complete? = @result == :complete || early?
        def early? = @result == :early
        def write_failed? = @result == :write_failed
        def reset_committed? = !!@reset_committed
        def commit_reset! = @reset_committed = true

        def complete(early)
          return if @result

          @result = early ? :early : :complete
        end

        def reset(code)
          return if @result

          @peer_reset = code
          @result = code == ::Protocol::HTTP2::Error::REFUSED_STREAM ? :refused : :reset
        end

        # Keep the exception supplied by protocol-http2, including its
        # distinct GOAWAY and RST_STREAM refusals. NO_ERROR has no exception.
        def closed(error)
          return if complete? || write_failed?

          @error = error
          return if @result

          @result = error.is_a?(::Protocol::HTTP::RefusedError) ? :goaway : :failed
        end

        # Dispatch failed before a response head. Even a reset received
        # meanwhile cannot turn a partial write into a retry or a gRPC status.
        def write_failed(error)
          # A reset after a response head was already visible to the call.
          return if @peer_reset && !reset_before_headers?

          @result = :write_failed
          @error = error
          @peer_reset = nil
        end

        def retryable?(error)
          %i[goaway refused].include?(@result) && @error.equal?(error) && !headers?
        end

        def check_complete!
          return if complete?
          raise @error if write_failed?
          raise ::Protocol::HTTP2::StreamError.for(@peer_reset) if @peer_reset

          @result ||= :failed
          raise ::Protocol::HTTP2::ProtocolError, "Response ended without END_STREAM"
        end
      end

      # protocol-http2 0.30.0 applies send transitions after flush. Both the
      # framer write and flush can yield to the reader. Commit under the guard
      # before handoff, leaving only close callbacks until after the flush.
      # Included below Stream so gRPC validates the entire block before HPACK.
      module ClientSend
        def send_headers(headers, flags = 0)
          check_headers!
          write_headers(headers, flags)
          close_if_finished
        end

        def send_data(data, flags = 0, **)
          unless %i[open half_closed_remote].include?(state) && !@outcome.reset_committed?
            raise ::Protocol::HTTP2::ProtocolError, "Cannot send data in state: #{state}"
          end

          frame = ::Protocol::HTTP2::DataFrame.new(id, flags)
          frame.pack(data, **)
          # No yield since ClientOutput checked the available size. Once
          # charged, even a stream closed during the wait owes the peer DATA.
          consume_remote_window(frame)
          closing = false
          connection.write_stream_frame(self, final_data: frame.end_stream?) do |framer|
            # Our reset can take the guard first. Only the empty final DATA
            # waits here, as ClientOutput already holds the guard for a chunk,
            # so nothing charged goes unsent.
            next if @outcome.reset_committed?

            closing = transition(frame) == :close
            framer.write_frame(frame)
          end
          close! if closing
          close_if_finished
        end

        def send_reset_stream(code = 0)
          raise ::Protocol::HTTP2::ProtocolError, "Cannot reset idle stream" if state == :idle

          write_reset(code)
        end

        # The reader can close the stream while a write that ends it flushes.
        def close!(code = nil)
          super unless closed?
        end

        private

        def check_headers!
          return if send_headers? && !@outcome.reset_committed?

          raise ::Protocol::HTTP2::ProtocolError, "Cannot send headers in state: #{state}"
        end

        def write_headers(headers, flags)
          initial = state == :idle
          closing = false
          connection.write_stream_frame(self, head: initial) do |framer|
            check_headers!
            frame = ::Protocol::HTTP2::HeadersFrame.new(id, flags)
            frame.pack(connection.encode_headers(headers), maximum_size: connection.maximum_frame_size)
            closing = transition(frame) == :close
            framer.write_frame(frame)
          end
          close! if closing
        rescue StandardError => e
          if initial
            # Only the provisional reset loses to a failed request head.
            # A gRPC header validation error is independent of that write.
            @grpc_error = @grpc_reset = nil if @outcome.reset_before_headers?
            @outcome.write_failed(e)
          end
          raise
        end

        def transition(frame)
          case state
          when :idle, :open
            @state = frame.end_stream? ? :half_closed_local : :open
          when :half_closed_remote then return :close if frame.end_stream?
          when :reserved_local then @state = :half_closed_remote
          end
          nil
        end

        # Releasing the semaphore may immediately resume another sender.
        # Publish the reset first. Even a queued cleanup that resumes before
        # this writer returns must finish the close outside the guard.
        def write_reset(code, cleanup: false)
          acquired = false
          connection.synchronize do
            acquired = true
            next if closed? || @outcome.reset_committed?

            if cleanup && response_ended?
              next if connection.retiring?

              code = ::Protocol::HTTP2::Error::NO_ERROR
            end
            frame = ::Protocol::HTTP2::ResetStreamFrame.new(id)
            frame.pack(code)
            @outcome.commit_reset!
            connection.write_frame(frame)
          end
        ensure
          close! if acquired && @outcome.reset_committed?
        end
      end

      class ResponseStream < ::Async::HTTP::Protocol::HTTP2::Response::Stream
        include ClientSend
        include Stream

        # `rejection` is why the client refused the response and reset the
        # stream, or nil.
        attr_reader :output_task, :outcome, :rejection

        def initialize(...)
          super
          @outcome = ClientOutcome.new
        end

        def response_ended? = @outcome.early?
        def response_headers? = @outcome.headers?
        def check_complete! = @outcome.check_complete!

        # The content type can set grpc? even on a Connect call.
        def grpc_mark!
          @grpc_call = :active
          super
        end

        def finish_grpc_call
          @grpc_call = :finished
          connection.forget_grpc_reset(id)
        end

        def finish_output(error = nil)
          # async-http has already dropped the body. Detach the finished
          # output before the reset writer closes the stream.
          return @output = nil if @outcome.reset_committed?
          return if connection.retiring?

          if response_ended?
            @output = nil
            reset_in_cleanup
          elsif error.is_a?(::Async::Cancel) && !closed?
            @output = nil
            send_reset_stream(::Protocol::HTTP2::Error::CANCEL)
          else
            super
          end
        end

        # async-http attaches a POST body even if the peer answered or
        # closed the stream before the request HEADERS write returned.
        def send_body(body, trailer = nil, &)
          body.retire if response_ended? && body.respond_to?(:retire)
          return body.close(@outcome.error) if closed? && !response_ended?

          super { |task| @output_task = task }
        end

        # An early response ends the upload with NO_ERROR instead of CANCEL.
        # A failed NO_ERROR write retires the connection but keeps the reply.
        def reset_in_cleanup
          return if closed?
          return close! if state == :idle || @outcome.write_failed?

          write_reset(::Protocol::HTTP2::Error::CANCEL, cleanup: true)
        rescue UnusableConnection
          raise unless response_ended?
        rescue StandardError => e
          raise unless response_ended?

          close! unless closed?
          resource = connection.resource
          resource&.abort(e) unless resource&.peer_departed? || resource&.outlives_peer?(e)
        end

        def receive_headers(frame)
          @outcome.headers!
          super
        end

        def receive_initial_headers(headers, end_stream)
          connection.observer&.response_head_received(self, connection.writing_head?(self))
          check_header_list!(headers)
          refuse_malformed!(ResponseFields.head_error(headers))
          status = replace_invalid_status(headers)
          super
          @response.status = status if status
          # Interim HEADERS set no headers. A rejected head closed the stream.
          data_ended if end_stream && self.headers && !closed?
        end

        def receive_trailing_headers(headers, end_stream)
          check_header_list!(headers)
          refuse_malformed!(ResponseFields.trailers_error(headers))
          super
          data_ended if end_stream
        end

        # protocol-http takes no field that is not defined as a trailer, such as
        # `server`, and async-http then fails the response. gRPC allows any
        # metadata name in trailers and reads them from the whole block, and
        # RFC 9110 section 6.5.1 lets a recipient drop the others.
        def trailer_fields(headers)
          policy = self.headers.policy
          headers.select { |name, _value| (rule = policy[name]) && rule.trailer? }
        end

        def receive_reset_stream(frame)
          unless state == :idle
            @outcome.reset(frame.unpack)
            detach_input if @outcome.complete? && !@grpc_call
          end
          super
        end

        def closed(error)
          connection.observer&.stream_closed(self, error)
          @outcome.closed(error)
          detach_input if response_ended?
          # The producer must see the original failure before upstream stops
          # the output and closes the same body with its own cancellation.
          @output&.stream_closed(error) if error && !response_ended?
          super
        ensure
          # Stopping the output switches to its task. A retirement that cancels
          # the reader there keeps upstream from ending the call, and no later
          # step can: the stream has left the connection.
          @ready.reject(error || EOFError.new("Stream closed before its response")) unless @ready.resolved?
        end

        private

        def output_class = ClientOutput

        def check_header_list!(headers)
          return unless header_list_exceeds?(headers)

          error = HeaderListError.new
          @grpc_error = Error.new(:resource_exhausted, error.message)
          raise error
        end

        def refuse_malformed!(error)
          raise HeaderBlockError.new(error, ::Protocol::HTTP2::Error::PROTOCOL_ERROR) if error
        end

        # RFC 9110 section 15: a client treats a status above 599 as a 5xx one,
        # but async-http fails such a response. It gets a 599 in its place, and
        # the caller the original, which this returns.
        def replace_invalid_status(headers)
          name, value = headers.first
          return unless name == ":status" && value.match?(/\A[6-9]\d\d\z/)

          headers[0] = [name, "599"]
          Integer(value, 10)
        end

        # As grpc-go does, a gRPC call whose response HEADERS or trailers
        # async-http rejects ends with `internal`.
        def reset_stream(error)
          @rejection = error
          @grpc_error ||= Error.new(:internal, "Malformed gRPC response HEADERS")
          super
        end

        # Before attachment, an open POST still has a producer, a GET does
        # not. Once the output has finished it has committed END_STREAM.
        def data_ended
          early = @output ? !@output.committed? : !@output_task && state != :half_closed_local
          @outcome.complete(early)
          connection.watch_grpc_reset(self) { |code| record_grpc_reset(code) } if @grpc_call == :active
          @output&.response_ended if response_ended?
        end

        def detach_input
          input = @input
          @input = nil
          input&.retire
        end
      end

      class ClientConnection < ::Async::HTTP::Protocol::HTTP2::Client
        include Connection

        attr_writer :max_header_list_size

        def create_response
          ResponseStream.create(self, next_stream_id).response
        ensure
          @resource&.stream_opened
        end

        def write_request(response, request)
          @observer&.request_started(response.stream, request)
          super
        end

        # Whether `stream`'s request head is being written.
        def writing_head?(stream) = stream.equal?(@head)

        # Peer SETTINGS can change stream capacity for waiting acquisitions.
        def update_remote_settings(changes)
          super
        ensure
          @resource&.changed
        end

        def receive_goaway(frame)
          last_stream_id, code, debug = frame.unpack
          @observer&.goaway_received(self, last_stream_id, @head)
          open = streams.values
          @receiving_goaway = true
          @graceful_goaway = code.zero?
          @resource&.calmed! if code == ::Protocol::HTTP2::Error::ENHANCE_YOUR_CALM && debug == "too_many_pings"
          super
        ensure
          @receiving_goaway = false
          @resource&.unusable
          close_refused(open) if open
        end

        # Only one frame can be in flight. Keep the head or final DATA
        # reachable even after the reader removed its stream.
        def write_stream_frame(stream, head: false, final_data: false, &)
          synchronize do
            @head = stream if head
            @final_data = stream if final_data
            begin
              write_frames(&)
            rescue IOError, SystemCallError, OpenSSL::SSL::SSLError
              # A graceful drain of an accepted write proves nothing about
              # processing. Only a drained GOAWAY below the head permits
              # abandoning a failed write, before our own raw shutdown.
              raise unless refused_head && @writer.equal?(@drained_writer) && !retirement_started?
            ensure
              @head = @final_data = nil
            end
          end
        end

        # When the two END_STREAMs cross, protocol-http2 removes the stream
        # before the final DATA write returns. Keep only the call's reset
        # handler until the first reset or the end of the gRPC call.
        def watch_grpc_reset(stream, &record)
          return unless @final_data.equal?(stream)

          (@crossed_grpc ||= {})[stream.id] = record
        end

        def forget_grpc_reset(id)
          @crossed_grpc&.delete(id)
        end

        def receive_reset_stream(frame)
          forget_grpc_reset(frame.stream_id)&.call(frame.unpack)
          super
        end

        # An illegal answer after a reset still vetoes replay. Upstream
        # decodes and discards that block to keep the HPACK tables in sync.
        def receive_headers(frame)
          @header_frame = frame
          @head.outcome.headers! if @head&.closed? && @head.id == frame.stream_id
          super
        ensure
          @header_frame = nil
        end

        # protocol-http2 sets the cutoff and removes every refused stream
        # before closing the connection, then runs potentially yielding stream
        # callbacks. Capture the proof here, even for an error GOAWAY or a
        # head already reset. Removal alone never closes a stream.
        def close!
          super.tap do
            next unless goaway_received? && streams.empty?

            if refused_head
              drain_refused_head if @receiving_goaway
            elsif @graceful_goaway && accepted_write_ended?
              @drained_writer = @writer
            end
          end
        end

        # Starts the task that writes connection credit and receive-window
        # growth, before the reader starts, whether or not windows grow. The
        # reader only records what to send, so a frame write that waits for
        # the guard or the socket never stops it reading. The task is a
        # control task of the resource: retirement captures, cancels and
        # joins it, and a drain stops it once the final GOAWAY is written.
        def start_receive_window_writer(parent)
          return if @resource.finished?

          @receive_window_wake = ::Async::Condition.new
          task = ::Async::Task.new(parent, finished: false) { write_receive_windows }
          @resource.maintain(task, control: true)
          task.run
          task
        end

        private

        # protocol-http2 takes every refused stream off the connection, and then
        # closes one after the other. A retirement that cancels the reader while
        # one of them stops its output would leave the later ones to nobody.
        def close_refused(open)
          open.each do |stream|
            next if stream.closed? || streams.key?(stream.id)

            stream.close(::Protocol::HTTP::RefusedError.new("GOAWAY: request not processed."))
          end
        end

        def refused_head
          @head if @head && goaway_received? && @head.id > goaway_stream_id
        end

        def drain_refused_head
          @drained_writer = @writer
          @observer&.refused_head_draining(@head)
        end

        # A response can finish a GET or cross the last DATA before the
        # flush returns. A reset before response HEADERS can likewise
        # close a head immediately.
        def accepted_write_ended?
          if @head
            outcome = @head.outcome
            return !outcome.early? if outcome.complete?

            return outcome.reset_before_headers?
          end

          @final_data&.outcome&.complete?
        end

        def writer_left(task)
          @resource&.client_writer_left(task)
          return unless task.equal?(@drained_writer)

          @drained_writer = nil
          @writer_left&.resolve(true)
        end

        # The reader has stopped reading. Give the last write the existing
        # cleanup allowance before its abort cancels the writer raw-first.
        def await_refused_head
          writer = @drained_writer or return
          return unless @writers.key?(writer)

          @writer_left = ::Async::Promise.new
          Internal.wait_event(@writer_left, Internal.now + Internal::CLEANUP_SECONDS)
        rescue Internal::Expired
          nil
        ensure
          @writer_left = nil
        end

        # Whether the writer task runs and can still reach the peer.
        def receive_window_writer?
          !!@receive_window_writing && !retiring? && !@resource.finishing? && !@resource.peer_departed?
        end

        # Credit joins the pending WINDOW_UPDATE, which the writer's next
        # batch writes.
        def queue_credit(amount)
          pending_credit_frame(amount)
          @receive_window_wake.signal
        end

        # Recorded without yielding, with connection credit reserved here as
        # on a server. The estimator keeps at most one probe outstanding and
        # estimates only grow, so the writer holds at most one probe and the
        # latest growth, and their credit joins the pending WINDOW_UPDATE. A
        # connection without a writer that can take them abandons its probe
        # and drops its growth.
        def send_bandwidth_frames(probe, window)
          unless receive_window_writer?
            @bandwidth.abandon if probe
            return
          end

          if window
            pending_credit_frame(growth_credit(window))
            @bandwidth_growth = window
          end
          if probe
            pending_credit_frame(probe_credit)
            @bandwidth_probe = true
          end
          @receive_window_wake.signal
        end

        # One batch per wake: the pending WINDOW_UPDATE, then the SETTINGS,
        # then the PING. The WINDOW_UPDATE takes the credit reserved until it
        # is encoded; credit reserved after that gets a new one, which wakes
        # the next batch. Each frame write defers cancellation, and raw-first
        # retirement ends a stuck one. A writer that stops drops what it
        # holds, including a probe whose PING was never written. As in the
        # host's control writer, a write that finds the peer gone during a
        # drain, before the reader does, stops only this writer: the reader,
        # which meets the same end after reading what the peer sent, decides
        # whether the drain outlives the peer.
        def write_receive_windows
          @receive_window_writing = true
          loop do
            @receive_window_wake.wait until @pending_credit_frame || @bandwidth_probe || @bandwidth_growth
            frames = [@pending_credit_frame, @bandwidth_growth && settings_frame(@bandwidth_growth),
                      @bandwidth_probe && ping_frame].compact
            @bandwidth_probe = @bandwidth_growth = nil
            synchronize { frames.each { |frame| write_frame(frame) } }
          end
        rescue UnusableConnection
          nil
        rescue StandardError => e
          @resource.abort(e) unless @resource.peer_departed? || @resource.outlives_peer?(e)
        ensure
          @receive_window_writing = false
          clear_pending_credit
          @bandwidth_probe = @bandwidth_growth = nil
          @bandwidth&.abandon
        end
      end

      class ServerConnection < ::Async::HTTP::Protocol::HTTP2::Server
        include Connection

        # The server reader yields to the reactor after this many frames, or
        # once it has read for this many seconds, whichever comes first.
        READ_BATCH = 32
        READ_SLICE = 0.001
        MAX_STREAM_ID = 0x7fff_ffff

        # The advertised SETTINGS_MAX_CONCURRENT_STREAMS, enforced whether or
        # not the client has acknowledged it.
        attr_reader :stream_limit

        # The session that reserves host admission for each new stream while
        # its HEADERS are read. Nil skips HEADERS-time admission.
        attr_reader :admission

        # Writes control frames off the reader. Nil on a connection without a
        # host, which writes its own.
        attr_reader :control_writer

        # Makes this a host's connection, before it reads or writes; see H2.
        def configure(resource:, admission:, stream_limit:, max_header_list_size:, windows:, clock:,
                      control_timeout:, write_timeout:)
          self.resource = resource
          @admission = admission
          @stream_limit = stream_limit
          @max_header_list_size = max_header_list_size
          receive_windows(**windows)
          if write_timeout
            @write_watchdog = WriteWatchdog.new(resource, clock: clock, timeout: write_timeout, progress: true)
          end
          @control_writer = ControlWriter.new(resource, clock: clock, timeout: control_timeout,
                                                        writes: @write_watchdog)
          self
        end

        # Waits for the queued resets of streams that have ended. A connection can end
        # as soon as its last stream has, which would drop them.
        def await_reset
          control_writer&.await_reset unless @defer_close || retirement_started?
        end

        def setup
          read_connection_preface(Internal.settings(stream_limit, stream_window: stream_receive_window,
                                                                  max_header_list_size: max_header_list_size))
          grow_connection_window
        end

        # Starting each task can yield. A connection that starts retiring
        # meanwhile gets no more tasks.
        def start_control(parent)
          control_writer.start(parent)
          @write_watchdog.start(parent) if @write_watchdog && !@resource.finished?
        end

        def start_reading = start_connection

        def accept_stream(stream_id)
          super
        ensure
          @resource&.stream_opened
        end

        # async-http's accept_stream always passes a Request::Stream factory,
        # so remote streams replace it. Local IDs keep the given block.
        def create_stream(id = next_stream_id, &)
          return super unless valid_remote_stream_id?(id)

          super { RequestStream.create(self, id) }
        end

        # A new stream above a drain's cutoff, or over the stream limit, is
        # refused before upstream would accept it or fail the connection. Its
        # header block is decoded to keep HPACK in sync, and it is never
        # dispatched. Late trailers for a stream that is no longer open,
        # such as a refused stream's trailers, are decoded and dropped;
        # its DATA keeps upstream's connection flow control and is ignored.
        # An accepted stream that host admission cannot take is refused the
        # same way once upstream has enqueued its request. Such a stream
        # leaves `streams` at once, so it counts toward the stream limit
        # until its reset is written, as a client that honours the limit
        # counts it until the reset arrives.
        def receive_headers(frame)
          @header_frame = frame
          stream_id = frame.stream_id
          return super if streams.key?(stream_id) || !valid_remote_stream_id?(stream_id)

          if stream_id <= remote_stream_id
            # A pseudo-header field, which trailers never carry, distinguishes
            # a new opening from late trailers without retaining a history of
            # skipped stream IDs. It counts even when dropped past the header
            # list limit.
            fields = decode_headers(frame.unpack)
            if stream_id < remote_stream_id && fields.pseudo_header?
              raise ::Protocol::HTTP2::ProtocolError, "Invalid request stream ID: #{stream_id}"
            end

            return
          end

          unless control_writer && (above_cutoff?(stream_id) || (stream_limit && streams_toward_limit >= stream_limit))
            super
            return admit(streams[stream_id])
          end

          decode_headers(frame.unpack)
          @remote_stream_id = stream_id
          control_writer.refuse(stream_id)
        ensure
          @header_frame = nil
        end

        # With server keepalive, the reader only decides; the control writer
        # sends the ACK, so the reader never blocks writing it. A PING read
        # after a local GOAWAY closed the connection is ignored rather than
        # answered with a second, PROTOCOL_ERROR GOAWAY.
        def receive_ping(frame)
          return if state == :closed

          upkeep = self.upkeep
          return super unless upkeep&.answers_pings?

          if frame.acknowledgement?
            payload = frame.unpack
            @resource.ping_acknowledged(payload)
            bandwidth_acknowledged(payload)
          else
            violation = upkeep.ping_violation?
            control_writer.write(frame.acknowledge)
            upkeep.violate if violation
          end
        end

        # Never raises a drain's frozen cutoff to the highest stream seen.
        def send_goaway(error_code = 0, message = "")
          write_frame(goaway_frame(@cutoff || remote_stream_id, error_code, message))
        ensure
          close!
        end

        # Each queues a frame on the control writer without yielding, and
        # returns its promise; see ControlWriter#write.
        def goaway_notice(debug)
          control_writer.write(goaway_frame(MAX_STREAM_ID, ::Protocol::HTTP2::Error::NO_ERROR, debug))
        end

        def queue_ping(payload)
          frame = ::Protocol::HTTP2::PingFrame.new
          frame.pack(payload)
          control_writer.write(frame)
        end

        # The first one freezes the cutoff at the highest stream the peer opened.
        def goaway(debug, code: ::Protocol::HTTP2::Error::NO_ERROR)
          @cutoff ||= remote_stream_id
          control_writer.write(goaway_frame(@cutoff, code, debug))
        end

        def upkeep = @resource&.upkeep

        # No connection-wide barrier: reset and response failures are local to
        # this stream. Application work is a separately stoppable host task.
        # Every exit leaves the worker a scalar result, never the stream.
        def each(task: ::Async::Task.current)
          while (request = requests.dequeue)
            next if request.stream.closed?

            worker = ::Async::Task.new(task, finished: false) do |_worker, incoming|
              response = error = written = refused = nil
              begin
                response = if incoming.stream.header_list_exceeded?
                             header_list_refusal(incoming.stream)
                           else
                             yield(incoming)
                           end
                if (refused = response.equal?(H2::REFUSAL))
                  response = nil
                  next written = refuse(incoming.stream)
                end
                incoming.stream.exchange.http_status = response&.status if incoming.stream.exchange
                if deliver_response(incoming, response)
                  response = nil
                  # send_body schedules output; wait outside the connection guard.
                  incoming.stream.response_task&.wait
                  written = incoming.stream.response_written?
                end
              rescue Exception => e # rubocop:disable Lint/RescueException -- cancellation also ends the exchange
                stop_output(incoming.stream) if (error = e).is_a?(::Async::Cancel)
                raise unless e.is_a?(StandardError)

                reset(incoming.stream, e)
              ensure
                finish_request(response, incoming, written, error, refused: refused)
              end
            end
            @resource.track(worker)
            worker.run(request)
          end
        end

        # One reactor serves every connection, and buffered input never makes
        # the reader wait, so a client flooding frames would otherwise starve
        # every other connection and handler in the process. The time slice
        # bounds frames that are expensive to apply, such as large header
        # blocks.
        def read_budget = ReadBudget.new(frames: READ_BATCH, seconds: READ_SLICE)

        private

        def above_cutoff?(stream_id) = !@cutoff.nil? && stream_id > @cutoff

        def goaway_frame(last_stream_id, code, debug)
          frame = ::Protocol::HTTP2::GoawayFrame.new
          frame.pack(last_stream_id, code, debug)
          frame
        end

        # A HEADERS or DATA write forgives the next client PING. As in
        # grpc-go's loopy writer, that happens before the frame is encoded,
        # inside the frame guard, so a PING the peer sends once it reads the
        # frame, such as a BDP probe, is never read before the forgiveness.
        def encoding(frame)
          upkeep&.stream_written if frame.is_a?(::Protocol::HTTP2::DataFrame) ||
                                    frame.is_a?(::Protocol::HTTP2::HeadersFrame)
          super
        end

        # Only header blocks are written as frame groups.
        def encoding_frames
          upkeep&.stream_written
          super
        end

        # Whether the control writer can take receive-window frames. A
        # retiring connection, or one whose drain is finishing or whose peer
        # left, sends none: its control writer may already have stopped.
        def receive_window_writer?
          !control_writer.nil? && !retiring? && !@resource.finishing? && !@resource.peer_departed? &&
            !control_writer.stopped?
        end

        # Credit joins the WINDOW_UPDATE still queued on the control writer,
        # or queues a new one, without yielding.
        def queue_credit(amount)
          frame = pending_credit_frame(amount) or return
          control_writer.write(frame)
        end

        # Queued on the control writer without yielding. Without a control
        # writer that can take them, the probe is abandoned and the growth
        # dropped.
        def send_bandwidth_frames(probe, window)
          unless receive_window_writer?
            @bandwidth.abandon if probe
            return
          end

          bandwidth_frames(probe, window).each { |frame| control_writer.write(frame) }
        end

        # Hands the response to its stream, returning whether it was sent.
        # The stream can also close, as by a peer reset, while this waits for
        # the guard; the response then stays unsent. Once the stream's output
        # owns the body, or its close has started, as upstream's close of a
        # HEAD response's body before the HEADERS, the worker no longer owns
        # the body: a send that raises after that, as when retirement
        # interrupts that close, leaves the worker nothing to close again.
        def deliver_response(incoming, response)
          stream = incoming.stream
          return false if stream.closed?

          synchronize do
            next false if stream.closed?

            response.body = HeadBody.new(response.body, stream) if response&.body && incoming.head?
            begin
              ::Async::Task.current.defer_cancel { incoming.send_response(response) }
            rescue Exception # rubocop:disable Lint/RescueException -- a started close is never repeated
              response.body = nil if response && stream.response_body_taken?
              raise
            end
            true
          end
        end

        # Retirement can stop a dispatch worker while it waits for its
        # response's output, such as a fallback body whose close defers
        # cancellation. The worker then stops that output itself, once, as
        # Async's cancellation of the worker's children would. When the body's
        # close had not started, that cancellation ends the body's read or
        # write instead, and the close that follows is stopped the same way
        # once it has started. The worker then waits until the output has
        # settled, so the worker's own end delivers it no further
        # cancellation: a Falcon completion closer relays each one it receives
        # to its request task. A transient output is left to retirement, which
        # stops it as a root, as the worker's own cancellation never reaches
        # it. A further interruption of the worker does not end that wait: its
        # first is raised once the output has settled. The output's own
        # failure is its own to report.
        def stop_output(stream)
          output = stream.response_task
          body = stream.response_output
          return if !output || !body || output.transient? || output.current? || !@resource&.finished?

          closing = body.closing?
          stop_once(output)
          begin
            body.await_closing unless closing
          rescue Exception => e # rubocop:disable Lint/RescueException -- the output still settles first
            interruption ||= e
            retry
          end
          stop_once(output) if !closing && body.closing?
          @resource.join_cancelled(output)
          raise interruption if interruption
        end

        # Cancels a task once and, when it defers that cancellation, forces it
        # through once, as retirement forces its deferring roots and writers.
        # A task that had already deferred an earlier cancellation is forced
        # by that one cancel.
        def stop_once(task)
          return if task.finished?

          deferring = task.cancel_deferred?
          task.cancel
          task.cancel if !deferring && task.cancel_deferred?
        end

        # A refusal has no HTTP response; its reset alone completes delivery.
        def finish_request(response, incoming, written, error, refused: false)
          cleaned = close_request(response, incoming, error) { |failure| error ||= failure }
        rescue Exception => e # rubocop:disable Lint/RescueException -- cleanup escapes also end the exchange
          error ||= e
          raise
        ensure
          stream = incoming.stream
          begin
            stream.exchange&.finish(written && cleaned && (refused || stream.response_written?) &&
              !@resource.finished?, error)
          ensure
            stream.dispatched!
            @header_list_refusals&.delete(stream)
            admission&.send(:complete_admission, stream)
            @resource.changed
          end
        end

        def close_requests = requests&.close

        # Reserves a host admission slot for a newly enqueued request, or
        # closes its stream at once with REFUSED_STREAM, before the reader
        # takes any of its DATA. The control writer sends the reset; the
        # session observes the refusal. The request is captured first because
        # upstream detaches it from the closed stream. A retiring connection's
        # control writer may already have stopped, so its streams are left to
        # dispatch, which refuses them.
        def admit(stream)
          admission = self.admission
          return if !admission || !control_writer || retiring?
          return unless stream.is_a?(RequestStream) && stream.enqueued? && !stream.closed?
          return if stream.header_list_exceeded?
          return if admission.send(:reserve_admission, stream)

          request = stream.request
          written = control_writer.reset(stream, ::Protocol::HTTP2::Error::REFUSED_STREAM)
          (@refusals ||= []) << written
          admission.send(:refuse_admission, request, written)
        end

        # A request over the header list limit is answered with 431 without
        # host admission. Its worker can outlive its stream, as when the peer
        # resets it while the worker waits for the frame guard, so the stream
        # counts toward the stream limit until its worker finishes.
        def header_list_refusal(stream)
          (@header_list_refusals ||= {}.compare_by_identity)[stream] = true
          ::Protocol::HTTP::Response[431, {}, nil]
        end

        # Open streams, streams refused at HEADERS whose reset is unwritten,
        # and closed streams whose 431 worker has not finished.
        def streams_toward_limit
          @refusals&.reject!(&:resolved?)
          held = @header_list_refusals&.count { |stream, _| !streams.key?(stream.id) } || 0
          streams.size + (@refusals&.size || 0) + held
        end

        # A refusal is delivered once its reset is written; returns true
        # then, or nil if the stream had already closed.
        def refuse(stream)
          return if stream.closed?

          stream.send_reset_stream(::Protocol::HTTP2::Error::REFUSED_STREAM)
          true
        end

        # A response still held here never reached its stream, so its body
        # closes with why: a Rack fallback's rack.response_finished callbacks
        # then report the failed delivery rather than a clean one.
        def close_request(response, request, error = nil)
          response&.close(error || request.stream.unsent_error)
          request.body&.close
          true
        rescue ::Protocol::HTTP2::ProtocolError, IOError, SystemCallError => e
          yield e if block_given?
          nil
        end

        def reset(stream, error)
          code = if stream.grpc? && error.is_a?(ConnectRPC::Error) && error.code == "resource_exhausted"
                   ::Protocol::HTTP2::Error::ENHANCE_YOUR_CALM
                 else
                   ::Protocol::HTTP2::Error::INTERNAL_ERROR
                 end
          stream.send_reset_stream(code) unless stream.closed?
          nil
        rescue ::Protocol::HTTP2::ProtocolError, IOError, SystemCallError
          nil
        end
      end

      class Resource
        # Errors showing the peer already closed or reset the connection.
        PEER_LEFT = [Errno::ECONNRESET, Errno::EPIPE, Errno::ENOTCONN].freeze

        attr_accessor :raw, :socket, :connection, :task, :generation, :snapshot, :ready, :draining, :upkeep
        attr_reader :tasks, :progress, :activity_at, :keepalive
        # The error retirement closes the connection's open streams with, set
        # once retirement starts, before it stops their output tasks; nil
        # before then or for a retirement without one.
        attr_reader :retirement_error
        # Called when the connection stops accepting new streams, before any
        # retirement join, so its owner can update accounting promptly.
        attr_writer :on_unusable

        def initialize(progress:, generation: nil, snapshot: nil)
          @shared_progress = progress
          @progress = ::Async::Condition.new
          @generation = generation
          @snapshot = snapshot
          @tasks = []
          @maintenance = []
          @controls = []
          @supervisors = []
          @keepalive = nil
          @upkeep = nil
          @close_reason = nil
          @activity_at = Internal.now
          @ready = false
          @draining = false
          @aborted = false
          @finishing = false
          @drain_task = nil
          @retirement_members = {}
          @cancelled_roots = {}
          @forced_roots = {}
        end

        def changed
          @activity_at = Internal.now
          @progress.signal
          @shared_progress.signal
          @keepalive&.wake
        end

        # Long-lived connection upkeep. Unlike tracked tasks it never keeps the
        # resource from being empty, but retirement still captures, cancels and
        # joins it, and its own abort is an owned abort. Graceful drains stop
        # ordinary upkeep once the cutoff is written; control writers run until
        # the half-close. A supervisor bounds its own decision and is never
        # stopped by a drain.
        def maintain(task, control: false, supervisor: false)
          tasks = if supervisor
                    @supervisors
                  else
                    (control ? @controls : @maintenance)
                  end
          tasks.reject!(&:finished?)
          tasks << task
          task
        end

        def keep_alive(parent, clock:, time:, timeout:, always:)
          return if @aborted || @keepalive

          @keepalive = KeepaliveMonitor.new(self, clock: clock, time: time, timeout: timeout, always: always)
          @keepalive.start(parent)
        end

        def busy? = !!@connection&.busy?

        def stream_opened
          @keepalive&.wake
          @upkeep&.stream_opened
        end

        def frame_read = @keepalive&.read!

        def ping_acknowledged(payload)
          @keepalive&.acknowledged(payload)
          @upkeep&.acknowledged(payload)
        end

        # The peer reported excessive PINGs (GOAWAY ENHANCE_YOUR_CALM).
        def calmed! = @calmed = true
        def calmed? = !!@calmed

        # Why the connection ended. The first recorded reason wins; abort
        # records its own before any yield.
        def record_close(reason)
          @close_reason ||= reason
          nil
        end

        def close_reason = @close_reason || default_close_reason

        def track(task)
          raise IOError, "Connection is retiring" if @aborted

          @tasks.reject!(&:finished?)
          @tasks << task
          task
        end

        def empty?
          !@connection&.open_streams? && @tasks.all?(&:finished?)
        end

        # A client's writer has left the frame guard. If retirement captured a
        # call there and has not cancelled it, the call can now wait for a
        # response that only finish_close, after the joins, ends, so retirement
        # must not join it. The call uses raw no more: a retiring connection
        # admits no new writer. A drain does use raw after its GOAWAY, and ends
        # without finish_close, so it stays a member.
        def client_writer_left(task)
          return if @retirement_members.empty? || task.equal?(@drain_task)

          forget_member(task)
        end

        def finished? = @aborted
        def finishing? = @finishing
        # Whether retirement has failed the raw socket, or it is closed.
        def raw_failed? = !!@raw_failed || !!@raw&.closed?

        # Whether the peer left a drain once its streams closed, so the drain
        # alone ends the connection.
        def peer_departed? = !!@peer_departed
        def unusable = @on_unusable&.call(self)

        # Whether the drain, not an abort, ends the connection after the
        # reader ended with `error`. Once a drain has started, and until it
        # writes its final GOAWAY, a peer that leaves after every stream has
        # closed, by its GOAWAY, an EOF or a reset, lost nothing: the work left
        # is local, such as a stream worker's cleanup and observers. A
        # too_many_pings decision keeps its own bound instead. The EOF or
        # reset after our own raw failure is never the peer leaving. A control
        # frame or keepalive PING write that fails this way leaves the decision
        # to the reader, which may still read frames the peer sent before it
        # left. On TLS such a write raises the socket's own errno; OpenSSL
        # raises SSLError from a write only after a read has already met the
        # peer's end. The reader can then still wait for a queued reset, and
        # a write that fails meanwhile does not change the decision. A failed
        # TLS read, as of a peer's fatal alert, ends what the peer can send too.
        def outlives_peer?(error)
          return false if @raw_failed
          return false unless @drain_running && !@finishing && !@aborted && !@connection.open_streams?
          return false if @upkeep&.violated?

          case error
          when nil then @connection.goaway_received?
          when EOFError, *PEER_LEFT then true
          when OpenSSL::SSL::SSLError then !!@reader_ended
          else false
          end
        end

        # The reader has read all that the peer sent, and reads no more.
        def reader_ended! = @reader_ended = true

        # Nothing more reaches the peer, so upkeep and control writers stop,
        # and the drain ends the connection once the remaining work finishes
        # within its grace. Each task is cancelled once, so a frame write in
        # progress finishes; only raw-first retirement forces one.
        def peer_departed!
          @peer_departed = @finishing = true
          tasks = @maintenance_stopped ? @controls : [*@maintenance, *@controls]
          tasks.each { |task| task.cancel unless task.current? || task.finished? }
          changed
        end

        # Signals the processing Context of every open request stream, as
        # grpc-go's transport Close cancels every active stream. The listeners'
        # escapes are returned for the caller's Teardown.finish. Never yields
        # itself. A graceful drain never calls it; only its expiry into an
        # abort does.
        def cancel_processing = @connection ? @connection.cancel_processing : []

        # Joins a task that the end of the connection cancelled, and cancels what
        # it leaves running.
        def join_cancelled(task) = Internal.join_complete(task, cancelled: @cancelled_roots)

        # An interruptible caller raises an interruption at once and leaves
        # retirement to the cleanup task.
        def abort(error = IOError.new("HTTP/2 connection closed"), interruptible: false)
          return if @cleanup&.current?

          record_close(default_close_reason)
          capture_retirement
          owned = owns_task?(::Async::Task.current)
          launch = !@cleanup
          if launch
            @aborted = true
            @retirement_error = error
            # A peer that ends the connection once its streams finished, as a
            # GOAWAY asks, ends a drain cleanly, whether by EOF or a reset. The
            # EOF after our own raw failure is not the peer's.
            peer_left = !@raw_failed && @connection&.reader_task&.current? && empty?
            @abort_during_drain = true if @drain_task && !@drained && !peer_left
            # The cleanup task reports its own failure; no joiner raises it.
            @cleanup = ::Async::Task.new(@lifetime, transient: true, finished: false) do
              Internal::Teardown.run { retire(error) }
            end
          end
          if owned
            start_cleanup if launch
          else
            Internal.join_complete(@cleanup, interruptible: interruptible) { start_cleanup if launch }
          end
          nil
        end

        # With server upkeep, the connection first runs its two-phase GOAWAY
        # drain with `reason` as debug data, or keeps one already running, and
        # dispatches streams until the cutoff GOAWAY is written. Then it waits
        # for the accepted work, sends a final GOAWAY naming the cutoff,
        # half-closes and discards input until EOF, all within `expires`. A
        # peer that leaves once its streams closed ends the drain when the
        # remaining work finishes, without the final GOAWAY. A caller gets
        # true when the streams finished by its own `expires`, however the
        # peer leaves afterwards or the connection then retires.
        def drain(parent, expires, reason: "graceful_stop")
          return Internal.wait(@drain_task, expires) if @drain_task

          if @aborted
            abort
            return true
          end

          @draining = true
          unless @ready
            abort
            return true
          end
          @drain_task = ::Async::Task.new(parent, finished: false) do
            @drain_running = true
            @upkeep&.drain(reason)&.wait
            next !@abort_during_drain if @aborted

            stop_maintenance unless @peer_departed
            @progress.wait until empty?
            next !@abort_during_drain if @aborted

            streams_finished
            # The peer is gone, so nothing more is sent.
            next @drained = true if @peer_departed

            finish_drain { @connection.final_goaway }
          rescue EOFError, *PEER_LEFT
            next true if @streams_finished_at
            # A local raw failure also surfaces as EOF or EPIPE.
            next false if @raw_failed

            # The connection was empty, so a peer that resets it after the
            # GOAWAY, as a client retiring it raw-first does, lost no work.
            @drained = true
            true
          rescue StandardError
            !@streams_finished_at.nil?
          ensure
            abort
          end
          @drain_task.run
          Internal.wait(@drain_task, expires)
        rescue ::Async::TimeoutError
          # Decided before the abort, whose forced teardown empties the
          # connection.
          finished = streams_finished_by?(expires)
          abort
          finished
        end

        # Finishes a connection whose final GOAWAY is already written: stops
        # upkeep, half-closes and discards input until EOF, bounded by `within`
        # on `clock`. A later drain joins it under its own grace. Returns the
        # new drain task, or nil when an existing drain or abort already owns
        # the connection.
        def quiesce(parent, clock:, within:)
          return if @drain_task || @aborted

          # A too_many_pings decision can quiesce while streams still run.
          streams_finished if empty? && !@upkeep&.violated?
          @drain_task = ::Async::Task.new(parent, finished: false) do |task|
            timer = ::Async::Task.new(task, finished: false) do
              clock.sleep(within)
              abort
            end
            timer.run
            stop_maintenance
            finish_drain
          rescue EOFError, *PEER_LEFT
            next true if @streams_finished_at
            next false if @raw_failed

            @drained = true
            true
          rescue StandardError
            !@streams_finished_at.nil?
          ensure
            Internal.cancel(timer)
            abort
          end
          @drain_task.run
          @drain_task
        end

        private

        # Records when a drain's streams finished, unless forced teardown
        # emptied the connection.
        def streams_finished
          @streams_finished_at = Internal.now unless @aborted || raw_failed?
        end

        def streams_finished_by?(expires) = !!@streams_finished_at && @streams_finished_at <= expires

        def finish_drain
          # Stopping the control writer would drop the reset of a stream that
          # has just failed.
          @connection.await_reset
          @finishing = true
          @connection.defer_close = true
          yield if block_given?
          stop_control
          @raw.shutdown(Socket::SHUT_WR)
          reader = @connection.reader_task
          cancel_root(reader)
          join_cancelled(reader) if reader
          # Discard unread inbound control bytes before closing TCP, so
          # the peer receives the complete response/GOAWAY rather than RST.
          # Retirement closes raw only after this read has left it.
          @discarding = true
          budget = @connection.read_budget
          begin
            loop do
              @raw.readpartial(16_384)
              next unless budget&.spent?

              ::Async::Task.current.yield
              budget.restart
            end
          ensure
            @discarding = false
            changed
          end
        end

        def retirement_parent=(parent)
          @lifetime = parent
        end

        def default_close_reason = @connection&.goaway_received? ? :goaway : :closed

        # Graceful close and drain stop upkeep before waiting for emptiness. A
        # keepalive writer still waiting for the guard stops at once.
        def stop_maintenance
          @maintenance_stopped = true
          stop_tasks(@maintenance)
        end

        # Control frames queued after the final GOAWAY are dropped.
        def stop_control = stop_tasks(@controls)

        def stop_tasks(tasks)
          tasks.each { |task| Internal.cancel(task) }
          tasks.reverse_each { |task| Internal.join(task) }
        end

        def retirement_completed? = !!@retirement_completed

        # Fails the peer at once, without closing the descriptor. On Ruby 4,
        # IO#close interrupts every fiber blocked on the socket through the
        # scheduler, and Async delivers that IOError by raising into the fiber
        # wherever it is suspended next, even after it has already left the
        # read. A shutdown wakes those fibers with EOF or EPIPE instead.
        # Retirement closes the descriptor once they have all left it.
        def fail_raw
          @raw_failed = true
          @raw.shutdown(Socket::SHUT_RDWR) if @raw && !@raw.closed?
        rescue IOError, SystemCallError
          nil
        end

        # Retirement starts, failing raw TCP, before the owner notification
        # can yield; a caller cancelled in that notification cannot leave it
        # unstarted. The notification still precedes any retirement join.
        def start_cleanup
          @cleanup.run
        ensure
          unusable
        end

        def retirement_roots
          [*@connection&.writer_tasks, *owned_roots].uniq
        end

        def owned_roots
          [@connection&.reader_task, *@tasks, *@maintenance, *@controls, *@supervisors, @task,
           *@connection&.output_tasks].compact.uniq
        end

        # Whether the task is a root only because it writes a frame. It can then be a
        # client caller's own, and its children are the caller's.
        def borrowed?(task) = !!@connection&.writer_tasks&.include?(task) && !owned_roots.include?(task)

        def capture_retirement
          # The joins need a parent before its child, which can be a writer.
          (owned_roots | retirement_roots).each { |task| capture_task(task) }
          members = @retirement_members.keys
          members.each { |task| capture_task(task) }
        end

        def capture_task(task)
          @retirement_members[task] = true
          task.children&.to_a&.each { |child| capture_task(child) unless child.transient? }
        end

        def owns_task?(task)
          capture_retirement
          while task
            return true if @retirement_members.key?(task)
            return false if task.transient?

            task = task.parent
          end
          false
        end

        def forget_member(task)
          return if @cancelled_roots.key?(task)

          @retirement_members.delete(task)
          task.children&.to_a&.each { |child| forget_member(child) }
        end

        def cancel_root(task)
          return if !task || @cancelled_roots.key?(task) || task.finished?

          # Record cascade coverage before cancellation can reenter or reparent.
          mark_cancelled(task, !borrowed?(task))
          task.cancel
          # The first request can remain deferred by the pinned frame/response
          # guard. Deliver it now, once, rather than waiting on that guard.
          force_deferred(task)
        end

        def force_deferred(task)
          return if @forced_roots.key?(task) || task.finished? || !task.cancel_deferred?

          @forced_roots[task] = true
          task.cancel
        end

        # The value tells the joins whether to cancel what the task leaves
        # running; see CompletionJoin.cancel_orphans.
        def mark_cancelled(task, owned)
          @cancelled_roots[task] = owned && !CompletionJoin.settled?(task) unless @cancelled_roots.key?(task)
          task.children&.to_a&.each { |child| mark_cancelled(child, owned) unless child.transient? }
        end

        def retire(error)
          # Failing raw TCP precedes any protocol, buffered stream or TLS
          # disposal.
          fail_raw
          # Every handler observes cancellation before raw failure, a task
          # cancel or a join can resume it.
          escapes = cancel_processing
          # An interruption of this cleanup task is retained at every step
          # below and skips no later one, so retirement still completes and
          # publishes before it is raised.
          # Best-effort scheduling hint only. A return proves no unwind or
          # completion; the retained-task joins below establish retirement.
          escapes << Internal::Teardown.capture { ::Async::Task.current.yield }
          # A failed or interrupted protocol close is reported or retained and
          # skips neither the member joins nor the disposal steps below.
          escapes << Internal::Teardown.capture { @connection&.close! }
          loop do
            capture_retirement
            writers = @connection&.writer_tasks || []
            roots = retirement_roots
            roots.reject! do |task|
              ancestor = task
              covered = false
              until ancestor.transient? || !(ancestor = ancestor.parent)
                covered ||= roots.include?(ancestor)
              end
              covered
            end
            roots.each do |task|
              next unless (interruption = Internal::Teardown.capture { cancel_root(task) })

              # Async delivers a cancel by transferring to the task, so this
              # interruption surfaced after delivery and needs no new cancel.
              # It can still skip forcing a deferred request.
              escapes.push(interruption, Internal::Teardown.capture { force_deferred(task) })
            end
            # An ancestor's cascade can leave the registered frame writer with
            # only a deferred request. Logical coverage is not forced delivery.
            writers.each { |writer| escapes << Internal::Teardown.capture { force_deferred(writer) } }
            # A join retains an interruption until its member has settled. A
            # join's own failure, such as joining the current task, still
            # escapes: retrying that member would never end.
            @retirement_members.dup.each_key do |task|
              join_cancelled(task)
            rescue StandardError
              raise
            rescue Exception => e # rubocop:disable Lint/RescueException -- the member has settled; retirement continues
              escapes << e
            end
            capture_retirement
            # A settled member can stay unfinished, with no signal, until
            # Async clears its fiber; finished? here would spin without yielding.
            break if @retirement_members.keys.all? { |task| CompletionJoin.settled?(task) }
          end
          # A drain's discard read is not a member, but the shutdown ends it
          # with EOF. The protocol stream and TLS socket below close raw too,
          # so every close waits for that read to leave raw.
          escapes << Internal::Teardown.capture { @progress.wait } while @discarding
          # A failed or interrupted disposal step, the final raw close
          # included, is reported or retained and skips neither a later one
          # nor retirement's completion.
          escapes << Internal::Teardown.capture { @connection&.finish_close(error) }
          escapes << Internal::Teardown.capture { @socket&.close }
          escapes << Internal::Teardown.capture { @raw.close if @raw && !@raw.closed? }
          @retirement_completed = true
          changed
          Internal::Teardown.finish(escapes)
        ensure
          # A retirement that ends early, such as on a failed join, still
          # releases the descriptor, although a fiber still blocked on raw may
          # then get a late close interrupt.
          Internal.raw_close(@raw)
        end
      end
    end
  end
end
