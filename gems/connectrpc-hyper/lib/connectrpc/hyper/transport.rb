# frozen_string_literal: true

module ConnectRPC
  module Hyper
    # Connect and native gRPC calls of every shape from any Ruby thread,
    # without an Async reactor. One shared HTTP/2 connection per origin serves
    # every thread, answers PINGs and GOAWAY while idle and is replaced after a
    # server restart. Construction validates options and starts no thread or
    # socket; a forked child builds its own native driver on first use.
    class Transport # rubocop:disable Metrics/ClassLength
      STREAMING = %i[server_stream client_stream bidi_stream].freeze
      HTTP1_STREAMING = %i[server_stream client_stream].freeze
      GRPC = %i[unary server_stream client_stream bidi_stream].freeze
      NO_GRPC = [].freeze
      CONNECTIONS = %i[pooled per_call].freeze
      # Go net/http bounds a proxy CONNECT exchange by one minute and its
      # response head by MaxResponseHeaderBytes' default, as core NetHTTP does.
      TUNNEL_TIMEOUT = 60
      MAX_TUNNEL_HEAD = 10 * 1024 * 1024
      UNUSABLE_PROXY = { cgi: :proxy_cgi, invalid_address: :proxy_address }.freeze
      private_constant :STREAMING, :HTTP1_STREAMING, :GRPC, :NO_GRPC, :CONNECTIONS, :TUNNEL_TIMEOUT,
                       :MAX_TUNNEL_HEAD, :UNUSABLE_PROXY

      # proxy: :environment snapshots HTTP_PROXY, HTTPS_PROXY and NO_PROXY now
      # (Go net/http rules, through core's ConnectRPC::Proxy). A String or URI
      # proxies every request; nil connects directly. Only http:// proxies.
      # connection_observer: nil or a callable that receives ConnectionEvent
      # values on the transport's observer thread (see the README).
      # rubocop:disable-next Metrics/MethodLength, Metrics/AbcSize
      def initialize(connections: :pooled, idle_timeout: 1800, keepalive: nil, http2: true, connect_timeout: 10,
                     ca_file: nil, certificate_chain: nil, private_key: nil, proxy: :environment,
                     connection_observer: nil)
        raise ArgumentError, "connections must be :pooled or :per_call" unless CONNECTIONS.include?(connections)
        raise ArgumentError, "keepalive must be a Keepalive or nil" unless keepalive.nil? || keepalive.is_a?(Keepalive)
        raise ArgumentError, "http2 must be true or false" unless [true, false].include?(http2)

        @connections = connections
        @idle_timeout = optional_seconds(idle_timeout, "idle_timeout")
        @connect_timeout = seconds(connect_timeout, "connect_timeout")
        @keepalive = keepalive
        @http2 = http2
        @tls = TLS.inputs(ca_file: ca_file, certificate_chain: certificate_chain, private_key: private_key)
        @proxy = proxy_resolver(proxy)
        @observer = observer!(connection_observer)
        @lock = Mutex.new
        @state = :open
        # Building the driver imports the TLS identity into the provider, so
        # an identity aws-lc-rs cannot use fails here. It starts nothing.
        build_driver
      end

      # Never shows proxy URLs, credentials or TLS material.
      def inspect
        "#<#{self.class} connections=#{@connections} http2=#{@http2} tls=#{!@tls.nil?} proxy=#{proxy_mode} " \
          "state=#{state}>"
      end

      def streaming_capabilities = @http2 ? STREAMING : HTTP1_STREAMING
      def grpc_capabilities = @http2 ? GRPC : NO_GRPC

      def call(request)
        check_origin!(request.url)
        CallCancellation.with_request(request) { |outgoing| perform_call(outgoing) }
      end

      def open_stream(request, &)
        raise ArgumentError, "A streaming block is required" unless block_given?

        check_origin!(request.url)
        CallCancellation.with_request(request) { |outgoing| perform_stream(outgoing, grpc: false, &) }
      end

      def open_grpc_stream(request, &)
        raise ArgumentError, "A gRPC block is required" unless block_given?

        check_origin!(request.url)
        CallCancellation.with_request(request) { |outgoing| perform_stream(outgoing, grpc: true, &) }
      end

      # Stops admission (later calls fail `unavailable` with the closed
      # phrase), lets in-flight calls finish within `grace`, then aborts the
      # rest and waits for every owned connection task. True when everything
      # drained; false after forced teardown. Repeated and concurrent calls
      # share the first call's grace and outcome.
      def close(grace: 5)
        unless grace.is_a?(Numeric) && grace.real? && grace.finite? && grace >= 0
          raise ArgumentError, "grace must be finite nonnegative seconds"
        end

        return close_on_helper(grace.to_f) if Fiber.scheduler && !Fiber.current.blocking?

        Thread.handle_interrupt(Object => :never) { close_here(grace.to_f) }
      end

      # Connection events the observer's full queue dropped since this
      # process built its driver; 0 without an observer.
      def connection_events_dropped
        @lock.synchronize { @driver_pid == Process.pid ? @driver.dropped : 0 }
      end

      private

      def observer!(observer)
        return observer if observer.nil? || observer.respond_to?(:call)

        raise ArgumentError, "connection_observer must respond to call"
      end

      # Core NetHTTP's validation: an explicit proxy must be http://.
      def proxy_resolver(option)
        resolver = Proxy.resolver(option)
        fixed = resolver.is_a?(Proxy::Static) ? resolver.endpoint : nil
        raise ArgumentError, "Unsupported proxy scheme", cause: nil if fixed && fixed.scheme != "http"

        resolver
      end

      def proxy_mode
        return "environment" unless @proxy.is_a?(Proxy::Static)

        @proxy.endpoint ? "explicit" : "direct"
      end

      def optional_seconds(value, name)
        return if value.nil?

        seconds(value, name, nil_allowed: true)
      end

      # connectrpc-async's rule (ConnectRPC::Async::Internal.seconds).
      def seconds(value, name, nil_allowed: false)
        return value if value.is_a?(Numeric) && value.real? && value.finite? && value.positive?

        raise ArgumentError, "#{name} must be finite positive seconds#{' or nil' if nil_allowed}"
      end

      # Every closer in this process, concurrent ones included, waits for
      # native close: it starts teardown once, with the grace the first
      # closer reserved, gives every closer its published outcome and holds an
      # interrupt or a fiber scheduler's cancellation until then. The lock
      # covers only the state and the driver handoff.
      #
      # On a fiber scheduler's non-blocking fiber, native close runs on a
      # helper thread joined with Thread#value, which yields to the
      # scheduler: the wait takes neither the reactor thread nor a worker of
      # the scheduler's pool, so sibling tasks keep running and can drain.
      # The closer waits for the lock as a non-blocking fiber with no
      # interrupt mask: Thread.new copies the caller's mask into threads that
      # sibling fibers start, and Mutex#unlock wakes one waiter, which cannot
      # run while a blocking wait sleeps the reactor thread. Under the lock,
      # where nothing yields, interrupts are deferred across the reservation,
      # Thread.new and storing the helper, so none separates them, and the
      # helper starts with interrupts deferred. An exception raised into the
      # closer outside that section (async's Task#stop, Thread#raise) is
      # held, the first one winning, and the closer retries; once the
      # transport is closing, reserving again returns the same driver and
      # grace. The helper records the outcome itself, so a closer that is
      # killed (Fiber#kill, Thread#kill) still leaves it recorded.
      # rubocop:disable-next Metrics/AbcSize, Metrics/CyclomaticComplexity, Metrics/PerceivedComplexity
      def close_on_helper(grace) # rubocop:disable Metrics/MethodLength
        helper = held = recorded = nil
        failures = 0
        begin
          unless helper
            recorded = reserve_close(grace) { |*reserved| helper = start_close_helper(*reserved) || reserved }
          end
          outcome, error =
            case helper
            when Thread then helper.value
            # No thread could start: wait on this thread, outside the lock.
            when Array then await_teardown(*helper)
            else [recorded, nil]
            end
        rescue Exception => e # rubocop:disable Lint/RescueException
          held ||= e
          # Keep joining a running helper. Otherwise retry once: each
          # interrupt is raised once, so a second failure with no helper
          # running counts as deterministic and is raised instead of looping.
          retry if helper.is_a?(Thread) ? helper.alive? : (failures += 1) < 2
        end
        raise held if held
        raise error if error

        # A helper that was killed, or is gone after fork, returns nothing.
        outcome.nil? ? recorded_close : outcome
      end

      # The helper thread, or nil when no thread could start. Runs under the
      # lock with interrupts deferred, so a ThreadError here is Thread.new's.
      def start_close_helper(driver, grace)
        Thread.new do
          Thread.current.report_on_exception = false
          Thread.handle_interrupt(Object => :never) { await_teardown(driver, grace) }
        end
      rescue ThreadError
        nil
      end

      # Thread interrupts are deferred: native close holds the thread until
      # teardown published its outcome.
      def close_here(grace)
        reserved = reserve_close(grace)
        return reserved unless reserved.is_a?(Array)

        outcome, error = await_teardown(*reserved)
        raise error if error

        outcome
      end

      # [driver, reserved grace] to wait on, or what the block returns given
      # them, or the recorded outcome when there is nothing to wait for. The
      # first closer reserves its grace, so a later one that reaches native
      # close first starts teardown with it. Interrupts are deferred from the
      # reservation through the block, which must neither yield nor wait.
      def reserve_close(grace) # rubocop:disable Metrics/MethodLength
        @lock.synchronize do
          Thread.handle_interrupt(Object => :never) do
            inherit_fork_state
            if @state == :closed
              # Restarts a thread killed before it delivered the final state:
              # only this process's, on its own driver's feed, or feed-less
              # when this process never built a driver.
              observe(feed: @driver_pid == Process.pid) if @observation_pid == Process.pid
              next @close_outcome
            end
            # A forked child that never built its own driver has nothing to drain.
            next close_unused_child unless @driver_pid == Process.pid

            if @state == :open
              @close_grace = grace
              @close_pid = Process.pid
              @state = :closing
            end
            observe
            block_given? ? yield(@driver, @close_grace) : [@driver, @close_grace]
          end
        end
      end

      # [outcome, nil] or [nil, the exception native close raised]. Native
      # close raises only after teardown published its outcome, except the
      # `fatal` of a runtime that could not start, before teardown started.
      # That `fatal` passes this rescue (Ruby rescues a native `fatal` only
      # after an ensure) and leaves through the ensure, which records an
      # outcome only if another closer's teardown already published one.
      def await_teardown(driver, grace)
        outcome = nil
        begin
          outcome = driver.close(grace)
          [outcome, nil]
        rescue Exception => e # rubocop:disable Lint/RescueException
          [nil, e]
        ensure
          record_close(outcome.nil? ? driver.close_outcome : outcome)
        end
      end

      # Records a published outcome. A closer that leaves before publication
      # records nothing and leaves the transport closing, so the next closer
      # waits on the same teardown.
      def record_close(outcome)
        @lock.synchronize { finish_close(outcome) } unless outcome.nil?
      end

      # The published outcome, or nil while teardown has not published one.
      def recorded_close
        @lock.synchronize do
          inherit_fork_state
          @close_outcome if @state == :closed
        end
      end

      def finish_close(outcome)
        @state = :closed
        @close_outcome = outcome
      end

      # Closes a forked child's transport that never built its own driver.
      # Its observer still gets the child's own final state: the reset to
      # `idle`, then `closed`, both with zero counts.
      def close_unused_child
        if @observer
          @forked = true
          start_observation(nil)
        end
        finish_close(true)
      end

      # A child that inherits another process's pending close has no driver
      # to drain, and publishes its own final state as an unused child does;
      # a transport closed before fork stays closed.
      def inherit_fork_state
        close_unused_child if @state == :closing && @close_pid != Process.pid
      end

      def state
        @state == :closing && @close_pid != Process.pid ? :closed : @state
      end

      # The driver for this process: a forked child never touches its
      # parent's native state.
      def driver
        @lock.synchronize do
          raise Error.new(:unavailable, Errors::CLOSED), cause: nil unless state == :open

          build_driver unless @driver_pid == Process.pid
          observe
          @driver
        end
      end

      # Starts the observer thread for this process's driver, or restarts a
      # dead one, unless it already published the final state. Called under
      # the lock; the thread references only its Observation. Without
      # `feed`, the thread publishes only `closed` (after a reset it still
      # owes), for a process that never built a driver.
      def observe(feed: true)
        return unless @observer
        return if observing?

        start_observation(feed ? @driver.feed : nil)
      end

      # A live thread, or one that published the final state. While a
      # child's reset is owed, its observation is still the parent's, whose
      # finish says nothing about the child.
      def observing?
        return true if @observation_thread&.alive?

        !@forked && @observation&.finished? == true
      end

      # The first thread of a driver built after fork, or of a child closed
      # without one, resets the child's state; any other replaces a killed
      # thread of this process. The process owns the observation from its
      # first attempt, so a later close retries a start that failed, and a
      # child never restarts its parent's. A failed start (no thread, or no
      # stack for the fiber it starts from) keeps a child's reset owed.
      def start_observation(feed)
        @observation_pid = Process.pid
        @observation, @observation_thread = Observation.start(feed, @observer, @observation, fork: @forked)
        @forked = false
      rescue ThreadError, FiberError
        nil
      end

      # A driver that replaces another process's (a forked child's first)
      # marks the next observation as the child's reset.
      def build_driver
        roots, chain, key = @tls
        @driver = Native::Driver.new(@connections == :pooled, @http2, @idle_timeout&.to_f, @connect_timeout.to_f,
                                     native_keepalive, roots || [], chain, key, tunnel_limits, !@observer.nil?)
        @forked = !@driver_pid.nil?
        @driver_pid = Process.pid
      rescue Native::Failure => e
        raise unless e.kind == :tls_config

        raise ArgumentError, "Invalid TLS client configuration: #{e.message}", cause: nil
      end

      def native_keepalive
        @keepalive && [@keepalive.time.to_f, @keepalive.timeout.to_f, @keepalive.permit_without_calls]
      end

      # [CONNECT exchange seconds, response head bytes].
      def tunnel_limits = [TUNNEL_TIMEOUT.to_f, MAX_TUNNEL_HEAD]

      def check_request!(request)
        request.cancellation ? request.cancellation.check! : request.deadline&.check!
      end

      def check_origin!(url)
        return if url.scheme == "https" || @tls.nil?

        raise ArgumentError, "TLS options require an HTTPS origin"
      end

      # [host, port, Proxy-Authorization or nil] for the request's proxy, or
      # nil for a direct connection. An unusable environment proxy fails the
      # call before any socket opens; it never falls back to a direct one.
      def proxy_route(url)
        endpoint = begin
          @proxy.for(url)
        rescue Proxy::Unusable => e
          raise Errors.proxy(UNUSABLE_PROXY.fetch(e.reason)), cause: nil
        end
        return unless endpoint
        raise Errors.proxy(:proxy_scheme), cause: nil unless endpoint.scheme == "http"

        credentials = "Basic #{["#{endpoint.user}:#{endpoint.password}"].pack('m0')}" if endpoint.user
        [endpoint.host, endpoint.port, credentials]
      end

      def fields(headers)
        headers.flat_map { |name, values| values.map { |value| [name, value.to_s] } }
      end

      # The registration exists before the first native wait, so a token
      # cancels resolution, connect, TLS and waiting behind another dial.
      def with_cancel(request)
        cancel = Native::Cancel.new
        registration = request.cancellation&.on_cancel { cancel.fire }
        begin
          yield cancel
        ensure
          registration&.unregister
        end
      end

      def perform_call(request) # rubocop:disable Metrics/AbcSize, Metrics/MethodLength
        check_request!(request)
        native = driver
        with_cancel(request) do |cancel|
          status, headers, body = Errors.native(request, grpc: false, unary: true) do
            native.unary(request.http_method, request.url.to_s, fields(request.headers),
                         request.http_method == "GET" ? nil : request.body, request.response_limit,
                         request.deadline ? :connect : nil, request.deadline&.remaining, cancel,
                         proxy_route(request.url))
          end
          TransportResponse.new(status: status, headers: headers, body: body)
        end
      end

      def perform_stream(request, grpc:) # rubocop:disable Metrics/AbcSize, Metrics/MethodLength
        check_request!(request)
        native = driver
        with_cancel(request) do |cancel|
          call = nil
          begin
            call = Errors.native(request, grpc: grpc) do
              native.open(request.url.to_s, fields(request.headers), (if request.deadline
                                                                        grpc ? :grpc : :connect
                                                                      end),
                          request.deadline&.remaining, grpc, @http2, cancel, proxy_route(request.url))
            end
            yield Exchange.new(call, request, grpc: grpc)
          ensure
            # ensure, not rescue: Thread#kill runs ensure blocks only. abort
            # never waits and does nothing after a finished exchange.
            Thread.handle_interrupt(Object => :never) { call&.abort }
          end
        end
      end
    end
  end
end
