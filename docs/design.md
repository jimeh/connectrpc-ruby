# Design and implemented profile

The [supported 0.x contract](support.md) defines the compatibility boundary
that 0.4.0 and later 0.x releases follow.

The gem implements typed Connect RPCs and native HTTP/2 gRPC in all four RPC shapes.
Falcon also serves Connect HTTP/1.1 server/client streaming. The explicit Async
HTTP1Transport supports Connect unary and server/client streaming; standalone
Async Host remains H2-only. The streaming guide records the read of unread input
before the response and the cooperative 500 ms total final-close policy. Shared
protocol code is independent of HTTP hosting and concrete protobuf classes. The
public require is `connectrpc`, and the Ruby namespace is `ConnectRPC`.

## Shared boundaries

`Method` holds validated service/method names, request/response binding types,
`cardinality: :unary`, `idempotency: :unknown` (or `:no_side_effects` / `:idempotent`),
and a case-sensitive path. Only `:no_side_effects` admits GET. `Service` validates its
declaration set, exposed as `rpcs` so that `Object#methods` keeps its reflection
meaning. Streaming uses invariant sibling declarations, keeping unary Method
assignability intact. Generated service glue reuses these objects.

`ConnectRPC::Method` keeps its name. Inside `module ConnectRPC`, including
library code and application code nested in that namespace, a bare `Method`
resolves to the library class; write `::Method` for Ruby's bound-method class.
The [streaming guide](streaming.md) owns its scoped APIs, publication/completion
boundaries, finite transport SPI and absolute recovery/tail policies.

`Client` owns request encoding, protocol headers, response validation, errors,
metadata, byte limits and the deadline. Base URL path prefixes are retained.
Each call selects one effective deadline at setup, the earlier of
`Deadline.new(timeout)` on the shared monotonic clock and an explicit
`deadline:`, reusing the supplied object when it is strictly earlier. Deadlines
on that clock compare absolute expiries. A `deadline:` built on a custom
`clock:` is compared with the call's timeout by remaining time at call setup,
so the choice can be off by the time between those two clock reads; deadlines
on the default clock compare exactly. The selected deadline drives local
cancellation, the wire timeout and interceptor-visible facts. A zero or negative budget is already expired and
fails before transport dispatch. Deadlines never propagate implicitly through
thread or fiber storage: storage copied into a lazily created pool thread would
leak one request's deadline into later jobs.
A binding provides `encode(message, type:, codec:)` and
`decode(bytes, type:, codec:)`. Custom bindings raise `CodecError` for invalid
messages. The optional Google binding delegates binary and
[protobuf JSON](https://protobuf.dev/programming-guides/json/) to native
protobuf APIs. It raises `CodecError`, with the original as its `cause`, only
for the protobuf and `JSON` failures that bad input produces; any other
exception, such as a `RuntimeError` delivered by `Thread#raise`, propagates
unchanged. It ignores unknown JSON fields. Scalar wrapper roots use a
standard Any envelope internally to work around protobuf 4.36's direct-root
decoder limitation; the backend still validates the protobuf values.

A transport provides `call(request)` with these host-neutral value objects:

| Object | Fields |
| --- | --- |
| `TransportRequest` | `url` (URI), `http_method`, `headers` (lower-case keys, string arrays), `body` (bytes), `response_limit`, `deadline`, `lifecycle`, `cancellation` |
| `TransportResponse` | `status` (integer), `headers` (repeated string arrays), `body` (bounded bytes); optional `cause` accessor, outside the record members, holding an in-process exception that is never sent |
| `Response` | `message` (binding type), `metadata`, `trailers` (Metadata objects) |

`TransportRequest.deadline` is a `Deadline` or `nil`. Custom transports must
enforce a supplied deadline and read-only `cancellation` SPI during their owned
I/O and bound the body incrementally. Since 0.4.0, `Deadline#monotonic_expiry`
returns the absolute expiry on the default clock,
`Process.clock_gettime(Process::CLOCK_MONOTONIC)`, so a transport can place
its own monotonic cutoffs. It returns nil for a custom clock and never calls
the clock.
An absent deadline means no aggregate RPC expiry or wire timeout. Client validation checks their output again but
cannot undo an oversized allocation or interrupt their work.

`Server` owns negotiation, bounded input, decoding, invocation, serialization,
and safe errors. `Rack` only translates request/response HTTP state. It wraps
an optional downstream app and routes `PATH_INFO`; unrelated service paths
fall through, while unknown methods within registered services fail explicitly.
Neither core nor handlers need Rack envs. The optional `connectrpc-rack` package
owns `connectrpc/rack` exclusively and loads core through `require "connectrpc"`.
Applications add `gem "connectrpc-rack", "~> 0.5.0"` while keeping the require
and `ConnectRPC::Rack` API unchanged. Core has no middleware file or runtime
dependencies; requiring middleware without its package raises an ordinary
`LoadError`. Google loads only through `connectrpc/bindings/google_protobuf`;
its missing/incompatible dependency diagnostic remains useful. An omitted or nil
`binding:` on Client, Server and `ErrorDetail#decode` resolves to a new Google
binding only when that file is already loaded; otherwise the constructor raises
`ArgumentError` naming the require. Core never requires it on the caller's
behalf. The middleware
retains its own Rack version activation diagnostic.

A default invoker calls the registered plain handler with `(request, context)`.
An explicit `invoker` callable receives `(method, request, context)` and can
supply framework execution later. Every invocation has a fresh `Context` with
request metadata, response leading/trailing metadata, and optional deadline.
Handlers are reusable; application-owned shared state needs its own locking.

## Wire behavior

The [native gRPC guide](grpc.md) describes protobuf-only native HTTP/2 execution,
protocol configuration and status/trailer policies. The behavior below describes
the default Connect profile; portable adapters support Connect and explicitly enabled gRPC-Web unary.
The [gRPC-Web guide](grpc-web.md) owns its independent media, CORS, bounds and terminal rules.

The implemented [Connect profile](https://connectrpc.com/docs/protocol/) is
unary POST and safe unary GET, identity or opt-in gzip encoding, and `application/proto` or `application/json`.
JSON also accepts `charset=utf-8`. Clients send protocol version `1`; servers
accept an absent version and reject any other supplied value. A 200 response
must match the request codec. Non-application response types produce `unknown`;
mismatched application codecs and unsupported/unadvertised response encodings produce
`internal`. JSON errors are only parsed for an appropriate JSON content type.
Single identity/gzip content codings are case-insensitive; empty, repeated,
stacked and unknown content codings are rejected. Identity-only servers continue
to reject gzip. Client response preferences use distinct symbol arrays and
normalize identity to the last fallback. Server gzip capability negotiates
supported nonidentity accept tokens before identity, ignoring unknown tokens
and nonzero quality values; `gzip;q=0` refuses gzip. Absent accept inherits
request coding; empty accept selects identity.
Repeated accept fields combine in field order. Gzip-selected empty serialization
produces a valid nonempty member; zero-length HTTP content bypasses inflation
after header validation. Every concatenated member validates CRC/ISIZE/completion;
truncation and trailing data fail under an aggregate decoded cap.

Other verbs get bare 405 with `Allow: GET, POST` for safe methods, otherwise `POST`; unsupported types, including
Connect streaming and gRPC variants on portable adapters, get bare 415 with `Accept-Post`.
Unsupported request encoding returns `unimplemented` listing supported codings. Invalid
version, timeout, or request decoding returns `invalid_argument`. Limits return
`resource_exhausted`. Unexpected application exceptions return generic
`internal`; deliberate `Error` messages are application-controlled safe text.
A nil response message is `internal` on every server protocol, checked before the
binding encodes it.
Standard Connect-to-HTTP and fallback HTTP-to-Connect tables are used. Null, absent and unrecognized wire codes use the HTTP fallback while preserving
valid message and details. Malformed bodies, code types or details use the
HTTP fallback without decoding those error fields. Error details preserve a type name and binary bytes, with
unpadded base64 on output and validated padded/unpadded input.

`Metadata` stores lower-case keys and repeated printable ASCII values and
rejects protocol/framing overrides and header injection. Binary `-bin` helpers
handle base64 and comma coalescing. Trailing metadata becomes `trailer-`
response fields. Other fields are never blindly comma-split. The middleware
emits separate arrays under `Rack::Lint`, and NetHTTP preserves raw repeated
response fields. NetHTTP joins outgoing request arrays with comma+space.
rackup/WEBrick additionally coalesces incoming and response fields; interop
asserts those observed values explicitly. Received fields outside the metadata
name/printable-ASCII contract are omitted during extraction, including an
entire field with any invalid repeated value. Valid adjacent leading/trailing
fields survive. Protocol validation is separate, and outbound metadata remains
strictly validated.

GET uses the existing codec, compression, deadline and metadata paths. The
client opts in with `use_get: true`; `get_url_limit: 8192` bounds the complete
absolute URI before transport dispatch, without fallback. Canonical controls
are `connect=v1`, optional `base64=1`, optional `compression=gzip`, `encoding`,
and `message`. Binary/gzip use unpadded URL-safe base64; JSON identity uses
UTF-8 form encoding. Input accepts padded URL-safe base64, arbitrary parameter
order, unknown/repeated unknown fields and binary unknown values. Form decoding
happens once: `+` is space, `%2B` is plus, and `;` is literal data.

The bounded parser validates escapes everywhere and rejects duplicate known
names after name decoding as a local ambiguity policy. Only text message values
require UTF-8. Query syntax errors can precede codec rejection. Missing or
unsupported query encoding gets bare 415. Content-Length syntax follows, then
positive declared/actual content gets bare 415 after at most one requested
byte. Query compression, version, message presence and deferred timeout errors
follow in that order. Missing/empty compression means identity; missing/empty
connect version is accepted. Other supplied versions must be `v1`. Query
controls supersede irrelevant POST protocol headers. Valid deadlines start
before parsing and are checked cooperatively throughout processing.

Unsafe GET gets bare 405 before query/header/input work. An unknown owned
suffix can negotiate GET and then return `unimplemented`; it never invokes a
handler or supplies a fabricated safe Method to observation. Every GET response,
including bare errors, merges Vary after application/error metadata, preserving
case-insensitive tokens and wildcard `*`. Cache-Control belongs to the app.
Native NetHTTP/Async requests have no body or synthetic content headers.

`Server.call(query: "")` keeps path and raw query separate. The raw-query default
is `3 * (4 * ((validated_request_wire_limit + 2) / 3)) + 1024`, including fully
percent-escaped padded base64 and bounded parameter overhead. It is independent
of decoded query payload and inflated message caps. Parsing retains only five
controls, validates ignored values without storing them, and checks expansion
before appending. Incoming URLs and native serialization already exist before
these checks; no total allocation bound is claimed.

GET request byte observation measures the percent/base64-decoded transport
payload before inflation. Unknown measurements stay nil; only measured empty
payloads are zero. No URL, query or payload enters RPC observation. Host/proxy
logs and generic HTTP tracing remain application-owned. Ruby's official native
protobuf encoder has no deterministic flag; same-object within-process encoding
and gzip are tested, but map encodings vary across processes. No semantic or
cross-process canonical cache-key promise is made.

## Bounds and lifecycle

Default serialized/decompressed request/response limits are 4 MiB each.
Independent wire limits default to the corresponding message limits, preserving
both bounds for existing callers. `TransportRequest.response_limit` is the
encoded response read cap. Declared lengths are validated against wire bytes and
oversized lengths rejected before reading. Unknown-length input stops at the
first excess byte. Identity satisfies both caps. Outgoing serialization is checked
before compression; compressed output, including framing/footer, must fit its
wire cap without fallback. Explicitly larger wire limits permit small-message
expansion without increasing message bounds.

Gzip uses default Zlib gzip-only streams with bounded input and block output,
checking size before every append. At most one 16 KiB native output callback can
exceed retained payload, plus native state. Every member/chunk checks cooperative
expiry; streams close on every outcome. Wire and decoded buffers coexist, and
native protobuf/JSON serialization can allocate before its output check. Custom
transports may allocate before returning; core revalidation cannot undo that.
There is no total allocation, hard CPU or independent header-size guarantee.

Server errors remain identity and use the smaller response cap, including the
safe replacement and empty-429 fallback. Valid gzip peer errors are decoded
before JSON parsing. Malformed gzip or JSON on non-200 uses HTTP fallback with
valid metadata/trailers; malformed gzip 200 is internal. Header rejection stays
internal, local size excess stays resource_exhausted, and actual expiry stays
deadline_exceeded. No generic error-body rescue changes those classifications.

The default timeout is 30 seconds. Explicit `timeout: nil` removes only the
relative budget; a call has no logical client deadline, timeout header or expiry
watchdog only with both `timeout: nil` and no `deadline:`. Native operation waits still
use the exact `9_999_999.999` second cap, returning `unavailable` on timeout.
Sustained progress can outlast this per-operation cap. For finite positive
timeouts, one monotonic client deadline begins before encoding. Remaining timeout milliseconds are
rounded up and clamped to ten digits without extending actual expiry. NetHTTP
recomputes the header at dispatch and checks the budget around connection,
codec and body progress. Each call owns one connection; a finite deadline also owns one watchdog. The
watchdog starts before TCP connect and closes whichever raw socket the call
currently owns on expiry, including during TCP connect, a proxy `CONNECT`
exchange, the TLS handshake, header trickle, stalled reads and blocked writes,
and is joined on every exit. NetHTTP's `Connection` overrides `Net::HTTP#connect`
to own TCP, proxy `CONNECT` and TLS setup, so it no longer reads Net::HTTP's
BufferedIO socket layout; Net::HTTP still writes the request and parses the
response.
Request preparation finishes before connecting, with an expiry check afterward.
The connection checks expiry and recomputes the wire timeout immediately before
dispatch, and rejects Net::HTTP's implicit reconnect of a closed socket. This
keeps every dispatched byte on the one socket owned by the watchdog.
TCP/TLS/read/write timeout arguments and watchdog waits are capped at exactly
`9_999_999.999` seconds, the Connect wire maximum, for safe native time conversion.
Individual native operations are independently bounded: an operation timeout
before logical expiry returns `unavailable`, while actual expiry returns
`deadline_exceeded`. Logical expiry remains unchanged; the watchdog re-evaluates
it after each capped wait and only closes the socket at actual expiry. Local
huge-budget calls verify conversions on the exercised plain TCP paths, not an
actual 115-day duration or runtime TLS behavior.

DNS/native resolution may outlast the budget. Resolution passes the remaining
budget to `Addrinfo.getaddrinfo`. Resolved addresses are dialed as Go's
`net.Dialer` does: addresses of the first address's family are tried in order,
each with an equal share of the remaining deadline but at least 2 seconds, and
the other family starts 300 ms later, or at once if the first family fails. At
most two nonblocking connects, one per family, are in flight in the calling
thread, without `Timeout.timeout`; ConnectRPC never asynchronously interrupts
application code. The first connection wins and every other attempt closes.
TLS handshake timeout uses the remaining budget after TCP/DNS. Peer/hostname
verification stays on (TLS 1.2 minimum, ALPN `http/1.1`, session cache off).
Transports without TLS options share one default TLS context, built with the
system trust store on first HTTPS use; a transport with TLS options builds its
own at construction. Since 0.3.0,
`ConnectRPC::Proxy` resolves the proxy for each URL, from a per-transport
snapshot of the Go `net/http` proxy environment or an explicit `proxy:`. HTTPS
targets tunnel with a transport-owned `CONNECT` exchange: its reply head is
read with a 10 MiB bound and a 60 second cap, must be exactly status 200 with no
trailing bytes, and only fixed phrases reach errors. HTTP targets use
Net::HTTP's absolute-form proxy requests. There is no pooling, retries, redirect
following or automatic decompression. The wire carries exactly the request's
`user-agent` values. NetHTTP constructs requests with the actual explicit accept
advertisement so the default HTTP gem never transparently inflates or rewrites
content encoding/length; transports carry opaque encoded bytes.

Server timeout validation creates a per-call monotonic deadline. Checks run
around input, decoding, handler execution and encoding. `cancelled?` combines explicit cancellation and expiry;
`cancellation_reason` identifies `:canceled` or `:deadline_exceeded`, and handlers
can call `check!` cooperatively or register `on_cancel` listeners. No header means no server
expiry. Synchronous Rack cannot interrupt blocked input, arbitrary handlers or
codec work, or detect every disconnect. No hard server cancellation is claimed.

## Explicit cancellation ownership

`CancellationSource` alone initiates permanent cancellation. Its read-only
`CancellationToken` can be shared across calls. `cancel` returns true only on
its first transition. Registration and invocation claims are synchronized;
callbacks run outside locks in the cancelling thread. Already-cancelled
registration invokes before returning. `unregister` returns true only for a
pending registration, suppresses even snapshotted pending callbacks and releases
references. Running/finished/unregistered listeners return false without waiting.
Listeners must be short and nonblocking; `StandardError` does not stop siblings.
Internal resource retirement separately guards callbacks that already started.

Client and Context each own distinct terminal arbitration. While open, they
accept an already-expired real deadline first, then directly observed source
cancellation, then a result/error. Accepted reasons never flip. A source's
transition requests cancellation; its timestamp does not determine the call's
serialized winner. Completion directly rechecks source state, including after
decoding or exceptional codec/transport paths. HTTP response receipt alone
cannot complete the client. Instrumentation and callbacks run outside state
locks, and only the executing fibers complete instrumentation. Every error core
normalizes from a rescued codec, compression or metadata exception has a fixed
safe message and no `cause`; lifecycle observers receive the original failure.
Client transport connection failures are local to the caller, so they carry a
fixed classified phrase, such as `HTTP transport failed: connection refused`,
and keep the original exception as `cause`. The phrase never includes hosts,
addresses, paths or certificate text. A handler that re-raises such an error
sends only its code and message to its peer; `cause` is never serialized, and
server-produced, peer-facing messages stay redacted.

`TransportRequest.deadline` remains the actual Deadline or nil.
`TransportRequest.cancellation` and `StreamRequest.cancellation` implement
`_Cancellation`: `cancelled?`, `reason`, `check!`, and `on_cancel`. Core passes
a read-only view of the call's arbiter without completion methods, so
transports only observe this call-owned SPI and cannot complete the client.
`CallCancellation.with_request` passes that view through unchanged and gives
any other token its own arbiter, yielding only that arbiter's view. Server
accepts the same read-only seam and creates its own processing arbitration.
Testing forwards it without completing the client's state. Context exposes its
combined reason, with no token reader.

Custom transports migrating from earlier releases receive the read-only view.
Code that called `commit!` or `close` on `request.cancellation`, which was never
part of the typed SPI, must stop; core completes the call itself.

NetHTTP installs socket ownership before startup and attaches each raw socket
when it is created, before its TCP connect starts. A socket created after
cancellation or expiry won is closed immediately. While dialing, the owner
holds at most two attempts, one per address family; once connected it holds
exactly the call's one connection. Every attempt that does not become the
connection is closed, including when an outer interruption such as
`Thread#raise` lands mid-dial. Cancellation and expiry shut sockets down
before closing them: on Linux that aborts a pending connect and wakes the
dialer's `IO.select`, which a close from another thread alone does not. A
socket that cannot shut down because it never started connecting is still
closed. TCP connect, proxy `CONNECT`, TLS, read, write and
header waits are interruptible; native DNS resolution remains cooperative.
Per-call retirement prevents late
callbacks from accessing completed/recycled resources. Nil deadlines have no
watchdog or wire timeout; the exact independent native cap remains
`9_999_999.999`. Retry/reconnect guards and TLS verification remain enabled.

Async foreign-thread listeners only resolve a tagged Promise. Its owner reactor
arbitrates, stops private operation/setup tasks and performs bounded cleanup.
Promise resolution order does not decide the RPC outcome. Healthy stream reset
preserves the shared connection and siblings; a stuck deferred frame retains the one
1-second cleanup budget and raw-first whole-connection fallback.

Native HTTP/2 creates a request cancellation source before processing,
independently of instrumentation. A peer RST_STREAM of any code signals it, and
so does an abnormal local reset (any code but the NO_ERROR that ends a stream
after both sides finished), before upstream input teardown can resume reads. A
connection that closes with the stream open signals it too. Hard connection
teardown (peer EOF or reset, keepalive or write abort, `too_many_pings`, an
expired or zero grace, owner abort) signals every open stream of the connection
before raw failure, a task cancel or a join can resume a handler; session abort
signals every connection's streams first. Each stream is signalled separately,
so one listener's escape skips no sibling or retirement step. A graceful drain
does not signal. Exceptional input paths record their original failure and check
cancellation before normalization. Processing detaches this source at
completion; delivery observation continues independently, and a signal after
commit changes nothing. On HTTP/2, END_STREAM and half-close add no signal.
Native Falcon HTTP/1.1 gives each request its own source. Once the request body
is complete and while processing runs, a watcher reads ahead of the parser on
the connection's socket, as Go's `net/http` background read does: EOF (a FIN,
half-close or TLS `close_notify`) or a transport error signals, and a pipelined
byte it reads stays buffered for the parser and ends watching without a signal.
A request body read or response write that fails on the transport also signals,
hard stops signal before raw failure resumes the handler, and a request on a
connection already known gone starts cancelled. `ConnectRPC::Rack`, and Rails
through it, passes a host-injected `env["connectrpc.cancellation"]` token to
core and detects nothing itself. Falcon's Rack fallback injects the HTTP/2
stream's own token, or on HTTP/1.1 a request token whose watcher starts at the
later of its first listener on the request's thread and body EOF; core registers
before it reads the body, so starting earlier would read the RPC's own body as a
pipelined request.

## Evidence and future direction

Specs exercise real custom bindings/transports/invokers, ProtoJSON mapping,
Rack::Lint success and errors, real localhost HTTP, byte limits and lifecycle.
The pinned connect-go Client and Handler verify both cross-language directions
and codecs against one shared descriptor fixture, including details,
host-visible metadata and a request limit. The same Go client scenarios also
run against the Go server as a reference baseline, with raw repeated Go fields
instead of WEBrick's coalesced values. There are 18 fixture cases: six reference
baseline cases and twelve cross-language cases. This is a unary subset, not
full conformance. The separate [official conformance harness](../conformance/README.md)
requires 96 client and 90 server identity passes, including two GET successes
in each direction. A separate gzip inventory requires 88 client and 82 server
passes. All four caller-cancellation cases pass unwaived with actual request
writes and socket cleanup, for 184 client and 172 server passes in total.
Separate Go gzip scenarios
exercise both directions/codecs, negotiation, errors and bounds with wire
observations. The pinned Go client rewrites accept preferences, so independent
raw Go HTTP requests additionally prove gzip-request/identity-response behavior.
The pinned Go server prefers request gzip over explicit identity acceptance;
Ruby clients reject that unadvertised response. There is no full-conformance claim.

Wire protocol, HTTP transport, and message binding remain separate choices.
[Native gRPC](grpc.md) and [gRPC-Web](grpc-web.md) have distinct implemented
profiles. Typed [interceptors](unary.md#interceptors) wrap Client dispatch and
the Server invoker on every unary protocol, and the client stream scope and
server stream handler on every streaming protocol
([streaming interceptors](streaming.md#interceptors)); Faraday remains future
work. Unsupported modes/options are rejected rather than represented as
buffered streaming.

Interceptors are application code inside core's call ownership. A client chain
runs inside the lifecycle activation and the call's deadline and cancellation
arbiter, before metadata injection and encoding; the arbiter commits once
after the outermost interceptor. A server chain wraps the invoker after bounded
decode, so host policy that an invoker carries, such as the Rails controller
lifecycle, still runs for every successful call. Each layer gets a guarded,
single-use continuation; no layer can return success after its continuation
failed, and core records each escaping failure for observers. Stream chains
wrap the whole stream scope; `wrap_stream` decorates the scoped endpoint while
core cleanup stays on the raw session. The
[interceptor design](plans/interceptors.md) records the full rules. Rails
controllers return server interceptors from a private `connect_interceptors`
hook, and they run around the whole controller chain
([Rails interceptors](../gems/connectrpc-on-rails/README.md#interceptors)).

The optional [connectrpc-on-rails gem](../gems/connectrpc-on-rails/README.md) uses the
invoker boundary to run native controller callbacks, authentication,
`rescue_from` and instrumentation after bounded core decode. It depends on `connectrpc-rack` for Rack translation and keeps hosting
dependencies out of core. It preserves native
CSRF/session policy, reports unexpected errors through Rails.error and keeps
generated files non-reloadable outside Zeitwerk paths. A mounted Rack app alone
does not supply the Rails controller lifecycle.
See the [Rails controller guide](https://guides.rubyonrails.org/action_controller_overview.html).

The optional [connectrpc-async package](../gems/connectrpc-async/README.md)
selects Async HTTP/2 for standalone unary/streaming hosting and a matching transport.
It uses the existing transport/server seams, generated definitions and Google
binding without changing core Context or wire contracts. The application owns
the reactor and close lifecycle. Private, version-bounded wrappers own writes,
stream cancellation, request tasks and wire-complete drain; no frame/HPACK
engine or global monkeypatch is added. Real h2c and verified TLS `h2` are
required. Full TLS snapshots enable required client authentication, same-listener
credential reload and older-generation retirement. The exact-task client leaf
accessor is the optional authorization seam; peer-presented chains are not
claimed to be verified chains. See the package guide for session isolation,
cleanup's 1-second allowance and deliberate whole-connection failure for a stuck
frame. Native streaming uses the same ingress and cleanup boundaries. No production daemon claim is made.
An owned HTTP/2 connection and stream layer, on protocol-http2's frames and
protocol-hpack, is planned to replace these wrappers, server role first
([plan](plans/http2-engine.md)).
The H2 client's private, reactor-owned connection manager runs shared connection
attempts outside every RPC lifecycle and owns stream accounting, capped jittered
backoff, opt-in wait-for-ready, count/request-byte admission and GOAWAY
draining: a gracefully draining connection leaves the active cap while the
draining set has room, so a replacement can open, and an optional drain timeout
bounds it. A call returns to acquisition when its connection became unusable
before any stream ID or request byte. A Connect unary call is sent once more
only when its response-header wait raises the refused error that RFC 9113
reserves for never-processed streams (`REFUSED_STREAM` or above a GOAWAY's last
stream id) and no response HEADERS arrived. Nothing else that may have reached
the server is resent. The package guide describes the policy, states and
observer events.
Opt-in client keepalive PINGs each ready connection and retires it raw-first,
like any failed connection, when the matching ACK misses its deadline; that
deadline starts before the PING waits for the write guard. Async server hosts
mirror grpc-go: server PINGs, PING enforcement with GOAWAY `too_many_pings`, and
GOAWAY-first age and idle drains that let accepted streams finish. Rails and
Rack hosts leave all of this to the server or proxy that owns the connection
([plan](plans/keepalive.md)).
`ThreadedTransport` is the one hidden-reactor exception, and it is explicit: one
owner thread per process runs a reactor and an H2 `Transport` for callers on any
thread. Core still encodes and decodes on the caller thread; only frozen bytes and
headers cross a queue. Admission is held until both the owner has an outcome and
the caller has taken or abandoned it, deadlines get a caller-side fallback for a
stalled owner, and a forked child builds its own owner without touching inherited
I/O. It supports Connect unary and server streaming and native gRPC unary and
server streaming. A stream's block stays on the caller thread, so core's stream
session keeps its thread affinity; the caller drives a private exchange proxy
that posts one command at a time to a per-stream mailbox, and the owner runs the
real exchange. Interrupting a caller fires the stream's cancellation before the
owner is asked to stop, so a blocked read or write resets only that stream. A
normal block exit waits for the engine's actual outcome, including a late gRPC
cleanup failure. A remote error that core raises after the stream finished also
waits for that outcome, for at most the cleanup allowance, so its admission is
released before the error returns. Client and bidi streaming need two caller
threads on one session and stay unsupported.

Connect streaming carries end-stream metadata in its body; native gRPC requires
actual final HTTP/2 HEADERS, as described in the [gRPC guide](grpc.md).
For Connect, the Async backend preserves leading repeated fields and leading
`trailer-*` metadata while ignoring actual trailing HEADERS after backend validation.
It reconstructs lengths normalized by the backend; malformed lengths and some
singleton repeats can fail before core. Bounded frame/window settings do
not provide a hard process-memory/header-size guarantee. Independent connect-go
unary h2c/TLS/mTLS results are separate from core's identity and gzip conformance
profiles. Combined gzip specs exercise opaque bytes and wire/decompressed bounds
over the actual Async host and transport. NetHTTP remains HTTP/1.1; each future
transport needs its own verified capability scope.

The reusable `ConnectRPC::Async::Application` translates native Protocol::HTTP
requests independently of hosting. `TLSConfiguration` owns complete versioned
provider results and immutable worker-local compilation; `ServerSession` owns
raw-accept generation capture, setup/admission, exact-task identity and reviewed
HTTP/2 resource cleanup. The strict standalone Host composes that session.
The optional [Falcon package](../gems/connectrpc-falcon/README.md) composes it with
Falcon's process workers, raw endpoints and HTTP server/run lifecycle. Its local
HTTP/1 resource uses upstream parse/write hooks and preserves wire completion
and callback boundaries during retirement. On a successful write,
protocol-http1 closes the body only after the final flush. A private
response-body wrapper establishes one absolute 500 ms final-close expiry at
that error-free close after EOF or HEAD, before the body's close callbacks. A
response without a body anchors when the writer returns. Retiring Connect
requests read up to 256 KiB of unread input before the response head, as
net/http does. Successfully delivered retiring responses half-close raw TCP
writes, then wait only the remaining total budget without further reads.
Admission/socket ownership joins original processing and
retirement; owner shutdown can shorten either phase. These cooperative timers
can overshoot under scheduler delay and do not guarantee peer receipt. Rejected
Web input and early unary responses use the same read, but keep a connection
whose read reaches EOF, as `net/http` does. Only explicit Rack fallback
receives Falcon's generic encoding/cache middleware. Native Connect streaming hosts
select explicit core shape capabilities. See the package guide for source failure, expiry, worker
stop and unsupported socket-ownership transfer policies.

The explicit optional `connectrpc/generator` entry point implements the standard
protoc request/response protocol through official `google/protobuf/plugin_pb`.
The extensionless executable reads raw protobuf to EOF, with no conformance
length framing. Malformed protobuf, missing/incompatible Google and CLI arguments
fail on stderr with nonzero status and empty stdout. Unsupported descriptors
return `CodeGeneratorResponse.error`, no partial files and exit zero. Unexpected
implementation exceptions remain visible. Only `FEATURE_PROTO3_OPTIONAL` is
advertised; editions are unsupported.

Each service-bearing target emits `_connect.rb`, requiring core, the Google
binding, its official `_pb.rb` and any additionally referenced message files. Imported streaming
services are not targets. Generated modules
contain frozen RPC declaration constants, `SERVICE`, a `Client` initialized with
`client:`, `.handlers` with required callable RPC keywords, and
`.handlers_for(impl, strict: false)`, which maps each RPC path to
`impl.public_method(name)` when `impl.respond_to?(name)` for the RPC's
snake-case name and omits the rest (`strict: true` raises naming them). A
method whose owner is in `Class.ancestors` at lookup time also counts as
missing. That set holds `Object`'s ancestors, including modules frameworks
include or prepend later, plus `Module` and `Class`, which only module
implementations inherit from. Inherited core and framework methods such as
ActiveSupport's `Object#try` are therefore never bound. A handler module that
is also mixed into `Object`, `Module` or `Class` counts as a core method and is
not bound. Unary wrappers forward
`call(METHOD, request, **options)` unchanged. Streaming wrappers forward the matching scoped operation, its
required block and all options. Partial handlers/custom invocation remain core
Server features. The generated file requires the Google binding because its
declarations already use Google message classes; no framework or transport
configuration is added.
Optional [RBS signatures](rbs.md) preserve these runtime boundaries and require
`rbs=true` for service signature generation.
Concrete types come from the official generated descriptor pool, preserving
nested classes, imports, proto2/proto3 presence and `ruby_package` mappings.

Naming follows protoc 36.2's
[RubifyConstant and PackageToModule](https://github.com/protocolbuffers/protobuf/blob/v36.2/src/google/protobuf/compiler/ruby/ruby_generator.cc):
message/service names preserve underscores and use `PB_` for a nonalphabetic
initial character; package underscores delimit capitalized words. An explicit
`ruby_package` containing `::` is used component-wise; otherwise dot/package
conversion applies. RPC names use the gRPC Ruby acronym and lower/digit-to-upper
underscore rule. Keyword/inherited wrapper names (including private copy/object
hooks and implicit conversions), leading-underscore RPCs,
`BEGIN`/`END`, reserved constants, unsafe paths, unresolved/non-message types,
duplicates and namespace/output collisions fail before emitting files.
All runtime constant references are absolute. Namespace checks index the request's
package/message/enum graph and target services, including Ruby aliases and
class/module conflicts. Fixed runtime protection applies to package ancestors,
official message/enum assignments and target service declarations in the loaded
import/type closure. Compatible `Google`/`Google::Protobuf` package modules may
be shared, including equivalent `ruby_package` mappings. Direct replacement of
those modules, reserved roots such as `ConnectRPC`/`File` (including the stdlib
roots the runtime loads, such as `URI`, `Zlib`, `Net` and `OpenSSL`), and concrete
protobuf runtime names such as `Google::Protobuf::DescriptorPool` are rejected. Known
official protobuf types are accepted only under their canonical file, proto name
and Ruby namespace, preserving WKT imports without allowing application types to
replace them. Packages may also nest under the interpreter's plain modules that no
other module includes or extends and that core does not load from the standard
library: `FileTest`, `GC`, `Marshal`, `Math`, `ObjectSpace`, `Process` and
`Signal`. Official output reopens them, so `math.v1` becomes `Math::V1`. Their
existing constants stay protected: a package may reopen a module child such as
`Process::Sys`, but no message, enum or service may replace one, and nothing may
be declared at or below a value or class child such as `Math::E` or
`Process::Status`. A top-level message, enum or service named after one of these
roots, mixed-in modules such as `Kernel` and `Comparable`, `Errno` and class roots
stay rejected. Reserved-constant errors suggest the `ruby_package` file option.
The fixed policy follows the pinned protobuf sources and the Ruby 3.4/4.0
builtin modules, rather than reflecting the generator process's constants; a
spec compares the builtin data with the running interpreter. A service cannot merge with
another package. No global registry spans generator invocations.
Generated files guard directly defined `SERVICE`, `Client` and RPC constants;
normal `require` is idempotent, while deliberate `load`/redefinition fails clearly.
Application constants outside the request still need compatible namespaces.

A Rust descriptor-driven
backend using [prost-reflect](https://docs.rs/prost-reflect/latest/prost_reflect/)
remains an option; cross-backend message-class compatibility is not promised.
No custom protobuf parser is implemented. See the
[Ruby generated-code guide](https://protobuf.dev/reference/ruby/ruby-generated/)
and [Rack specification](https://github.com/rack/rack/blob/v3.2.7/SPEC.rdoc).

See the optional [in-process testing package](../gems/connectrpc-testing/README.md) for real encoded client/server round trips without sockets.

## Async teardown and interrupts

New and changed code in the Async and Falcon packages follows five rules for
close, abort, retirement and interrupts. Each guarantee should protect the
wire, a descriptor or a documented result. Precision beyond that costs more
than it returns. async-http, grpc-go and net/http keep teardown similarly
simple: grpc-go returns a cancelled stream at once and cleans up on the
connection's writer, and net/http's `Shutdown(ctx)` returns when its context
ends and leaves the remaining connections to `Close`.

1. Interrupts end waits, not work. Teardown runs in a task the resource owns.
   Grace bounds the connection drain, after which teardown forces retirement,
   which still waits for cooperative tasks to leave (see the package guide's
   cleanup allowance and task joins). A caller that is cancelled, times out or
   is interrupted gets its exception promptly while teardown continues on its
   own. A later close joins it, and `close(grace: 0)` forces it.
2. Inside a reactor, only cooperative cancellation is supported: deadlines,
   `CancellationToken`s, Async task cancellation, `with_timeout` and
   `Timeout.timeout` called from an Async task, which Ruby routes through the
   fiber scheduler. These land only where a fiber suspends. `Thread#raise` and
   `Thread#kill` from another thread into a reactor thread are unsupported.
   Ruby delivers them to whichever fiber is running, Async's own scheduler
   included, and `Thread.handle_interrupt` masks are per thread, so no library
   mask can confine them to one task. A caller on a thread that runs no
   reactor, such as a `ThreadedTransport` caller or `PerCallTransport` outside
   a reactor, can use them.
3. Joins exist for descriptor safety: a connection's descriptor closes only
   after every fiber that might touch it has left. Listener shutdown likewise
   cancels and joins each accept loop before it closes the listening socket.
4. Teardown failures don't become caller outcomes. A close reports whether it
   drained or forced. A failed step never skips a later one and is written as
   a warning that names only its class.
5. Wire behavior keeps its precision: the two-phase GOAWAY,
   `RST_STREAM(CANCEL)`, the cleanup allowance, write watchdogs and raw-first
   retirement. Whether a drain succeeded should depend on whether its streams
   finished in time, not on how the peer left afterwards.

Rule 3 sets the private completion join's boundary. Async resolves a
cancelled task's promise, which wakes `Task#wait`, before it stops that task's
children and clears its fiber, and `Task#finished?` then turns true with no
signal to wait on. A wait on one subtree is not enough either: client frame
writers and outputs run under caller tasks, the connection reader is transient,
and `wait_all` takes a snapshot, so it misses a task created while the subtree
unwinds. The join instead walks the task, its non-transient descendants and
every task it has already seen until each has settled, meaning its block,
`ensure` included, has returned. Only Async's own bookkeeping remains after
that: `stop_children` raising into children the walk still joins, then
`finish!`. That runs no application code and touches no descriptor, so the
descriptor can close. Retirement loops test the same settled state, since a
loop that waited for `finished?` could spin without yielding.

## RPC lifecycle observation

`Instrumentation.new(subscribers:, on_error: nil)` freezes a copied subscriber
list. `start(call)` returns a per-call observer. Optional callbacks are fixed:
`attach` returns a local activation token; `detach(token)` unwinds successful
attachments in reverse registration order; `processing_finished(outcome)`
receives an immutable final processing snapshot; `finished(completion)` receives
one terminal processing/delivery observation. Core owns one application yield.
Each callback/reporter StandardError is isolated. Every successful attachment
token receives one detach attempt, including when another detach raises a
fatal exception or throws to a matching catch. Returning detaches preserve the
escaping exit; competing cleanup exits follow ordinary Ruby ensure semantics.
Observers must make attach/detach exception-safe: the dispatcher cannot repair
private context state mutated before a failing attach returns a token or
guarantee that a failing detach restores its own state. This cleanup does not
guarantee completion under arbitrary repeated asynchronous interruption.
Retained observers hold no globally active core context.

`message_received(bytes)` and `message_sent(bytes)` are optional per-message
callbacks, discovered once like the others and isolated per observer. `bytes`
is the encoded payload size as framed: after compression, excluding the 5-byte
envelope prefix, end-stream/trailer frames, gRPC-Web text base64 and GET
percent/base64 expansion (matching GET `request_bytes`). Receive fires after a
successful decode and the following cancellation check; send fires after
successful frame emission and means local acceptance, not peer receipt.
Recovery/discard reads, decode failures and failed emits fire nothing. Connect
unary fires on the server after request decode and after response compression
and limit validation, and on the client after compression/GET construction and
after response decode. Streams, gRPC and gRPC-Web fire from the shared session.
Callbacks run on the session's owning thread or reactor, possibly from separate
read and write fibers. Nothing fires after the lifecycle's terminal finish. The
optional `connectrpc/metrics` layer, not loaded by `require "connectrpc"`, turns
the lifecycle and these callbacks into backend-neutral metrics for the
Prometheus and Yabeda packages.

Since 0.5.1, `response_started(start)` and `request_ended(ended)` are optional
callbacks, discovered once and isolated per observer like the others.
`start` is an `Instrumentation::ResponseStart` with `offset` and
`http_status`; `ended` is an `Instrumentation::RequestEnd` with `offset`. The
offset is a Float of monotonic seconds since the lifecycle started, the origin
of `Completion#duration`; the handle starts just after the subscribers'
`start` callbacks. `http_status` is the response head's Integer HTTP status.
Neither record carries headers, metadata, trailers, payloads, peer addresses
or exception text. Core alone fires both events. Each fires at most once per
call, through a latch set before notifying, and the handle checks for its
terminal finish before each observer's delivery, so no delivery starts after
`finished`. A callback already running in another fiber when the handle
finishes can still return after `finished`. An observer that yields inside
`response_started` can let another fiber of the same call send a message, so a
later observer can see that `message_sent` first.

A server fires `response_started` once, when core commits a response head
locally. A head published through a host publisher (Connect streams, gRPC and
gRPC-Web, streamed or buffered) fires after the publisher returns and core
marks the head published. A returned Connect unary response fires where core
finishes building it: a success just before its `message_sent`, and an error or
a rejection core renders (such as 415, 405, an unknown method or a timeout
error) before `processing_finished`.
The 505, 415 and 405 rejections `call_stream` and `call_grpc` return before
processing starts fire on the handle the host passed, and a gRPC-Web preflight
rejection fires with the status of the response actually returned. As with `message_sent`,
this is local acceptance by the host or its buffer, not delivery;
`Completion#delivery` remains the delivery fact. A head accepted locally whose
response is then lost still counts, such as a buffered gRPC-Web aggregate that
overflows at completion. A publisher that raises fires nothing, a gRPC-Web head
core rejected never reaches the publisher (only its fallback head fires),
admission and host rejections write no core head, and a CORS preflight starts
no lifecycle.

A client fires `response_started` once, when core first holds a response head
the transport returned, before protocol validation. A non-200 status, a head
with the wrong content type and a gRPC trailers-only head therefore fire; the
status lets a sink classify them. A head a transport rejects itself, such as
hyper's gRPC field check, a transport that raises before returning a head and
a call cancelled, abandoned or expired before core reads the head fire
nothing. Connect unary fires when `_Transport#call` returns, so its offset
includes the body download: time to the full response, not to its first byte.
Streams and gRPC read the head lazily, on the first `receive` or `headers` or
while core tries to recover a remote error after a send failure, whether or
not one arrives, so a bidi caller that sends before reading sees a later
offset than the head's arrival.

`request_ended` fires once when the request stream ends by the caller's or
handler's own action. On a client, it fires when `close_send` claims the
half-close and the exchange's `close_send` returns without raising: an
application's close, the close before a client-streaming response and the
implicit close after the one request of gRPC unary and server-streaming calls,
including a close after a failed send, forgiven or not. It means core claimed
the half-close, not that the upload ended cleanly or that the peer received
the end: hyper and Async H2 can retire an upload whose response ended first
and still return from the close, and `HTTP1Transport` reports writer failures
through `write` and `finish`. The close core makes itself when the response
ended first, a close that raises and a call abandoned before its close fire
nothing. On a server, it fires when the handler's session reads a clean end of
input, from `receive` or from `request_complete?` for single-request methods,
and for gRPC-Web when the check after its one message reads end of input; a
clean end core reads itself before rejecting an empty request (gRPC-Web, or a
single-request stream with no message) fires too. A handler that never reads to
the end fires nothing. Connect unary fires `request_ended` on neither role.

Per role, `response_started` precedes the first `message_sent` on a server and
the first `message_received` on a client; `request_ended` follows the last
`message_sent` on a client and the last `message_received` on a server. A
server may read the request end after it responded. Native hosts deliver
`response_started` before `processing_finished`, because they hold processing
completion until the work returns; on Rack, Rails and Testing, a streaming or
gRPC-Web handler error delivers `processing_finished` first. The callbacks run
where core performs the operation: the handler's thread or task for a server
head, and the session's owning thread or reactor on a client, possibly from
separate read and write fibers, so recorders must be thread and fiber safe.

Call facts contain role, Connect protocol, recognized immutable Method or nil,
client endpoint host/port and a propagation carrier, never message objects.
Since 0.3.0, client calls also carry the request's `url_scheme`, its `url_path`
(base path plus method path, never a GET query, which can carry the message)
and the client transport's `transport_class`, so a subscriber can match URL
propagation targets and recognize transports that its SDK already patches.
These are nil on servers and default to nil for earlier `Call.new` callers.
Since 0.3.0, server calls carry the address the client used, from a single
`host` header value (Rack passes `Host`; the native Async and Falcon hosts pass
the request authority, which wins over an ordinary `host` field, even when
empty): host names of dot-separated letter, digit, `_` and inner `-` labels
(IPv4 addresses included, one trailing dot allowed) and bracketed IPv6
addresses that `IPAddr` accepts, without a zone (stored without brackets),
with a port only when the authority states one whose value is between 1 and
65535. Repeated, empty, over-255-byte, non-ASCII, invalidly encoded or
otherwise invalid values yield neither fact, and reading the authority never
fails the call.
The client starts before timeout/metadata validation and applies validated staged
injection transactionally to copied metadata. An injected key replaces the
caller's values, except `baggage`, which becomes the caller's values followed by
the injected values, so subscriber registration order does not decide whether
caller or subscriber baggage survives. Core does not parse, deduplicate or bound
baggage. Repeated member keys stay on the wire, and receivers that parse
last-wins, such as OpenTelemetry Ruby and Sentry, see the injected value. Core
checks only that caller values are printable header strings, not W3C syntax: a
malformed caller member can make a receiver drop the whole header, injected
members included, and a receiver may truncate large baggage. Server extraction
uses defensive read-only headers without moving validation ahead of 405.
Servers record application request metadata once, from the normalized headers,
when processing begins, so an outcome keeps it when a request fails before a
Context exists. Outcomes distinguish original exceptions,
normalized/replacement exceptions, emitted Connect code, HTTP status, monotonic
processing duration and measured encoded byte counts. Unknown byte counts are
nil. Metadata snapshots retain repeated arrays.

`Outcome#response_metadata` holds response headers and, since 0.3.0,
`Outcome#response_trailers` holds trailing metadata without any `trailer-`
wire prefix; both are frozen snapshots and `Outcome.new` defaults trailers to
empty. Connect unary splits its `trailer-*` headers into trailers, dropping
reserved and invalid names. The Connect unary response writes no field for a
trailer without values, as Go net/http does on every host, and the outcome
omits it too. A server stream, gRPC or gRPC-Web outcome keeps
`Context#response_metadata` at observation time as its headers (what the
handler set for the head, published or attempted, without generated Web fields
such as `vary` or CORS), and as trailers the application and error metadata
that the rendered terminal carries. When processing has already recorded a
failure as terminal rendering begins, including one raised after the handler
returned, such as a response over its limit, the outcome is observed before the
head and terminal are written. Otherwise, including when rendering itself
replaces the terminal for its byte limit or a gRPC-Web head that core rejects
only at the terminal, it is observed after the terminal is handed to the
output. gRPC and gRPC-Web write one field line per value, so they
omit a trailer name without values, which the Connect stream terminal JSON
keeps. A terminal replaced for its byte limit or a status codec failure carries
none, and a stream that fails before its terminal is serialized has none.
Streaming clients, including gRPC unary, record only metadata the session
already accepted, never reading at finish: the validated response head (empty
when the head was rejected or not yet read, and for a gRPC trailers-only
response) and the parsed terminal trailers, which stay recorded when a later
count, tail or transport check fails.

`Server#start_call(path:, headers:, http_method: "POST")` is the explicit host
SPI. Hosts pass the actual method so Connect GET selection precedes subscriber
start, regardless of ignored POST content headers. It resolves a known method
and starts observers without reading input or validating protocol. The default
preserves POST behavior for existing callers; subclass overrides must accept
and forward the new keyword.
Since 0.4.0, hosts that choose an output path before dispatch use two routing
SPIs.
`Server#request_protocol(headers:, http_method:)` returns `:connect`, `:grpc` or
`:grpc_web` by the same rule `start_call` records: a GET is Connect when
Connect is enabled, then a gRPC-Web content type, then a gRPC content type,
else Connect. It does not check that the Server enables that protocol;
dispatch still rejects it. `Server#rpc_for(path)` returns the declared unary or
streaming method for an exact path, or nil, and says nothing about handlers.
`Server#call(..., lifecycle: handle)` consumes that Server/path-bound handle once
and leaves terminal ownership to the host. `handle.activate { ... }` scopes
context to the executing task; `handle.finish(delivery:, error: nil,
decision: :processed, http_status: nil)` terminates idempotently. Ordinary
Server#call owns start/processing/unobserved completion. Optional
`TransportRequest.lifecycle` lets a transport activate independent RPC tasks.
`Context#record_failure(error)` retains the first original escaping failure
before framework normalization. It does not itself complete a call.

Processing state (`not_started`, `running`, `finished`), admission/host decision
and delivery observation are independent. A host abort while processing runs
is latched until processing cleanup, with processing callback before terminal
callback. Terminal state is committed before observers run, preventing reentry.
Admission-only calls have no fabricated processing result. Portable Rack
response-finished callbacks take precedence over body close and have their own
label; they never claim native full-write completion. A consumer that neither
closes a body nor runs promised callbacks can leave observation unfinished.
Native Async/Falcon own explicit request exchanges before handler start,
independent handler activation and write/reset/cleanup evidence. An HTTP/2
stream that full host admission refuses while its HEADERS are read gets its
exchange after the refusal, in a session task, and is never activated.
Connection setup before an RPC exists remains outside this scope. See the
[OTel guide](../gems/connectrpc-otel/README.md) for trace semantics, privacy,
HTTP instrumentation nesting and synchronous processor costs.

The optional Sentry package uses the same callbacks and call facts. Its
server observation nests under an open host span and ends at
`processing_finished`, because Rack and Rails hosts send their request
transaction before delivery completes; without a host span it owns a
transaction finished at the terminal callback. Client unary processing and
terminal callbacks run after activation unwinds, native hosts hold processing
through cleanup, and admission rejection finishes without attach, so each of
its callbacks is independent of the executing context. See the
[Sentry guide](../gems/connectrpc-sentry/README.md).

## Explicit HTTP/1.1 client ownership

The Async package's independent `HTTP1Transport` uses exclusive reactor-owned
leases for Connect unary, safe GET and SS/CS. Reservations precede yielding
TCP/TLS setup; retiring resources count toward the cap until their task joins
and final raw close finish. Idle reuse requires normal writer completion, full
HTTP EOF, successful cleanup and native persistent/idle state. A nonblocking
acquisition probe retires FIN or unsolicited data before dispatch. No failed call
is replayed.

A private H1 stream separates response reads from output flushing and caps native
body fragments at 16 KiB. Strict HTTP/1.1 status syntax preserves three-digit
extension statuses for core fallback. Framing validation precedes native header
mutation; leading metadata is snapshotted before chunk trailers. Core retains
terminal decoding and send/error arbitration. Complete unary non-200 responses
stop unfinished uploads destructively and return to core; HTTP 200 requires
writer success. Cleanup failures cannot turn into successful completion.

TLS offers only `http/1.1`, accepts nil or H1 ALPN, and rejects other negotiation
before dispatch. Hostname/peer verification and mTLS remain enabled. The shared
private TLS helper retains H2's existing default. H1 changes no server runtime
policy, H2 connection ownership, or Web rejection behavior.

## Reactor-free native client transport

Since 0.3.0, the optional `connectrpc-hyper` package provides
`ConnectRPC::Hyper::Transport`, a client transport for core's unary, streaming
and native gRPC SPIs that needs no Async reactor. Core keeps every protocol
decision: encoding, framing, headers, limits, deadlines, cancellation and error
mapping. The transport only moves the encoded request and response over hyper,
h2 and rustls in a Rust extension, so it adds no protocol code and core gains
no dependency on it.

Rust owns connections, streams, flow control and waits; Ruby owns option
validation, TLS input validation (with OpenSSL, as core NetHTTP), fixed error
phrases and the lifecycle hooks. Each native wait releases the GVL with an
unblocking function that only signals, runs under `rb_protect`, and resumes the
same operation after a wake without a pending interrupt, so `Thread#raise`,
`Thread#kill`, deadlines and cancellation tokens land at every stage without
repeating a side effect. Rust never calls Ruby from a worker thread. A
process-wide tokio runtime with two workers is created lazily and checked
against the owning PID, so a forked child builds its own runtime and
connections and closes the inherited connection sockets it can identify. The
first use waits for the runtime's start, holding the GVL, for at most 5 s per
attempt; a start that fails or takes longer raises, and a later use retries or
uses the runtime of a start that finished late.

One admitting HTTP/2 connection per origin is shared by every thread; GOAWAY
retires it while a new connection admits, and reconnection is lazy, without
backoff or `wait_for_ready`. That connection policy is deliberately smaller
than connectrpc-async's. Applications already on Async keep its transports;
calls from inside a reactor block it unless Ruby 4.0 and async's worker pool
offload the wait. The [package guide](../gems/connectrpc-hyper/README.md) owns
its options, platform gems and rustls differences, and
[the plan](plans/hyper.md) records the decisions.
