<div align="center">

<img height="128px" width="128px" src="https://raw.githubusercontent.com/jimeh/connectrpc-ruby/main/img/connectrpc-ruby.svg" alt="connectrpc-ruby logo">

# connectrpc-async

**Async HTTP/2 host and HTTP/1.1 and HTTP/2 clients for ConnectRPC.**

[![RubyGems](https://img.shields.io/gem/v/connectrpc-async?logo=rubygems&logoColor=white&label=RubyGems)](https://rubygems.org/gems/connectrpc-async)
[![CI](https://img.shields.io/github/actions/workflow/status/jimeh/connectrpc-ruby/ci.yml?branch=main&logo=github&label=CI)](https://github.com/jimeh/connectrpc-ruby/actions/workflows/ci.yml)
[![Docs](https://img.shields.io/badge/Docs-guides-0969da?logo=markdown&logoColor=white)](https://github.com/jimeh/connectrpc-ruby/tree/main/docs)
[![License](https://img.shields.io/github/license/jimeh/connectrpc-ruby?label=License)](https://github.com/jimeh/connectrpc-ruby/blob/main/LICENSE)

</div>

`connectrpc-async` provides optional HTTP/2 hosting and explicit HTTP/1.1 and
HTTP/2 client transports built on [Async](https://github.com/socketry/async).
It supports Connect unary and streaming, native gRPC and server gRPC-Web,
identity and opt-in core gzip, protobuf and ProtoJSON, h2c prior knowledge, and
TLS with verified peers and ALPN `h2`. Core, Rails and Rack remain independent;
require `connectrpc/async` explicitly.

Pick the component that matches what you need:

| Component | Use it to |
| --- | --- |
| [`Host`](#host) | Serve RPCs from a standalone HTTP/2 listener (h2c, TLS or mTLS) inside your Async reactor |
| [`Transport`](#transport) | Call HTTP/2 services from inside an Async reactor, with pooled, multiplexed connections, streaming and gRPC |
| [`ThreadedTransport`](#ordinary-threads) | Call Connect unary and server-streaming services, or native gRPC unary and server-streaming services, over HTTP/2 from ordinary threads, such as Puma or Sidekiq workers, without running a reactor yourself |
| [`PerCallTransport`](#one-off-calls) | Since 0.3.0, make occasional Connect or native gRPC unary and server-streaming calls to many origins over one HTTP/2 connection per call, from any thread or inside a reactor, keeping no connections between calls |
| [`HTTP1Transport`](#explicit-http11-client) | Call Connect services that only speak HTTP/1.1, including unary, server streaming and client streaming |
| [`Application`, `ServerSession`](#native-application-and-managed-tls) | Build another host on the native application and session, as [connectrpc-falcon](https://github.com/jimeh/connectrpc-ruby/blob/main/gems/connectrpc-falcon/README.md) does |

To serve HTTP/1.1 and HTTP/2 from Falcon workers next to a Rack or Rails app, use
[connectrpc-falcon](https://github.com/jimeh/connectrpc-ruby/blob/main/gems/connectrpc-falcon/README.md).

Since 0.4.0 this package follows the
[supported 0.x contract](https://github.com/jimeh/connectrpc-ruby/blob/main/docs/support.md), which defines
the qualified environment, matched package versions and compatibility policy.

## Installation

```ruby
gem "connectrpc-async", "~> 0.5.0"
```

Code that `protoc-gen-connectrpc-ruby` generates, including the demo code the
quick start below loads, uses the Google protobuf binding, so add it too:

```ruby
gem "google-protobuf", ">= 4.36.2", "< 5"
```

## Quick start

This example serves the demo schema's unary `Greet` RPC. It starts a host on an
ephemeral port, calls it over h2c and closes both ends:

```ruby
require "async"
require "connectrpc/async"
require "demo/v1/demo_connect" # Generated from examples/proto/demo/v1/demo.proto.

class Greeter
  def greet(request, _context) = Demo::V1::GreetResponse.new(greeting: "Hello, #{request.name}!")
end

server = ConnectRPC::Server.new(services: [Demo::V1::DemoService::SERVICE],
                                handlers: Demo::V1::DemoService.handlers_for(Greeter.new))

Sync do
  host = ConnectRPC::Async::Host.new(server: server).start # h2c on an ephemeral localhost port.
  origin = "http://127.0.0.1:#{host.port}"
  transport = ConnectRPC::Async::Transport.new(origin: origin)
  client = Demo::V1::DemoService::Client.new(client: ConnectRPC::Client.new(base_url: origin, transport: transport))
  puts client.greet(Demo::V1::GreetRequest.new(name: "Ada")).message.greeting # Hello, Ada!
ensure
  transport&.close
  host&.close
end
```

It uses the repository's [demo schema](https://github.com/jimeh/connectrpc-ruby/blob/main/examples/proto/demo/v1/demo.proto),
whose generated Ruby lives in `examples/gen`. From a repository checkout with
the gems installed, save it as `quickstart.rb` and run
`ruby -I examples/gen quickstart.rb`. With your own schema, generate code as
the [unary guide](https://github.com/jimeh/connectrpc-ruby/blob/main/docs/unary.md#generate-services-from-protobuf)
describes. The application owns the Async reactor that `Sync` starts here; see
[Reactor ownership](#reactor-ownership).

In this repository, `mise run async:example` runs the generated localhost
example. The [runnable examples](https://github.com/jimeh/connectrpc-ruby/blob/main/examples/README.md) include Async
servers and HTTP/1.1 and HTTP/2 clients, with mutual TLS.

## Host

`Host.new(server:, host: "127.0.0.1", port: 0, tls: nil, tls_provider: nil,
max_connections: 1024, max_requests: 128, max_concurrent_streams: 100,
request_body_timeout: 60, request_body_deadline: nil, response_body_timeout: 60,
frame_write_timeout: 60, handshake_timeout: 10, idle_timeout: 60,
refresh_interval: 60, refresh_jitter: 0.1, refresh_timeout: 10,
on_tls_error: nil, keepalive: ServerKeepalive.new, fallback: nil,
stream_receive_window: 65_536, connection_receive_window: 16_777_216,
dynamic_receive_windows: true, max_receive_window: 1_048_576,
max_header_list_size: 65_536)` returns a host.
`fallback:`, `max_concurrent_streams:`, `request_body_timeout:`,
`response_body_timeout:`, `frame_write_timeout:`, `stream_receive_window:`,
`connection_receive_window:`, `dynamic_receive_windows:` and
`max_receive_window:` are available since 0.3.0. The receive windows size
request uploads; see [Flow-control windows](#flow-control-windows).
`max_header_list_size:` is available since 0.5.7; see
[Header list limit](#header-list-limit). `request_body_deadline:` is available
since 0.5.9; see [Stream admission](#stream-admission).

- `start` binds/listens before returning self; `port` and `addresses` expose the
  actual binding. Since 0.3.0, every address `host` resolves to listens on one
  port. With `port: 0` the kernel picks it for the first address; if a later
  address already has that port in use, the Host closes what it bound and
  retries the whole bind up to 5 times before raising. Listeners are
  close-on-exec, so exec'd child processes do not keep them open.
- States are new/running/closing/closed; hosts cannot restart.
- Connection admission happens before TLS/preface; see
  [Connection capacity](#connection-capacity). Request admission is
  described in [Stream admission](#stream-admission).
- Setup has one combined cooperative timeout.
- `idle_timeout` counts from when a connection's last stream and handler
  finished, or from its start, and then drains the connection gracefully; see
  [Server keepalive](#server-keepalive). PINGs do not extend it. Nil disables it.
  The 60-second default frees the connection slots that idle clients hold, in
  the range of nginx's `keepalive_timeout` (75 seconds). TLS session resumption
  is off, so an idle gRPC client reconnects with a full TLS handshake after 60
  seconds. grpc-go's `MaxConnectionIdle` defaults to infinity; for long-lived
  gRPC clients, raise `idle_timeout` or set it to nil and rely on
  [server keepalive](#server-keepalive) PINGs to find dead peers.

The Host serves HTTP/2 only. There is no HTTP/1 listener or automatic replay.
For TLS options, see [TLS and client authentication](#tls-and-client-authentication).

[Host behavior](#host-behavior) describes the Host's connection and stream
limits, accept errors, startup failures and keepalive.

### Fallback application

Since 0.3.0, the Host accepts a fallback application.

`fallback:` takes a native Protocol::HTTP callable, `call(request)` returning a
`Protocol::HTTP::Response`, like [Application](#application)'s fallback. It is
not a Rack app. Core keeps whole registered service prefixes, including unknown
methods under them, so RPC traffic never reaches the fallback; every other
request goes to it with its method, path and query intact. Without `fallback:`,
unrelated paths get a bare 404. A non-callable fallback raises `ArgumentError`.

Fallback requests share the Host's [stream admission](#stream-admission),
including the request body bound, and connection lifetime. An exception from the
fallback fails only its own stream. The Host owns no tunnels or socket handoff,
so no `CONNECT` request reaches the fallback. An extended CONNECT (`:protocol`)
request gets a bare 501. A plain CONNECT has no `:path`, so the Host resets its
stream, with or without a fallback. A fallback response with status 101 or a
`protocol` is closed and replaced by 501.

A fallback response body closes once its stream has written the frame that
ends the response (END_STREAM), with no error, so the Host has written the
whole response before the body's `close` runs, and the client can finish
reading it before `close` returns. A reset that arrives after END_STREAM, which
a client can still send while its request body is open, does not interrupt
`close`. A body that its stream does not carry
to that end is closed with the reason. When the client resets the stream, or
the connection closes, before the Host writes the response's HEADERS, before
the body starts, or after the last body chunk and before END_STREAM, the body's
`close` receives the error that closed the stream, or a
`Protocol::HTTP2::StreamClosed` when the stream closed without one, as with
`RST_STREAM(NO_ERROR)`. A reset while the body is being read or written passes
the output task's cancellation. The Host holds the request's admission slot
until the body's `close` returns. Forced retirement, an abort and owner
shutdown interrupt a `close` that defers cancellation, as with
`Async::Task#defer_cancel`, within `close(grace:)`. This covers a `close` that
is already running when retirement starts, including one on the dispatch for a
HEAD response or for a body whose stream a peer reset while its HEADERS
flushed, and one that starts once retirement ends the body's read, write or
wait for flow-control credit. The Host does not repeat a `close` that
retirement interrupted. Retirement normally stops that `close` once and, when
it defers the cancellation, forces it through the deferral once. A `close` that
rescues the cancellation inside its deferral can finish its cleanup there, and
retirement and the admission slot wait for that cleanup. Retirement can still
force that cleanup a second time, as when the body's own stream was writing
DATA as retirement started while another stream on the connection was still
open ([#348](https://github.com/jimeh/connectrpc-ruby/issues/348)). A
response that never reached its stream is closed by its dispatch after
retirement's cancellation, and a deferring `close` there is not yet interrupted
([#341](https://github.com/jimeh/connectrpc-ruby/issues/341)). A Rack app
behind protocol-rack's adapter passes that error to its
`rack.response_finished` callbacks, so `ConnectRPC::Rack` finishes the call
with delivery `aborted`. A response to a
HEAD request, or a Rack response that protocol-rack converts with no body (a
nil body or status 204, 205 or 304), is closed before the HEADERS are written
and still reports a clean completion; see [delivery, cancellation and
metadata](https://github.com/jimeh/connectrpc-ruby/blob/main/docs/support.md#delivery-cancellation-and-metadata).
protocol-rack's adapter closes those bodies while it converts the response,
before the Host takes the connection's frame-writing guard. The body of a HEAD
response that reaches the Host, and any body whose stream closes while its
HEADERS are being written, closes while the Host holds that guard. A `close`
that waits there for another response on the same connection to finish stalls,
because that response needs the guard to write END_STREAM, and the connection's
other streams stall with it.

Since 0.5.9, a fallback body that streams, one that writes to a stream it is
called with, writes only as fast as the client reads. This covers a Rack body
without `each` behind protocol-rack's adapter and
`Protocol::HTTP::Body::Streamable`, also inside protocol-http body wrappers. A
write waits while eight chunks are queued. A response whose client has stopped
reading therefore costs up to nine chunks, the queued ones and the one being
sent, and one more for each write that waits. A body that writes 16 KiB at a time
holds 160 KiB, and 128 such responses, the default `max_requests`, hold 20 MiB.
The Host does not limit the size of a chunk, so write large data in pieces.
Before 0.5.9 such a body could write its whole response into memory. The other
rules above hold for it too:

- The response can end before the body does, because the client resets the stream
  or leaves, `response_body_timeout` expires or the connection retires. Async then
  cancels the task of `call`, and after it the tasks that it started, except
  transient ones, each when its parent has ended. A write that waits, and any later
  one, raises. In a task that is usually `Async::Cancel`, which is no
  `StandardError`, so release what the body holds in an `ensure`, not a `rescue`.
  It can also be the error that ended the response, or
  `Protocol::HTTP::Body::Writable::Closed` if the body's `close` or a callback
  waits, since a write that waits is ended before those run. A thread's write
  raises that error, or `Closed` after a cancellation. Once `call` has raised a
  `StandardError`, its stream is closed, and a later write usually raises an
  `IOError`.
- That cancellation can reach a task whose write has raised, and interrupt a
  cleanup that itself waits, such as one that unsubscribes over the network. Run
  such a cleanup in `Async::Task.current.defer_cancel { ... }`.
- The admission slot is held until `call`, and the tasks that it started, have
  ended, also when that is after the body's `close`. Transient tasks and threads
  do not hold it. Two cases hold it until the connection retires, as before 0.5.9:
  `call` waits in its cleanup for a task whose own cleanup waits for another task
  that is idle, or a task that `call` started leaves an idle task below it and
  raises in its cleanup, as a write there does after `response_body_timeout`.
- A body that raises resets its stream with `INTERNAL_ERROR`, and its `close` gets
  the error, once the client has taken what the body wrote before. If the client
  gives no credit for that, `response_body_timeout` ends the response. Before
  0.5.9 the client waited for its end. A body that closes its stream has ended its
  response: a write that still waits in another task raises, and an error that comes
  later reaches the client only if the end of the response was not yet sent.
- `call` may return with its stream open, and a task or a thread can go on
  writing. The Host cannot tell when such a writer gives up, so the response, and
  its slot, stay open until the writer closes the stream, the client resets it or
  the connection retires.
- A body that middleware began to read before the Host got it keeps
  protocol-http's queue, which has no limit.

The fallback inherits the Host's HTTP/2-only listener, so it serves only
HTTP/2 clients: h2c with prior knowledge, or TLS with ALPN `h2`. For example,
one Host can serve RPCs and Prometheus metrics:

```ruby
require "prometheus/client/formats/text"

metrics_app = lambda do |request|
  next Protocol::HTTP::Response[404, {}, nil] unless request.path == "/metrics"

  Protocol::HTTP::Response[200, { "content-type" => Prometheus::Client::Formats::Text::CONTENT_TYPE },
                           [Prometheus::Client::Formats::Text.marshal(Prometheus::Client.registry)]]
end
host = ConnectRPC::Async::Host.new(server: server, tls: tls, fallback: metrics_app).start
```

Prometheus scrapes a TLS Host over h2. A cleartext h2c Host is not reachable by
HTTP/1.1 clients, so those still need a separate listener or the
[Falcon package](https://github.com/jimeh/connectrpc-ruby/blob/main/gems/connectrpc-falcon/README.md), which serves HTTP/1.1 and
HTTP/2.

### Supervise with `wait`

`Host#wait` supports application supervision:

```ruby
Async do
  host = ConnectRPC::Async::Host.new(server: server).start
  begin
    host.wait # Ordinary listener stop returns nil; terminal failure raises.
  ensure
    host.close # Await session drain separately from ordinary listener stop.
  end
end.wait
```

`wait` returns nil once the listeners stop normally, and raises the original
exception after a terminal listener failure. Like other lifecycle operations,
it requires the owning reactor and thread.
[Waiting for the Host](#waiting-for-the-host) describes its full results.

## Transport

`Transport.new(origin:, ca_file: nil, certificate_chain: nil, private_key: nil,
connection_limit: 1, max_requests: 128, connect_timeout: 10,
connection_policy: ConnectionPolicy.new, connection_observer: nil,
stream_receive_window: 4_194_304, connection_receive_window: 16_777_216,
dynamic_receive_windows: true, max_receive_window: 16_777_216,
proxy: :environment)` implements core's transport seam for HTTP/2. Since 0.3.0,
the receive windows size response downloads; see
[Flow-control windows](#flow-control-windows), and connections go through an
`http://` proxy chosen by `proxy:`; see [Proxies](#proxies).

Without generated code, pass core objects to the client directly. The example
assumes existing core `server`, `binding`, `method` and `message` objects, as
shown in the repository unary examples.

```ruby
require "async"
require "connectrpc/async"

Async do
  host = ConnectRPC::Async::Host.new(server: server).start
  origin = "http://127.0.0.1:#{host.port}"
  transport = ConnectRPC::Async::Transport.new(origin: origin)
  client = ConnectRPC::Client.new(base_url: origin, binding: binding, transport: transport)
  begin
    client.call(method, message)
  ensure
    transport.close
    host.close
  end
end.wait
```

- Origins contain only scheme/host/port; a bare trailing `/` is accepted.
  Request paths, including core's base prefix, remain intact.
- One connection multiplexes requests. Admission fails with unavailable:
  `HTTP/2 transport admission is full` at `max_requests` or
  `max_pending_bytes`, and `HTTP/2 transport admission is closed` once closing.
  Acquisition waits honor finite RPC deadlines.
- Nil RPC deadlines remain unbounded, while each connection attempt has its own
  `connect_timeout`.
- An enclosing Async `with_timeout` around a call or stream operation ends it
  with that same `Async::TimeoutError`, not a ConnectRPC error. The stream is
  reset and its admission released as for any interrupted call. An already
  expired RPC deadline or cancellation still wins.
- Connection and transport failures raise unavailable
  `HTTP/2 transport failed: <reason>`, keeping the original exception as
  `cause`. The reason is one of `connection refused`, `name resolution
  failed`, `host unreachable`, `timed out`, `TLS verification failed`,
  `ALPN negotiation failed`, `TLS error`, `connection closed` or `HTTP/2
  protocol error`; an unclassified failure has no reason. Messages never
  include the origin, addresses or certificate details. `HTTP1Transport` uses
  the same reasons with `HTTP/1`, plus `malformed response`. Since 0.3.0, a
  proxy hop adds the fixed [proxy](#proxies) reasons. A server's `RST_STREAM`
  has its own codes: see [Connect stream resets](#connect-stream-resets) and the
  [gRPC guide](https://github.com/jimeh/connectrpc-ruby/blob/main/docs/grpc.md).
  So do response headers that the transport refuses: see
  [Response header lists](#response-header-lists).
- No redirects or HTTP/1 fallback.
- The transport carries opaque encoded bytes; core owns compression and
  negotiation.

[Client connection management](#client-connection-management) describes
reconnection, backoff, GOAWAY replacement, admission, rerouting of unsent calls
and the single resend of a refused Connect unary call. For TLS options, see
[TLS and client authentication](#tls-and-client-authentication).

### Response header lists

Since 0.5.10, the transport advertises a `SETTINGS_MAX_HEADER_LIST_SIZE` of
10 MiB (10,485,760 bytes) and enforces it on each response header block: the
headers, interim responses and trailers. This is the default of Go's `net/http`
client, which connect-go uses. A list counts each field's name and value bytes
plus 32. There is no option for it.

- A list over the limit fails its call with `resource_exhausted` and the message
  `Response header list exceeds 10485760 bytes`. The transport resets the stream
  with `ENHANCE_YOUR_CALM` and keeps the connection for other calls.
- gRPC calls stay bound by core's 64 KiB gRPC field limit, which also fails with
  `resource_exhausted`.
- The limit counts decoded fields. Encoded, a header block can take at most one
  HEADERS frame and 8 CONTINUATION frames, about 144 KiB, which is
  protocol-http2's own limit. A longer one fails the connection, so its other
  calls end with `unavailable` too. Only a list that compresses well, such as one
  with repeated fields, reaches 10 MiB.
- A header block so large that decoding its next fragment could cost far more
  than the limit fails the connection, by the rules the server's
  [header list limit](#header-list-limit) describes.

A response whose header fields break HTTP/2's rules, such as one without a valid
`:status`, with status 101, or with a second final header block, also fails only
its own call. A Connect call gets `unavailable` with the message
`HTTP/2 transport failed: HTTP/2 protocol error`, a gRPC call `internal`. The
transport retries neither, because the server may have handled the request. Like
Go's client, it accepts connection-specific fields other than `connection` in
response headers, but not in trailers. A trailer field that is not defined as a
trailer, such as `server`, is ignored, except as gRPC metadata, which may use any
name.

### Connect stream resets

Since 0.5.4, a Connect call whose response the server cuts short with
`RST_STREAM` raises the code connect-go 1.21.1 uses, with the message
`HTTP/2 stream reset`. Before that, every reset except some `NO_ERROR` ones
raised `unavailable`.

| HTTP/2 error code | Connect code |
| --- | --- |
| 0 to 4, 6, 9 and 10 (`NO_ERROR`, `INTERNAL_ERROR` and others) | `internal` |
| 7 `REFUSED_STREAM` | `unavailable`, with the transport's message |
| 8 `CANCEL` | `canceled` |
| 11 `ENHANCE_YOUR_CALM` | `resource_exhausted` |
| 12 `INADEQUATE_SECURITY` | `permission_denied` |
| 5 `STREAM_CLOSED`, 13 `HTTP_1_1_REQUIRED` and unregistered codes | `unavailable` with the transport's message before the response head; after it, `unknown` on unary calls and `internal` on streams |

- After a response head whose status is not 200, any reset raises the code of
  that status with the message `HTTP <status>`, such as `permission_denied` for
  403.
- Cancellation, an expired deadline and an enclosing Async `with_timeout` win
  over the reset. The `cause` is the original exception.
- If the client receives a reset followed by response HEADERS on the same
  stream while writing the request head, the reset decides the call.
  The client discards those HEADERS and skips the retry, even for
  `REFUSED_STREAM`.
- A response that ended with END_STREAM is complete. A later reset neither
  changes the result nor drops response bytes the caller has not read.
- A write that finds the reset raises the same code. Before the response
  ended, a reset other than `NO_ERROR` is also its `cause`, as for a read.
  Core's client and bidi streams report it, and so does a server-streaming call
  whose request is still being sent, unless the code is `unavailable`. Messages
  that arrived before such a reset are then not delivered, and a reset with a
  code other than `NO_ERROR` always drops the response bytes not read yet.

### Safe unary GET

Safe unary GET uses core `Client.new(use_get: true)` and declared
`:no_side_effects` methods. Native HTTP/2 requests carry HEADERS with END_STREAM
and a nil body; core owns query encoding, parsing and independent URL/payload
limits. The transport never falls back to POST; a refused GET is resent only
under the refused-stream rule in
[Client connection management](#client-connection-management).

## Ordinary threads

`ThreadedTransport` lets threaded programs such as Puma, Sidekiq or plain
threads share one client without an application reactor. It supports Connect
unary (POST and safe GET) and server streaming, and native gRPC unary and server
streaming. `streaming_capabilities` is `[:server_stream]` and
`grpc_capabilities` is `[:unary, :server_stream]`, so core rejects client and
bidi streaming before any I/O. Client and bidi streaming from ordinary threads
are tracked in [issue #29](https://github.com/jimeh/connectrpc-ruby/issues/29).

```ruby
require "connectrpc/async"

# Boot, for example in an initializer. No thread or socket starts here.
RPC = ConnectRPC::Async::ThreadedTransport.new(origin: "https://rpc.internal:8443")
client = ConnectRPC::Client.new(base_url: "https://rpc.internal:8443", binding: binding, transport: RPC)

client.call(method, message, timeout: 2)                             # Any thread.
client.server_stream(watch, message) { |reader| reader.each { ... } } # The block runs on this thread.
RPC.close(grace: 5)                                                  # Shutdown, for example in on_worker_shutdown.
```

It takes the same options as `Transport`, and they behave the same, including
the [connection policy](#client-connection-management). The constructor
validates them and compiles the TLS snapshot on the calling thread, so
configuration errors raise at boot. Since 0.3.0, the constructor also takes the
[proxy](#proxies) environment snapshot on the calling thread; every owner
thread, including one that replaces a stopped owner or starts after fork,
reuses it and never reads the environment itself. `call`, `open_stream`, `open_grpc_stream`,
`close(grace: 5)`, `connection_state` and `inspect` work from any thread,
including an Async task on a reactor thread such as a Falcon handler's, where
each wait suspends only that task. For calls inside a reactor, `Transport` or
`PerCallTransport` avoid the hop to the owner thread.

[ThreadedTransport behavior](#threadedtransport-behavior) describes its owner
thread, admission, interrupts, streams and closing.

## One-off calls

Since 0.3.0, `PerCallTransport` opens one HTTP/2 connection per call, runs the
exchange and closes the connection before the call returns. It suits a process
that calls many origins occasionally, such as a Rails action that makes one
gRPC call to one of hundreds of devices, where pooled connections, keepalive
and an owner thread per origin cost more than a connection setup per call. For
repeated calls to a few origins, use `ThreadedTransport` or `Transport`, which
reuse their connections.

```ruby
require "connectrpc/async"

# Boot, for example in an initializer. No thread or socket starts here.
DEVICES = ConnectRPC::Async::PerCallTransport.new(ca_file: "devices-ca.pem")

client = ConnectRPC::Client.new(base_url: "https://device-17.internal:8443", binding: binding,
                                transport: DEVICES, protocol: :grpc)
client.call(method, message, timeout: 2) # Any thread, or inside an Async task.
```

`PerCallTransport.new(ca_file: nil, certificate_chain: nil, private_key: nil,
connect_timeout: 10, proxy: :environment)` validates its options, compiles one
TLS snapshot at construction, with the system roots plus the optional
`ca_file`, takes its [proxy](#proxies) snapshot and holds only frozen
configuration. It has no `origin:` and no `close`: every call dials the scheme,
host and port of its request URL, or tunnels to them through a proxy, so one
instance serves every origin from any number of threads. `http` URLs use h2c
with prior knowledge and `https` URLs use TLS with ALPN `h2`. The request URL,
including core's path
prefix and a GET query, reaches the server unchanged. A URL that is not HTTP(S),
has no host or carries userinfo, and TLS options with an `http` URL, raise
`ArgumentError` before any socket opens; the transport never falls back to
plaintext.

It supports Connect unary (POST and safe GET) and server streaming, and native
gRPC unary and server streaming: `streaming_capabilities` is `[:server_stream]`
and `grpc_capabilities` is `[:unary, :server_stream]`, so core rejects client
and bidi streaming before any I/O.

[PerCallTransport behavior](#percalltransport-behavior) describes how each
call runs, resends, closes its connection and handles interrupts.

## Explicit HTTP/1.1 client

```ruby
Async do
  transport = ConnectRPC::Async::HTTP1Transport.new(origin: "https://rpc.example.com")
  client = ConnectRPC::Client.new(base_url: "https://rpc.example.com", binding: binding,
                                  transport: transport, use_get: true)
  begin
    client.call(method, message)
    # Existing generated clients and core server_stream/client_stream use it too.
  ensure
    transport.close
  end
end.wait
```

`HTTP1Transport.new(origin:, ca_file: nil, certificate_chain: nil, private_key:
nil, connection_limit: 4, max_requests: 128, connect_timeout: 10,
connection_observer: nil, proxy: :environment)` is a Connect client over
HTTP/1.1 that you select explicitly. Since 0.3.0 it reaches its origin through
an `http://` proxy chosen by `proxy:`; see [Proxies](#proxies). Since 0.5.1
`connection_observer:` receives the same `ConnectionEvent` values as
`Transport`; see [Observing connections](#observing-connections). Pass it as
the `transport:` option of an existing core or generated client, inside an
Async reactor that your application owns. Through core, it supports safe unary
GET, both codecs
(protobuf and ProtoJSON) and identity or gzip encoding. Through the existing
streaming SPI, it supports server streaming and client streaming. It has no
gRPC or bidi capability. The standalone Async Host remains HTTP/2 only, and
Falcon owns Ruby HTTP/1.1 hosting. For ordinary threads, see
[`ThreadedTransport`](#ordinary-threads).

[HTTP1Transport behavior](#http1transport-behavior) describes its leases,
capacity, deadlines, reuse, TLS and upload failures.

## TLS and client authentication

Applications load their own files. Host TLS is a complete hash:

```ruby
tls = {
  certificate_chain: [File.read("leaf.pem"), File.read("intermediate.pem")],
  private_key: File.read("key.pem"),
  client_ca: nil # Or a nonempty array of explicit trust-anchor PEM certificates.
}
```

Instead of a static `tls:` hash, a Host can take a `tls_provider:` that it
polls for renewed certificates; see
[Managed TLS providers](#managed-tls-providers).

### Certificates and verification

Each certificate element contains exactly one PEM certificate, and the chain
lists the leaf first. Keys are unencrypted PEM private keys. The library copies
and parses the inputs without password prompts. It checks key possession (the
key matches the leaf), leaf validity, and the signature between each pair of
adjacent certificates in the chain. A snapshot is the validated TLS state that
new connections use. Snapshots keep their parsed objects private, redact
them from `inspect` output and errors, and compile fresh TLS contexts before
they are published. Explicit intermediates, including an empty array, stop
OpenSSL from building the chain on its own (auto-chaining) through the
client-auth trust store.

Both the server and the client require TLS 1.2 or later, and check after the
handshake that ALPN selected `h2`. Clients always verify the peer certificate
and hostname, including for localhost, using the system roots plus the optional
`ca_file`. A client certificate chain and private key must be given together.
TLS options are invalid for h2c (HTTP/2 without TLS). An origin whose host is an
IP literal sends no server name (RFC 6066 section 3), and the certificate must
still match the address.

Client TLS inputs differ in kind: `ca_file` is a filesystem path to a PEM CA
bundle, `certificate_chain` is an array of PEM certificate strings, leaf first,
and `private_key` is a PEM string. An invalid input raises `ArgumentError`
naming the input, such as `Invalid TLS client configuration: ca_file`, without
its value or a cause.

### Client authentication

A nonempty `client_ca` requires verified client certificates using only those
anchors, with partial-chain trust enabled deliberately. A scoped intermediate
can be the boundary; sibling issuers under its root are not trusted. Nil means
server-only TLS and no client authentication. There is no optional-client mode.

`host.peer_certificate` returns a detached authenticated client leaf only within
that host's exact handler task; outside/child/other-host/plain/server-only TLS
returns nil. It does not expose or claim a verified chain and does not change
core Context. Applications own authorization based on that identity.

### Reload and drain

`host.reload_tls(certificate_chain:, private_key:, client_ca:)` replaces the
complete TLS snapshot that the same listener uses for newly accepted sockets.
Each snapshot has a generation number. The generation starts at 1 and
increments only after a candidate passes validation; an invalid candidate
leaves the last good snapshot in place. Existing connections keep their
earlier identity and authentication. Every generation has a fresh TLS context
and session ID, with OP_NO_TICKET and SESSION_CACHE_OFF set. TLS session reuse
is disabled; this does not claim that OpenSSL sends zero TLS 1.3 tickets. To
change a client's identity, replace its transport.

`host.drain_tls(grace: 5)` records the current generation and retires (takes out
of service) only connections accepted under older generations, including those
still in their TLS handshake. Old connections get the two-phase GOAWAY drain
with debug data `tls_rotation`. A drain already running on a connection keeps
its debug data and cutoff. GOAWAY is the HTTP/2 frame that tells a client to
stop opening streams on a connection. Each old connection sets its own stream
cutoff during the drain, as [Server keepalive](#server-keepalive) describes.
Streams opened before that cutoff are served, later ones are refused with
`REFUSED_STREAM`, and admitted streams finish. Pending handshakes abort
immediately. A persistent retirement floor, the oldest generation still allowed
to go live, prevents old pending sockets from becoming live. The listener and
the current and newer generations survive reloads and drains that run
concurrently. A close supersedes any drain. Renewing a certificate alone does
not instantly revoke existing peers. There are no file watchers, ACME, secret
services or authentication policy DSLs.

## Native streaming

The core [streaming guide](https://github.com/jimeh/connectrpc-ruby/blob/main/docs/streaming.md) documents all three Connect
stream kinds in scope (server, client and bidirectional streaming), typed
generated clients and handlers, early headers, per-message limits and bounded
ownership. Native HTTP/2 on Async and Falcon supports both codecs and identity
or gzip encoding, over h2c (HTTP/2 without TLS), TLS and mTLS. Over HTTP/1.1,
Falcon also serves Connect server and client streaming, with protobuf or
ProtoJSON and identity or gzip encoding, over TCP, TLS and mTLS. The standalone
Async Host and the original Async Transport remain HTTP/2 only. Use the
separate [`HTTP1Transport`](#explicit-http11-client) client for Connect unary
calls, server streaming and client streaming.

Over HTTP/2, when a server ends its response with END_STREAM while the request
body is still open and does not reset the stream, the client resets it with
`RST_STREAM(NO_ERROR)`, as grpc-go's client does. This applies to every HTTP/2
client stream, Connect and gRPC alike, and to unary uploads. The upload stops at
the next frame boundary, a later or blocked write raises `unavailable`, and the
response's messages and status stay readable. Core then reports the server's
error status. If the server itself resets the stream after that END_STREAM, a
Connect response also stays readable; on gRPC, a reset with a code other than
`NO_ERROR` still decides the call. A client or bidi stream keeps a failed
write's `unavailable` over an OK status; a gRPC unary or server-streaming call,
whose request core writes itself, reports the response's outcome, so a server
that answered OK before it read the whole request still returns its reply, as
with grpc-go and connect-go. A request that `close_send` ended first finishes
with END_STREAM and no reset. HTTP/1.1 is unchanged.

The streaming guide's [Falcon HTTP/1.1
server](https://github.com/jimeh/connectrpc-ruby/blob/main/docs/streaming.md#falcon-http11-server) section describes how
Falcon reads up to 256 KiB of unread HTTP/1.1 input before it writes its
response, or before the first output chunk when the headers were published
early, with the exceptions to that limit. It also describes the cooperative 500
ms budget for the final close. The client applies an HTTP tail policy: after
the terminal envelope that ends the stream, it waits for HTTP EOF and the
transport's `finish` within the RPC deadline, or within 30 absolute seconds
when the call has no deadline. See the [support
contract](https://github.com/jimeh/connectrpc-ruby/blob/main/docs/support.md#native-client-completion).

Use `async:conformance` for the exact official native client and server
inventories, and `async:interop:streaming` for the independent pinned Go
streaming matrix. Both belong to `async:verify`. The original unary
interoperability checks remain separate.

## Native gRPC

Native HTTP/2 supports unary, server streaming, client streaming and bidi gRPC
with protobuf, identity/gzip, h2c, verified TLS and mTLS. Configure the core
Client with `protocol: :grpc` and the Server with `:grpc` or `:auto`. Generated
clients and handlers reuse the existing declarations. Portable HTTP/1 execution
retains its early rejection guard. See the [gRPC guide](https://github.com/jimeh/connectrpc-ruby/blob/main/docs/grpc.md) for
status codecs, actual final HEADERS, independent status bounds and native field
retention limits. Connect's terminal tail policy remains Connect-only.

Use `async:conformance:grpc` for exact official inventories and
`async:interop:grpc` for generated official grpc-go peer checks. Both belong
to the owning verify task. `async:interop:grpc` first reproduces the official Go
and Ruby peer outputs through the Async bundle, the same check root
`grpc:generation:check` runs through the core bundle. `grpc:status:check`
reproduces private Any/Status descriptors. `async:interop:grpc` also checks
that the `Transport` and `ThreadedTransport` clients decode the peer's rich
status, typed details and metadata from a unary error sent after headers and
from trailers-only unary and server-stream errors. A raw HTTP/2 client first
checks that grpc-go sends each trailers-only error as one HEADERS frame with
END_HEADERS and END_STREAM.

## gRPC-Web

The native H2 server supports explicitly enabled binary/text unary and
server-stream gRPC-Web. Browser incremental delivery uses text. See the
[Web guide](https://github.com/jimeh/connectrpc-ruby/blob/main/docs/grpc-web.md) for protocol, CORS, bounds and completion
rules.

## Explicit unary cancellation

Pass `cancellation: source.token` to core or generated client calls, where
`source = ConnectRPC::CancellationSource.new`. A source cannot be reset and can
be shared between calls. Only `source.cancel` starts cancellation.
`timeout: nil` without `deadline:` sets no RPC deadline and sends no wire
timeout. Context offers cooperative checks: `cancelled?`,
`cancellation_reason` and `check!`. See the
[unary guide](https://github.com/jimeh/connectrpc-ruby/blob/main/docs/unary.md#cancellation) for listener, arbitration and
registration lifetime rules.

The Async transport accepts cancellation from another thread through a
Promise. Only the reactor that owns the transport stops the private SDK tasks
and cleans up the stream. Cancellation, an expired deadline or a stopped
caller task resets the call's stream with `RST_STREAM(CANCEL)`, including
while its upload waits for flow-control credit. Healthy calls multiplexed on
the same connection keep running. A stuck frame still gets the one
[cleanup allowance](#cleanup-allowance), and the fallback that fails the whole
connection, raw socket first. On a native HTTP/2 host, Context
observes a peer RST_STREAM of any code, an abnormal local reset, connection
loss and a hard stop (an expired or zero `close(grace:)`, owner abort), before
input teardown or the handler's unwind. A normal half-close, normal completion
and a graceful drain do not cancel. When processing completes, the source is
detached, whether or not the response has been delivered. See the
[support contract](https://github.com/jimeh/connectrpc-ruby/blob/main/docs/support.md#delivery-cancellation-and-metadata).

## Interceptors

Server interceptors configured on the core Server cover every RPC the native
host serves: [unary](https://github.com/jimeh/connectrpc-ruby/blob/main/docs/unary.md#interceptors) calls through
`server_unary`, and server, client and bidi
[streams](https://github.com/jimeh/connectrpc-ruby/blob/main/docs/streaming.md#interceptors) through `server_stream`, on
Connect and native gRPC, plus unary and server-stream gRPC-Web. They run after
core decodes a unary or server-streaming request, around the handler, with the
first interceptor listed outermost. They run in the per-request processing
task, so `host.peer_certificate` returns the authenticated client leaf inside an
interceptor, the same as in the handler. Stream wrapper methods see it only when
called from that task; a child task gets nil, so read the certificate in the
interceptor before starting child work. A continuation called from a child task
fails with `InterceptorStateError`.

Client interceptors run on the calling task or thread for `Transport`,
`HTTP1Transport` and `ThreadedTransport`, before core encodes the request.

## RPC observation

Configure `instrumentation:` on the core Client/Server to enable the fixed
neutral per-call lifecycle or the optional
[OpenTelemetry adapter](https://github.com/jimeh/connectrpc-ruby/blob/main/gems/connectrpc-otel/README.md). Native hosts create
explicit handles before a request's handler starts, activate the actual handler
tasks, and finish after full-write/reset/cleanup evidence. An HTTP/2 stream
refused while its HEADERS are read, because host admission is full, gets its
handle in a separate task after the refusal. That handle is never activated and
finishes once the reset is written, or as not delivered if the connection ends
first. Shared H2 client connection attempts run outside every RPC lifecycle, so
tracing never parents connection setup to the call that triggered it. Use the
transport's `connection_observer` for connection events. Since 0.3.0, the
Application passes the request authority (HTTP/1 `Host` or HTTP/2
`:authority`) to core as the reserved `host` field, so the server call records
the address the client used; handler metadata never contains it. Like the
`Host` field a Rack server passes, it counts toward the gRPC and gRPC-Web
request field limits, as `:authority` counts toward an HTTP/2 header list.

## Static signatures

This package owns `sig/` and its discovery manifest. Add `library "connectrpc"`
and `library "connectrpc-async"` to a strict Steep target with this gem
installed. The manifest lists only standard libraries, so name each connectrpc
library explicitly; this also works with `rbs collection`. See the
[RBS guide](https://github.com/jimeh/connectrpc-ruby/blob/main/docs/rbs.md) for supported APIs, extension contracts, partial
records, runtime validation and framework-signature limits. `mise run rbs:check`
checks application callers for this package; strict core source checking is a
separate target from backend implementation checking.

## Reactor ownership

The application owns a long-lived reactor task. Construction, networking and
lifecycle operations must use its reactor and thread. There is no hidden
synchronous reactor thread; [`ThreadedTransport`](#ordinary-threads) is the
explicit, separate object for ordinary threads. Since 0.3.0,
[`PerCallTransport`](#one-off-calls) owns nothing between calls: each call
runs inline on the caller's reactor, or on its own short-lived owner thread
outside one, and has finished with it before returning.

Scheduler-compatible I/O yields; CPU, native codecs and native DNS may block.
Ensure graceful close before the owner exits. Owner cancellation aborts only
owned sockets/tasks and makes no delivery promise. A client transport that is
never closed is aborted, without a graceful drain, once its owner task's block
and every other task under that owner have finished, so the owner can finish.
A live task under the owner keeps the transport open. Applications own the
Async reactor, authorization and lifecycle. Using an object from the wrong
reactor, thread or state raises `ConnectRPC::Async::LifecycleError`. Since
0.3.0, that constant is public, so applications can rescue it by name.

### Interrupts inside a reactor

Inside a reactor, stop work with RPC deadlines, `CancellationToken`s, Async
task cancellation, `with_timeout`, or `Timeout.timeout` called from an Async
task, where Ruby routes it through the fiber scheduler. Each of these acts
only on the call or task it targets, at a point where that work suspends, so
hosts and transports can finish their teardown around it. Ruby uses the
scheduler only in a nonblocking fiber, as every Async task is. In a blocking
fiber, `Timeout.timeout` falls back to a watchdog thread that uses
`Thread#raise`.

`Thread#raise` and `Thread#kill` from another thread into a thread that runs
a reactor are not supported. A watchdog thread such as Rack::Timeout's does
this. Ruby delivers the exception to whichever fiber is running at that
moment, which can be an unrelated request, a teardown or Async's own
scheduler. `Thread.handle_interrupt` masks apply to the whole thread, not to
one fiber, so neither this package nor Async can confine the exception to the
work it was meant to stop. It can end the reactor or leave a connection's
teardown unfinished until its owner exits. A caller on a thread that runs no
reactor can use them, as a [`ThreadedTransport`](#ordinary-threads) or
[`PerCallTransport`](#one-off-calls) caller does, because the reactor doing
its work runs on another thread. A `ThreadedTransport` caller that is itself
on a reactor thread follows the rules above. Since 0.3.0, such a caller in a
nonblocking fiber, as every Async task is, skips the transport's own
interrupt masks. Ruby applies a mask to the whole thread while the caller is
suspended. A caller that waited for a lock held by the owner thread deferred
a signal such as `SIGINT` for every task, so `Sync` failed with `Closing
scheduler with blocked operations!` instead of raising `Interrupt`. A caller
waiting for its reply reopened interrupts for every task, so the signal could
land in another task's code instead of at Async's loop
([#201](https://github.com/jimeh/connectrpc-ruby/issues/201)).

## Host behavior

The Host's connection and stream limits, accept and startup failure handling,
and server keepalive work with their defaults, so the common cases above do
not need this section.

### Connection capacity

`max_connections` caps the connections the Host holds, from raw accept until
the connection's retirement completes, including pending handshakes and
draining connections. Since 0.3.0, a listener stops accepting while the Host is
at the cap, as Go's `netutil.LimitListener` does: a new peer waits in the
kernel's listen backlog and is accepted on the same TCP connection as soon as a
slot frees, on whichever listener it reached. Before 0.3.0 the Host accepted and
immediately closed it. The default is 1024 since 0.3.0, up from 128. Go's
`net/http` and grpc-go have no connection cap, and nginx's common
`worker_connections` setting is 1024, which also matches the usual soft limit on
open files.

`max_connections` bounds resources; it is not denial-of-service protection. A
peer that never sends its ClientHello or connection preface holds a slot for
`handshake_timeout`, and idle connections hold theirs until `idle_timeout`.
Limit connections per client in a proxy in front of the Host.

A Host that holds one stream for each of hundreds of clients needs higher
`max_connections` and `max_requests`; see
[Pushing messages to many servers](https://github.com/jimeh/connectrpc-ruby/blob/main/docs/fleets.md).

### Stream admission

`max_requests` caps the requests admitted across the whole host. Since 0.3.0,
each HTTP/2 connection advertises the smaller of `max_concurrent_streams`, an
integer from 1 to 2^32-1, and `max_requests` as its
`SETTINGS_MAX_CONCURRENT_STREAMS`, and enforces it whether or not the client has
acknowledged its SETTINGS. Keep `max_concurrent_streams` below `max_requests`,
as the defaults do, so that one connection cannot take every request slot. When
`max_requests` is 100 or less, the default per-connection limit equals it, so
set `max_concurrent_streams` lower explicitly.

- A stream over its connection's limit, or one that arrives while host
  admission is full or the host is aborting, is reset with
  `RST_STREAM(REFUSED_STREAM)`. That tells the client the request was not
  processed and is safe to retry. The handler is not called. The server
  decides while it reads the stream's HEADERS, before it reads any of the
  stream's DATA, as grpc-go and Go's `golang.org/x/net/http2` refuse streams
  over their limits. An admitted stream takes its request slot at that point,
  so streams whose HEADERS arrive together take free slots in order and one
  free slot admits exactly one of them. A slot taken this way is released if
  the peer resets the stream before its handler starts; that stream is then
  neither processed nor counted as a refusal. The server still
  decodes a refused stream's header block and ignores its later frames, and
  the connection returns credit for any DATA the client already sent, so the
  connection and its other streams see no error. Metrics and traces record a
  refusal for full host admission or an abort once as `admission_rejected`,
  without an HTTP status; its delivery completes once the reset is written. A
  stream over the connection's limit is refused the same way and is not
  observed. A stream refused for full host admission counts toward that limit
  until its reset is written, so a client that ignores the limit cannot keep
  more observed refusals waiting on one connection than the limit allows.
- Since 0.3.0, `request_body_timeout` bounds how long a handler waits for
  request body bytes on an admitted HTTP/2 stream, like nginx's
  `client_body_timeout`. Each wait starts again when body bytes arrive; empty or
  padding-only DATA frames do not count. When a wait exceeds it, the server
  resets the stream with `RST_STREAM(CANCEL)`, cancels the call's Context, the
  handler's read fails, and the stream's admission slot is released. The call
  finishes `canceled` and is not reported to `on_error`. Client-streaming and
  bidi RPCs are exempt, since they may idle between messages; keepalive and
  deadlines bound them. The value is finite positive seconds; nil turns the bound off.
  Raise it if clients pause for longer than 60 seconds during an upload. Since
  0.5.9 it also bounds these waits on [Falcon's
  HTTP/1.1](https://github.com/jimeh/connectrpc-ruby/blob/main/gems/connectrpc-falcon/README.md#request-body-timeout-on-http11).
- Since 0.5.9, `request_body_deadline` bounds the whole request body, like Go's
  `ReadTimeout`. It is off by default. `request_body_timeout` bounds each wait
  for bytes, so a client that sends one byte within every wait can hold an
  admission slot for as long as it likes; `request_body_deadline` ends that body
  a fixed time after its request's headers arrived. Set it on a server that
  untrusted clients reach directly, for example to 30 seconds, and allow for the
  slowest legitimate upload. A body that is still incomplete then ends as with
  `request_body_timeout`, which can still end it earlier: `RST_STREAM(CANCEL)`,
  a cancelled Context, failed reads and a `canceled` call. It does so whether or
  not the application is reading. A body that ended in time is left alone,
  however long its handler runs, and so is one that the application closed.
  Client-streaming and bidi RPCs are exempt, so clients of such RPCs can still
  hold slots. A handler or fallback that ignores the cancellation also keeps its
  slot until it returns. The value is finite positive seconds; nil turns the
  bound off.
- Since 0.3.0, `response_body_timeout` bounds each wait of a response body on an
  admitted HTTP/2 stream for flow-control credit, like nginx's `send_timeout`.
  A wait starts when the stream's or the connection's window is used up.
  A WINDOW_UPDATE does not restart the wait if the stream still lacks credit
  or a sibling spends the credit before this stream can send DATA. If credit
  is available at the deadline, the stream can keep waiting for the frame
  guard. If credit is exhausted at the deadline, even while the stream waits
  for the guard, the server resets the stream with `RST_STREAM(CANCEL)`.
  The call finishes as not delivered, and the stream's admission slot is
  released. The connection and its other streams continue. Unary and
  client-streaming RPCs and fallback responses are bounded.
  Server-streaming and bidi RPCs are exempt, since their
  consumers may apply backpressure for as long as they need. The value is
  finite positive seconds; nil turns the bound off. Since 0.5.10 it also bounds
  waiting writes on [Falcon's
  HTTP/1.1](https://github.com/jimeh/connectrpc-ruby/blob/main/gems/connectrpc-falcon/README.md#response-write-timeout-on-http11).
- Since 0.3.0, `frame_write_timeout` bounds each frame write on an HTTP/2
  connection, once it holds the connection's frame guard. The default is 60
  seconds, independent of keepalive. This covers response HEADERS, DATA,
  trailers and END_STREAM, resets and control frames, for every RPC shape and
  whatever `response_body_timeout` is. A peer that stops reading its socket
  fills the server's send buffer and stalls the write; the connection is then
  aborted raw socket first, which cancels its handlers and releases all of its
  slots. The bound applies to each frame or header block, not to a whole
  response. A write finishes when the kernel accepts its bytes. Once the
  socket's send buffer is full, the kernel accepts more only after the peer has
  drained a large part of it: about 950 KB on Linux with the default 4 MiB
  maximum. On Linux 4.6 and later, a write still blocked when its bound ends
  gets another bound if the socket's `TCP_INFO` shows that the peer acknowledged
  new data since the previous check while unsent data was queued. Progress means
  new TCP acknowledgements, which a peer sends once its application frees enough
  of its receive buffer for the window to open; reading a few bytes at a time
  may not open it. A peer whose acknowledgements keep advancing, however slowly,
  therefore stays connected. A peer that stops is aborted between one and two
  bounds after the later of its last progress and the blocked write's start.
  This is the idea behind grpc-go's `TCP_USER_TIMEOUT`, which any progress
  resets, checked once per bound. On other platforms, older Linux kernels and
  sockets without `TCP_INFO`, such as UNIX sockets, each write keeps a fixed
  deadline, so a peer that keeps reading, but too slowly to drain that much
  within the bound, is also aborted. Raise `frame_write_timeout` there for
  clients that read large responses over slow links. Control frames queued
  behind a stalled write, such as the ACKs of a client's BDP or keepalive PINGs
  or a drain's GOAWAY and PING, wait for that write's bound, including its
  renewals, instead of failing the connection at the keepalive `timeout` first,
  and their deadlines count again once it finishes. A control frame can
  therefore wait for several frame writes in turn, each within its own bound,
  while the peer keeps reading. nil turns the bound off; a control frame queued
  behind a stalled write then still ends the connection after the keepalive
  `timeout`, or 20 seconds without keepalive. Otherwise the value is finite
  positive seconds. Application work under the guard, such as closing a HEAD
  response's body, does not count as a frame write. Since 0.5.10 it also bounds
  every waiting write on [Falcon's
  HTTP/1.1](https://github.com/jimeh/connectrpc-ruby/blob/main/gems/connectrpc-falcon/README.md#response-write-timeout-on-http11).

These two response bounds go beyond grpc-go and Go's `golang.org/x/net/http2`,
which have no equivalent. grpc-go waits for flow-control credit without a bound
and leaves dead peers to keepalive and `TCP_USER_TIMEOUT`; x/net/http2 also has
no credit bound, and its `WriteByteTimeout` is off by default. This package has
them because it owns its HTTP/2 server layer on top of async-http, where a frame
write that defers cancellation can only be ended by failing its connection, and
because a stuck connection costs more in a Ruby process. One process serves all
of a worker's connections within a fixed `max_requests`, so slots, fibers and
buffered bodies that a non-reading peer holds come out of the capacity every
other client shares. Both defaults are a generous 60 seconds so that slow but
live peers are rarely cut off, and nil turns either bound off.

These limits do not bound every way to hold a slot:

- Idle client-streaming and bidi calls have no idle bound by design, as in
  grpc-go and connect-go, because a bound would end legitimate long-lived
  streams such as subscriptions. A call deadline, `max_connection_age` with
  `max_connection_age_grace` (both off by default) or `close` ends them.
  Keepalive only proves that the peer still answers, and
  `max_concurrent_streams` limits how many streams a connection has, not how
  long they last, so by default a responsive peer can hold these slots
  indefinitely.
- Server-streaming and bidi responses may wait for flow-control credit
  indefinitely. A peer that keeps reading frames such as PINGs but never
  grants the stream window holds its slot until a call deadline,
  `max_connection_age` with `max_connection_age_grace`, or `close` ends the
  call. Keepalive does not, because the peer keeps answering PINGs. A peer that
  stops reading its socket altogether hits the frame write bound instead.
- A peer that grants a little credit just within each `response_body_timeout`
  keeps a bounded stream, since each grant starts a new wait, as with nginx's
  `send_timeout`. A call deadline, `max_connection_age` with
  `max_connection_age_grace`, or `close` ends it.

### Header list limit

Since 0.5.7, each HTTP/2 connection advertises `max_header_list_size:`
(default 65,536, an integer from 1 to 2^32-1) as its
`SETTINGS_MAX_HEADER_LIST_SIZE` and enforces it on every header block it
decodes, whether or not the client has acknowledged its SETTINGS. A list counts
each field's name and value bytes plus 32, as RFC 9113 and RFC 7541 define it.
The limit applies while the block is decoded: once a field would take the list
over the limit, that field and every later one are dropped, while the rest of
the block is still decoded so the connection's HPACK state stays in sync, as in
Go's `golang.org/x/net/http2`. A small compressed block that refers to one
large HPACK table entry thousands of times therefore never expands into
hundreds of megabytes of header values.

- A request whose list is over the limit gets an empty HTTP 431 response
  (`Request Header Fields Too Large`), as Go's `net/http` sends. It never
  reaches RPC routing, the `fallback:` or Falcon's Rack fallback, does not take
  a `max_requests` slot, and is not reported to metrics, traces or
  `on_request_rejected`. It still counts toward the connection's stream limit
  until the server has finished answering it, even when the client resets the
  stream first. The size check runs before
  [request field validation](https://github.com/jimeh/connectrpc-ruby/blob/main/docs/support.md#http2-request-fields),
  so a request whose kept pseudo-header fields are incomplete or invalid, as
  when a required one was dropped, is reset with
  `RST_STREAM(ENHANCE_YOUR_CALM)` instead.
- A gRPC or gRPC-Web request over the limit is reset with
  `RST_STREAM(ENHANCE_YOUR_CALM)`, which gRPC clients report as
  `resource_exhausted`. That is the reset an oversized gRPC field block
  already gets. The block's first `content-type` decides, even when it was
  among the dropped fields.
- Request trailers over the limit reset the stream with
  `RST_STREAM(ENHANCE_YOUR_CALM)`.
- A HEADERS or CONTINUATION fragment larger than twice the unused part of the
  limit plus the whole limit fails the connection with
  `GOAWAY(PROTOCOL_ERROR)`. This follows the guard `golang.org/x/net/http2`
  added for CVE-2023-45288, which allows twice the remaining header budget
  plus a trailer budget. The server keeps no separate trailer accounting, so
  its trailer budget is the whole limit. Once a list is over the limit, both
  budgets are 0 and any later fragment of the block fails the connection.
- Oversized, truncated or misplaced HPACK input fails the connection with
  `GOAWAY(COMPRESSION_ERROR)`. As x/net/http2's decoder does, the server
  rejects an integer with more than nine continuation bytes and a string
  literal longer than `max_header_list_size:` bytes, whether encoded or after
  Huffman decoding. It also rejects an integer above 2^32-1, which no valid
  index, length or table size reaches, and a block that ends inside an
  integer or before a string literal. Following RFC 7541 section 4.2, it
  rejects a dynamic table size update after a field, and more than the two an
  encoder may send at the start of a block.

Decoding past the limit therefore reaches at most the end of the fragment
being decoded, 16 KiB with this server's frame size, plus one field that
crosses out of it, whose name and value literals are each at most
`max_header_list_size:` bytes.

The default is stricter than Go's `net/http`, about 1 MiB, and grpc-go 1.85,
16 MiB, and looser than the grpc gem (C-core), 8 KiB soft and 16 KiB hard.
64 KiB matches core's gRPC field limit and keeps the cost of decoding a block
small: Ruby decodes each field separately on the reactor that serves every
connection of the process, so a large list delays all of them. Raise it for
Connect and fallback clients that send larger headers. gRPC and gRPC-Web
requests stay bound by core's 64 KiB gRPC field limit, so a larger setting
does not admit larger gRPC headers or trailers.

### Reader fairness

One reactor thread serves every connection of a Host, or of a Falcon worker.
Since 0.5.7, each HTTP/2 connection's reader yields to the reactor after it has
read and applied 32 frames, or about 1 ms after its last yield, whichever comes
first. A header block counts as one frame with its CONTINUATION frames, and the
time includes every socket read, so a frame split into many small TLS records
still counts in full. Before, a reader whose input stayed ready never yielded
between frames, so a client that kept it full, for example with PRIORITY
frames, a rapid reset (CVE-2023-44487) or large header blocks, stalled every
other connection and handler. The yield falls between complete frames, never
inside one, and neither bound is an option. A draining connection that discards
unread input yields on the same budget, counting each socket read. Go servers
need no such rule, since each connection has its own goroutine.

io-stream flushes buffered output before every socket read, and that flush
waits for a response write blocked on a full socket. A reader that yields lets
such a write start before its next read, so the server reader skips that flush
and does not wait behind the write: it still reads the peer's resets and window
updates. Every HTTP/2 frame write flushes its own output.

The yield keeps other connections served, but one frame still runs to
completion, so a single expensive header block delays the reactor for as long
as it takes to apply. The yield does not limit how much CPU a flooding
connection takes or how many reset requests reach dispatch. A client
`Transport` connection's reader has no such periodic yield, and its reads still
flush first.

### Accept errors

Since 0.3.0, accept errors that come from exhausted resources never stop a
listener on their own, as in Go's `net/http` `Server.Serve` and grpc-go:

- `EMFILE`, `ENFILE`, `ENOBUFS` and `ENOMEM` retry indefinitely with a
  cooperative delay that starts at 5 ms, doubles and is capped at 1 second.
  Each delay writes one warning, such as
  `ConnectRPC accept error: Errno::EMFILE; retrying in 0.005s`, so a sustained
  failure writes about one line per second per listener. A successful raw
  accept resets that listener's delay.
- `ECONNABORTED` and `EINTR` retry at once, after one turn of the scheduler so
  that a stream of them cannot starve established connections or `close`. They
  do not affect the delay.

Admitted RPCs and other listeners keep running during a delay, and `close`
ends it. Other accept errors and unexpected listener errors are terminal, as
described below. No RPC is replayed and no retry policy knobs are exposed.

### Waiting for the Host

Before start it raises `LifecycleError`, unless the Host was already closed.
Ordinary shutdown returns nil after all listener tasks stop and their listening
sockets close; session retirement may still be running. External
`close(grace:)` callers await the session's boolean drain outcome;
resource-owned calls can return nil while shutdown is pending, as described in
[Close results](#close-results). Terminal listener
failure instead makes `wait` raise the identical original exception once
cooperative session abort, listener joins and the rest of the cleanup in its
stored private exit task have completed. A failure in that cleanup is written
as a warning and never replaces the cause, as described in
[Terminal failure and startup](#terminal-failure-and-startup).
Repeated/concurrent waits share that outcome; cancelling a waiter does not
close the Host. Since 0.3.0 a waiter that is cancelled, times out or is
otherwise interrupted while it waits for that cleanup gets its exception at
once, and the exit task finishes cleanup on its own; a later `wait` raises the
cause once it has. Like other lifecycle operations, `wait`
requires the owning reactor and thread.

### Terminal failure and startup

The first terminal listener cause stops every listener and forces raw-first
session abort with zero drain time, then cooperative cancellation and joins.
Server abort has no cleanup deadline and cannot forcibly interrupt nonyielding
or cancellation-resistant application code. The stored exit task runs outside
the session lifetime under the application owner and survives ordinary owner
cancellation; `wait` reports the cause once that cleanup has completed.
Ordinary owner cancellation stops accepting and resolves ordinary waits once
every listener has stopped, while session retirement may still be running.
`close` retains its drain result and does not raise the stored listener cause.
Since 0.3.0 listener shutdown cancels and joins every accept loop before it
closes each listening socket once, so no accept loop is still waiting on a
socket as it closes, and concurrent shutdown steps run one at a time. Before
0.3.0 the Host closed the sockets first.

If the session abort or a listener close fails, the exit task still cancels
and joins every listener, attempts every listener close once, and resolves
completion. A listener whose close failed may stay open, and a listener whose
cancel failed is not joined and keeps its socket open. Each failure is
written as a warning that names only its class, such as
`ConnectRPC teardown error: Errno::EBADF`, and never replaces the outcome:
`start` raises the startup error or listener cause, and after a terminal
listener failure `wait` raises that cause; after a startup error with no
listener cause, it returns nil.

Since 0.3.0 a `start` or `wait` caller that is cancelled, times out or is
otherwise interrupted during that cleanup gets its exception at once, and the
exit task finishes cleanup on its own. A starter's own interruption wins over
a recorded listener cause, which a later `wait` still raises once cleanup has
finished. Before 0.3.0 such a caller was kept until the exit task finished, and
`start` then raised the startup error or listener cause instead.

A terminal cause already observed during startup is raised by `start` after
cleanup; bind/initial setup errors remain synchronous and subsequent `wait`
returns nil. The Host cannot restart after close or failure.

- Caller-context validation, including the TLS provider and `on_tls_error`
  recursion guard, runs in the calling task before startup cleanup: a recursive
  initial `start` raises `LifecycleError` without creating the exit task or
  aborting the outer startup.
- An overlapping `start` from another task while startup is still in progress
  raises `LifecycleError` before binding, so it cannot leak a second listener
  set, reset startup state or abort the first start.
- Startup failure uses that same exit task. An uninterrupted `start` raises
  its first setup error, or an already recorded terminal cause, once that task
  finishes.
- When an independent ordinary close already owns shutdown, startup exit stops
  only listeners and late acquisitions. It preserves that close's admitted
  RPCs, original grace and outcome without awaiting its peer drain.

When binding one of several resolved addresses fails, `start` closes the
listeners it already bound and raises the bind error.

### Server keepalive

`keepalive:` takes a `ServerKeepalive` and follows grpc-go's server keepalive.
The default is `ServerKeepalive.new`; nil turns off server PINGs, PING
enforcement and the age limit:

```ruby
keepalive = ConnectRPC::Async::ServerKeepalive.new(
  time: 7200, timeout: 20, min_time: 5, permit_without_calls: true,
  max_connection_age: 1800, max_connection_age_grace: 30
)
host = ConnectRPC::Async::Host.new(server: server, keepalive: keepalive)
```

All values are finite seconds. `time`, `min_time` and `max_connection_age` are
positive or nil, `timeout` is positive, and `max_connection_age_grace` is
nonnegative or nil and requires `max_connection_age`.

- **Server PINGs.** After `time` seconds without reading a frame, the server
  sends a PING. Without the matching ACK within `timeout`, the connection is
  aborted raw socket first and its handlers are cancelled. `time: nil` turns
  them off.
- **PING enforcement.** A client PING less than `min_time` after the previous
  one is a strike. Without open streams and unless `permit_without_calls`, any
  PING within 2 hours of the previous one is. A server HEADERS or DATA write
  forgives the next PING and clears the strikes, and the first PING never
  strikes. The third strike gets GOAWAY `ENHANCE_YOUR_CALM` with debug data
  `too_many_pings`, naming the highest stream already received. The connection
  then half-closes, waits up to 1 second for EOF and closes; streams in progress
  are not waited for. `min_time: nil` turns enforcement off. The defaults accept
  every grpc-go client configuration and still stop floods. grpc-go clients ping
  at most every 10 seconds, and the 5-second `min_time` leaves room for network
  jitter, which an idle connection would otherwise accumulate as strikes. This
  matches the server in grpc-go's keepalive example. grpc-go's own server
  default, 5 minutes and no PINGs without calls, is stricter.
- **BDP PINGs.** A client with dynamic receive windows, such as grpc-go's
  default client or this package's `Transport`, sends a BDP PING only after
  reading DATA the server wrote, so the forgiveness from that write covers it.
  Since 0.3.0 the server forgives just before it encodes the HEADERS or DATA
  frame, inside the connection's write lock, as grpc-go does, so a PING that
  the client sends as soon as it reads the frame cannot arrive first. A write
  forgives one PING, whatever its payload, so a client keepalive PING can use
  the forgiveness a BDP PING would have needed. Three strikes need three
  unforgiven PINGs in a row, and any forgiven PING clears them, so this ends a
  connection only when keepalive PINGs fall between every server write and
  BDP PING three times in a row, which needs a keepalive `time` below the
  round-trip time. grpc-go servers and clients behave the same way. The
  host's own BDP PINGs, described under
  [Flow-control windows](#flow-control-windows), go to clients; grpc-go clients
  answer server PINGs without policing them.
- **Connection age.** After `max_connection_age` seconds, +/-10% jitter, the
  connection drains gracefully. `max_connection_age_grace` seconds after age
  expiry, whatever the drain's progress, it is aborted; nil waits indefinitely.
- **Control frames.** Every HTTP/2 connection writes its GOAWAYs, drain PINGs,
  stream resets and, since 0.3.0, its BDP PINGs and receive window growth
  frames, and with keepalive its PING ACKs too, through a per-connection
  control writer, so the reader never blocks writing those replies. A GOAWAY
  that answers a connection error the reader finds, such as an oversized header
  fragment, is the exception: the reader writes it itself, and the connection
  then closes. A client connection's reader can still stall at its next buffer
  refill, which flushes pending output, behind an outbound write that does not
  finish; since 0.5.7 a server reader refills without flushing (see
  [Reader fairness](#reader-fairness)). Each control
  frame must be written within `timeout` seconds of being queued, including any
  wait behind another stream's stuck frame, and its own write within 100 ms;
  otherwise the connection is aborted. Since 0.3.0, a stuck
  frame write that `frame_write_timeout` bounds is the exception: control frames
  waiting behind it wait for its bound, and their deadlines count again from
  when it finishes. At most 1024 control frames wait; a peer that outruns the
  writer, such as a PING flood with `min_time: nil`, fails the connection.
  Each refused stream queues one reset there. A compliant client counts a
  stream as open until its reset arrives, so it can reach that cap with
  refused streams only when the connection's stream limit is above about
  1,000.
  Server PINGs, age grace and close also bound a stuck connection. The
  `too_many_pings` GOAWAY is stricter: it must be written within 100 ms of the
  third strike, or the connection is aborted. Without keepalive, the reader
  answers client PINGs itself, and control frames use the 20-second default
  `timeout`.
- **Frame writes.** Since 0.3.0, frame writes have their own bound,
  `frame_write_timeout:` on the host, independent of `timeout`; see [Stream
  admission](#stream-admission).

Idle and age expiry, session `close` and `drain_tls` drain a connection in
three steps, as grpc-go does:

1. A GOAWAY with last stream 2^31-1 and debug data `max_idle`, `max_age`,
   `graceful_stop` (close) or `tls_rotation` (`drain_tls`), followed by a PING.
   Requests keep dispatching normally.
2. When that PING's ACK arrives, or after 5 seconds, the highest stream received
   becomes the cutoff and a second GOAWAY names it. A stream the client opens
   after the cutoff is still decoded, including HPACK, CONTINUATION and
   connection flow control, but is reset with `REFUSED_STREAM` and never
   dispatched. Its siblings see no connection error.
3. When the accepted streams and their handlers finish, the server half-closes
   and discards input until EOF, for up to 1 second, then closes.

Session `close` and `drain_tls` start this drain at once on every ready HTTP/2
connection, or take over one in progress, keeping its debug data and cutoff and
never raising the cutoff. Once the cutoff GOAWAY is written, they wait for the
accepted streams, send a final GOAWAY naming the cutoff, half-close and wait for
EOF, all within their own grace. A peer that closes or resets the connection
after its streams finished, as the GOAWAY asks, counts as drained, even when a
control frame or keepalive PING write fails on the closed connection before the
server reads the close. Local work still running after delivery, such as
stream cleanup and instrumentation observers, then finishes within the grace,
and no final GOAWAY is sent. A `too_many_pings` decision keeps its own 1-second
EOF bound during a takeover. Every write in these steps follows the control
frame rules above.

Rails and Rack hosts cannot offer any of this; see
[support](https://github.com/jimeh/connectrpc-ruby/blob/main/docs/support.md#http2-keepalive-and-connection-age).

`async:interop:keepalive` checks keepalive in both directions against the
pinned grpc-go peer over h2c, TLS and mTLS. The Ruby client is checked against
grpc-go PING enforcement, both compliant and over-eager with `too_many_pings`,
and a `Transport` starting at a 64 KiB stream window downloads 3 MiB from it,
growing its window without a GOAWAY while it sends at least four BDP PINGs in
a row, each less than grpc-go's 1-second `MinTime` after the one before, which
would reach the third strike without forgiveness. grpc-go's documented client
keepalive and its BDP PINGs, again at least four in a row on one connection
within the 5-second `min_time`, are checked against the default
`ServerKeepalive`, along with a raw PING flood and an age
drain with a bidi stream in flight. During the grpc-go client's uploads the
`Host` writes its own BDP PINGs, which the client acknowledges, and grows its
stream window, never past the default 1 MiB ceiling. It belongs to `async:verify`. grpc-go clients PING at most
every 10 seconds, so the run takes about 45 seconds. `falcon:interop:grpc`
runs the age drain and the BDP case through real Falcon workers.

## Client connection management

Each H2 `Transport` owns a private connection manager on its reactor. Its policy
is on by default; these are the defaults:

```ruby
policy = ConnectRPC::Async::ConnectionPolicy.new(
  backoff: ConnectRPC::Async::Backoff.new(base: 1.0, multiplier: 1.6, jitter: 0.2, max: 30.0),
  wait_for_ready: false,
  max_pending_bytes: 16 * 1024 * 1024,
  retry_refused: true,
  max_draining: 1,
  drain_timeout: nil,
  keepalive: nil
)
transport = ConnectRPC::Async::Transport.new(origin: origin, connection_policy: policy,
                                             connection_observer: ->(event) { record(event) })
transport.connection_state # => :idle, :connecting, :ready, :transient_failure, :closing or :closed
```

Invalid values raise `ArgumentError` at construction. `wait_for_ready: true`
requires a backoff, `max_draining` is a nonnegative integer, `drain_timeout` is
nil or finite positive seconds, `keepalive` is nil or a `Keepalive`, and
`connection_policy: nil` is rejected. Each feature can be turned off:
`backoff: nil`, `max_pending_bytes: nil`, `retry_refused: false`,
`max_draining: 0`, `drain_timeout: nil` and `keepalive: nil` (the default).

### Connection attempts

- No socket opens before the first call. A connection is ready after TCP, TLS
  with hostname and ALPN `h2` verification, the client preface and the server's
  first SETTINGS frame. TCP connect alone is not readiness.
- Attempts are shared, one at a time, and run under the transport rather than
  under any RPC task or lifecycle. A call whose deadline or cancellation fires
  stops waiting without cancelling the attempt; the attempt continues until
  `connect_timeout` or `close`, and a connection that becomes ready stays for
  the next call. No attempt starts without a waiting call.
- Since 0.3.0, a proxied attempt includes the [proxy](#proxies) dial and its
  `CONNECT` exchange, so `connect_timeout` bounds them and a proxy failure is
  an ordinary failed attempt that backs off. Its `:attempt_finished` outcome
  is `:refused` when the proxy refuses the connection, `:timeout` at
  `connect_timeout` and `:other` for a proxy failure reason such as
  `proxy authentication failed`. A fail-fast call that joined the attempt
  sees that reason; a later call during the backoff sees the transient
  failure.

### Backoff and waiting calls

- After a failed attempt the manager waits
  `min(base * multiplier ** (failures - 1), max) * (1 - rand * jitter)` seconds
  before the next one. Jitter only shortens a delay, so `max` is a hard cap.
  Readiness resets `failures`; bursts of calls and idle periods do not. A timer
  that expires with no waiting call starts nothing and the state returns to
  `idle`. GOAWAY is not a failure.
- Calls are fail-fast by default. A call fails with `unavailable` when an
  attempt it joined fails and no usable connection exists; otherwise it keeps
  waiting for capacity. A call whose attempt succeeded can still join a later
  one, for example after another call took the new capacity. Calls arriving
  while the timer runs fail at once unless a usable connection exists. With
  `wait_for_ready: true`, calls keep waiting through backoff and later attempts
  until their own deadline, cancellation or `close`.
- `backoff: nil` removes the timer and the `transient_failure` state. A failed
  attempt fails every call that joined it, and the next call dials at once.

### Connections and admission

- `connection_limit` counts open connections outside the draining set, reusable
  or not, plus the attempt in progress and any connection removed from
  accounting whose socket is not yet closed. A call reuses the first connection
  with spare stream capacity, which is the peer's
  `SETTINGS_MAX_CONCURRENT_STREAMS`, and opens another only when none has
  capacity and a slot is free. A peer raising that limit wakes waiting calls;
  lowering it never revokes a stream already acquired. While any connection is
  usable the state stays `ready`, even if an extra attempt failed and is backing
  off. Extra connections add capacity, not load spreading.
- Every call and stream takes one of `max_requests`. `Transport#call` (Connect
  unary) also reserves its encoded request bytes from `max_pending_bytes`: the
  POST body, or the request target for GET. Native gRPC unary and all streams
  reserve no bytes. A full count or byte budget, or a single call larger than
  the budget, fails immediately with `unavailable`. `max_pending_bytes: nil`
  admits by count only. Reservations last until the call's terminal outcome.

### GOAWAY and draining connections

- A connection that receives GOAWAY or dies takes no new streams and counts as
  `draining` in observer events. After a graceful GOAWAY (`NO_ERROR`) with
  streams still open, the connection joins the draining set while it has fewer
  than `max_draining` members. It then leaves the `connection_limit` cap, so a
  waiting call can open a replacement while it drains; GOAWAY alone never
  dials, and replacement is not a failure for backoff. Otherwise it keeps its
  slot until its streams finish, and joins the set when a member retires. The
  client never has more than `connection_limit + max_draining` live sockets.
  A retiring connection's socket is shut down at once and stops counting; its
  descriptor closes once the connection's tasks finish, which can include a
  call that is resending on a replacement connection.
- `drain_timeout` closes any graceful GOAWAY connection, in the set or not,
  that still has streams after that many seconds; those streams fail with
  `unavailable` and are not resent. `close` cancels drain timers, and its own
  grace bounds the drain.
- An error GOAWAY or a dead connection fails its remaining streams at once. A
  connection that dies or receives GOAWAY while idle closes and republishes the
  state immediately.

### Reroutes and the refused-stream retry

- A call whose connection became unusable after acquisition but before any
  stream ID was allocated or request byte written returns to acquisition with
  its existing admission. This reroute is not a replay.
- There are no other retries, with one exception: with `retry_refused: true`, a
  Connect unary call through `Transport#call` (POST or GET) is sent once more
  when waiting for its response headers raises
  `Protocol::HTTP::RefusedError` and no response HEADERS, not even 1xx, arrived.
  The pinned protocol-http2 raises it only for streams the server provably never
  processed: `RST_STREAM(REFUSED_STREAM)` and streams above a GOAWAY's last
  stream id (RFC 9113 sections 6.8 and 8.7). The resend first retires the
  refused stream's output within the [cleanup allowance](#cleanup-allowance), then goes back
  through ordinary acquisition with the same admission and deadline, so it may
  reuse a healthy connection or wait for capacity. A second refusal, or a
  refused output frame that stays stuck, fails the call with `unavailable`. Any
  other reset of the resent call raises [its own code](#connect-stream-resets).
- While the client is still writing the request head, response HEADERS on
  the same stream after `RST_STREAM(REFUSED_STREAM)` or a GOAWAY with a
  lower last stream ID contradict the refusal. The client discards those
  HEADERS and returns `unavailable` without resending the POST or GET.
- A GOAWAY can refuse a stream while its request head is still being written,
  as when the socket is full. When that leaves the connection with no stream,
  the connection retires only once the head write returns, within the
  [cleanup allowance](#cleanup-allowance), so the call still sees the refusal.
  A reset of the stream that arrived before that GOAWAY decides the call
  instead, as it does after the head.
  A head write that fails after that GOAWAY abandons the rest of the head,
  because the refusal already proves the server never processed the stream. A
  head that stays stuck past the allowance fails the connection raw-first, and
  the call fails with `unavailable` without a resend.
- A graceful GOAWAY can also finish draining while the client is writing
  an accepted request head or its final DATA. If the response completed
  during that write, or a reset ended the stream during the head, the reader
  gives the writer the same cleanup allowance. This wait does not authorize
  a retry or excuse a failed head write.
- Native gRPC unary calls and all streams are never resent. Otherwise, once
  request HEADERS start, a failed call is never resent; only a separate later
  call reconnects.
- A refused call that is not resent, such as a client or bidi stream, fails
  with `unavailable` and the `Protocol::HTTP::RefusedError` as its `cause`,
  whether its next write or its read meets the refusal first, and also when a
  GOAWAY refused it during its request head. The cause alone does not prove
  the server never processed the call: the pinned async-http also reports a
  failed request HEADERS write as `RefusedError`. On native gRPC, a
  `RST_STREAM(REFUSED_STREAM)` keeps gRPC's own `unavailable` status, `HTTP/2
  stream reset`, without a cause.

### Keepalive

Keepalive is off by default. Turn it on to detect half-open connections, for
example behind a NAT or L4 load balancer that silently drops idle flows:

```ruby
keepalive = ConnectRPC::Keepalive.new(time: 300, timeout: 20, permit_without_calls: false)
policy = ConnectRPC::Async::ConnectionPolicy.new(keepalive: keepalive)
```

Since 0.3.0, `Keepalive` is core's `ConnectRPC::Keepalive`, loaded by
`require "connectrpc"`, so connectrpc-hyper's transport takes the same value.
`ConnectRPC::Async::Keepalive` remains an alias for the same class, so existing
code and `ConnectionPolicy` checks are unchanged. `ServerKeepalive` stays in
this package. `time` and `timeout` are finite positive seconds; `timeout`
defaults to 20 and `permit_without_calls` to false. `time: 300` respects grpc-go's default server
enforcement (PINGs at least 5 minutes apart, none without calls), so grpc-go
servers do not answer it with `too_many_pings`.

- After `time` seconds without reading any frame, the connection sends a PING.
  Only the ACK carrying that PING's payload proves the peer alive; other frames
  only postpone the next PING, so a peer that writes but never reads cannot
  pass. Without the matching ACK within `timeout`, counted from before the PING
  competes for the connection's write lock, the connection retires raw socket
  first, exactly like a dead connection. Its calls and streams fail with
  `unavailable` and are never resent; the next call reconnects.
- A connection is monitored while it has open streams, frames being written or
  waiting to be written, or stream output still finishing a frame. Otherwise it
  stays quiet until a stream opens, unless `permit_without_calls: true`, which
  also pings idle connections. A connection draining after GOAWAY keeps being
  monitored while work remains.
- A peer GOAWAY with `ENHANCE_YOUR_CALM` and debug data `too_many_pings` sets
  the interval for later connections to at least twice that connection's
  `time`, as grpc-go does. The existing connection is not changed.
- Keepalive runs on the owner reactor, also for `ThreadedTransport`, so it keeps
  running after the calling thread's call returns. `close` stops it before
  waiting for calls; it never delays a graceful drain.
- Since 0.3.0, a connection with dynamic receive windows also sends BDP PINGs
  while response DATA arrives, at most one per round trip; see
  [Flow-control windows](#flow-control-windows). They carry grpc-go's BDP
  payload, so their ACKs never count for a keepalive PING, and like any frame
  read the ACKs postpone the next one. Each follows DATA from the server, so
  grpc-go's enforcement forgives it; `async:interop:keepalive` checks this
  against grpc-go's enforcing server.

### Observing connections

- `connection_observer` receives frozen `ConnectionEvent` values with `type`
  (`:state_changed`, `:attempt_finished`, `:admission_rejected`,
  `:connection_closed`, or `:counts_changed` since 0.3.0), `state`,
  `previous_state`, `outcome`, `duration` in monotonic seconds, and the counts
  `active`, `draining`, `pending_calls` and `pending_bytes`. An
  `:attempt_finished` outcome is `:ready`, `:refused`, `:timeout`, `:tls`,
  `:protocol`, `:closed` or `:other`. Observers that switch on `type` should
  ignore types they do not know.
- Every event carries the counts at the time it was published. `active` counts
  accounted connections that accept new calls. `draining` counts accounted
  connections that no longer accept new calls (after a GOAWAY, or failed or
  aborted while their calls unwind) until their last call ends. Neither counts
  a removed socket that is still closing. `pending_calls` counts calls waiting
  to acquire a connection, and `pending_bytes` the request bytes reserved by
  admitted calls.
- Since 0.3.0, `:counts_changed` is emitted when `active`, `draining` or
  `pending_calls` differs from the last published event's counts without another
  event reporting it: a call starts or stops waiting, or a connection drains or
  is removed. A call that finds spare capacity emits nothing. `pending_bytes`
  changes with every call and never triggers it. After transport close and its
  cleanup, the last event carries zero `active`, `draining` and `pending_calls`;
  a connection whose call is still unwinding at close publishes its removal when
  the call ends. A `ThreadedTransport` owner publishes from its reactor, so a
  stalled owner publishes nothing until it runs again; a replacement owner
  starts from zero counts.
- `:connection_closed` is emitted exactly once when a ready connection leaves
  the manager, which for a connection with calls in progress is when its last
  call ends. Its `outcome` is the first recorded reason: `:keepalive_timeout`,
  `:drain_timeout`, `:goaway` (the peer's GOAWAY ended it, gracefully or with an
  error) or `:closed` (EOF, a protocol or I/O error, or a local abort). Its
  `duration` is nil. Transport `close` emits none for the connections it
  closes. Metrics observers read only its counts. Events carry
  no addresses, certificates, payloads, URLs or exception text. The observer
  runs synchronously on the owner reactor after the manager's bookkeeping and
  must return quickly. Its `StandardError`s are ignored. Calling `call`,
  `open_stream`, `open_grpc_stream` or `close` from the observer raises;
  `connection_state` and `inspect` remain available.
- `connection_state` is a published observation, not a promise that the next
  call succeeds. `close` additionally stops admission, fails waiting calls with
  `unavailable`, and cancels the backoff timer and any attempt, raw socket
  first.
- Since 0.5.1, `HTTP1Transport` takes the same `connection_observer` and
  publishes the same events from its owner reactor, so
  `ConnectRPC::Metrics::ConnectionObserver` records it unchanged. An
  `HTTP1Transport` connection serves one call at a time, so it counts in
  `active` while open and not retiring, whether leased or idle; it counts in
  `draining` while retiring, until its tasks join. A connection that a
  finished call's cleanup finds not reusable, such as after a
  `Connection: close` response, counts in `draining` from when that cleanup
  retires it until its removal. The transport publishes that count, unless
  another delivery is running then, which may report only the removal.
  `pending_calls` counts calls waiting for a lease or for their own dial, and
  `pending_bytes` is always 0.
  Each dial is one attempt: a verdict publishes `:attempt_finished`, while a dial
  that its call, deadline or `close` ended first publishes none and does not
  change the last verdict. Its `:connection_closed` outcome is always
  `:closed`. The transport has no idle reader, so an idle connection that the
  server closed stays counted until a call finds it closed. State is `ready`
  with an `active` connection, else `connecting` while a dial is open, else
  `transient_failure` if the last verdict failed, else `idle`: it leaves
  `transient_failure` when the next dial starts, not when a backoff window
  ends. `HTTP1Transport` has no `connection_state` reader. While one delivery
  runs, others are queued for it; an observer that stalls past 1024 queued
  attempt, admission and close events drops the newer ones, and the last
  delivered state and counts still match the transport once it returns. As on
  the H2 transports, its observer's `StandardError`s, including an
  `Async::TimeoutError`, are ignored. Deliveries run synchronously on the
  owner reactor, in a task of the call or `close` that publishes, or of the
  transport's abort when its owner exits, and a running delivery also
  delivers what other calls changed meanwhile. Observer time reduces the
  remaining deadline of the call that is delivering. During `close`, the
  opening delivery uses part of the grace period, and later deliveries can
  extend `close` beyond it. An interrupted delivery, such as one whose call
  was cancelled, may already have reached the observer, so the next delivery
  repeats the current state or counts even when they have not changed since
  the last completed one, but not an interrupted attempt, admission or close
  event. A repeated state names the interrupted state as its `previous_state`,
  and if the observer already recorded it, adds one to
  `client_connection_state_changes_total`.

## ThreadedTransport behavior

This section covers how `ThreadedTransport` runs its owner thread, admits,
bounds and interrupts calls, streams, closes and behaves under CPU load; the
[Ordinary threads](#ordinary-threads) example does not need it.

### The owner thread

- The first call in a process starts one owner thread, named
  `connectrpc-async HOST:PORT`, that runs an Async reactor and an H2
  `Transport`. Calls from every thread multiplex over its connections. Core
  encodes and decodes on the caller thread; only frozen bytes and headers cross
  to the owner. The owner thread does not keep the process alive and there is no
  `at_exit` hook: process exit aborts its sockets raw-first, so call `close` from
  your server's shutdown hook for a graceful drain.
- After fork, the child's first call builds its own owner thread and
  connection; it never writes to or closes the parent's. The compiled TLS
  snapshot is reused. A transport closed before fork stays closed; `close` in a
  child closes only the child's owner.
- If the owner thread dies, pending callers get `unavailable`, the observer sees
  the inner transport close, and the next call starts a new owner.
- `call`, the stream methods, exchange operations and `close` from the owner
  thread, such as from a `connection_observer`, raise `LifecycleError`.

### Admission, deadlines and interrupts

- `max_requests` and `max_pending_bytes` count a call until both the owner has
  its outcome and the caller has taken it or left. Interrupted callers whose
  streams are still cleaning up, and completed replies not yet taken, stay
  within the bound. Full admission fails with `unavailable` and emits
  `:admission_rejected` on the owner thread.
- A finite deadline also bounds the caller's wait: if the owner is stalled, for
  example by native code, the caller fails with `deadline_exceeded` after the
  deadline plus the 1-second [cleanup allowance](#cleanup-allowance) and the call is cancelled once the
  owner resumes. A nil deadline waits for the reply, its cancellation token or
  an interruption. `Timeout` and `Thread#raise` cancel the call's stream (the
  server sees `RST_STREAM(CANCEL)`) and their exception reaches the caller
  unchanged. `Thread#kill` cancels the stream the same way and raises nothing.
  Either way the call's admission is released once the owner finishes the
  stream, and siblings and the connection survive. Core may still report an
  already accepted cancellation or deadline instead, as with every transport.
- On an ordinary thread, the waits in `call` and `close` accept `Timeout`,
  `Thread#raise` and `Thread#kill` even inside an enclosing
  `Thread.handle_interrupt(... => :never)` region, because Ruby cannot read the
  caller's mask. Core NetHTTP defers those interrupts inside such a region.
- Inside a reactor, `Thread#raise` and `Thread#kill` from another thread are
  not supported; see [Interrupts inside a reactor](#interrupts-inside-a-reactor).
  There, Async task cancellation and `with_timeout` end a call's or stream
  operation's wait, reset its stream with `RST_STREAM(CANCEL)` and release its
  admission once the owner finishes the stream, as `Timeout` does on a thread.
  Since 0.3.0, the transport neither defers interrupts around such a caller's
  bookkeeping nor reopens them around its waits and stream blocks, so an
  enclosing `Thread.handle_interrupt` region of the application applies
  throughout. A `close` cancelled before the owner accepts it leaves the
  transport open; one cancelled later ends only its own wait while the owner
  drains.

### Streams from ordinary threads

A stream's block runs on the caller's thread, so core's stream session keeps
its thread affinity and no application code moves to the owner thread. The
owner runs the real H2 exchange. The block receives a private exchange proxy;
each `response_head`, `read`, `write`, `close_send`, `finish` and, for gRPC,
`response_trailers` posts one command to the owner and waits for its result.

- `open_stream` and `open_grpc_stream` wait until the owner has dispatched the
  stream, so connection and dispatch failures raise before the block, as with
  `Transport`. Each stream holds one admission slot and no request bytes until
  both the owner has retired it and the caller has left.
- One operation runs at a time per stream; a concurrent one raises
  `StreamStateError`. `read(n)` returns at most `n` bytes and trailers stay
  behind response EOF. Header maps reach the caller as their own frozen copies,
  and each chunk is a new string the caller owns.
- An operation's wait is bounded by the deadline and by its own timeout, each
  plus the 1-second allowance. If the owner is stalled past that, the operation
  fails with `deadline_exceeded`, or with `unavailable` for its own timeout
  while the deadline is live, and the stream is reset when the owner resumes.
  An accepted cancellation keeps its `canceled`.
- A normal block exit waits for the owner's actual outcome, bounded only by the
  deadline as unary calls are. Since 0.3.1, once an operation's wait has
  ended past the deadline without the owner's answer, at the deadline or its
  own timeout, each plus the allowance, and the operation failed with
  `deadline_exceeded`, every other wait on the stream ends by the deadline
  plus the allowance. That includes the block exit's wait, even one already
  in progress. An operation that fails with another error, such as an
  accepted cancellation, shares nothing. A block that rescues the operation's
  `deadline_exceeded` and returns therefore adds no second allowance for a
  stalled owner, and still takes an outcome the owner has already published.
  A gRPC cleanup failure after the block returns reaches the caller as
  `unavailable`; the caller never reports success without the owner's
  outcome.
- An exception, `Timeout`, `Thread#raise`, `Thread#kill`, `break` or `throw`
  out of the block, or interrupting an operation, fires the stream's
  cancellation before the owner is told to stop. A read or write blocked on the
  wire therefore wakes and resets only that stream (`RST_STREAM(CANCEL)`);
  siblings and the connection keep working. The original exception reaches the
  caller without waiting for cleanup, and admission is released once the owner
  retires the stream. If application code rescues such an interrupt and the
  block then returns, the stream fails with `canceled`.
- Core raises a remote error, such as `not_found`, from inside the block after
  the exchange's `finish` returned. So when a `ConnectRPC::Error` leaves the
  block after a successful `finish`, the owner finishes the stream normally and the
  caller waits for its outcome, for at most the 1-second allowance and never past
  the deadline or an accepted cancellation plus the allowance. Admission is
  released before the error returns, and a late gRPC cleanup failure is
  reported to instrumentation as an aborted delivery, as with `Transport`. The
  original exception reaches the caller unchanged, even when cleanup failed.
  If the owner is stalled past the allowance, the caller fires the stream's
  cancellation and returns the error without the owner's outcome; admission is
  then released once the owner retires the stream, and its late delivery facts
  are not reported. An interrupt during the wait propagates as above. Other
  exceptions, including `Timeout::Error`, `throw`, `break` and errors before
  `finish` never wait. Core raises some errors before `finish`, such as an HTTP
  status error from a proxy or a rejected gRPC content type; their admission is
  released once the owner retires the stream, so back-to-back failures near
  `max_requests` can briefly see `unavailable`.
- `abort`, which core calls when a reader abandons the stream, only queues the
  request and never waits, so unwinding cannot block on a stalled owner. An
  explicit abandon followed by a normal return keeps its normal outcome.
- A retained exchange used after its block finished raises
  `unavailable` (`HTTP/2 exchange is retired`), including a cached
  `response_head`. An operation still waiting on another thread when the block
  finishes wakes with the stream's outcome or the same error.
- A forked child's inherited exchange raises the same error. A child that
  leaves an inherited block gets that error for a normal return, or its own
  exception, at once; it never waits on the parent's owner or touches the
  parent's stream or admission.
- On an ordinary thread, the block runs with interrupts enabled even inside an
  enclosing `Thread.handle_interrupt(... => :never)` region, extending the same
  rule for waits above to application code in the block. This is deliberate:
  the transport's own bookkeeping stays masked, so an interrupt can never skip
  the stream's cancellation or leak its admission.

### Closing

`close` stops admission at once and drains with the grace counted from the
call. Concurrent callers share the outcome; a transport that never started
returns true. If the owner is stalled past the grace plus the allowance,
`close` returns false, wakes pending callers with `unavailable` and does not
join the thread; the owner aborts when it resumes. An interrupted closer
re-raises its own exception while the others still get the outcome.

### Latency under CPU load

MRI hands the GVL to a thread waking from I/O only after the running thread's
time slice, 100 ms by default, so CPU-bound threads delay the owner thread.
Lowering `RUBY_THREAD_TIMESLICE`, for example to 10, reduces that latency.

## PerCallTransport behavior

This section covers how `PerCallTransport` runs, resends, closes and
interrupts each call; the [One-off calls](#one-off-calls) example does not
need it.

- Inside an Async task, the call runs inline on the caller's reactor, as with
  `Transport`, and starts no thread. Its connection tasks belong to a private
  task under the caller's task, which the call joins before it returns.
  Scheduler-compatible I/O yields to sibling tasks; native DNS can block the
  reactor, as for every Async client.
- Elsewhere, such as in Puma, Unicorn, Passenger, Sidekiq or `Thread.new`, the
  call runs on its own owner thread with its own reactor, as with
  `ThreadedTransport`, and joins that thread before it returns. A stream's
  block still runs on the caller's thread.
- Each call makes one setup attempt bounded by `connect_timeout`, with no
  backoff, keepalive, connection observer or byte budget, and no cap on
  concurrent calls. A failed attempt fails the call with the same `unavailable`
  reasons as `Transport`, such as `connection refused` or `TLS verification
  failed`.
- One connection per call is the ordinary case. A Connect unary call that the
  server provably never processed is resent once, as with `Transport`: a plain
  `REFUSED_STREAM` resends on the same connection, while a GOAWAY that cuts the
  call off resends on a second connection, as grpc-go's transparent retry does.
- After the exchange, the call closes its connection gracefully: GOAWAY, a
  half-close, then the peer's FIN. The wait for that FIN lasts at most one
  [cleanup allowance](#cleanup-allowance), 1 second, and with a deadline ends
  no later than one allowance before it. That leaves time for the raw close
  that follows, so core's deadline check after the transport returns does not
  turn a result that arrived in time into `deadline_exceeded`. With one
  allowance or less of the deadline left, the close is raw. A close failure
  never replaces the call's result or a stream block's own exception. The close budget is
  read from the deadline's clock in the caller's own thread or fiber. If a
  custom `Deadline` clock fails while the call computes its close budget, the
  close is raw and teardown still runs. Outside a reactor, the call keeps its
  own outcome whatever the clock raises, and interrupts from other threads
  wait until the budget is computed. Inside one, the call keeps its outcome
  when the clock raises a `StandardError` other than `Async::TimeoutError`.
  Any other exception from the clock, such as `Interrupt`, counts as an
  interrupt: it is raised after the raw close and teardown, as is an
  interrupt that lands meanwhile. One limitation inside a reactor: unless it
  is an `Async::TimeoutError`, a `StandardError` raised into the caller while
  a custom clock runs cannot be told apart from the clock's own failure, so
  the call keeps its outcome. A `with_timeout` whose custom error class does
  not inherit from `Async::TimeoutError` is one such case.
- Deadlines, `CancellationToken`s, `Timeout`, `Thread#raise` and `Thread#kill`
  behave as for `ThreadedTransport` outside a reactor, and task cancellation and
  `with_timeout` as for `Transport` inside one; an interrupted stream is reset
  with `RST_STREAM(CANCEL)`. An interrupt that lands while the call closes its
  connection is raised once that teardown has finished. Outside a reactor such
  an interrupt ends the close's own wait, and the call still joins its owner
  threads, within the close's bound, before raising it. With a deadline,
  each wait for the owner's outcome, the close included, ends at most one
  cleanup allowance (1 second) after the later of the deadline and the wait's
  start, and the close always gives the owner at least one allowance from
  its start. An owner that responds is therefore joined even when the close
  starts long after the deadline, for example after a stream block that
  kept working past it. A stream's terminal wait ends sooner once one of its
  operations has waited past the deadline without the owner's answer, and
  failed with `deadline_exceeded`: it ends by the deadline plus the
  allowance. A stalled owner, for example blocked in
  native code, holds the call one allowance past the deadline for each such
  wait: two for a unary call, or for a stream whose block ends when its
  deadline error arrives, whether the block lets that error propagate or
  rescues it and returns at once. The owner exits once it resumes. Beyond
  those bounds, an owner that has already published its outcome and is
  exiting, for example while it waits for the GVL, is still joined, which
  can take up to another allowance. With a custom `Deadline`
  clock, each wait converts the remaining time it reads when it starts to
  monotonic time, so the bounds hold against that reading rather than the
  custom clock.
- Inside a reactor, `Thread#raise` and `Thread#kill` from another thread are
  not supported, as for `Transport`; see
  [Interrupts inside a reactor](#interrupts-inside-a-reactor).
- After fork, the transport holds no inherited state; a child's calls are
  independent. A call in progress during fork stays the parent's.

Instrumentation reports `PerCallTransport` as the transport class, with the
same call facts, outcomes and completions as the other HTTP/2 clients.

## HTTP1Transport behavior

This section covers the leases, capacity, deadlines, reuse, TLS and upload
failures of `HTTP1Transport`; the [Explicit HTTP/1.1 client](#explicit-http11-client)
example does not need it.

### Leases and capacity

A lease is one operation's exclusive use of a connection. Each connection has
one lease at a time, held through setup, the upload, the full HTTP EOF and
cleanup. Pending dials and retiring connections count toward the hard cap
(`connection_limit`). Operations waiting for a lease count toward admission
(`max_requests`). With the defaults, four long streams can occupy every slot.
Configure the capacity, or give waiting operations cancellation or deadlines;
the transport does not promise fairness.

`close(grace: 5)` stops admitting new operations and drains the admitted ones,
including those still waiting for a lease. It returns false if it had to force
teardown. When the owner exits, the transport aborts the resources it owns.
Forced teardown shuts down a connection's raw TCP socket at once, and keeps
its lease and file descriptor until its tasks have joined. Admission fails with
`HTTP/1 transport admission is full` once `max_requests` operations are
admitted, and with `HTTP/1 transport admission is closed` once the transport
is closing.

The transport has no hidden thread, pipelining, replay or fallback, and it
makes one kind of resend. A server may close an idle keep-alive connection
while the next request is on its way. So a unary GET whose reused connection
closed before the final response head arrived is sent once more on another
connection, unless it was cancelled, its deadline expired or the transport
started closing. Call observers see no failure from the attempt that was
resent. POST and streams are never resent.

### Deadlines and reuse

A finite RPC deadline covers every wait, including cleanup. A nil RPC deadline
adds no watchdog, but setup still has its own combined connect timeout
(`connect_timeout`). Cancellation from another thread only signals the
reactor. A connection can be reused after a full native EOF, a successful
joined writer and successful cleanup. Any abandoned or failed exchange retires
its connection, so the transport does not reuse it. A unary response that the
server ends cleanly by closing the connection (close-delimited) is supported.
Without Content-Length, though, the client cannot detect a truncation that
still leaves an otherwise valid response. On TLS, an unexpected EOF without
close_notify remains a transport error.

### TLS

TLS offers only `http/1.1`, accepts absent or H1 ALPN, and rejects every other
negotiation before request bytes. Peer/hostname verification and mTLS remain
enabled. TCP rejects TLS options. Replace the transport to change TLS identity.

### Upload failures

Response reads are independent of a blocked upload. A complete unary non-200
response stops pending output destructively so core can validate its error;
HTTP 200 requires writer success. For streaming, `write` alone reports a writer
failure. Core may then recover a remote error through its bounded terminal-only
policy. An unreported upload-tail failure returns unavailable even if a remote
error terminal arrived, masking that error. `close_send` never raises writer
failure; `finish` requires full HTTP EOF and joined cleanup under the supplied
completion budget. A write-only caller without a deadline can still block when
a peer neither consumes nor closes. See
[streaming](https://github.com/jimeh/connectrpc-ruby/blob/main/docs/streaming.md#explicit-http11-client).

### HTTP/1.1 evidence

`async:conformance:http1` runs separate strict official 1.0.6 native H1 CLIENT
inventories: 386 identity and 352 gzip cases, including safe GET, both codecs,
TCP/TLS and client certificates. `async:interop:http1` runs independent pinned
connect-go H1-only TCP/TLS/mTLS listeners, with actual HTTP/1.1 and ALPN evidence.
Existing H2, NetHTTP and Falcon server inventories remain separate.

## Proxies

Since 0.3.0, every client transport can reach its origins through an `http://`
proxy. `Transport`, `ThreadedTransport`, `HTTP1Transport` and
`PerCallTransport` all take `proxy:`, resolved the same way.

```ruby
ConnectRPC::Async::Transport.new(origin: origin)            # proxy: :environment
ConnectRPC::Async::ThreadedTransport.new(origin: origin, proxy: "http://user:secret@proxy.internal:3128")
ConnectRPC::Async::HTTP1Transport.new(origin: origin, proxy: nil) # Always direct.
ConnectRPC::Async::PerCallTransport.new                     # proxy: :environment
```

- `proxy: :environment`, the default, reads `HTTP_PROXY`, `HTTPS_PROXY`,
  `NO_PROXY` and their lowercase forms once, at construction and on the
  constructing thread. The proxy is chosen by the scheme of the origin, or of
  each request URL for `PerCallTransport`, as NetHTTP, Go's `net/http` and
  `connectrpc-hyper` choose it: an h2c or `http://` HTTP/1 target takes
  `HTTP_PROXY`, and a TLS target takes `HTTPS_PROXY`. grpc-go instead looks
  proxies up with an `https` scheme for every target, so it would use
  `HTTPS_PROXY` for the same h2c target. In a CGI process (`REQUEST_METHOD`
  set) a set `HTTP_PROXY` fails every `http://` call instead of being
  trusted, as in NetHTTP, before `NO_PROXY`, `localhost` or loopback is
  considered. Otherwise `NO_PROXY`, `localhost` and loopback addresses connect
  directly, and values are parsed exactly as for
  [NetHTTP](https://github.com/jimeh/connectrpc-ruby/blob/main/docs/unary.md#nethttp-tls-and-proxies). The runnable
  [examples](https://github.com/jimeh/connectrpc-ruby/tree/main/examples) keep this default; their default loopback
  origins connect directly, except that their `http://` origins fail in a CGI
  process with `HTTP_PROXY` set.
- A String or URI proxies every call, including loopback and `NO_PROXY` hosts;
  `nil` always connects directly. A value that is not a valid proxy raises
  `ArgumentError` (`Invalid proxy configuration`), and an `https://` or
  `socks5://` proxy raises `ArgumentError` (`Unsupported proxy scheme`), both
  with no `cause`. `inspect` shows only `proxy=environment`, `explicit` or
  `direct`.
- HTTP/2 cannot use a forward proxy, so every proxied HTTP/2 connection, h2c
  or TLS, opens one TCP connection to the proxy and sends `CONNECT host:port`
  with a matching `Host` field. An `HTTP1Transport` with an `https://` origin
  tunnels the same way. Proxy URL userinfo is percent-decoded and sent as
  `Proxy-Authorization: Basic`. The `CONNECT` request carries no
  `User-Agent`. After a 200 reply, TLS verifies the target host, with its SNI
  and ALPN (`h2`, or `http/1.1` for `HTTP1Transport`), or h2c starts, exactly
  as without a proxy. Bytes an h2c server sends right after the reply stay in
  the connection.
- An `HTTP1Transport` with an `http://` origin does what NetHTTP and Go's
  `net/http` do: it sends each request to the proxy in absolute form
  (`POST http://host:port/path`, with the origin's `Host`), with
  `Proxy-Authorization` on every request when the proxy URL has userinfo. The
  proxy may answer in HTTP/1.0 or HTTP/1.1, and an HTTP/1.0 reply keeps the
  connection only with `Connection: keep-alive`; a direct origin must still
  answer in HTTP/1.1. A well-formed proxy reply, such as a 407 or 502, is the
  call's HTTP response, which core maps to an error. A reply that fails the
  transport's status-line and framing checks, or raises a protocol-http1
  error (`Protocol::HTTP1::Error`) or a protocol-http field error
  (`Protocol::HTTP::InvalidHeaderError`, such as a repeated singleton field or
  a forbidden trailer), fails with `malformed response`, and its message,
  cause and recorded failures carry no proxy bytes. A closed or reset proxy
  connection stays a connection failure, as on a direct connection, not
  `malformed response`.
- The pooled transports keep connections through the proxy as they keep
  direct ones: one `CONNECT`, or one forwarding connection, per pooled
  connection rather than per call. A dropped tunnel is replaced by a new
  connection and a new `CONNECT`. `PerCallTransport` opens one per call.
- The proxy hop is part of the connection's one setup attempt, so
  `connect_timeout` bounds it, and so does Go's 60-second `CONNECT` cap. For
  `Transport` and `ThreadedTransport` it is a
  [connection attempt](#connection-attempts) that runs under the transport: a
  call whose deadline or cancellation fires stops waiting while the attempt
  continues for other calls, and `connect_timeout` or `close` closes the
  proxy connection. For `HTTP1Transport` and `PerCallTransport`, a deadline or
  cancellation while the exchange is pending ends the call with its own
  outcome and closes the proxy connection.
- An unusable environment proxy fails the call closed, never going direct and
  before any socket opens. Proxy failures are `unavailable` with a fixed
  reason: `invalid proxy address`, `unsupported proxy scheme`,
  `proxy refused in CGI environment`, `proxy authentication failed` (status
  407), `proxy tunnel refused` (any other status but 200),
  `proxy tunnel failed` (a malformed, truncated or oversized reply, or bytes
  after a 200 reply to a TLS target) and `proxy tunnel timed out`. Error
  messages never include proxy URLs, credentials or reply text. A refused or
  unreachable proxy keeps the native socket error as the `cause`, as for a
  direct dial, so the cause names the proxy's address but not its URL or
  credentials.
- Bytes a proxy sends after its 200 reply to a TLS target are detected only
  when they arrive with the end of the reply. Later ones fail the TLS
  handshake instead, as `TLS error`.

## Close and cleanup

Both `Host` and `Transport` provide `close(grace: 5)`. `Host` stops accepting
connections and drains each HTTP/2 connection with the two-phase GOAWAY in
[Server keepalive](#server-keepalive): streams opened before the cutoff are
still served, then handlers and wire streams complete, a final GOAWAY follows,
and the connection half-closes and awaits EOF. `Transport` stops admission,
awaits calls and complete wire streams, sends GOAWAY when empty, then
half-closes and awaits EOF. External callers receive true when drained, false
after forced teardown. A connection has drained once its streams finished
within the grace, whether or not the peer's EOF arrives in time, as described
in [Close results](#close-results). Grace is finite and nonnegative; zero
aborts.
Repeated/concurrent calls share the first outcome.

Since 0.3.0 a failed teardown step, such as a listener close, a connection's
retirement or TLS provider shutdown, never skips a later step and is never
raised. It is written as a warning that names only its class, for example
`ConnectRPC teardown error: Errno::EBADF`, never its message. Only an error
that is not a `StandardError`, such as an interruption of the task running
teardown, is raised, once every step has run. Whether a failure changes a
close's result depends on the step, as described in
[Close results](#close-results).

Server connections also end on their own: graceful idle and age drains,
unanswered server PINGs and `too_many_pings`, as described in
[Server keepalive](#server-keepalive). A session close during a drain keeps the
drain's cutoff.

Finite deadlines begin in core before encoding and cover acquisition, headers
and body. A shared connection attempt is bounded by `connect_timeout` instead.
Timers use at most 86400-second waits without shortening logical deadlines.

### Cleanup allowance

Client cleanup uses one total internal allowance of 1 second, since 0.3.0
(100 ms before). Ordinary cancellation
resets its stream. A frame that cannot finish within cleanup deliberately fails
the whole connection and siblings. One exception: when the peer has already
reset a Connect or gRPC stream (anything except Connect unary `call`), cleanup
returns the lease without waiting for a request frame that is still being
written. That frame always finishes before the connection writes anything
else, so later calls on the connection wait behind it until it finishes or
their own deadline or cancellation ends them. With `keepalive` set, a frame
that never finishes also blocks the keepalive PING, so the connection retires
within `time + timeout` and the waiting calls, which sent nothing, move to a
new connection. Forced teardown shuts raw TCP down before cancelling and
joining writers/readers, then performs buffered/TLS cleanup and closes the
descriptor.
These are cooperative bounds, not arbitrary native/application interruption
guarantees.

H2 connection release, acquisition or close can therefore wait beyond an RPC
deadline for actual retirement. The fallback allowance triggers destructive
cleanup; it is not a hard deadline for that cleanup.

The allowance covers HTTP/2 cleanup after a call ends, the refused-stream
output retirement before a resend, the wait for a refused request head before
its drained connection retires, HTTP/1 cleanup (also capped by the RPC
deadline), the cleanup of a timed read, the `ThreadedTransport` waits past
a deadline, cancellation or close grace for a stalled owner thread, and
`PerCallTransport`'s close budget, its reserve before the deadline and its
owner waits (see [One-off calls](#one-off-calls)). Timed reads
include a server handler's request-body reads, so a read the server cancels
also has 1 second to unwind before its connection is aborted. Server
connections keep their own 100 ms bound for a control frame's own write and the
`too_many_pings` GOAWAY; see [Server keepalive](#server-keepalive).

grpc-go 1.85.0 has no such client budget. A cancelled stream returns its
stream quota at once and queues a cleanup item for the connection's single
writer goroutine, which later drops the stream's queued data and writes
`RST_STREAM`. The caller returns at once. A stuck socket write holds that
writer, the stream's state and the connection until keepalive (which also sets
`TCP_USER_TIMEOUT`) or the operating system gives up. Go's `x/net/http2` client is similar: `RoundTrip` returns when its
context ends, and the reset waits for the connection's write lock, bounded only
by `WriteByteTimeout`, which is off by default. This transport keeps a bound
because an Async task cannot stop a frame write partway without corrupting the
connection, and cleanup runs in the caller's fiber: without one, a stuck frame
would hold the caller and the connection indefinitely. The allowance is generous
for a Ruby-specific hazard. A reactor thread can wait one 100 ms GVL time slice
for each CPU-bound Ruby thread before it runs at all (see [Latency under CPU
load](#latency-under-cpu-load)), and a stall that lands inside cleanup, after
its expiry was computed, used to replace a healthy connection and fail its
siblings once it passed 100 ms (#187). The cost is that a call whose frame is
really stuck waits up to 1 second after its deadline or cancellation before
the transport forces raw-first retirement, and its error returns once that
retirement is joined.

### Forced teardown and retirement

Forced teardown invalidates the connection immediately. Retirement is the
cleanup that then disposes of the connection. An external caller, one that is
not a task the connection or session owns, can call the private connection
abort or the server session's `abort` or `close`. It then waits for the owned
tasks, the cleanup tasks they start, and the final disposal of buffered data
and TLS state. An owned task that starts an abort, or calls it again during
one, only requests retirement. It does not wait, because that cleanup must
join the same task. Each external caller joining a private connection abort
keeps its own first interruption, such as a cancellation, until cleanup
completes. Server session callers that are interrupted leave at once, as
described next. A retirement step that fails is reported by the task that ran
it, as described in [Close and cleanup](#close-and-cleanup), and every other
connection is still retired.

### Interrupted server close

Since 0.3.0, a `Host#close`, `ServerSession#close` or `ServerSession#abort`
caller that is cancelled, times out or is otherwise interrupted gets its
exception at once, and teardown continues without it. The session owner, the
task that created the `Host` or `ServerSession`, owns the drain, not the
caller. The drain keeps the grace the first close gave it, then forces
raw-first retirement as an expired grace always does. An interrupted abort
leaves the forced retirement running the same way. Before 0.3.0 an
interrupted close forced retirement, joined it and then raised, and an
interrupted abort raised only after retirement finished.

```ruby
begin
  task.with_timeout(1) { host.close(grace: 30) }
rescue Async::TimeoutError
  host.close(grace: 0) # Forces the drain the timed-out close left running.
end
```

A later `close` with a positive grace joins the running drain and returns its
result, keeping the first close's expiry. `close(grace: 0)` forces the drain,
unless its outcome is already decided or every connection has retired, and
returns false once the forced retirement finishes. `ServerSession#abort`
forces it too and returns the session. A handler's own zero-grace close
forces it and returns nil. Before 0.3.0 a repeated `close(grace: 0)` joined
the drain instead.

Cancelling the session owner still forces teardown. Async cancels the drain's
task with its owner; that task and the session's lifetime guard then force
raw-first retirement and join it. The owner task stays unfinished, and keeps
its reactor running, until retirement completes, but `Task#wait` on the
cancelled owner returns as soon as the owner's own block has unwound, which
can be before retirement. A caller that is the owner and is only timed out,
for example by `with_timeout`, does not cancel its children, so the drain
continues.

Go's `net/http` separates the same two steps: `Server.Shutdown(ctx)` returns
the context's error when the context ends while connections keep draining,
and `Server.Close` forces them closed. grpc-go separates `GracefulStop` from
`Stop` in the same way.

### Close results

Server `Host#close` and `ServerSession#close` return `bool?`:

- A resource-owned handler initiating positive-grace close starts the ordinary
  asynchronous drain and returns nil while shutdown is pending. Admitted
  siblings retain their grace and can continue processing.
- Owned repeated requests and cleanup/close coordinator reentry also return nil
  while pending, without joining cleanup that must join them. Nil neither
  decides the outcome nor publishes completion.
- Repeated requests with a positive grace share the original closer and
  expiry, even with a different grace argument. Since 0.3.0 a repeated
  zero-grace request forces the drain unless its outcome is decided or every
  connection has retired; see
  [Interrupted server close](#interrupted-server-close).
- External callers join actual cleanup and receive its final boolean, unless
  they are interrupted first. Once closed, every call returns that same
  boolean, including coordinator reentry.
- Zero grace still forces teardown; explicit abort and already-decided outcomes
  are preserved.
- A failed listener close, `stop_accepting:` callback or TLS shutdown skips
  neither the drain nor its result. A connection whose final retirement fails
  after it drained still counts as drained.
- Since 0.3.0 a connection counts as drained once its streams finished within
  the grace, however the peer leaves afterwards. Close still sends the final
  GOAWAY, half-closes and waits for the peer's EOF until the grace ends, then
  forces retirement, but a peer that never sends EOF, or a connection's own
  abort during that wait, such as an upkeep bound, no longer makes the result
  false. A forced close, `close(grace: 0)` or `abort`, still returns false. `drain_tls` reports its connections
  the same way. Before 0.3.0 such a close returned false.

The client `Transport` and `HTTP1Transport` close return types remain `bool`.
Since 0.3.0 a `Transport` connection whose calls and streams finished within
the grace counts as drained, as on the server, even when the server never
sends EOF after the client's GOAWAY and half-close; before 0.3.0 that close
returned false. A failure in close's own steps before or instead of the drain,
such as the `Transport` connection manager's close, forces retirement, so close
returns false. A connection whose teardown fails after it drained is reported,
and the drained result stands: a `Transport` connection whose final retirement fails,
or an idle `HTTP1Transport` connection whose close fails after every call has
finished, leaves the result true.

### Task joins

The library's private task joins wait until a task and its non-transient
descendants have settled. A task has settled when its block,
`ensure` included, has returned. Once a join has seen a child, it keeps
joining it, even if the child moves to another parent or gains a transient
flag. The join walks the task tree again after each wake-up, so it also joins
a task created while the tree unwinds. Async may still be stopping a settled
task's children or clearing its fiber, but that work runs no application code.
A chance for other tasks to run after a raw socket failure does not mark
completion. Disposal and the publication of retirement still wait for every
retained task join.

Async cancels the children of a task only if that task ends with its cancel.
When a connection ends, the joins therefore also cancel the non-transient
children of each cancelled task that ended otherwise, such as a handler whose
`ensure` raised. They cannot tell whether such a child, or a task below it, was
cancelled before, for example by the `barrier.stop` of the handler itself. It
then gets a second cancel, which can interrupt its own cleanup, as Async's cancel
of children can. This does not always take an error. On Falcon, a request's task
can end normally after its cancel. And a child can end by itself during the
handler's cleanup and leave a task running, which Async then cancels as well.

The joins wait for one task at a time, so a child that is left running gets its
cancel only once the task they wait for has ended. If that task's cleanup waits
without a timeout for something that the child holds, such as the last place in
a shared semaphore, neither ends, and the connection keeps its descriptor and
its place in `max_connections`.

The reset of one stream does not cancel what its response body leaves running.
Those tasks go on until they end or the connection does.

These joins require cooperative tasks, which yield to the scheduler, and a live
application reactor. A handler or native operation that never yields can delay
them indefinitely. Cleanup survives ordinary cancellation of the owner while an
external waiter or a lifetime guard keeps the task tree alive. If the reactor
terminates, completion cannot be guaranteed.

## Native application and managed TLS

### Application

`Application.new(server:, fallback: nil)` is a reusable Protocol::HTTP callable.
It routes whole registered service prefixes to core, splits the request target
once, forwards the raw query to core, and returns bare 404 or calls the native
fallback for unrelated paths. HTTP/1 requests do not need a stream object. Keep
generic compression/cache middleware on fallback so core owns RPC encoded bytes
and limits.

### Managed TLS providers

Host accepts `tls_provider:`, `refresh_interval: 60`, `refresh_jitter: 0.1`,
`refresh_timeout: 10` and `on_tls_error:`. `refresh_tls` coalesces immediate
source checks; `tls_status` exposes safe state/generation, the last event
`category`, separate monotonic source-check/publication ages and, since 0.3.0,
`identity_expires_at`. Managed `reload_tls` conflicts with provider
ownership. `TLSConfiguration` also exposes `start`, `refresh`, complete static
`reload`, `close`, `generation` and `status`. Construction is reactor/thread
bound; initial static/provider compilation happens on `start`, before accepts.

Since 0.3.0 the configuration's own task runs shutdown. A
`TLSConfiguration#close` caller that is cancelled or times out gets its
exception at once while shutdown continues, and a later or concurrent `close`
joins it and returns once the configuration is closed. A failed shutdown step
is written as a teardown warning, as described in
[Close and cleanup](#close-and-cleanup). Host and session TLS shutdown runs in
their own cleanup, which waits for it.

Providers return exactly `version`, `certificate_chain`, `private_key` and
`client_ca` symbol keys. A nonempty opaque String version identifies validated
canonical content. Same version/content preserves generation; changed content
under that version fails. A different previous version can deliberately roll
back through a fresh generation. Missing/nil data never disables TLS. Background
errors retain the last good snapshot and emit only safe immutable diagnostics.
Concurrent callers join one owned attempt, and waiter cancellation does not
cancel it. Timer intervals start after each completed attempt. Timeout and
shutdown remain cooperative for arbitrary native/CPU application code.

Candidates are validated when they are published, so a chain that has already
expired fails `start`, `reload_tls` or a provider refresh as `:invalid`. Since
0.3.0, an identity that expires while it is published keeps being served, as Go's
`crypto/tls`, nginx and Envoy serve whatever certificate is configured: a client
that verifies certificates then fails its handshake with a certificate-expired
error instead of an unexplained EOF. Before 0.3.0 the Host closed new peers
instead. Since 0.3.0, `tls_status[:identity_expires_at]` is the earliest
`not_after` in the served identity chain, as a frozen `Time` (nil before the
first publication or without TLS), and the session reports category `:expired`
once per generation when the wall clock reaches it, through `on_tls_error` or a
warning. The check re-reads the wall clock at least every 60 seconds, so a clock
adjustment delays the event by at most that. `category` holds the last reported
event, so a later refresh failure replaces `:expired`; compare
`identity_expires_at` with the current time to test expiry. A refresh that
publishes a new identity clears it. As during a provider refresh report, calling
`close` or `refresh_tls` from the reporter raises `LifecycleError`;
`reload_tls` and `drain_tls` work there, so a static-TLS reporter can publish a
replacement identity. There
is no maximum staleness setting; established connections retain negotiated
state until drain/close.
The [Falcon guide](https://github.com/jimeh/connectrpc-ruby/blob/main/gems/connectrpc-falcon/README.md#tls-lifecycle) explains complete
provider semantics and safe diagnostics shared by both hosts.

### ServerSession hosting SPI

`ServerSession` is the small hosting SPI: start the worker session, synchronously
`accept(raw)` before scheduling, then call the opaque accepted handle's `serve`.
`schedule` attaches accepted work to the independent session lifetime. The
handle also supports `close`, `wait_closed`, `timeout=` and `remote_address`,
and exposes no SSLContext.

`wait_closed` waits for actual connection retirement, including owned task
unwind and final disposal, rather than merely observing invalidation. Since
0.3.0 an interrupted handle `close` raises at once while retirement continues,
as an interrupted session close does; `wait_closed` still observes its end. Retiring
server connections retain their admission slot until this boundary. The H2
client's private connection manager removes a retiring connection's slot and
wakes waiting calls before joining its connection close.

The session forwards TLS lifecycle/identity operations, bounded `close` and
raw-first `abort` for listener/setup failure. Its `keepalive:` (default
`ServerKeepalive.new`), graceful `idle_timeout`, `max_concurrent_streams:` (all
since 0.3.0), the [receive windows](#flow-control-windows) and
`max_header_list_size:` (since 0.5.7, see [Header list
limit](#header-list-limit)) apply to HTTP/2 resources only; see [Stream
admission](#stream-admission). Since 0.5.9, `request_body_timeout:` and
`request_body_deadline:` apply to HTTP/2 resources and to Falcon's HTTP/1
resource, where they bound the body's reads. Since 0.5.10,
`response_body_timeout:` and `frame_write_timeout:` do too, and bound that
resource's waiting writes. An
application other than `Application` gets the request and response body bounds
on every HTTP/2 request, and `request_body_deadline` on every request. Falcon's
HTTP/1 resource keeps closing idle connections, has no keepalive, and answers a
request with a bare 503 when admission is full or the session is closing. The
optional `stop_accepting:` callback runs after affinity/grace validation, before
refresh stops and connection drain begins. Its one HTTP/1 construction hook is
for the optional Falcon-local resource; HTTP/2 resources do not pretend to
implement HTTP/1. The standalone Host keeps its strict h2 listener and composes
the shared session.

Since 0.3.0 the Host and Falcon take each peer through the session's private
accept step, which accepts only while the session is under `max_connections`.
A hosting caller that calls `accept(raw)` above the cap still has that peer
closed.

The shared session's private resource completion and lifetime-anchor operations
are source-coupled to Falcon's local HTTP/1 resource. Use matched Async/Falcon
package versions; these internals are not an additional public API or SPI.

## Backend boundaries and verification

### Compression and limits

Enable gzip with `encoding: :gzip` on the core client and server. Client
`accept_encoding:` controls response negotiation independently. Core's
`request_limit:` and `response_limit:` bound serialized/decompressed messages;
the separate wire limits default to those same caps. The transport's
`TransportRequest.response_limit` remains the encoded wire read cap. Defaults
remain identity, and neither host nor transport performs transparent inflation.

### Header and length handling

Core owns codecs, errors, metadata and serialized byte limits. The backend
reads bounded chunks, reconstructs declared length from backend body.length,
preserves raw repeated leading fields and leading `trailer-*`, and ignores real
HTTP/2 trailing HEADERS for core metadata. The stack normalizes lengths using
Ruby Integer: `+10`, hexadecimal and underscores can normalize before core;
malformed/duplicate lengths may reset/close connections, and singleton header
policies can produce bare errors before core. These outcomes are tested and
are not a full protocol conformance claim. A length of digits is decimal, with
or without leading zeros. Settings use 16KiB frames, the configured stream
window, bounded stream admission and a limit on decoded header lists, which is
the [header list limit](#header-list-limit) on servers and
[10 MiB](#response-header-lists) on clients. They do not bound total process
memory. Either side buffers at most one HEADERS frame and 8 CONTINUATION frames
per header block, the protocol-http2 limit, before decoding it.

### Flow-control windows

Since 0.3.0, `stream_receive_window:` and `connection_receive_window:` size the
HTTP/2 receive windows of `Transport`, `ThreadedTransport`, `Host`,
`ServerSession` and the Falcon server. They limit how much the peer may send
before this side returns credit: response bodies for a client, request bodies
for a server. Each is an integer from 65,535, the HTTP/2 initial window, to
2,147,483,647.

- `stream_receive_window` (default 4 MiB, 4,194,304, on `Transport` and
  `ThreadedTransport`; 65,536 on `Host`, `ServerSession` and the Falcon server)
  is advertised as `SETTINGS_INITIAL_WINDOW_SIZE` and is each stream's starting
  [ingress bound](#ingress-bounds): stream credit returns only as the
  application consumes or discards bytes, so a stream retains at most its
  window of unread payload bytes. Since 0.3.0, a stream returns credit once
  the application has consumed or discarded a quarter of its window, as
  grpc-go does, so a stream whose reader keeps up holds back less than a
  quarter of its window. Earlier releases waited for half, protocol-http2's
  rule. A stream receives at most one window per round trip, so its download
  or upload rate is at most about the window divided by the round-trip time:
  64 KiB at 50 ms RTT is under 1.3 MiB/s, 4 MiB is about 80 MiB/s. Dynamic
  windows, below, grow it from there.
- `connection_receive_window` (default 16 MiB) caps bytes in flight across all
  streams of a connection. Each side grows its connection window from 65,535
  with one `WINDOW_UPDATE` on stream 0 right after its SETTINGS, as Go's
  net/http2 does. Connection credit returns as DATA arrives rather than when it
  is read, so unread bytes never exceed the stream windows. The connection
  window instead limits how fast those windows can fill: before 0.3.0, one
  round trip delivered at most 64 KiB per connection. Since 0.3.0, connection
  credit returns once a quarter of the window has arrived, as in grpc-go,
  instead of half. Any connection window is
  valid, including one smaller than a single stream window: streams then wait
  for connection credit and slow down. For full throughput, keep it at least
  the stream window times the streams expected to transfer at once. The client
  default lets four streams each fill a 4 MiB window in one round trip.

Since 0.3.0, the windows also grow at run time, as grpc-go's do.
`dynamic_receive_windows:` (default true) turns growth on and off, and
`max_receive_window:` (an integer from 65,535 to 2,147,483,647) caps it, on the
same five classes. The ceiling defaults to 16 MiB (16,777,216), grpc-go's, on
`Transport` and `ThreadedTransport`, and to 1 MiB (1,048,576) on `Host`,
`ServerSession` and the Falcon server, which bounds the request payload a host
holds unread; see the memory bounds below. Each side estimates the
bandwidth-delay product of its connection with grpc-go 1.85's algorithm:

- When DATA arrives and no sample is running, the receiver starts one: it sends
  a PING with grpc-go's BDP payload and counts every DATA byte that arrives until
  that PING's ACK. One sample runs at a time, so a connection sends at most one
  BDP PING per round trip, and only while DATA arrives. A stream-0
  `WINDOW_UPDATE` for any pending connection credit precedes each BDP PING, as
  in grpc-go, so an intermediary that polices PINGs sees credit first.
- When a sample is at least two thirds of the current estimate and gives the
  highest bandwidth measured so far, the estimate becomes twice the sample, up
  to `max_receive_window`. The receiver then sends one
  `SETTINGS_INITIAL_WINDOW_SIZE` with the estimate, which raises the window of
  every open stream and of new streams. When the estimate exceeds
  `connection_receive_window`, a stream-0 `WINDOW_UPDATE` grows the connection
  window to it first. Windows never shrink.
- Once the estimate reaches `max_receive_window`, no more BDP PINGs are sent.
  `dynamic_receive_windows: false`, or a `max_receive_window` at or below
  `stream_receive_window`, keeps both windows at their configured sizes and
  sends no BDP PINGs.

Unlike grpc-go, an explicit `stream_receive_window` or
`connection_receive_window` does not turn growth off, because both already have
defaults: the estimate starts at `stream_receive_window` and only grows. As in
grpc-go, every received DATA frame counts toward a sample, including padding and
DATA for refused or closed streams, so traffic the host rejects can raise the
windows of the streams it admits, up to `max_receive_window`. The reader never
writes BDP frames, so a BDP frame write blocked by a full socket send buffer,
such as during a large upload, never stops it reading. Since 0.3.0 it does not
write connection `WINDOW_UPDATE`s either, with static or dynamic windows: as
grpc-go queues them on its writer, it reserves the credit and hands it to a
writer, and keeps applying DATA for every stream while another frame write
holds the connection. Credit due while a `WINDOW_UPDATE` is still queued joins
it. On a client, that includes the credit for BDP PINGs and growth, so at most
one waits; a host queues those as their own `WINDOW_UPDATE`s, so a few can
wait. Only once its connection is ending and the writer can no longer send
does the reader write credit itself. The reader still writes SETTINGS ACKs, as
before 0.3.0. A host queues BDP frames and connection credit on the
[control writer](#server-keepalive). A client hands them to a writer task of
its connection, which holds at most one BDP PING, the latest growth and the
pending connection credit, and sends growth as soon as the ACK that measured it
is read. Each takes effect when its frame is written:
a grown window is applied to the streams just before its SETTINGS reaches the
wire, so the peer can spend it at once, including on a stream opened before the
peer acknowledges it.

Memory grows with the stream window. Each open stream retains at most one
stream window of unread payload. With dynamic windows a peer can drive the
estimate to the ceiling, because a sample is bounded only by the credit it
already has, so a stream's retention bound is the larger of
`stream_receive_window` and `max_receive_window`:

| Bound | Dynamic (defaults) | Static (`dynamic_receive_windows: false`) |
| --- | --- | --- |
| One host stream | 1 MiB | 64 KiB |
| One server connection: bound times its stream limit, the smaller of `max_concurrent_streams` and `max_requests` | 100 MiB (100 streams) | 6.25 MiB |
| Admitted host requests: bound times `max_requests` (128) | 128 MiB | 8 MiB |
| One client call | 16 MiB | 4 MiB |
| One client transport: bound times its `max_requests` (128) | 2 GiB | 512 MiB |

These are worst cases: each needs that many full windows that the application
has not read. Since 0.3.0, the hosts' 1 MiB default ceiling departs from
grpc-go's 16 MiB on purpose. A host holds unread request payload in Ruby strings
in its process until the application reads it, and a Ruby process whose heap
grew that far often keeps the memory after it is read, so the 1.56 GiB per
connection and 2 GiB per host that a 16 MiB ceiling allows are a Ruby-specific
hazard. 1 MiB keeps nearly all of the upload gain in the benchmark below. It
caps upload throughput on long links instead: a stream moves at most one window
per round trip, so one upload stream gets at most about 20 MiB/s at 50 ms RTT
and about 5 MiB/s at 200 ms RTT. For grpc-go's behaviour, pass
`max_receive_window: 16_777_216` to the host, or in Falcon `server_options`,
and accept worst cases of 16 MiB per stream, about 1.56 GiB per connection and
2 GiB across the host. A host that accepts uploads from untrusted peers can
also turn growth off with `dynamic_receive_windows: false`, which restores the
64 KiB per-stream bound of earlier releases. A stream that arrives while host
admission is full is refused before the server reads its DATA, so it retains
nothing.

A client call retains at most one stream window of unread response payload,
for example while a streaming call's application stops reading. A Connect unary
call reads its response as it arrives into one buffer bounded by core's
`response_wire_limit` (default `response_limit`, 4 MiB), so it holds at most
that buffer plus one window of unread bytes, and an oversized response still
fails with `resource_exhausted`. These add to core's per-message
`request_limit` and `response_limit` buffering and the other allocations listed
under [Ingress bounds](#ingress-bounds). Pass `stream_receive_window: 65_536`
and `dynamic_receive_windows: false` to restore the 64 KiB client bound, for
example on a transport that holds many concurrent streams whose readers fall
behind.

Since 0.3.0, the client default follows Go's net/http2 client; before, client
streams used 64 KiB. A client receives only the responses it requested, so a
larger window costs memory only for calls the application started, and a Connect
unary response within the default 4 MiB `response_wire_limit` fits in one
window, so it never waits for stream credit. The server default starts at
64 KiB per stream, because a server receives whatever its peers send, and grows
with the measured bandwidth-delay product up to 1 MiB. `mise run async:bench:windows`
measured these with 3 MiB unary bodies through a local proxy that adds 50 ms of
round-trip time, each run on a new connection so that its windows start at their
configured sizes, and reports the median of three runs. The proxy disables
Nagle's algorithm, so a small frame such as a `WINDOW_UPDATE` never waits for
a delayed ACK. `--stream` or
`--connection` in bytes sets a window on both the client and the host, `--max`
sets `max_receive_window` on both, replacing the 16 MiB client and 1 MiB host
defaults, and `--static` turns dynamic windows off on both:

| Windows (client stream / host stream / connection) | Download | 4 concurrent downloads | Upload |
| --- | --- | --- | --- |
| 64 KiB / 64 KiB / 64 KiB, static (`--static --stream 65536 --connection 65535`, the windows before 0.3.0, with 0.3.0's credit return) | 2.85 s | 11.13 s | 2.84 s |
| 64 KiB / 64 KiB / 16 MiB, static (`--static --stream 65536`) | 2.52 s | 2.62 s | 2.53 s |
| 4 MiB / 64 KiB / 16 MiB, static (`--static`, the 0.3.0 windows without growth) | 0.08 s | 0.14 s | 2.51 s |
| 1 MiB / 1 MiB / 16 MiB, static (`--static --stream 1048576`) | 0.22 s | 0.26 s | 0.22 s |
| 4 MiB / 4 MiB / 16 MiB, static (`--static --stream 4194304`) | 0.08 s | 0.13 s | 0.07 s |
| 4 MiB / 64 KiB / 16 MiB, growing to 16 MiB on the client and 1 MiB on the host (default) | 0.08 s | 0.15 s | 0.48 s |
| 4 MiB / 64 KiB / 16 MiB, growing to 1 MiB on both (`--max 1048576`) | 0.09 s | 0.15 s | 0.42 s |
| 4 MiB / 64 KiB / 16 MiB, growing to 4 MiB on both (`--max 4194304`) | 0.09 s | 0.13 s | 0.44 s |
| 4 MiB / 64 KiB / 16 MiB, growing to 16 MiB on both, grpc-go's ceiling (`--max 16777216`) | 0.09 s | 0.14 s | 0.43 s |
| 64 KiB / 64 KiB / 16 MiB, growing to 16 MiB on both (`--stream 65536 --max 16777216`) | 0.49 s | 0.34 s | 0.43 s |

The default and `--max 1048576` rows give the host the same windows, so their
upload times differ only by run-to-run variation.

Growth takes a few round trips: an upload starting at 64 KiB reaches the
default 1 MiB host ceiling after four or five growth steps, about 0.4 s at
50 ms RTT, which is why it trails a static 4 MiB host window. A step needs a
sample of at least two thirds of the estimate, and sets the estimate to twice
the sample, up to the ceiling. With credit returned at a quarter, a lone stream
whose reader keeps up usually fills its window in a sample, so most steps in
the benchmark double its window. The sample right after a step usually misses,
because the peer can spend the grown window only once the SETTINGS reaches it,
so a lone stream doubles about every other round trip, as in grpc-go. With
protocol-http2's half rule, more samples fell short of the estimate, so more
steps grew the window by less than double, and more samples missed.
`--growth` traces this for one sustained download and one upload per run
(16 MiB bodies by default): each stream window step, and each BDP sample as a
share of the estimate; the first sample usually belongs to the warm-up call.
With `--growth --rtt 0.2 --size 67108864 --stream 65536
--max 16777216`, the download's window reached the 16 MiB ceiling after 2.8 s
and the upload's after 3.0 s, against 3.9 s and 3.1 s with the half rule.

grpc-go starts both windows at 64 KiB and grows them up to 16 MiB, as this
package's clients do; this package's hosts stop at 1 MiB by default, as
described above. Any explicit window option turns grpc-go's growth off. Like
this package, grpc-go returns stream credit once a quarter of the stream window
has been read, and connection credit once a quarter of the connection window
has arrived. Go's net/http2 does not size windows dynamically: it uses 4 MiB
stream and 1 GiB connection windows on clients and 1 MiB for both on servers,
the same per-stream bound as the default host ceiling. It returns credit
sooner, once 4 KiB is pending or the update would at least double the peer's
remaining window. The client
connection window stays at 16 MiB, grpc-go's ceiling, instead of net/http2's
1 GiB, because the two windows mean different things. net/http2 returns
connection credit as the application reads, so its connection window also caps
unread bytes at about 1 GiB. This package returns connection credit as DATA
arrives, so the connection window bounds only bytes in flight, and the stream
windows bound unread ingress payload.

### Ingress flow control

Native HTTP/2 request and response inputs use a private coalescing queue. Stream
WINDOW_UPDATE replenishes only application-consumed or deliberately discarded
DATA bytes. Padding, including its length octet, uses wire credit and is
discarded without entering body bytes or Content-Length. Connection credit is
independent, so unread bodies do not prevent healthy streams or control frames
from advancing. The shared reader never waits for application consumption;
serialized socket writes can still block. Stream over-credit resets that stream
with FLOW_CONTROL_ERROR; connection over-credit fails the connection and its
siblings. Upstream parsing and stream-state errors remain authoritative. This
follows [HTTP/2 flow control](https://www.rfc-editor.org/rfc/rfc9113.html#section-5.2).

### Ingress bounds

With a 65,536-byte stream window, the server's starting window, each queue
retains at most 65,536 payload bytes in at most five data entries, independent
of frame count. A larger window, such as the 4 MiB client default or one grown
up to `max_receive_window` (by default 1 MiB on a host and 16 MiB on a client),
raises the byte bound to that window, in 16 KiB
entries. Each returned native chunk is
at most 16,384 bytes. The core input adapter can retain one such chunk's remainder;
the shared reader can hold one decoded DATA frame of at most 16,384 bytes.
Coalescing/copying can temporarily retain old and new bounded chunks. String byte
length does not bound Ruby backing allocations or RSS. Caller-retained strings,
buffered unary bodies, codecs/compression, socket/TLS buffers and HPACK/headers
are separate allocations. These are ingress payload bounds, not a total memory
or general denial-of-service guarantee. Streaming adds bounded output ownership
without changing these ingress limits.

Normal producer EOF drains preceding payload. Closing the consumer releases its
queue once; later DATA is discarded while local output remains live, following
the pinned backend's finish-input and NO_ERROR policy. Reset/error/owned teardown
wakes readers and retires input references. A reset or connection teardown
signals Context cancellation first, as
[delivery, cancellation and metadata](https://github.com/jimeh/connectrpc-ruby/blob/main/docs/support.md#delivery-cancellation-and-metadata)
describes; credit accounting adds no lifecycle instrumentation.

### Finished task retention

Async 2.46.0's `Async::List#remove!` clears a removed node's `head` but leaves
its `tail` pointing at the node that followed it. Hosts create every request's
handler task under one session task, so a finished handler that anything still
references, such as a closure, would keep every handler removed after it
reachable, each with its task result
([async#485](https://github.com/socketry/async/issues/485)). On load, this
package prepends a private module to `Async::List`, process-wide, whose
`remove!` also clears the removed node's `tail`. That affects every
`Async::List` in the process, including the ones inside `Async::Barrier` and
`Async::Semaphore`; async reads a node's `tail` only while the node is in a
list. A load-time probe removes a node from a scratch list and installs the
module only if the loaded async left that node's `tail` set, so an async
release that clears it gets no patch. The
[upstream contract guard](#upstream-contract-guard) checks the shape of async's
own `remove!` before the module wraps it, then checks the removal and
iteration behavior with the module in place.

Hosts, transports and timed reads also hand responses and payload bytes out of
their per-request tasks through a promise or local rather than the task's
result, so a held finished task keeps neither.

### Upstream contract guard

This package replaces or calls a few async, async-http, protocol-http2,
protocol-hpack and io-stream hooks.
`require "connectrpc/async"` checks each hook's owner, visibility and parameter
shape once per process, in about a millisecond. If any check fails, require
raises one error that names each broken contract, the installed gem version
and the versions the package was verified with. That replaces a hang or
misbehavior at runtime. There is no switch to skip the check.

A method that this package replaces or wraps must have exactly the expected
parameters: upstream could start to pass an added one, which the replacement
would reject or drop. A method that this package only calls may gain parameters
that a caller can omit, such as the keyword that protocol-hpack 1.7.0 added to
`Decompressor#initialize`. A new required parameter, a removed one or a renamed
keyword fails require for either kind. So does an optional positional parameter
added to a method that already has one, because the check ignores positional
names and cannot tell which of them receives our argument.

`connectrpc/falcon` checks its async-http `Endpoint` hooks the same way. The
guards cover the patch-pinned async-http, protocol-http2, protocol-hpack and
io-stream hooks. Async itself is not patch-pinned. The retirement joins use only its public task API
(`Task#wait`, the task state predicates, `children` and `transient?`), but the
[finished task retention](#finished-task-retention) fix wraps its private
`List#remove!`, so async is guarded coupling in the
[dependency policy](https://github.com/jimeh/connectrpc-ruby/blob/main/docs/development.md#gem-dependency-constraints):
the gemspec allows `async >= 2.46.0, < 3` because require also checks that
behavior, whether or not the fix installed. Require removes a child from a
plain `Async::Node` tree, through the same node and list methods a finishing
task's removal reaches, and fails unless the child ends detached with a nil
`tail` and its siblings linked. It also consumes children while iterating and
fails unless every child is visited once and the list stays linked. The
checks run with the fix active on their own fiber only; it becomes active for
the process once they pass.
Those four gems stay patch-pinned because the semantics their replaced hooks
depend on cannot be proven at boot; the daily
[pins-lifted canary](https://github.com/jimeh/connectrpc-ruby/blob/main/docs/development.md#pins-lifted-canary) runs these
contracts against their newest releases. Falcon's overrides of the `falcon` gem
are not checked, because its `>= 0.57.0, < 1` range allows harmless changes a
shape check would reject.
Each gem's `spec/upstream_contract_spec.rb` pins the behaviors these checks
depend on. Its "worked around" examples fail when upstream fixes a behavior
this package works around, and each one names the workaround to delete. See
[issue #68](https://github.com/jimeh/connectrpc-ruby/issues/68).
The [HTTP/2 engine plan](https://github.com/jimeh/connectrpc-ruby/blob/main/docs/plans/http2-engine.md)
replaces the async-http and protocol-http2 hooks with an owned connection and
stream layer, leaving frame and HPACK rows as its only HTTP/2 rows.
It runs only in development: `CONNECTRPC_ASYNC_H2_ENGINE=owned` serves the
`Host`, and Falcon's HTTP/2 connections, on the unreleased connectrpc-http2 gem
and leaves the client `Transport` on these hooks. It needs that gem, which this
gemspec does not name. The plan lists
[where it differs](https://github.com/jimeh/connectrpc-ruby/blob/main/docs/plans/http2-engine.md#phases-2a-and-2b-server-parity).
Without the variable, nothing here changes.

### Verification evidence

Independent connect-go tests exercise both directions/codecs over h2c/TLS/mTLS,
with observed HTTP/2/ALPN and large typed wire-tail drains. Original core fixture
and official conformance harnesses remain separate. Installed package checks use
normal offline dependencies and a fresh GEM_HOME outside the checkout. The check
asserts the graph activates the OpenSSL and JSON releases the development bundle
resolved; installed core NetHTTP TLS/JSON with identity and gzip is also
exercised under that activation. Focused combined
specs cover actual gzip bytes over h2c/TLS in both codecs and independent host
wire/inflated and transport wire/client inflated caps. Nothing is published.

## Development

Discover `async:setup`, `async:test`, `async:check`, `async:build`,
`async:package`, `async:example`, `async:interop`, and `async:verify` with
`mise tasks`. The separate bundle resolves the newest allowed dependencies into
`vendor/async`, and coverage uses `coverage/async`. `floors:async` repeats specs
and package checks with every runtime dependency at its gemspec floor.
`canary:async` is the non-gating pins-lifted lane: it runs the upstream contract
spec and the suite with this gem's patch pins lifted to the newest releases. `async:verify` checks the independent bundle, installed
packages and connect-go interoperability. Core require and core/Rails
dependencies stay independent. The [backend evidence](#verification-evidence)
above describes what these checks exercise.
`async:soak` runs the non-gating long-running lifecycle campaign; see
[development](https://github.com/jimeh/connectrpc-ruby/blob/main/docs/development.md#lifecycle-campaign).

## License

Original project work is [MIT licensed](LICENSE), copyright 2026 Jim Myhrberg.
Both archives include the complete license and pin `allowed_push_host` to
`https://rubygems.org`; only the [release workflow](https://github.com/jimeh/connectrpc-ruby/blob/main/docs/releasing.md)
publishes them.
