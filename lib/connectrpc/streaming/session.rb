# frozen_string_literal: true

module ConnectRPC
  module Streaming
    # Read and write guards release only their own accepted operation.
    class Direction
      attr_reader :busy

      def initialize
        @busy = false
      end

      def run
        entered = false
        begin
          raise StreamStateError, "Overlapping stream operation" if @busy

          @busy = entered = true
          yield
        ensure
          @busy = false if entered
        end
      end
    end

    class Session # rubocop:disable Metrics/ClassLength
      attr_reader :trailers, :received, :sent

      def initialize(binding:, method:, codec:, state:, input:, output:, request_limit:, response_limit:,
                     request_wire_limit:, response_wire_limit:, request_encoding:, response_encoding:,
                     terminal_wire_limit:, terminal_limit:, server: false, context: nil, lifecycle: nil,
                     accept_encoding: [:identity], strategy: ConnectStrategy.new, publish: nil, deadline: nil)
        @strategy = strategy
        @publish = publish
        @deadline = deadline
        initialize_owner(binding, method, codec, state)
        initialize_channels(input, output, server, context, lifecycle)
        @accept_encoding = accept_encoding
        initialize_messages(request_limit, response_limit)
        initialize_framing(request_wire_limit, response_wire_limit, request_encoding, response_encoding,
                           terminal_wire_limit: terminal_wire_limit, terminal_limit: terminal_limit)
      end

      def abandoned? = @abandoned
      def closed? = @closed
      def consumed? = @eof
      def send_failure?(error) = error.equal?(@send_failure)

      def owned_error?(error)
        error.equal?(@reading_error) || error.equal?(@writing_error) || error.equal?(@abandon_error)
      end

      def close
        @closed = true
        nil
      end

      # Whether the output may hold a part of a message, which nothing may follow.
      def unfinished? = @unfinished

      # The handler and its interceptors are done: from now on a send through a
      # kept endpoint writes nothing.
      def seal
        @sealed = true
        nil
      end

      # A handler can rescue the failure of a send, or leave one behind in another
      # task. Either way a message is not sent, and the call fails.
      def seal_sent!
        seal
        raise unfinished_error if @unfinished || @writing.busy
      end

      private

      def initialize_owner(binding, method, codec, state)
        @binding = binding
        @method = method
        @codec = codec
        @state = state
        @thread = Thread.current
        @scheduler = Fiber.scheduler
        @closed = @send_closed = @eof = @abandoned = @sealed = @unfinished = false
      end

      def initialize_channels(input, output, server, context, lifecycle)
        @input = input
        @output = output
        @server = server
        @context = context
        @lifecycle = lifecycle
        @reading = Direction.new
        @writing = Direction.new
      end

      def initialize_messages(request_limit, response_limit)
        @received = @sent = 0
        @read_limit = @server ? request_limit : response_limit
        @write_limit = @server ? response_limit : request_limit
        @read_type = @server ? @method.request_type : @method.response_type
        @write_type = @server ? @method.response_type : @method.request_type
      end

      def initialize_framing(request_wire, response_wire, request_encoding, response_encoding,
                             terminal_wire_limit:, terminal_limit:)
        initialize_reader(request_wire, response_wire, request_encoding, response_encoding,
                          terminal_wire_limit: terminal_wire_limit, terminal_limit: terminal_limit)
        initialize_writer(request_wire, response_wire, request_encoding, response_encoding,
                          terminal_wire_limit: terminal_wire_limit, terminal_limit: terminal_limit)
      end

      def initialize_reader(request_wire, response_wire, request_encoding, response_encoding,
                            terminal_wire_limit:, terminal_limit:)
        @reader = @strategy.framing.new(input: self, request: @server, limit: @read_limit, state: @state,
                                        wire_limit: @server ? request_wire : response_wire,
                                        encoding: @server ? request_encoding : response_encoding,
                                        terminal_wire_limit:, terminal_limit:,
                                        on_error: ->(error) { @lifecycle&.record_failure(error) })
      end

      def initialize_writer(request_wire, response_wire, request_encoding, response_encoding,
                            terminal_wire_limit:, terminal_limit:)
        @writer = @strategy.framing.new(input: nil, output: self, request: !@server, limit: @write_limit, state: @state,
                                        wire_limit: @server ? response_wire : request_wire,
                                        encoding: @server ? response_encoding : request_encoding,
                                        terminal_wire_limit: terminal_wire_limit,
                                        terminal_limit: terminal_limit,
                                        on_error: ->(error) { @lifecycle&.record_failure(error) })
      end

      def check_open!
        raise StreamStateError, "Stream scope is closed" if @closed || @abandoned
        return if Thread.current.equal?(@thread) && Fiber.scheduler.equal?(@scheduler)

        raise StreamStateError, "Use the stream's owning reactor and thread"
      end

      def check_sending!
        check_open!
        raise StreamStateError, "Stream scope is closed" if @sealed
      end

      # A late send neither encodes its message nor publishes the head. Once the head
      # failed, publishing does not try it again, and raises why.
      def check_late_send!
        return unless @sealed

        context = @context #: StreamingContext
        publish_head if context.send(:head_failed?)
        check_sending!
      end

      def unfinished_error
        @unfinished_failure || StreamStateError.new("A response message was not sent to its end")
      end

      def operation(direction)
        guard = direction == :reading ? @reading : @writing
        guard.run do
          check_open!
          raise unfinished_error if @unfinished && direction == :writing

          @state.check!
          yield
        end
      rescue StandardError => e
        record_operation_failure(e, direction)
        raise
      end

      def record_operation_failure(error, direction)
        # Independent directions retain one failure each across application unwind.
        case direction
        when :reading then @reading_error = error
        when :writing then @writing_error = error
        when :abandon then @abandon_error = error
        end
        @lifecycle&.record_failure(error)
      end
    end
  end
end
