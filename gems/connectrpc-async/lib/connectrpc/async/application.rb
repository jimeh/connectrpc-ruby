# frozen_string_literal: true

module ConnectRPC
  module Async
    # Native unary translation. Generic HTTP middleware belongs on fallback.
    class Application
      def initialize(server:, fallback: nil)
        raise ArgumentError, "server must be a ConnectRPC::Server" unless server.is_a?(ConnectRPC::Server)
        raise ArgumentError, "fallback must be callable" unless fallback.nil? || fallback.respond_to?(:call)

        @server = server
        @fallback = fallback
      end

      def start_call(request)
        path = request.path&.split("?", 2)&.first
        return if path && @server.cors_response(path: path, http_method: request.method,
                                                headers: Internal.headers(request))

        return unless path && @server.handles?(path)

        @server.start_call(path: path, headers: call_headers(request), http_method: request.method)
      end

      # async-http moves H1 Host and H2 :authority into request.authority. Core
      # reads the server address from host, a reserved name handlers never see.
      # Copy, so the cached leading H1 carrier stays unchanged. Any supplied
      # authority wins, including an empty one, which core records as no
      # address. Structural requests without an authority keep their headers.
      def call_headers(request)
        headers = Internal.headers(request)
        authority = request.authority if request.respond_to?(:authority)
        return headers unless authority.is_a?(String)

        headers.merge("host" => [authority.dup.freeze])
      end

      def publication?(request)
        path = request.path&.split("?", 2)&.first
        return false unless path

        return false unless @server.handles?(path)

        headers = Internal.headers(request)
        protocol = @server.request_protocol(headers: headers, http_method: request.method)
        protocol == :grpc_web ||
          (protocol != :grpc && @server.rpc_for(path).is_a?(BidiStreamMethod)) ||
          (request.method == "POST" && protocol == :connect &&
            !Streaming.codec(Protocol.single(headers, "content-type")).nil?) ||
          http1_streaming_route?(request)
      end

      def http1_streaming_route?(request)
        return false if request.respond_to?(:stream)

        path = request.path&.split("?", 2)&.first
        return false unless path && @server.handles?(path)

        declaration = @server.rpc_for(path)
        headers = Internal.headers(request)
        protocol = @server.request_protocol(headers: headers, http_method: request.method)
        return false if protocol == :grpc_web

        (declaration && !declaration.is_a?(Method)) ||
          (request.method == "POST" && protocol == :connect &&
            !Streaming.codec(Protocol.single(headers, "content-type")).nil?)
      end

      # Other native Connect POSTs and GETs, such as unary calls, whose whole
      # response is ready once processing finishes.
      def http1_unary_route?(request)
        return false if request.respond_to?(:stream) || !%w[GET POST].include?(request.method)

        path = request.path&.split("?", 2)&.first
        return false unless path && @server.handles?(path)

        @server.request_protocol(headers: Internal.headers(request), http_method: request.method) == :connect &&
          !http1_streaming_route?(request)
      end

      # Client-streaming and bidi routes, whose request bodies may idle.
      def input_stream_route?(request)
        path = request.path&.split("?", 2)&.first
        return false unless path && @server.handles?(path)

        declaration = @server.rpc_for(path)
        declaration.is_a?(ClientStreamMethod) || declaration.is_a?(BidiStreamMethod)
      end

      # Server-streaming and bidi routes, whose responses may wait for credit.
      def output_stream_route?(request)
        path = request.path&.split("?", 2)&.first
        return false unless path && @server.handles?(path)

        declaration = @server.rpc_for(path)
        declaration.is_a?(ServerStreamMethod) || declaration.is_a?(BidiStreamMethod)
      end

      # The HTTP/1.1 resource that owns this request's cancellation, which a
      # native HTTP/1.1 host such as Falcon's provides. Asking it for the
      # token starts its disconnect detection for the RPC.
      def http1_cancellation(request)
        return if request.respond_to?(:stream) || !request.respond_to?(:connection)

        connection = request.connection
        resource = connection.resource if connection.respond_to?(:resource)
        resource if resource.respond_to?(:processing_cancellation)
      end

      private :call_headers, :publication?, :http1_streaming_route?, :http1_unary_route?, :input_stream_route?,
              :output_stream_route?, :http1_cancellation

      def admission_response(request)
        path = request.path&.split("?", 2)&.first
        response = TransportResponse.new(status: 503, headers: {}, body: "")
        if path
          response = @server.cors_response(path: path, http_method: request.method,
                                           headers: Internal.headers(request), response: response) || response
        end
        ::Protocol::HTTP::Response[response.status, Internal.fields(response.headers), nil]
      end

      def call_with_publication(request, publication:, lifecycle: nil, resource: nil)
        path, = request.path.split("?", 2)
        headers = call_headers(request)
        # Core's protocol selection chooses the output before dispatch.
        protocol = @server.request_protocol(headers: headers, http_method: request.method)
        h1_connect = !request.respond_to?(:stream) && http1_streaming_route?(request)
        return call(request, lifecycle: lifecycle) if !h1_connect && request.method == "GET" && protocol == :connect

        web = protocol == :grpc_web
        grpc = protocol == :grpc
        stream = request.stream if request.respond_to?(:stream)
        resource ||= stream&.connection&.resource
        h1 = resource if !stream && resource.respond_to?(:processing_cancellation)
        if web && !stream && resource.respond_to?(:web_input)
          h1_input = resource.web_input(request.body, headers: headers)
        end
        early = @server.cors_response(path: path, http_method: request.method, headers: headers)
        h1_input&.close if early
        return ::Protocol::HTTP::Response[early.status, Internal.fields(early.headers), nil] if early
        return ::Protocol::HTTP::Response[505, {}, nil] if h1_connect && @server.rpc_for(path).is_a?(BidiStreamMethod)
        return call(request, lifecycle: lifecycle) if grpc && !stream
        if h1_connect && request.method == "POST" && request.version != "HTTP/1.1" &&
           Streaming.codec(Protocol.single(headers, "content-type"))
          return ::Protocol::HTTP::Response[505, {}, nil]
        end

        unless @server.handles?(path) && (web || grpc || Streaming.codec(Protocol.single(headers, "content-type")))
          return call(request, lifecycle: lifecycle)
        end

        # Only the owned engine's response frames changed (docs/plans/http2-engine.md).
        join = stream&.connection&.engine == :owned
        body = web ? Internal::GRPCWebBody.new(publication, join: join) : Internal::OutputBody.new(join: join)
        trailers = ::Protocol::HTTP::Headers.new if grpc
        output = if web
                   Internal::GRPCWebServerOutput.new(body)
                 elsif grpc
                   Internal::GRPCServerOutput.new(body, trailers)
                 else
                   Internal::ServerOutput.new(body)
                 end
        begin
          input_type = grpc ? Internal::GRPCInput : Internal::Input
          input = input_type.new(request.body, resource: resource)
          resource.input_retirement.input = input if h1_connect && resource&.input_retirement
          entrypoint = if web
                         :call_grpc_web
                       else
                         (grpc ? :call_grpc : :call_stream)
                       end
          options = if web
                      { capabilities: %i[unary server_stream] }
                    elsif stream
                      { http2: true }
                    else
                      { capabilities: %i[server_stream client_stream] }
                    end
          response = @server.public_send(
            entrypoint, path: path, http_method: request.method, headers: headers,
                        input: input,
                        output: output, **options,
                        lifecycle: lifecycle, cancellation: (stream || h1)&.processing_cancellation,
                        publish: lambda { |head|
                          fields = ::Protocol::HTTP::Headers[Internal.fields(head.headers)]
                          fields.trailer!
                          output.headers = fields if grpc
                          publication.publish(::Protocol::HTTP::Response[head.status, fields, body])
                        }
          )
          if response
            return ::Protocol::HTTP::Response[response.status, Internal.fields(response.headers),
                                              response.body.empty? ? nil : [response.body]]
          end
        rescue Exception => e # rubocop:disable Lint/RescueException -- failed processing must not drain input
          failure = e
          raise
        ensure
          stream&.detach_cancellation
          h1&.detach_cancellation
          # HTTP/1 Finishable retains a reading request until explicit close,
          # even after EOF. The original processor owns this cleanup too.
          if web && !stream
            h1_input ? h1_input.close(failure) : request.body&.close
          end
        end
        body.close_write
        nil
      ensure
        resource.input_retirement&.processor_finished if resource.respond_to?(:input_retirement)
      end

      def call(request, lifecycle: nil)
        stream = request.stream if request.respond_to?(:stream)
        stream = nil unless stream.is_a?(Internal::H2::ServerStream)
        path, query = request.path.split("?", 2)
        unless @server.handles?(path)
          return @fallback ? @fallback.call(request) : ::Protocol::HTTP::Response[404, {}, nil]
        end

        h1 = http1_cancellation(request)
        response = @server.call(path: path, http_method: request.method, headers: call_headers(request),
                                input: Internal::Input.new(request.body), query: query || "", lifecycle: lifecycle,
                                cancellation: (stream || h1)&.processing_cancellation)
        body = response.body.empty? ? nil : Internal::UnaryBody.new([response.body])
        ::Protocol::HTTP::Response[response.status, Internal.fields(response.headers), body]
      ensure
        stream&.detach_cancellation
        h1&.detach_cancellation
        Internal.close_consumed_http1(request)
      end
    end
  end
end
