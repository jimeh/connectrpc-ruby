# frozen_string_literal: true

binding = APIBinding.new
method = ConnectRPC::Method.new(service: "demo.Service", name: "Call", request_type: String, response_type: String,
                                idempotency: :no_side_effects)
service = ConnectRPC::Service.new(name: method.service, rpcs: [method])
method.idempotency.to_s
ConnectRPC::Client.new(base_url: "https://example.invalid", binding: binding, use_get: true, get_url_limit: 8192)
service.rpcs.each { |rpc| rpc.path.size }
metadata = ConnectRPC::Metadata.new("x-example" => ["value"])
metadata.add("x-example", "next").add_binary("x-token-bin", "bytes")
metadata.binary("x-token-bin").each(&:bytesize)
metadata.each { |key, values| key.size + values.size }
metadata.each.to_a
ConnectRPC::Metadata.reserved?("connect-timeout-ms")
ConnectRPC::Metadata.decode_binary(ConnectRPC::Metadata.encode_binary("bytes"))
detail = ConnectRPC::ErrorDetail.new(type: "demo.Detail", value: "bytes")
detail.decode(binding: binding, type: String)
# Since 0.3.0, an omitted binding resolves to the loaded Google binding.
detail.decode(type: String)
ConnectRPC::Client.new(base_url: "https://example.invalid", binding: nil)
ConnectRPC::Server.new(services: [service])
ConnectRPC::Client.new(base_url: "https://example.invalid", binding: binding)
                  .call(method, "request", timeout: nil, deadline: ConnectRPC::Deadline.new(-1)).message.size
error = ConnectRPC::Error.new(:invalid_argument, "safe", details: [detail], metadata: metadata, trailers: {})
error.to_h
error.http_status.succ
ConnectRPC::Deadline.new(1, clock: -> { 0.5 }).timeout_ms.size
bus = ConnectRPC::Instrumentation.new(subscribers: [APISubscriber.new], on_error: lambda { |failure|
  failure.message
  nil
})
server = ConnectRPC::Server.new(services: [service], binding: binding, invoker: APIInvoker.new, instrumentation: bus,
                                get_query_limit: nil)
ConnectRPC::Server.new(services: [], binding: binding, invoker: lambda { |rpc, request, context|
  context.check!
  rpc.path
  request
})
reporting = ConnectRPC::Server.new(services: [service], binding: binding, on_error: lambda { |failure|
  failure.full_message(highlight: false)
  nil
})
reporting.call(path: method.path, http_method: "POST", headers: {}, input: nil,
               on_error: ->(failure) { failure.backtrace&.first }).status.succ
server.request_protocol(headers: {}, http_method: "POST").to_s
server.rpc_for(method.path)&.path&.size
handle = server.start_call(path: method.path, headers: {})
if handle
  handle.activate { "value" }.size
  handle.record_failure(RuntimeError.new("local"))
  handle.host_rejected!
  handle.host_rejected?
  server.call(path: method.path, http_method: "GET", query: "encoding=proto&message=", headers: {}, input: nil,
              lifecycle: handle).status.succ
  handle.finish(delivery: :response_finished, decision: :host_rejected, http_status: 503)
end
ConnectRPC::Bindings::GoogleProtobuf.new
request = ConnectRPC::TransportRequest.new(
  url: URI("https://example.invalid"), http_method: "POST", headers: {}, body: "bytes",
  response_limit: 10
)
ConnectRPC::Transports::NetHTTP.new.call(request).body.size
# Since 0.3.0, NetHTTP takes custom trust, a client identity and a proxy.
ConnectRPC::Transports::NetHTTP.new(ca_file: "private-ca.pem", certificate_chain: %w[leaf intermediate],
                                    private_key: "key", proxy: "http://proxy.invalid:3128").inspect.size
ConnectRPC::Transports::NetHTTP.new(proxy: URI("http://proxy.invalid:3128")).call(request).status.succ
ConnectRPC::Transports::NetHTTP.new(ca_file: nil, certificate_chain: nil, private_key: nil, proxy: nil)
ConnectRPC::Transports::NetHTTP.new(proxy: :environment)

ConnectRPC::Deadline.new(1, clock: APIClock.new).remaining
ConnectRPC::Deadline.new(1).monotonic_expiry&.positive?
call = ConnectRPC::Instrumentation::Call.new(:client, :connect, method, nil, nil, {})
call.carrier["traceparent"] = ["application-carrier"]
call.method&.path
call.protocol.to_s
call.server_address&.size
call.server_port&.succ
call.url_scheme&.upcase
call.url_path&.size
call.transport_class&.name
facts = ConnectRPC::Instrumentation::Call.new(
  role: :client, protocol: :connect, method: method, server_address: "example.invalid", server_port: 443,
  carrier: {}, url_scheme: "https", url_path: "/demo.Service/Call", transport_class: ConnectRPC::Transports::NetHTTP
)
facts.transport_class&.name
ConnectRPC::Instrumentation::Call.new(:client, :connect, method, nil, nil, {}, "https", "/demo.Service/Call",
                                      ConnectRPC::Transports::NetHTTP).url_path&.size
outcome = ConnectRPC::Instrumentation::Outcome.new(
  code: "OK", http_status: 200, error: nil, normalized_error: nil, duration: 0.1,
  request_bytes: 1, response_bytes: 2, request_metadata: {}, response_metadata: {}
)
outcome.code&.upcase
outcome.http_status&.succ
outcome.error&.message
outcome.normalized_error&.message
outcome.request_bytes&.succ
outcome.response_bytes&.succ
outcome.request_metadata.each_value(&:size)
outcome.response_metadata.each_value(&:size)
outcome.response_trailers.each_value(&:size)
ConnectRPC::Instrumentation::Outcome.new(
  code: "OK", http_status: 200, error: nil, normalized_error: nil, duration: 0.1, request_bytes: 1,
  response_bytes: 2, request_metadata: {}, response_metadata: {}, response_trailers: { "x-tail" => ["t"] }
).response_trailers.fetch("x-tail", []).size
ConnectRPC::Instrumentation::Outcome.new("OK", 200, nil, nil, 0.1, 1, 2, {}, {}).response_trailers.size
ConnectRPC::Instrumentation::Outcome.new("OK", 200, nil, nil, 0.1, 1, 2, {}, {}, {}).response_trailers.size
# @type var started: ConnectRPC::_ObserverResponseStarted
started = APILifecycleObserver.new
started.response_started(ConnectRPC::Instrumentation::ResponseStart.new(offset: 0.25, http_status: 200))
started.response_started(ConnectRPC::Instrumentation::ResponseStart.new(0.5, 503))
# @type var ended: ConnectRPC::_ObserverRequestEnded
ended = APILifecycleObserver.new
ended.request_ended(ConnectRPC::Instrumentation::RequestEnd.new(offset: 0.75))
ended.request_ended(ConnectRPC::Instrumentation::RequestEnd.new(1.0))

source = ConnectRPC::CancellationSource.new
token = source.token
registration = token.on_cancel { token.cancelled? }
registration.unregister
source.cancel
token.reason&.to_s
token.check!
ConnectRPC::Client.new(base_url: "https://example.invalid", binding: binding)
                  .call(method, "request", timeout: nil, cancellation: token).message
context = ConnectRPC::Context.new(cancellation: token)
context.cancellation_reason&.to_s
context.cancelled?
context.check!
server.call(path: method.path, http_method: "POST", headers: {}, input: nil, cancellation: token)

keepalive = ConnectRPC::Keepalive.new(time: 60, timeout: 20, permit_without_calls: true)
(keepalive.time + keepalive.timeout).positive?
keepalive.permit_without_calls.to_s
(keepalive == ConnectRPC::Keepalive.new(time: 60)).to_s
keepalive.eql?(keepalive).to_s
keepalive.hash.succ
