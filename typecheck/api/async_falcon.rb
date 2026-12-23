# frozen_string_literal: true

server = ConnectRPC::Server.new(services: [], binding: APIBinding.new)
provider = APIProvider.new
server_keepalive = ConnectRPC::Async::ServerKeepalive.new(time: 300, timeout: 20, min_time: 10,
                                                          permit_without_calls: false, max_connection_age: 1800,
                                                          max_connection_age_grace: 30)
(server_keepalive.timeout + (server_keepalive.max_connection_age || 0)).positive?
server_keepalive.time&.positive?
server_keepalive.min_time&.positive?
server_keepalive.max_connection_age_grace&.positive?
server_keepalive.permit_without_calls.to_s
(server_keepalive == ConnectRPC::Async::ServerKeepalive.new).to_s
host = ConnectRPC::Async::Host.new(server: server, tls_provider: provider, on_tls_error: APIReporter.new,
                                   idle_timeout: nil, refresh_jitter: 0.1, keepalive: server_keepalive,
                                   max_concurrent_streams: 64, request_body_timeout: 30,
                                   request_body_deadline: 45.5, response_body_timeout: 45, frame_write_timeout: 90,
                                   stream_receive_window: 1_048_576,
                                   connection_receive_window: 33_554_432, dynamic_receive_windows: true,
                                   max_receive_window: 4_194_304, max_header_list_size: 131_072)
host.start.port&.succ
host.addresses.each(&:ip_port)
host.refresh_tls&.succ
host.reload_tls(certificate_chain: ["leaf"], private_key: "key", client_ca: nil)
host.tls_status[:source_check_age]&.round
host.tls_status[:publication_age]&.round
host.tls_status[:identity_expires_at]&.to_i
host.peer_certificate&.to_der
host.drain_tls(grace: 0)
host_close = host.close(grace: 5)
if host_close.nil?
  # @type var host_pending: nil
  host_pending = host_close
  host_pending.nil?
else
  # @type var host_completed: bool
  host_completed = host_close
  !host_completed
end
# @type var stopped: nil
stopped = host.wait
stopped.nil?
configuration = ConnectRPC::Async::TLSConfiguration.new(tls_provider: lambda {
  { version: "v1", certificate_chain: ["leaf"], private_key: "key", client_ca: ["ca"] }
}, on_error: ->(event) { event[:category] == :expired })
configuration.start.generation&.succ
configuration.refresh&.succ
configuration.reload(certificate_chain: ["leaf"], private_key: "key", client_ca: nil)
configuration.status[:state].to_s
configuration.close
application = ConnectRPC::Async::Application.new(server: server)
request = APIRequest.new
native_response = application.call(request)
native_response&.body&.read
fallback_host = ConnectRPC::Async::Host.new(server: server, fallback: ->(incoming) { application.call(incoming) })
fallback_host.start.port&.succ
ConnectRPC::Async::Host.new(server: server, fallback: application)
session = ConnectRPC::Async::ServerSession.new(
  application: application, lifecycle_factory: ->(incoming) { application.start_call(incoming) },
  stop_accepting: -> {}, keepalive: nil, max_concurrent_streams: 100, request_body_timeout: nil,
  request_body_deadline: nil, response_body_timeout: nil, frame_write_timeout: nil, stream_receive_window: 65_536,
  connection_receive_window: 16_777_216, dynamic_receive_windows: false, max_receive_window: 16_777_216,
  max_header_list_size: 65_536
)
session.start.schedule { application.call(request) }.wait
session.tls_status[:generation]&.succ
session.refresh_tls
session.drain_tls
session_close = session.close
if session_close.nil?
  # @type var session_pending: nil
  session_pending = session_close
  session_pending.nil?
else
  # @type var session_completed: bool
  session_completed = session_close
  !session_completed
end
session.abort
transport = ConnectRPC::Async::Transport.new(
  origin: "https://example.invalid", ca_file: "application-ca.pem", certificate_chain: ["client"],
  private_key: "key", connection_limit: 2, max_requests: 10, stream_receive_window: 4_194_304,
  connection_receive_window: 67_108_864, dynamic_receive_windows: false, max_receive_window: 33_554_432
)
ConnectRPC::Client.new(base_url: "https://example.invalid", binding: APIBinding.new, transport: transport)
transport.close(grace: 0)
endpoint = ConnectRPC::Falcon::Endpoint.parse("https://127.0.0.1:9292")
endpoint.scheme.size
endpoint.bound(close_on_exec: false).close
# @type var rack_app: ConnectRPC::Rack::_App
rack_app = APIApp.new
falcon = ConnectRPC::Falcon::Server.new(
  server: server, endpoint: endpoint, tls_provider: provider, rack_app: rack_app, cache: true,
  on_tls_error: ->(event) { event[:status][:category]&.to_s },
  keepalive: ConnectRPC::Async::ServerKeepalive.new(time: nil, max_connection_age: 3600),
  max_concurrent_streams: 32, request_body_timeout: 15.5, request_body_deadline: 30,
  response_body_timeout: 30.5,
  frame_write_timeout: 45.5, http1_max_request_head_bytes: 65_536, max_header_list_size: 32_768,
  stream_receive_window: 1_048_576,
  connection_receive_window: 16_777_216, dynamic_receive_windows: true, max_receive_window: 1_048_576
)
falcon.run.wait
falcon.call(request)&.status&.succ
falcon.tls_status[:publication_age]&.round
falcon.tls_generation&.succ
falcon.reload_tls(certificate_chain: ["leaf"], private_key: "key", client_ca: nil)
falcon.refresh_tls
falcon.drain_tls(grace: 0)
falcon.peer_certificate&.to_der
falcon_close = falcon.close(grace: 5)
if falcon_close.nil?
  # @type var falcon_pending: nil
  falcon_pending = falcon_close
  falcon_pending.nil?
else
  # @type var falcon_completed: bool
  falcon_completed = falcon_close
  !falcon_completed
end
falcon.abort.tls_status
APIEnvironment.new.make_server(endpoint)

APIRequest.new.headers.header.next[0].upcase
ConnectRPC::Falcon::Server.new(server: server, endpoint: endpoint,
                               rack_app: ->(_env) { [200, {}, APICallableBody.new] })
