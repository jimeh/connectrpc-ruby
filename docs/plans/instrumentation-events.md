# Instrumentation: response start, request end and transport connections

Status: plan, decisions settled with Jim on 2026-12-09; tracked in
[#270](https://github.com/jimeh/connectrpc-ruby/issues/270). Base: `b3135f3`.
Branch: `docs/instrumentation-events-plan`. This PR adds no library code; each
phase below ships as its own PR, and its upgrading notes go under the newest
unreleased heading when it lands. File and line references are to `b3135f3` unless
they name another revision. Upstream references are grpc-go v1.85.0 and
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

Current behaviour:

- The lifecycle has six optional observer callbacks, discovered once per
  observer through the private `Callbacks` record: `attach`, `detach`,
  `processing_finished`, `finished`, `message_received` and `message_sent`
  (`lib/connectrpc/instrumentation.rb:18-35`). Each runs under
  `Instrumentation#safely`, which reports a `StandardError` to `on_error` and
  continues (`instrumentation.rb:68-77`). The message callbacks return early
  once the handle is terminal (`instrumentation.rb:283-291`), and `complete`
  sets `@terminal` before it notifies `finished` (`instrumentation.rb:297-304`).
  A handle has no internal synchronization: hosts call it from one thread or
  fiber at a time (`instrumentation.rb:112-114`).
- The handle records its start on the monotonic clock when it is created
  (`instrumentation.rb:128`, `:262`), and `Completion#duration` is measured
  from that point (`instrumentation.rb:300-302`).
- `docs/design.md:665-679` documents the message callbacks: send means local
  acceptance, not peer receipt; nothing fires after the terminal finish; and
  callbacks run on the session's owning thread or reactor, possibly from
  separate read and write fibers.
- The server never reports its response head. Streaming, gRPC and gRPC-Web
  responses publish their head through a host `publish` callable that core
  invokes: `StreamingContext#publish_snapshot` marks the attempt, calls the
  publisher, then marks the head published
  (`lib/connectrpc/streaming/streams.rb:57-63`); the Connect stream publisher
  is built in `server_terminal.rb:109-110`, gRPC's in
  `grpc_server.rb:105-109` and gRPC-Web's in `grpc_web_server.rb:180-192`,
  with a protocol-only fallback head for a head core rejected
  (`grpc_web_server.rb:272-285`). A message send publishes the head first
  (`streaming/session_messages.rb:179-183`), and the terminal publishes it when
  no message did (`server_terminal.rb:7-20`, `grpc_server.rb:145-156`,
  `grpc_web_server.rb:205-224`). A failed publication is never retried
  (`streams.rb:55-56`).
- Connect unary and the buffered gRPC-Web unary path return a whole
  `TransportResponse` to the host. Connect unary builds it in
  `Server#process_call` and observes `processing_finished` in that method's
  `ensure` (`lib/connectrpc/server.rb:166-226`); buffered gRPC-Web captures the
  head through its own publisher and returns it with the body
  (`grpc_web_server.rb:83-100`). Rack and Rails return that response as a Rack
  triple (`gems/connectrpc-rack/lib/connectrpc/rack.rb:34-50`), and the native
  Async application hands a published head to its response task
  (`gems/connectrpc-async/lib/connectrpc/async/application.rb:183-187`).
- Ruby servers never send a gRPC trailers-only response: the terminal always
  publishes a head with `end_stream: false` first (`grpc_server.rb:124-131`,
  `:145-156`); `gems/connectrpc-async/spec/threaded_stream_grpc_spec.rb:25`
  relies on it.
- The client reads a stream's head lazily, on the first `receive` or
  `headers` (`streaming/session_messages.rb:10-12`, `:114-121`). Core then
  validates it: Connect streams check status 200, content type and encoding
  (`streaming/session_io.rb:93-125`); gRPC checks fields, media type, an
  initial `grpc-status` and encoding, and accepts a trailers-only head
  (`streaming/strategy.rb:43-57`). A Connect unary client receives the whole
  response from `_Transport#call` (`lib/connectrpc/client.rb:113`) and reads
  it in `read_response` (`client.rb:321-327`); no unary transport reports its
  head before its body.
- Request end is not observed. A client half-close goes through
  `Session#close_send`, which claims the close once and calls the exchange's
  `close_send` (`streaming/session_messages.rb:44-49`,
  `streaming/session_io.rb:39-45`); unary and server-streaming calls close
  after their one request (`session_messages.rb:54-66`). The server sees a
  clean end of input in `receive_eof`, which sets `@eof`
  (`session_messages.rb:138-145`), from a handler's `receive` or from
  `request_complete?` for single-request methods (`session_messages.rb:25-35`).
  A Connect unary server reads its body whole, before decode
  (`server.rb:341-346`), and a GET checks for an empty body
  (`server.rb:249`).
- Only connectrpc-async's `Transport` family publishes connection events.
  `ConnectionEvent` carries `type`, `state`, `previous_state`, `outcome`,
  `duration` and the counts `active`, `draining`, `pending_calls` and
  `pending_bytes` (`gems/connectrpc-async/lib/connectrpc/async/connection_policy.rb:77-80`,
  `gems/connectrpc-async/README.md:1194-1215`). The manager emits after
  bookkeeping and swallows observer errors
  (`async/connection_manager.rb:447-490`). Core's `ConnectionObserver` reads
  only the structural `_ConnectionEvent` interface, without `pending_bytes`
  (`sig/connectrpc.rbs:928-938`), and keeps one state and one set of counts
  per observer (`lib/connectrpc/metrics/connection_observer.rb:31-35`,
  `:70-81`).
- An Async `Transport` serves one origin (`Transport.new(origin:, ...)`,
  `gems/connectrpc-async/README.md:200-207`). A hyper `Transport` takes no
  origin and pools per request origin
  (`gems/connectrpc-hyper/lib/connectrpc/hyper/transport.rb:28-44`,
  `gems/connectrpc-hyper/README.md:115-117`). Neither hyper nor
  `HTTP1Transport` has an observer
  (`gems/connectrpc-hyper/README.md:105-107`).
- hyper's waits run without the GVL under `rb_protect`, and Rust never calls
  Ruby from a tokio worker or inside a nogvl body (D4,
  `docs/plans/hyper.md:107-124`;
  `gems/connectrpc-hyper/ext/connectrpc_hyper/src/gvl.rs:7`). Shared dials,
  the idle reaper and connection drivers run as spawned tokio tasks
  (`gems/connectrpc-hyper/ext/connectrpc_hyper/src/pool.rs:683`, `:1003`,
  `:1041`; `src/conn.rs:615`), outside any caller's Ruby thread.
- The metrics layer records RPC instruments from `start`, the message
  callbacks and `finished` (`lib/connectrpc/metrics/subscriber.rb:51-86`),
  over the fixed instrument list in `metrics/definitions.rb:40-47`. Its
  `handling_seconds` histogram is always on, unlike go-grpc-middleware's
  opt-in one (`docs/plans/metrics.md:21-27`, `:137-139`).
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
- `stats.Handler` has no request-end event. `CloseSend` logs only a binary-log
  `ClientHalfClose`
  ([stream.go#L1162-L1190](https://github.com/grpc/grpc-go/blob/v1.85.0/stream.go#L1162-L1190)),
  and the server logs `ClientHalfClose` when the application's `RecvMsg`
  reads the end of the request
  ([stream.go#L1928-L1945](https://github.com/grpc/grpc-go/blob/v1.85.0/stream.go#L1928-L1945)).
- Server connections report `ConnBegin` and `ConnEnd`
  ([server.go#L1076-L1087](https://github.com/grpc/grpc-go/blob/v1.85.0/server.go#L1076-L1087)).
  A channel aggregates subchannel states: ready if any is ready, else
  connecting, else idle, else transient failure
  ([conn_state_evaluator.go#L34-L74](https://github.com/grpc/grpc-go/blob/v1.85.0/balancer/conn_state_evaluator.go#L34-L74)).
- connect-go interceptors see the client's response head lazily: `Receive`,
  `ResponseHeader` and `ResponseTrailer` block until the response is ready
  ([protocol_connect.go#L608-L653](https://github.com/connectrpc/connect-go/blob/v1.21.1/protocol_connect.go#L608-L653)).
  `CloseRequest` is the write side's half-close
  ([connect.go#L139-L160](https://github.com/connectrpc/connect-go/blob/v1.21.1/connect.go#L139-L160)),
  which a streaming interceptor can wrap; a handler sees the request end as
  `Receive` returning `io.EOF`.

## Decisions

Each decision gives the chosen option first; Jim settled them all as
recommended (see [Settled questions](#settled-questions)). "Core fires" means
core calls the event at the named point; no host or transport calls it in this
plan.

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
origin as `Completion#duration`. `http_status` is the response head's HTTP
status as an Integer. Neither carries headers, metadata, trailers, payloads,
peer addresses or exception text.

### D2. Server `response_started`

Decided: core fires once, when it commits the response head: after the
host's publisher returns for a published head, and after the response is
final for a returned one. This matches grpc-go's `OutHeader`, which fires
after the head is queued locally, and the existing rule that `message_sent`
means local acceptance.

| Protocol and path | Fire point | Hosts |
| --- | --- | --- |
| Connect unary (POST and GET) | `Server#process_call`'s `ensure`, once the `TransportResponse` is final, before `processing_finished` (`server.rb:216-224`) | Rack, Rails, Async, Falcon, Testing |
| Connect streams (SS, CS, bidi) | After the Connect publisher returns (`server_terminal.rb:109-110`) | Async, Falcon H1 and H2 |
| gRPC, every shape | After `publish_grpc_snapshot`'s publisher returns (`grpc_server.rb:105-109`) | Async, Falcon H2 |
| gRPC-Web streamed (U, SS) | After `publish_web_snapshot` or `publish_web_fallback` publishes (`grpc_web_server.rb:180-192`, `:272-285`) | Async, Falcon |
| gRPC-Web buffered unary | When the capturing publisher records the head (`grpc_web_server.rb:91`) | Rack, Rails, Testing |

Rejected, cancelled and failed responses:

- A pre-processing rejection that core renders (415, 405, an unknown method,
  a timeout error) commits a head, so it fires with that status.
- A cancelled or deadline-expired call fires when core still renders and
  publishes its response, which carries the error. If the host has already
  reset the stream and the publisher raises, nothing fires.
- A failed publication fires nothing, matching `message_sent` after a failed
  emit. A gRPC-Web head that core rejected never reached the publisher, so
  only its fallback head fires.
- Admission and host rejections (`decision: :admission_rejected` or
  `:host_rejected`) and CORS preflights write no core head. Nothing fires;
  `Completion#http_status` already carries the host's status.

Alternative: hosts fire when they write the head to the socket. Rejected:
Rack and Rails cannot see that write, the native hosts would each need a new
hook, and grpc-go itself reports queue acceptance.

### D3. Client `response_started`

Decided (Q1): core fires once, when it first holds the
response head the transport returned, before protocol validation, with the
head's status:

| Protocol and path | Fire point | Transports |
| --- | --- | --- |
| Connect unary | When `_Transport#call` returns the response, before `read_response` validates it (`client.rb:113`, `:321-327`) | NetHTTP, Async `Transport`, `ThreadedTransport`, `PerCallTransport`, `HTTP1Transport`, hyper, Testing |
| Connect streams | When `leading` receives the head, before `validate_response_status` (`session_io.rb:80-106`) | Async `Transport`, `ThreadedTransport` and `PerCallTransport` (SS), `HTTP1Transport` (SS, CS), hyper |
| gRPC, every shape | When `GRPCProtocol::Strategy#leading` receives the head, before field checks (`strategy.rb:43-44`) | The same Async transports and hyper over H2 |

Consequences, documented in the design and package guides:

- The event is lazy for streams, as connect-go's interceptor view is: core
  reads the head on the first `receive` or `headers`. A bidi caller that sends
  before reading sees a later offset than the head's arrival. grpc-go fires
  `InHeader` from its reader instead; matching it needs every transport to
  report arrival (D3 alternative B).
- For unary transports the offset includes the body download, because
  `_Transport#call` returns status, headers and body together. It is time to
  the full response, not to its first byte.
- Firing before validation counts every head the server or a proxy sent,
  including a non-200 status and a head with the wrong content type. grpc-go's
  `InHeader` skips heads that fail validation; this event carries the HTTP
  status instead, so a sink can classify them. This mirrors D2, where the
  server fires for every head it commits.
- A gRPC trailers-only head fires `response_started` (Q2).
  grpc-go reports it as `InTrailer` only. Here the event is the HTTP
  response head, not header metadata, and a trailers-only response still ends
  the caller's wait for a response.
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

Decided: core fires once, at the clean end of a request stream, on both
roles. It never fires for a failed, reset or cancelled upload.

| Role | Fire point | Applies to |
| --- | --- | --- |
| Client | After the exchange's `close_send` returns (`session_io.rb:39-45`), including the implicit close after the one request of unary gRPC and server streams (`session_messages.rb:54-66`) | Connect streams and gRPC of every shape, on every streaming transport |
| Server | When `receive_eof` first sets `@eof` on a server session (`session_messages.rb:138-145`) | Connect streams, gRPC and gRPC-Web, on Async and Falcon |

Not fired:

- Connect unary, on either role. The client transport uploads the whole body
  inside `_Transport#call` and core never sees the upload finish; the server
  reads the body whole before decode, so the event would add nothing to
  `message_received`. connect-go's unary interceptors also have no
  `CloseRequest`.
- A server handler that never reads to the end of its request. This follows
  grpc-go's binary log and connect-go's `Receive`, which see the end only when
  the application reads it.
- A forgiven send whose close then fails (`session_messages.rb:91-99`).

Alternative: fire Connect unary at the body read (server) and just before
`_Transport#call` (client). Rejected: the client point is not the upload's
end, and the server point precedes decode, so it would break the ordering
rule in D5.

### D5. Guarantees

The new callbacks follow the existing rules:

- Discovered once per observer in `Callbacks.discover`; an observer without
  them is unaffected. Each call is isolated by `safely`.
- Each fires at most once per call, through a latch set before notifying,
  and never after the terminal `finished` (`@terminal` guard, as
  `notify_message` has).
- Ordering per role: `response_started` precedes the first message the
  server sends and the first message the client receives; `request_ended`
  follows the last message the client sends and the last message the server
  receives. Both may come before or after `processing_finished`: a streaming
  error observes `processing_finished` before publishing the head
  (`server_terminal.rb:13-15`), and a server may read the request end after
  responding.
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

Recorded from `response_started` with the call's base labels and
`start.offset`. No request-end metric: upload duration is a trace fact, and a
histogram per stream end has no dashboard use that `handling_seconds` does
not cover. Existing names, labels, buckets and help text are unchanged; the
exposition golden spec grows by the new series only.

OTel: span attributes `connectrpc.response.start_offset` and
`connectrpc.request.end_offset` (double, seconds since the span's RPC start),
set when the event fires while the span records. Attributes match the
existing `connectrpc.processing.duration` and are queryable; span events
would be the first events this adapter emits, against its README's fixed
attribute model (Q4).

Sentry: the same two keys as span data, set while the span is open. A nested
server span finishes at `processing_finished`, so a head published after it
(a streaming error) is not recorded; the README states that.

### D7. hyper connection observations

Decided (Q5): `ConnectRPC::Hyper::Transport.new(...,
connection_observer: nil)`, publishing `ConnectRPC::Hyper::ConnectionEvent`
values that satisfy core's `_ConnectionEvent`, so `ConnectionObserver` works
unchanged.

Delivery: Rust appends each event to a bounded per-driver queue on the
tokio worker that produced it. A Ruby dispatcher thread, started only when an
observer is given, waits for events with the existing nogvl wait and its
signal-only unblocking function, then calls the observer with the GVL. Rust
never calls Ruby. The thread holds the queue and observer but not the
transport, so the transport can still be garbage collected; it ends when the
driver closes or is dropped. A forked child gets a new dispatcher with its
new driver (the PID check already replaces the driver). When the queue is
full, the newest event that is not a state change is dropped and counted; the
next delivered event still carries the current counts, so gauges recover, but
a dropped `:attempt_finished` is not counted. Observer `StandardError`s are
swallowed, as Async does.

The truthful subset:

| Field or type | hyper |
| --- | --- |
| `:attempt_finished` | Every dial, shared or per call: `:ready`, `:refused`, `:timeout`, `:tls`, `:protocol` (including a connection that ends before the server preface), `:closed` or `:other`, with its duration |
| `:state_changed` | The transport's aggregate over its origin pools, by grpc-go's rule: `ready` if any pool has an admitting connection, else `connecting` if a dial runs, else `idle`, else `transient_failure` (the last dial failed and nothing is pooled); `closing` and `closed` only from `Transport#close` |
| `:counts_changed`, `:connection_closed` | As Async, summed over origins: `active` admitting connections, `draining` connections after GOAWAY with streams left, `pending_calls` callers waiting for a dial |
| `:admission_rejected` | Never: hyper has no admission budgets |
| `pending_bytes` | Absent; hyper reserves no request bytes, and core's interface does not read it |

Alternatives: drain the queue on the next call's thread (no thread, but idle
GOAWAYs, idle-timeout closes and a late dial outcome stay unpublished until
traffic resumes, so gauges are stale); or a pull API that sinks poll at
scrape time (needs a sink change and breaks "`ConnectionObserver` works
unchanged"). Both rejected.

Per-origin state is not reported: `ConnectionEvent` deliberately has no
address fields. An application that needs one series per origin uses one
transport per origin, as with Async.

### D8. `HTTP1Transport`

Decided (Q6): yes, as its own phase.
`HTTP1Transport.new(origin:, ..., connection_observer: nil)` publishes the
same `ConnectionEvent` type as the H2 transports, from its reactor:
`:attempt_finished` per dial; `active` counts leased and reusable idle
connections, `draining` connections retiring toward the cap until their task
joins, `pending_calls` callers waiting for a lease; state by the D7 aggregate
rule over its connections; `:admission_rejected` never. Alternative: document
that H1 publishes nothing. Rejected: the observer contract lives in the same
package and the transport already tracks every count.

### D9. Server connection gauges

Decided (Q7): defer to a new issue, tracked in
[#283](https://github.com/jimeh/connectrpc-ruby/issues/283). A server hook needs
its own observer on the Async `Host`/`ServerSession` and Falcon, a label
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
  `begin_processing` is.
- Inventory (`typecheck/surface.json`): the records as `spi`, like
  `Outcome`; the private `Callbacks` members and handle methods as
  `internal`; the new metric instruments through `Definitions`; hyper's
  `connection_observer:` keyword and `ConnectionEvent` and `HTTP1Transport`'s
  keyword as `supported`. `rbs:check` and `rbs:package` with caller fixtures
  for an observer implementing the new callbacks and a hyper observer.
- `docs/support.md`: the "Server hosting and observation" SPI bullet gains the
  two callbacks and records with a "Since" marker; the qualified-environment
  rows for Prometheus and hyper gain the new evidence.
- `docs/design.md`, "RPC lifecycle observation": the D2-D5 rules.
- `docs/upgrading.md`: under the newest unreleased heading when each phase
  lands, one entry per phase: the new callbacks (no action needed); the new
  histograms (new series on scrape); the new observer keywords. No breaking
  change and no `!` commit.
- Package READMEs: metrics, OTel and Sentry for D6; hyper and Async for D7 and
  D8.

## Non-goals

Transport-reported head arrival (D3 B); trailer events (`InTrailer` /
`OutTrailer`); per-message timing; request-end metrics; server connection
gauges (D9); a per-origin label for hyper; changing existing callbacks,
metrics or span attributes; OTel span events.

## Phases

| Phase | PR | Depends on |
| --- | --- | --- |
| 1 | Core lifecycle events: D1-D5 and D10 for core, with the host and transport specs in each owning package | None |
| 2 | Metrics sink: `connectrpc/metrics` histograms, Prometheus and Yabeda | 1 |
| 3 | OTel and Sentry sinks | 1 |
| 4 | hyper connection observer (D7) | None |
| 5 | `HTTP1Transport` connection observer (D8) | None |

Phases 2 and 3 may ship in either order; phases 4 and 5 are independent of
everything else. D9 is tracked in
[#283](https://github.com/jimeh/connectrpc-ruby/issues/283).

## Verification map

| Concern | Evidence |
| --- | --- |
| Server fire points and statuses: Connect unary POST, GET and a 415 rejection; Connect SS, CS and bidi; gRPC U and bidi; gRPC-Web streamed and buffered, including a rejected head and its fallback | A recording subscriber that logs callback names and payloads, on real hosts in each owning package: core host-neutral `Server#call`, `rack:test` over rackup/WEBrick, `test:rails`, `async:test` over h2c, `falcon:test` over H1 and H2, `testing:test` |
| Client fire points: NetHTTP, Async `Transport`, `ThreadedTransport`, `PerCallTransport`, `HTTP1Transport`, hyper, Testing; a non-200 head; grpc-go's trailers-only error | Real transports against the Ruby hosts and the pinned Go peer (`hyper:peer`, `async:interop:grpc`) |
| Request end: client `close_send` on CS and bidi, the implicit close on SS and gRPC unary; server EOF read by a CS handler | The same real pairs; the event is awaited on a queue the subscriber feeds, with a bounded wait |
| Absence: admission-rejected H2 stream, Falcon H1 host rejection, a raising head publisher, a client abandoning before reading the head, a CS handler that never reads to EOF, a failed close, Connect unary request end | Each spec first proves the call started (the `start` or `processing_finished` entry), then asserts no event by the call's `finished` |
| Ordering and once-only: head before the first server send and client receive; request end after the last send and receive; nothing after `finished` | Order assertions on the log; a kept endpoint used after the call returns raises and adds no entry; one representative perturbation (moving the server fire point after the first emit) fails the ordering spec |
| Isolation: a raising and a missing callback leave the RPC and other subscribers unchanged | Core spec, plus `otel:verify` unchanged |
| Metrics: names, labels, buckets, unchanged existing series | Prometheus exposition golden spec, Yabeda testing-adapter spec |
| OTel and Sentry attributes and the nested-span limit | `otel:test`, `sentry:test` with the real SDKs |
| hyper observer: refused, ready, GOAWAY drain, idle close, `close`, aggregate state over two origins, queue overflow, fork, garbage collection of the transport | `hyper:test` against the Go peer; `ConnectionObserver` with a fake recorder; thread exit awaited with a bounded poll of the observed condition |
| `HTTP1Transport` observer: dial outcomes, lease counts, retirement | `async:test` over H1 TCP and TLS |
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
