# HTTP/1.1 client disconnect cancels the server Context

Status: approved plan, tracked in
[#255](https://github.com/jimeh/connectrpc-ruby/issues/255). Jim approved every
recommendation below on 2026-12-09, and the io-stream read-ahead choice (D2)
after the Codex and Claude plan reviews. Base: `f332857` (0.4.0). Branch:
`docs/http1-disconnect-plan`. This PR adds no library code; each phase below
ships as its own PR. File and line references are to `f332857` unless they name
another revision. Phase 3, the opt-in Puma middleware, has shipped; D5 item 3
records its implementation decisions.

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
  `gems/connectrpc-rack/lib/connectrpc/rack.rb:84-86`). The controller builds
  that env with `request.env.merge` (`controller.rb:66`), so every key of the
  Rails request env reaches it.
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
- Core builds a call's Context, and with it the `CallCancellation` that
  registers a listener on the host's token (`lib/connectrpc/cancellation.rb:172`),
  before it reads the request body (`lib/connectrpc/server.rb:196-197`).
- Response head and body writes run in the connection task (a Rack app's
  interim response is the exception, D2). async-http's server loop writes
  the head through `write_response` before `write_body`
  ([server.rb#L128-L149](https://github.com/socketry/async-http/blob/v0.105.0/lib/async/http/protocol/http1/server.rb#L128-L149)),
  and Falcon overrides both (`http1.rb:103-108`, `:149-177`). protocol-http1
  0.41.1 turns `EPIPE` and `ECONNRESET` from a write or flush into
  `Protocol::HTTP::RemoteError`
  ([connection.rb#L1066-L1076](https://github.com/socketry/protocol-http1/blob/v0.41.1/lib/protocol/http1/connection.rb#L1066-L1076)),
  and its fixed-length and chunked writers close the response body with that
  error in their own `ensure`, before it reaches Falcon's `write_body` rescue
  ([#L679](https://github.com/socketry/protocol-http1/blob/v0.41.1/lib/protocol/http1/connection.rb#L679),
  [#L726](https://github.com/socketry/protocol-http1/blob/v0.41.1/lib/protocol/http1/connection.rb#L726)).
  The Falcon rescue marks the resource failed and raises (`http1.rb:157-160`);
  the serve loop then aborts the resource (`server_session.rb:323-329`), whose
  retirement fails raw TCP and cancels the handler task (`http1.rb:745-807`).
  The handler's Context is never cancelled on this path; it sees
  `Async::Cancel` or a failed send. A handler's streaming send returns once its
  fragment is queued, not when it reaches the wire
  (`gems/connectrpc-async/lib/connectrpc/async/stream_exchange.rb:6-8`).
- Hard stop has the same shape: `HTTP1Resource#abort` launches `retire`, which
  calls `fail_raw` (a `shutdown(SHUT_RDWR)`, not a close, `http1.rb:677-682`)
  and then yields once and cancels and joins the retirement roots
  (`http1.rb:584-601`, `:745-787`). `ServerSession#abort_owned` launches
  `retire_session`, which already signals every resource that responds to
  `cancel_processing` before its other teardown (`server_session.rb:679-711`);
  `HTTP1Resource` does not respond to it today.
- A graceful drain waits for the exchange to finish, then half-closes and
  discards input (`http1.rb:606-648`, `:661-671`). Retirement after a delivered
  response half-closes and waits without reading (`http1.rb:324-337`). Neither
  reads while a handler runs.
- Unread request input is read by the connection task only after processing
  has stopped reading (`http1.rb:262-280`, `:351-369`). That hygiene read
  swallows its own errors (`http1.rb:365-368`). Framing completion is sampled
  from protocol-http1's body state, never from `empty?` (`http1.rb:233-240`);
  a chunked body's `length` is set only after its trailers are read
  ([chunked.rb#L105-L120](https://github.com/socketry/protocol-http1/blob/v0.41.1/lib/protocol/http1/body/chunked.rb#L105-L120)).
  A chunked body that ends early inside a chunk-size line raises
  `ProtocolError` from the line parser, not `EOFError`
  ([connection.rb#L389-L415](https://github.com/socketry/protocol-http1/blob/v0.41.1/lib/protocol/http1/connection.rb#L389-L415)).
- The HTTP/2 counterpart creates a `CancellationSource` per request stream,
  passes its token to core and detaches it when processing completes
  (`gems/connectrpc-async/lib/connectrpc/async/connection.rb:838-864`,
  `application.rb:186`, `:213`). Connection teardown signals every stream after
  `fail_raw` and before any yield, task cancel or join
  (`connection.rb:1591-1594`, `:1850-1863`).
- `connectrpc-async` requires io-stream `>= 0.14.0, < 1`
  (`gems/connectrpc-async/connectrpc-async.gemspec:40`). Its stream exposes the
  wrapped socket as `io`
  ([buffered.rb#L66](https://github.com/socketry/io-stream/blob/v0.14.0/lib/io/stream/buffered.rb#L66))
  and keeps read-ahead in `@read_buffer`, which every parser read consumes
  first. Its public
  [`peek_partial`](https://github.com/socketry/io-stream/blob/v0.14.0/lib/io/stream/readable.rb#L272-L306)
  returns buffered bytes without reading when the buffer is not empty, and
  returns `nil` for `:wait_readable`, `:wait_writable` and EOF alike.
  [`Buffered#readable?`](https://github.com/socketry/io-stream/blob/v0.14.0/lib/io/stream/buffered.rb#L92-L96)
  is false once the stream read EOF and otherwise asks the socket, which for a
  plain socket is a `recv(MSG_PEEK)`
  ([shim/readable.rb#L19-L34](https://github.com/socketry/io-stream/blob/v0.14.0/lib/io/stream/shim/readable.rb#L19-L34)).
  async-http uses that public pair only to test an idle client connection
  ([connection.rb#L79-L83](https://github.com/socketry/async-http/blob/v0.105.0/lib/async/http/protocol/http1/connection.rb#L79-L83)).
- The repository's patch-pin tier and its daily pins-lifted canary
  (`docs/development.md:319-352`, `:421-450`) widen every third-party
  `~> x.y.z` requirement of a local gemspec automatically
  (`scripts/dependency_canary.rb:94-103`).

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
- The parser reads through `c.bufr`, a `bufio.Reader` over that connection
  ([server.go#L1049-L1054](https://github.com/golang/go/blob/go1.27.3/src/net/http/server.go#L1049-L1054)),
  so a pipelined request can already sit in `bufio` while the background read
  goes to the socket and sees a later EOF, which cancels.
- A byte the background read itself receives is kept (`hasByte`) and handed to
  the next request's parser. Since Go 1.11 it is treated as a pipelined request
  and cancels nothing; the comment accepts that a client closing after it is
  caught only by a later write failure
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
- connect-go 1.21.1 derives the handler context from `request.Context()`, with
  or without a Connect timeout
  ([protocol_connect.go#L117-L137](https://github.com/connectrpc/connect-go/blob/v1.21.1/protocol_connect.go#L117-L137)),
  passes it to the implementation
  ([handler.go#L319-L351](https://github.com/connectrpc/connect-go/blob/v1.21.1/handler.go#L319-L351)),
  and maps `context.Canceled` to `CodeCanceled`
  ([error.go#L302-L313](https://github.com/connectrpc/connect-go/blob/v1.21.1/error.go#L302-L313)).
- Puma added `env["puma.connection_closed?"]` in 8.1.0
  ([v8.1.0 response.rb#L78](https://github.com/puma/puma/blob/v8.1.0/lib/puma/response.rb#L78);
  absent in 8.0.0; the
  [8.1.0 release notes](https://github.com/puma/puma/blob/v8.1.0/History.md)
  list it as "Add `Puma::Client.connection_closed?` API",
  [#4019](https://github.com/puma/puma/pull/4019)). In 8.2.0
  ([response.rb#L79](https://github.com/puma/puma/blob/v8.2.0/lib/puma/response.rb#L79),
  [server.rb#L168-L228](https://github.com/puma/puma/blob/v8.2.0/lib/puma/server.rb#L168-L228))
  it reads the socket's `TCP_INFO` state through `to_io`:
  - it is true in `CLOSE_WAIT`, after a peer FIN, and in the closed states;
  - it is false for anything but a `TCPSocket`, so for UNIX sockets, and
    wherever `Socket::TCP_INFO` is undefined;
  - it sees TCP state only, so not a TLS `close_notify` sent without a FIN,
    and not whether a FIN followed pipelined data;
  - a `getsockopt` error, as on a socket Puma already closed, sets
    `@precheck_closing = false`, which turns the predicate and Puma's own
    pre-response checks off for the whole server.
  Puma checks the same predicate before it writes a response and closes
  instead
  ([response.rb#L61](https://github.com/puma/puma/blob/v8.2.0/lib/puma/response.rb#L61),
  [#L153](https://github.com/puma/puma/blob/v8.2.0/lib/puma/response.rb#L153)),
  so a client that half-closed gets no response from Puma today. Rack itself
  has no disconnect callback.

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

Once a watcher (D2) or a failed read (D7) has signalled for an EOF or a
transport error, the resource records that the peer is gone, and every later
request it dispatches on that connection gets a source that is already
cancelled when it is created, before core builds the Context. This is Go's
connection context, created once per connection
([server.go#L2050-L2052](https://github.com/golang/go/blob/go1.27.3/src/net/http/server.go#L2050-L2052))
and passed to every `readRequest`
([server.go#L2074-L2075](https://github.com/golang/go/blob/go1.27.3/src/net/http/server.go#L2074-L2075)):
`handleReadErrorLocked` cancels it
([server.go#L813-L817](https://github.com/golang/go/blob/go1.27.3/src/net/http/server.go#L813-L817)),
and each request's context derives from it
([server.go#L1089-L1090](https://github.com/golang/go/blob/go1.27.3/src/net/http/server.go#L1089-L1090)).
A watcher that stopped on a pipelined byte records nothing; it saw no EOF.

`HTTP1Resource#cancel_processing` signals the current source, if any, and
returns the escapes for `Teardown.finish`, matching the HTTP/2 resource. Hard
stop then needs no new session code: `retire_session` already calls it
(`server_session.rb:697-711`). `retire` calls it after `fail_raw` and before
its first yield, so a handler observes cancellation before raw failure, a task
cancel or a join can resume it, as `connection.rb:1850-1863` does. A graceful
drain does not signal; its expiry into an abort does. The resource's own
teardown is the only signal on that path: the watcher and the write hook (D2)
and the failed-read rule (D7) all ignore any outcome once the resource has
failed raw TCP itself (`raw_failed?`), so a broken `cancel_processing` cannot
hide behind any of them. Throughout this plan, a local failure means one seen
after `raw_failed?`.

Alternatives: a source on `HTTP1Connection` instead of the resource (rejected:
the resource already owns retirement and is what `retire_session` walks); a
source only for RPC paths (adopted for watching, see D2, but the source itself
is cheap and keeps hard stop uniform).

### D2. Detection while the handler runs

A watcher per in-flight request observes the connection after the request
body is complete, as Go's background read does. One parked task per
connection runs them (see "Watcher shape" below). protocol-http1 has no
equivalent of Go's `registerOnHitEOF`, so whichever task reads the body checks
framing completion (`Fixed#remaining` zero or `Chunked#length` set, the
predicate of `HTTP1StreamInput.complete?`) after each read and starts the
watcher when it holds. A request without a body starts it at dispatch. It runs
only for requests that core processes (`Server#handles?`), and stops when
processing completes, before the connection task can read again.

The watcher reads ahead through a private helper, one non-blocking read on
the stream's socket:

1. Call `stream.io.read_nonblock(size, exception: false)`.
2. Bytes: append them to the stream's `@read_buffer`, where the next parser
   read finds them, and stop without signalling (D3).
3. `:wait_readable` or `:wait_writable`: wait for that event on the socket and
   repeat. A TLS read that must write first therefore waits for writability,
   not for data that may never come. A socket timeout never ends detection.
   An operator who configures Falcon's `timeout` (default `nil`,
   [falcon environment/server.rb#L36-L38](https://github.com/socketry/falcon/blob/v0.57.0/lib/falcon/environment/server.rb#L36-L38))
   gets it set on every accepted socket: io-endpoint calls `set_timeout` on
   what Falcon's `socket_accept` returns
   ([io-endpoint wrapper.rb#L203-L214](https://github.com/socketry/io-endpoint/blob/v0.19.0/lib/io/endpoint/wrapper.rb#L203-L214),
   `gems/connectrpc-falcon/lib/connectrpc/falcon/endpoint.rb:44-49`), and
   `Accepted#timeout=` sets it on the raw socket (`server_session.rb:220-222`).
   Async's `io_wait` without an explicit timeout falls back to it and raises
   `IO::TimeoutError`
   ([scheduler.rb#L311-L331](https://github.com/socketry/async/blob/v2.46.0/lib/async/scheduler.rb#L311-L331)).
   The watcher therefore passes the raw socket's timeout explicitly when one
   is set (on TLS, the TCP socket's under the `SSLSocket`), which makes an
   expired wait return instead of raise, and waits again. Go likewise clears
   the read deadline before its background read
   ([server.go#L741](https://github.com/golang/go/blob/go1.27.3/src/net/http/server.go#L741)).
4. `nil` (EOF, a FIN or a TLS `close_notify`): signal and stop.
5. Any `SystemCallError` (`ECONNRESET`, `EPIPE`, `ETIMEDOUT` from TCP
   keepalive, `EHOSTUNREACH` and the rest), `IO::Stream::ConnectionResetError`
   or `OpenSSL::SSL::SSLError` (including OpenSSL's unexpected EOF, a FIN
   without `close_notify`): signal and stop. Go cancels on any read error.

An `IOError`, or any outcome after the resource has failed raw TCP itself
(`raw_failed?`), stops in state `stopped_local` without signalling: the
resource owns that signal (D1). When processing completes, the watcher stops
in state `stopped_complete`.
The watcher does not change the connection's persistence. After EOF the
connection task's next read sees the same EOF, after serving any request the
parser already buffered (D3).

The helper never consumes a byte the parser needs: it appends to the buffer
the parser reads first, and it does not yield between the read and the
append, so a stop can land only at the event wait, which consumes nothing. On
TLS the read decrypts through the `SSLSocket`, so `close_notify` reads as EOF
and a TLS 1.3 post-handshake message reads as would-block, as `*tls.Conn` does
for Go. Reading on the watcher while the connection task writes a streaming
response is the same split the HTTP/2 connection already makes between its
reader and writer tasks on one stream.

Residual risk for the Phase 1 specs: on TLS, a watcher read that returned
`:wait_writable` while the connection task writes interleaves `SSL_read` and
`SSL_write` across fibers on one `SSLSocket`. The HTTP/2 hosts already do this,
but no spec covers a pending read that must write first. The bounded real TLS
case in the verification map has to exercise it, alongside a streaming
response.

The helper's only coupling to io-stream internals is the `@read_buffer`
instance variable. `connectrpc-async` therefore moves io-stream to the
patch-pinned tier, `~> 0.14.0`, with the reason in the gemspec comment, a row
in `docs/development.md`'s patch-pin table, an `UpstreamContract` check and
`upstream_contract_spec.rb` examples, and the package check's expected
requirement string. The examples check behaviour, not only shape: the buffer
is a mutable `String` at rest, and bytes appended to it come back from the
next `read_partial` and `gets` before any socket read. The daily
pins-lifted canary widens the pin like the others and reports when a newer
io-stream breaks it. A possible future step, not taken now, is to ask io-stream
for a public read-ahead call that returns the wait direction; with one, the
pin returns to the floor policy.

A transport failure while writing the response signals the source before the
error reaches body cleanup or the producer, as `checkConnErrorWriter` does:

- the `write_response` and `write_interim_response` overrides signal when the
  head write fails. Only publication routes (Connect streaming and gRPC-Web)
  write the head while the handler runs; a unary route writes it after
  `handler.wait` returns (`server_session.rb:494-496`), when the source is
  already detached. With the default 256 KiB write threshold
  ([writable.rb#L9-L10](https://github.com/socketry/io-stream/blob/v0.14.0/lib/io/stream/writable.rb#L9-L10),
  `BLOCK_SIZE` at
  [readable.rb#L9-L10](https://github.com/socketry/io-stream/blob/v0.14.0/lib/io/stream/readable.rb#L9-L10);
  writes drain only once the buffer reaches it,
  [writable.rb#L55-L63](https://github.com/socketry/io-stream/blob/v0.14.0/lib/io/stream/writable.rb#L55-L63))
  a head failure usually surfaces at the first flush inside a body writer,
  which the body hook covers. Phase 1's native routes never send an interim
  response (`http1.rb:222-223`), but Rack apps on the fallback can send 100
  and 103 through `RackGuard` (`rack_guard.rb:21-30`). That write runs in the
  app's own request task (`rack_guard.rb:42-65`, through async-http's
  [request.rb#L85-L90](https://github.com/socketry/async-http/blob/v0.105.0/lib/async/http/protocol/http1/request.rb#L85-L90)),
  and protocol-http1 flushes it at once
  ([connection.rb#L320-L332](https://github.com/socketry/protocol-http1/blob/v0.41.1/lib/protocol/http1/connection.rb#L320-L332)),
  so the interim hook matters from Phase 2;
- every watched response body is wrapped in `HTTP1ResponseBody` (today only
  bodies with an input retirement are), whose `close(error)` signals before
  the inner body closes, so it runs inside protocol-http1's body writer
  `ensure`, before async-http closes the outer body while unwinding;
- the `write_body` override's rescue signals too. protocol-http1 writes the
  connection header before it enters any body writer
  ([connection.rb#L794-L822](https://github.com/socketry/protocol-http1/blob/v0.41.1/lib/protocol/http1/connection.rb#L794-L822)),
  and on HTTP/1.1 it writes `connection: close` for a non-persistent response
  ([connection.rb#L179-L185](https://github.com/socketry/protocol-http1/blob/v0.41.1/lib/protocol/http1/connection.rb#L179-L185)),
  such as the answer to a request that sent `Connection: close`. A failure
  that crosses io-stream's flush threshold there never reaches the body
  writer's `close(error)`. The rescue covers that write and the empty-body
  path; it skips an error the wrapper recorded from the producer, and
  signalling twice is harmless.

Only transport errors from the write side signal: `Protocol::HTTP::RemoteError`,
any `SystemCallError`, `IO::Stream::ConnectionResetError` and
`OpenSSL::SSL::SSLError`, and none once the failure is local (D1).
`close(error)` also receives errors raised by the producer through `body.read`,
which can be an `EPIPE` from somewhere else, so the class alone is not enough:
the wrapper's `read` records any error it raises, and `close` does not signal
for that error. An application or output failure re-raised from `body.read`
(`http1.rb:396-405`), a `ContentLengthError` and the input retirement's own
errors do not signal.

A failed write also reaches the existing abort: async-http's loop returns on
`RemoteError`
([server.rb#L168-L170](https://github.com/socketry/async-http/blob/v0.105.0/lib/async/http/protocol/http1/server.rb#L168-L170)),
the serve loop aborts the resource, and `retire` signals before it yields
(D1). The write hook's own contribution is the order: the handler observes
cancellation before body cleanup, admission and close callbacks and delivery
observation run, which retirement alone cannot promise.

Watcher shape (amended for
[#275](https://github.com/jimeh/connectrpc-ruby/issues/275)). Phase 1 started
an Async task per watched request and cancelled it when processing completed.
On a Connect unary echo that cost about 48 µs per request, most of the 20%
throughput drop #275 reports. The task's creation and the cancel's two
backtraces, taken on the handler's deep stack, account for nearly all of it;
the socket wait itself is close to free. Now one long-lived watcher task per
connection runs that connection's watchers in turn and parks between them.
Detection keeps Phase 1's timing:

- Starting a watcher resumes the parked task at once, where a new task
  started. It reads, classifies, signals or registers its first wait before
  the caller continues, so every poll that would have seen a Phase 1 watcher
  sees this one. Queuing the task's turn instead would register the wait
  after the next poll whenever the caller was itself resumed from the ready
  queue, as the connection task is after the previous watcher's stop. A call
  that completes within that loop iteration would then go uncancelled. The
  first watch creates the task before running it, so the loop owns it even
  when a timeout or cancel raises into the caller after the task's first
  wait and before the start returns.
- A waiting watcher stops through a preallocated exception with an empty
  backtrace, raised into its wait with `Fiber.scheduler.raise`, where Async's
  cancel also lands. A watcher never reads after its processing completed, so
  the connection task's next read loses no byte.
- Retirement cancels the parked task as one of its roots, which ends a
  waiting watcher in `stopped_local`, as before, and ends a parked task
  without waiting for the session to close. A parked task that is busy
  (a listener that blocked) or has ended (retirement, a failure, or Ruby 4
  delivering a socket close to a fiber that once waited on it) is replaced at
  the next watch. Once raw TCP has failed, a watch starts no task and stops
  its watcher in `stopped_local`, the state its first read would have given.

Listeners still run in the watcher task. Its parent is now the session
lifetime, as a handler's is, rather than the request's processing task. A
new task inherited the fiber storage of the fiber that started it and had no
fiber-locals. The parked task copies the storage captured at start before it
runs each watcher, and clears that storage and every fiber-local before it
parks again. It sets storage keys one by one because `Fiber#storage=` is
experimental. State a listener keeps on the `Fiber` object itself, outside
storage and fiber-locals, now persists across the connection's requests.

Cost per watched request: one switch into the parked task and one
non-blocking read at start, one read per wake, and, when the first read
waits, an event registration and a raise to stop it. A connection holds one
parked task from its first watched request until it retires. No polling, and
no timer unless the socket has a timeout, then one per timeout period of a
long handler. Nothing runs while a keep-alive connection is idle between
requests (the connection task's own `next_request` read sees EOF there).
`mise run falcon:bench:http1` measures Falcon HTTP/1.1 unary keep-alive
throughput, non-gating. On one machine, Ruby 3.4.12, as the median of three
alternating rounds of five runs, it measured 3,133 requests per second on one
connection with a task per request and 3,419 with the parked task (3,703 and
3,952 on four connections).
[#318](https://github.com/jimeh/connectrpc-ruby/issues/318) later retired
that task; the benchmark harness's `falcon-h1-16b-c1` and `falcon-h1-16b-c8`
groups run the watcher ablation now (see
[Benchmarks](../development.md#benchmarks)).

Alternatives:

- io-stream's public `peek_partial` and `readable?`, as async-http uses them.
  No pin, but `peek_partial` reports a TLS read that must write as `nil`, so
  the watcher would wait on the wrong event or spin, and it never reads past
  bytes the parser buffered, so it misses Go's EOF after a buffered pipelined
  request. Rejected by Jim in favour of the pinned helper.
- Asking io-stream for that public call first and holding Phase 1 until a
  release ships it. Not taken now; see the future step above.
- `MSG_PEEK` on the raw TCP socket. Cheaper per check, but on TLS the raw
  bytes are records: a `close_notify` alert looks like data, so EOF after it
  is never seen.
- Write-failure-only detection. Misses every unary handler, which writes
  nothing until it finishes. Rejected as the main mechanism; kept in addition.
- Periodic `TCP_INFO` polling, as Puma does. Linux-only, adds a timer per
  request and cannot see a TLS `close_notify`. Rejected for native hosts; used
  for Puma (D5), where it is the only hook.
- A task per watched request, Phase 1's shape. Simplest, but replaced by the
  parked task for its cost (#275).
- Queuing the parked task's turn when the first read must wait, instead of
  switching to it. A handler that never yields then completes before the
  turn, so its watcher never waits. Measured against a task per request, it
  saved about 54 µs per request, where the switch saves about 36. Rejected
  because it moves detection later by up to one loop iteration (see the first
  bullet above), which can drop a cancellation that Phase 1 delivered.
- A delayed start, watching only calls that outlive a delay. It would miss an
  EOF that arrives before the delay ends, which changes when, and whether, a
  call is cancelled. Not needed once the parked task removed most of the
  cost.
- Waking a waiting watcher without an exception. Async 2.46's `io_wait`
  retries a wake that reports no readiness, so only a raise ends the wait.

### D3. Pipelining

Detection never consumes or parses a pipelined next request. It follows Go's
two cases:

- A byte the watcher itself reads, after it started, ends detection for the
  current request without signalling, as Go 1.11 and later do for `hasByte`.
  The byte stays in the parser's buffer.
- Bytes the parser had already buffered when the watcher started do not end
  detection. The watcher still reads the socket past them, so a later EOF or
  reset cancels the current request, as Go's background read past `bufio`
  does. The buffered request is then still parsed after the response and
  starts with an already-cancelled source (D1), as Go's next request starts
  with the already-cancelled connection context. It does not wait for its own
  body to end: core checks the Context before it invokes a streaming handler
  (`lib/connectrpc/streaming/server_execution.rb:60-61`), so a client-stream
  request finishes `canceled` without entering its handler, where it could
  otherwise park before its first read.

The existing rule that retirement and hygiene never consume a following
request (`docs/plans/connect-http1-server.md`) still holds.

A client that pipelines after the watcher started and then closes is detected
for the current request only when a later write fails, the same accepted gap
as Go's; a half-close never makes that write fail, so the current call
finishes normally. The gap covers only the current request: the pipelined
request is parsed next, its own watcher reads the EOF and cancels it, as Go's
background read does for that request. Both responses are still written.
Alternatives: stop at any buffered byte (rejected: diverges from Go and loses
the EOF); keep watching after a byte the watcher read (rejected: Go chose not
to cancel there, and it would need a second read position).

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
half-close that never cancels (`docs/support.md:607-609`). HTTP/1.1 has no
request-level half-close; EOF is the transport's.

### D5. Scope and order

1. Falcon native HTTP/1.1 (Phase 1). It owns the connection, the parser and
   the stream, so it gets D1 to D4 and D7 in full.
2. Rack and Rails through an env-injected token (Phase 2). `ConnectRPC::Rack`
   (`gems/connectrpc-rack`) passes `env["connectrpc.cancellation"]`, when
   present, as `Server#call(cancellation:)`; Rails inherits it through
   `transfer_response` and the controller's `request.env.merge`. The value must
   satisfy core's `_Cancellation` interface; the key becomes part of the
   documented host SPI. Falcon is the first hook: `RackGuard` injects the
   request's token for Rack fallback requests on both HTTP/1.1 and HTTP/2, so
   Rails on Falcon gets the signal. On HTTP/1.1 the fallback watcher starts at
   the later of two events: the first listener registering on the injected
   token, and the request body reaching EOF (D2). Core registers that listener
   when it builds the Context, before it reads the body
   (`server.rb:196-197`), so starting on registration alone would read the
   RPC's own body bytes as a pipelined request and stop. Ordinary non-RPC Rack
   requests register no listener and pay nothing. Phase 2 correction: only a
   registration on the request's own thread counts, because starting the
   watcher's Async task from another thread fails with a `FiberError`. A
   listener registered from another thread still runs on a signal; the
   `ConnectRPC::Rack` and Rails listener registers on the request's fiber.
3. Puma (Phase 3). An opt-in middleware, `ConnectRPC::Rack::PumaDisconnect`,
   placed before `ConnectRPC::Rack` or at the front of a Rails stack, injects
   a token when `env["puma.connection_closed?"]` exists and no token is
   present:
   - A request enrols on its token's first listener registration in one
     per-process poller thread, created lazily and again after fork. The
     poller calls the predicate for enrolled requests every `interval:`
     seconds (default 0.1) and cancels those that report closed. Puma has
     already read the whole body by then, so there is no body-EOF condition.
   - The middleware unenrols in its own `ensure`, before it returns to Puma,
     under the same mutex the poller holds for each poll. The predicate
     therefore never runs on a socket Puma has closed, which would turn
     Puma's closed-socket checks off for the whole server.
   - Listeners run on the poller thread, so the rule that they stay short and
     nonblocking applies.
   - It is opt-in because it adds a thread and a polling period, a
     Ruby-specific cost Go does not have.
   - It inherits the predicate's limits, which its documentation states: TCP
     sockets only (nothing behind a UNIX socket, a common nginx setup), only
     where `Socket::TCP_INFO` is defined (qualified on Linux), no TLS
     `close_notify` without a FIN, and a FIN after pipelined data cancels.
     Puma itself skips the response to a client that half-closed.
   - Rails on Puma uses the same middleware at the front of its stack
     (`config.middleware.insert_before 0, ConnectRPC::Rack::PumaDisconnect`):
     the token reaches `transfer_response` through `request.env.merge`
     (`controller.rb:66`), and the middleware wraps the whole stack. Rails on
     Falcon gets the Falcon hook instead. No Rails-specific Puma code is
     needed.
   - Phase 3 decisions. A registration from any thread enrols the request.
     Phase 2's same-thread rule exists because Falcon starts an Async task
     on the request's reactor; the Puma poller is a plain thread. A
     registration after the middleware's `ensure` ran never enrols, so
     nothing can poll a socket Puma may have closed. The poller cancels the
     tokens a sweep found closed after it releases the poll mutex, so
     listeners never run under it and cannot stall another request's
     unenrolment. A listener can therefore run after `call` returned, but
     only for a request whose close a sweep had already observed; core has
     unregistered its listener at commit, so the call's outcome cannot
     change. There is one poller per process for each distinct `interval:`,
     which is one thread for the usual single mount.

Rack and Rails hosts without a hook get no signal. Writes there happen after
the application returns, so not even a write failure reaches a running handler.
Their documentation says so and points to deadlines as the bound.

Alternatives: Puma before Rack (rejected: needs the env SPI first);
default-on Puma polling in `ConnectRPC::Rack` (rejected: a thread per process
nobody asked for); a Puma plugin instead of middleware (rejected: a plugin
cannot see the request env).

### D6. Contract and documentation changes

Each phase updates the documents its change makes wrong, and only those: a
promised row describes only shipped behaviour.

Phase 1:

- `docs/support.md`: the policy row becomes "Promised on native HTTP/2 hosts
  and Falcon HTTP/1.1; Rack and Rails have no disconnect signal". The
  cancellation section gains a Falcon HTTP/1.1 list: peer EOF (half-close and
  TLS `close_notify` included), a reset, a request body read that fails on
  either, a failed response write, and a hard stop; a graceful drain within
  its grace, normal completion and a byte the watcher reads from a pipelined
  next request do not. A later request on a connection already known gone
  starts cancelled (D1). The Watch paragraph (`docs/support.md:630-635`)
  changes for Falcon HTTP/1.1, and the half-close clause of
  `docs/support.md:607-609` is scoped to HTTP/2 (D4); its normal-completion
  and graceful-drain clauses stay true for both.
- `docs/design.md:356` ("END_STREAM and half-close add no signal") is scoped
  to HTTP/2.
- The listener-task sentence in `docs/support.md:616-619` names the
  watcher among the host tasks listeners may run in.
- The Falcon HTTP/1.1 sentences in `docs/design.md:357`, `docs/unary.md:648-649`,
  `docs/grpc-web.md:180-181`, `docs/streaming.md:226-230` and
  `gems/connectrpc-falcon/README.md:900-901`,
  the Falcon README's input retirement section, and the health README's
  [Watch section](../../gems/connectrpc-health/README.md#watch-streams-the-server-cannot-see-end).
  Their Rack and Rails halves stay as they are.
- `docs/development.md`: the io-stream patch pin (D2).
- `docs/upgrading.md`: an entry under the release heading the phase ships in
  (D8), modelled on #254's (`docs/upgrading.md:81-106`): which events now
  cancel, the processing outcome shift (a handler that reaches a commit point
  or `check!` after the signal finishes `canceled` instead of `OK` but
  undelivered; a failed body read finishes `canceled` and skips `on_error`),
  that listeners may now run in the watcher or connection task, and the
  io-stream pin.
- Instrumentation needs no code change: OTel, Prometheus/Yabeda and Sentry
  already classify `canceled` (`lib/connectrpc/metrics/subscriber.rb:7`,
  `gems/connectrpc-sentry/README.md:266`). The upgrading entry says that
  Falcon HTTP/1.1 `canceled` counts rise and `internal` and `OK`-undelivered
  counts fall, as #254's did.

Phase 2: the policy row and cancellation section gain Rack and Rails through the
injected token; the Rack and Rails halves of `docs/design.md:357`,
`docs/unary.md:648-649` and `gems/connectrpc-falcon/README.md:900-901`; the Rack
README limitations (`gems/connectrpc-rack/README.md:93-95`); the Rails README;
the env key in `docs/support.md`'s host SPI inventory; signatures and the
supported/SPI inventory per `docs/rbs.md`; and an upgrading entry, because
existing `ConnectRPC::Rack` and Rails calls served by Falcon's fallback start
cancelling on disconnect without any application change. The entry names its
scope. On the HTTP/1.1 fallback that is a disconnect after the request body was
read (D5), or on a connection already known gone (D1), and a failed `rack.input`
read keeps its current outcome, because D7 covers only the native path;
extending it is left until a Rack user needs it. On the HTTP/2 fallback the
injected token is the stream's own, which a peer reset signals
(`gems/connectrpc-async/lib/connectrpc/async/connection.rb:894-900`), so a reset
before processing commits, including during a `rack.input` read that ConnectRPC
makes after it builds the Context (`server.rb:196-197`), finishes `canceled`
under core's usual deadline arbitration, as native HTTP/2 calls have since #254.
A reset after commit affects only delivery, because core unregisters its
listener when it commits. A Rails middleware that reads the body first surfaces
its own error. Phase 3: the Puma middleware's README section with its limits,
signatures and inventory.

### D7. Failed request body reads

A request body read that fails because the peer reset or closed early signals
the source before the read error reaches core, so the call finishes `canceled`
and is not reported to `on_error`, as the HTTP/2 path does for a reset during
a read since #254. This follows `connReader.Read`.

The decision keys on the transport, not on the parser's exception class,
because an early FIN inside a chunk-size or trailer line surfaces as
`ProtocolError`. After a failed read, the host signals when the error or its
cause is one of D2's transport errors, or when the stream's read side has
ended: io-stream's `readable?` is false once the stream read EOF, and on an
open socket it peeks without consuming. Otherwise the failure is malformed
framing on a live connection and keeps its current outcome. A failed read
after the resource has failed raw TCP itself (`raw_failed?`) never signals:
hard stop owns that signal (D1). A client that
sends malformed framing and closes at once may be reported either way; it has
left in both cases.

The input retirement's hygiene reads after processing (`http1.rb:351-369`)
never signal: they swallow their errors, the source is detached by then, and
they follow the existing "never signal RPC cancellation" rule
(`http1.rb:470-472`).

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
- Filing upstream with io-stream or Puma. Jim declined that for now.

## Phases

Each phase is one PR, based on the previous one merged.

| Phase | Scope | Packages | Release |
| --- | --- | --- | --- |
| 1 | D1 to D4 and D7 for Falcon native HTTP/1.1 (Connect unary and streaming, gRPC-Web); io-stream patch pin; D6 phase 1 docs; `rbs:check` for the new private methods | `connectrpc-async` (application token plumbing, read-ahead helper, pin), `connectrpc-falcon` | 0.5.0 |
| 2 | `connectrpc.cancellation` env key in `ConnectRPC::Rack`; Falcon `RackGuard` injection for HTTP/1.1 and HTTP/2 fallback with the D5 watcher start; D6 phase 2 docs | `connectrpc-rack`, `connectrpc-falcon`, `connectrpc-on-rails` docs | next minor |
| 3 | Opt-in Puma middleware and poller | `connectrpc-rack` (Puma a development dependency only) | next minor |

## Verification map

Every spec uses real sockets and synchronises on observable progress: a handler
that records its Context and enqueues on an `Async::Queue` (or a `Thread::Queue`
for Puma) when it starts, `on_cancel` listeners that enqueue an event, and a
private watcher state (`waiting`, `stopped_pipelined`, `signalled`,
`stopped_local`, `stopped_complete`) that specs poll under a bounded deadline
where no event exists. Waits report the last observed state on timeout. No fixed
sleeps. Each case asserts processing outcome and delivery separately. Phase 1
extends the shape of #254's shared examples
(`gems/connectrpc-async/spec/support/server_cancellation_examples.rb`) for
HTTP/1.1, over plain TCP and TLS, on both pinned Ruby lanes.

| Concern | Evidence |
| --- | --- |
| Close mid-call | Unary, server-stream and Web handlers held after their body is read, with fixed-length and chunked bodies; the client closes; the listener runs, `cancelled?` is true when the handler unwinds, and the call finishes `canceled`. |
| Reset | Same with `SO_LINGER` 0 so the client sends RST. |
| Half-close | Client `shutdown(SHUT_WR)` after the request; Context cancels and the client still reads the response the handler writes. |
| TLS close | Client sends `close_notify` and keeps the TCP connection; Context cancels. |
| TLS EOF without `close_notify` | Client closes the raw TCP socket under its `SSLSocket`; the watcher's `SSLError` path cancels. |
| TLS write direction | A read that returns `:wait_writable` makes the watcher wait for writability; driven through the helper with a stub socket, plus a bounded real TLS case. |
| Pipelined byte after watch starts (absence) | First handler held until the watcher state is `waiting`; the client then sends the second request; the state becomes `stopped_pipelined`; release; the first call finishes `OK` with Context never cancelled and the second is parsed and answered on the same connection. |
| Parser-buffered pipelined request | Two requests in one write: the first unary, which gives a persistent first response; the second a client stream with a nonempty framed body that stays unread at dispatch, so its own watcher cannot start and only D1 can cancel it; with the first handler held, the spec observes the watcher `waiting` and the second request already in the stream's buffer (a test probe), then the client half-closes and keeps reading; the first call's Context cancels (Go parity); the second request is still parsed and dispatched and, asserted after the first call's cancellation was observed, finishes `canceled` without its handler being entered; the client reads both responses. |
| Pipelined, then half-close | As the byte-after-watch case, then the client half-closes; the first call finishes `OK` with its Context never cancelled; the second call's Context cancels once its watcher starts; the client reads both responses. |
| Write failure | Watcher in `stopped_pipelined`; the client resets; a server-stream handler sends until a send fails, under a bounded deadline; the listener event precedes the response body's close and the exchange's delivery observation, which retirement alone would not order. |
| Head write failure | A server-stream or Web route; the handler is held before it publishes and the watcher is driven to `stopped_pipelined`; the spec lowers the stream's `minimum_write_size` so the head write drains and keeps the handler producing after release; the client resets, and the spec waits under a bounded deadline until the server socket's `TCP_INFO` state shows the reset (Linux; skipped elsewhere with a reason); on release the failure surfaces inside `write_response`, and the listener runs in the connection task before `exchange.finish` and the body's close. |
| Connection header write failure | A Connect server-stream request sent with `Connection: close`, so the response is non-persistent; as the head-write row, with the handler producing through the write, held before it publishes, watcher in `stopped_pipelined`, reset observed through `TCP_INFO`; a head sized so io-stream's buffer crosses `minimum_write_size` at the `connection: close` line; the failure surfaces in `write_body` before any body writer runs, and the listener runs in the connection task before `exchange.finish` and the body's close. |
| Producer error is not a disconnect | A test body below `HTTP1ResponseBody` raises `Errno::EPIPE` from `read` while the handler is held on a live connection; when the inner body's close runs, the request's source token is not yet cancelled, and it is still not cancelled at `write_body`'s `exchange.finish` (`http1.rb:165-166`), after the rescue and before the serve loop's abort (retirement may cancel it later, so the assertions are made at those points). |
| Socket timeout | Falcon `timeout` set short; with the handler held, the spec waits under a bounded deadline until the watcher's count of expired waits reaches at least 2, asserts the state is still `waiting`, then the client closes and the call cancels (a watcher that lets `IO::TimeoutError` through ends `stopped_local` and fails this). |
| Body read failure | Client sends a partial body and resets, and separately sends a FIN inside a chunk-size line and inside trailers; each call finishes `canceled` and `on_error` does not run. Malformed chunked framing on an open connection keeps its current outcome. A focused spec of the D7 decision with `raw_failed?` true asserts no signal for each transport error and for EOF, so the exclusion has coverage outside the perturbation run. |
| Hard stop | `close(grace: 0)`, grace expiry and worker shutdown, with the handler parked on a test queue outside socket I/O and no watcher running (a client stream whose body is still open, or after `stopped_pipelined`); Context cancels before the handler resumes, siblings and retirement complete when a listener raises. A live-watcher variant asserts the watcher ends `stopped_local`. A blocked-read variant mutes the retirement signal (`cancel_processing` stubbed in that spec), observes the read blocked, holds `retire` after `fail_raw` until the read has failed (so the handler task's cancel cannot reach the read first), then a test hook reports the failed read reaching D7's classification, whatever its outcome, and the token is still unsignalled after it; bypassing D7's `raw_failed?` gate fails that assertion. |
| Graceful drain (absence) | Drain started and observed (the resource reports draining) with a held handler; then release; the handler finishes within grace with Context never cancelled. |
| Normal completion (absence) | The first call completes while its watcher is `waiting`; with the connection still open, its state becomes `stopped_complete`; a second request on the same keep-alive connection is parsed whole and answered; then the client closes; after retirement the first watcher is still `stopped_complete` and its source token is not cancelled. |
| No watch before body EOF | Client-stream handler reading slowly; client stays connected; no watcher exists while input is open, and it reaches `waiting` only after EOF. |
| Non-RPC traffic | Phase 1: a Rack fallback request starts no watcher. Phase 2: one starts only after a listener registers and the body reached EOF. |
| Rack and Rails on Falcon (Phase 2) | End-to-end through `ConnectRPC::Rack` and a Rails action on Falcon fallback over HTTP/1.1 and HTTP/2: the client closes mid-call and the call finishes `canceled`; a POST whose listener registers before its body is read still cancels after EOF; `ConnectRPC::Rack` honours an injected token; a host without a hook gets no signal; a Rack app whose 103 interim write fails after the client reset (watcher in `stopped_pipelined`, reset observed through `TCP_INFO` as in the head-write rows) finds the injected `env["connectrpc.cancellation"]` token cancelled in its own rescue of the write error, so the signal came before the error reached the app. On the HTTP/2 fallback, with `rack.input` observed blocked on an incomplete body, the client sends `RST_STREAM` and the call's processing outcome is `canceled`. |
| Perturbation | Disable the signal in `cancel_processing`, in the watcher and in the write hook, once each; the watcher-free hard-stop, close, head-write, connection-header and write-failure specs fail at their cancellation or order assertion. Restore and rerun. Bypassing D7's `raw_failed?` gate fails the blocked-read hard-stop variant. |
| Puma (Phase 3) | Real Puma server in-process on Linux with an injectable poll tick: close, reset and a TLS FIN cancel; a UNIX socket and a `close_notify` without FIN get no signal; for the UNIX socket and `close_notify` cases, a poll tick that follows the UNIX peer close or the TLS alert is observed while the request is still enrolled and leaves it uncancelled; unenrolment happens before the response (absence asserted after a tick that follows completion, with Puma's checks still on); non-Linux runs skip with a reason. |
| Packages and API | `falcon:verify` and `async:verify` (with the pin's package and upstream contract checks) and `rbs:check`, whose inventory covers the new private methods; Phase 2 and 3 add `rack:verify`, `verify:rails` and `rbs:package`. |
| Interop | `falcon:verify` already runs `falcon:interop` and `falcon:conformance:http1`; `falcon:conformance:web`, outside it, stays green too. No official case relies on disconnect. |

## Settled questions

Jim settled these on 2026-12-09, each as recommended:

1. D4: EOF alone cancels, as in Go, with no option.
2. D8: Phase 1 ships in 0.5.0, not a 0.4.x patch.
3. D7: a body read that fails on a reset or early EOF finishes `canceled`.
4. D5: Puma support is an opt-in middleware polling `puma.connection_closed?`
   every 0.1 s by default. Rails on Puma uses the same middleware.
5. D2: the watcher uses the private read-ahead helper with io-stream pinned to
   `~> 0.14.0` in `connectrpc-async`, lifted by the canary. Nothing is filed
   upstream for now.

No questions remain open.
