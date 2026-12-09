# HTTP/1.1 client disconnect cancels the server Context

Status: approved plan, tracked in
[#255](https://github.com/jimeh/connectrpc-ruby/issues/255). Jim approved every
recommendation below on 2026-12-09. Base: `f332857` (0.4.0). Branch:
`docs/http1-disconnect-plan`. This PR adds no library code; each phase below
ships as its own PR. File and line references are to `f332857` unless they name
another revision.

## Objective

A handler whose HTTP/1.1 client has gone observes Context cancellation, with
reason `:canceled`, while it still runs, as on the native HTTP/2 hosts since
[#254](https://github.com/jimeh/connectrpc-ruby/pull/254) (`7eacc63`). Go's
`net/http`, which connect-go uses, cancels `Request.Context` when it reads EOF
or an error from the client's connection, and when a response write fails. The
library follows that behaviour on the hosts that own an HTTP/1.1 connection, and
gives Rack and Rails a token that a server-specific hook can cancel.

## Verified facts

Current behaviour:

- No HTTP/1.1 host passes a cancellation token to core. The native application
  passes `stream&.processing_cancellation`, and an HTTP/1.1 request has no
  stream, so `cancellation:` is `nil`
  (`gems/connectrpc-async/lib/connectrpc/async/application.rb:170`, `:209`).
  `ConnectRPC::Rack#call` calls `Server#call` without `cancellation:`
  (`gems/connectrpc-rack/lib/connectrpc/rack.rb:31-33`), and Rails reaches the
  same call through `transfer_response`
  (`gems/connectrpc-on-rails/lib/connectrpc/on_rails/controller.rb:53`,
  `gems/connectrpc-rack/lib/connectrpc/rack.rb:84-86`).
- The documented contract says so: HTTP/1.1 hosts "have no peer disconnect
  signal: EOF, disconnect and host shutdown do not cancel Context"
  (`docs/support.md:621-624`), and the policy table classifies the server
  cancellation signal as "Promised on native HTTP/2 hosts; HTTP/1.1 hosts have
  no disconnect signal" (`docs/support.md:380`). The same limitation appears in
  `docs/design.md:357`, `docs/unary.md:648-649`, `docs/grpc-web.md:180-181`,
  `gems/connectrpc-falcon/README.md:900-901` and
  `gems/connectrpc-rack/README.md:93-95`. The Connect H1 server plan settled
  "No EOF watcher or synthesized Context cancellation on H1 peer EOF/disconnect"
  (`docs/plans/connect-http1-server.md:138`); this plan supersedes that line.
- The standalone Async `Host` serves HTTP/2 only. Falcon is the only native
  HTTP/1.1 server host: `ServerSession` hands an HTTP/1.1 socket to the
  `http1:` factory Falcon passes
  (`gems/connectrpc-async/lib/connectrpc/async/server_session.rb:335-350`,
  `gems/connectrpc-falcon/lib/connectrpc/falcon/server.rb:54-57`), which builds
  an `HTTP1Resource`
  (`gems/connectrpc-falcon/lib/connectrpc/falcon/http1.rb:511`).
- One connection task serves an HTTP/1.1 connection serially:
  `resource.connection.each { |request| dispatch(resource, request) }`
  (`server_session.rb:322`). `dispatch` runs the application in a separate
  handler task (`server_session.rb:467`) and, for unary calls, the connection
  task waits for it (`server_session.rb:496`); for Connect streaming and Web,
  the connection task writes the published response while the handler runs.
  While a unary handler runs, no task reads the socket.
- A response write failure in the connection task marks the resource failed
  and raises (`http1.rb:157-160`); the serve loop then aborts the resource
  (`server_session.rb:323-329`), whose retirement fails raw TCP and cancels the
  handler task (`http1.rb:745-807`). The handler's Context is never cancelled
  on this path; it sees `Async::Cancel` or a failed send.
- Hard stop has the same shape: `HTTP1Resource#abort` launches `retire`, which
  calls `fail_raw` and then cancels and joins the retirement roots
  (`http1.rb:584-601`, `:745-787`). `ServerSession#abort_owned` already
  signals every resource that responds to `cancel_processing` before its other
  teardown (`server_session.rb:704-711`); `HTTP1Resource` does not respond to
  it today.
- A graceful drain waits for the exchange to finish, then half-closes and
  discards input (`http1.rb:606-648`, `:661-671`). Retirement after a delivered
  response half-closes and waits without reading (`http1.rb:324-337`). Neither
  reads while a handler runs.
- Unread request input is read by the connection task only after processing
  has stopped reading (`http1.rb:262-280`, `:351-369`), and framing completion
  is sampled from protocol-http1's body state, never from `empty?`
  (`http1.rb:233-240`).
- The HTTP/2 counterpart creates a `CancellationSource` per request stream,
  passes its token to core and detaches it when processing completes
  (`gems/connectrpc-async/lib/connectrpc/async/connection.rb:838-864`,
  `application.rb:186`, `:213`). Connection teardown signals every stream after
  `fail_raw` and before any yield, task cancel or join
  (`connection.rb:1591-1594`, `:1850-1863`).
- io-stream 0.14.0, already the floor of `connectrpc-async`
  (`gems/connectrpc-async/connectrpc-async.gemspec:39`), adds
  [`Readable#peek_partial`](https://github.com/socketry/io-stream/blob/v0.14.0/lib/io/stream/readable.rb#L272-L306):
  at most one non-blocking read, whose bytes stay in the stream's read buffer
  for the next parser read, returning `nil` on would-block or EOF.
  [`readable?`](https://github.com/socketry/io-stream/blob/v0.14.0/lib/io/stream/readable.rb#L379-L395)
  then tells the two apart. It never yields and never flushes the write
  buffer. Its `sysread_nonblock` does not translate OpenSSL's "unexpected eof"
  into `ConnectionResetError` as the blocking `sysread` does
  ([buffered.rb](https://github.com/socketry/io-stream/blob/v0.14.0/lib/io/stream/buffered.rb#L109-L134)),
  so a watcher must rescue `OpenSSL::SSL::SSLError` itself.

Upstream behaviour (Go 1.27.3, the pinned interop toolchain, `interop/go.mod:3`):

- `conn.serve` starts a background read once the request body has been fully
  consumed, or at once when there is no body
  ([server.go#L2140-L2147](https://github.com/golang/go/blob/go1.27.3/src/net/http/server.go#L2140-L2147)).
- `backgroundRead` reads one byte from the connection
  ([server.go#L745-L783](https://github.com/golang/go/blob/go1.27.3/src/net/http/server.go#L745-L783)).
  Any error, EOF included, goes to `handleReadErrorLocked`, which cancels the
  connection context and so the request context
  ([server.go#L813-L821](https://github.com/golang/go/blob/go1.27.3/src/net/http/server.go#L813-L821)).
  A half-close therefore cancels. The connection reader is the raw
  `net.Conn`, a `*tls.Conn` on TLS
  ([server.go#L2027](https://github.com/golang/go/blob/go1.27.3/src/net/http/server.go#L2027),
  [#L2054](https://github.com/golang/go/blob/go1.27.3/src/net/http/server.go#L2054)),
  whose `Read` returns `io.EOF` for a `close_notify` alert
  ([conn.go#L720-L722](https://github.com/golang/go/blob/go1.27.3/src/crypto/tls/conn.go#L720-L722)).
- A byte read in the background is kept (`hasByte`) and handed to the next
  request's parser. Since Go 1.11 it is treated as a pipelined request and
  cancels nothing; the comment accepts that a client closing after a pipelined
  request is caught only by a later write failure
  ([server.go#L747-L772](https://github.com/golang/go/blob/go1.27.3/src/net/http/server.go#L747-L772)).
- Every foreground connection read that fails also cancels: `connReader.Read`
  calls `handleReadErrorLocked` on any error, so a body read that hits a reset
  or early EOF cancels the request context too
  ([server.go#L856-L862](https://github.com/golang/go/blob/go1.27.3/src/net/http/server.go#L856-L862)).
- A failed response write cancels the context through `checkConnErrorWriter`
  ([server.go#L4278-L4285](https://github.com/golang/go/blob/go1.27.3/src/net/http/server.go#L4278-L4285)).
- When the handler returns, `finishRequest` aborts the pending background read
  by setting a past read deadline and waiting for it, before the next request
  is read
  ([server.go#L785-L797](https://github.com/golang/go/blob/go1.27.3/src/net/http/server.go#L785-L797),
  [#L1714-L1727](https://github.com/golang/go/blob/go1.27.3/src/net/http/server.go#L1714-L1727)).
- connect-go 1.21.1 runs the handler under `request.Context()`
  ([handler.go#L319-L321](https://github.com/connectrpc/connect-go/blob/v1.21.1/handler.go#L319-L321))
  and maps `context.Canceled` to `CodeCanceled`
  ([error.go#L302-L313](https://github.com/connectrpc/connect-go/blob/v1.21.1/error.go#L302-L313)).
- Puma 8.1.0 added `env["puma.connection_closed?"]`
  ([History.md, #4019](https://github.com/puma/puma/blob/v8.2.0/History.md)),
  a predicate over the socket's `TCP_INFO` state
  ([response.rb#L79](https://github.com/puma/puma/blob/v8.2.0/lib/puma/response.rb#L79),
  [server.rb#L207-L228](https://github.com/puma/puma/blob/v8.2.0/lib/puma/server.rb#L207-L228)).
  It is true in `CLOSE_WAIT`, so after a peer FIN, and in the closed states
  after a reset; it is always false off Linux. It reads `to_io`, so it works
  for Puma's TLS sockets too. Rack itself has no disconnect callback.

## Decisions

Each decision gives the recommendation, then the alternatives considered.
Defaults follow `net/http` unless a Ruby-specific hazard needs a stricter rule,
which is then generous or opt-in.

### D1. A host-owned source per request

Falcon's `HTTP1Resource` creates one `CancellationSource` per dispatched
request and the native application passes its token to core where it now
passes `stream&.processing_cancellation`. The application reaches it through
`request.connection.resource`, as the HTTP/2 path reaches its stream. The
source is detached when processing completes, exactly as on HTTP/2, so a
signal after the call committed changes nothing and delivery observation stays
independent.

`HTTP1Resource#cancel_processing` signals the current source, if any, and
returns the escapes for `Teardown.finish`, matching the HTTP/2 resource. Hard
stop then needs no new session code: `ServerSession#abort_owned` already calls
it (`server_session.rb:704-711`). `retire` calls it after `fail_raw` and before
its first yield, so a handler observes cancellation before raw failure, a task
cancel or a join can resume it, as `connection.rb:1850-1863` does. A graceful
drain does not signal; its expiry into an abort does.

Alternatives: a source on `HTTP1Connection` instead of the resource (rejected:
the resource already owns retirement and is what `abort_owned` walks); a
source only for RPC paths (adopted for watching, see D2, but the source itself
is cheap and keeps hard stop uniform).

### D2. Detection while the handler runs

A watcher task per in-flight request observes the connection after the
request body is complete, as Go's background read does. It starts when the
framed request body reaches EOF (protocol-http1's `Fixed#remaining` zero or
`Chunked#length` set, the same predicate as `HTTP1StreamInput.complete?`), or
at dispatch when there is no body. It runs only for requests that core
processes (`Server#handles?`), and stops when processing completes, before
the connection task can read again.

Its loop, on the connection's `IO::Stream`:

1. `peek_partial(1)`. Bytes mean a pipelined request (D3): stop without
   signalling. The bytes stay buffered for the parser.
2. `nil` with `readable?` false is EOF: signal, mark the connection
   non-persistent, stop.
3. Otherwise wait for the socket to become readable and repeat.

`ECONNRESET`, `EPIPE`, `IO::Stream::ConnectionResetError` and
`OpenSSL::SSL::SSLError` from the peek count as a disconnect: signal, mark
non-persistent, stop. An `IOError` from a local close stops without
signalling, because whoever closed the socket owns that signal (D1).

The watcher never consumes a byte the parser needs: `peek_partial` reads into
the same buffer the next `read_request` parses, and it does not yield, so a
stop can land only at the readability wait, which consumes nothing. On TLS the
peek decrypts through the `SSLSocket`, so a `close_notify` alert reads as EOF
and a TLS 1.3 post-handshake message reads as would-block, as `*tls.Conn` does
for Go. Reading on the watcher while the connection task writes a streaming
response is the same split the HTTP/2 connection already makes between its
reader and writer tasks on one stream.

A response write that fails in the connection task signals the source before
the error propagates (`http1.rb:157-160`), as `checkConnErrorWriter` does, and
a request body read that fails because the peer reset or ended the connection
early signals before core sees the read error, as `connReader.Read` does. On
the latter, see D7.

Cost per watched request: one Async task, one non-blocking read at start, and
one readability registration with the selector while it waits. No timer and no
polling, and nothing while a keep-alive connection is idle between requests
(the connection task's own `next_request` read sees EOF there already). Phase 1
records a non-gating before/after measurement of Falcon HTTP/1.1 unary
keep-alive throughput in its PR, run locally with the same script on both
revisions.

Alternatives:

- `MSG_PEEK` on the raw TCP socket. Cheaper per check, but on TLS the raw
  bytes are records: a `close_notify` alert looks like data, so EOF after it
  is never seen. Rejected for one code path that is correct on both.
- Go's one-byte read into a side buffer. Equivalent, but `peek_partial` already
  keeps the byte in the parser's own buffer without a hand-back step.
- Write-failure-only detection. Misses every unary handler, which writes
  nothing until it finishes. Rejected as the main mechanism; kept in addition.
- Periodic `TCP_INFO` polling, as Puma does. Linux-only, adds a timer per
  request and does not see a pipelined byte. Rejected for native hosts; used
  for Puma (D5), where it is the only hook.

### D3. Pipelining

Detection never consumes or parses a pipelined next request. Any byte after
the current request ends detection for that request without signalling, as Go
1.11 and later do. Bytes already in the stream's buffer when the watcher starts
count the same way. The connection task then parses that request after the
response, as today; the existing rule that retirement and hygiene never
consume a following request (`docs/plans/connect-http1-server.md`) still
holds.

A client that pipelines and then closes is detected only when a later write
fails, the same accepted gap as Go's. Alternatives: keep watching for EOF
after the pipelined bytes (rejected: it would need a second read position past
the buffered request, and Go chose not to cancel here).

### D4. Half-close

EOF alone cancels, as Go's background read does. A client that sends
`shutdown(SHUT_WR)` after its request and keeps reading still receives the
response if the handler writes one; its Context is cancelled first. From the
server side a FIN from a client that closed its socket is indistinguishable
from a half-close until a write fails, so a rule that ignored EOF would miss
almost every real disconnect.

Alternatives: ignore EOF and cancel only on reset or write failure (rejected:
a normal client close sends FIN, so this detects almost nothing for unary
calls); an option to choose (rejected until a user needs it; no HTTP/1.1
client in the qualified matrix half-closes).

This differs on purpose from HTTP/2, where END_STREAM is a protocol-level
half-close that never cancels (`docs/support.md:606-609`). HTTP/1.1 has no
request-level half-close; EOF is the transport's.

### D5. Scope and order

1. Falcon native HTTP/1.1 (Phase 1). It owns the connection, the parser and
   the stream, so it gets D1 to D4 in full.
2. Rack and Rails through an env-injected token (Phase 2). Core's Rack
   middleware passes `env["connectrpc.cancellation"]`, when present, as
   `Server#call(cancellation:)`; Rails inherits it through
   `transfer_response`. The value must satisfy core's `_Cancellation`
   interface; the key becomes part of the documented host SPI. Falcon is the
   first hook: `RackGuard` injects the request's token for Rack fallback
   requests on both HTTP/1.1 and HTTP/2, so Rails on Falcon gets the signal.
   For fallback traffic the watcher starts lazily, the first time a listener
   registers on the injected token (core's `CallCancellation` registers one
   when a call starts), so ordinary non-RPC Rack requests pay nothing.
3. Puma (Phase 3). An opt-in middleware, `ConnectRPC::Rack::PumaDisconnect`,
   placed before `ConnectRPC::Rack` or at the front of a Rails stack, injects
   a token when `env["puma.connection_closed?"]` exists and no token is
   present. A request enrols on its token's first listener registration in
   one per-process poller thread, created lazily after fork, which calls the
   predicate for enrolled requests every `interval:` seconds (default 0.1) and
   cancels those that report closed. It unenrols on `rack.response_finished`
   or body close. Listeners therefore run on the poller thread; the existing
   rule that they stay short and nonblocking applies. It is opt-in because it
   adds a thread and a polling period, a Ruby-specific cost Go does not have.
   Rails on Puma uses the same middleware at the front of its stack
   (`config.middleware.insert_before 0, ConnectRPC::Rack::PumaDisconnect`):
   the controller builds its env with `request.env.merge`
   (`gems/connectrpc-on-rails/lib/connectrpc/on_rails/controller.rb:66`), so
   the token reaches `transfer_response`, and the middleware wraps the whole
   stack, so body close still unenrols. Rails on Falcon gets the Falcon hook
   instead. No Rails-specific Puma code is needed.

Rack and Rails hosts without a hook get no signal. Writes there happen after
the application returns, so not even a write failure reaches a running handler.
Their documentation says so and points to deadlines as the bound.

Alternatives: Puma before Rack (rejected: needs the env SPI first);
default-on Puma polling in core's middleware (rejected: a thread per process
nobody asked for); a Puma plugin instead of middleware (rejected: a plugin
cannot see the request env).

### D6. Contract and documentation changes

Each phase updates the documents its change makes wrong.

Phase 1:

- `docs/support.md`: the policy row becomes "Promised on native HTTP/2 hosts
  and Falcon HTTP/1.1; Rack and Rails only through an injected token". The
  cancellation section gains an HTTP/1.1 list: peer EOF (half-close included),
  a reset, a request body read that fails on either, a failed response write,
  and a hard stop; a graceful drain within its grace, normal completion and a
  pipelined next request do not. The Watch paragraph
  (`docs/support.md:630-635`) changes for Falcon HTTP/1.1.
- `docs/design.md`, `docs/unary.md`, `docs/grpc-web.md`, the Falcon README
  cancellation and input retirement sections, and the health README's
  [Watch section](../../gems/connectrpc-health/README.md#watch-streams-the-server-cannot-see-end).
- `docs/upgrading.md`: an entry under the release heading the phase ships in
  (D8), modelled on #254's (`docs/upgrading.md:81-106`): which events now
  cancel, the processing outcome shift (a handler that reaches a commit point
  or `check!` after the signal finishes `canceled` instead of `OK` but
  undelivered; a failed body read finishes `canceled` and skips `on_error`),
  and that listeners may now run in the watcher or connection task.
- Instrumentation needs no code change: OTel, Prometheus/Yabeda and Sentry
  already classify `canceled` (`lib/connectrpc/metrics/subscriber.rb:7`,
  `gems/connectrpc-sentry/README.md:266`). The upgrading entry says that
  HTTP/1.1 `canceled` counts rise and `internal` and `OK`-undelivered counts
  fall, as #254's did.

Phase 2: the env key in `docs/support.md`'s host SPI inventory, the Rack and
Rails READMEs, signatures and the supported/SPI inventory per `docs/rbs.md`.
Phase 3: the Puma middleware's README section, signatures and inventory.

### D7. Failed request body reads

A request body read that fails because the peer reset or closed early signals
the source before the read error reaches core, so the call finishes `canceled`
and is not reported to `on_error`, as the HTTP/2 path does for a reset during
a read since #254. This follows `connReader.Read`. Malformed framing is not a
disconnect and keeps its current outcome.

Alternative: leave body read failures as they are (rejected: the handler would
see `internal` for a client that left, unlike Go and unlike HTTP/2 here).

### D8. Release

Phase 1 changes the outcome of calls whose client leaves, a behaviour the
promised policy row describes. It ships in the next minor release (0.5.0) with
its upgrading entry there, not in a 0.4.x patch. Phases 2 and 3 add API and
can ship in any later minor.

Alternative: ship Phase 1 in 0.4.x as a bug fix (rejected: `docs/support.md`
lists the absence of an HTTP/1.1 signal in the promised row, so changing it is
a contract change, not a fix).

## Non-goals

- Interrupting a handler. Cancellation stays cooperative; nothing stops the
  handler task except the existing hard stop.
- HTTP/1.0 keep-alive specifics, HTTP/1.1 upgrades and `CONNECT`: the
  listener never switches protocols (`http1.rb:88-98`).
- A client-side change. Clients already cancel on their own deadlines and
  tokens.
- Detection before the request body is complete, beyond D7's failed reads.
  Go does not watch then either.
- Servers other than Falcon and Puma. Other Rack servers can inject a token
  through the Phase 2 key.

## Phases

Each phase is one PR, based on the previous one merged.

| Phase | Scope | Packages | Release |
| --- | --- | --- | --- |
| 1 | D1 to D4, D7 for Falcon native HTTP/1.1 (Connect unary and streaming, gRPC-Web); D6 phase 1 docs | `connectrpc-async` (application token plumbing), `connectrpc-falcon` | 0.5.0 |
| 2 | `connectrpc.cancellation` env key in `ConnectRPC::Rack`; Falcon `RackGuard` injection for HTTP/1.1 and HTTP/2 fallback with lazy watch | `connectrpc-rack`, `connectrpc-falcon`, `connectrpc-on-rails` docs | next minor |
| 3 | Opt-in Puma middleware and poller | `connectrpc-rack` (Puma a development dependency only) | next minor |

## Verification map

Every spec uses real sockets and synchronises on observable progress: a
handler that records its Context and enqueues on an `Async::Queue` (or a
`Thread::Queue` for Puma) when it starts, and `on_cancel` listeners that
enqueue an event. Waits are bounded and report the last observed state on
timeout. No fixed sleeps. Phase 1 extends the shape of #254's shared examples
(`gems/connectrpc-async/spec/support/server_cancellation_examples.rb`) for
HTTP/1.1, over plain TCP and TLS, on both pinned Ruby lanes.

| Concern | Evidence |
| --- | --- |
| Close mid-call | Unary, server-stream and Web handlers held after their body is read; the client closes; the listener runs, `cancelled?` is true when the handler unwinds, and the call finishes `canceled`. |
| Reset | Same with `SO_LINGER` 0 so the client sends RST. |
| Half-close | Client `shutdown(SHUT_WR)` after the request; Context cancels and the client still reads the response the handler writes. |
| TLS close | Client sends `close_notify` and keeps the TCP connection; Context cancels. |
| Pipelining (absence) | Two requests in one write; first handler held until the second request's bytes are in the server's stream buffer (observed through a private resource state polled under a deadline); release; the first call finishes `OK` with Context never cancelled and the second is parsed and answered on the same connection. |
| Pipelined then close | First handler held, client half-closes after the pipelined request; no signal until a write fails, then both outcomes match Go's rule. |
| Write failure | Watcher stopped by a pipelined byte, client closes fully; the next server-stream write fails and Context cancels before the handler's send raises. |
| Body read failure | Client sends a partial body and resets; the call finishes `canceled` and `on_error` does not run. Malformed chunked framing keeps its current outcome. |
| Hard stop | `close(grace: 0)`, grace expiry and worker shutdown with a held handler; Context cancels before the handler resumes, siblings and retirement complete when a listener raises. |
| Graceful drain (absence) | Drain with a held handler that finishes within grace; Context never cancelled; the handler's completion is the ordering boundary. |
| Normal completion (absence) | Keep-alive follow-up request on the same connection succeeds; the first call's listener never ran. |
| No watch before body EOF | Client-stream handler reading slowly; client stays connected; no signal while input is open, and the watcher starts only after EOF (private state). |
| Non-RPC traffic | Rack fallback request on Phase 1 starts no watcher (private state); Phase 2 starts one only after a listener registers. |
| Perturbation | Disable the signal in `cancel_processing` and in the watcher once each; the close and hard-stop specs fail at their cancellation assertion. Restore and rerun. |
| Puma (Phase 3) | Real Puma server in-process on Linux: close, reset, half-close and TLS; unenrol on completion (absence through a follow-up request); non-Linux runs skip with a reason. |
| Packages and API | `falcon:verify`, `async:verify`; Phase 2 and 3 add `rack:verify`, `verify:rails`, `rbs:check` and `rbs:package`. |
| Interop | `falcon:interop` and `falcon:conformance:http1` stay green; no official case relies on disconnect. |

## Settled questions

Jim settled these on 2026-12-09, each as recommended:

1. D4: EOF alone cancels, as in Go, with no option.
2. D8: Phase 1 ships in 0.5.0, not a 0.4.x patch.
3. D7: a body read that fails on a reset or early EOF finishes `canceled`.
4. D5: Puma support is an opt-in middleware polling `puma.connection_closed?`
   every 0.1 s by default. Rails on Puma uses the same middleware.

No questions remain open.
