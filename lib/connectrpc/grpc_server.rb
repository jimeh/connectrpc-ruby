# frozen_string_literal: true

module ConnectRPC
  module GRPCProtocol
    class ServerState
      attr_reader :headers, :codec, :publish, :lifecycle, :cancellation
      attr_accessor :context, :session, :encoding, :error, :published, :head_attempted

      def initialize(headers:, codec:, publish:, lifecycle:, cancellation:)
        @headers = headers
        @codec = codec
        @publish = publish
        @lifecycle = lifecycle
        @cancellation = cancellation
        @encoding = :identity
        @published = @head_attempted = false
      end
    end
  end

  class Server # rubocop:disable Metrics/ClassLength
    # Native entry point; portable adapters must never opt into HTTP/2 execution.
    # rubocop:disable-next Metrics/AbcSize
    def call_grpc(path:, http_method:, headers:, input:, output:, publish:, lifecycle: nil, cancellation: nil, # rubocop:disable Metrics/CyclomaticComplexity, Metrics/MethodLength
                  http2: false)
      # @type var owned: bool?
      owned = nil
      # @type var error: Exception?
      error = nil
      unless http2 && @protocol.include?(:grpc)
        return native_rejection(bare(415, {}, cancellation: cancellation), lifecycle)
      end
      unless http_method == "POST"
        return native_rejection(bare(405, { "allow" => ["POST"] }, cancellation: cancellation), lifecycle)
      end

      values = Protocol.headers(headers)
      unless GRPCProtocol.media?(Protocol.single(values, "content-type"))
        rejection = bare(415, { "accept-post" => [GRPCProtocol::CONTENT_TYPE] }, cancellation: cancellation)
        return native_rejection(rejection, lifecycle)
      end

      lifecycle, owned = begin_native_processing(path, values, lifecycle, http_method)
      work = lambda do
        process_grpc(path, values, input: input, output: output, publish: publish,
                                   lifecycle: lifecycle, cancellation: cancellation)
      end
      lifecycle ? lifecycle.activate(&work) : work.call
      nil
    rescue Exception => e # rubocop:disable Lint/RescueException -- observe the actual escape and preserve it
      error = e
      raise
    ensure
      finish_native_processing(lifecycle, owned, error) unless owned.nil?
    end

    private

    def process_grpc(path, headers, input:, output:, publish:, lifecycle:, cancellation:)
      # @type var state: GRPCProtocol::ServerState?
      active = state = GRPCProtocol::ServerState.new(headers: headers, codec: :proto, publish: publish,
                                                     lifecycle: lifecycle, cancellation: cancellation)
      capture_stream_error(active) { execute_grpc_handler(active, path, input, output) }
      render_grpc_terminal(active, output)
    ensure
      close_stream_session(state)
      state&.context&.close
    end

    def execute_grpc_handler(state, path, input, output) # rubocop:disable Metrics/AbcSize, Metrics/MethodLength
      GRPCProtocol.check_fields!(state.headers)
      request_encoding = GRPCProtocol.encoding(state.headers, request: true, enabled: @encoding)
      state.encoding = GRPCProtocol.response_encoding(state.headers, @encoding)
      declaration = @methods[path]
      raise Error.new(:unimplemented, "Unknown method"), cause: nil unless declaration
      unless declaration.is_a?(Method) || @handlers[path]
        raise Error.new(:unimplemented, "Unknown streaming method"), cause: nil
      end

      context = state.context = grpc_context(state, declaration)
      session = state.session = Streaming::Session.new(
        binding: @binding, method: declaration, codec: :proto, state: context, input: input, output: output,
        request_limit: @request_limit, response_limit: @response_limit,
        request_wire_limit: @request_wire_limit, response_wire_limit: @response_wire_limit,
        request_encoding: request_encoding, response_encoding: state.encoding,
        terminal_wire_limit: @grpc_status_wire_limit, terminal_limit: @grpc_status_limit,
        server: true, context: context, lifecycle: state.lifecycle, publish: -> { publish_grpc_head(state) },
        strategy: GRPCProtocol::Strategy.new(codec: @status_codec, wire_limit: @grpc_status_wire_limit,
                                             limit: @grpc_status_limit)
      )
      if declaration.is_a?(Method)
        request = single_stream_request(session)
        context.check!
        session.send_message(invoke_unary(declaration, request, context, :grpc))
      else
        streaming = context #: StreamingContext
        invoke_stream_handler(@handlers.fetch(path), declaration, session, streaming, :grpc)
      end
      context.check!
    end

    def grpc_context(state, declaration = nil, headers: state.headers)
      options = { request_metadata: Protocol.metadata(headers), deadline: GRPCProtocol.request_deadline(headers),
                  cancellation: state.cancellation, lifecycle: state.lifecycle }
      return Context.new(**options) if declaration.nil? || declaration.is_a?(Method)

      StreamingContext.new(publish: ->(snapshot) { publish_grpc_snapshot(state, snapshot) }, **options)
    end

    # Returns the published head's status; the caller starts the response.
    def publish_grpc_snapshot(state, metadata)
      head = grpc_head(metadata, state.encoding)
      state.publish.call(head)
      state.published = true
      head.status
    end

    def publish_grpc_head(state) # rubocop:disable Metrics/AbcSize, Metrics/MethodLength
      return if state.published

      context = state.context #: Context
      if context.is_a?(StreamingContext)
        context.send(:publish_headers, check: false)
      elsif !state.head_attempted
        state.head_attempted = true
        context.response_metadata.freeze
        status = publish_grpc_snapshot(state, context.response_metadata)
        state.lifecycle&.response_started(status)
      end
      raise(state.error || Error.new(:internal, "gRPC headers were not published")) unless state.published
    end

    def grpc_head(metadata, encoding)
      fields = metadata.to_h.merge("content-type" => [GRPCProtocol::CONTENT_TYPE], "grpc-accept-encoding" => [
                                     @encoding == :gzip ? "gzip,identity" : "identity"
                                   ])
      fields["grpc-encoding"] = ["gzip"] if encoding == :gzip
      GRPCProtocol.check_fields!(fields.merge(":status" => ["200"]))
      GRPCHead.new(status: 200, headers: fields, end_stream: false)
    end

    def grpc_terminal_fields(state, context)
      codec = @status_codec #: _GRPCStatusCodec
      trailers = stream_trailers(state.error, context)
      fields, effective = GRPCProtocol.terminal(
        state.error, trailers,
        codec: codec, wire_limit: @grpc_status_wire_limit, limit: @grpc_status_limit,
        on_error: ->(error) { state.lifecycle&.record_failure(error) }
      )
      [fields, effective, emitted_fields(trailers, state.error, effective)]
    end

    def render_grpc_terminal(state, output) # rubocop:disable Metrics/AbcSize
      context = state.context ||= grpc_context(state, headers: {})
      fail_unpublished_head(state, "gRPC") if grpc_head_failed?(state, context)
      fail_unfinished_message(state)
      fields, effective, trailers = grpc_terminal_fields(state, context)
      observe_stream_result(state, effective, trailers) if state.error
      publish_grpc_head(state)
      close_stream_session(state)
      deliver_terminal(state) { output.finish(headers: fields) }
      context.commit! unless state.error
      observe_stream_result(state, effective, trailers) unless state.error
    end
  end
end
