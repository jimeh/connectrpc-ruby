# frozen_string_literal: true

require "connectrpc"
require_relative "async/version"
require "async"
require "async/queue"
require "async/promise"
require "async/condition"
require "async/http/protocol/http2"
require "async/http/protocol/http"
require "protocol/http/request"
require "protocol/http/response"
require "protocol/http/body/wrapper"
require "protocol/http/body/buffered"
require "protocol/http/body/streamable"
require "io/endpoint/host_endpoint"
require "io/endpoint/bound_endpoint"
require "openssl"
require "resolv"

module ConnectRPC
  # Explicit, optional integration. The application owns the Async reactor.
  module Async
    # Raised when a lifecycle operation runs outside its owning reactor,
    # thread or allowed state.
    class LifecycleError < StandardError; end
  end
end

require_relative "async/internal"
require_relative "async/read_ahead"
require_relative "async/proxy_tunnel"
require_relative "async/connection_policy"
require_relative "async/server_keepalive"
require_relative "async/tls"
require_relative "async/tls_configuration"
require_relative "async/ingress"
require_relative "async/bdp_estimator"
require_relative "async/header_list"
require_relative "async/grpc_fields"
require_relative "async/h2"
require_relative "async/connection"
require_relative "async/keepalive_monitor"
require_relative "async/server_upkeep"
require_relative "async/connection_manager"
require_relative "async/stream_exchange"
require_relative "async/application"
require_relative "async/server_session"
require_relative "async/host"
require_relative "async/transport"
require_relative "async/threaded_transport"
require_relative "async/threaded_stream"
require_relative "async/per_call_transport"
require_relative "async/http1_transport"
require_relative "async/list_unlink"
require_relative "async/upstream_contract"

# The contract checks async's own List#remove! before ListUnlink wraps it,
# then checks how removal and iteration behave with the wrap in place, and
# last how a cancel reaches a task's children.
ConnectRPC::Async.const_get(:Internal)::UpstreamContract.verify!
ConnectRPC::Async.const_get(:Internal)::UpstreamContract.install_list_unlink!
ConnectRPC::Async.const_get(:Internal)::UpstreamContract.verify_cascade!
