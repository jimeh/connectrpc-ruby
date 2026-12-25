# frozen_string_literal: true

require_relative "completion_join"

require "English"
require "async/http/protocol/http1/server"

module ConnectRPC
  module Falcon
    # protocol-http1 v0.37.1+ closes the body only after the response is fully
    # written and flushed ("Defer `body.close` in `write_chunked_body`,
    # `write_fixed_length_body`, and `write_body_and_close`"). A clean close
    # after EOF or HEAD therefore marks the final flush, before close callbacks.
    # EOF tracking never inspects application payload bytes. While processing
    # still runs, a writer's transport failure signals it before this body,
    # and every body below it, closes.
    class HTTP1ResponseBody < ::Protocol::HTTP::Body::Wrapper
      # The error this body's own read raised, which the writer passes back
      # to close: a producer or input retirement failure, never a write's.
      attr_reader :producer_error

      def initialize(body, head:, retirement:, resource: nil)
        super(body)
        @head = head
        @retirement = retirement
        @resource = resource
      end

      # The writer rescues only StandardError, so cancellation during the final
      # flush closes with a nil error. Grace may start, but write_body raises
      # and the owner is closed undelivered, which ignores grace.
      def close(error = nil)
        @resource&.write_failed(error) if error && !error.equal?(@producer_error)
        retirement = @retirement
        @retirement = nil
        retirement.final_flushed if retirement && error.nil? && (@eof || @head)
      ensure
        super
      end

      # Output drained during the input read comes first. A head published
      # before any output could not wait for the input remainder, so it is
      # read once the first output chunk, or EOF, shows processing has
      # stopped reading input.
      def read
        chunk = @retirement&.prefetched? ? @retirement.next_prefetched : super
        chunk = @retirement.read_first(chunk) if @retirement
        @eof = true if chunk.nil?
        chunk
      rescue Exception => e # rubocop:disable Lint/RescueException -- close must recognize every error read raised
        @producer_error = e
        raise
      end

      def empty?
        empty = super
        @eof = true if empty
        empty
      end
    end
    private_constant :HTTP1ResponseBody

    # The connection's stream. One request body read can refill it many times,
    # such as for a chunk's size line and trailers, so the body bounds each
    # refill's wait rather than the whole read. Every other refill, such as for
    # a request head, is io-stream's own. Every write waits here, whatever it
    # carries, so a client that stops reading cannot hold one without limit.
    class HTTP1Stream < ::IO::Stream::Buffered
      # The request body whose read is in progress, if any.
      attr_writer :reader

      # Takes over `stream`'s socket and the bytes protocol detection read.
      def initialize(stream, resource)
        super(stream.io)
        @read_buffer = stream.peek { true }
        @resource = resource
      end

      # Raises the error that ended this connection's writes, if any. The bytes
      # that the write still had are lost, so nothing may follow them.
      def check_expired = (raise @expired if @expired)

      protected

      # As io-stream's, except that each wait is bounded. Bytes that the socket
      # takes at once start no timer.
      def syswrite(buffer)
        check_expired
        until buffer.empty?
          result = @io.write_nonblock(buffer, exception: false)
          result.is_a?(Symbol) ? wait_to_write(result) : buffer = buffer.byteslice(result..)
        end
      ensure
        # io-stream drops what a failed write had left, also when its task's
        # own timeout or cancellation ended it.
        cut_short unless buffer.empty? || @expired
      end

      # As io-stream's, errors included, except for who waits. Bytes that have
      # arrived are read without a wait.
      def sysread(size, buffer)
        return super unless (reader = @reader)

        while (result = sysread_nonblock(size, buffer)).is_a?(Symbol)
          reader.wait_ready(@io, result)
        end
        result
      rescue ::OpenSSL::SSL::SSLError => e
        raise ::IO::Stream::ConnectionResetError, "Connection reset by peer!" if
          e.message.include?("unexpected eof while reading")
      rescue Errno::ECONNRESET
        raise ::IO::Stream::ConnectionResetError, "Connection reset by peer!"
      rescue Errno::EBADF
        raise ::IOError, "stream closed"
      rescue ResponseBodyTimeout => e
        expire(e)
      end

      private

      # The socket reports room only once the client has read a large part of
      # what is queued, so while the client acknowledges data the wait gets its
      # limit again. The socket's own timeout covers the whole wait.
      def wait_to_write(event)
        timeout = @io.timeout
        limit, error, message = @resource.write_limit
        progressed? if limit
        while limit && (timeout.nil? || limit < timeout)
          # As in a body read's wait, the second look must not yield.
          return if @io.public_send(event, limit) || ::Fiber.blocking { @io.public_send(event, 0) }

          expire(error.new(message)) unless progressed?
          timeout &&= timeout - limit
        end
        @io.public_send(event, timeout) or expire(::IO::TimeoutError.new("write timeout"))
      end

      # Whether the client acknowledged more data since the last call.
      def progressed?
        @acknowledgements ||= WriteWatchdog.new(@resource, clock: nil, timeout: nil, progress: true)
        @acknowledgements.send(:progressed?)
      end

      def expire(error)
        cut_short(error)
        raise error
      end

      def cut_short(error = ::IOError.new("HTTP/1.1 response output was cut short"))
        @expired = error
        @resource.reset_on_close
      end
    end
    private_constant :HTTP1Stream

    # Framed request input. Whichever task reads it reports each read to the
    # connection's resource: framing completion starts disconnect detection,
    # and a failed read can signal processing (HTTP1Resource#read_failed). A
    # failed read also ends persistence, as on net/http. Nothing says where the
    # body goes on after malformed framing or an expired read, and the parser
    # keeps no error, so every later read, such as the unread remainder's,
    # raises the same error here instead of parsing from wherever the failed
    # one stopped.
    module HTTP1RequestBody
      FINAL_ERRORS = [::Protocol::HTTP::Error, RequestBodyTimeout].freeze
      NO_PROGRESS = "HTTP/1.1 request body made no progress within request_body_timeout"
      LATE = "HTTP/1.1 request body did not end within request_body_deadline"

      def initialize(connection, ...)
        super
        @resource = connection.resource
        @stream = connection.stream if @resource
        @read_error = nil
        @expires = nil
      end

      # Fails every read of this body that has not completed it `seconds` from
      # now, however steadily its bytes arrive. No timer runs between reads.
      def bound(seconds)
        @expires = now + seconds
      end

      def read
        # An exception raised inside a rescue clause takes the one being
        # handled as its cause. One already being handled when this read
        # began says nothing about this read's transport.
        ambient = $ERROR_INFO
        raise @read_error if FINAL_ERRORS.any? { |type| @read_error.is_a?(type) }

        @stream&.check_expired
        @stream&.reader = self
        chunk = @expires ? read_bounded { super() } : super
      rescue StandardError => e
        # The read that first raised a framing error has reported it.
        unless e.equal?(@read_error)
          @read_error = e
          @resource.connection.persistent = false if @resource
          @resource&.read_failed(e, ambient)
        end
        raise
      else
        @resource&.body_read(self)
        chunk
      ensure
        @stream&.reader = nil
      end

      # Waits for `event` on the socket during a read of this body, and raises
      # at the earliest limit, the first of equal ones: the write limit if TLS
      # has to write, the socket's own timeout, request_body_timeout for this
      # one wait or, without an Async task, request_body_deadline.
      def wait_ready(io, event)
        seconds, error, message = [
          (@resource.write_limit if event == :wait_writable),
          [io.timeout, ::IO::TimeoutError, event == :wait_writable ? "write timeout" : "read timeout"],
          [@resource.input_timeout, RequestBodyTimeout, NO_PROGRESS],
          [(@expires - now if @expires && !::Async::Task.current?), RequestBodyTimeout, LATE]
        ].compact.min_by { |limit, *| limit || Float::INFINITY }
        raise error, message if seconds&.negative?
        return if io.public_send(event, seconds)

        # A reactor that was blocked can fire its timers before it polls again,
        # so bytes that arrived within request_body_timeout may still be unseen.
        # This look must not yield, or another expired limit could decide first.
        raise error, message unless (message.equal?(NO_PROGRESS) || error == ResponseBodyTimeout) &&
                                    ::Fiber.blocking { io.public_send(event, 0) }
      end

      def read_failed? = !!@read_error

      private

      # An Async task's timer covers the whole read, including the flush of
      # response output before each refill. An application thread has no such
      # timer, so wait_ready bounds its waits.
      def read_bounded(&)
        return yield if HTTP1StreamInput.complete?(self)

        remaining = @expires - now
        raise RequestBodyTimeout, LATE if remaining <= 0

        task = ::Async::Task.current?
        task ? task.with_timeout(remaining, RequestBodyTimeout, LATE, &) : yield
      end

      def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end
    private_constant :HTTP1RequestBody

    class HTTP1FixedBody < ::Protocol::HTTP1::Body::Fixed
      include HTTP1RequestBody
    end
    private_constant :HTTP1FixedBody

    class HTTP1ChunkedBody < ::Protocol::HTTP1::Body::Chunked
      include HTTP1RequestBody
    end
    private_constant :HTTP1ChunkedBody

    # Input read to the peer's EOF. protocol-http1 before 0.42 reads a request
    # whose transfer coding is not chunked this way; later versions reject it.
    # Its framing never completes, so it starts no watcher.
    class HTTP1RemainderBody < ::Protocol::HTTP1::Body::Remainder
      include HTTP1RequestBody
    end
    private_constant :HTTP1RemainderBody

    # Watches one RPC's connection from the moment its request body is
    # complete until its processing completes, as Go's net/http background
    # read does. EOF (a FIN, a half-close or a TLS close_notify) or a
    # transport error signals processing. A byte it reads belongs to a
    # pipelined next request: it stays buffered for the parser and ends
    # detection without a signal. A socket timeout never ends detection.
    # Specs observe `state`: waiting, stopped_pipelined, signalled,
    # stopped_local or stopped_complete. The connection's HTTP1WatchLoop
    # runs it.
    class HTTP1Watcher
      attr_reader :state, :expired, :cause, :storage

      def initialize(resource, stream)
        @resource = resource
        @stream = stream
        @state = :waiting
        @expired = 0
      end

      # The loop's task runs the watcher until its first wait before this
      # returns, as a task started here did.
      def start(watch_loop)
        @loop = watch_loop
        # A task started here would have inherited this fiber's storage.
        @storage = ::Fiber.current.storage
        watch_loop.start(self)
      end

      # Processing completed. The watcher waits only for an event, which
      # consumes nothing, so stopping it there leaves every byte to the
      # parser.
      def complete
        return unless @state == :waiting

        @state = :stopped_complete
        @loop&.interrupt(self)
      end

      def stop_local
        @state = :stopped_local if @state == :waiting
      end

      # The loop's task calls this; nothing else does.
      def run
        while @state == :waiting
          result = read
          # The resource's own teardown owns the signal once it failed raw
          # TCP, so a local failure never signals here.
          return @state = :stopped_local if result == :local || @resource.send(:raw_failed?)

          case result
          when :data then return @state = :stopped_pipelined
          when :wait_readable, :wait_writable
            waited = wait(result)
            return @state = :stopped_local if waited == :local

            @expired += 1 unless waited
          else return signal(result)
          end
        end
      ensure
        # Retirement cancels a waiting watcher.
        @state = :stopped_local if @state == :waiting
      end

      private

      def read
        ReadAhead.read(@stream)
      rescue SystemCallError, ::OpenSSL::SSL::SSLError => e
        e
      rescue IOError
        :local
      end

      # A local close of the watched socket, such as input retirement's
      # abort_read after a failed write, raises IOError into this wait on
      # Ruby 4.
      def wait(event)
        @loop.wait(self) { ReadAhead.wait(@stream, event) }
      rescue IOError
        :local
      end

      def signal(cause)
        @cause = cause
        @state = :signalled
        @resource.peer_gone
      end
    end
    private_constant :HTTP1Watcher

    # One task per connection runs that connection's watchers in turn and
    # parks between them, so a watched request costs no task of its own.
    # Starting a watcher resumes the parked task at once, as starting a task
    # did, so its first wait is registered before the caller continues. A
    # waiting watcher stops through a preallocated exception raised into its
    # wait, where a cancel would also land, without the cancel's backtraces.
    # Retirement cancels the task (HTTP1Resource#retirement_roots).
    class HTTP1WatchLoop
      # Stops a waiting watcher whose processing completed.
      class Stop < StandardError; end
      private_constant :Stop

      attr_reader :task

      def initialize(parent)
        @parent = parent
        # An empty backtrace is never replaced, so a raise captures none.
        @stop = Stop.new("Watcher stopped").tap { |error| error.set_backtrace([]) }
      end

      # Only a parked loop can take a watcher. One busy in a listener that
      # blocked, or ended by retirement or a failure, cannot.
      def idle? = @task.nil? || (@parked && !@task.finished?)

      def start(watcher)
        @watcher = watcher
        if @task.nil?
          # Owned before it runs: a timeout or cancel can raise into the
          # caller after the task's first wait and before this returns.
          @task = ::Async::Task.new(@parent) { serve }
          @task.run
        else
          ::Fiber.scheduler.resume(@task.fiber)
        end
      end

      def interrupt(watcher)
        ::Fiber.scheduler.raise(@task.fiber, @stop) if @waiting.equal?(watcher)
      end

      # The watcher's only suspension point, so the only place a stop lands.
      def wait(watcher)
        @waiting = watcher
        yield
      rescue Stop
        :stopped
      ensure
        @waiting = nil
      end

      private

      # Fiber#storage= is experimental, so keys are set one by one. A fiber
      # that never had storage reports nil.
      def inherit(storage)
        ::Fiber.current.storage&.each_key { |key| ::Fiber[key] = nil unless storage&.key?(key) }
        storage&.each { |key, value| ::Fiber[key] = value }
      end

      # A new task started with no fiber-locals and the next request's storage,
      # so a parked one keeps neither a listener's locals nor a request's values.
      def forget
        inherit(nil)
        # Thread#keys is an Array of the current fiber's locals.
        locals = ::Thread.current.keys
        locals.each { |key| ::Thread.current[key] = nil }
      end

      def serve
        loop do
          watcher = @watcher
          @watcher = nil
          if watcher
            inherit(watcher.storage)
            watcher.run
            forget
          end
          @parked = true
          begin
            ::Fiber.scheduler.transfer
          rescue IOError
            # Ruby 4 delivers a close of the watched socket even to a fiber
            # that has left its wait for this park. The connection is closing;
            # a later watch starts another loop.
            break
          end
          @parked = false
        end
      ensure
        @parked = false
        # A watcher started as retirement ended this loop, before it ran.
        @watcher&.stop_local
      end
    end
    private_constant :HTTP1WatchLoop

    class HTTP1Connection < ::Async::HTTP::Protocol::HTTP1::Server
      # async-http handles BadRequest itself with a 400.
      class RequestHeadTooLarge < StandardError; end
      private_constant :RequestHeadTooLarge

      attr_accessor :resource
      attr_reader :request_fields, :request_expires

      # Since 0.42, protocol-http1 answers 400 to a head over 32 KiB or 1,024
      # fields. These options raise both limits past the point where
      # read_line? raises, so max_request_head_bytes alone decides. They also
      # bound each trailer section, which max_request_head_bytes does not
      # count, so they never go below upstream's default.
      def self.head_limits(max_request_head_bytes)
        return {} unless ::Protocol::HTTP1.const_defined?(:DEFAULT_HEAD_SIZE_LIMIT)

        limit = max_request_head_bytes + ::Protocol::HTTP1::DEFAULT_HEAD_SIZE_LIMIT
        { head_size_limit: limit, field_count_limit: limit }
      end

      def close_read
        # Forced retirement has failed raw TCP and closes it, the TLS socket
        # and this stream once every task has left them, so only the read
        # state ends here.
        return end_read if @resource&.send(:raw_failed?)

        super
      end

      def next_request
        return if @resource.draining || @resource.finished?

        # The previous request's watcher stops before the parser reads again.
        @resource.request_ended
        request = super
        @request_fields = request&.headers&.header
        # The Connect deadline for an unread remainder starts with the request.
        @request_expires = HTTP1StreamInput.connect_expires(@request_fields)
        if request
          fields = request.headers.header
          if fields.any? do |key, value|
            key.casecmp?("content-type") && value.downcase.start_with?("application/grpc-web")
          end &&
             fields.sum { |key, value| key.bytesize + value.bytesize + 32 } > GRPCProtocol::FIELD_LIMIT
            raise Error.new(:resource_exhausted, "Web field block exceeds byte limit"), cause: nil
          end
        end
        # Retirement can happen while the upstream parser is blocked.
        return if @resource.draining || @resource.finished?

        if request
          @resource.active = true
          @resource.request_started(request)
        end
        @resource.changed
        request
      rescue RequestHeadTooLarge
        self.persistent = false
        write_response(version, 431, {})
        write_body(version, nil)
        nil
      end

      # Chunk framing and trailers also use the line reader, after read_request returns.
      def read_request
        @head_remaining = @resource.max_request_head_bytes
        super
      ensure
        @head_remaining = nil
      end

      def read_line?
        line = super
        if line && @head_remaining
          # Upstream stripped only the CRLF. Count before it parses field whitespace.
          @head_remaining -= line.bytesize + CRLF.bytesize
          raise RequestHeadTooLarge if @head_remaining.negative?
        end
        line
      end

      # This listener never switches protocols, so an Upgrade offer is ignored
      # (RFC 9110 section 7.8). Upstream reads an offering request's body to
      # connection close; frame it normally instead so the response can be
      # sent. The connection still closes afterwards: a proxy that tunnels on
      # the client's offer alone would forward later bytes uninspected.
      # protocol-http1 0.42 added the version, which decides whether a
      # transfer coding is allowed. Before that, read_body's second argument
      # meant the opposite and there was no third.
      def read_request_body(method, headers, *rest)
        return super if method == ::Protocol::HTTP::Methods::CONNECT || !headers[::Protocol::HTTP1::UPGRADE]

        self.persistent = false
        rest.empty? ? read_body(headers) : read_body(headers, true, rest.first)
      end

      def read_fixed_body(length) = HTTP1FixedBody.new(self, length)
      def read_chunked_body(headers) = HTTP1ChunkedBody.new(self, headers)

      # As upstream's reader does, a body read to EOF ends persistence.
      def read_remainder_body
        self.persistent = false
        HTTP1RemainderBody.new(self)
      end

      # Neither status writer may emit 101, whichever route reaches it.
      # RackGuard turns the raise into 501; earlier listener checks keep the
      # server's own 101 responses from getting here.
      def write_response(version, status, headers, reason = nil)
        raise Unsupported, "Protocol switching is unsupported" if Integer(status, exception: false) == 101

        @resource.input_retirement&.read_first
        begin
          super
        rescue StandardError => e
          @resource.write_failed(e)
          raise
        end
      end

      # Only Rack fallback apps send interim responses, from their own task,
      # so a failure signals the fallback's token before the app sees it.
      # Before 0.43, protocol-http1 fails on nil headers after it wrote the
      # status line.
      def write_interim_response(version, status, headers = nil, reason = nil)
        raise Unsupported, "Protocol switching is unsupported" if Integer(status, exception: false) == 101

        begin
          super(version, status, headers || {}, reason)
        rescue StandardError => e
          @resource.write_failed(e)
          raise
        end
      end

      def each(task: ::Async::Task.current)
        super do |request, connection|
          response = yield(request, connection)
          if (retirement = @resource.input_retirement)
            retirement.response_body = response&.body
          elsif response && request.body
            @resource.prepare_unary_input(request, response.status)
          end
          response
        end
      rescue Exception => e # rubocop:disable Lint/RescueException -- cancellation also ends the exchange
        error = e
        raise
      ensure
        # Header failures and cancellation can bypass write_body entirely.
        begin
          @resource.exchange&.finish(false, error)
        ensure
          @resource.exchange = nil
          begin
            @resource.input_retirement&.close(false)
          ensure
            @resource.input_retirement = nil
            @resource.failed! if @resource.active
            @resource.active = false
            @resource.changed
          end
        end
      end

      # Match the writer's positional arguments. protocol-http1 0.42 added a
      # fifth `request` argument (socketry/protocol-http1#65).
      # rubocop:disable-next Style/OptionalBooleanParameter
      def write_body(version, body, head = false, trailer = nil, *rest)
        retirement = @resource.input_retirement
        # A body written while processing runs is watched for write failures.
        watched = @resource if @resource.processing?
        if body && (retirement || watched)
          body = wrapped = HTTP1ResponseBody.new(body, head: head, retirement: retirement, resource: watched)
        end
        super
        # write_empty_body flushes a nil body but has no body to close.
        retirement&.final_flushed unless body
        written = true
      rescue Exception => e # rubocop:disable Lint/RescueException -- cancellation also ends the exchange
        error = e
        @resource.failed! if e.is_a?(StandardError)
        # The connection header and an empty body are written outside the
        # body writers, whose close has signalled already.
        @resource.write_failed(e) unless wrapped&.producer_error.equal?(e)
        raise
      ensure
        # Upstream returns after final fixed/chunked bytes AND body callbacks.
        # async-http's fail_request writes from its own rescue clause, so the
        # ambient exception is not this response's.
        begin
          @resource.exchange&.finish(!!written, error)
        ensure
          begin
            @resource.input_retirement&.close(!!written)
          ensure
            @resource.input_retirement = nil
            @resource.exchange = nil
            @resource.active = false
            @resource.changed
          end
        end
      end

      private

      def end_read
        return if state == :closed

        self.persistent = false
        receive_end_stream! if %i[open half_closed_local].include?(state)
      end
    end
    private_constant :HTTP1Connection

    # Unread HTTP/1 input and the connection's retirement after the reply,
    # for Connect streaming and unary input, which the connection task reads,
    # and rejected Web input, which its processor reads before releasing the
    # response. Framing completion never relies on empty?, which also becomes
    # true on error.
    class HTTP1StreamInput
      # net/http's maxPostHandlerReadBytes.
      READ_LIMIT = 262_144

      attr_writer :input, :response_body

      # Core rejects an invalid timeout itself; only a valid one bounds the read.
      def self.connect_expires(fields)
        timeouts = (fields || []).filter_map { |key, value| value if key.casecmp?("connect-timeout-ms") }
        return unless timeouts.size == 1 && /\A[0-9]{1,10}\z/.match?(timeouts.first) && timeouts.first.to_i.positive?

        Process.clock_gettime(Process::CLOCK_MONOTONIC) + (timeouts.first.to_i / 1000.0)
      end

      # A reusable connection stays open when the read reaches EOF within
      # the limit, as net/http keeps it; Connect streaming never reuses one.
      def initialize(body, raw:, connection:, resource: nil, fields: nil, request_body_timeout: nil, expires: nil,
                     reuse: false)
        @body = body
        @framed = body&.body
        @raw = raw
        @connection = connection
        @resource = resource
        @request_body_timeout = request_body_timeout
        @expires = expires
        @reuse = reuse
        @discarded = 0
        # net/http never reads the body of an Expect: 100-continue request it
        # has not answered, and this server never sends 100 Continue.
        @expect_continue = (fields || []).any? do |key, value|
          key.casecmp?("expect") && value.strip.casecmp?("100-continue")
        end
      end

      def on_close(&completion)
        @completion = completion
      end

      def self.complete?(framed)
        case framed
        when nil then true
        when ::Protocol::HTTP1::Body::Fixed then framed.remaining.zero?
        when ::Protocol::HTTP1::Body::Chunked then !framed.length.nil?
        else false
        end
      end

      def framed_complete? = self.class.complete?(@framed)

      def head_resolved(status)
        @retiring = status == 505 || !framed_complete?
        # A bidi 505 peer may wait for the response before sending more, as
        # net/http leaves a full-duplex body unread.
        @read_pending = @retiring && status != 505 && !@expect_continue
        # A reusable connection decides after its read.
        @connection.persistent = false if @retiring && !(@reuse && @read_pending)
      end

      def retiring? = !!@retiring

      def processor_finished
        @input&.release_remainder
        @input = nil
        @body&.close if framed_complete?
        @processed = true
      end

      # Reads the unread remainder before the response, as net/http does
      # before writing its head, so a client that finishes its upload before
      # reading neither deadlocks nor fails a late write on close. For Connect
      # input only the connection task reads here, once the original processor
      # has stopped reading: it has finished, or it has produced response
      # output, which core does only after a handler's last input read. A head published
      # without output, such as early client-stream headers, is written
      # first, and the read waits for the first output chunk or EOF, which
      # is returned unchanged.
      def read_first(output = nil)
        return output unless @read_pending && (@processed || output || output_queued?)

        @read_pending = false
        if read_needed?
          @processed ? read_remainder : drain_output { read_remainder }
        end
        settle_reuse if @reuse
        output
      end

      def prefetched? = !!@prefetched&.any?

      def next_prefetched = @prefetched.shift

      def final_flushed
        return if @close_expires

        @close_expires = now + 0.5
      end

      # Whether the delivered response's post-flush wait is all that remains.
      def lingering? = !!@lingering

      def close(delivered)
        return if @closed

        @closed = true
        begin
          if delivered && @processed && @retiring
            retire if @close_expires
          elsif !delivered || !@processed
            abort_read
          end
        rescue StandardError
          # Hygiene cannot change an already observed RPC delivery outcome.
          abort_read
        ensure
          begin
            # A retired connection is never reused, even after complete framing.
            abort_read if @retiring || !delivered || !@processed
          ensure
            begin
              @body&.close
            ensure
              @completion&.call
            end
          end
        end
      end

      private

      # Like net/http's rstAvoidanceDelay, the half-closed connection waits
      # without reading, so later input stays unread until the close.
      def retire
        # HTTP completion is already observed. TLS cleanup must not precede
        # this raw TCP half-close or extend the one final-flush budget.
        @raw.shutdown(Socket::SHUT_WR)
        remaining = @close_expires - now
        return unless remaining.positive? && !@raw.closed? && !forced?

        # A drain counts the exchange as finished from here.
        @lingering = true
        @resource&.changed
        ::Async::Task.current.sleep(remaining)
      end

      # A declared remainder at or above the limit is not read, as on net/http.
      def read_needed?
        return false if forced? || framed_complete?
        return false if @framed.is_a?(::Protocol::HTTP1::Body::Fixed) && @framed.remaining >= READ_LIMIT

        !(@expires && @expires <= now)
      end

      # request_body_timeout bounds each read wait and the Connect deadline
      # bounds the whole read, as ReadTimeout does for net/http. Reads stop
      # once they reach the limit. A chunked read returns at most 64 KiB, so
      # the last one can pass the limit by less than that.
      def read_remainder
        # Hygiene never signals processing, even while processing still runs.
        @resource&.hygiene = true
        until framed_complete? || @discarded >= READ_LIMIT
          wait = @request_body_timeout
          if @expires
            remaining = @expires - now
            return if remaining <= 0

            wait = wait ? [wait, remaining].min : remaining
          end
          chunk = wait ? ::Async::Task.current.with_timeout(wait) { @body.read } : @body.read
          return unless chunk

          @discarded += chunk.bytesize
        end
      rescue StandardError
        # A stalled, expired or malformed remainder still receives the
        # response, and the connection retires after it, as on net/http.
        nil
      ensure
        @resource&.hygiene = false
      end

      # Like net/http, a reusable connection stays open only when the read
      # reached EOF and no earlier read failed; otherwise its head says it
      # closes after the reply.
      def settle_reuse
        if framed_complete? && !@framed.read_failed?
          @retiring = false
        else
          @connection.persistent = false
        end
      end

      # Forced retirement has already failed raw TCP and closes it once every
      # task has left it; the connection's own close_read ends framed input.
      def abort_read
        return if forced?

        @raw.close unless @raw.closed?
        # Finishable.close must still resolve after raw-first teardown. Closing
        # connection state first prevents framed close_read on an already shut IO.
        @connection.close
      rescue IOError, SystemCallError
        nil
      end

      def forced? = !!@resource&.send(:raw_failed?)

      # The processor's output write blocks until its queued fragment is
      # read, and its RPC deadline would then fail it mid-message. Drain that
      # output into memory while the input read runs. Once processing has
      # stopped reading input, its remaining output is the response message
      # and terminal it already holds: H1 serves no bidi, and core reads a
      # server stream's input to EOF before its handler runs, so only a
      # client stream's single result or an error terminal can remain. The drain reads Async's OutputBody
      # itself, so it never waits for processing completion or lifecycle
      # observers; the wrappers above it only observe close. A failed output
      # raises again from the response body's next live read.
      def drain_output
        source = output_body
        return yield unless source

        @prefetched ||= []
        drain = ::Async::Task.current.async do
          while (chunk = source.read)
            @prefetched << chunk
          end
        rescue StandardError
          nil
        end
        begin
          yield
        ensure
          # A pending OutputBody#read takes no fragment until it wakes.
          drain.stop
        end
      end

      def output_body
        body = @response_body
        body = body.body while body.is_a?(::Protocol::HTTP::Body::Wrapper)
        body if body.respond_to?(:queued_bytes)
      end

      # Async's OutputBody holds one fragment until the connection task reads it.
      def output_queued? = !!output_body&.queued_bytes&.positive?

      def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end
    private_constant :HTTP1StreamInput

    # One request's original framing and deadline, owned only by native Web H1.
    # Its processor reads the unread remainder as Connect input does, before
    # releasing the staged terminal and rejection head.
    class HTTP1RejectedInput
      def initialize(body, raw:, connection:, headers:, resource:, fields: nil, request_body_timeout: nil)
        @body = body
        @raw = raw
        @connection = connection
        @resource = resource
        @fields = fields
        @request_body_timeout = request_body_timeout
        # Capture before processing. Invalid fields remain core's validation
        # responsibility and must not change its validation order.
        @deadline = GRPCProtocol.request_deadline(headers)
      rescue Error
        @deadline = nil
      end

      def close(error = nil)
        return if @closed

        @closed = true
        begin
          raise error if error

          if @body && (retirement = read_remainder)
            # A retiring connection's owner closes the body after the reply.
            @resource.input_retirement = retained = retirement
          end
          finished = true
        ensure
          # Cancellation and owner retirement must fail raw TCP before
          # Finishable/body or TLS cleanup can yield. Never signal RPC
          # cancellation.
          begin
            abort_read unless finished
          ensure
            @body&.close unless retained
          end
        end
      end

      # Retirement closes raw TCP once every task has left it. A close here would
      # leave the connection's task waiting if it is writing the response.
      def abort_read
        @resource.send(:fail_raw) unless @resource.send(:raw_failed?)
      end

      private

      # protocol-http1's Fixed/Chunked reads are <=64 KiB and preserve framing,
      # including a core input adapter's discarded readahead remainder.
      # Returns the owner that retires the connection after the reply when
      # the remainder stays unfinished.
      def read_remainder
        expires = now + @deadline.remaining if @deadline
        input = HTTP1StreamInput.new(@body, raw: @raw, connection: @connection, resource: @resource, fields: @fields,
                                            request_body_timeout: @request_body_timeout, expires: expires,
                                            reuse: true)
        input.processor_finished
        input.head_resolved(nil)
        input.read_first
        raise IOError, "Connection retired" if @resource.send(:raw_failed?)

        input if input.retiring?
      end

      def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end
    private_constant :HTTP1RejectedInput

    # A Rack fallback app's view of its request's token, which RackGuard
    # injects as env["connectrpc.cancellation"]. The first listener
    # registered on the thread that created it starts disconnect detection,
    # once the request body is also complete, so a request that never
    # listens pays nothing. A listener from another thread still runs on a
    # signal but starts no Async task on this reactor.
    class HTTP1FallbackCancellation
      def initialize(resource, token)
        @resource = resource
        @token = token
        @thread = Thread.current
      end

      def cancelled? = @token.cancelled?
      def reason = @token.reason
      def check! = @token.check!

      def on_cancel(&)
        registration = @token.on_cancel(&)
        resource = @resource
        if resource && !@listened && Thread.current.equal?(@thread)
          @listened = true
          resource.fallback_listened(self)
        end
        registration
      end

      private

      # The resource detached this request, so a token the app retains keeps
      # neither the resource nor its connection reachable.
      def release
        @resource = nil
      end
    end
    private_constant :HTTP1FallbackCancellation

    # Serial HTTP/1 ownership. It deliberately has no HTTP/2 stream/GOAWAY API.
    #
    # Each dispatched request gets its own cancellation source. A native RPC
    # takes its token, which starts disconnect detection once its request
    # body is complete; a Rack fallback request gets a wrapper whose first
    # listener starts it, once the body is complete too. Either detaches when
    # processing completes, so a later signal changes nothing. EOF or a
    # transport error seen by the watcher, a failed native body read, a failed
    # response write and a hard stop signal it, as Go's net/http cancels a
    # request context. Once the peer is known gone, every later request on
    # the connection starts cancelled.
    class HTTP1Resource
      DEFAULT_MAX_REQUEST_HEAD_BYTES = 1_048_576

      # Write and read failures that mean the peer is gone, or no longer reads.
      TRANSPORT_ERRORS = [::Protocol::HTTP::RemoteError, SystemCallError, ::OpenSSL::SSL::SSLError,
                          ResponseBodyTimeout].freeze

      attr_accessor :raw, :socket, :task, :snapshot, :ready, :draining, :active, :exchange, :input_retirement
      attr_reader :connection, :generation, :progress, :activity_at, :max_request_head_bytes
      attr_writer :hygiene

      def self.transport_error?(error) = TRANSPORT_ERRORS.any? { |type| error.is_a?(type) }

      def initialize(stream, progress:, generation:, request_body_timeout: nil, unary_route: nil,
                     input_stream_route: nil, response_body_timeout: nil, frame_write_timeout: nil,
                     output_stream_route: nil, max_request_head_bytes: DEFAULT_MAX_REQUEST_HEAD_BYTES)
        @max_request_head_bytes = max_request_head_bytes
        @thread = Thread.current
        @request_body_timeout = request_body_timeout
        @unary_route = unary_route
        @input_stream_route = input_stream_route
        @response_body_timeout = response_body_timeout
        @frame_write_timeout = frame_write_timeout
        @output_stream_route = output_stream_route
        @connection = HTTP1Connection.new(HTTP1Stream.new(stream, self), "HTTP/1.1",
                                          **HTTP1Connection.head_limits(max_request_head_bytes))
        @connection.resource = self
        @shared_progress = progress
        @progress = ::Async::Condition.new
        @generation = generation
        @tasks = []
        @retirement_members = {}
        @cancelled_roots = {}
        @forced_roots = {}
        @activity_at = now
        @active = @ready = @draining = @aborted = @finishing = false
      end

      def changed
        @activity_at = now
        @progress.signal
        @shared_progress.signal
      end

      def track(task)
        raise IOError, "Connection is retiring" if @aborted

        @tasks.reject!(&:finished?)
        @tasks << task
        task
      end

      def empty? = !@active && @tasks.all?(&:finished?)
      def finished? = @aborted
      def finishing? = @finishing || @draining

      def failed!
        @failed = true
      end

      def request_started(request)
        @framed = request.body
        # Client-streaming and bidi routes may idle between messages.
        @input_timeout = (@request_body_timeout if @framed && !@input_stream_route&.call(request))
        # Server-streaming and bidi responses may wait for their consumer.
        @output_timeout = (@response_body_timeout unless @output_stream_route&.call(request))
        @source = CancellationSource.new
        # Go's connection context: a peer known gone cancels every later
        # request before core builds its Context.
        @source.cancel if @peer_gone
      end

      def request_ended
        # Covers the 400 or 431 that answers a head which starts no request.
        @output_timeout = @response_body_timeout
        @source = nil
        @armed = false
        release_fallback
        stop_watching
      end

      # The token for the current request's RPC. Detection starts at once
      # when its body is already complete, otherwise with the read that
      # completes it.
      def processing_cancellation
        return unless (source = @source)

        @armed = true
        @processing_task = ::Async::Task.current
        watch if HTTP1StreamInput.complete?(@framed)
        source.token
      end

      # The current request's token for a Rack fallback app. Nothing watches
      # until a listener registers on it (fallback_listened).
      def fallback_cancellation
        return unless (source = @source)

        @processing_task = ::Async::Task.current?
        @fallback = HTTP1FallbackCancellation.new(self, source.token)
      end

      # Core registers its listener before it reads the body, so detection
      # starts at the later of the first listener and body EOF; starting
      # earlier would read the request's own body as a pipelined request.
      def fallback_listened(token)
        return if !token.equal?(@fallback) || @source.nil? || @listening

        @listening = true
        watch if HTTP1StreamInput.complete?(@framed)
      end

      # How long a handler's read may wait for request body bytes, nil for no
      # limit. Input hygiene times its own reads, and async-http's discard of an
      # unread body after the response keeps idle_timeout.
      def input_timeout = (@input_timeout if @active && !@hygiene)

      # How long one wait of a response write may last, with the error its
      # expiry raises, or nil for no limit.
      def write_limit
        option, seconds = { frame_write_timeout: @frame_write_timeout, response_body_timeout: @output_timeout }
                          .compact.min_by(&:last)
        [seconds, ResponseBodyTimeout, "HTTP/1.1 client took no response bytes within #{option}"] if seconds
      end

      # Makes the close reset the connection and drop what the kernel still
      # queues. After a normal close, an HTTP/1.0 client could take a cut-off
      # response without a length for a whole one.
      def reset_on_close
        @resetting = true
        @raw.setsockopt(::Socket::Option.linger(true, 0))
      rescue IOError, SystemCallError
        nil
      end

      # Bounds the current request's whole body, if it has one.
      def bound_input(seconds) = @framed&.bound(seconds)

      # A stale token from an earlier request never detaches a later one.
      def detach_fallback(token)
        return if token.nil? || !token.equal?(@fallback)

        detach_cancellation
      end

      # Processing completed: a later signal changes nothing, and the watcher
      # stops before the connection task can read again.
      def detach_cancellation
        @source = nil
        @armed = false
        release_fallback
        @processing_task = nil
        stop_watching
      end

      def processing? = (@armed || !@fallback.nil?) && !@source.nil?

      # Signals the current processing and returns the escapes for
      # Teardown.finish, as the HTTP/2 resource does. Never yields itself.
      def cancel_processing
        # A listener can make a child transient or move it away before the cancel
        # of its parent.
        cancel_relay.add(retirement_roots)
        source = @source
        escape = Teardown.capture { source&.cancel }
        escape ? [escape] : []
      end

      # Input hygiene reads only after processing stopped reading, so a read
      # it completes starts no watcher. A fallback starts one only once it
      # has a listener. A read completed on an application thread starts none,
      # since the watcher would wait on that thread instead of the reactor.
      def body_read(body)
        return unless Thread.current.equal?(@thread)
        return if @hygiene || @watcher || !(@armed || @listening) || @source.nil? || !body.equal?(@framed)

        watch if HTTP1StreamInput.complete?(body)
      end

      # A request body read that fails because the peer reset or closed
      # early signals processing before the error reaches core, as Go's
      # connReader does, so the call finishes canceled. The transport
      # decides, not the parser's error class: an early FIN inside a chunk
      # line raises ProtocolError. Malformed framing on a live connection
      # keeps its outcome. After this resource failed raw TCP itself, hard
      # stop owns the signal, and input hygiene never signals. A cause that
      # is the exception the reader was already handling when the read began
      # (`ambient`) is not this read's. A Rack fallback's failed rack.input
      # read keeps its outcome too. An expired request_body_timeout or
      # request_body_deadline cancels the call as on HTTP/2, but the peer is
      # still there. A read first flushes response output, whose expiry is a
      # failed write.
      def read_failed(error, ambient = nil)
        return write_failed(error) if error.is_a?(ResponseBodyTimeout)
        return if raw_failed? || !@armed || @source.nil? || @hygiene
        return @source.cancel if error.is_a?(RequestBodyTimeout)

        cause = error.cause unless error.cause.equal?(ambient)
        return unless HTTP1Resource.transport_error?(error) ||
                      (cause && HTTP1Resource.transport_error?(cause)) || !read_open?

        peer_gone
      end

      # A response write that fails on the transport while processing runs,
      # as Go's checkConnErrorWriter cancels.
      def write_failed(error)
        return if raw_failed? || !processing? || !HTTP1Resource.transport_error?(error)

        @source.cancel
      end

      def peer_gone
        @peer_gone = true
        @source&.cancel
      end

      def web_input(body, headers:)
        HTTP1RejectedInput.new(body, raw: @raw, connection: @connection, headers: headers, resource: self,
                                     fields: @connection.request_fields,
                                     request_body_timeout: @request_body_timeout)
      end

      def prepare_stream_input(body)
        @input_retirement = HTTP1StreamInput.new(body, raw: @raw, connection: @connection, resource: self,
                                                       fields: @connection.request_fields,
                                                       request_body_timeout: @request_body_timeout,
                                                       expires: @connection.request_expires)
      end

      # A Connect unary response is whole once processing finishes. Its
      # unfinished input is read before the head, as net/http does after a
      # handler returns, and the connection stays reusable only if the read
      # reaches EOF within the limit.
      def prepare_unary_input(request, status)
        return if HTTP1StreamInput.complete?(request.body.body) || !@unary_route&.call(request)

        input = HTTP1StreamInput.new(request.body, raw: @raw, connection: @connection, resource: self,
                                                   fields: @connection.request_fields,
                                                   request_body_timeout: @request_body_timeout,
                                                   expires: @connection.request_expires, reuse: true)
        input.processor_finished
        input.head_resolved(status)
        @input_retirement = input
      end

      # An interruptible caller raises an interruption at once and leaves
      # retirement to the cleanup task.
      def abort(interruptible: false)
        return if @cleanup&.current?

        capture_retirement
        owned = owns_task?(::Async::Task.current)
        launch = !@cleanup
        if launch
          @aborted = true
          # The cleanup task reports its own failure; no joiner raises it.
          @cleanup = ::Async::Task.new(@lifetime, transient: true, finished: false) { Teardown.run { retire } }
        end
        if owned
          @cleanup.run if launch
        else
          join(@cleanup, interruptible: interruptible) { @cleanup.run if launch }
        end
        nil
      end

      # A caller gets true when the exchange finished by its own `expires`,
      # however the peer leaves afterwards or the connection then retires.
      # A delivered response counts as finished during its post-flush wait.
      def drain(parent, expires)
        return wait(@drain_task, expires) if @drain_task

        if @aborted
          abort
          return true
        end

        @draining = true
        unless @ready
          abort
          return true
        end
        @drain_task = parent.async(finished: false) do
          @progress.wait until exchange_finished? || @aborted
          next false if @aborted || @failed

          @streams_finished_at = now unless @raw_failed
          @progress.wait until empty? || @aborted
          next !@streams_finished_at.nil? if @aborted

          @finishing = true
          # Cancel an idle parser only after the admitted response and callback
          # complete. Raw half-close preserves the HTTP wire-completion boundary.
          @raw.shutdown(Socket::SHUT_WR)
          CancelRelay.follow(@task) { cancel_root(@task) }
          join(@task)
          discard
        rescue EOFError
          # A local raw failure also surfaces as EOF.
          !@streams_finished_at.nil? || !@raw_failed
        rescue StandardError
          !@streams_finished_at.nil?
        ensure
          abort
        end
        wait(@drain_task, expires)
      rescue ::Async::TimeoutError
        # Decided before the abort, whose forced teardown ends the exchange.
        finished = !@streams_finished_at.nil? && @streams_finished_at <= expires
        abort
        finished
      end

      private

      def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)

      def exchange_finished?
        @tasks.all?(&:finished?) && (!@active || !!@input_retirement&.lingering?)
      end

      # Discards unread input until EOF, so the peer receives the complete
      # response rather than a reset. This read is not a retirement member;
      # retirement closes raw only after it has left raw.
      def discard
        raise EOFError if @raw_failed

        @discarding = true
        begin
          loop { @raw.readpartial(16_384) }
        ensure
          @discarding = false
          changed
        end
      end

      # Fails the peer at once without closing the descriptor, as the HTTP/2
      # resource does: on Ruby 4, IO#close interrupts every fiber blocked on
      # the socket, even after it has left the read. Retirement closes the
      # descriptor once its tasks have all left it. A connection that its close
      # resets sends no FIN first, which would end a cut-off response cleanly.
      def fail_raw
        @raw_failed = true
        @raw.shutdown(@resetting ? Socket::SHUT_RD : Socket::SHUT_RDWR) if @raw && !@raw.closed?
      rescue IOError, SystemCallError
        nil
      end

      def raw_failed? = !!@raw_failed

      # A connection that never watches never starts a loop. Its task runs
      # beside the handlers, under the session lifetime, so a request's end
      # never ends it.
      def watch
        return unless (task = @processing_task)

        @watcher = HTTP1Watcher.new(self, @connection.stream)
        # Retirement fails raw TCP first, and a watcher then stops at its
        # first read without a signal. A loop started now could outlive
        # retirement's capture of its roots.
        return @watcher.stop_local if raw_failed?

        unless @watch_loop&.idle?
          @watch_loop = HTTP1WatchLoop.new(@lifetime || task)
          @watch_loops = [*@watch_loops&.reject { |watch_loop| watch_loop.task&.finished? }, @watch_loop]
        end
        @watcher.start(@watch_loop)
      end

      def release_fallback
        fallback = @fallback
        @fallback = nil
        @listening = false
        fallback&.send(:release)
      end

      def stop_watching
        watcher = @watcher
        @watcher = nil
        watcher&.complete
      end

      # io-stream's readable? is false once the stream read EOF, and peeks
      # without consuming on an open socket.
      def read_open?
        !!@connection.stream&.readable?
      rescue IOError, SystemCallError
        false
      end

      def wait(task, expires)
        remaining = expires - now
        raise ::Async::TimeoutError if remaining <= 0

        ::Async::Task.current.with_timeout(remaining) { task.wait }
      end

      def retirement_parent=(parent)
        @lifetime = parent
      end

      def retirement_completed? = !!@retirement_completed

      # A loop replaced while busy stays a root until retirement ends it.
      def retirement_roots = [*@tasks, @task, *@watch_loops&.map(&:task)].compact.uniq

      def cancel_relay = @cancel_relay ||= CancelRelay.new

      def capture_retirement
        retirement_roots.each { |task| capture_task(task) }
        members = [*@retirement_members.keys, *@cancel_relay&.tasks]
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

      def cancel_root(task)
        return if !task || @cancelled_roots.key?(task) || task.finished?

        mark_cancelled(task)
        task.cancel
        force_deferred(task)
      end

      # Pinned HTTP/1 defers cancellation through response/body callbacks.
      # A deferred request still needs its one immediate forced delivery.
      def force_deferred(task)
        return if @forced_roots.key?(task) || task.finished? || !task.cancel_deferred?

        @forced_roots[task] = true
        task.cancel
      end

      def mark_cancelled(task)
        @cancelled_roots[task] = true
        task.children&.to_a&.each { |child| mark_cancelled(child) unless child.transient? }
      end

      def retire
        # Failing raw TCP precedes any protocol, buffered stream or TLS
        # disposal.
        fail_raw
        # Raw failure resumes no task before this cleanup yields, so the
        # handler observes cancellation before raw failure, a task cancel or
        # a join can resume it.
        escapes = cancel_processing
        # An interruption of this cleanup task is retained at every step below
        # and skips no later one, so retirement still completes and publishes
        # before it is raised.
        # Best-effort scheduling hint only. A return proves no unwind or
        # completion; the retained-task joins below establish retirement.
        escapes << Teardown.capture { ::Async::Task.current.yield }
        loop do
          capture_retirement
          roots = retirement_roots
          roots.reject! do |task|
            ancestor = task
            covered = false
            until ancestor.transient? || !(ancestor = ancestor.parent)
              covered ||= roots.include?(ancestor)
            end
            covered
          end
          cancel_relay.add(retirement_roots)
          roots.each do |task|
            next unless (interruption = Teardown.capture { cancel_root(task) })

            # Async delivers a cancel by transferring to the task, so this
            # interruption surfaced after delivery and needs no new cancel.
            # It can still skip forcing a deferred request.
            escapes.push(interruption, Teardown.capture { force_deferred(task) })
          end
          escapes << Teardown.capture { cancel_relay.follow }
          # A join retains an interruption until its member has settled. A
          # join's own failure, such as joining the current task, still
          # escapes: retrying that member would never end.
          @retirement_members.keys.reverse_each do |task|
            join(task)
          rescue StandardError
            raise
          rescue Exception => e # rubocop:disable Lint/RescueException -- the member has settled; retirement continues
            escapes << e
          end
          capture_retirement
          # A settled member can stay unfinished, with no signal, until Async
          # clears its fiber; finished? here would spin without yielding.
          break if @retirement_members.keys.all? { |task| CompletionJoin.settled?(task) }
        end
        # A drain's discard read is not a member, but the shutdown ends it
        # with EOF. The stream and TLS socket below close raw too, so every
        # close waits for that read to leave raw.
        escapes << Teardown.capture { @progress.wait } while @discarding
        # A failed or interrupted disposal step, the final raw close included,
        # is reported or retained and skips neither a later one nor
        # retirement's completion. A reset comes first, so TLS sends no
        # close_notify.
        escapes << Teardown.capture { close_raw } if @resetting
        escapes << Teardown.capture { @connection.close }
        escapes << Teardown.capture { @socket&.close }
        escapes << Teardown.capture { @raw.close if @raw && !@raw.closed? }
        @retirement_completed = true
        changed
        Teardown.finish(escapes)
      ensure
        # A retirement that ends early, such as on a failed join, still
        # releases the descriptor, although a fiber still blocked on raw may
        # then get a late close interrupt.
        close_raw
      end

      def close_raw
        @raw.close if @raw && !@raw.closed?
      rescue IOError, SystemCallError
        nil
      end

      # Local counterpart of the private Async helper; no shared public utility.
      def join(task, interruptible: false)
        return unless task

        CompletionJoin.call(task, interruptible: interruptible) { yield if block_given? }
      end
    end
    private_constant :HTTP1Resource
  end
end
