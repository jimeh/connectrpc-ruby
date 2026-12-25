# frozen_string_literal: true

module ConnectRPC
  module Async
    module Internal
      module H2
        # The server role on the connectrpc-http2 engine, loaded only when
        # CONNECTRPC_ASYNC_H2_ENGINE=owned (docs/plans/http2-engine.md). It
        # implements the seam above in terms of ServerConnection and ServerStream.
        #
        # Engine callbacks never yield, so whatever may wait runs in a task:
        # refuse_admission, violate and stopping an output task in the work task,
        # which start_control starts, and what the connection's end means for the
        # resource in the reader task. A failure of ours aborts the resource from
        # a task of its own, because for a drain only the reader finds a peer that
        # left.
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
            def reset_received(stream_id, code) = @connection.reset_received(stream_id, code)
            def credit_waiting(stream) = @connection.credit_waiting(stream)
            def goaway_received(_last_id, code, _debug) = @connection.goaway_received(code)
            def ended(error) = @connection.ended(error)

            # The engine has queued the ACK already, so a violation follows it.
            def ping_received(_payload)
              upkeep = @connection.resource&.upkeep
              @connection.ping_violation if upkeep&.answers_pings? && upkeep.ping_violation?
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
              @live = {}
              @closers = {}.compare_by_identity
              @work = ::Async::Queue.new
              @end = ::Async::Promise.new
              @observer = Internal.engine_observer
              settings = HTTP2::Settings::DEFAULT.with(max_concurrent_streams: stream_limit,
                                                       initial_window_size: windows.fetch(:stream),
                                                       max_header_list_size: max_header_list_size)
              limits = HTTP2::Limits.new(connection_window: windows.fetch(:connection),
                                         receive_window_limit: windows[:limit], frame_write_timeout: write_timeout,
                                         control_timeout: control_timeout,
                                         control_write_timeout: CONTROL_WRITE_SECONDS)
              @h2 = HTTP2::ServerConnection.new(io, settings: settings, limits: limits, clock: clock,
                                                    admit: method(:admit), reject: method(:reject),
                                                    observer: Events.new(self))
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

            def start_reading
              parent = ::Async::Task.current
              @h2.start(parent: parent)
              @reader_task = ::Async::Task.new(parent, transient: true, finished: false) { read }
              @reader_task.run
            end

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
              code == CODES::NO_ERROR ? @h2.goaway(debug: debug) : @h2.abort(code, debug: debug)
              Owned.flushed(@h2)
            end

            def send_ping(payload)
              @h2.ping(payload)
              return if @h2.flush

              raise Owned.error(@h2.error) || EOFError.new("HTTP/2 connection closed before its PING was written")
            end

            # For the resource, which may be draining, a stream is open until its
            # last frame is written, where the engine closes it when that frame is
            # queued. What the connection's end cut off counts as one that is open
            # until the resource knows about that end.
            def open_stream_count
              return 1 if @lost && !@decided

              @h2.open? ? @live.each_value.count(&:open?) : 0
            end

            # Whether that is above zero. The host asks after each change, so this
            # stops at the first open stream.
            def open_streams?
              return true if @lost && !@decided

              @h2.open? && @live.each_value.any?(&:open?)
            end

            def busy? = @h2.stream_count.positive? || !@h2.writers.empty? || !output_tasks.empty?

            def cancel_processing
              @live.values.filter_map { |stream| Teardown.capture { stream.cancel_processing } }
            end

            def output_tasks
              @live.values.filter_map { |stream| stream.output_task unless stream.output_task&.finished? }
            end

            def writer_tasks = [*@h2.writers, *engine_tasks, *@closers.keys]

            # Its reader runs cancellation listeners, which can start tasks.
            def engine_tasks = @h2.tasks

            # Runs a response body's close on the current dispatch worker. That
            # counts as a writer, so retirement forces a cancel that the close
            # defers.
            def closing
              worker = ::Async::Task.current
              @closers[worker] = true
              yield
            ensure
              @closers.delete(worker)
            end

            # Lasts until the resource knows what the end of the connection means.
            def reader_task = @reader_task || @h2.reader

            def goaway_received? = !@h2.goaway_received.nil?

            def final_goaway
              @h2.goaway
              @h2.flush
            end

            # The GOAWAY and its flush follow every reset queued before.
            def await_reset = nil

            # Raw-first retirement already shut the socket down.
            def close!(*)
              @decided = true
              @h2.stop(@resource&.retirement_error)
            end

            def finish_close(error = nil) = @h2.close(error)

            def read_budget
              ReadBudget.new(frames: ServerConnection::READ_BATCH, seconds: ServerConnection::READ_SLICE)
            end

            def retiring? = (@set_up && !@h2.open?) || retired?

            # Whether the host started retirement, which fails the socket first. The
            # engine only learns of that when it uses the socket, or from close!.
            def retired? = !!@resource&.finished? || !!@resource&.raw_failed?

            # Whether retirement had started when the engine's connection ended.
            def ended_by_retirement? = !!@ended_by_retirement

            # For a connection without a host; see the spec probe.
            def close(error = nil) = @h2.close(error)
            def closed? = !@h2.open?

            # Work that may wait, for the work task: :violate, :refuse and :stop.
            # Never yields.
            def later(*item) = @work.push(item)

            # Queues the GOAWAY at once, so the control writer writes it in the same
            # turn as the ACKs before it. It ends the open streams on purpose, so
            # none of them is lost.
            def ping_violation
              note_end(:violation, false, IOError.new("HTTP/2 connection ended after too_many_pings"))
              @h2.abort(CODES::ENHANCE_YOUR_CALM, debug: "too_many_pings")
              later(:violate)
            end

            # An error code ends the connection at once on today's engine, so a
            # drain fails if any work is left then. This one still serves the open
            # streams.
            def goaway_received(code)
              return unless @resource

              if code.positive? && @resource.draining
                note_end(:peer_error, !@resource.empty?,
                         ::Protocol::HTTP2::GoawayError.new("The peer sent GOAWAY", code))
              end
              @resource.changed
            end

            # Reported once, after every stream closed. A peer that sent GOAWAY
            # before that had left as soon as no stream was open, whatever ended the
            # connection then. The engine's reader can go on before the reader task
            # runs, so what it knows is noted here.
            def ended(error)
              @ended_by_retirement = retired?
              lost = @live.each_value.any?(&:open?)
              unless goaway_received? && !lost
                reason = Owned.error(error) || EOFError.new("The peer closed the connection")
              end
              note_end(@h2.reader&.current? ? :reader : :local, lost, reason)
              @last_stream = @h2.goaway
              @end.resolve(true)
            end

            # The engine tells the observer of every reset, but a stream only of one
            # that came before our own. A stream that closed is gone for
            # Internal.engine_observer.
            def reset_received(stream_id, code)
              stream = @live[stream_id]
              if stream&.closed?
                stream.late_reset(code)
                @resource&.changed
                stream = nil
              end
              @observer&.reset_received(self, stream, code, false)
            end

            def credit_waiting(engine_stream)
              return unless @observer && (stream = @live[engine_stream.id])

              @observer.credit_wait(stream)
            end

            # Releases a stream that closed before `accept` returned it, which
            # no worker will finish.
            def forget(stream) = @live.delete(stream.id)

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
              if stream.oversized?(fields)
                engine_stream.reset(CODES::ENHANCE_YOUR_CALM)
                return false
              end
              if !stream.bad_request? && @admission && !@admission.send(:reserve_admission, stream)
                later(:refuse, stream)
                return false
              end
              @live[stream.id] = stream
              true
            end

            # Over the header list limit a gRPC request, or one whose kept
            # pseudo-header fields are not a valid request, is reset with
            # ENHANCE_YOUR_CALM, and any other is answered with 431, as today.
            # Malformed requests are reset with PROTOCOL_ERROR. Extended CONNECT
            # gets 501.
            def reject(rejection)
              reply = rejection_reply(rejection)
              # The observer is not told when the engine writes it.
              @resource&.upkeep&.stream_written if reply
              reply
            end

            def rejection_reply(rejection)
              case rejection.reason
              when :header_list_size
                pseudo = rejection.headers.select { |name, _| name.start_with?(":") }
                return if GRPCFields.content_type(rejection.content_type) ||
                          RequestFields.validate(pseudo) != :valid

                [[":status", "431"]]
              when :extended_connect then [[":status", "501"]]
              end
            end

            def accept_request
              engine_stream = @h2.accept or return
              stream = @live.fetch(engine_stream.id) do
                Stream.new(self, engine_stream).tap do |made|
                  @live[made.id] = made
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
                  response = stream.bad_request? ? ::Protocol::HTTP::Response[400, {}, nil] : yield(request)
                  if (refused = response.equal?(REFUSAL))
                    response = nil
                    written = stream.refuse
                  else
                    stream.exchange.http_status = response&.status if stream.exchange
                    settle_progress
                    unless stream.closed?
                      stream.respond(response, request.head?)
                      written = true
                    end
                  end
                end
              rescue Exception => e # rubocop:disable Lint/RescueException -- cancellation also ends the exchange
                error = e
                stream.force_output if e.is_a?(::Async::Cancel) && @resource.finished?
                # Also when the application cancelled its own request.
                stream.fail(e)
                raise unless e.is_a?(StandardError)
              ensure
                finish_request(stream, request, (response unless stream.body_taken?), written, error, refused)
              end
            end

            # Lets whoever an earlier change woke, such as the idle tracker, run
            # and wait again before a connection's only stream ends. Otherwise it
            # would see that end a turn later, and idle time counts from when it
            # does.
            def settle_progress
              ::Async::Task.current.yield if @h2.stream_count == 1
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
                  @live.delete(stream.id)
                  @admission&.send(:complete_admission, stream)
                  @resource.changed
                end
              end
            end

            # No stream can come any more. A drain ends the connection itself, and so
            # does the reader task once it ended. A peer that sent GOAWAY only waits
            # for its last frames, so the reader stops once they are written, and
            # that is the end. Without a drain it gets the control frames as well.
            def finish_serving
              flushed = false
              until @resource.finished? || @resource.finishing?
                if @end.resolved? || !goaway_received?
                  @resource.progress.wait
                elsif (stream = @live.each_value.find(&:open?))
                  stream.closed? ? stream.settle : @resource.progress.wait
                elsif flushed || @resource.draining
                  @h2.reader.cancel
                  @end.wait
                else
                  say_goodbye
                  flushed = true
                end
              end
            end

            # Returns whether the frames queued so far were written, or nil if they
            # still wait.
            def say_goodbye(timeout = LINGER)
              @h2.flush(timeout: timeout)
            rescue HTTP2::TimeoutError
              nil
            end

            # An item that raises ends this task, as it would anyway, and a new
            # one takes the items after it.
            def work
              while (item = @work.dequeue)
                kind, value = item
                case kind
                when :violate then @resource.upkeep&.violate
                when :refuse then value.refused
                when :stop then value.stop_output
                end
              end
            rescue StandardError
              start_control(@control_parent) unless @resource.finished?
              raise
            end

            # A drain cancels this task to read the socket itself, so the
            # engine's reader has left it when this one ends.
            def read
              @end.wait
              finish_reading
            ensure
              @decided = true
              @resource.changed
              Internal.cancel(@h2.reader)
              Internal.join(@h2.reader)
            end

            # What ended the connection, for the resource. The first event that says
            # so counts, and nothing after it changes that.
            #
            # - `by`: :peer_error, a GOAWAY with an error code in a drain;
            #   :violation, one PING too many; :reader, which found that the peer
            #   left or broke the protocol; or :local, any other failure.
            # - `lost`: whether that cut off work that the resource waits for.
            def note_end(by, lost, reason)
              return if @ended_by

              @ended_by = by
              @lost = lost
              @reason = reason
            end

            # Decides what the end of the connection means for the resource: the
            # peer left a drain, the peer ended the connection, or it failed. While
            # a drain's final GOAWAY is out, only a failure matters.
            def finish_reading
              return @resource.peer_departed! if departed?

              failed = failed?
              return if @defer_close && !failed

              failed ? fail_resource : @resource.abort(@reason)
            end

            # A write can fail before the reader sees that the peer left. What the
            # peer sent before that may open a stream, which is then lost.
            def departed?
              return false unless %i[reader local].include?(@ended_by) && @resource.outlives_peer?(@reason)

              Internal.join(@h2.reader)
              @lost = true if @h2.goaway > @last_stream
              @resource.outlives_peer?(@reason)
            end

            # Whether the connection failed, or its last GOAWAY did not go out.
            def failed?
              case @ended_by
              when :violation
                # Its GOAWAY has bounds of its own, which end this wait. The peer can
                # leave before it is written.
                Internal.join(@h2.reader)
                say_goodbye(0) == false
              when :reader
                error = @h2.error
                !@defer_close && !!error&.code && !error.remote? && !say_goodbye
              else @ended_by == :local
              end
            end

            # For the resource, an abort from the reader task says that the peer
            # left. It notes who aborted before it waits for anything.
            def fail_resource
              task = ::Async::Task.new(@control_parent, finished: false) { @resource.abort(@reason) }
              @resource.maintain(task, supervisor: true)
              task.run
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
            # Until its end was read, it failed or it was closed.
            def pending? = !@stream.nil?

            def read
              raise @error if @error

              stream = @stream or return
              chunk = stream.read_input(@timeout)
              @stream = nil unless chunk
              chunk
            end

            # Ends the body with the stream's `error`, unless another reader
            # already did with its own. Returns the one that counts.
            def failed(error)
              @stream = nil
              @error ||= error
              @error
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
              read_head
              @grpc = GRPCFields.content_type(engine.headers.assoc("content-type")&.last)
              engine.on_reset do |code|
                # Also once END_STREAM is committed, when the outcome does not tell.
                @reset ||= Owned.error(peer_reset(code)) unless end_stream_sent?
                settled!
                cancel_processing
              end
              engine.on_end do
                @request_ended = true
                reject_trailers
              end
              engine.on_close { |outcome| closed(outcome) }
            end

            def id = @engine.id
            def grpc? = @grpc == :grpc
            def closed? = @closed

            # Until its last frame is written, unless the peer reset it. After an
            # END_STREAM with the request still open, that is our reset.
            def open?
              return true unless @closed
              return false if @settled

              outcome = @engine.outcome
              !outcome.reset_written? && !(@request_ended && outcome.end_written?)
            end

            # Waits until the last frame of a closed stream is written or dropped.
            def settle
              @engine.wait
              settled!
            end

            # The peer waits for no more frames of this stream.
            def settled! = @settled = true

            # The peer's reset of a closed stream, which `on_reset` leaves out after
            # our own. It still cut off an END_STREAM that is being written.
            def late_reset(code)
              outcome = @engine.outcome
              @reset ||= Owned.error(peer_reset(code)) if outcome.result == :complete && !outcome.end_written?
              settled!
            end

            # Whether END_STREAM was written before any peer reset.
            def end_stream_sent? = !@reset && @engine.outcome.end_written?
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
            # A stream that the peer reset is settled before it closes.
            def input_pending? = !@closed && !@settled && !@request_ended && !!@input&.pending?

            def expire_input
              stall_input("HTTP/2 request body did not end within request_body_deadline") if input_pending?
            end

            def finish_input(_input, error)
              @input_closed = error.nil?
              return @engine.reset(CODES::INTERNAL_ERROR) if error

              @engine.close_read
              reset_if_finished
            rescue HTTP2::Error
              nil
            end

            # Whether the fields of a gRPC or gRPC-Web request are over gRPC's own
            # limit, which a larger header list limit leaves in place.
            def oversized?(fields) = !@grpc.nil? && GRPCFields.oversized?(fields)

            # Whether protocol-http finds the header fields invalid, such as two
            # content-type fields. As today, such a request gets 400 without
            # reaching the session, its admission or its hooks. Values that it
            # cannot join raise other errors, which must not leave this callback:
            # the engine would end the connection.
            def bad_request?
              return @bad_request unless @bad_request.nil?

              @headers.to_h
              @bad_request = false
            rescue StandardError
              @bad_request = true
            end

            def request(io)
              @input = Input.new(self, @declared_length) unless @engine.headers_only?
              Request.new(self, io, *@pseudo.values_at(":scheme", ":authority", ":method", ":path"), "HTTP/2",
                          @headers, @input, @pseudo[":protocol"],
                          ->(status, fields = nil) { interim(status, fields) })
            end

            # Every error raised here ends the body. Others, such as a caller's
            # own timeout, pass through.
            def read_input(timeout)
              chunk = @engine.read(timeout: timeout)
              # The engine still returns the content of a message that ended. As
              # today, a forbidden trailer takes it back and an oversized one does not.
              if @trailer_error && (chunk.nil? || @trailer_error.code == CODES::PROTOCOL_ERROR)
                raise @input.failed(@trailer_error)
              end

              trailers unless chunk
              chunk
            rescue HTTP2::TimeoutError
              raise stall_input("HTTP/2 request body made no progress within request_body_timeout")
            rescue HTTP2::Error => e
              raise @input.failed(engine_error(e))
            end

            # Writes the response: the head, and then the body in an output task that
            # this one waits for. Until `body_taken?`, closing the body is left to
            # the caller, whatever raises here. A stream that closes before its
            # response starts is no failure.
            def respond(response, head)
              return start_response([[":status", "500"]], true) if response.nil?

              body = response.body
              fields = [[":status", response.status.to_s]]
              length = body&.length
              fields << ["content-length", length.to_s] if length
              header = response.headers.header
              if body.nil? || head
                check_writable
                close_on_worker { response.close }
                # Read only now, as the close can add fields.
                return start_response(fields + Owned.fields(header), true)
              end

              trailer = response.headers.trailer!
              fields += Owned.fields(header)
              return respond_whole(fields, body, trailer) if complete?(body)

              start_response(fields, false)
              return close_on_worker { body.close(unsent_error) } if @closed

              run_output(body, trailer)
            end

            # Whether the response's body has left the dispatch worker: its output
            # owns it, or its close has started.
            def body_taken? = !!@body_taken

            def refuse = @engine.reset(CODES::CANCEL)

            # Ends the stream with a reset, unless it is closed. `calm` says whether
            # an exhausted resource resets it with ENHANCE_YOUR_CALM.
            def fail(error, calm: grpc?)
              code = if calm && error.is_a?(ConnectRPC::Error) && error.code == "resource_exhausted"
                       CODES::ENHANCE_YOUR_CALM
                     else
                       CODES::INTERNAL_ERROR
                     end
              @engine.reset(code)
            rescue HTTP2::Error
              nil
            end

            def fail_response(error)
              return if @closed || @settled

              exchange&.failure = error
              @engine.reset(H2.failure_code(error, grpc: grpc?, web: @grpc == :grpc_web))
            rescue HTTP2::Error
              nil
            end

            # Why a response that this stream did not carry was not sent: what ended
            # the stream or its connection, or else the `failure` to end it.
            def unsent_error(failure = nil)
              unsent_cause || (failure unless @closed) ||
                ::Protocol::HTTP2::StreamClosed.new("HTTP/2 stream closed before the response was sent")
            end

            # The peer's reset, the error of the retiring connection, or the
            # stream's own. The outcome can gain that one after the stream closed,
            # when writing its last frame fails.
            def unsent_cause
              return @reset if @reset

              outcome = @engine.outcome
              undecided = !@closed || outcome.result == :complete
              return @connection.resource&.retirement_error if @retired || (undecided && @connection.retired?)

              outcome.error && Owned.error(outcome.error)
            end

            # Releases the engine stream, and returns whether its RST_STREAM,
            # for a refusal, or else its END_STREAM was written.
            def finish(refused)
              @engine.close
              outcome = @engine.wait
              refused ? outcome.reset_written? : end_stream_sent?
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
              CancelRelay.follow(task) { task.cancel }
            end

            # A worker cancelled by retirement stops its output as upstream's
            # does: once, and once more if that started the body's close, so
            # that a close deferring cancellation is forced through once. It
            # waits for the output to settle, then raises the first
            # interruption of that wait. A transient output is left to
            # retirement, which stops it as a root.
            def force_output
              task = @output_task
              return if !task || task.transient? || task.finished? || task.current?

              closing = @closing.resolved?
              CancelRelay.follow(task) { stop_once(task) }
              begin
                @closing.wait
              rescue Exception => e # rubocop:disable Lint/RescueException -- the output still settles first
                interruption ||= e
                retry
              end
              # The cancel of an output that has settled would go on to its children.
              stop_once(task) unless closing || CompletionJoin.settled?(task)
              Internal.join_complete(task)
              raise interruption if interruption
            end

            private

            # Fails the body before the reset, which runs listeners that can
            # read it. Returns the error that its reads raise.
            def stall_input(message)
              error = @input.failed(RequestBodyTimeout.new(message))
              input_stalled
              error
            end

            # Splits the request's head into pseudo-header fields and the
            # headers that the application gets.
            def read_head
              @pseudo = {}
              @headers = ::Protocol::HTTP::Headers.new
              @engine.headers.each do |name, value|
                value = value.b unless value.valid_encoding?
                if name.start_with?(":") then @pseudo[name] = value
                elsif name != "content-length" then @headers.add(name, value)
                end
              end
            end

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

            # Once retirement started, no response starts a frame, as today. A
            # stream that closed before that has an error of its own.
            def check_writable
              raise UnusableConnection, "HTTP/2 connection closed" if @retired || (!@closed && @connection.retired?)
            end

            def write_head(fields, ended)
              check_writable
              check_grpc(fields)
              @engine.write_headers(fields, end_stream: ended)
              reset_if_finished if ended
            rescue HTTP2::Error => e
              raise engine_error(e)
            end

            def start_response(fields, ended)
              write_head(fields, ended)
            rescue StandardError
              raise unless reset?
            end

            def reset? = @closed && %i[peer_reset local_reset].include?(@engine.outcome.result)

            # Once END_STREAM is written and the application has closed the
            # request, the client need not send the rest of it.
            def reset_if_finished
              @engine.reset(CODES::NO_ERROR) if @input_closed && @engine.outcome.end_written?
            end

            # Writes a response of which nothing is still to come, its head with the
            # content, without an output task.
            def respond_whole(fields, body, trailer)
              check_writable
              check_grpc(fields)
              close_on_worker { output(body, trailer, fields) }
            end

            def close_on_worker(&)
              @body_taken = true
              @connection.closing(&)
            end

            def run_output(body, trailer)
              @closing = ::Async::Promise.new
              task = ::Async::Task.new(::Async::Task.current, finished: false) { output(body, trailer) }
              @body_taken = true
              @output_task = task
              task.run
              task.wait
            end

            # A body that fails closes with its failure before the stream is reset.
            # One that ends closes after END_STREAM, and learns whether that was
            # written. `head` is a response head that is still to be written, for a
            # complete body.
            def output(body, trailer, head = nil)
              ended = write_body(body, trailer, head)
            rescue Exception => e # rubocop:disable Lint/RescueException -- a body cut short never ends the response
              # The write of the last content can fail as the one of END_STREAM, too.
              return finish_body(body) { raise e } if @engine.outcome.result == :complete
              return finish_body(body) if head && unstarted?(e)

              begin
                # A reset that came before, the output's own included, has ended the
                # output already, so its stop, which may still be queued, must not
                # cut the close short.
                @stopped ||= @closed
                close_body(body, e)
              ensure
                # Today only a body that fails has that code for gRPC-Web too.
                fail(e, calm: !@grpc.nil?)
              end
              raise
            else
              finish_body(body) { write_end(Owned.fields(trailer)) unless ended }
              nil
            end

            # Whether nothing of the body is still to come, and no error either. Its
            # last chunk can then share a write with what ends the response. Any
            # other chunk is written at once, as the next one may take long.
            def complete?(body) = body.respond_to?(:rpc_complete?) && body.rpc_complete?

            # Returns whether that ended the response, too.
            def write_body(body, trailer, head) # rubocop:disable Naming/PredicateMethod
              chunk = body.read
              while chunk && !complete?(body)
                write(chunk)
                chunk = body.read
              end
              return false unless chunk || head

              while (following = body.read)
                write(chunk, head: head)
                head = nil
                chunk = following
              end
              write_last(chunk || "", Owned.fields(trailer), head)
              true
            end

            def write_last(chunk, trailers, head)
              check_grpc(trailers)
              write(chunk, head: head, trailers: trailers)
              reset_if_finished
            end

            # Whether `error` came from a stream that closed before its response
            # started, which is no failure of the response.
            def unstarted?(error)
              error.is_a?(StandardError) && !@engine.head_sent? && reset?
            end

            # Closes the body after the block, which ends the response. An escape of
            # the block wins over one of the close.
            def finish_body(body)
              yield if block_given?
            rescue Exception => e # rubocop:disable Lint/RescueException -- the body still closes before it propagates
              failure = e
              raise
            ensure
              begin
                # The output has ended, so a later reset does not stop the close.
                @stopped = true
                close_body(body, (unsent_error(failure) unless end_stream_sent?))
              rescue Exception # rubocop:disable Lint/RescueException -- the END_STREAM write's escape propagates instead
                raise unless failure
              end
            end

            def close_body(body, error)
              @closing&.resolve(true)
              body.close(error)
            end

            def write(chunk, **)
              check_writable
              @engine.write(chunk, timeout: @output_timeout, **)
            rescue HTTP2::TimeoutError
              @engine.reset(CODES::CANCEL)
              raise ResponseBodyTimeout, "HTTP/2 response body received no flow-control credit within " \
                                         "response_body_timeout"
            rescue HTTP2::Error => e
              # As in `write_end`, for the write that ends the response.
              return if @engine.outcome.result == :complete && @connection.ended_by_retirement?

              raise engine_error(e)
            end

            # Ends the response with END_STREAM or `trailer`. A stream that closed,
            # or a connection that retired, before that is no failure.
            def write_end(trailer)
              return if @closed || @connection.retiring?

              if trailer.empty?
                @engine.close_write
              else
                check_grpc(trailer)
                @engine.write_trailers(trailer)
              end
              reset_if_finished
            rescue HTTP2::Error => e
              started = @engine.outcome.result == :complete
              return if started ? @connection.ended_by_retirement? : @closed || @connection.retiring?

              raise engine_error(e)
            end

            def peer_reset(code)
              HTTP2::StreamError.new("Stream reset by the peer with code #{code}", code: code, remote: true)
            end

            def check_grpc(fields)
              return unless @grpc

              values = {}
              fields.each { |name, value| (values[name] ||= []) << value }
              GRPCProtocol.check_fields!(values)
            end

            # Request trailers become the request's trailing headers at its end.
            def trailers
              fields = @engine.trailers or return
              @headers.trailer!
              fields.each { |name, value| @headers.add(name, value, trailer: true) }
            end

            # Trailers that protocol-http does not take as trailers, and gRPC ones
            # over its field limit, are reset as they arrive, as today, and the
            # request's end raises instead of exposing any of them.
            def reject_trailers
              fields = @engine.trailers or return
              message, code =
                if fields.any? { |name, _| !(rule = @headers.policy[name]) || !rule.trailer? }
                  ["Forbidden request trailer", CODES::PROTOCOL_ERROR]
                elsif oversized?(fields)
                  ["gRPC field block exceeds byte limit", CODES::ENHANCE_YOUR_CALM]
                end
              return unless code

              @trailer_error = ::Protocol::HTTP2::StreamError.new(message, code)
              @engine.reset(code)
            rescue HTTP2::Error
              # Including ContentLengthError: content short of its
              # content-length wins, since the engine raises that before it
              # returns the fields. They never reach the application, and the
              # body raises the short body's EOFError without a reset.
              nil
            end

            # What a caller gets for an engine error: once retirement ended the
            # stream, the retirement's. Content that ended short did so before.
            def engine_error(error)
              return Owned.error(error) if !@retired || error.is_a?(HTTP2::ContentLengthError)

              @connection.resource.retirement_error || UnusableConnection.new("HTTP/2 connection closed")
            end

            # A complete stream's output finishes its body's close itself. A
            # stream that closes before `accept` returned it has no worker.
            def closed(outcome)
              @closed = true
              # The engine's reader can find the socket ended before the host
              # closes the engine. Retirement, which ended it, is still why, and
              # may not have its error yet.
              @retired = outcome.result == :connection_lost && @connection.retired?
              # A lost one is still there when the connection reports its end.
              @connection.forget(self) unless @accepted || outcome.result == :connection_lost
              return if outcome.result == :complete

              cancel_processing
              # Retirement follows a lost connection, and stops its outputs.
              return if outcome.result == :connection_lost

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
