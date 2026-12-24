# frozen_string_literal: true

require_relative "completion_join"

module ConnectRPC
  module Falcon
    class Server < ::Falcon::Server
      # The default ceiling of dynamic receive windows. grpc-go uses 16 MiB;
      # hosts stop at 1 MiB so unread request data stays bounded in memory.
      MAX_RECEIVE_WINDOW = 1_048_576
      private_constant :MAX_RECEIVE_WINDOW

      def initialize(server:, endpoint:, rack_app: nil, cache: false, tls: nil, tls_provider: nil,
                     utilization_registry: nil, max_connections: 1024, max_requests: 128,
                     handshake_timeout: 10, idle_timeout: 60, refresh_interval: 60,
                     refresh_jitter: 0.1, refresh_timeout: 10, on_tls_error: nil,
                     keepalive: ::ConnectRPC::Async::ServerKeepalive.new, max_concurrent_streams: 100,
                     request_body_timeout: 60, request_body_deadline: nil,
                     response_body_timeout: 60, frame_write_timeout: 60,
                     stream_receive_window: 65_536,
                     connection_receive_window: 16_777_216, dynamic_receive_windows: true,
                     max_receive_window: MAX_RECEIVE_WINDOW,
                     http1_max_request_head_bytes: HTTP1Resource::DEFAULT_MAX_REQUEST_HEAD_BYTES,
                     max_header_list_size: 65_536)
        raise ArgumentError, "cache must be true or false" unless [true, false].include?(cache)
        unless http1_max_request_head_bytes.is_a?(Integer) && http1_max_request_head_bytes.positive?
          raise ArgumentError, "http1_max_request_head_bytes must be a positive Integer"
        end

        configured = if endpoint.is_a?(::IO::Endpoint::BoundEndpoint)
                       endpoint.endpoint
                     else
                       endpoint
                     end
        unless configured.is_a?(Endpoint) && (configured.scheme == "https") == (!tls.nil? || !tls_provider.nil?)
          raise ArgumentError, "Listener scheme and TLS configuration must agree"
        end

        @request_identities = RequestIdentities.new { @session.peer_certificate }
        unless rack_app.nil?
          @rack_guard = RackGuard.new(rack_app, identities: @request_identities)
          fallback = ::Falcon::Server.rack_middleware(@rack_guard, cache: cache)
        end
        application = @native_application = ::ConnectRPC::Async::Application.new(server: server, fallback: fallback)
        listener_application = ListenerApplication.new(application, configured.scheme)
        @listener_application = listener_application
        utilization_registry ||= ::Async::Utilization::Registry.new
        @connection_total = utilization_registry.metric(:connections_total)
        @connection_active = utilization_registry.metric(:connections_active)
        @request_total = utilization_registry.metric(:requests_total)
        @request_active = utilization_registry.metric(:requests_active)
        @session = ::ConnectRPC::Async::ServerSession.new(
          application: self, lifecycle_factory: application.method(:start_call),
          tls: tls, tls_provider: tls_provider,
          max_connections: max_connections, max_requests: max_requests,
          handshake_timeout: handshake_timeout, idle_timeout: idle_timeout,
          refresh_interval: refresh_interval, refresh_jitter: refresh_jitter,
          refresh_timeout: refresh_timeout, on_tls_error: on_tls_error,
          alpn_protocols: %w[h2 http/1.1],
          http1: lambda { |stream, **options|
            HTTP1Resource.new(stream, request_body_timeout: request_body_timeout,
                                      max_request_head_bytes: http1_max_request_head_bytes,
                                      unary_route: method(:http1_unary_route?),
                                      input_stream_route: method(:input_stream_route?),
                                      response_body_timeout: response_body_timeout,
                                      frame_write_timeout: frame_write_timeout,
                                      output_stream_route: method(:output_stream_route?), **options)
          },
          stop_accepting: method(:stop_accepting), on_request_rejected: -> { @request_total.increment },
          keepalive: keepalive, max_concurrent_streams: max_concurrent_streams,
          request_body_timeout: request_body_timeout, request_body_deadline: request_body_deadline,
          response_body_timeout: response_body_timeout, frame_write_timeout: frame_write_timeout,
          stream_receive_window: stream_receive_window,
          connection_receive_window: connection_receive_window,
          dynamic_receive_windows: dynamic_receive_windows, max_receive_window: max_receive_window,
          max_header_list_size: max_header_list_size
        )
        # Preserve parent-bound descriptors while installing a worker-local
        # accept wrapper through IO::Endpoint's supported wrapper option.
        @accept_wrapper = AcceptWrapper.new(@session, on_reject: -> { @connection_total.increment })
        endpoint = @owned_bound = endpoint.bound unless endpoint.is_a?(::IO::Endpoint::BoundEndpoint)
        wrapped = endpoint.with(wrapper: @accept_wrapper)
        super(listener_application, wrapped, protocol: configured.protocol, scheme: configured.scheme,
                                             utilization_registry: utilization_registry)
      rescue StandardError
        @session&.abort
        raise
      end

      def run
        @session.start
        @run_task = super
      end

      def accept(peer, _address, **)
        @connection_total.increment
        @session.schedule { @connection_active.track { peer.wait_closed } }
        peer.serve
      end

      def close(grace: 5)
        @session.close(grace: grace)
      end

      def abort = @session.abort

      def publication?(request) = @listener_application.send(:publication?, request)
      def http1_streaming_route?(request) = @listener_application.send(:http1_streaming_route?, request)
      def http1_unary_route?(request) = @native_application.send(:http1_unary_route?, request)
      def input_stream_route?(request) = @native_application.send(:input_stream_route?, request)
      def output_stream_route?(request) = @native_application.send(:output_stream_route?, request)
      private :publication?, :http1_streaming_route?, :http1_unary_route?, :input_stream_route?, :output_stream_route?
      def admission_response(request) = @listener_application.admission_response(request)

      def call_with_publication(request, publication:, lifecycle: nil, resource: nil)
        publication.on_publish do |response|
          response.body = RequestFinished.new(response.body, @request_active) if response&.body
        end
        call_native(request, lifecycle: lifecycle, publication: publication, resource: resource)
      end

      def call(request, lifecycle: nil)
        call_native(request, lifecycle: lifecycle)
      end

      def call_native(request, lifecycle: nil, publication: nil, resource: nil)
        @request_total.increment
        @request_active.increment
        response = @listener_application.call(request, lifecycle: lifecycle, publication: publication,
                                                       resource: resource)
        if response&.body && !publication
          # Empty bodies can still own completion callbacks. Preserve their
          # wire length while retaining the metric until close finishes.
          response.body = RequestFinished.new(response.body, @request_active)
          wrapped = true
        end
        response
      rescue Exception => e # rubocop:disable Lint/RescueException -- an escape abandons a produced fallback body
        error = e
        raise
      ensure
        begin
          @rack_guard&.settle(error)
        ensure
          retained = publication && (publication.published? || response&.body)
          @request_active.decrement unless wrapped || retained
        end
      end

      private :call_native

      def reload_tls(**) = @session.reload_tls(**)
      def refresh_tls = @session.refresh_tls
      def drain_tls(**) = @session.drain_tls(**)
      def tls_generation = @session.tls_generation
      def tls_status = @session.tls_status
      def peer_certificate = @request_identities.peer_certificate || @session.peer_certificate

      private

      # Cancels and joins this worker's accept tasks, then closes each owned
      # listening socket once, so no accept task is still waiting on a socket
      # as it closes. A failed step is reported and never skips a later one.
      # An accept task whose cancel failed is not joined, and its socket stays
      # open. Passes run one at a time, and each caller, a task the session
      # owns, keeps waiting for a running pass through an interruption and
      # raises only its first one at the end. Accepted peers have an
      # independent lifetime; parent-bound listeners stay open.
      def stop_accepting
        escapes = []
        while (running = @listener_stop)
          escapes << Teardown.capture { running.wait } until running.resolved?
        end
        pass = @listener_stop = ::Async::Promise.new
        begin
          escapes.concat(stop_listeners)
        ensure
          @listener_stop = nil
          pass.resolve(nil)
        end
        Teardown.finish(escapes)
      end

      def stop_listeners
        escapes = []
        kept = []
        joined = []
        (@accept_wrapper ? @accept_wrapper.take_listeners : []).each do |listener, socket|
          delivered, escape = Teardown.cancel { listener.stop unless listener.current? || listener.finished? }
          escapes << escape
          delivered ? joined << listener : kept << socket
        end
        joined.each do |listener|
          escapes << Teardown.capture { CompletionJoin.call(listener) unless listener.current? }
        end
        # As BoundEndpoint#close does, each socket close runs once.
        sockets = @owned_bound&.sockets&.dup || []
        @owned_bound&.sockets&.clear
        sockets.each do |socket|
          escapes << Teardown.capture { socket.close } unless kept.any? { |open| open.equal?(socket) }
        end
        escapes
      end
    end
  end
end
