# Instrumentation: response start, request end and transport connections

Status: plan, decisions settled with Jim on 2026-12-09 and refined after
Codex and Claude plan reviews; D7 narrowed to a contract on 2026-12-10;
tracked in
[#270](https://github.com/jimeh/connectrpc-ruby/issues/270). Base: `b3135f3`.
Branch: `docs/instrumentation-events-plan`. This PR adds no library code; each
phase below ships as its own PR, and its upgrading notes go under the newest
unreleased heading when it lands. File and line references are to `b3135f3`
unless they name another revision. Upstream references are grpc-go v1.85.0 and
connect-go v1.21.1, the versions the repository's Go peers pin
(`interop/grpc/go.mod:7`, `interop/go.mod:6`).

## Objective

Subscribers can see when an RPC's response starts and when its request ends,
on both roles, so a sink can measure time to first response and upload
duration without reading headers, metadata or payloads. The hyper transport,
and the Async `HTTP1Transport`, publish the connection events that the shared
`ConnectRPC::Metrics::ConnectionObserver` already consumes, so their
connections appear in the same gauges as the Async H2 transports'. Existing
subscribers, metric names, labels and buckets keep working unchanged.

## Verified facts

Current lifecycle:

- The lifecycle has six optional observer callbacks, discovered once per
  observer through the private `Callbacks` record: `attach`, `detach`,
  `processing_finished`, `finished`, `message_received` and `message_sent`
  (`lib/connectrpc/instrumentation.rb:18-35`). Each runs under
  `Instrumentation#safely`, which reports a `StandardError` to `on_error` and
  continues (`instrumentation.rb:68-77`). The message callbacks return early
  once the handle is terminal (`instrumentation.rb:283-291`), and `complete`
  sets `@terminal` before it notifies `finished` (`instrumentation.rb:297-304`).
  A handle has no internal synchronization: hosts call it from one thread or
  fiber at a time (`instrumentation.rb:112-114`). The terminal check runs once,
  before the fan-out to every observer, so an observer that yields during a
  message callback can let the host finish the handle before the next
  observer's callback runs.
- `Instrumentation#start` calls each subscriber's `start` and then builds the
  handle (`instrumentation.rb:59-65`), which records its start on the
  monotonic clock (`instrumentation.rb:128`, `:262`). `Completion#duration` is
  measured from that point (`instrumentation.rb:300-302`).
- `docs/design.md:665-679` documents the message callbacks: send means local
  acceptance, not peer receipt; nothing fires after the terminal finish; and
  callbacks run on the session's owning thread or reactor, possibly from
  separate read and write fibers.
- When a native host publishes through a publication, it holds the
  `processing_finished` notification until the application work returns
  (`gems/connectrpc-async/lib/connectrpc/async/server_session.rb:479`,
  `instrumentation.rb:239-249`). Rack, Rails and Testing hold nothing.

Server response heads:

- The server never reports its response head. Streaming, gRPC and gRPC-Web
  responses publish their head through a host `publish` callable that core
  invokes: `StreamingContext#publish_snapshot` marks the attempt, calls the
  publisher, then marks the head published
  (`lib/connectrpc/streaming/streams.rb:57-63`). The Connect stream publisher
  is built in `server_terminal.rb:109-110`, gRPC's in `grpc_server.rb:105-109`
  and gRPC-Web's in `grpc_web_server.rb:180-192`, with a protocol-only
  fallback head for a head core rejected (`grpc_web_server.rb:272-285`). A
  message send publishes the head first
  (`streaming/session_messages.rb:179-183`), and the terminal publishes it
  when no message did (`server_terminal.rb:7-20`, `grpc_server.rb:145-156`,
  `grpc_web_server.rb:205-224`). A failed publication is never retried
  (`streams.rb:55-56`).
- A streaming or Web handler error observes the result before publishing the
  head (`server_terminal.rb:13-15`, `grpc_web_server.rb:210-211`). On native
  hosts the hold above still delivers the head first; on buffered gRPC-Web
  `processing_finished` reaches subscribers before the head.
- Connect unary returns a whole `TransportResponse`. A successful call
  commits, fires `message_sent` and only then builds the response
  (`Server#encode_response`, `lib/connectrpc/server.rb:375-388`). Errors and
  rejections are built by `bare` and `error_response`, and `process_call`
  observes `processing_finished` in its method `ensure`, after an escaping
  exception is recorded (`server.rb:166-226`, `:213-224`). Rack returns the
  response as a Rack triple (`gems/connectrpc-rack/lib/connectrpc/rack.rb:34-50`),
  Rails applies that triple to its controller response
  (`gems/connectrpc-on-rails/lib/connectrpc/on_rails/controller.rb:113-114`),
  and the native Async application hands a published head to its response
  task (`gems/connectrpc-async/lib/connectrpc/async/application.rb:183-187`).
- Buffered gRPC-Web unary (Rack, Rails, Testing) captures the head through its
  own publisher, then completes the aggregate and builds the response
  (`grpc_web_server.rb:83-100`). Completion can still raise
  `resource_exhausted` after the capture (`lib/connectrpc/grpc_web_io.rb:120-122`),
  and the response is then never returned.
- Native entry points return some rejections before any processing starts:
  `call_stream` returns 505, 415 and its preflight rejections before
  `begin_native_processing` (`lib/connectrpc/streaming/server.rb:14-23`), and
  `call_grpc` returns 415 and 405 the same way (`grpc_server.rb:30-36`). The
  gRPC-Web preflight rejection runs inside processing and observes
  `processing_finished` with its status (`grpc_web_server.rb:38-42`); a CORS
  preflight returns earlier (`grpc_web_server.rb:33-34`), before any
  lifecycle starts: Rack and the native lifecycle factory return it without
  `start_call` (`gems/connectrpc-rack/lib/connectrpc/rack.rb:29-30`,
  `gems/connectrpc-async/lib/connectrpc/async/application.rb:14-16`), and
  `spec/grpc_web_spec.rb:335-337` expects no subscriber `start`. A stream refused at
  HEADERS completes with `decision: :admission_rejected` and no HTTP status
  (`gems/connectrpc-async/lib/connectrpc/async/server_session.rb:576-585`).
- Ruby servers never send a gRPC trailers-only response: the terminal always
  publishes a head with `end_stream: false` first (`grpc_server.rb:124-131`,
  `:145-156`); `gems/connectrpc-async/spec/threaded_stream_grpc_spec.rb:25`
  relies on it.

Client response heads:

- The client reads a stream's head lazily, on the first `receive` or
  `headers` (`streaming/session_messages.rb:10-12`, `:114-121`), and also
  while it tries to recover a remote error after a send failure, whether or
  not one arrives (`streaming/session_completion.rb:8-25`). Core then validates it: Connect
  streams check status 200, content type and encoding
  (`streaming/session_io.rb:93-125`); gRPC checks fields, media type, an
  initial `grpc-status` and encoding, and accepts a trailers-only head
  (`streaming/strategy.rb:43-57`). hyper checks gRPC header fields before it
  returns the head to core
  (`gems/connectrpc-hyper/lib/connectrpc/hyper/exchange.rb:18-28`).
- A Connect unary client receives the whole response from `_Transport#call`
  (`lib/connectrpc/client.rb:113`) and reads it in `read_response`
  (`client.rb:321-327`); no unary transport reports its head before its body.
- Client shapes: `ThreadedTransport` and `PerCallTransport` offer gRPC unary
  and server streaming only
  (`gems/connectrpc-async/lib/connectrpc/async/threaded_transport.rb:370`,
  `async/per_call_transport.rb:131`); hyper offers every gRPC shape over
  HTTP/2 and none with `http2: false`
  (`gems/connectrpc-hyper/README.md:94-97`). The repository has no Ruby
  gRPC-Web client.

Request end:

- Request end is not observed. A client half-close goes through
  `Session#close_send`, which claims the close once and calls the exchange's
  `close_send` (`streaming/session_messages.rb:44-49`,
  `streaming/session_io.rb:39-45`). Unary and server-streaming calls close
  after their one request, and a send failure the call forgives is followed by
  the same close (`session_messages.rb:54-66`, `:91-99`). A client-streaming
  call closes through the same method before it reads its response
  (`streaming/client_execution.rb:108-113`), and a server-streaming call has
  closed before the application can abandon it
  (`client_execution.rb:64-70`). When the response
  terminal arrives first, `finish_transport` closes the send side itself
  (`session_completion.rb:111-114`).
- An exchange's `close_send` returning does not prove the upload ended
  cleanly. When the response's end comes before the writer's close, hyper
  resets the open upload with NO_ERROR and drops its unsent bytes, and a later
  close returns normally
  (`gems/connectrpc-hyper/ext/connectrpc_hyper/src/body.rs:26-32`); Async H2
  retires an open producer the same way
  (`gems/connectrpc-async/lib/connectrpc/async/stream_exchange.rb:60-72`); and
  `HTTP1Transport#close_send` never raises a writer failure
  (`async/http1_transport.rb:447-452`, `gems/connectrpc-async/README.md:1524-1525`).
  grpc-go's `CloseSend` likewise records the half-close without waiting for
  the write (linked below).
- The server sees a clean end of input in `receive_eof`, which sets `@eof`
  (`session_messages.rb:138-145`), from a handler's `receive` or from
  `request_complete?` for single-request methods (`session_messages.rb:25-35`).
  gRPC-Web reads its one message through the session but checks for end of
  input with `incoming.read(1)` directly (`grpc_web_server.rb:139-142`). A
  Connect unary server reads its body whole, before decode
  (`server.rb:341-346`), and a GET checks for an empty body (`server.rb:249`).

Connections:

- Only connectrpc-async's `Transport` family publishes connection events.
  `ConnectionEvent` carries `type`, `state`, `previous_state`, `outcome`,
  `duration` and the counts `active`, `draining`, `pending_calls` and
  `pending_bytes` (`gems/connectrpc-async/lib/connectrpc/async/connection_policy.rb:77-80`,
  `gems/connectrpc-async/README.md:1194-1215`). `active` counts connections
  that accept new calls and `draining` those that no longer do until their
  last call ends (`README.md:1203-1206`). The manager emits
  `:admission_rejected` when a call finds the count full
  (`async/connection_manager.rb:88-92`), emits after bookkeeping and swallows
  observer errors (`connection_manager.rb:447-490`). Core's
  `ConnectionObserver` reads only the structural `_ConnectionEvent` interface,
  without `pending_bytes` (`sig/connectrpc.rbs:928-938`), keeps one state and
  one set of counts per observer
  (`lib/connectrpc/metrics/connection_observer.rb:31-35`, `:70-81`), and
  changes its state gauge only on `:state_changed`
  (`connection_observer.rb:67-81`).
- An Async `Transport` serves one origin (`Transport.new(origin:, ...)`,
  `gems/connectrpc-async/README.md:200-207`). A hyper `Transport` takes no
  origin and pools per request origin
  (`gems/connectrpc-hyper/lib/connectrpc/hyper/transport.rb:28-44`,
  `gems/connectrpc-hyper/README.md:115-117`). Neither has an observer option:
  hyper's options are listed in `gems/connectrpc-hyper/README.md:78-88`, and
  `HTTP1Transport.new` takes none (`async/http1_transport.rb:13-14`).
- hyper also has `connections: :per_call`, which dials a connection per call,
  and `http2: false`, where each call dials its own HTTP/1.1 connection in
  parallel and at most two idle keep-alive connections stay pooled per origin
  (`gems/connectrpc-hyper/README.md:80-83`, `:172-182`). A default pooled
  transport can also hold HTTP/1.1 connections after ALPN chose it, and a
  retry can dial an unshared H2 connection beside a pooled one
  (`gems/connectrpc-hyper/ext/connectrpc_hyper/src/pool.rs:706-712`,
  `:825-831`); per-call mode dials inside the call (`pool.rs:658-659`).
- hyper keeps no per-dial verdict. A pooled H2 connection that ended before
  the server's preface counts as a failed dial only when a later waiter
  evaluates `Dialed::failure` (`pool.rs:222-235`, `:869-870`), and the pool
  installs the connection at handshake, before the preface
  (`pool.rs:985-1001`). The wire tap records the preface when it reads the
  server's SETTINGS (`wire.rs:112-117`, `:294`) and also marks the server
  started when its parser gives up (`wire.rs:272-277`). It records GOAWAY at
  `wire.rs:120`, `:298`. A connection's end fires its `closed` signal when its
  dispatcher drops (`src/conn.rs:335-345`); a GOAWAY or a server close leaves
  the connection in the pool until the next checkout retires it
  (`pool.rs:847-853`). A call's lease holds an `Active` guard
  (`pool.rs:375-385`), and a waiter that leaves a shared dial changes nothing
  about it (`pool.rs:15-17`).
- `HTTP1Transport` rejects a call when `max_requests` calls are open
  (`async/http1_transport.rb:138-143`).
- hyper's waits run without the GVL under `rb_protect`, and Rust never calls
  Ruby from a tokio worker or inside a nogvl body (D4,
  `docs/plans/hyper.md:107-124`;
  `gems/connectrpc-hyper/ext/connectrpc_hyper/src/gvl.rs:7`). A call wait
  returns promptly on a Ruby interrupt (`gvl.rs:190-192`); the teardown wait
  holds interrupts until its signal fires (`gvl.rs:334-340`). Shared dials,
  the idle reaper and connection drivers run as spawned tokio tasks
  (`pool.rs:683`, `:1003`, `:1041`; `src/conn.rs:615`), outside any caller's
  Ruby thread.

Sinks:

- The metrics layer records RPC instruments from `start`, the message
  callbacks and `finished` (`lib/connectrpc/metrics/subscriber.rb:51-86`),
  over the fixed instrument list in `metrics/definitions.rb:40-47`, and
  classifies non-processed decisions and code-less outcomes as rejections
  (`subscriber.rb:98-104`). Its `handling_seconds` histogram is always on,
  unlike go-grpc-middleware's opt-in one (`docs/plans/metrics.md:21-27`,
  `:137-139`).
- OTel keeps one span per RPC with fixed lifecycle attributes and no
  per-message events (`gems/connectrpc-otel/README.md:230-233`,
  `gems/connectrpc-otel/lib/connectrpc/otel/subscriber.rb:143-174`). Sentry
  writes the same facts as span data
  (`gems/connectrpc-sentry/lib/connectrpc/sentry/subscriber.rb:283-307`); its
  nested server span finishes at `processing_finished`
  (`gems/connectrpc-sentry/README.md:95-101`).

Upstream behaviour:

- grpc-go's `stats.Handler` reports RPC stats through `HandleRPC` and
  connection stats through `HandleConn`
  ([handlers.go#L53-L72](https://github.com/grpc/grpc-go/blob/v1.85.0/stats/handlers.go#L53-L72)).
- Server `OutHeader` fires after the head is queued on the transport's
  control buffer, not when it reaches the wire
  ([http2_server.go#L1059-L1093](https://github.com/grpc/grpc-go/blob/v1.85.0/internal/transport/http2_server.go#L1059-L1093)).
  A status with no head sent and no header metadata is written as one
  trailers-only HEADERS frame with no `OutHeader`, followed by `OutTrailer`
  ([http2_server.go#L1098-L1166](https://github.com/grpc/grpc-go/blob/v1.85.0/internal/transport/http2_server.go#L1098-L1166)).
- Client `InHeader` fires from the transport reader as soon as a valid
  HEADERS frame without END_STREAM arrives, whether or not the application
  reads; a trailers-only frame fires `InTrailer` instead, and a head that fails
  validation returns before either
  ([http2_client.go#L1640-L1694](https://github.com/grpc/grpc-go/blob/v1.85.0/internal/transport/http2_client.go#L1640-L1694)).
- `stats.Handler` has no request-end event. `CloseSend` queues the
  end-of-stream write, ignores its result and logs only a binary-log
  `ClientHalfClose`
  ([stream.go#L1162-L1190](https://github.com/grpc/grpc-go/blob/v1.85.0/stream.go#L1162-L1190)),
  and the server logs `ClientHalfClose` when the application's `RecvMsg`
  reads the end of the request
  ([stream.go#L1928-L1945](https://github.com/grpc/grpc-go/blob/v1.85.0/stream.go#L1928-L1945)).
- Server connections report `ConnBegin` and `ConnEnd`
  ([server.go#L1076-L1087](https://github.com/grpc/grpc-go/blob/v1.85.0/server.go#L1076-L1087)).
  A channel aggregates subchannel states: ready if any is ready, else
  connecting, else idle, else transient failure, which is also the state with
  no subchannels
  ([conn_state_evaluator.go#L34-L74](https://github.com/grpc/grpc-go/blob/v1.85.0/balancer/conn_state_evaluator.go#L34-L74)).
- connect-go interceptors see the client's response head lazily: `Receive`,
  `ResponseHeader` and `ResponseTrailer` block until the response is ready
  ([protocol_connect.go#L608-L653](https://github.com/connectrpc/connect-go/blob/v1.21.1/protocol_connect.go#L608-L653)).
  `CloseRequest` is the write side's half-close
  ([connect.go#L139-L160](https://github.com/connectrpc/connect-go/blob/v1.21.1/connect.go#L139-L160)),
  which a streaming interceptor can wrap; a handler sees the request end as
  `Receive` returning an error wrapping `io.EOF`
  ([connect.go#L72-L80](https://github.com/connectrpc/connect-go/blob/v1.21.1/connect.go#L72-L80)).

## Decisions

Each decision gives the chosen option first; Jim settled them all as
recommended (see [Settled questions](#settled-questions)). "Core fires" means
core calls the event at the named point; no host or transport calls it in
this plan.

### D1. Callback names and payloads

| Option | For | Against |
| --- | --- | --- |
| **A. `response_started(start)` and `request_ended(ended)`, each with a frozen `Data` record** (chosen, Q8) | Role-neutral names in the existing past-tense style (`message_sent`, `processing_finished`). A record can gain a field later without breaking a callback's arity. | Two new SPI records. |
| B. grpc-go names: `in_header` / `out_header` and a half-close pair | Direct upstream mapping. | The name depends on the role, so a subscriber that serves both roles handles four names for two facts; "header" suggests metadata, which the event never carries. |
| C. Positional arguments, as `message_sent(bytes)` | No records. | Any later fact breaks every implementation's arity. |

Records:

- `Instrumentation::ResponseStart = Data.define(:offset, :http_status)`.
- `Instrumentation::RequestEnd = Data.define(:offset)`.

`offset` is monotonic seconds (a Float) since the handle's start, the same
origin as `Completion#duration`. The handle starts just after the
subscribers' `start` callbacks, so an offset is measured from slightly later
than a span's start timestamp. `http_status` is the response head's HTTP
status as an Integer. Neither record carries headers, metadata, trailers,
payloads, peer addresses or exception text.

### D2. Server `response_started`

Decided: core fires once, when it commits the response head locally: for a
published head, after the host's publisher returns; for a returned response,
where core finishes building it. As `message_sent` already does, this means
local acceptance by the host or its buffer, not delivery, which grpc-go's
`OutHeader` also reports at queue time. `Completion#delivery` remains the
delivery fact.

| Protocol and path | Fire point | Hosts |
| --- | --- | --- |
| Connect unary success (POST and GET) | In `encode_response`, after `context.commit!` and before `message_sent` (`server.rb:385-386`) | Rack, Rails, Async, Falcon, Testing |
| Connect unary error or rejection | In `process_call`'s method `ensure`, before `processing_finished`, only when no exception escapes and the success point did not fire (`server.rb:213-224`) | The same |
| Connect streams | After the Connect publisher returns (`server_terminal.rb:109-110`) | Async (SS, CS, bidi); Falcon over H2 (SS, CS, bidi) and H1 (SS, CS) (`application.rb:172-177`) |
| gRPC, every shape | After `publish_grpc_snapshot`'s publisher returns (`grpc_server.rb:105-109`) | Async, Falcon over H2 |
| gRPC-Web, streamed and buffered (U, SS) | After `publish_web_snapshot` or `publish_web_fallback` publishes (`grpc_web_server.rb:180-192`, `:272-285`); the buffered capture is that same publisher (`:91`) | Async, Falcon, Rack, Rails, Testing |
| Native preflight rejections | Before `call_stream` or `call_grpc` returns its rejection, on the handle the host passed (`streaming/server.rb:14-23`, `grpc_server.rb:30-36`) | Async, Falcon |
| gRPC-Web preflight rejection | Before its `processing_finished`, with the status of the response returned (`grpc_web_server.rb:38-42`) | Every Web host |

Rejected, cancelled and failed responses:

- A rejection core renders (415, 405, 406, 505, an unknown method, a timeout
  error) commits a head, so it fires with that status. With no handle passed,
  nothing fires, as for every callback.
- A cancelled or deadline-expired call fires when core still renders and
  publishes its response, which carries the error. If the host has already
  reset the stream and the publisher raises, nothing fires.
- A failed publication fires nothing, matching `message_sent` after a failed
  emit. A gRPC-Web head that core rejected never reached the publisher, so
  only its fallback head fires.
- A head accepted locally whose response is then lost still counts, as its
  messages do: a buffered gRPC-Web aggregate that overflows at completion,
  and a Connect unary call whose cleanup raises after `encode_response`.
- Admission and host rejections (`decision: :admission_rejected` or
  `:host_rejected`) write no core head, so nothing fires. A sink that needs
  them reads `Completion#decision`, and `http_status` where the host set one;
  a stream refused at HEADERS has none.
- A CORS preflight starts no lifecycle at all, so no callback can fire.

Alternative: hosts fire when they write the head to the socket. Rejected:
Rack and Rails cannot see that write, the native hosts would each need a new
hook, and grpc-go itself reports queue acceptance.

### D3. Client `response_started`

Decided (Q1): core fires once, when it first holds a response head the
transport returned to it, before protocol validation, with the head's status:

| Protocol and path | Fire point | Transports and shapes |
| --- | --- | --- |
| Connect unary | When `_Transport#call` returns the response, before `read_response` validates it (`client.rb:113`, `:321-327`) | NetHTTP, Async `Transport`, `ThreadedTransport`, `PerCallTransport`, `HTTP1Transport`, hyper, Testing |
| Connect streams | When `leading` receives the head, before `validate_response_status` (`session_io.rb:80-106`) | Async `Transport` (SS, CS, bidi); `ThreadedTransport` and `PerCallTransport` (SS); `HTTP1Transport` (SS, CS); hyper (SS, CS, bidi over H2; SS, CS with `http2: false`) |
| gRPC | When `GRPCProtocol::Strategy#leading` receives the head, before field checks (`strategy.rb:43-44`) | Async `Transport` (every shape); `ThreadedTransport` and `PerCallTransport` (U, SS); hyper over H2 (every shape) |

Consequences, documented in the design and package guides:

- The event is lazy for streams, as connect-go's interceptor view is: core
  reads the head on the first `receive` or `headers`, or while it tries to
  recover a remote error after a send failure, whether or not one arrives. A bidi caller that sends before reading
  sees a later offset than the head's arrival. grpc-go fires `InHeader` from
  its reader instead; matching it needs every transport to report arrival
  (D3 alternative B).
- For unary transports the offset includes the body download, because
  `_Transport#call` returns status, headers and body together. It is time to
  the full response, not to its first byte.
- Firing before core's validation counts every head a transport returns,
  including a non-200 status and a head with the wrong content type. grpc-go's
  `InHeader` skips heads that fail validation; this event carries the HTTP
  status instead, so a sink can classify them. A head a transport rejects
  itself never reaches core and fires nothing: hyper's gRPC field check is
  one such case. This mirrors D2, where the server fires for every head it
  commits.
- A gRPC trailers-only head fires `response_started` (Q2). grpc-go reports
  it as `InTrailer` only. Here the event is the HTTP response head, not
  header metadata, and a trailers-only response still ends the caller's wait
  for a response.
- A transport that raises before returning a head, a call cancelled or
  abandoned before core reads the head, and a deadline that expires first
  fire nothing.

Alternatives:

| Option | For | Against |
| --- | --- | --- |
| **A. Core acceptance, as above** (chosen) | One rule for every transport; no transport SPI change; connect-go parity. | Lazy for streams; unary offset includes the body. |
| B. Transports report arrival, through the `TransportRequest#lifecycle` handle, first report wins | grpc-go parity for timing; true time to first byte for unary. | A new transport SPI on six transports. hyper's head arrives on a tokio worker, so it needs a timestamp handed across FFI and a clock shared with Ruby's `CLOCK_MONOTONIC`; its unary call returns head and body in one native wait today. |
| C. Fire only after validation | grpc-go's validity rule. | A proxy's 502 or a misconfigured server never counts as a response, though the caller did get one. |

B can follow later as an additive, per-transport refinement of the same event
without changing its meaning for subscribers.

### D4. `request_ended`

Decided: core fires once per call, when the request stream ends by the
caller's or handler's own action, on both roles.

| Role | Fire point | Applies to |
| --- | --- | --- |
| Client | In `Session#close_send`, when this call claims the close and the exchange's `close_send` returns without raising (`session_messages.rb:44-49`, `session_io.rb:39-45`); this covers an application's close and the implicit close after the one request of unary gRPC and server streams (`session_messages.rb:54-66`) | Connect streams and gRPC, on every streaming transport and shape in D3 |
| Server | When `receive_eof` first sets `@eof` (`session_messages.rb:138-145`), from `receive` or `request_complete?` | Connect streams and gRPC, on Async and Falcon |
| Server | When gRPC-Web's tail check reads end of input after the one message (`grpc_web_server.rb:139-142`) | gRPC-Web, on every Web host |

The client row also covers the close a client-streaming call makes before
reading its response (`client_execution.rb:108-113`). The client event means
core claimed the half-close and the exchange's `close_send` returned, as
`message_sent` means local acceptance and as grpc-go's `CloseSend` logs its
half-close whatever the write and any earlier send returned. It does not
prove that the upload ended cleanly or that the peer received the end: hyper
and Async H2 can retire an upload whose response ended first and still return
from the close, and `HTTP1Transport` reports writer failures through `write`
and `finish`, not `close_send`. A close after a failed send, forgiven or not,
still fires. The design guide says so.

Not fired:

- Connect unary, on either role. The client transport uploads the whole body
  inside `_Transport#call` and core never sees the upload finish; the server
  reads the body whole before decode, so the event would add nothing to
  `message_received`. connect-go's unary interceptors also have no
  `CloseRequest`.
- The client close that `finish_transport` makes when the response ended
  first (`session_completion.rb:111-114`): the caller never ended its upload,
  and connect-go's interceptor-visible `CloseRequest` likewise excludes its
  internal closes.
- A call abandoned before core closes its send side, and a close that
  raises. An event that fired before abandonment stays; a server-streaming
  call closes before the application sees its endpoint.
- A server handler that never reads to the end of its request. This follows
  grpc-go's binary log and connect-go's `Receive`, which see the end only when
  the application reads it.
- A server input that reports a peer reset. Phase 1 verifies that each host's
  input raises on a reset rather than returning end of input.

Alternative: fire Connect unary at the body read (server) and just before
`_Transport#call` (client). Rejected: the client point is not the upload's
end, and the server point precedes decode, so it would break the ordering
rule in D5.

### D5. Guarantees

The new callbacks follow the existing rules:

- Discovered once per observer in `Callbacks.discover`; an observer without
  them is unaffected. Each call is isolated by `safely`.
- Each fires at most once per call, through a latch set before notifying.
  The new callbacks check the terminal state before each observer's delivery,
  not once before the fan-out as `notify_message` does, so no delivery starts
  once `complete` has set `@terminal`. A callback already running in another
  fiber when the handle finishes can still return after `finished`. The
  existing message callbacks keep their entry-only check; tightening them is
  outside this plan.
- Ordering per role: `response_started` precedes the first `message_sent` on
  the server and the first `message_received` on the client; `request_ended`
  follows the last `message_sent` on the client and the last
  `message_received` on the server. Relative to `processing_finished`: native
  hosts deliver `response_started` first, because they hold processing
  completion until the work returns; on Rack, Rails and Testing a streaming
  or Web handler error delivers `processing_finished` first. A server may read
  the request end after responding. An observer that yields inside
  `response_started` can let another fiber of the same call send a message,
  so a later observer can see that `message_sent` first (Jim's decision on
  2026-12-10, during phase 1 review).
- Thread and fiber: the callbacks run where core performs the operation, as
  the message callbacks do: the handler's thread or task for a server head,
  the session's owning thread or reactor for client operations, possibly from
  separate read and write fibers. Recorders must be thread and fiber safe.
- Additive: no existing callback changes when it fires or what it receives.

### D6. Sinks

Metrics (`connectrpc/metrics`, Prometheus and Yabeda):

| Option | For | Against |
| --- | --- | --- |
| **A. New always-on histograms `<ns>_server_response_start_seconds` and `<ns>_client_response_start_seconds`** (chosen, Q3) | Follows the repository's always-on `handling_seconds`; labels `B` and the existing duration buckets; no new configuration. | Adds two histograms' series for every application on upgrade. |
| B. Opt-in, through a `Definitions` keyword | go-grpc-middleware makes its histograms opt-in. | A new option and a second exposition shape to test; the repository already chose always-on. |

Recorded from `response_started` with the labels the subscriber already
resolves for the call and `start.offset`. The histogram counts every committed
or received head, rejections included, so its count can exceed the processed
calls in `handled_total`; the README says so. No request-end metric: upload
duration is a trace fact, and a histogram per stream end has no dashboard use
that `handling_seconds` does not cover. Existing names, labels, buckets and
help text are unchanged; the exposition golden spec grows by the new series
only.

OTel: span attributes `connectrpc.response.start_offset` and
`connectrpc.request.end_offset` (double, seconds from the handle's start).
Each value is recorded when its event fires and written when the span
finishes, after the other attributes, because the SDK keeps the first
attributes set up to its count limit; an application that ends the span
before the lifecycle finishes loses them, as it loses the other terminal
attributes (Jim's decision on 2026-12-10, during phase 3 review). Attributes
match the existing `connectrpc.processing.duration` and are queryable; span
events would be the first events this adapter emits, against its README's
fixed attribute model (Q4).

Sentry: the same two keys as span data, set while the span is open. A nested
server span finishes at `processing_finished`, so it records no start offset
for a head published after that notification: on Rack, Rails and Testing, a
buffered gRPC-Web call that fails before core publishes its head, so any head
that error rendering publishes comes later. The README states that.

### D7. hyper connection observations

Decided (Q5): `ConnectRPC::Hyper::Transport.new(..., connection_observer:
nil)`, publishing `ConnectRPC::Hyper::ConnectionEvent` values that satisfy
core's `_ConnectionEvent`, so `ConnectionObserver` works unchanged.

This plan settles the contract: what each event and count means, how events
reach Ruby, and what phase 4 must prove. Where the native hooks go is phase
4's design, reviewed with its code. hyper already keeps per-lease accounting,
a GOAWAY flag, a dispatcher-close signal and a pool dial outcome (see
Verified facts), but no validated preface verdict, no per-attempt record and
no transport-wide snapshot. Four plan reviews showed that hook placement
depends on hyper and h2 internals that only the implementation and its
hold-point specs can settle, as `docs/plans/hyper.md` already does for
GOAWAY retries.

Transport change: phase 4 bounds the server's preface by `connect_timeout`.
Today the timeout ends at the client handshake and hyper exposes no
peer-SETTINGS boundary (`pool.rs:601-634`, `src/conn.rs:490-492`), so a peer
that completes the handshake and never sends SETTINGS leaves its callers
waiting until their own deadlines. As grpc-go's connect deadline covers the
preface read
([http2_client.go#L253-L275](https://github.com/grpc/grpc-go/blob/v1.85.0/internal/transport/http2_client.go#L253-L275)),
a connection whose preface has not arrived by `connect_timeout` from dial
start is closed and its dial fails with `:timeout`, failing its waiters as a
failed dial does. `docs/upgrading.md` records it.

Contract:

- Connections: every connection hyper dials counts, whatever the path: the
  shared pooled dial, an unshared H2 retry, a per-call connection, and
  HTTP/1.1 connections, including those a default transport uses after ALPN
  chose HTTP/1.1. Counts are defined by connection, not by constructor mode.
- Attempts: each started dial is one attempt, from dial start until its
  verdict or its abandonment. An attempt has exactly one of those ends, even
  when its future is dropped mid-flight, and the transport's `close` or drop
  settles any still open.
- Verdict `:ready`: an H2 connection is ready only after h2 has read and
  validated the server's SETTINGS, as grpc-go's client waits for its framer
  to read them
  ([http2_client.go#L1708-L1739](https://github.com/grpc/grpc-go/blob/v1.85.0/internal/transport/http2_client.go#L1708-L1739)).
  The wire tap's `started` flag is not that verdict: it is a conservative
  retry signal, set when the tap identifies a SETTINGS-shaped frame before h2
  validates it, and also when the tap gives up (`wire.rs:272-285`). An
  HTTP/1.1 connection is ready when its handshake returns. A connection the
  pool installed at handshake (`pool.rs:985-1001`) is not ready before then.
- Verdict failure: a remote end before `:ready` (a dial error, EOF, a TLS
  alert, a GOAWAY, invalid SETTINGS, or hyper retiring a connection it cannot
  use) or the preface deadline above. It publishes `:attempt_finished` with
  `:refused`, `:timeout`, `:tls`, `:protocol`, `:closed` or `:other`, and
  makes it the origin's last verdict.
- Every verdict publishes `:attempt_finished` with the duration from dial
  start to the verdict on Rust's monotonic clock, so
  `client_connection_attempt_seconds` records it
  (`connection_observer.rb:112-116`).
- Abandonment: a local end before the verdict: a call that owns its dial
  (per-call or unshared) cancelled or expired, the transport's `close` or
  drop, an unused pool dial, or a reaped connection. An abandonment publishes
  no `:attempt_finished`, records no duration and never becomes the origin's
  last verdict; it changes only state and counts, as Async publishes nothing
  for an abandoned attempt
  (`gems/connectrpc-async/lib/connectrpc/async/connection_manager.rb:411-418`).
  A pool waiter that leaves does not end the shared dial (`pool.rs:15-17`).
- Origin state: `ready` if it has a connection counted in `active`, else
  `connecting` if it has an attempt without a verdict or abandonment, else
  `transient_failure` if its last verdict failed, else `idle`. It leaves
  `transient_failure` when its next attempt starts. The Async H2 manager
  instead leaves it when its backoff window ends
  (`connection_manager.rb:211-218`); the hyper README states the difference.
- Transport state: its origins aggregated by grpc-go's rule (ready, else
  connecting, else idle, else transient failure). With no origins it is
  `idle`, where grpc-go reports transient failure: a new transport has not
  failed, and `ConnectionObserver` starts at `idle`. `close` publishes
  `closing` at once, with counts that stay live through the grace, and
  `closed` with zero counts once teardown publishes its outcome. A dropped
  driver publishes `closed` directly.
- `active` counts ready connections that admit calls: an admitting H2
  connection, an unshared H2 retry connection, a per-call connection, and an
  HTTP/1.1 connection leased or parked. For connections that serve one call
  at a time this is the meaning of a saturated H2 connection: open and not
  draining. The hyper README defines it.
- `draining` counts ready connections that stopped admitting (a GOAWAY,
  retirement or eviction) until their last stream ends. h2 can still answer
  streams it already holds after the dispatcher stops (`src/conn.rs:292-295`),
  so a connection stays counted until its last lease ends, not until its
  dispatcher exits. A connection that never became ready is never counted.
- `:connection_closed`: once per ready connection when it leaves the counts,
  except a connection `close` closes, for which Async also publishes none
  (`gems/connectrpc-async/README.md:1220-1226`). Its outcome is the first
  recorded reason in Async's outcomes: `:goaway`, `:closed`, and the
  keepalive timeout where hyper has one.
- `pending_calls` counts callers waiting for any dial, shared or their own,
  and drops when a waiter leaves.
- `:admission_rejected` is never published: hyper has no admission budgets.
  `pending_bytes` is absent: hyper reserves no request bytes, and core's
  interface does not read it.
- Every change to these facts reaches the snapshot below without later
  traffic, including a GOAWAY or server close on an idle pooled connection,
  which today leaves the connection pooled until the next checkout
  (`pool.rs:847-853`).

Delivery:

- Rust appends verdict and close events to a bounded FIFO and updates a
  snapshot of the aggregate state and counts, both under one transport-wide
  lock and without calling Ruby. The dispatcher copies what it publishes and
  releases the lock before it calls the observer.
- A Ruby dispatcher thread starts with the first call or dial of a transport
  given an observer, so construction still starts no thread or socket
  (`gems/connectrpc-hyper/README.md:73-74`). It waits with the call-wait
  machinery whose unblocking function returns on a Ruby interrupt
  (`gvl.rs:190-192`), never the teardown wait. With the GVL it drains the
  FIFO in order, then publishes the snapshot: `:state_changed` when the
  state differs from the state of the last `:state_changed` it published
  (its `previous_state` is that state), otherwise `:counts_changed` when the
  counts differ from the last event's. Discrete events carry the snapshot's
  counts at the moment they are published, as Async's events do, and never
  stand in for a state change, because `ConnectionObserver` moves its state
  gauge only on `:state_changed` (`connection_observer.rb:67-81`). It repeats
  until the FIFO is empty and the snapshot is published, so the last event
  always carries the current state and counts, even when traffic stops.
- A full FIFO drops the new discrete event and increments a drop count that
  the transport exposes. Attempt and close samples can therefore be lost
  under a stalled observer. State transitions coalesce whenever the
  dispatcher lags, so the transition counter can miss samples. The published
  state and counts still reach the transport's; an observer's gauges follow
  when its recorder succeeds, because `ConnectionObserver` does not retry a
  failed recording, as with Async.
- The dispatcher holds the shared queue and the observer, never the driver or
  the transport, so a transport whose observer does not reference it can
  still be garbage collected. An observer that references its transport
  keeps both alive until `close`; the README says so. When the driver closes
  or is dropped, Rust settles every open attempt, moves the snapshot to
  `closed` with zero counts, marks the queue closed and fires its signal; the
  dispatcher publishes that final snapshot and exits.
- A dispatcher thread that is killed is restarted by the transport's next
  call or `close`, and republishes the current snapshot first, as a
  `ThreadedTransport` replaces a dead owner.
- Fork: a forked child's new driver gets a new queue and snapshot owned by
  the child's PID, never reads the inherited queue, and its dispatcher
  publishes the child's initial `idle`, zero-count snapshot as its first
  event, so gauges inherited from the parent do not persist in the child.
  Observer `StandardError`s are swallowed, as Async does.

Phase 4 obligations: place the hooks against the pinned hyper and h2, list
them in the hyper README beside the GOAWAY internals it already tracks, add a
test-only reader of the snapshot and drop count, and prove the contract with
the hyper rows of the verification map, synchronised on the existing hold
points (`wire:settings`, `connect:handshaken`, `dispatcher:closed` and the
dial holds) rather than sleeps. Expected values in those specs come from the
peer and call lifecycle the spec drives, not from the transport's own
snapshot. Anything a phase 4 review finds beyond this contract is settled
there.

Phase 4 must also settle these points, which the final plan review raised
after the last D7 correction:

- Fork and restart publication: a child keeps lazy start, so its inherited
  gauges keep the parent's values until its first call or dial, and the
  README says so. A child or restarted dispatcher's first publication is an
  unconditional `:state_changed` (to `idle` with zero counts for a child,
  with `previous_state` from the inherited last-published state), before any
  event of its own; the fork and restart specs assert the recorder's state
  gauge, and restart is exercised through `close` as well as a call.
- Close publication: whether `closing` may coalesce into `closed` when
  teardown is immediate, and how a `close` before first use, which has no
  dispatcher yet, still delivers the final `closed` event.
- Preface deadline spec: spend a known part of the budget before the
  handshake completes, keep call deadlines beyond the dial deadline, and
  assert one `:timeout` verdict measured from the original dial start, so a
  timer restarted at handshake fails it.
- Invalid SETTINGS spec: a complete non-ACK SETTINGS frame that the tap
  recognizes and h2 rejects, such as one with a nonzero stream id, so an
  implementation that trusts the tap's ordinary SETTINGS signal fails it.
  The tap sets `started` at `wire.rs:272-300`, including `end_frame`.
- Documentation: the hyper README's `connect_timeout` row and its
  connections section describe the budget as ending at the HTTP/2
  handshake (`gems/connectrpc-hyper/README.md:84`) and change with the
  preface deadline; a configured keepalive can already end a silent peer's
  wait today, which the README states beside it.

Alternatives: settle the hook map in this plan (four review rounds each found
new hook-level faults that depend on code this plan does not change); report
a silent preface truthfully as `connecting` until the peer or caller gives up
(no transport change, but a dead peer never shows as a failure, unlike
grpc-go); derive state and counts from the pool's contents (a GOAWAY or a
server close leaves a dead connection pooled until the next checkout,
per-call and unshared connections are never pooled, and a waiter that leaves
changes nothing, so the gauges would stay stale); drain the events on the
next call's thread (no thread, but the same staleness while idle); a
blocking or unbounded queue (ties transport progress or memory to a slow
observer); or a pull API that sinks poll at scrape time (needs a sink change
and breaks "`ConnectionObserver` works unchanged"). All rejected.

Per-origin state is not reported: `ConnectionEvent` deliberately has no
address fields. An application that needs one series per origin uses one
transport per origin, as with Async.

Phase 4 notes (2026-12-10), where the implementation settles or departs from
this section:

- The `:ready` verdict for HTTP/2 is the first SETTINGS ACK the client offers
  to the socket. h2 0.4.20's `Connection::poll2` runs `Settings::poll_send`
  before it reads the next frame, and `poll_send` buffers the ACK only for
  SETTINGS that `Settings::load` validated and `recv_settings` stored. The
  dial itself waits for that verdict inside its existing setup timeout, so
  the preface deadline is measured from dial start.
- A GOAWAY read before the server's SETTINGS fails the dial (`:closed` for
  NO_ERROR, `:protocol` for an error code or a GOAWAY h2 rejects). A GOAWAY
  after the server's SETTINGS does not: the dial waits for the ACK, the
  connection is `:ready`, then it drains.
- Because the dial waits for the preface, nothing is pooled before its
  verdict. "A reap before the preface" in the abandonment row and in the
  contract's abandonment list cannot happen and has no spec, and the pool
  path that failed a dial's waiters for a connection ending before the
  preface (#208) is gone; the dial fails instead, with the same failure.
- "Even after the dispatcher exits" in the state-and-counts row cannot happen
  with hyper 1.13.0: after a graceful GOAWAY, hyper's `ClientTask` keeps
  running while a call's lease holds its request sender. The spec asserts
  `draining` 1 while the stream is held and `:connection_closed` when it
  ends. Counting by leases, not by the dispatcher, still covers the case if a
  later hyper exits earlier.
- Pool eviction in `claim` records no reason of its own: an unusable pooled
  connection already has the GOAWAY's or the dispatcher's reason. The idle
  reaper records `:closed`.
- `closing` may coalesce into `closed` when teardown is immediate; the last
  event is always `:state_changed` to `closed` with zero counts. A `close`
  before first use starts the dispatcher thread, which publishes `closed`. A
  forked child that closes before it built its own driver, or inherits the
  parent's pending close, starts a feed-less dispatcher, which publishes the
  child's reset to `idle`, then `closed`, both with zero counts. A `close`
  after the transport closed restarts a dispatcher this process started and
  that was killed before it delivered `closed`: on the process's own driver
  feed, or feed-less in a child that never built a driver. A process owns
  its dispatcher from its first start attempt, so a later call or `close`
  also retries a start that failed (`ThreadError`, or `FiberError` for the
  empty-storage fiber it starts from). A child never restarts its parent's
  dispatcher.
- A forked child's first dispatcher publishes `:state_changed` to `idle`
  with zero counts, `previous_state` the state stored in the observation the
  parent holds (its own, or one inherited from an earlier ancestor; nil when
  none stored one), before it reads the
  child's queue; a restart in the same process instead republishes the
  current snapshot. The reset counts as owed until the observer returned, so
  a dispatcher killed inside that callback has its restart deliver the reset
  again (at least once), with `idle` as `previous_state`.
  Fork is told from restart by the driver: one built while `@driver_pid`
  named another process is a fork.
- A dispatcher keeps the events it took and has not delivered, and removes
  each before it calls the observer, so a killed one delivers an event at
  most once. A restart in the same process delivers the remainder, with the
  last published state, then republishes the current state as one
  `:state_changed`, so a final `closed` stays the last event. It skips that
  republication when the last event already was the same state change with
  the same counts, such as a reset it just redelivered.
- The dispatcher thread is created from a blocking fiber with empty storage,
  so its root fiber, which runs the observer, never sees or retains the first
  caller's `Fiber[]` values, and a callback's `Fiber.yield` raises
  `FiberError` (swallowed) instead of ending the thread.
- An unshared dial opens its attempt before it counts in `pending_calls`;
  `claim` opens a pool dial's under the origin lock as it creates the dial,
  before any caller can join it, so a snapshot never shows a pending call on
  an idle origin.
- A per-call or unshared dial that returns after forced teardown started
  (the tracker refuses spawns, before `shutdown` fires) abandons its attempt,
  even if hyper's handshake finished and h2 offered its SETTINGS ACK. A
  `:ready` reached during the grace stays a verdict.
- A per-call HTTP/2 call whose TLS server chose HTTP/1.1 settles the
  connection `:ready` (HTTP/1.1 is ready at its handshake), then closes it
  unused, publishing `:connection_closed`; the call fails with the ALPN
  phrase, as pooled and unshared dials already settle through `park_h1`.
- With `permit_without_calls: true`, hyper's keepalive also probes a
  connection waiting for its preface, so a silent peer can end the dial
  before `connect_timeout`. The dispatcher records hyper's keepalive
  timeout, so that dial fails `:timeout` (`timed out`), as the preface
  deadline does.
- The GOAWAY-before-SETTINGS verdict specs hold the connection's dispatcher
  task, so only the tap's refusal can end the dial: hyper otherwise ends the
  connection on such a GOAWAY by itself, which would hide a missing
  refusal.
- New spec hold points: `wire:acked` (the verdict is recorded),
  `dial:unshared` (only unshared dials, before they dial), `dial:deciding`
  (only pool dials, after a successful dial and before the pooling decision)
  and `force:refused` (forced teardown, after it refuses spawns and before
  `shutdown` fires).
  The test-only reader is the native driver's `observation`
  (`[state, active, draining, pending_calls, attempts, dropped]`).

### D8. `HTTP1Transport`

Decided (Q6): yes, as its own phase. `HTTP1Transport.new(origin:, ...,
connection_observer: nil)` publishes the same `ConnectionEvent` type as the
H2 transports, from its reactor:

- `:attempt_finished` per dial verdict, with D7's abandonment rule.
- `:admission_rejected` when a call finds `max_requests` calls open
  (`http1_transport.rb:138-143`), as the H2 manager does for a full count. A
  call after `close` is not an admission rejection.
- `active` counts open connections outside retirement, whether leased or
  idle, the D7 meaning for connections that serve one call at a time;
  `draining` counts connections retiring toward the cap until their task
  joins; `pending_calls`
  counts callers waiting for a lease or a dial; `pending_bytes` is 0, since the
  transport reserves no request bytes.
- State by the D7 per-origin rule over its one origin.

The Async README's `active` definition gains the H1 sentence; the metric help
text is unchanged. Alternative: document that H1 publishes nothing. Rejected:
the observer contract lives in the same package and the transport already
tracks every count.

### D9. Server connection gauges

Decided (Q7): defer to a new issue, tracked in
[#283](https://github.com/jimeh/connectrpc-ruby/issues/283). A server hook
needs its own observer on the Async `Host`/`ServerSession` and Falcon, a label
other than `transport`, and a decision about Rack and Rails, which see no
connections. grpc-go's `ConnBegin`/`ConnEnd` is the reference for its shape.
It shares no code with D1-D8. Alternative: include it here, which would make
the plan's connection phase depend on server-session lifecycle work owned
elsewhere.

### D10. Contract

- Signatures (`sig/connectrpc.rbs`): interfaces `_ObserverResponseStarted`
  and `_ObserverRequestEnded`, the `ResponseStart` and `RequestEnd` records,
  and the `_Subscriber` comment listing optional callbacks. The handle's new
  firing methods stay internal (`typecheck/internal/core.rbs`), as
  `begin_processing` is. hyper's keyword, `ConnectionEvent` and drop count go
  in `gems/connectrpc-hyper/sig/connectrpc-hyper.rbs`; `HTTP1Transport`'s
  keyword in `gems/connectrpc-async/sig/connectrpc-async.rbs`.
- Inventory (`typecheck/surface.json`): the records as `spi`, like
  `Outcome`; the private `Callbacks` members and handle methods as
  `internal`; the new metric instruments through `Definitions`; the hyper and
  `HTTP1Transport` keywords, hyper's `ConnectionEvent` and drop count as
  `supported`. `rbs:check` and `rbs:package` with installed caller fixtures
  for an observer implementing the new callbacks, a hyper observer and an
  `HTTP1Transport` observer.
- `docs/support.md`: the "Server hosting and observation" SPI bullet gains the
  two callbacks and records with a "Since" marker; the qualified-environment
  rows for Prometheus and hyper gain the new evidence.
- `docs/design.md`, "RPC lifecycle observation": the D2-D5 rules, including
  local acceptance for both events.
- `docs/upgrading.md`: under the newest unreleased heading when each phase
  lands, one entry per phase: the new callbacks (no action needed); the new
  histograms (new series on scrape); the new observer keywords; and hyper's
  preface deadline (a peer that completes the handshake but never sends
  SETTINGS now fails its dial at `connect_timeout` instead of holding callers
  until their own deadlines). No breaking change and no `!` commit.
- Package READMEs: metrics, OTel and Sentry for D6; hyper and Async for D7 and
  D8.

Alternative: a versioned callback set that subscribers opt into. Rejected:
optional discovered callbacks are already additive, and a version flag would
be the only one in the lifecycle.

## Non-goals

Transport-reported head arrival (D3 B); trailer events (`InTrailer` /
`OutTrailer`); per-message timing; request-end metrics; proof of peer receipt
for either event; server connection gauges (D9); a per-origin label for
hyper; changing existing callbacks, metrics or span attributes; OTel span
events.

## Phases

| Phase | PR | Depends on |
| --- | --- | --- |
| 1 | Core lifecycle events: D1-D5 and D10 for core, with the host and transport specs in each owning package | None |
| 2 | Metrics sink: `connectrpc/metrics` histograms, Prometheus and Yabeda | 1 |
| 3 | OTel and Sentry sinks | 1 |
| 4 | hyper connection observer and preface deadline (D7) | None |
| 5 | `HTTP1Transport` connection observer (D8) | None |

Phases 2 and 3 may ship in either order; phases 4 and 5 are independent of
everything else. D9 is tracked in
[#283](https://github.com/jimeh/connectrpc-ruby/issues/283). Alternative: one
PR per package touched, so phase 1 splits by host. Rejected: the fire points
share one latch and one ordering rule, which a single core PR specs together.

## Verification map

Every spec uses real hosts and transports and waits on events a recording
subscriber or observer feeds, under a bounded deadline. Each case asserts
the exact count of each new callback per role, one or zero, never "at most
one". Absence specs first prove the call started (its `start` or
`processing_finished` entry), then assert no event by the call's `finished`.
A CORS preflight has no lifecycle, so its spec asserts the completed
preflight response and an empty subscriber log. Alternative: fake hosts and
transports. Rejected: the fire points depend on each host's publication and
each transport's head and close behaviour.

| Concern | Evidence |
| --- | --- |
| Server fire points and statuses: Connect unary POST and GET success, an error, and 415 and 405 rejections; Connect SS, CS and bidi; gRPC U and bidi; gRPC-Web streamed and buffered, including a rejected head and its fallback; native stream, gRPC and Web preflight rejections | A recording subscriber that logs callback names and payloads, on real hosts in each owning package: core host-neutral `Server#call`, `rack:test` over rackup/WEBrick, `test:rails`, `async:test` over h2c, `falcon:test` over H1 and H2, `testing:test` |
| Client fire points: NetHTTP, Async `Transport`, `ThreadedTransport`, `PerCallTransport`, `HTTP1Transport`, hyper pooled, `per_call` and `http2: false`, Testing, each over the shapes D3 lists; a non-200 head; grpc-go's trailers-only error; a send-failure recovery read | Real transports against the Ruby hosts and the pinned Go peer (`hyper:peer`, `async:interop:grpc`) |
| Exact sequences: for each protocol and role, on unary and streaming paths, the full callback log has exactly one `response_started`, exactly one or exactly zero `request_ended` as D4 says for that path and role, and the D5 order against `message_sent`, `message_received` and `processing_finished` (native and Rack variants) | Whole-log assertions on the real pairs above; one representative perturbation (moving the Connect unary success point after `message_sent`) fails the server sequence spec |
| Request end: client explicit close on CS and bidi, the close before a CS response, implicit close on gRPC U and SS, a close after a forgiven and after an unforgiven send failure, and an SS call abandoned after its close (the event stays); server EOF read by a CS handler, by `request_complete?` for gRPC U and SS, and by the gRPC-Web tail check on a native and a buffered host | The same real pairs; the event is awaited on a queue the subscriber feeds |
| Absence: admission-rejected H2 stream, Falcon H1 host rejection, a raising head publisher, a hyper gRPC head with invalid fields, a client abandoning before reading the head, a server ending a bidi call before the client closes (the `finish_transport` close), a raising close, a CS handler that never reads to EOF, a peer reset mid-upload on an Async H2 server, Connect unary request end | Each spec proves the call started, then asserts no event by `finished` |
| CORS preflight: no lifecycle | The completed preflight response and an empty subscriber log, on Rack and a native host |
| Once-only and nothing after `finished`: the latch and the per-observer terminal check | Core `Handle` specs that invoke the firing methods twice and after `complete`, since a kept endpoint raises before reaching the guard; and two observers where the first yields during `response_started` and hands off to a fiber that completes the handle, asserting the second observer's callback never runs after `finished` |
| Isolation: a raising and a missing callback leave the RPC and other subscribers unchanged | Core spec, plus `otel:verify` unchanged |
| Metrics: names, labels, buckets, unchanged existing series, a rejection counted in the new histogram | Prometheus exposition golden spec, Yabeda testing-adapter spec |
| OTel and Sentry attributes, and the Rack nested-span limit | `otel:test`, `sentry:test` with the real SDKs |
| hyper verdicts: refused; ready, with a valid preface held back at `wire:settings` showing `connecting`, zero `active` and no `:attempt_finished` until it is released; durations for a success and a failure that each include a hold placed between the handshake and the preface; a GOAWAY with a nonzero stream id and one shorter than 8 bytes before SETTINGS (the tap's give-up branch), and a complete but invalid first SETTINGS frame (each a failed verdict, never `ready`); a peer that completes TLS and never sends SETTINGS (`:timeout` at `connect_timeout`, waiters failed); preface failure in pooled and per-call modes | `hyper:test` against the Go peer and scripted local peers, with `ConnectionObserver` and a fake recorder; each outcome awaited with a bounded poll of the observed condition |
| hyper abandonment: after an observed dial start, a per-call dial cancelled and one whose deadline expires mid-dial, a per-call call cancelled after the handshake but before SETTINGS, an unused pool dial, a reap before the preface, and `close` and garbage collection while a pool dial is held at its dial hold: each publishes zero `:attempt_finished`, leaves `connecting`, never reaches `transient_failure` and leaves zero `pending_calls`; a shared dial still reaches its verdict after one waiter leaves | The same |
| hyper state and counts: a GOAWAY and a server close on an idle pooled connection with no later call (state and counts change without traffic); a GOAWAY while the last stream is held (`active` 0, `draining` 1, state not `ready`, then `:connection_closed` when the stream ends, even after the dispatcher exits); idle close; `close` with a call in flight (`closing` with live counts through the grace, then `closed` with zero counts and no `:connection_closed` for connections `close` closed); aggregate state over two origins including a failed origin recovering; an unshared retry connection; `per_call` and `http2: false` counts; HTTP/1.1 fallback under the default configuration; a successful dial with no later traffic leaves the recorder `ready` | The same |
| hyper lifecycle: construction starts no thread; garbage collection of a transport whose observer does not reference it ends the dispatcher; an observer that references it keeps it until `close`; a killed dispatcher restarts on the next call and republishes; fork from a parent that published `ready` with one active connection: the child publishes `idle` and zero counts without traffic, replays no parent event, and the parent's connection stays usable | The same |
| hyper convergence: hold the observer on a latch the spec controls while traffic continues (proving the lock is released before the observer runs), overflow the FIFO, stop all traffic in a state the spec knows from the peer and call lifecycle, release the latch, then assert the recorder shows that state and those counts and the drop count is positive | `hyper:test` on both supported Ruby versions |
| `HTTP1Transport` observer: dial outcomes, leased and idle counts, retirement, `:admission_rejected` at `max_requests` | `async:test` over H1 TCP and TLS |
| Contract | `rbs:check`, `rbs:package`, each package's `verify`, `mise run verify`, `rack:verify` |

## Settled questions

Jim accepted every recommendation on 2026-12-09:

1. Q1, client head timing (D3): core acceptance, lazy for streams and
   including the body for unary. Transport-reported arrival is deferred.
2. Q2, trailers-only and rejected client heads (D3): fire for every head core
   receives, including trailers-only and non-200, before validation.
3. Q3, metrics (D6): always-on histograms named
   `<ns>_{server,client}_response_start_seconds`, with no request-end metric.
4. Q4, OTel and Sentry (D6): span attributes and span data, not span events.
5. Q5, hyper (D7): an opt-in dispatcher thread, aggregate state by grpc-go's
   rule, and `admission_rejected` never published.
6. Q6, `HTTP1Transport` (D8): the same observer contract, in its own phase.
7. Q7, server connection gauges (D9): deferred to #283.
8. Q8, names (D1): `response_started` and `request_ended`, with `Data`
   records.

The plan reviews then refined how these answers are carried out, without
changing any of them:

- D2 fires the Connect unary success head before `message_sent`, and names
  fire points for native preflight rejections.
- D4 adds the gRPC-Web tail check, and defines the client event as core's
  claimed half-close, following grpc-go's `CloseSend`, which logs it whatever
  earlier sends returned. It excludes only the terminal-driven close and a
  close before which the call was abandoned.
- D5 checks the terminal state before each observer's delivery.
- D7 settles the contract and leaves hook placement to phase 4 (Jim's
  decision on 2026-12-10, after three review rounds found hook-level faults):
  `ready` only after a validated preface, at most one attempt per dial with
  local abandonment never a failure, connections counted until their last
  lease, durations from dial start, and a snapshot published last so gauges
  converge after overflow and without traffic. An empty transport reports
  `idle`, where grpc-go's rule gives transient failure.
- After a fourth review round, Jim chose on 2026-12-10 to apply its findings
  as one final D7 correction and to have phase 4 bound the server's preface
  by `connect_timeout` (grpc-go parity), reported as a `:timeout` verdict.
  D7 now defines origin readiness by `active`, `connecting` by open attempts,
  abandonment as publishing no attempt event, close as `closing` with live
  counts and no `:connection_closed` for the connections it closes, a fresh
  publication in a forked child, and a dispatcher that starts lazily and
  restarts after being killed. Later D7 concerns go to phase 4's review;
  the points the final review raised are listed in D7 under "Phase 4 must
  also settle".
- D8 publishes `:admission_rejected` at the `max_requests` cap, because
  `HTTP1Transport` does reject calls there.
