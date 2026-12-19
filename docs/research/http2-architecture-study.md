# HTTP/2 architecture study

Status: decided on 2026-12-17 and revisited on 2026-12-19, when Jim chose to
build (d1); see [the revisit](#revisit-on-2026-12-19) and
[the engine plan](../plans/http2-engine.md). This study was
written against `main` at b6e9e55 (after #339) and corrected after an
independent [second opinion](#second-opinion). It records the evidence behind
both decisions. Nothing here changes code or the
[supported 0.x contract](../support.md).

## The question

Most recent bugs sit in `connectrpc-async`'s HTTP/2 layer, which builds on
async-http and protocol-http2 internals. Should the project step back and
rethink how it provides native HTTP/2 for Connect in Ruby before it invests
in a consolidation refactor of `connectrpc-async`? Four options are compared:

- **(a) Consolidate in place** on async-http and protocol-http2, with explicit
  stream ownership and transition rules, deleting workarounds as upstream
  fixes land.
- **(b) Narrow the Async package**: freeze or retire the Async HTTP/2 client
  in favour of `connectrpc-hyper`, keeping the Async `Host` and Falcon.
- **(c) A Rust-hosted server** on hyper/h2, calling Ruby handlers, either with
  the Ruby core doing the protocol (c1) or on the `connectrpc` crate (c2).
- **(d) Own the HTTP/2 connection and stream layer in Ruby on async**, reusing
  a mechanical layer: protocol-http2's `Framer` and frames plus protocol-hpack
  (d1), or the `http-2` gem (d2).

## Decision

Decided by Jim on 2026-12-17, after this study and the second opinion:

- **Consolidate first, option (a).** Make client stream outcome ownership
  explicit and apply HTTP/2 state transitions before writes through a narrow
  write-transition adapter. Tracked in #343.
- **Add a pinned, non-gating h2spec baseline** for the Async `Host` and
  Falcon. Tracked in #344.
- **Hold (d1) in reserve.** Revisit it only if the adapter fails to contain
  recurring state defects, a prototype establishes parity, and the project
  accepts ongoing HTTP/2 hardening ownership.
- **Defer (c) for 0.x.**
- **Limit (b)** to steering ordinary-thread callers to `connectrpc-hyper`.
  The fiber-native Async client stays, including on Ruby 3.4.
- **Continue the upstream fix** for socketry/protocol-http2#43 and #38.

The study itself had recommended (d1); [its recommendation](#study-recommendation)
is kept below for the record, with the reasons the decision went the other
way.

### Revisit on 2026-12-19

The decision above is kept as it was made. On 2026-12-19 Jim revisited it and
chose to build (d1), server role first. The reserve conditions had changed:

- **Hardening ownership became a requirement.** The Async `Host` and Falcon
  must be safe to expose directly, with TLS or mTLS terminating in the server
  and any proxy doing TCP passthrough only. A local hardening investigation
  found the stack unsafe for that. Its fixes (#353 to #360) are connection and
  stream policy the project builds itself, today by hooking async-http and
  protocol-http2 internals, so the cost the third reserve condition guarded
  against is paid either way.
- **Upstream stayed silent on HTTP/2.** protocol-http2 had no commit after
  2026-10-23; socketry/protocol-http2#38 and #43 had no maintainer response,
  and other contributors' HTTP/2 PRs (protocol-http2#42, async-http#257 and
  #258) had no review. async-http kept merging HTTP/1 and maintenance changes.
- **h2spec located the remaining failures.** The #349 baseline has 25 failures
  common to every target (#351). 14 are header validation, which #356 fixes
  on the current stack, and 2 are `content-length` checks it leaves out. The
  other 9 are stream state (`5.1`, `5.1.1`, `5.3.1`, `6.3`) and live in
  protocol-http2's state machine or our overrides of it.
- **The consolidation kept finding defects.** Reviews of #352, the (a) work
  for #343, found a lost gRPC CANCEL on a crossed final DATA, an output-task
  `ProtocolError` during a local reset flush, and an invalid gRPC response
  masked during a head write.

Jim's decisions:

1. **Server first.** Build the server role first, behind an internal engine
   selector in `ServerSession`; Falcon follows because it composes
   `ServerSession`. The client role must follow before the work counts as
   done. This reverses this study's later advice to prototype client first:
   direct exposure is a server requirement, and h2spec and the hardening
   probes exercise the server.
2. **Hardening split.** #354 (header list size) and #356 (header validation)
   ship now on the current stack, in units an owned engine can reuse. #359
   (reset budget) and #357 (body deadline) wait for the owned engine. #353
   (reader fairness) and #352 (client consolidation) finish on the current
   stack.
3. **Keep the way back open.** A narrow engine seam that today's async-http
   path also implements; protocol-http2's frames and `Framer` and
   protocol-hpack used only through their public API; written criteria for
   returning to upstream. After the default flips, delete the old engine
   rather than keep two long-term.

The same day Jim added that the engine should be generic and compliant with
the HTTP/2 specification, not hard-coupled to Connect RPC or gRPC, and should
ship as its own gem, `connectrpc-http2`.

[The engine plan](../plans/http2-engine.md) carries these out: the seam, the
state model, the hardening policy set, the phases and the return criteria.

## Summary of the findings

- Two of the 14 `fix(async)` commits since 2026-11-19 are direct consequences
  of protocol-http2 deciding a stream's state after a frame write that can
  yield. Three more involve that window or async-http's write ordering, but
  each fix corrected a defect of ours: retirement, error propagation or
  delivery reporting. Seven are our own close, retirement and interrupt
  design. The upstream window is real, but it is not the majority cause.
- The upstream fixes have no maintainer response yet: socketry/protocol-http2#38
  has been open since 2026-10-07 without a reply, and the last protocol-http2
  commit is from 2026-10-23. #43 was filed on 2026-12-16.
- `connectrpc-hyper` is not a lower-bug path by commit count: 11 `fix(hyper)`
  commits against 14 `fix(async)` since it landed, for a client-only package
  with a different scope. It also reaches below hyper's API (`wire.rs`).
  Retiring the in-reactor Async client would leave Falcon and Async handlers
  without a fiber-native outbound client on Ruby 3.4.
- The spike shows a Rust-hosted server can call Ruby handlers through a
  handoff queue to Ruby threads, but handler concurrency becomes a Ruby thread
  pool. More streams than threads hung the client, and small DATA frames
  lost the connection to h2's GOAWAY whatever the pool size.
- Owning the layer (d1) would delete 49 of the 64 upstream contract rows and
  end the write-ordering class by construction. Its cost is ownership of
  HTTP/2 connection and stream state, including the hardening obligations of
  RFC 9113 section 10.5, and its size estimate is optimistic for parity.

## Current state

### Where the HTTP/2 code lives

Observed line counts on b6e9e55 (`wc -l`, comments included):

| Area | Library | Specs |
| --- | --- | --- |
| Core (`lib/`) | 8,428 Ruby | n/a |
| `connectrpc-async` | 10,737 Ruby, of which `connection.rb` is 2,312 | 40,572 |
| `connectrpc-falcon` | 2,321 Ruby | 10,143 |
| `connectrpc-hyper` | 949 Ruby, 11,465 Rust (3,881 of them fuzz modules) | 8,227 Ruby |

Under `connection.rb` sit two upstream layers that it subclasses:
protocol-http2 0.29.2's state machine (`connection.rb`, `stream.rb`,
`flow_controlled.rb`, `window.rb`, `client.rb`, `server.rb`: 1,552 lines) and
async-http 0.105.0's HTTP/2 layer (1,301 lines). protocol-http2's mechanical
layer (frames, `Framer`, errors) is another 1,580 lines and protocol-hpack
1.5.1's `lib/` is 1,587 (1,118 without its Huffman state machine and
generator).

`connection.rb` holds both roles. Shared modules (`Liveness`,
`ReceiveWindows`, `Connection`, `Stream`) are mixed into the server's
`RequestStream` and `ServerConnection` and the client's `ResponseStream` and
`ClientConnection`, and `Resource` (line 1811, about 500 lines) owns
retirement for both. The file uses 105 distinct instance variables.
`ConnectRPC::Falcon::Server` hands each accepted connection to
`ConnectRPC::Async::ServerSession`
([`server.rb`](../../gems/connectrpc-falcon/lib/connectrpc/falcon/server.rb)),
which builds `Internal::ServerConnection` for HTTP/2 and Falcon's own HTTP/1
resource otherwise, so every HTTP/2 connection either package serves runs
through `connection.rb`.

### Bug history

Fix commits on `main` since `connectrpc-hyper` landed (2026-11-19, #173), by
conventional-commit scope (`git log --since=2026-11-19`):

| Scope | Fix commits |
| --- | --- |
| `fix(async)` | 14 |
| `fix(hyper)` | 11, plus #182 (GOAWAY retry) and #179 (spec synchronization) without a scope |
| `fix(falcon)` | 3 |
| Core, streaming, gRPC, Sentry and unscoped | 10 |

Commit counts do not measure defect rates: the packages differ in scope and
age, and a hyper fix may be a yanked crate or a Windows linker problem.

Reading each `fix(async)` PR, the 14 commits have these mechanisms:

- **Direct consequences of protocol-http2's write-then-transition ordering
  (2):** #327 (#317) and #331 (#329). protocol-http2 leaves a client stream
  `idle` until its request-head write returns, so a reset, response HEADERS or
  GOAWAY the reader handles during the flush fails the call or the connection.
- **An upstream ordering as the setting, a defect of ours as the fix (3):**
  - #335 (#334): a GOAWAY refusing a lone stream during its head (the write
    window) drains the connection, and our retirement then cancelled the
    head's writer before the refusal reached the retry logic.
  - #339 (#337): a refused streaming call surfaced `IOError` instead of
    `RefusedError`, because of how the producer's `OutputBody` was closed.
    Only one of the four refusal paths the PR measured arrives during the
    head; the others arrive after it.
  - #336 (#282): async-http's `Output#passthrough` closed the response body
    before writing END_STREAM, so a Rack fallback's `rack.response_finished`
    callbacks ran with no error, and `ConnectRPC::Rack` recorded delivery
    `response_finished` for a response the peer could still reset. A reset
    during the END_STREAM flush also let protocol-http2 move a closed stream
    back to `half_closed_local` (socketry/protocol-http2#38's pattern). #336
    replaced the output for non-streaming server responses with our own
    `ResponseOutput`.
- **Related delivery reporting, own mechanism (1):** #281 (#278), an unsent
  fallback response closed without the stream's error.
- **Our own close, retirement and interrupt design (7):** #197, #202, #204,
  #205, #209, #212, #215.
- **async task retention (1):** #324 (#322, socketry/async#485).

The open Async bugs, #338 and #341 (retirement does not bound a deferring
fallback body `close`), are retirement bugs. #282 closed with #336 on
2026-12-16: `ResponseOutput#finish_body` (`connection.rb:612`) writes
END_STREAM before it closes the body.

The `fix(hyper)` commits have other causes: Windows linking (#323), a yanked
crate (#238), runtime start and teardown (#214, #223, #178), calls stranded in
hyper's queue (#210, #211), response-body polling and stream-end semantics
(#216, #266), error mapping (#207, #303), and the GOAWAY retry that needed
`wire.rs` (#182). Rack and Rails have no HTTP/2 of their own.

### The write-ordering windows

Observed in protocol-http2 0.29.2:

- `Connection#write_frame` (`connection.rb:301`) writes inside `synchronize`
  and flushes outside it. Under Async the flush can wait on a full socket,
  and the reader task keeps processing frames meanwhile.
- `Stream#send_headers` (`stream.rb:159`) and `Stream#send_data`
  (`stream.rb:211`) assign the next state after `write_headers` or
  `write_data` returns. A frame the reader handled during the write finds
  the stream still `idle`, or the writer overwrites a state the reader set.
- `Stream#receive_reset_stream` (`stream.rb:368`) treats a reset of an `idle`
  stream as a connection error, so a peer reset during the head's write fails
  every stream on the connection (#317).

The write itself can yield, not only the flush. io-stream 0.14.0's
`Writable#write` (`writable.rb:55`) takes the stream's `@writing` mutex and
drains inline once the buffer reaches `minimum_write_size`. A design that moves
each transition to just before an explicit `flush` can still yield inside the
frame write, so a transition must be decided before the frame is handed to
the stream at all, and the write-ordering adapter (#343) and any owned layer
have to treat the whole write as a possible yield. The same caveat applies to
the approach proposed on socketry/protocol-http2#43.

Upstream reports: socketry/protocol-http2#43 (the head-write window, filed
2026-12-16 from this project, with a PR approach proposed in a comment) and
#38 (state overwritten after a yielding write, filed 2026-10-07 by another
user, no comments). PR #42 (EOFError while a write waits) has had no submitted
review since 2026-10-31. The last protocol-http2 commit is from 2026-10-23.
That establishes uncertainty about upstream response, not refusal.

async-http 0.105.0 adds a second ordering: `Output#passthrough`
(`output.rb:129`) closes the response body in its `ensure` before
`close_write` writes END_STREAM. #336 replaced it for non-streaming server
responses; streaming bodies and client output still use upstream's.

`connection.rb` compensates in `ResponseStream` (line 1104), which keeps 12
instance variables of its own for the client side (`@response_ended`,
`@response_complete`, `@peer_reset`, `@head_flushing`, `@head_writer`,
`@head_reset`, `@refused_head`, `@closed_run`, `@close_error`, `@grpc_call`,
`@response_headers`, `@output_task`) and overrides `send_headers`, `open!`,
`closed`, `receive_reset_stream`, `receive_headers` and `receive_data`. A
GOAWAY that refuses a lone stream mid-head needs a cross-object handshake:
`refused_during_head` (line 1398), `ClientConnection#refused_head` and
`await_refused_head` (line 1475), and a promise wait bounded by the cleanup
allowance.

### Upstream coupling today

[`upstream_contract.rb`](../../gems/connectrpc-async/lib/connectrpc/async/upstream_contract.rb)
checks 64 hook rows at require: 29 on async-http, 20 on protocol-http2, 14 on
async's `List`/`Node` for the task-retention fix, and 1 on io-stream
(`IO::Stream::Buffered#io`, with a separate probe of the read buffer). Rows are
receiver-specific: a method checked on both `Client` and `Server`, or on both
`Request::Stream` and `Response::Stream`, counts twice, so the rows cover 44
distinct owner and method pairs. async-http, protocol-http2 and io-stream are
patch-pinned in the gemspec; protocol-hpack is a transitive dependency of
protocol-http2 (`~> 1.4`), not patch-pinned.

`spec/upstream_contract_spec.rb` (767 lines) has 17 "worked around" examples
(14 `it` blocks, two of which generate one example per case) that fail when
upstream fixes a behaviour, each naming the workaround to delete: 13 on
protocol-http2, 2 on async-http, 1 on async's `List#remove!` and 1 on
protocol-http1's `write_body(nil)`. Besides the checked hooks, `connection.rb`
overrides other upstream methods (`receive_goaway`, `closed`,
`receive_headers`, `receive_data`, `check_complete!`) whose behaviour only
specs pin.

`connectrpc-hyper` has the same kind of coupling at a smaller scale. hyper and
h2 expose neither stream ids, a GOAWAY's last stream id nor the server's
preface, so `wire.rs` reads frame headers between hyper and the socket and
relies on internals of hyper 1.13.1 and h2 0.4.21 that its README lists
([hyper and h2 internals](../../gems/connectrpc-hyper/README.md#hyper-and-h2-internals)).

## Option (a): consolidate in place

**Shape.** Keep async-http and protocol-http2. On the client side, introduce
one owner per stream for its outcome (response delivered, refused, reset,
failed by retirement), with written transition rules. Gather the
protocol-http2 #43/#38 compensation in one narrow adapter that decides each
transition under the write lock, before the frame is handed to the framer,
and record it in the upstream contract. Delete workarounds as upstream
releases fixes. Retirement and delivery stay separate concerns. This is the
shape the decision adopted for the client (#343).

**What it fixes.** Scattered flags become one state record, which makes the
next fix in this class cheaper to reason about and review. An adapter that
replaces `send_headers` and `send_data` with versions that transition first
closes the write-ordering window for the methods it covers. The adapter
replaces the held-reset, `open!`, refused-head and closed-run compensations,
so the contract rows they need can go down.

**What it does not fix.** The adapter is our own copy of patch-pinned
upstream methods, so every async-http or protocol-http2 update still needs a
re-read, and most of the 64 rows stay. Upstream code paths the adapter does
not cover keep their ordering. The server side, including the open
retirement bugs #338 and #341, is outside the client work; inference: the
same ownership rules could be applied there in a later phase.

**Costs.** A refactor of the client half of `connection.rb` and `Resource`
with no change in external behaviour, verified by the existing 40,572 lines of
specs plus deterministic blocked-write specs. Inference: the design work
(state model and ownership) is most of the effort, and (d) would need the same
design.

**Users lose.** Nothing.

**Migration.** In place; no option or compatibility work.

**Risks.** Compensations may keep growing if upstream does not fix #43/#38.
That growth is the signal the decision uses to revisit (d1).

## Option (b): narrow the Async package

**Shape.** Freeze or retire the Async HTTP/2 client (`Transport`,
`ThreadedTransport`, `PerCallTransport`, the client half of `connection.rb`,
`ConnectionManager`) and point callers at `connectrpc-hyper`. Keep the Async
`Host`, `ServerSession` and Falcon.

**What it fixes.** The client-side fixes listed above (#327, #331, #335, #339)
all sit in the shared client stream. Retiring the HTTP/2 client removes
about 3,100 lines (`transport.rb` 658, `connection_manager.rb` 483,
`threaded_transport.rb` 654, `threaded_stream.rb` 509, `per_call_transport.rb`
282, and about 500 client lines in `connection.rb`) and their specs. Retiring
the whole Async client would also remove the Connect HTTP/1.1 transport
(`http1_transport.rb`, 913 lines).

**What it does not fix.** The server half: `RequestStream`,
`ServerConnection`, `ResponseOutput`, `Resource` and the shared modules stay
on the same upstream internals, and #338 and #341 are server-side. The
upstream contract shrinks only by the client-specific rows.

**What users lose,** compared with what hyper covers today (from the
[hyper README](../../gems/connectrpc-hyper/README.md) and
[plan non-goals](../plans/hyper.md#non-goals)):

| Capability | Async client | hyper |
| --- | --- | --- |
| Calls from any thread | `ThreadedTransport` (Connect U/SS, gRPC U/SS) and `PerCallTransport` | All four shapes, pooled |
| Calls inside an Async reactor without blocking it | Yes (`Transport`, and `PerCallTransport` inline) | Only on Ruby 4.0 with async's opt-in worker pool, which has one worker by default, so parked waits run one at a time; on Ruby 3.4 a call blocks the reactor and every sibling task |
| Client and bidi streaming | In a reactor only | Any thread (HTTP/2) |
| `wait_for_ready`, capped jittered backoff, count and byte admission, `max_draining`, drain timeout | Yes | Non-goals |
| TLS | OpenSSL | rustls: stricter verification, no encrypted keys, `SSL_CERT_*` replaces roots ([support](../support.md#connectrpc-hyper-platforms)) |
| Install | Pure Ruby | 8 platform gems (2 Windows ones provisional), about 6 MB per Ruby minor; elsewhere the source gem needs Rust 1.85+, libclang and a C compiler |

Inference: the in-reactor case matters most. A handler on a Falcon or Async
host that calls another service needs a client that yields to the reactor;
with hyper on Ruby 3.4 it stalls every connection on that worker for the
call's duration.

**Narrower variant.** Steer ordinary-thread callers to hyper, which serves
them with more call shapes, without retiring anything yet. Deprecating
`ThreadedTransport` or `PerCallTransport` needs usage evidence first;
`PerCallTransport` also runs inline for reactor callers. This variant removes
none of the request-head bugs, which live in the shared client stream.

**Migration.** Any deprecation goes in a minor release with migration notes,
per the [compatibility policy](../support.md#compatibility-and-package-versions).
Generated clients take any transport, so callers change one constructor.

**Risks.** hyper's own fix rate and its h2 internals coupling come with every
caller moved to it.

## Option (c): a Rust-hosted server

**Shape (c1).** A Rust extension owns the listener and HTTP/2 (hyper or h2
directly) and hands each request's head and body bytes to Ruby, where the core
`Server` does negotiation, decoding, invocation and errors through the same
host SPI the Async `Application` uses (`Server#start_call`, the native output
interfaces). **Shape (c2).** The `connectrpc` crate
([connectrpc/connect-rust](https://github.com/connectrpc/connect-rust), formerly
anthropics/connect-rust) owns the protocol; a custom
[`Dispatcher`](https://docs.rs/connectrpc/latest/connectrpc/dispatcher/trait.Dispatcher.html)
passes decoded, decompressed message bytes and the codec format to Ruby
handlers.

**What it fixes.** It replaces protocol-http2 and async-http with h2, which is
far more widely deployed, and moves HTTP/2 I/O off the GVL. The current
upstream contract would no longer apply to the server.

**What it costs.**

- Handler scheduling. Tokio threads cannot call Ruby (the spike's naive
  variant aborts the process), so requests must cross a handoff queue to Ruby
  threads. With one Ruby thread per active stream, concurrency becomes a
  thread pool, and in the spike more streams than threads hung the client
  (see [spike](#spike-ruby-handlers-behind-hyper)). Separately, small DATA
  frames lost the connection to h2's GOAWAY even with spare threads. Long-lived
  server streams and health `Watch` would each hold a thread, where today each
  holds a fiber. A fiber-aware handoff (a descriptor an Async reactor can wait
  on) is conceivable but was not spiked, and it would keep Async as the
  Ruby-side scheduler.
- Flow control. hyper's server releases receive credit when data is polled
  and exposes no knob for h2's small-frame budget. Using h2 directly does not
  fully help: h2 0.4.21's `FlowControl::release_capacity` (`share.rs`)
  returns credit to the stream and connection windows together, while the
  Async hosts return connection credit as DATA arrives and stream credit as
  the application consumes it
  ([flow-control windows](../../gems/connectrpc-async/README.md#flow-control-windows)).
  Reproducing that policy would mean depending on h2 below its documented
  API, as `wire.rs` already does for the client.
- Host policy. Everything `ServerSession`, `ServerUpkeep`, `Resource` and the
  keepalive code do (admission at HEADERS, `max_requests`, GOAWAY-first
  drains, write watchdogs, PING enforcement with `too_many_pings`, TLS
  generations with reload and drain, per-request client identity, retirement
  joins) would be rewritten in Rust, or would not exist.
- Falcon and the Rack fallback. Falcon's value here is its process model plus
  an ordinary Rack or Rails app on the same listener. A Rust listener would
  need its own Rack fallback path (building Rack envs in Ruby from Rust
  requests) or give that up.
- (c2) additionally bypasses the Ruby core's protocol: limits, error mapping,
  GET, gRPC-Web text, CORS, compression negotiation and the lifecycle
  observation callbacks that OTel, Sentry and the metrics gems consume would
  have to be reconciled with connect-rust's behaviour and kept in step. Its
  README says it is pre-1.0 and that "the API surface is settling but may shift
  in 0.x". It shipped 12 releases between 2026-05-07 (v0.4.1) and 2026-12-10
  (v0.10.0), its MSRV is 1.88 against the hyper gem's 1.85, and it uses the
  buffa protobuf runtime. Its README claims the full ConnectRPC conformance
  suite passes (3,600 server and 6,872 client tests); this study did not
  verify that.
- Platforms. The hyper gem's rb-sys cross pipeline (8 platform gems and the
  source gem, digest-pinned images, each built twice) would carry over, along
  with its install cost.

**What users lose.** The Falcon composition, fiber-per-stream concurrency,
OpenSSL TLS behaviour on the server, and (c2) the Ruby core's exact protocol
behaviour. The 40,572 lines of Async specs and 10,143 of Falcon specs would
mostly not carry over.

**Migration.** A new optional package alongside `connectrpc-async`, never a
replacement of `Host` within 0.x.

**Risks.** Two large native codebases to maintain, server bugs moved into
Rust under the same pace of discovery, and (c2) a pre-1.0 dependency whose
behaviour defines the server's wire contract.

## Option (d): own the HTTP/2 connection and stream layer

**Shape.** Keep async as the runtime. Replace async-http's HTTP/2 classes and
protocol-http2's `Connection` and `Stream` with our own connection and stream
state, flow control, SETTINGS, PING and GOAWAY handling and write scheduling.
Rules the layer is built around:

- A state transition is decided while holding the write lock, before the
  frame is handed to the stream; neither the write nor the flush decides
  state.
- Each stream has one outcome owner; the reader, writers and retirement
  report facts to it rather than closing the stream themselves.
- No subclassing of upstream private methods; upstream is used only through
  frame encode and decode.

### (d1) protocol-http2 frames and `Framer`, plus protocol-hpack

`Framer` (134 lines) reads and writes whole frames on an io-stream, and each
frame class validates its own payload. CONTINUATION assembly and its frame
count limit live in the frame code (`continuation_frame.rb`), not in
`Connection`. These are the parsers the project already runs in production.

### (d2) the `http-2` gem

Observed in http-2 1.3.2 (maintained by Tiago Cardoso, HoneyryderChuck, the
httpx author; release 2026-12-11):

- **The yield question.** `Stream#send` calls `manage_state`, which runs
  `transition(frame, true)` before it yields to emit the frame, and
  `complete_transition` afterwards
  ([`stream.rb`](https://github.com/igrigorik/http-2/blob/v1.3.2/lib/http/2/stream.rb#L685-L690)).
  The gem does no I/O: frames leave through an `on(:frame)` callback. If that
  callback only appends bytes to an output buffer, nothing yields between a
  transition and the next frame, which avoids our bug class. If it writes to
  an Async socket and yields, the reader can re-enter the connection while a
  stream sits in the intermediate `:closing` or `:half_closing` state; the
  [emitter](https://github.com/igrigorik/http-2/blob/v1.3.2/lib/http/2/emitter.rb#L34-L38)
  invokes callbacks directly, with no lock or reentrancy guard. So the
  embedder must serialize all calls and keep writes out of the callback, which
  is the same discipline (d1) would build in.
- **Flow control.** On every received DATA frame the stream emits the data
  and then calls `calculate_window_update`, which sends WINDOW_UPDATE once
  half the window is used
  ([`stream.rb`](https://github.com/igrigorik/http-2/blob/v1.3.2/lib/http/2/stream.rb#L126-L129)).
  Credit returns when the data callback returns, not when the application
  consumes the bytes, which conflicts with the consumption-bounded ingress the
  hosts promise (#19) whenever consumption is queued. It would need an
  override of that behaviour, the pattern (d) is meant to end.
- **Maturity of the server side.** RubyGems lists 17 reverse dependencies,
  mostly clients (httpx, net-http2, APNs gems); the server users listed
  (tipi, h2) appear dormant. Inference: the server role is lightly exercised.
  The repository has an h2spec task in its Rakefile.
- **Using only its framer and HPACK.** Possible (`HTTP2::Framer` works on
  hashes and the compressor is separate), but it would swap one mechanical
  layer for another and add a dependency, with no gain over (d1).

Inference: (d2)'s state machine is a good reference for transition ordering,
and (d1) is the better base.

### What (d) replaces

| Today | Under (d1) |
| --- | --- |
| 29 async-http contract rows | Gone: no async-http HTTP/2 classes |
| 20 protocol-http2 contract rows (stream and connection hooks, `PendingSettings`, `Window`) | Gone: frames and `Framer` used through their public API; protocol-http2 stays patch-pinned for frame behaviour, and protocol-hpack would deserve a pin of its own |
| 14 async `List`/`Node` rows (#485 fix) | Remain: task retention is an async issue |
| io-stream `Buffered#io` row and read-buffer probe (HTTP/1 read-ahead) | Remain: HTTP/1 paths are unchanged |
| Falcon endpoint hooks | Remain |
| protocol-http types for the Rack fallback | Remain: requests, responses and bodies are still `Protocol::HTTP` objects for protocol-rack and Falcon's middleware |
| 17 "worked around" examples | 15 retire with their workarounds; the async `List#remove!` and protocol-http1 `write_body(nil)` examples remain |

Recent bugs mapped onto (d1):

- **Gone by construction:** the head-write window behind #317 and #329, the
  window that triggered #334 and part of #337, and the END_STREAM ordering
  #336 replaced, because state is decided under the write lock and our own
  output writes END_STREAM before it closes the body.
- **Remain, but in code we own end to end:** #156 (concurrent streams reset
  when connection credit ran out), which becomes our flow-control code to get
  right rather than upstream's to work around; the retirement and interrupt
  bugs (#197 to #215), the retirement half of #335, the error propagation in
  #339, #281's cleanup, #338 and #341. An output task we own makes #338's
  forced cancellation of a fallback body's `close` a local decision instead of
  a fight with Falcon's single relay.
- **Unaffected:** #324 (async), HTTP/1 bugs, core protocol bugs.

### Size

Estimate, not measured: 2,000 to 3,500 lines for a first implementation of the
shared connection and stream core, flow control and write scheduling, the
client and server roles, and adapters to `Protocol::HTTP` request, response
and body objects. That range is optimistic for parity with today's behaviour.
Reference points: protocol-http2's state machine is 1,552 lines, async-http's
HTTP/2 layer 1,301 (2,853 together), http-2's connection, stream and flow
buffer 1,781, and our `connection.rb` 2,312, of which about 500 lines are
`Resource`'s retirement, which the new layer would keep or rebuild.
`ServerSession`, `ServerUpkeep`, `ConnectionManager`, `Application` and the
stream exchanges would keep their roles, rebased on the new layer.

### Falcon, fallback and protocols

- **Falcon** already reaches HTTP/2 only through `ServerSession`, so it
  follows `ServerSession` onto the new layer. Its HTTP/1 resource is unchanged.
- **Rack fallback** keeps receiving `Protocol::HTTP::Request` objects whose
  bodies are our own readable body class; protocol-rack and Falcon's
  middleware see no difference.
- **Connect, native gRPC and gRPC-Web** sit above the stream API, in
  `Application`, `StreamExchange` and the core. gRPC needs real trailing
  HEADERS, which the stream API must expose as it does today.

### Conformance and tests

- **h2spec** ([summerwind/h2spec](https://github.com/summerwind/h2spec))
  against the Async `Host` and a Falcon worker, h2c and TLS: an independent
  oracle for the server role that nothing runs today. It targets RFC 7540 and
  RFC 7541, so it needs supplementing with RFC 9113 differences, client-role
  tests and bounded-resource checks. A baseline on the current stack comes
  first (#344).
- **Connect conformance** (the existing native, gRPC, Web and HTTP/1 profiles),
  the connect-go and grpc-go interop peers, the browser fixture and the health
  `grpc-go` checks: unchanged commands, run against both engines.
- **The Async and Falcon specs.** 59 of 128 Async spec files name protocol-http2
  or async-http classes, mostly to drive raw-frame peers, which (d1) keeps.
  Specs that reach into `connection.rb`'s internals would be rewritten against
  the new layer's seams. The request-head, GOAWAY and reset specs from #327 to
  #339 become regression gates.
- **Lifecycle campaign** (`async:soak`, `falcon:soak`) for retirement and
  retention, plus the property tests (`async:fuzz`).

### Migration

Build the new layer beside the current one behind an internal, unsupported
engine selector in `ServerSession` and the client `Transport`, so both run the
same specs and conformance in CI. Flip the default in a minor release once the
new engine passes everything the old one does, then delete the old engine and
its contract rows. No public API changes are needed.

Order: the client role has the strongest direct evidence (#327, #331, #335 and
#339 are all client-side), while h2spec exercises only the server role. With
#282 closed, the open server bugs are retirement bugs, which (d1) does not
remove by itself, so the server-first argument is weaker than the original
draft of this study claimed. A client-first prototype is the better test of
whether (d1) earns its cost.

### Risks

- The project owns every HTTP/2 bug in connection and stream state from then
  on, including the state rules of RFC 9113 sections 5.1 and 5.4 (idle and
  closed streams, error scope). It also owns the denial-of-service limits
  that [RFC 9113 section 10.5](https://www.rfc-editor.org/rfc/rfc9113.html#section-10.5)
  lists (SETTINGS, PING and small-frame floods, tiny WINDOW_UPDATE
  increments, RST_STREAM churn, header compression abuse and field block
  size), and the attacks disclosed since: rapid reset
  ([CVE-2023-44487](https://nvd.nist.gov/vuln/detail/CVE-2023-44487)) and
  CONTINUATION floods
  ([VU#421644](https://kb.cert.org/vuls/id/421644)). The frame-level parsing
  stays in protocol-http2 and protocol-hpack, but these limits are connection
  and stream policy. Upstream protocol-http2 fixes in these
  areas would no longer reach us; we would watch its changelog and
  h2/nghttp2 advisories.
- Two engines in parallel during migration double the CI matrix for the
  Async and Falcon lanes.
- The project already pins exact upstream patch versions and re-reads
  upstream on every update, but reviewing an upstream patch is a much smaller
  commitment than maintaining the state machine and its hardening.

## Spike: Ruby handlers behind hyper

**Location.** `~/.local/state/orchestrate-threads/connectrpc-review-2026-11/spikes/w31-rust-host-gvl/`,
outside the repository and not committed. Its `README.md` has build and run
steps; `results-3.4.12.txt`, `results-4.0.9.txt`, `results-pool.txt` and
`results-pool-small-frames.txt` hold the recorded output.

**Shape.** A magnus/rb-sys cdylib using the hyper gem's crate versions (hyper
1.13.1, h2 0.4.21, tokio 1.54.1), built with Rust 1.98.0, serving h2c on two
tokio workers. Tokio threads never call Ruby: a request becomes a job (bytes
plus channels) on an MPMC queue. Ruby-created threads take jobs with the GVL
released through `rb_nogvl` and an unblocking function, as the hyper gem's
`gvl.rs` does, run the handler, and return bytes through a oneshot (unary) or
bounded channels (bidi). A Go 1.27.3 h2c client drives the scenarios. MRI
3.4.12 and 4.0.9 on Linux x86_64, one machine, loopback; not a benchmark.

**Results.** Identical in substance on both Ruby versions unless noted.

| Scenario | Observed |
| --- | --- |
| `rb_thread_call_with_gvl` on a tokio worker | Prints `[BUG] rb_thread_call_with_gvl() is called by non-ruby thread` and exits the process with status 1 |
| 2,000 sequential unary calls | All correct; p50 175 us (3.4.12) and 175 us (4.0.9) for a Ruby echo against 117 us and 118 us for a route answered in Rust on the same connection |
| 64 concurrent callers, 5,000 unary calls, 4 Ruby threads | All correct |
| Bidi ping-pong, 2,000 messages on one stream | All correct; p50 110 us (3.4.12) and 105 us (4.0.9) per round trip |
| Handler raises | 500 with the exception message |
| 4 handlers burning CPU for 2 s | Rust-only route p50 0.29 ms on both, max 6.2 ms (3.4.12) and 2.5 ms (4.0.9): tokio not starved. A trivial Ruby route waited for the GVL: p50 97 ms (3.4.12) and 41 ms (4.0.9), max about 2 s |
| Main Ruby thread spinning | Ruby routes show MRI's 100 ms GVL timeslice (p90 100 ms) |
| Client resets a bidi stream whose handler waits in `recv` | Once h2 surfaced the reset, `recv` returned and the only worker served the next unary call 0.58 ms (3.4.12) and 0.64 ms (4.0.9) after the cancel |
| Runtime shutdown with one handler in `recv`, one in `sleep(30)` | Shutdown logged `took=0.0s` (under 0.5 ms at its precision); the `recv` handler ended; the sleeping thread ran on until process exit |
| Process exit without shutdown, workers parked | Exit in 3 to 4 ms, no hang; the in-flight unary got 503 when its reply handle was freed |
| 50 pipelined bidi streams (312-byte messages), 4 Ruby threads | Client hung until its 10 s timeout |
| 50 pipelined streams (312-byte messages), 64 Ruby threads | All correct |
| 12-byte messages (one DATA frame each): 8 streams on 4 threads, 50 on 64 | Connection lost in 3 of 4 runs, with the server logging h2's library-generated `GoAway(ENHANCE_YOUR_CALM)`; one Ruby 4.0.9 run of 50 streams on 64 threads passed. The first saved pool runs show only the client's broken pipes, because the server then discarded connection errors |
| `max_concurrent_streams` equal to the pool (4), 50 streams | No hang, but 39 to 40 of 50 streams failed with REFUSED_STREAM, which Go cannot retry for a non-replayable body |

**What it settles.**

- The GVL bridge worked for unary and bidi in the exercised cases, without
  starving tokio and without deadlocking on shutdown or process exit, provided
  tokio threads never touch Ruby. The overhead was tens of microseconds per
  call here. This shows feasibility, not general shutdown safety.
- Handlers cannot run on tokio threads; some handoff to Ruby threads is
  mandatory.
- Ruby handlers keep MRI's scheduling: under CPU contention their latency is
  set by the GVL, as on Puma, regardless of the HTTP/2 engine.

**What it exposes, with what is unmeasured.** The hang with more streams than
threads is observed; its cause is not. Exhaustion of the connection
flow-control window by queued streams' unread DATA is plausible but was not
measured. The small-frame failures match h2 0.4.21's budget, which charges
each buffered, unread DATA frame under 256 bytes against a connection-wide
allowance (`proto/streams/counts.rs`), but the spike did not instrument that
budget. Either way, a production host would need to drain h2 promptly into its
own bounded buffers, or cap streams at the handler pool and accept
REFUSED_STREAM at the boundary, and a thread-per-stream design makes streaming
concurrency per process the Ruby thread count.

**Not covered.** TLS, fork, fiber-scheduler handoff, interceptors and
observation, memory under load, and Windows or macOS.

## Comparison

| | (a) consolidate | (b) narrow client | (c) Rust host | (d1) own the layer |
| --- | --- | --- | --- | --- |
| Write-ordering windows | Closed where the adapter covers them | Client half only | Gone for the server | Gone in both roles |
| Upstream contract rows after | Fewer than 64 (#343 targets a reduction) | 64 minus client rows | Server: none of today's; new h2 internals | 15 (async `List`, io-stream) |
| Lifecycle bug group (#197 to #215, #338, #341) | Unchanged by the client work; a later server phase could apply the same rules | Unchanged | Rewritten in Rust | Helped; outputs become ours |
| Users lose | Nothing | In-reactor client on Ruby 3.4, connection policy, OpenSSL TLS on the client | Falcon composition, fiber-per-stream, OpenSSL TLS on the server; (c2) core protocol behaviour | Nothing, if parity holds |
| Effort (inference) | Medium | Low to medium | Very high | High, more for parity |
| Reuses existing specs | All | Server half | Little | Most, with seam rewrites |
| Main risk | Compensations keep growing | hyper's own fix rate | Two native codebases, thread-pool concurrency | Owning HTTP/2 state and its hardening |

## Study recommendation

Before the second opinion, this study recommended (d1), staged and server role
first: write the stream and connection state model, record an h2spec
baseline, build the new layer behind an internal engine selector, treat (b) as
a scope reduction only, and reject (c) for 0.x. Its reasons were that (a)
could only compensate for the upstream window in one place, not close it,
that upstream had not
responded, and that the project already effectively owned HTTP/2 state
through `connection.rb`.

The corrections above weaken three of those reasons: a narrow adapter can
close the window for the methods it replaces, the share of recent bugs that
come from the window is smaller than first stated, and the server-first
argument relied on #282, which #336 had already closed. The hardening cost of
owning HTTP/2 state was also understated. The decision therefore adopts the
state model and the h2spec baseline, which every option needed, and keeps
(d1) as a contingency.

## Second opinion

An independent reviewer (Codex, gpt-6.3-astra) checked this study against
the repository, the installed upstream source, the GitHub records and the
spike, without running suites or the spike. Its position:

- **Agrees:** the commit counts (14 `fix(async)`, 11 `fix(hyper)`); the
  protocol-http2 and async-http ordering claims; the upstream responsiveness
  facts, read as uncertainty rather than refusal; the `http-2` gem's
  transition ordering, missing reentrancy guard and credit on arrival; the 49
  of 64 contract rows (d1) would remove; the GVL bridge's feasibility; and
  deferring (c) for 0.x.
- **Disagrees or corrects:** six fixes sharing one root cause was overstated
  (#335, #339 and #281 have distinct mechanisms); #282 was already closed by
  #336; not every "worked around" example retires under (d1); protocol-hpack
  is not patch-pinned; io-stream's `write` can itself yield; the spike's
  eight-stream GOAWAY was not in the saved logs (it is now, in
  `results-pool-small-frames.txt`) and window exhaustion is unmeasured; and
  h2's `release_capacity` replenishes both windows, so h2 directly does not
  reproduce the Async credit policies.
- **Challenges the recommendation:** the (d1) size estimate is plausible for a
  first implementation but optimistic for parity, and owning HTTP/2 state
  brings continuing obligations (RFC 9113 section 10.5) that patch review
  does not.
- **Recommends instead:** consolidate in place first with explicit outcome
  ownership and a narrowly owned write-transition adapter, tested with
  deterministic blocked writes including implicit drains; keep retirement and
  delivery separate; if compensations still grow, prototype (d1) client
  first. Keep the fiber-native Ruby 3.4 client, prefer hyper for suitable
  ordinary-thread callers, and require usage evidence before deprecating
  `ThreadedTransport` or `PerCallTransport`. Add a pinned, initially
  non-gating h2spec baseline and supplement it. Continue the #43/#38 upstream
  fix.

This study has adopted every factual correction above. The decision follows
the second opinion's sequencing.

## Questions the decision settled

1. **Own HTTP/2 state outright?** Not now. (d1) is held in reserve under the
   conditions in [the decision](#decision).
2. **Server first or client first?** Moot for now. If (d1) is revisited, the
   evidence favours a client-first prototype.
3. **A Ruby 4.0-only answer for in-reactor calls?** No. The fiber-native Async
   client stays on Ruby 3.4.
4. **h2spec in CI now?** Yes, pinned and non-gating (#344).
5. **Keep pursuing socketry/protocol-http2 #43/#38?** Yes.

## Sources

- Repository at b6e9e55: `gems/connectrpc-async/lib/connectrpc/async/connection.rb`,
  `upstream_contract.rb`, `transport.rb`, `server_session.rb`,
  `gems/connectrpc-async/spec/upstream_contract_spec.rb`,
  `gems/connectrpc-falcon/lib/connectrpc/falcon/server.rb`,
  `gems/connectrpc-hyper/ext/connectrpc_hyper/src/wire.rs` and `gvl.rs`,
  [design](../design.md), [support](../support.md),
  [hyper plan](../plans/hyper.md), the Async, Falcon and hyper READMEs.
- Issues and PRs: #19, #156, #173, #182, #278, #281, #282, #317, #322, #324,
  #327, #329, #331, #334, #335, #336, #337, #338, #339, #341, #343, #344.
- Upstream source as installed in the async bundle: protocol-http2 0.29.2,
  async-http 0.105.0, io-stream 0.14.0, protocol-hpack 1.5.1. h2 0.4.21 and
  hyper 1.13.1 from the cargo registry.
- socketry/protocol-http2 [#38](https://github.com/socketry/protocol-http2/issues/38),
  [#42](https://github.com/socketry/protocol-http2/pull/42),
  [#43](https://github.com/socketry/protocol-http2/issues/43);
  socketry/async [#485](https://github.com/socketry/async/issues/485).
- [connectrpc/connect-rust](https://github.com/connectrpc/connect-rust) at
  v0.10.0 (`connectrpc/src/dispatcher.rs`, `handler.rs`, `Cargo.toml`,
  README) and [docs.rs/connectrpc](https://docs.rs/connectrpc/latest/connectrpc/).
- [igrigorik/http-2](https://github.com/igrigorik/http-2) at v1.3.2
  (`lib/http/2/stream.rb`, `emitter.rb`, `connection.rb`, `flow_buffer.rb`,
  `Rakefile`) and its RubyGems reverse dependencies.
- [RFC 9113](https://www.rfc-editor.org/rfc/rfc9113.html) and
  [summerwind/h2spec](https://github.com/summerwind/h2spec).
