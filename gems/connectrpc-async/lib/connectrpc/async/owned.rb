# frozen_string_literal: true

module ConnectRPC
  module Async
    module Internal
      module H2
        # The server role on the connectrpc-http2 engine, loaded only when
        # CONNECTRPC_ASYNC_H2_ENGINE=owned (docs/plans/http2-engine.md, phase 1b
        # part 2). It implements the seam above in terms of ServerConnection and
        # ServerStream. Not yet here, so phase 2 owns them: receive window
        # growth (the windows stay at their configured sizes), two-phase drains
        # beyond a one-phase GOAWAY, control_timeout and the 100 ms control write,
        # HEAD, gRPC-Web, the Rack fallback's delivery order and raw-first
        # retirement beyond abort.
        #
        # Engine callbacks never yield, so whatever may wait (refuse_admission,
        # violate, stopping an output task, ending the resource) runs in the
        # connection's work task, which start_control starts.
        module Owned
          HTTP2 = ::ConnectRPC::HTTP2
          CODES = HTTP2::ErrorCode
          # How long the GOAWAY that ends a connection may take before raw
          # retirement, as the engine's own close gives it.
          LINGER = 1

          def self.server(io, **) = Connection.new(io, **)

          # The protocol-http2 and protocol-http errors that consumers of today's
          # engine see, for an engine error.
          def self.error(error)
            case error
            # Today's engine raises EOFError for content that ends short.
            when HTTP2::ContentLengthError
              EOFError.new("Expected #{error.declared} bytes, #{error.declared - error.received} bytes short!")
            when HTTP2::StreamError
              return ::Protocol::HTTP::RefusedError.new(error.message) if error.code == CODES::REFUSED_STREAM

              ::Protocol::HTTP2::StreamError.new(error.message, error.code)
            # A lost connection's cause is the socket's error, or the engine's
            # own, such as its write watchdog's TimeoutError, which today's
            # engine raises as an IOError.
            when HTTP2::ConnectionError
              cause = error.cause
              cause.is_a?(HTTP2::Error) ? self.error(cause) : cause || connection_error(error)
            when HTTP2::Error then IOError.new(error.message)
            else error
            end
          end

          def self.connection_error(error)
            case error.code
            when nil then IOError.new(error.message)
            when CODES::FLOW_CONTROL_ERROR then ::Protocol::HTTP2::FlowControlError.new(error.message)
            else ::Protocol::HTTP2::ProtocolError.new(error.message, error.code)
            end
          end

          # A handle whose `wait` is true once the frames queued so far are
          # written, and false if the connection ended first.
          def self.flushed(connection)
            written = ::Async::Promise.new
            ::Async::Task.new(::Async::Task.current, transient: true, finished: false) do
              written.resolve(connection.flush)
            rescue StandardError
              written.resolve(false)
            ensure
              written.resolve(false) unless written.resolved?
            end.run
            written
          end

          # What the engine reports, passed on to the host.
          class Events < HTTP2::Observer
            def initialize(connection)
              super()
              @connection = connection
            end

            def frame_received(_type, _stream_id, _length) = @connection.resource&.frame_read
            def ping_acknowledged(payload) = @connection.resource&.ping_acknowledged(payload)
            def stream_opened(_stream) = @connection.resource&.stream_opened
            def capacity_changed(_stream_count) = @connection.resource&.changed
            def ended(error) = @connection.later(:ended, error)

            # The engine has queued the ACK already, so a violation follows it.
            def ping_received(_payload)
              upkeep = @connection.resource&.upkeep
              @connection.later(:violate) if upkeep&.answers_pings? && upkeep.ping_violation?
            end

            def stream_writing(_stream, type, _length)
              @connection.resource&.upkeep&.stream_written if type <= ::Protocol::HTTP2::HeadersFrame::TYPE
            end
          end

          # A server connection behind the seam; see H2.
          class Connection
            attr_reader :resource, :admission
            attr_accessor :defer_close

            def initialize(io, resource:, admission:, stream_limit:, max_header_list_size:, windows:, clock:,
                           control_timeout:, write_timeout:)
              @resource = resource
              @admission = admission
              @io = io
              @live = {}.compare_by_identity
              @work = ::Async::Queue.new
              @observer = Internal.engine_observer
              settings = HTTP2::Settings::DEFAULT.with(max_concurrent_streams: stream_limit,
                                                       initial_window_size: windows.fetch(:stream),
                                                       max_header_list_size: max_header_list_size)
              limits = HTTP2::Limits.new(connection_window: windows.fetch(:connection),
                                         frame_write_timeout: write_timeout)
              @h2 = HTTP2::ServerConnection.new(io, settings: settings, limits: limits, clock: clock,
                                                    admit: method(:admit), reject: method(:reject),
                                                    observer: Events.new(self))
              _ = control_timeout
            end

            def engine = :owned

            def setup
              @h2.handshake(timeout: nil)
              @set_up = true
            end

            def start_control(parent)
              @control_parent = parent
              task = ::Async::Task.new(parent, finished: false) { work }
              @resource.maintain(task, control: true)
              task.run
            end

            def start_reading = @h2.start(parent: ::Async::Task.current)

            def each(task: ::Async::Task.current, &)
              while (request = accept_request)
                stream = request.stream
                worker = ::Async::Task.new(task, finished: false) { serve(stream, request, &) }
                @resource.track(worker)
                worker.run
              end
              finish_serving
            end

            def goaway_notice(debug)
              @h2.goaway_notice(debug: debug)
              Owned.flushed(@h2)
            end

            def queue_ping(payload)
              @h2.ping(payload)
              Owned.flushed(@h2)
            end

            # Any code other than NO_ERROR fails the connection.
            def goaway(debug, code: CODES::NO_ERROR)
              @cutoff = true
              code == CODES::NO_ERROR ? @h2.goaway(debug: debug) : @h2.abort(code, debug: debug)
              Owned.flushed(@h2)
            end

            def send_ping(payload)
              @h2.ping(payload)
              raise IOError, "HTTP/2 connection closed before its PING was written" unless @h2.flush
            end

            def open_stream_count = @h2.stream_count
            def busy? = @h2.stream_count.positive? || !@h2.writers.empty? || !output_tasks.empty?

            def cancel_processing
              @live.values.filter_map { |stream| Teardown.capture { stream.cancel_processing } }
            end

            def output_tasks
              @live.values.filter_map { |stream| stream.output_task unless stream.output_task&.finished? }
            end

            def writer_tasks = [*@h2.writers, *@h2.tasks]
            def reader_task = @h2.reader
            def goaway_received? = !@h2.goaway_received.nil?

            def final_goaway
              @h2.goaway
              @h2.flush
            end

            # Raw-first retirement already shut the socket down.
            def close!(*) = @h2.stop(@resource&.retirement_error)
            def finish_close(error = nil) = @h2.close(error)

            def read_budget
              ReadBudget.new(frames: ServerConnection::READ_BATCH, seconds: ServerConnection::READ_SLICE)
            end

            def retiring? = (@set_up && !@h2.open?) || !!@resource&.finished? || !!@resource&.raw_failed?

            # For a connection without a host; see the spec probe.
            def close(error = nil) = @h2.close(error)
            def closed? = !@h2.open?

            # Work that may wait, for the work task: :ended, :violate, :refuse
            # and :stop. Never yields.
            def later(*item) = @work.push(item)

            # Releases a stream that closed before `accept` returned it, which
            # no worker will finish.
            def forget(stream) = @live.delete(stream.engine)

            private

            # The engine's view of a stream that a callback reports, as the
            # host knows it.
            def admit(engine_stream) # rubocop:disable Naming/PredicateMethod -- the engine asks
              stream = Stream.new(self, engine_stream)
              fields = engine_stream.headers
              if fields.assoc(":method")&.last == "CONNECT"
                engine_stream.reset(CODES::PROTOCOL_ERROR)
                return false
              end
              if stream.grpc? && GRPCFields.oversized?(fields)
                engine_stream.reset(CODES::ENHANCE_YOUR_CALM)
                return false
              end
              if @admission && !@admission.send(:reserve_admission, stream)
                later(:refuse, stream)
                return false
              end
              @live[engine_stream] = stream
              true
            end

            # Over the header list limit a gRPC request, or one whose kept
            # pseudo-header fields are not a valid request, is reset with
            # ENHANCE_YOUR_CALM, and any other is answered with 431, as today.
            # Malformed requests are reset with PROTOCOL_ERROR. Extended CONNECT
            # gets 501.
            def reject(rejection)
              case rejection.reason
              when :header_list_size
                fields = rejection.headers
                pseudo = fields.select { |name, _| name.start_with?(":") }
                return if GRPCFields.content_type(fields.assoc("content-type")&.last) ||
                          RequestFields.validate(pseudo) != :valid

                [[":status", "431"]]
              when :extended_connect then [[":status", "501"]]
              end
            end

            def accept_request
              engine_stream = @h2.accept or return
              stream = @live.fetch(engine_stream) do
                Stream.new(self, engine_stream).tap do |made|
                  @live[engine_stream] = made
                end
              end
              stream.accepted
              stream.request(@io)
            end

            def serve(stream, request)
              response = error = written = refused = nil
              begin
                if stream.closed?
                  written = false
                else
                  response = yield(request)
                  if (refused = response.equal?(REFUSAL))
                    response = nil
                    written = stream.refuse
                  else
                    stream.exchange.http_status = response&.status if stream.exchange
                    unless stream.closed?
                      delivered = response
                      response = nil
                      written = stream.respond(delivered, request.head?)
                    end
                  end
                end
              rescue Exception => e # rubocop:disable Lint/RescueException -- cancellation also ends the exchange
                error = e
                stream.force_output if e.is_a?(::Async::Cancel) && @resource.finished?
                raise unless e.is_a?(StandardError)

                stream.fail(e)
              ensure
                finish_request(stream, request, response, written, error, refused)
              end
            end

            # A refusal is delivered once its reset is written, a response once
            # its END_STREAM is.
            def finish_request(stream, request, response, written, error, refused) # rubocop:disable Metrics/ParameterLists
              begin
                response&.close(error || stream.unsent_error)
                request.body&.close
                cleaned = true
              rescue StandardError => e
                error ||= e
              end
            ensure
              begin
                sent = stream.finish(refused)
              ensure
                begin
                  stream.exchange&.finish(written && cleaned && sent && !@resource.finished?, error)
                ensure
                  stream.dispatched!
                  @live.delete(stream.engine)
                  @admission&.send(:complete_admission, stream)
                  @resource.changed
                end
              end
            end

            # Each returns once no stream can come any more. A connection that
            # ended, or a peer that sent GOAWAY, gets its last frames, and the
            # resource ends it; a drain ends the connection itself.
            def finish_serving
              begin
                @h2.flush(timeout: LINGER)
              rescue HTTP2::TimeoutError
                nil
              end
              @resource.progress.wait until @ended || (!@cutoff && @h2.open?) || @resource.finished? ||
                                            @resource.finishing?
            end

            # An item that raises ends this task, as it would anyway, and a new
            # one takes the items after it.
            def work
              while (item = @work.dequeue)
                kind, value = item
                case kind
                when :ended then ended(value)
                when :violate then @resource.upkeep&.violate
                when :refuse then value.refused
                when :stop then value.stop_output
                end
              end
            rescue StandardError
              start_control(@control_parent) unless @resource.finished?
              raise
            end

            def ended(error)
              reason = error && Owned.error(error)
              reason ||= EOFError.new("The peer closed the connection") unless goaway_received?
              if @defer_close
                @resource.changed
              elsif @resource.outlives_peer?(reason)
                @resource.peer_departed!
              else
                begin
                  @h2.flush(timeout: LINGER)
                rescue HTTP2::TimeoutError
                  nil
                end
                @resource.abort(reason)
              end
            ensure
              @ended = true
              @resource.changed
            end
          end

          # The request of an owned stream.
          class Request < ::Protocol::HTTP::Request
            attr_reader :stream

            def initialize(stream, io, *)
              super(*)
              @stream = stream
              @io = io
            end

            def hijack? = false
            def peer = @io && (@peer ||= ::Protocol::HTTP::Peer.for(@io.respond_to?(:io) ? @io.io : @io))
          end

          # The request body: content stays in the engine's buffer until read,
          # and reading it returns its credit. It lets go of its stream at its
          # end, the stream's first error, which every later read raises, and
          # its close. A caller's own timeout or cancel interrupts a read and
          # ends nothing.
          class Input < ::Protocol::HTTP::Body::Readable
            attr_reader :length

            def initialize(stream, length)
              super()
              @stream = stream
              @length = length
            end

            def bound_progress(_clock, seconds) = @timeout = seconds
            def empty? = @stream.nil? && !@error

            def read
              raise @error if @error

              stream = @stream or return
              chunk = stream.read_input(@timeout)
              @stream = nil unless chunk
              chunk
            end

            # Ends the body with the stream's `error`; returns it.
            def failed(error)
              @stream = nil
              @error = error
            end

            def close(error = nil)
              stream = @stream
              @stream = nil
              stream&.finish_input(self, error)
              super
            end
          end

          # A stream behind the seam, and what its dispatch needs.
          class Stream
            include H2::ServerStream

            attr_reader :connection, :engine, :declared_length, :output_task
            attr_accessor :exchange

            def initialize(connection, engine)
              @connection = connection
              @engine = engine
              @closed = false
              @cancellation = CancellationSource.new
              length = engine.headers.assoc("content-length")&.last
              @declared_length = Integer(length, 10) if length
              @grpc = GRPCFields.content_type(engine.headers.assoc("content-type")&.last) == :grpc
              engine.on_reset { cancel_processing }
              engine.on_end { reject_trailers } if @grpc
              engine.on_close { |outcome| closed(outcome) }
            end

            def id = @engine.id
            def grpc? = @grpc
            def closed? = @closed
            def processing_cancellation = @cancellation&.token
            def detach_cancellation = @cancellation = nil

            def cancel_processing
              @cancellation&.cancel
            rescue StandardError
              nil
            end

            def dispatch_finished? = !!@dispatched && (!@output_task || @output_task.finished?)
            def dispatched! = @dispatched = true
            def accepted = @accepted = true
            def bound_input(clock, seconds) = @input&.bound_progress(clock, seconds)
            def bound_output(_clock, seconds) = @output_timeout = seconds
            def reclaim_input(_amount) = nil
            def input_stalled = @engine.reset(CODES::CANCEL)

            def finish_input(_input, error)
              error ? @engine.reset(CODES::INTERNAL_ERROR) : @engine.close_read
            rescue HTTP2::Error
              nil
            end

            def request(io)
              pseudo = {}
              headers = ::Protocol::HTTP::Headers.new
              @engine.headers.each do |name, value|
                value = value.b unless value.valid_encoding?
                if name.start_with?(":") then pseudo[name] = value
                elsif name != "content-length" then headers.add(name, value)
                end
              end
              @input = Input.new(self, @declared_length) unless @engine.headers_only?
              @request = Request.new(self, io, pseudo[":scheme"], pseudo[":authority"], pseudo[":method"],
                                     pseudo[":path"], "HTTP/2", headers, @input, pseudo[":protocol"],
                                     ->(status, fields = nil) { interim(status, fields) })
            end

            # Every error raised here ends the body. Others, such as a caller's
            # own timeout, pass through.
            def read_input(timeout)
              chunk = @engine.read(timeout: timeout)
              trailers unless chunk
              chunk
            rescue HTTP2::TimeoutError
              input_stalled
              raise @input.failed(RequestBodyTimeout.new("HTTP/2 request body made no progress within " \
                                                         "request_body_timeout"))
            rescue HTTP2::Error => e
              raise @input.failed(Owned.error(e))
            end

            # The head, and the body in an output task this one waits for.
            # Returns whether END_STREAM was committed. The body closes whatever
            # happens.
            def respond(response, head)
              return write_head([[":status", "500"]], true) if response.nil?

              body = response.body
              fields = [[":status", response.status.to_s]]
              length = body&.length
              fields << ["content-length", length.to_s] if length
              unless body && !head
                response.close
                return write_head(fields + Owned.fields(response.headers.header), true)
              end

              trailer = response.headers.trailer!
              begin
                write_head(fields.concat(Owned.fields(response.headers.header)), false)
              rescue Exception => e # rubocop:disable Lint/RescueException -- the body still closes
                body.close(e)
                raise
              end
              @closing = ::Async::Promise.new
              @output_task = ::Async::Task.new(::Async::Task.current, finished: false) { output(body, trailer) }
              @output_task.run
              @output_task.wait
              @ended_write
            end

            def refuse = @engine.reset(CODES::CANCEL)

            def fail(error)
              code = if @grpc && error.is_a?(ConnectRPC::Error) && error.code == "resource_exhausted"
                       CODES::ENHANCE_YOUR_CALM
                     else
                       CODES::INTERNAL_ERROR
                     end
              @engine.reset(code)
            rescue HTTP2::Error
              nil
            end

            def unsent_error
              @close_error || @connection.resource&.retirement_error ||
                ::Protocol::HTTP2::StreamClosed.new("HTTP/2 stream closed before the response was sent")
            end

            # Releases the engine stream, and returns whether its RST_STREAM,
            # for a refusal, or else its END_STREAM was written.
            def finish(refused)
              @engine.close
              outcome = @engine.wait
              refused ? outcome.reset_written? : outcome.end_written?
            rescue HTTP2::Error
              false
            end

            # Called from the work task once a stream is refused at HEADERS.
            def refused
              @connection.admission.send(:refuse_admission, request(nil), Written.new(@engine))
            end

            def stop_output
              task = @output_task
              return if @stopped || !task || task.finished?

              @stopped = true
              task.cancel
            end

            # A worker cancelled by retirement stops its output as upstream's
            # does: once, and once more if that started the body's close, so
            # that a close deferring cancellation is forced through once. It
            # waits for the output to settle, then raises the first
            # interruption of that wait.
            def force_output
              task = @output_task
              return if !task || task.finished? || task.current?

              closing = @closing.resolved?
              stop_once(task)
              begin
                @closing.wait
              rescue Exception => e # rubocop:disable Lint/RescueException -- the output still settles first
                interruption ||= e
                retry
              end
              stop_once(task) unless closing
              Internal.join_complete(task)
              raise interruption if interruption
            end

            private

            # Forces a cancellation that the task already deferred, or else
            # one that it defers now.
            def stop_once(task)
              return if task.finished?

              deferring = task.cancel_deferred?
              task.cancel
              task.cancel if !deferring && task.cancel_deferred?
            end

            def interim(status, fields)
              write_head([[":status", status.to_s], *Owned.fields(fields || {})], false)
            end

            def write_head(fields, ended)
              check_grpc(fields)
              @engine.write_headers(fields, end_stream: ended)
              @ended_write = ended
            rescue HTTP2::Error => e
              raise Owned.error(e)
            end

            def output(body, trailer)
              while (chunk = body.read)
                write(chunk)
              end
              fields = Owned.fields(trailer)
              if fields.empty?
                @engine.close_write
              else
                check_grpc(fields)
                @engine.write_trailers(fields)
              end
              @ended_write = true
            rescue ::Async::Cancel, StandardError => e
              failure = e
              raise
            ensure
              @closing.resolve(true)
              if failure
                body.close(failure.is_a?(HTTP2::Error) ? Owned.error(failure) : failure)
                fail(failure)
              else
                body.close
              end
            end

            def write(chunk)
              @engine.write(chunk, timeout: @output_timeout)
            rescue HTTP2::TimeoutError
              @engine.reset(CODES::CANCEL)
              raise ResponseBodyTimeout, "HTTP/2 response body received no flow-control credit within " \
                                         "response_body_timeout"
            rescue HTTP2::Error => e
              raise Owned.error(e)
            end

            def check_grpc(fields)
              return unless @grpc

              values = {}
              fields.each { |name, value| (values[name] ||= []) << value }
              GRPCProtocol.check_fields!(values)
            rescue ConnectRPC::Error => e
              @engine.reset(CODES::ENHANCE_YOUR_CALM) if e.code == "resource_exhausted"
              raise
            end

            # Request trailers become the request's trailing headers at its end.
            def trailers
              raise @input.failed(@trailer_error) if @trailer_error

              fields = @engine.trailers or return
              headers = @request.headers
              headers.trailer!
              fields.each do |name, value|
                headers.add(name, value, trailer: true)
              rescue ::Protocol::HTTP::InvalidTrailerError
                nil
              end
            end

            # gRPC trailers over its field limit are reset as they arrive, as
            # today, and the request's end raises instead of exposing them.
            def reject_trailers
              fields = @engine.trailers
              return unless fields && GRPCFields.oversized?(fields)

              @trailer_error = ::Protocol::HTTP2::StreamError.new("gRPC field block exceeds byte limit",
                                                                  CODES::ENHANCE_YOUR_CALM)
              @engine.reset(CODES::ENHANCE_YOUR_CALM)
            rescue HTTP2::Error
              # Including ContentLengthError: content short of its
              # content-length wins, since the engine raises that before it
              # returns the fields. They never reach the application, and the
              # body raises the short body's EOFError without a reset.
              nil
            end

            # A complete stream's output finishes its body's close itself. A
            # stream that closes before `accept` returned it has no worker.
            def closed(outcome)
              @closed = true
              @close_error = outcome.error && Owned.error(outcome.error)
              @connection.forget(self) unless @accepted
              return if outcome.result == :complete

              cancel_processing
              @connection.later(:stop, self) if @output_task && !@output_task.finished?
            end
          end

          # A refusal's handle, as `refuse_admission` waits for it.
          class Written
            attr_reader :value

            def initialize(stream)
              @stream = stream
            end

            def wait = (@value = @stream.wait.reset_written?)
          end

          def self.fields(headers)
            headers.map { |name, value| [name.to_s.downcase, value.to_s] }
          end
        end
      end
    end
  end
end
