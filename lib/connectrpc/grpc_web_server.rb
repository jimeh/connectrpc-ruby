# frozen_string_literal: true

module ConnectRPC
  module GRPCWeb
    class ServerState
      attr_reader :headers, :publish, :lifecycle, :cancellation, :representation, :path, :on_error
      attr_accessor :context, :session, :error, :published, :head_attempted, :rejection

      def initialize(path:, headers:, representation:, publish:, lifecycle:, cancellation:, on_error: nil)
        @path = path
        @on_error = on_error
        @headers = headers
        @representation = representation
        @publish = publish
        @lifecycle = lifecycle
        @cancellation = cancellation
        @published = @head_attempted = false
      end
    end
  end

  class Server # rubocop:disable Metrics/ClassLength
    # HTTP-version-neutral publication. Hosts stage finish's terminal until the
    # original application task has completed all outer cleanup successfully.
    def call_grpc_web(path:, http_method:, headers:, input:, output:, publish:, capabilities: [:unary], # rubocop:disable Metrics/AbcSize, Metrics/CyclomaticComplexity, Metrics/MethodLength, Metrics/PerceivedComplexity
                      lifecycle: nil, cancellation: nil, on_error: nil)
      # @type var owned: bool?
      owned = nil
      # @type var error: Exception?
      error = nil
      GRPCWeb.capabilities!(capabilities)
      values = Protocol.headers(headers)
      early = cors_response(path: path, http_method: http_method, headers: values)
      return early if early

      lifecycle, owned = begin_native_processing(path, values, lifecycle, http_method)
      work = lambda do
        rejection = web_preflight(http_method, values, cancellation)
        if rejection
          response = cors_response(path: path, http_method: http_method, headers: values, response: rejection) ||
                     rejection
          lifecycle&.response_started(response.status)
          lifecycle&.processing_finished(code: nil, http_status: rejection.status)
          next response
        end

        request = GRPCWeb.media(Protocol.single(values, "content-type")) #: GRPCWeb::representation
        representation = GRPCWeb.representation(values, request) #: GRPCWeb::representation
        state = GRPCWeb::ServerState.new(path: path, headers: values, representation: representation,
                                         publish: publish, lifecycle: lifecycle, cancellation: cancellation,
                                         on_error: on_error)
        process_grpc_web(state, input, output, request, capabilities)
        nil
      end
      lifecycle ? lifecycle.activate(&work) : work.call
    rescue Exception => e # rubocop:disable Lint/RescueException -- discard staged status and preserve the original failure
      error = e
      lifecycle&.record_failure(e) unless owned.nil?
      begin
        output.abort unless owned.nil?
      rescue StandardError => cleanup_error
        lifecycle&.record_failure(cleanup_error)
      end
      raise
    ensure
      finish_native_processing(lifecycle, owned, error) unless owned.nil?
    end

    private

    def web_preflight(http_method, headers, cancellation)
      fields = { "vary" => ["Accept"] }
      return bare(415, fields, cancellation: cancellation) unless @protocol.include?(:grpc_web)
      return bare(405, fields.merge("allow" => ["POST"]), cancellation: cancellation) unless http_method == "POST"

      representation = GRPCWeb.media(Protocol.single(headers, "content-type"))
      unless representation
        return bare(415, fields.merge("accept-post" => [GRPCWeb::CONTENT_TYPES.values.join(", ")]),
                    cancellation: cancellation)
      end
      return if GRPCWeb.representation(headers, representation)

      bare(406, fields, cancellation: cancellation)
    end

    def call_grpc_web_unary(path, http_method, headers, input, lifecycle, cancellation, on_error) # rubocop:disable Metrics/MethodLength, Metrics/ParameterLists
      # Separately padded writes can expand every raw byte by four. The bounded
      # aggregate includes one data prefix and the separately staged terminal.
      output = GRPCWeb::Aggregate.new(4 * (5 + @response_wire_limit + 5 + @grpc_status_wire_limit))
      head = nil #: StreamHead?
      response = call_grpc_web(path: path, http_method: http_method, headers: headers,
                               input: GRPCWeb::PortableInput.new(input), output: output,
                               lifecycle: lifecycle, cancellation: cancellation, on_error: on_error,
                               publish: ->(published) { head = published })
      return response if response

      output.complete
      published = head #: StreamHead
      TransportResponse.new(status: published.status, headers: published.headers, body: output.body)
    rescue Exception # rubocop:disable Lint/RescueException -- discard staged status, preserve arbitrary cleanup failure
      output&.abort
      raise
    end

    def process_grpc_web(state, input, output, request, capabilities)
      prepared = GRPCWeb::Output.new(output, state.representation)
      capture_stream_error(state) { execute_grpc_web(state, input, prepared, request, capabilities) }
      render_grpc_web_terminal(state, prepared)
    ensure
      close_stream_session(state)
      state.context&.close
    end

    def execute_grpc_web(state, input, output, representation, capabilities) # rubocop:disable Metrics/AbcSize, Metrics/CyclomaticComplexity, Metrics/MethodLength, Metrics/PerceivedComplexity
      GRPCProtocol.check_fields!(state.headers)
      declaration = @methods[state.path]
      allowed = if declaration.is_a?(Method)
                  capabilities.include?(:unary)
                else
                  declaration.is_a?(ServerStreamMethod) && capabilities.include?(:server_stream) &&
                    @handlers[state.path]
                end
      raise Error.new(:unimplemented, "Unsupported Web method"), cause: nil unless allowed

      GRPCProtocol.encoding(state.headers, request: true, enabled: :identity)
      unless Protocol.identity_encoding?(state.headers)
        raise Error.new(:unimplemented, "Web requires identity HTTP encoding"), cause: nil
      end

      context = state.context = web_context(state, declaration)
      incoming = GRPCWeb::Input.new(input, representation: representation, wire_limit: @request_wire_limit,
                                           headers: state.headers, deadline: context.deadline)
      session = state.session = Streaming::Session.new(
        binding: @binding, method: declaration, codec: :proto, state: context, input: incoming, output: output,
        request_limit: @request_limit, response_limit: @response_limit,
        request_wire_limit: @request_wire_limit, response_wire_limit: @response_wire_limit,
        request_encoding: :identity, response_encoding: :identity,
        terminal_wire_limit: @grpc_status_wire_limit, terminal_limit: @grpc_status_limit,
        server: true, context: context, lifecycle: state.lifecycle,
        publish: -> { publish_web_head(state) }, strategy: GRPCWeb::Strategy.new(state.representation)
      )
      message = session.receive
      if message.nil? || incoming.read(1, timeout: context.deadline&.remaining)
        raise Error.new(:unimplemented, "Expected exactly one request"), cause: nil
      end

      state.lifecycle&.request_ended

      context.check!
      if declaration.is_a?(Method)
        session.send_message(invoke_unary(declaration, message, context, :grpc_web))
      else
        streaming = context #: StreamingContext
        stream = declaration #: ServerStreamMethod[untyped, untyped]
        serve_stream(@handlers.fetch(state.path), stream, session, streaming, message, :grpc_web)
      end
      context.check!
    end

    def web_context(state, declaration = nil, headers: state.headers)
      options = { request_metadata: Protocol.metadata(headers), deadline: GRPCProtocol.request_deadline(headers),
                  cancellation: state.cancellation, lifecycle: state.lifecycle }
      return Context.new(**options) unless declaration.is_a?(ServerStreamMethod)

      StreamingContext.new(publish: ->(snapshot) { publish_web_snapshot(state, snapshot) }, **options)
    end

    # A send after core rejected the head raises the call's error or that
    # rejection, even once the fallback head is published.
    def publish_web_head(state) # rubocop:disable Metrics/AbcSize, Metrics/CyclomaticComplexity, Metrics/MethodLength, Metrics/PerceivedComplexity
      raise(state.error || state.rejection) if state.rejection
      return if state.published

      context = state.context #: Context
      if context.is_a?(StreamingContext)
        context.send(:publish_headers, check: false)
      elsif !state.head_attempted
        state.head_attempted = true
        context.response_metadata.freeze
        status = publish_web_snapshot(state, context.response_metadata)
        state.lifecycle&.response_started(status)
      end
      raise(state.error || Error.new(:internal, "gRPC-Web headers were not published")) unless state.published
    end

    # Returns the published head's status; the caller starts the response.
    def publish_web_snapshot(state, metadata)
      head = begin
        web_head(state, metadata.to_h)
      rescue Error => e
        # Core rejected the head before the host saw it, so the terminal can
        # still publish a protocol-only head that carries the error.
        state.rejection = e
        raise
      end
      state.publish.call(head)
      state.published = true
      head.status
    end

    def web_head(state, fields)
      fields = fields.merge("content-type" => [GRPCWeb::CONTENT_TYPES.fetch(state.representation)],
                            "grpc-accept-encoding" => ["identity"])
      GRPCWeb.vary(fields, "Accept")
      response = TransportResponse.new(status: 200, headers: fields, body: "")
      response = cors_response(path: state.path, http_method: "POST", headers: state.headers,
                               response: response) || response
      GRPCProtocol.check_fields!(response.headers.merge(":status" => [response.status.to_s]))
      StreamHead.new(status: response.status, headers: response.headers)
    end

    def render_grpc_web_terminal(state, output) # rubocop:disable Metrics/AbcSize, Metrics/CyclomaticComplexity, Metrics/MethodLength, Metrics/PerceivedComplexity
      context = state.context ||= web_context(state, headers: {})
      check_web_head(state, context)
      if state.session&.unfinished?
        # Nothing of a portable response was sent yet, so it can still be only a status.
        output.portable? ? output.abort : fail_unfinished_message(state)
      end
      failed = state.error
      bytes, effective, trailers = web_terminal(state, context)
      observe_stream_result(state, effective, trailers) if failed
      if publish_web_terminal_head(state) && !state.error
        # The head of a successful call was rejected only now, so the terminal
        # still to be observed after delivery reports the rejection instead.
        adopt_web_rejection(state)
        bytes, effective, trailers = web_terminal(state, context)
      end
      publish_web_fallback(state) if state.rejection
      # A send after a rejected head keeps raising the call's error.
      close_stream_session(state) unless state.rejection
      deliver_terminal(state, observed: failed) { output.finish(terminal: bytes) }
      context.commit! unless state.error
      observe_stream_result(state, effective, trailers) unless failed
    end

    # A head the host publisher failed to publish is not retried. A head core
    # rejected is replaced when the terminal publishes.
    def check_web_head(state, context)
      return unless grpc_head_failed?(state, context)

      fail_unpublished_head(state, "gRPC-Web") unless state.rejection
      adopt_web_rejection(state)
    end

    def web_terminal(state, context) # rubocop:disable Metrics/MethodLength
      codec = @status_codec #: _GRPCStatusCodec
      trailers = stream_trailers(state.error, context)
      bytes, effective = GRPCWeb.terminal(
        state.error, trailers,
        codec: codec,
        wire_limit: @grpc_status_wire_limit, limit: @grpc_status_limit,
        on_error: lambda { |error|
          state.lifecycle&.record_failure(error)
        }
      )
      [bytes, effective, emitted_fields(trailers, state.error, effective)]
    end

    # Returns true when core rejected the application head, including a first
    # attempt that an error-path processing_finished subscriber made.
    def publish_web_terminal_head(state)
      publish_web_head(state) unless state.rejection
      !state.rejection.nil?
    rescue Error => e
      raise unless e.equal?(state.rejection)

      true
    end

    # A call whose handler did not fail with its own error fails with the
    # rejection of its head.
    def adopt_web_rejection(state)
      return if state.error

      rejection = state.rejection #: Error
      state.lifecycle&.record_failure(rejection)
      state.error = terminal_error(rejection, state.context, state.cancellation)
    end

    # The rejected head never reached the host publisher, so this is its only
    # invocation. The fallback carries no application metadata. When it fails
    # too, the call aborts with its own error.
    def publish_web_fallback(state) # rubocop:disable Metrics/MethodLength
      failure = begin
        head = web_head(state, {})
        state.publish.call(head)
        state.published = true
        state.lifecycle&.response_started(head.status)
        nil
      rescue StandardError => e
        e
      end
      return unless failure

      state.lifecycle&.record_failure(failure)
      raise(state.error || failure)
    end
  end
end
