# Plan: an owned HTTP/2 engine for connectrpc-async

Status: plan. Jim decided on 2026-12-19 to build option (d1) of the
[HTTP/2 architecture study](../research/http2-architecture-study.md#revisit-on-2026-12-19):
an HTTP/2 connection and stream layer owned by this project, on protocol-http2's
frames and `Framer` and on protocol-hpack, server role first. Base: `8cc2d3b`.
Branch: `docs/http2-engine-plan`. This PR adds no code; each phase below ships
as its own PR. File and line references are to `8cc2d3b` unless they name
another revision. The plan was checked by an independent reviewer; see
[Second opinion](#second-opinion).

Throughout, **measured** means read from the repository, the installed gems or
a CI run, and **inferred** means an estimate whose basis is stated next to it.

## Why now

The study's 2026-12-17 decision held (d1) in reserve until the in-place
adapter failed to contain recurring state defects, a prototype established
parity, and the project accepted ongoing HTTP/2 hardening ownership. Jim
revisited it on 2026-12-19:

- **Hardening ownership is no longer optional.** The Async `Host` and Falcon
  must be safe to expose directly: mTLS terminates in the connectrpc server,
  and any proxy does TCP passthrough only. A local hardening investigation
  found the stack unsafe for that (one connection's frame flood stops every
  connection in the process, an HPACK bomb stalls the reactor for seconds, a
  few stalled bodies hold every admission slot). The fixes, tracked in #353 to
  #360, are connection and stream policy that the project builds itself, today
  by hooking async-http and protocol-http2 internals.
- **Upstream is silent on HTTP/2.** Checked on 2026-12-19 with `gh`:
  socketry/protocol-http2's last commit is from 2026-10-23 (v0.29.2).
  [protocol-http2#38](https://github.com/socketry/protocol-http2/issues/38)
  (2026-10-07) and [#43](https://github.com/socketry/protocol-http2/issues/43)
  (2026-12-16, from this project) have no maintainer comment, and
  [protocol-http2#42](https://github.com/socketry/protocol-http2/pull/42),
  [async-http#257](https://github.com/socketry/async-http/pull/257) and
  [async-http#258](https://github.com/socketry/async-http/pull/258), all from
  another contributor on 2026-10-31, have no review. async-http itself is
  maintained: it merged HTTP/1, test and dependency changes on 2026-12-19,
  including "Require io-stream v0.15" (#268), so a new async-http release may
  soon move off the io-stream this package pins.
- **h2spec.** The [baseline](../development.md#reading-the-failures) from #349
  lists 25 failures common to every target (tracked in #351). 14 are header
  validation (`8.1.2/1`, `8.1.2.1/1–4`, `8.1.2.2/1–2`, `8.1.2.3/1–7`), which
  #356 fixes on the current stack. Two are `content-length` checks
  (`8.1.2.6/1–2`), which #356 leaves out. The other nine are stream state
  (`5.1/8,11`, `5.1.1/2`, `6.3/1–2`, and the RFC 7540 expectations `5.1/9,12`
  and `5.3.1/1–2`) and live in protocol-http2's `Stream` and `Connection`
  state machine or in our overrides of it.
- **The consolidation keeps finding defects.** PR #352 (tracked in #343)
  applies send transitions under the frame guard on the client. Its reviews
  found a lost gRPC CANCEL on a crossed final DATA, an output-task
  `ProtocolError` during a local reset flush, and an invalid gRPC response
  masked during a head write. Its transition rules (`ClientSend`,
  `ClientOutcome`) are the starting point for the state model below.

## Jim's decisions

These are fixed inputs to this plan.

1. **Server first.** Build the server role first, behind an internal engine
   selector in `ServerSession`. Falcon follows because it composes
   `ServerSession`. The client role must follow before the work counts as
   done.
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
4. **Generic and spec-compliant** (added on 2026-12-19, after the second
   opinion). The engine's scope comes from this project's requirements, but it
   is a general HTTP/2 implementation, not hard-coupled to Connect RPC or
   gRPC. [D9](#d9-a-standalone-engine-gem) turns this into a boundary and
   proposes a separate, independently usable gem; open question 11 asks Jim
   to confirm the packaging.

## Goals

- **One HTTP/2 connection and stream layer the project owns,** in Ruby on
  async, for both roles. Every stream state transition is decided by code in
  this repository, before the frame that causes it is handed to the socket.
- **A general HTTP/2 engine.** RFC 9113 decides its behaviour, and it knows
  nothing about Connect, gRPC, Rack or this project's hosts. Our requirements
  decide which optional features it has and in what order they are built.
- **Direct exposure.** The Async `Host` and Falcon meet the hardening policy
  set below with parity-first defaults and pass the hardening probe matrix.
- **Conformance.** h2spec passes on every server target, or each remaining
  case has a written RFC 9113 justification.
- **No change for applications.** The public API, the extension SPI, the wire
  defaults in the [supported 0.x contract](../support.md) and the
  `Protocol::HTTP` objects the Rack fallback and Falcon middleware receive stay
  as they are, except the hardening defaults that #353 to #360 introduce.
- **Fewer upstream internals.** The 49 async-http and protocol-http2 rows of
  the [upstream contract](../../gems/connectrpc-async/lib/connectrpc/async/upstream_contract.rb)
  go away. What remains is pinned public API: frame classes, `Framer` and
  protocol-hpack's decoder.

## Non-goals

- HTTP/1.1. Falcon's HTTP/1 resource, `HTTP1Transport` and the Connect HTTP/1
  paths keep async-http and protocol-http1.
- Server push, RFC 9218 priorities and extended CONNECT (RFC 8441). All three
  are optional, so leaving them out keeps the engine compliant: push stays
  disabled in both directions, and PRIORITY and PRIORITY_UPDATE are validated
  and ignored. The engine's API must not prevent adding them later.
- A general HTTP server or client. The engine ends at connections and streams;
  routing, pooling, retries, TLS setup and Rack stay with its users.
- A Rust or C engine (option (c) stays deferred for 0.x).
- Per-client admission shares (#358). They need an identity model and belong
  to `ServerSession`, not the engine.
- TLS handshake cost and connection-count limits (hardening report F7 and F8).
  They sit below or above the engine.
- Replacing `Resource`'s retirement design. The engine reports to it; the
  retirement and interrupt rules in the
  [Async README](../../gems/connectrpc-async/README.md#close-and-cleanup) stay.

## Done criteria

The work counts as done when all of these hold:

1. The owned engine is the default for both the server role (`Host`,
   `ServerSession`, Falcon) and the client role (`Transport`,
   `ThreadedTransport`, `PerCallTransport`).
2. The async-http HTTP/2 classes and protocol-http2's `Connection`, `Stream`,
   `FlowControlled` and `Window` are no longer used, and their 49 contract rows
   and the "worked around" examples that pin them are deleted.
3. h2spec meets the [target](#h2spec-target) on all four server targets, and
   the baseline inventory records it.
4. The hardening probe matrix (#360) passes on both Ruby lanes for the Async
   `Host` and a multi-worker Falcon.
5. Every Async and Falcon suite, the Connect conformance profiles, the Go
   interoperability peers, the lifecycle campaign and the property tests pass
   on the owned engine.
6. The [go/no-go gate](#gono-go-gate-for-flipping-the-default) passed for each
   role before its default flipped.
7. `docs/design.md` replaces "No production daemon claim is made" with the
   direct-exposure statement #360 owns, and the Async and Falcon READMEs
   describe the engine, its limits and the recommended settings.
8. The engine loads and passes its own suite, including h2spec and the Go
   `x/net/http2` peers, without any ConnectRPC code
   ([D9](#d9-a-standalone-engine-gem)).

## Verified facts

### Where today's HTTP/2 code lives

Measured at `8cc2d3b` with `wc -l` (comments included).
[`connection.rb`](../../gems/connectrpc-async/lib/connectrpc/async/connection.rb)
has 2,457 lines:

| Part | Lines | Role |
| --- | --- | --- |
| `Internal.settings`, windows, `UnusableConnection` (1–40) | 40 | shared |
| `Liveness` (41–75) | 35 | shared |
| `ReceiveWindows` (76–284) | 209 | shared |
| `Connection` (285–468) | 184 | shared |
| `Output`, `ResponseOutput`, `ClientOutput` (469–750) | 282 | shared |
| `Stream` (751–990) | 240 | shared |
| `HeadBody`, `RequestStream` (991–1182) | 192 | server |
| `ResponseStream` (1183–1494) | 312 | client |
| `ClientConnection` (1495–1636) | 142 | client |
| `ServerConnection` (1637–1955) | 319 | server |
| `Resource` (1956–2457) | 502 | retirement, both roles |

Under it, protocol-http2 0.29.2's state machine (`connection.rb` 673,
`stream.rb` 470, `window.rb` 141, `flow_controlled.rb` 100, `client.rb` 90,
`server.rb` 78) is 1,552 lines, and async-http 0.105.0's HTTP/2 layer is 1,301.
The code that stays around the engine: `server_session.rb` 747,
`server_upkeep.rb` 621, `ingress.rb` 143, `bdp_estimator.rb` 96,
`keepalive_monitor.rb` 104, `connection_manager.rb` 483, `transport.rb` 658.
Specs: `gems/connectrpc-async/spec` has 175 Ruby files and 41,318 lines;
`gems/connectrpc-falcon/spec` has 62 files and 10,332 lines.

### What the reused upstream layer does and does not do

Observed in the installed protocol-http2 0.29.2 and protocol-hpack 1.5.1
(`vendor/async/bundle`):

- `Framer#read_frame(maximum_frame_size)` reads one frame. HEADERS and
  PUSH_PROMISE read their CONTINUATION frames inside the same call
  (`Continued#read`, `continuation_frame.rb`), at most 8 after the first, and
  reject a CONTINUATION for another stream. So the engine sees whole header
  blocks of at most 9 frames, 147,456 bytes at our 16,384-byte
  `SETTINGS_MAX_FRAME_SIZE`, and a stalled CONTINUATION blocks the reader
  inside `read_frame`.
- Frame classes validate their own payload in `read_payload`: SETTINGS (stream
  0, ACK without payload, length a multiple of 6), PING (stream 0, length 8),
  RST_STREAM and WINDOW_UPDATE (length 4), and the frame size limit. Padding
  length is checked later, when the engine calls `unpack` (`padded.rb:46`).
  The frame classes do not check stream 0 for DATA, HEADERS, RST_STREAM or
  CONTINUATION, or PRIORITY at all: the `FRAMES` table maps type 2 to `nil`,
  so PRIORITY reads as a generic `Frame` with no validation (h2spec
  `6.3/1–2`). A zero WINDOW_UPDATE increment is rejected one layer up, in
  `FlowControlled#receive_window_update` (`flow_controlled.rb:82-89`), which
  `Connection#receive_window_update` turns into a stream reset for a stream
  (`connection.rb:640-650`). The owned engine keeps that rule itself.
- `Connection#next_stream_id` (`connection.rb:174-180`) increments without an
  exhaustion check; only frame encoding rejects an id past 2^31-1 later. A
  server cannot receive such an id, because frame parsing masks the reserved
  bit.
- `Frame#apply(connection)` dispatches by calling `receive_<type>` on the
  connection. Using it would make protocol-http2's `Connection` method names a
  contract, so the owned reader dispatches on the frame class instead.
- `Protocol::HPACK::Decompressor.new(buffer, context, table_size_limit:)`
  `#decode(list = [])` appends each field with `list << pair` and enforces the
  dynamic table size limit; it has no field list limit. (`Context.new` takes
  `table_size:`; the compressor and decompressor take `table_size_limit:`.) #354 builds its
  bounded collector on that `<<` call, which is behaviour rather than
  documented API, so it needs a contract row and a pin. protocol-hpack is a
  transitive dependency (`~> 1.4` from protocol-http2), not patch-pinned.

### The seam today

Each consumer reaches the HTTP/2 layer through these calls (measured with
`rg` over `gems/connectrpc-async/lib` and `gems/connectrpc-falcon/lib`):

| Consumer | Calls into the HTTP/2 layer | Where |
| --- | --- | --- |
| `ServerSession#setup_connection` | `ServerConnection.new(io_stream)`, `resource=`, `stream_limit=`, `admission=`, `receive_windows`, `read_connection_preface(settings)`, `grow_connection_window` | `server_session.rb:358-368` |
| `ServerSession#serve` | `is_a?(Internal::ServerConnection)`, `start_connection`, `each { \|request\| dispatch }` | `server_session.rb:316-322` |
| `ServerSession#dispatch` and admission | `request.stream`: `exchange=`, `closed?`, `bound_input`, `bound_output`; `REFUSAL`; `reserve_admission`, `refuse_admission`, `complete_admission` called back by the connection; `stream.connection.retiring?`, `stream.dispatch_finished?` | `server_session.rb:411-640`, `connection.rb:1904-1914` |
| `Application` | `stream.is_a?(Internal::RequestStream)`, `processing_cancellation`, `detach_cancellation`, `stream.connection.resource` | `application.rb:133-214` |
| `ServerUpkeep` and `ControlWriter` | `connection.synchronize { write_frame }`, `remote_stream_id`, `streams`, `stream.close!` | `server_upkeep.rb:135-138, 444, 479, 554, 575` |
| `Resource` | `streams`, `writers`, `guard_waiting?`, `outputs_pending?`, `reader_task`, `defer_close=`, `send_goaway`, `goaway_received?`, `close!`, `finish_close` | `connection.rb:2030-2442` |
| `Ingress` | `stream.reclaim_input`, `finish_input`, `input_stalled` | `ingress.rb` |
| `Transport#setup_connection` | `ClientConnection.new(io_stream)`, `receive_windows`, `send_connection_preface(settings) { grow_connection_window }`, `start_receive_window_writer`, `read_in_background` | `transport.rb:385-411` |
| `Transport#exchange` and `StreamExchange` | `create_response`, `write_request`, `read_response`; `response.stream`: `response_headers?`, `output_task`, `check_complete!`, `response_ended?`, `reset_in_cleanup`, `declared_length`, `grpc_mark!`, `grpc_initial_headers`, `grpc_initial_end_stream`, `grpc_trailers`, `grpc_error` | `transport.rb:413-446`, `stream_exchange.rb:272-340` |
| `ConnectionManager` | `closed?`, `goaway_received?`, `maximum_concurrent_streams`, `reusable?`, `close`, `resource` | `connection_manager.rb:168-323` |
| `KeepaliveMonitor` | `send_ping` | `keepalive_monitor.rb:78` |
| Falcon | `Falcon::Server` builds a `ServerSession` (`server.rb:51`) and its HTTP/2 connections run through `ServerConnection`. `RackGuard#request_cancellation` reads `request.stream.processing_cancellation` (`rack_guard.rb:101-108`) | `gems/connectrpc-falcon/lib/connectrpc/falcon/` |

The Rack fallback and Falcon's middleware receive `Protocol::HTTP::Request`
objects (async-http's `Request`) and return `Protocol::HTTP::Response`
objects. Which request methods protocol-rack 0.23.1 and Falcon 0.57 call is
not inventoried yet; phase 0a does that. Falcon's `upgrade_spec.rb:132-142`
expects a 501 for `upgrade` fields, `:protocol` and extended CONNECT over
HTTP/2, while #356 makes connection-specific fields such as `upgrade` a
stream `PROTOCOL_ERROR`. #356 reconciles the two on the current stack, and
the owned engine keeps whatever it settles.

### Specs that reach below the seam

Measured with `rg -l` at `8cc2d3b`:

| | Async | Falcon |
| --- | --- | --- |
| Spec files | 175 | 62 |
| Name `Protocol::HTTP2` (raw frames, `Framer` peers) | 61 | 11 |
| Name `Async::HTTP::Protocol::HTTP2` (mostly as a test client) | 28 | 10 |
| Read or set engine instance variables (`@streams`, `@framer`, `@frame_guard`, `@output`, `@state`, windows and similar) | 32 | 3 |
| Stub engine methods or prepend to engine classes | 3 | 5 |

Raw-frame peers keep working: the owned engine speaks the same wire. The specs
that read engine instance variables or stub engine methods are the ones
phase 0a moves to the seam. The instance-variable count understates the work.
Spec support also picks engine classes directly
(`spec/support/ingress_peer.rb:65,95` constructs `ClientConnection`,
`ServerConnection` or async-http's classes), specs subclass engine classes
(`fallback_close_retirement_spec.rb:349,383` subclass `ResponseOutput`), and
the load soak's installer prepends to engine internals
(`bench/lib/load_soak/probes.rb:13-35`).

### Reference implementations

Parity numbers in this plan come from the hardening report, the corrected
facts in #353, #354, #356, #357 and #359, and h2 0.4.21's source in the local
cargo registry, read for this plan:

- `proto/mod.rs:34-46`: `DEFAULT_REMOTE_RESET_STREAM_MAX = 20`,
  `DEFAULT_LOCAL_RESET_COUNT_MAX = 1024` (resets h2 sent because of peer
  protocol errors, counted over the connection's life),
  `MAX_RECV_EMPTY_DATA_FRAMES = 100`, and `DEFAULT_RESET_STREAM_SECS = 5`.
- The 20 is a gauge, not a count (`proto/streams/recv.rs:929-949`,
  `streams.rs:146-159`): it counts streams the peer reset while they still
  sit in the accept queue, and drops by one when the application accepts
  such a stream. A peer exceeds it only by resetting faster than the
  application accepts.
- Small non-final DATA frames are charged to a connection budget whose
  automatic size is half the connection window, at least 256 × 100 = 25,600
  bytes (`proto/connection.rs:98-107`). Empty non-final DATA has its own
  count of 100. Each stream's first empty non-final DATA frame is free, and
  a nonempty DATA frame restores that allowance (`recv.rs:783-798`).
- Locally reset streams are remembered for 5 s, up to twice our own
  advertised `SETTINGS_MAX_CONCURRENT_STREAMS` (at least 50), or 8,192 when
  we advertise none (`proto/connection.rs:135-157`).
- `proto/streams/streams.rs:612-680`: DATA above a GOAWAY's last stream is
  ignored but still charged to the connection window; DATA on a stream h2 may
  have forgotten is charged and answered with `RST_STREAM(STREAM_CLOSED)`;
  exhausting the empty or small frame budget sends GOAWAY
  `ENHANCE_YOUR_CALM` with `too_many_data_frames`.
- `codec/framed_read.rs:22`: the default field list limit is 16 MiB.

## Decisions

### D1. The engine seam

The seam is the set of calls in [the seam today](#the-seam-today), reduced to
named methods on two internal objects, an engine connection and an engine
stream, plus a factory. Every consumer calls only these. Both engines implement
them: `Upstream`, a thin adapter over today's `ServerConnection` and
`ClientConnection`, and `Owned`, a thin adapter over the engine gem in
[D9](#d9-a-standalone-engine-gem). The seam keeps RPC-specific methods such as
`grpc?` and `exchange=`; the adapter implements them, and the engine below it
does not have them. Nothing in the seam is public API or SPI; it
lives under `ConnectRPC::Async::Internal` and its signatures follow the
private inventory rules in [RBS guidance](../rbs.md).

Server side:

| Seam method | Used by | `Upstream` today | `Owned` |
| --- | --- | --- | --- |
| `Engine.server(io_stream, resource:, admission:, stream_limit:, windows:)` | `ServerSession#setup_connection` | `ServerConnection.new` plus the four setters (`server_session.rb:358-364`) | Builds an engine connection and the adapter around it |
| `setup(settings)` | same | `read_connection_preface`, `grow_connection_window` (`server_session.rb:365-368`) | Reads the preface and the first SETTINGS and writes ours and the connection WINDOW_UPDATE directly, bounded by `handshake_timeout`. No control writer exists yet: `ServerSession#serve` starts upkeep after setup (`server_session.rb:314-322, 376-387`) |
| `start_reading` then `each { \|request\| ... }` returning a response or `REFUSAL` | `ServerSession#serve`, after `keep_up` | `start_connection`, `ServerConnection#each` (`connection.rb:1730`) | Starts the reader task once the control writer exists, then runs the dispatch loop over admitted streams |
| `http2?` predicate on the connection and the request | `ServerSession#serve`, `Application#call` | `is_a?` checks (`server_session.rb:316`, `application.rb:214`) | Same predicate |
| Stream handle: `closed?`, `exchange=`, `bound_input`, `bound_output`, `processing_cancellation`, `detach_cancellation`, `dispatch_finished?`, `grpc?` | `ServerSession`, `Application` | `RequestStream` (`connection.rb:1006-1181`) | Owned stream |
| Admission callbacks `reserve_admission`, `refuse_admission`, `complete_admission` | engine → `ServerSession` | `ServerConnection#admit`, `#finish_request` (`connection.rb:1878-1914`) | Unchanged contract |
| Control path: `queue_control(frame)`, `reset(stream, code)`, `last_peer_stream_id`, `open_stream_count` | `ServerUpkeep`, `ControlWriter` | `synchronize { write_frame }`, `close!`, `remote_stream_id`, `streams` (`server_upkeep.rb`) | Transition decided when queued; see [D3](#d3-the-state-model) |
| Retirement view: `processing_cancellations`, `output_tasks`, `retirement_roots`, `guard_waiting?`, `outputs_pending?`, `reader_task`, `defer_close=`, `final_goaway`, `goaway_received?`, `close!`, `finish_close(error)` | `Resource` | `Liveness`, `Connection` (`connection.rb:41-466`); `Resource` walks the mutable `streams` and `writers` hashes today (`connection.rb:2120-2126, 2327-2335`) | Read-only views that include streams already removed from the table but whose cancellation or output task is still live |
| Input: `reclaim_input`, `finish_input`, `input_stalled` | `Ingress` | `Stream` (`connection.rb:819-901`) | Same |
| Observation hooks for the load soak | `bench/lib/load_soak/probes.rb` | prepends on connection internals | Named hook points on the seam |

Client side, after #352 merges: the same factory and retirement view, plus
`open_stream(request)` (today `create_response` and `write_request` under
`synchronize(dispatch: true)`), `read_response`, the stream's outcome object
(#352's `ClientOutcome`: `headers?`, `complete?`, `early?`, `retryable?`,
`error`), the gRPC field accessors, `output_task`, `reset_in_cleanup`, and
the `ConnectionManager` view (`closed?`, `goaway_received?`,
`maximum_concurrent_streams`, `reusable?`, `close`, `send_ping`). Phase 6
writes it down against #352's merged shape. `open_stream` keeps today's
ordering: it publishes the response object and marks a gRPC call before any
write that can yield, so a reset or GOAWAY that arrives during the head write
finds the stream, and the guarded reroute boundary stays where
`transport.rb:178-214` puts it.

The seam keeps three properties:

- **Host and RPC policy stays above it.** `Resource`, `ServerUpkeep`,
  `KeepaliveMonitor` and the admission join in `ServerSession` serve both
  engines through the seam. The HTTP/2 mechanisms (`ControlWriter`,
  `WriteWatchdog`, the credit policy, `BDPEstimator`, #354's collector and
  #356's validator) belong to the engine;
  [D6](#d6-what-is-reused-and-what-it-needs) says how they move.
- **Requests and responses stay `Protocol::HTTP` objects.** The `Owned`
  adapter maps the engine's fields and bytes to them. It
  builds `Protocol::HTTP::Request` objects with the methods the inventory in
  phase 0a lists, and reads `Protocol::HTTP::Response` bodies the way
  `ResponseOutput` does today (`connection.rb:597-603, 646-678`): a
  passthrough body that ends normally gets END_STREAM before it closes; a
  body that fails closes before the stream is reset; streaming bodies keep
  async-http's order.
- **Specs talk to the seam.** A spec that needs engine internals asserts on
  seam state (stream state, outcome, window, queue depth) through a small
  spec-only probe, not on instance variables.

### D2. The selector

`ServerSession` (and, from phase 6, `Transport` and `ConnectionManager`) pick
an engine when they build a connection, from
`ConnectRPC::Async::Internal::H2.engine(role)`. It reads
`CONNECTRPC_ASYNC_H2_ENGINE` once per process: `upstream` (the default until
the flip) or `owned`. A role without an owned implementation always uses
`upstream`. The variable is development and CI tooling, documented in
[development](../development.md) like the `CONNECTRPC_FUZZ_*` variables, and
not part of the [supported contract](../support.md#application-apis-extension-spis-and-internals).
No constructor option, so no public signature changes. Specs that must run on one engine set it through a
helper that restores it.

### D3. The state model

The owned engine is built around these rules. Each extends a rule PR #352
applies on the client today.

1. **Send transitions are decided before handoff.** A writer holding the
   frame guard checks that the stream's state permits the frame, applies the
   RFC 9113 transition, encodes the frame (HPACK encoding happens here, so the
   encoder's table follows wire order), then hands it to the framer and
   flushes. Neither the framer write nor the flush decides state, and both are
   treated as yield points: io-stream 0.14.0's `Writable#write` can drain or
   wait on its mutex (study, "The write-ordering windows"). A write that raises
   after the transition fails the connection, because a partly written frame
   cannot be taken back, and records `write_failed` on the stream.
2. **Receive transitions are applied by the reader alone.** The reader applies
   each whole frame (with its CONTINUATIONs) synchronously, without yielding
   between reading a stream's state and changing it. It never writes a frame
   itself. Replies it owes (SETTINGS ACK, PING ACK, RST_STREAM, WINDOW_UPDATE,
   GOAWAY) are decided by the reader, with their state effects applied at once,
   and queued on the control writer. Today protocol-http2 writes the SETTINGS
   ACK synchronously on the reader (hardening report, F10).
3. **One outcome owner per stream, holding separate facts.** Each stream has
   one outcome record. The reader, writers, the control writer, upkeep and
   retirement report facts to it; none closes the stream or its body
   directly. One terminal value cannot carry what #352 and today's server
   need, so the record keeps six facts apart:
   - **protocol state:** the RFC 9113 state and how it closed;
   - **write progress:** what is committed, what reached the framer, and
     whether a handoff failed;
   - **peer evidence:** response HEADERS (valid or not), the peer's reset
     code, a GOAWAY refusal;
   - **processing cancellation:** whether the handler's token fired, and why;
   - **delivery:** whether the final DATA or trailers were committed and
     written, and whether the body closed;
   - **cleanup:** which holders still need the record. The engine sees only
     holders; admission, the exchange and the gRPC reset handler are the
     adapter's.

   The engine records HTTP/2 facts only. Where a rule below mentions gRPC,
   Rack or admission, the `Owned` adapter applies it by reading the record or
   by subscribing to the stream's reset and completion events.

   Precedence when facts conflict, taken from #352 (`ClientOutcome`,
   `connection.rb:1103-1163`) and today's server (`server_session.rb:608-629`):
   - Peer evidence outlives later local facts. Response HEADERS after a
     GOAWAY refusal veto a replay, and invalid or contradictory gRPC response
     HEADERS stay recorded instead of being masked by a later reset.
   - A failed request head write overrides a provisional peer reset that
     arrived before response HEADERS. A handoff that fails after commit makes
     the outcome `connection_lost`, which is not retryable. Only a refusal
     (REFUSED_STREAM, or a stream above a received GOAWAY's last id) stays
     retryable.
   - An early response (§8.1) is a normal end. The server may reset the
     request side with `NO_ERROR` after its END_STREAM, and the client treats
     that reset as the end of the request, not as an error.
   - A reset that arrives after both END_STREAMs crossed is still delivered to
     the stream's reset subscribers, until the first reset or the last
     holder's release. The adapter's gRPC subscriber
     turns a late CANCEL into the call's cancellation, as #352 does.
   - On the server, committing END_STREAM, writing it, closing the body and
     completing admission are four facts. `rack.response_finished` and
     admission read delivery and cleanup, never protocol state alone.

   The record outlives the stream table entry. It is released when its last
   holder (the exchange, `Ingress`, an output, the admission join, the gRPC
   reset handler) lets go, and retirement releases every record of a closing
   connection, so the connection's lifetime bounds it.
4. **Closed is a table entry, not an object lifetime.** A stream leaves the
   connection's stream table when its RFC state becomes `closed`; consumers
   that hold its outcome keep reading it. The connection keeps a bounded
   memory of closed streams for the rules in
   [the RFC mapping](#rfc-9113-sections-51-and-54).

#### Queueing, committing and completing

Each frame passes four points, and each effect belongs to one of them:

| Point | Where | Effects |
| --- | --- | --- |
| Reserve | A stream writer waits for the guard; a control frame takes a slot in the `ControlWriter` queue | None on the stream. A full control queue fails the connection at once, as `ControlWriter#write` does today (`server_upkeep.rb:74-86`) |
| Commit | Under the guard for stream writers; at enqueue for control frames | The stream transition and outcome facts are applied. From here every writer is refused the frames the new state forbids |
| Handoff | `Framer#write_frame`, then `flush` | Wire-visible once flushed. A raise fails the connection and records `write_failed` |
| Complete | The flush returns; the control writer resolves the frame's promise | Delivery facts (END_STREAM written) and drain progress |

Control frames commit at enqueue so the reader can apply its replies without
yielding. The engine specifies what follows from that:

- **Drain cutoffs.** `ServerUpkeep#run_drain` freezes the cutoff before it
  queues the final GOAWAY, after the PING ACK or its fallback
  (`server_upkeep.rb:538-559`). From that moment the owned engine refuses
  HEADERS above the cutoff with `REFUSED_STREAM`, even before the GOAWAY is
  written, and the client may retry them (§6.8). Streams at or below the
  cutoff keep running. A later GOAWAY, error or not, may keep or lower the
  last stream id but never raise it.
- **A full queue has no final GOAWAY.** When the control queue is full, the
  connection fails without a guaranteed error GOAWAY and `Resource` closes the
  socket, as today. Every other `failing` path queues its GOAWAY as the last
  control frame.
- **SETTINGS order.** The reader applies a peer's SETTINGS (window deltas,
  frame size, concurrency) before it queues the ACK (§6.5.3), so every frame
  committed after that uses the new values. Of our own settings,
  `MAX_CONCURRENT_STREAMS` is enforced before the peer's ACK, as today; a
  receive window change we advertise binds the peer only once it acknowledges.
- **GOAWAY received by the server.** The server records it, keeps serving
  open streams and retires the connection when they finish. It is not an
  error.

Connection states, and the actor that decides each transition:

| From | To | Decided by | When |
| --- | --- | --- | --- |
| `preface` | `open` | Reader | Server: valid client preface and first SETTINGS read. Client: first server SETTINGS read. A bad preface or a first frame other than SETTINGS is a connection `PROTOCOL_ERROR`. |
| `open` | `draining(cutoff)` | Upkeep (idle, age, `drain_tls`, session close) | When the final GOAWAY is queued: the cutoff is frozen as the highest stream id the peer opened at that moment. The two-phase drain (GOAWAY at 2^31-1, PING, then the cutoff) stays as `ServerUpkeep#run_drain` does it. |
| `open` | `goaway_received(last_id, code)` | Reader | Client: streams above `last_id` get outcome `refused`, retryable under the existing rules. Server: no new effect on open streams; the connection retires when they finish. |
| any | `failing(code)` | Reader on a connection error; control writer on a budget breach; upkeep on `too_many_pings`; the control queue when full | The GOAWAY with the error is the last frame queued, except when the queue is full, where `Resource` closes without one. |
| any | `closed` | `Resource` only | After retirement stops outputs and joins tasks, as today. |

Stream states follow RFC 9113 §5.1. Push is disabled, so the reserved states
exist only to reject frames. Transitions:

| From | Event | To | Decided by |
| --- | --- | --- | --- |
| `idle` | HEADERS received (server) | `open`, or `half_closed_remote` with END_STREAM | Reader, after decode, the field list limit and validation |
| `idle` | HEADERS committed (client) | `open`, or `half_closed_local` with END_STREAM | Writer, under the guard before handoff |
| `open` | END_STREAM committed | `half_closed_local` | Writer, before handoff |
| `open` | END_STREAM received | `half_closed_remote` | Reader |
| `half_closed_local` | END_STREAM received | `closed(complete)` | Reader |
| `half_closed_remote` | END_STREAM committed | `closed(complete)` | Writer, before handoff |
| any open or half-closed | RST_STREAM received | `closed(peer_reset, code)` | Reader |
| any open or half-closed | RST_STREAM committed | `closed(local_reset, code)` | Whoever queues it (writer, reader through the control writer, upkeep, retirement), when queued; the frame follows |
| any open or half-closed | connection lost or failed | `closed(connection_lost, error)` | `Resource`, before it stops outputs |
| `idle` (client) | above a received GOAWAY's last id | `closed(refused)` | Reader |

How each actor reports to the outcome owner:

- **Reader:** `headers_received(fields, end_stream)`,
  `data_received(bytes, end_stream)`, `peer_reset(code)`,
  `refused_by_goaway(last_id)`, and stream errors it detects, which become a
  local reset with the error's code.
- **Writers** (an output task, a dispatch worker writing the response head):
  `commit_headers(end_stream)`, `commit_data(bytes, end_stream)` and
  `commit_reset(code)`, each under the guard before handoff; `write_failed`
  if the handoff raises.
- **Control writer:** writes frames whose transitions were applied when they
  were queued; reports nothing to streams.
- **Upkeep and drain:** connection state only; a stream they reset goes
  through `commit_reset`.
- **Retirement:** `connection_lost(error)` for every stream not yet closed,
  after cancelling processing and before stopping outputs, in the order
  `Resource#abort` uses today.

#### RFC 9113 sections 5.1 and 5.4

| Rule | Owned engine | Today |
| --- | --- | --- |
| §5.1 idle: a frame other than HEADERS or PRIORITY on an idle stream is a connection `PROTOCOL_ERROR` | Reader, by stream id against the highest seen and the closed memory | protocol-http2 raises for DATA and WINDOW_UPDATE; RST_STREAM on an idle id raises `StreamClosed` (`connection.rb:613-625`) |
| §5.1 idle: HEADERS on an idle server-initiated (even) id is a connection `PROTOCOL_ERROR` | Reader, role check | protocol-http2 `valid_remote_stream_id?` |
| §5.1 reserved states; §6.6 and §8.4 | PUSH_PROMISE received is a connection `PROTOCOL_ERROR` in both roles; the client advertises `SETTINGS_ENABLE_PUSH = 0` | protocol-http2 |
| §5.1 open → half-closed on END_STREAM sent | Writer, before handoff (rule 1) | protocol-http2 assigns state after the write returns (`stream.rb:159, 211`); compensated in #327, #331, #336, #352 |
| §5.1 open → half-closed (remote) on END_STREAM received | Reader | protocol-http2 |
| §5.1 RST_STREAM sent or received → closed | Committed when queued or applied when read | `ServerUpkeep#reset` already closes before the RST is written (`server_upkeep.rb:477-481`); other paths follow protocol-http2 |
| §5.1 half-closed (local): send only WINDOW_UPDATE, PRIORITY, RST_STREAM | Writer check under the guard; a refused frame raises to its producer | protocol-http2 state check before the guard; #352 rechecks under it |
| §5.1 half-closed (remote): DATA or HEADERS received is a stream `STREAM_CLOSED` error | Reader | protocol-http2 |
| §5.1 closed: send nothing but PRIORITY | Writer check under the guard | `closed_during_write` and `#352` compensations (`connection.rb:1174-1180`) |
| §5.1 closed after we sent RST_STREAM: minimally process and discard in-flight frames of any type: decode HEADERS, charge DATA to the connection window | A bounded memory of recently closed ids records how each closed (local reset, peer reset, both END_STREAMs). Its size follows h2's count rule: twice our advertised `MAX_CONCURRENT_STREAMS`, at least 50. For a local reset, HEADERS are decoded and dropped, DATA is charged, credited back and dropped, and WINDOW_UPDATE and RST_STREAM are ignored | protocol-http2 ignores DATA on closed ids, charging the window (`connection.rb:431-445`); `ServerConnection#receive_headers` decodes and drops (`connection.rb:1677-1695`) |
| §5.1 closed by the peer (its RST_STREAM, or both END_STREAMs): WINDOW_UPDATE and RST_STREAM may still arrive; any other frame may get minimal processing or a connection `STREAM_CLOSED` error | DATA on a remembered id: charge, credit back, stream `STREAM_CLOSED`, applying the DATA-specific §6.1 rule as h2 does. HEADERS: decoded and dropped (minimal processing), so `5.1/9,12` stay justified exceptions; [open question 10](#open-questions-for-jim) offers the connection-error alternative. WINDOW_UPDATE: ignored. RST_STREAM: no state change, but the first one reaches any reset subscriber the stream still has (D3 rule 3) | Ignored (h2spec `5.1/8,11` fail; `5.1/9,12` recorded as RFC 7540 expectations) |
| Ids the memory cannot classify: evicted ids, and ids §5.1.1 closed implicitly because the peer skipped them | Minimal processing for every frame type, never an error. Eviction is no evidence the peer saw our reset, so an error there could hit a legitimate in-flight frame. Telling skipped ids from forgotten ones would need per-id history for the connection's life, which the engine does not keep | protocol-http2 `closed_stream_id?` compares against the highest id |
| §5.1 "other signals" may upgrade closed-stream frames to `PROTOCOL_ERROR`; timers SHOULD NOT be used | Not used. The memory is count-bounded; [open question 5](#open-questions-for-jim) covers h2's time bound | n/a |
| §5.1.1 a new stream id must exceed every id the peer opened; otherwise connection `PROTOCOL_ERROR`; skipped ids close implicitly | Reader | Our override bypasses the check (h2spec `5.1.1/2`); #356 fixes it on the current stack |
| §5.1.1 id exhaustion: an endpoint that runs out of ids opens a new connection | Client: the connection stops being reusable once the next id would pass 2^31-1; `ConnectionManager` opens a replacement and calls in flight finish. Server: nothing to do, because frame parsing masks the reserved bit, so no id past 2^31-1 arrives | `next_stream_id` increments without a check (`connection.rb:174-180`); frame encoding raises later |
| §5.1.2 HEADERS over the advertised `MAX_CONCURRENT_STREAMS` is a stream `REFUSED_STREAM` | Reader, counting open streams plus refused streams whose reset is unwritten, enforced before the client's ACK | `ServerConnection#receive_headers` and `streams_toward_limit` (`connection.rb:1677-1919`) |
| §5.4 at most one stream error per stream; the first wins | Outcome owner: the first `commit_reset` wins; later ones are no-ops | Scattered `closed?` checks |
| §5.4.1 connection error: GOAWAY with the last processed id and the error, then close TCP | Reader or control writer moves to `failing`; the control writer writes the GOAWAY within `frame_write_timeout`; `Resource` closes | protocol-http2 `read_frame` rescues and sends GOAWAY on the reader (`connection.rb:208-231`) |
| §5.4.1 a NO_ERROR GOAWAY may be followed by an error GOAWAY | Allowed: a drain can end in `failing` | Same |
| §5.4.2 RST_STREAM is the last frame on a stream; never answer RST_STREAM with RST_STREAM | Writers refuse frames after `commit_reset`; the reader never queues a reset for a stream closed by a peer reset | protocol-http2 |
| §5.4.3 TCP loss with open streams: not retryable | Outcome `connection_lost`; only `refused` (REFUSED_STREAM or above the GOAWAY id) stays retryable, as in the [refused-stream retry](../../gems/connectrpc-async/README.md#reroutes-and-the-refused-stream-retry) | `ClientOutcome#retryable?` (#352) |

Frame-level rules the frame classes leave to the engine (§6): DATA, HEADERS,
RST_STREAM and CONTINUATION on stream 0, and GOAWAY on a non-zero stream, are
connection `PROTOCOL_ERROR`s; a zero WINDOW_UPDATE increment is a
`PROTOCOL_ERROR` on its stream or the connection (§6.9), as protocol-http2
already treats it; PRIORITY on stream 0 is a connection `PROTOCOL_ERROR`
and one whose length is not 5 a stream `FRAME_SIZE_ERROR` (§6.3, h2spec
`6.3/1–2`); unknown frame types are ignored (§5.5).

### D4. Flow control and write scheduling

**Ingress stays consumption-bounded (#19).** The owned stream feeds
[`Ingress`](../../gems/connectrpc-async/lib/connectrpc/async/ingress.rb)
exactly as `Stream#process_data` does (`connection.rb:844-866`). Stream credit
returns only for bytes the application consumed or the engine discarded
(padding, closed or reset streams), once a quarter of the stream window is
due, as grpc-go's `inFlow.onRead`. Connection credit returns on receipt at a
quarter of the connection window, as grpc-go's `trInFlow.onData`, queued on
the control writer without yielding (`ReceiveWindows#request_window_update`).
`BDPEstimator` growth and the 1 MiB host ceiling carry over. DATA on closed or
refused streams is charged to the connection window and its credit returned.
Over-credit resets the stream with `FLOW_CONTROL_ERROR`, or fails the
connection at connection level, as today
([ingress flow control](../../gems/connectrpc-async/README.md#ingress-flow-control)).

**Egress reads and debits credit in one step.** A DATA writer, holding the
guard, computes `min(stream send window, connection send window, peer
SETTINGS_MAX_FRAME_SIZE, chunk)`, debits both windows and hands the frame to
the framer with no yield in between. Credit waits happen outside the guard,
on the connection's condition, and the response's `response_body_timeout`
timer spans the whole wait. That is the shape #156 and #350 reached by
patching around protocol-http2: #156 was a cancel that yielded between
reading the window and spending it; #350 a cancelled write that leaked credit
debited before the guard. With one owned path there is no second place to
debit. A connection WINDOW_UPDATE wakes every waiter; each rechecks under the
guard. `SETTINGS_INITIAL_WINDOW_SIZE` changes apply to every stream's send
window, which may go negative (§6.9.2); the reader applies them, and writers
only read windows under the guard.

**Write scheduling stays the single FIFO frame guard.** One `Async::Semaphore`
serializes frame writes, as `Connection#synchronize` does
(`connection.rb:304-331`); a writer holds it for one frame (at most 16 KiB of
DATA, or one header block), so control frames interleave at frame
boundaries. The control writer keeps its queue bound and deadlines
(`ControlWriter`, `server_upkeep.rb:33-140`) and gains a client instance in
phase 6, replacing `ClientConnection#write_receive_windows`. A dedicated
writer task per connection (grpc-go's loopy writer) is a later option, not
part of this plan: the guard model is what the existing specs and the write
watchdog assume.

### D5. The hardening policy set

Each limit follows the parity policy the hardening issues use: grpc-go and
net/http first, stricter only for a Ruby-specific hazard, and then generous or
opt-in. The Ruby hazard is concrete: one reactor serves every connection in a
process, and admission is a host-wide pool.

The engine owns each HTTP/2 limit's mechanism and takes its value as
configuration, with the values below as safe defaults. Limits whose "enforced"
column names `ServerSession` or `ServerUpkeep` are this project's policy and
stay outside it. Where this project's reply differs from the plain RFC error
(a 400 response, the `too_many_pings` debug data), the caller supplies it.

| Limit | Default | Parity | Enforced in the owned engine | Tracked |
| --- | --- | --- | --- | --- |
| Reader scheduling checkpoint | Yield after 32 applied frames | Go: one goroutine per connection, no rule. C-core's `max_requests_per_read = 32` counts request starts per read, not frames, so 32 is a starting value to validate | Reader loop, after a whole frame is applied, never mid-frame | #353 (current stack now) |
| Undispatched streams per connection | Never above the stream limit: a stream reset before dispatch leaves the queue at once | async-http enqueues at HEADERS and skips closed streams only at dequeue, which grew to 227,160 entries under rapid reset | Dispatch queue | #359 |
| Peer resets of streams not yet dispatched | Provisional. Proposed: a net early-reset counter that rises when the peer resets a stream before dispatch and falls, not below zero, when a stream of that connection is dispatched. Over the limit, GOAWAY `ENHANCE_YOUR_CALM`. The limit is set in phase 3 and must exceed twice the stream limit, the legitimate burst #359 names (see below) | h2's 20 is a gauge of reset streams still in its accept queue (see [reference implementations](#reference-implementations)). net/http counts early resets only once a connection reaches its handler cap. grpc-go blocks the reader on its handler quota | Reader, on RST_STREAM for an undispatched stream | #359 |
| Locally induced stream errors | 1,024 over the connection's life, then GOAWAY `ENHANCE_YOUR_CALM` | h2: `DEFAULT_LOCAL_RESET_COUNT_MAX = 1024`. C-core pauses reads at 10,000 induced frames, with a 20,000 hard limit | Outcome owner, on each `commit_reset` the peer's protocol error caused | #359 |
| Running handlers | `max_requests: 128` host-wide (unchanged) | No cap in Go; the grpc gem uses a 30-thread pool | `ServerSession` | existing |
| Concurrent streams | `max_concurrent_streams: 100`, at most `max_requests`, enforced before the ACK, `REFUSED_STREAM` | net/http 250; grpc-go `MaxUint32`; C-core unlimited | Reader at HEADERS | existing |
| Field list size | 64 KiB, advertised as `SETTINGS_MAX_HEADER_LIST_SIZE`, counted as name + value + 32 while decoding; over the limit, keep decoding to stay in sync and refuse the stream | net/http about 1 MiB; grpc-go 1.85 16 MiB (an 8 KiB switch exists, off by default); C-core 8 KiB soft, 16 KiB hard; h2 16 MiB | #354's bounded collector inside the decode step | #354 (current stack now) |
| Encoded field block | At most 8 CONTINUATIONs, so 147,456 bytes at our frame size | Go fails the connection when a fragment exceeds twice the remaining field budget | protocol-http2 frame layer (`Continued::LIMIT`) | report F9 |
| HPACK dynamic table | 4,096 bytes, the default; table size updates above it are a `COMPRESSION_ERROR` | RFC 7541 default | protocol-hpack `table_size_limit:` | existing |
| Request field validation | RFC 9113 §8.2 and §8.3 rules, stream `PROTOCOL_ERROR` before dispatch, or a 400 response where Go answers with one | net/http `checkValidHTTP2RequestHeaders` and httpguts; grpc-go `operateHeaders` | #356's validator, after decode and before admission | #356 (current stack now) |
| `content-length` against DATA | Stream `PROTOCOL_ERROR` as soon as DATA exceeds it, or at END_STREAM if short, whether or not the application reads | RFC 9113 §8.1.1; h2spec `8.1.2.6/1–2` | Stream, on receive | #351 |
| Control frame queue | 1,024 queued frames, then the connection fails | x/net `maxQueuedControlFrames = 10000`; grpc-go throttles reads at 10,000 | `ControlWriter::MAX_PENDING` (unchanged) | existing |
| PING enforcement | `ServerKeepalive` defaults (`min_time: 5`, third strike sends `too_many_pings`) | grpc-go `MinTime` 5 min, 2 strikes; the grpc gem 5 min, 2 strikes | `ServerUpkeep` (unchanged) | existing |
| Empty and small non-final DATA frames | Proposed, h2's semantics exactly: each stream's first empty non-final DATA is free and nonempty DATA restores that allowance; beyond it, 100 empty frames per connection, and small frames charged to a budget of half the connection window (at least 25,600 bytes); then GOAWAY `ENHANCE_YOUR_CALM` (open question 3) | h2 `MAX_RECV_EMPTY_DATA_FRAMES = 100` and its automatic small-frame budget. A lifetime count without the per-stream allowance would be stricter than h2 | Reader | new |
| PRIORITY, PRIORITY_UPDATE, SETTINGS and unknown-frame floods | Scheduling checkpoint only; measured in the probe lane | No count limit found in the references read for this plan | Reader | report F1 |
| WINDOW_UPDATE | Zero increment is `PROTOCOL_ERROR`; overflow past 2^31-1 is `FLOW_CONTROL_ERROR` | RFC 9113 §6.9, §6.9.1 | Reader | existing in protocol-http2, rebuilt. The report's zero-increment finding (F10) came from a probe that ignored x/net's refusal to write a zero increment |
| Request body progress | `request_body_timeout: 60` per wait (unchanged) | No per-read bound in Go | Stream input timer | existing |
| Request body total | Opt-in `request_body_deadline:`, default nil, from HEADERS to END_STREAM, for unary input (unary, server-streaming and fallback requests); releases the slot | net/http `ReadTimeout`, off by default; grpc-go none | Stream input timer on the session clock | #357 (owned engine) |
| Response credit | `response_body_timeout: 60` per wait for unary and client-streaming responses; streaming responses exempt | Go: no credit bound | Egress credit wait | existing (#156, #350) |
| Frame write | `frame_write_timeout: 60`, renewed by TCP_INFO progress | Go `WriteByteTimeout` off | `WriteWatchdog` (unchanged) | existing |
| Idle and handshake | `idle_timeout: 60`, `handshake_timeout: 10` | grpc-go: idle infinite, handshake 120 s | `ServerSession`, `ServerUpkeep` (unchanged) | existing |
| Stalled header block | Open question 4. Today a CONTINUATION that never arrives holds the reader inside `read_frame`. With no other active stream, the report measured the connection ending at idle expiry plus the drain; with another active stream, that keepalive ends it is inferred, not measured | Not found in the references read | Reader | report §6 |

Every new limit gets a raw-frame spec that trips it and a spec showing that
legitimate traffic near it passes. For the reset budgets that means #359's
two cases: a client cancelling twice the stream limit in normal use, and
briefly delayed dispatch. Those specs decide the early-reset limit; until they
pass, the budget is not unconditional. The empty and small DATA budgets also
need long-lived streaming calls and a multiplexed client (many concurrent
streams sending small messages) alongside the Go and connect-es peers. None is
exposed as an option at first, except those #354 and #357 already make
options.

The early-reset counter keeps three things apart that h2's single gauge
combines: dispatch queue occupancy (the row above it, bounded by the stream
limit), handler admission (`max_requests`, in `ServerSession`) and protocol
accounting (the counter itself and the 1,024 induced-error count). A gauge of
reset streams still queued would not work here, because the owned engine
removes a reset stream from the queue at once, so the gauge would never rise.

Limits outside the engine also decide whether direct exposure is safe. The
engine leaves them as they are, and the gate's
[recommended configuration](#gono-go-gate-for-flipping-the-default) refers to
them:

| Limit | Default | Where |
| --- | --- | --- |
| HTTP/1.1 request head | 1 MiB, then 431 and close (#355) | Falcon's HTTP/1 resource |
| Connections | `max_connections: 1024` per `Host` | `ServerSession` |
| TLS handshake | `handshake_timeout: 10`, holding a connection slot meanwhile | `ServerSession` |
| Receive windows | `stream_receive_window: 65_536`, `connection_receive_window: 16_777_216`, BDP growth up to `max_receive_window: 1_048_576` | `Host` options (`host.rb:40-47`), `ReceiveWindows`, `BDPEstimator` |
| Message size | `request_limit` and `request_wire_limit`, 4 MiB by default (`Protocol::DEFAULT_LIMIT`) | `ConnectRPC::Server` (`lib/connectrpc/server.rb:11-12`) |
| Rack fallback | Owns its own body handling; the engine only delivers it | The application's Rack stack |

Until the owned engine is the default, #359 and #357 are not on the current
stack, so the rapid-reset CPU cost after #353 and the slow-body slot exhaustion
(hardening report F2 residue and F4) stay open. That is decision 2's
trade-off, recorded under [risks](#risks).

### D6. What is reused, and what it needs

| Unit | Used through | Needs |
| --- | --- | --- |
| protocol-http2 frame classes and `Framer` | `Framer.new(io_stream)`, `read_connection_preface`, `write_connection_preface`, `read_frame(max)`, `write_frame`, `flush`; each frame's `pack`, `unpack`, flags and `stream_id` | Stays pinned to the 0.29 patch series (`~> 0.29.2` in `connectrpc-async.gemspec:42-45`); new contract rows for these methods replace today's 20; the reader dispatches on the frame class, not `apply`; PRIORITY is parsed by the engine because `FRAMES` has no class for it |
| protocol-hpack | `Compressor#encode`, `Decompressor#decode(collector)` with `table_size_limit:`, `Context` with `table_size:` | A patch pin of its own in the async gemspec (today transitive `~> 1.4`); a contract row and a spec pinning that `decode` appends with `<<` (#354's collector depends on it) |
| #354's bounded collector | The decode step | Moves into the engine gem. Engine-independent from the start: takes a byte budget and returns fields or an over-limit result; no `ServerConnection` state |
| #356's validator | After decode, before admission | Moves into the engine gem. Engine-independent: takes decoded fields and returns the stream error; the stream-id ordering check it adds to `ServerConnection#receive_headers` is rebuilt in the owned reader |
| #353's scheduling checkpoint | Reader loop | The batch constant and its spec carry over; the spec waits on a seam observation instead of `frame_read` |
| `Ingress`, `BDPEstimator`, `ReceiveWindows`' credit policy | Stream input, connection credit | `ReceiveWindows` is rebased from protocol-http2's `Window` and `PendingSettings` onto owned window and settings records |
| `ControlWriter`, `WriteWatchdog` | Control path, write deadlines | Generic versions in the engine gem: today both call `Resource` directly (`server_upkeep.rb:33-140, 234-340`), so they take a failure callback and a task owner instead |
| `ServerUpkeep`, `KeepaliveMonitor` | Idle, age, drain and PING policy | Stay in connectrpc-async, through the seam |
| `Resource` | Retirement | Unchanged, through the seam |
| `ResponseOutput` delivery order | Response bodies | Rebuilt on the owned stream with today's three cases: a successful passthrough body gets END_STREAM before it closes, so `rack.response_finished` sees a reset (#282, #336); a failed body closes before the reset; streaming bodies keep async-http's order |
| protocol-http `Request`, `Response`, bodies | Rack fallback, Falcon middleware, `Application` | Unchanged types, built by the adapter; the engine API does not use them |

Units that move into the engine gem are copied there in the phase that needs
them, and the upstream engine keeps its originals until phases 5 and 8 delete
them. That duplicates code for a while, but the current stack gains no
dependency on an unreleased gem.

### D7. Conformance and tests

#### h2spec target

`mise run h2spec` runs four targets against h2spec 2.6.0's 147 cases
(`scripts/h2spec/baseline.json`), one Ruby per invocation, so each lane runs
it with `MISE_RUBY_VERSION` set. With the owned engine, every case passes on
all four targets except these justified exceptions:

- **`3.5/2` on Falcon h2c.** It is `ServerSession`'s HTTP/1-or-HTTP/2
  selection, not the engine: RFC 9113 §§3.3–3.4 allow identifying cleartext
  HTTP/2 by its preface.
- **`5.1/9,12`.** HEADERS on a stream the peer closed get minimal processing,
  which §5.1 permits, instead of a connection `STREAM_CLOSED` error (D3;
  open question 10).
- **`5.3.1/1–2` (self-dependency), unless open question 2 decides
  otherwise.** RFC 9113 dropped the check with the RFC 7540 priority scheme;
  passing them means keeping a deprecated check.

That is 143 of 147 on Async h2c, Async TLS and Falcon TLS, and 142 on Falcon
h2c, or two more on each if open questions 2 or 10 go the other way. The
inventory gains an engine dimension, so the upstream engine's result and the
owned engine's are both pinned while both run. The upstream baseline itself
changes when #356 lands (its 14 header validation cases pass), so the owned
engine is compared with the baseline of its own base revision.

#### The engine's own suite

The engine gem is tested without ConnectRPC code: h2spec against a minimal
echo server built on the gem alone, both roles against Go's `x/net/http2`
peers, unit specs for the RFC mapping, and the property tests. This suite
covers what RPC traffic rarely uses, including trailers in both directions,
informational (1xx) responses, HEAD, bodiless responses, plain CONNECT (§8.5)
as a byte tunnel, padding and unknown frame types. The four h2spec targets
above stay, because they test the integration.

#### The existing suites

- **Async and Falcon specs** run on both engines in CI from phase 2 (D8). A
  spec that is about upstream behaviour (`upstream_contract_spec.rb`, the
  "worked around" examples) is tagged to the upstream engine and deleted with
  it.
- **Moving specs to the seam.** Phase 0 replaces instance-variable reads and
  engine stubs (32 Async and 3 Falcon files read engine instance variables;
  8 stub or prepend), direct engine construction in spec support and engine
  subclasses with seam probes and factories, on today's engine, before any
  owned code exists. That makes the same spec meaningful on both engines.
  Each spec that runs on both engines also asserts, through the seam, which
  engine handled its connection, so a fallback to `upstream` cannot pass as
  owned-engine evidence. `upstream_contract_spec.rb` keeps its examples for
  async `List` and io-stream, which outlive both engines.
- **Regression gates.** The request-head, GOAWAY and reset specs from #327 to
  #339 and #352, the credit reproducers from #156 and #350
  (`spec/support/response_credit_examples.rb`), and the fallback delivery
  specs from #281, #336 and #340 run on both engines unchanged.
- **Connect conformance** (`async:conformance`, `:grpc`, `:web`, `:http1`,
  `falcon:conformance` and its profiles) and the Go peers (`async:interop`,
  `:grpc`, `:streaming`, `:keepalive`, `falcon:interop`, the health `grpc-go`
  checks, the browser gRPC-Web fixture) run unchanged with the selector set.
  The client conformance profiles (`:threaded`, `:per-call`) switch with the
  client role.
- **Lifecycle campaign and load soak.** `async:soak` and `falcon:soak` run per
  engine before each flip. `bench:load-soak`'s probes move to seam
  observation hooks (D1), so the edge-path frequency counts compare engines.
- **Property tests.** `async:fuzz` gains two properties in phase 1a: random
  frame sequences against a reference model of the D3 tables (pure, no
  sockets), and the bounded HPACK collector against an unbounded decode.
  Campaign lanes follow [the fuzzing plan](fuzzing.md).
- **Hardening probe lane (#360).** The decisive probes (rapid reset,
  control-frame floods, HPACK bomb, stalled bodies, idle sockets, the
  HTTP/1 head flood) become a non-gating `async:hardening` task with the
  measurement rules #360 lists, run per engine. It is a flip gate (D8), not a
  CI gate. Phase 0 defines the probe contract (what each probe reports), so
  the upstream engine's results exist before the owned engine is compared
  with them.

### D8. Migration

**Order of work.** Phases 0 to 5 cover the server role, then phases 6 to 8
the client. See [phases](#phases).

**CI cost while both engines run.** Measured on the 2026-12-17 `main` run
[50039623557](https://github.com/jimeh/connectrpc-ruby/actions/runs/50039623557):
the eight Async and Falcon spec and interop jobs took 46 runner-minutes
(Async specs 12 and 14, Falcon specs 7 and 5, each interop job 2). An `engine`
matrix dimension on `async_specs`, `async_interop`, `falcon_specs` and
`falcon_interop` adds about 46 runner-minutes to every run that selects them.
Two more jobs run HTTP/2 hosts and need owned-engine evidence too:
`browser_grpc_web`, which runs the Web conformance inventories
(`async:conformance:web`, `falcon:conformance:web`), and `health`, which runs
the grpc-go health interop; their durations were not measured for this plan.
Wall time stays the same only while enough runners are free to run the extra
jobs in parallel. Inferred: the owned lanes stay outside `CI result` until
phase 2 makes them pass, then become required. New jobs need their `CIScope::JOBS` mapping
(`spec/ci_scope_spec.rb` enforces it). The manual h2spec workflow gains the
same dimension.

The engine gem also needs its own job for its suite, on both Rubies.

#### Go/no-go gate for flipping the default

A role's default flips only when, on the same revision and both Rubies:

1. h2spec meets the target above.
2. Every Async and Falcon suite, conformance profile and Go interop job passes
   on the owned engine, in CI.
3. The hardening probe matrix passes under both configurations below, with
   the per-probe conditions in the table.
4. `async:soak`, `falcon:soak` and `bench:load-soak` pass with the owned
   engine and show no new retained tasks or edge-path errors.
5. **Throughput margin** (proposed, open question 6). The comparison runs the
   Async HTTP/2 groups only: `async-host` and `falcon-h2` from `phase2` for
   the server, and the `threaded` and `per-call` variants from `phase1` for
   the client, because both selectors also include implementations the
   engine does not touch (`bench/lib/matrix.rb:20-45, 267-272`). Each group
   is compared with its own TLS mode and variant, never pooled. Runs use
   `--rounds 5` on one machine with pinned CPUs, in counterbalanced order
   (upstream, owned, owned, upstream), on both Rubies. The owned engine's
   median calls/s must be at least 95% of the upstream engine's, and its CPU
   per call at most 105%: server CPU for the server gate, client CPU for the
   client gate. The budget is fixed. If the two upstream runs differ from each
   other by more than 5%, the run is inconclusive and is repeated, not
   widened. Memory: the `fleet` held-stream groups and the load soak's RSS
   stay within 10% of upstream. Requires a bench variant per engine.
6. No open review finding against the owned engine is classed as a bug.

The probe conditions are proposed and are confirmed from the upstream
engine's first `async:hardening` runs in phase 0a. Two configurations run:

- **Default:** every option at its default, `request_body_deadline` off.
- **Recommended:** the configuration the direct-exposure section of the
  READMEs will recommend: mTLS required, `request_body_deadline` set,
  `max_concurrent_streams` and `max_requests` sized to the deployment, several
  processes or Falcon workers.

| Probe | Pass condition |
| --- | --- |
| Rapid reset | The connection ends with GOAWAY `ENHANCE_YOUR_CALM` from the early-reset or induced-error budget. A sibling connection's calls all succeed, with p99 latency, read after the body, within 2× its unloaded p99. Peak RSS stays within 100 MB of the idle process |
| Control-frame floods (PING, SETTINGS, PRIORITY, WINDOW_UPDATE, empty DATA) | The sibling condition above holds. PING floods end with `too_many_pings` or the full-queue failure; empty DATA ends with `too_many_data_frames`; the rest are survived without unbounded queues |
| HPACK bomb | The stream is refused over the field list limit; the connection stays usable (a later request on it succeeds); the sibling condition holds |
| Stalled bodies | Default: the documented exposure stays, admission slots fill, the sibling gets refusals rather than hangs, and RSS stays bounded. Recommended: slots are released within `request_body_deadline` and the sibling is served afterwards |
| Idle sockets | Connections close at `handshake_timeout` or `idle_timeout`; occupancy up to `max_connections` during the handshake window stays a documented limit |
| HTTP/1 head flood (Falcon) | 431 and close at 1 MiB (#355); worker RSS stays bounded |

**The flip.** A minor release (a wire-default change under
[compatibility](../support.md#compatibility-and-package-versions)) makes
`owned` the server default, with an `docs/upgrading.md` entry and
`CONNECTRPC_ASYNC_H2_ENGINE=upstream` as a one-release escape hatch.

**Deleting the old engine.** The next minor release deletes the server half of
the upstream engine: `RequestStream`, `ServerConnection`, `ResponseOutput`,
`HeadBody`, the server rows of the contract and their "worked around"
examples. The shared modules stay until the client role flips. Whether the
deletion waits a release is open question 7.

**The client role** repeats prototype, parity, gate, flip and delete. After
its deletion, async-http is used only for HTTP/1 and its protocol selector,
and protocol-http2 only for frames.

### D9. A standalone engine gem

The engine is proposed as its own gem under `gems/`, with its own bundle,
tasks, coverage and CI job like the other packages here, and usable without
ConnectRPC. The reason is reliability: a package that cannot see RPC code has
to get its behaviour from RFC 9113, and can be tested against other HTTP/2
implementations directly. Use by others is a benefit, not a requirement that
drives scope.

**Boundary.**

- **Dependencies:** async, io-stream, protocol-http2 (frames and `Framer`) and
  protocol-hpack. No ConnectRPC gem, async-http, Rack or protobuf.
  connectrpc-async depends on the engine, never the reverse.
- **Interface:** it takes a connected IO, a role, settings, limits and a
  parent task. Streams expose header fields, bytes, trailers, flow-control
  consumption, reset and the outcome record. Accepting or refusing a stream,
  connection failure, reset and completion are callbacks or events.
- **Not in the interface:** `grpc?`, `exchange=`, admission, `Resource`,
  deadlines in RPC terms, Rack hooks, and `Protocol::HTTP` objects. These
  belong to the `Owned` adapter in connectrpc-async.
- **Enforcement:** a spec loads the gem in its own bundle and fails if a
  ConnectRPC or async-http constant is defined. A second check rejects
  references to RPC, gRPC or Rack names in its `lib/`.

**Compliance and scope.** RFC 9113 requirements are implemented whether or
not an RPC client uses them. Optional features are added when this project
needs them. Where the RFC allows a choice, the engine takes the one that is
safest for any HTTP/2 peer, not the one that suits gRPC. Hardening can be
stricter than the RFC asks, as a configurable limit.

**Releases.** The gem can stay unreleased until the server flip, with the
`owned` selector available only in the repository. It must be published no
later than the first connectrpc-async release that depends on it, and its
README marks the API as unstable for 0.x. `scripts/release_train.rb:21`
derives paths from a `connectrpc-` prefix and one shared version, so a
neutral name needs release tooling changes.

**Alternative.** Keep the engine in connectrpc-async under its own namespace
with the same enforced boundary, and extract it later. That saves the package,
signature and release work now, but gives a weaker boundary and no independent
use. The boundary matters more than the packaging, so either choice keeps the
rest of this plan unchanged.

## Phases

Each phase is one PR the coordinator can hand to a worker. Line estimates are
inferred unless marked measured. Phases 0a, 0b and 1b start after #352,
#353, #354 and #356 merge, because each of those edits `connection.rb`.
Phase 1a has no sockets and can start earlier.

### Phase 0a: observation and specs on the seam

- **Scope:** the spec-only seam probes and the observation hooks the load
  soak needs; move server specs off instance variables, engine stubs, direct
  engine construction and engine subclasses onto them; the engine assertion
  each dual-engine spec makes; inventory the `Protocol::HTTP::Request`
  methods protocol-rack and Falcon call; define the `async:hardening` probe
  contract and record the upstream engine's first results. No library
  behaviour change.
- **Evidence:** `async:verify`, `falcon:verify`, `bench:load-soak` controls
  replay on the moved hooks.
- **Size:** about 100 lines of library hooks plus spec edits across the
  roughly 40 files in [specs below the seam](#specs-that-reach-below-the-seam)
  (inferred).

### Phase 0b: the seam and the `Upstream` adapter

- **Scope:** the selector (`upstream` only), the seam objects of D1 and the
  `Upstream` adapter; route `ServerSession`, `ServerUpkeep`, `Resource`,
  `Application`, `Ingress` and Falcon's `RackGuard` through the seam. No
  behaviour change.
- **Evidence:** `async:verify`, `falcon:verify`, `rbs:check` (private
  inventory changes only), a diff of `typecheck/surface.json` limited to the
  seam.
- **Size:** 150 to 300 lines. Basis (inferred): the D1 server table has
  about 40 seam methods; the adapter delegates each in 3 to 6 lines, plus the
  selector and the retirement views.
- **Unblocks:** phase 1a, and lets #357 and #359 be written against the seam.

### Phase 1a: transition model and frame contracts

- **Scope:** the engine gem's skeleton (bundle, tasks, CI job, boundary
  checks; D9) and, in it, the D3 connection and stream state machine and
  outcome record as pure code with no sockets; frame dispatch by class, including PRIORITY
  parsing, the stream 0 rules and WINDOW_UPDATE validation; the closed-stream
  memory; the frame and HPACK contract rows for `Framer` and protocol-hpack.
- **Evidence:** the frame-sequence property test against a reference model of
  the D3 tables, the bounded HPACK collector property, and unit specs for
  every row of the RFC mapping; the boundary checks.
- **Size:** 500 to 700 lines plus package files. Basis (inferred): protocol-http2's `stream.rb`
  is 470 measured lines and its `connection.rb` 673; the model replaces most
  of the first and the frame dispatch of the second, and adds the outcome
  record.

### Phase 1b: server prototype on h2c and TLS

- **Scope:** the owned connection for the server role on h2c and TLS: the
  reader with the scheduling checkpoint, the write path under the guard with
  the D3 commit points, the control writer, static receive windows with
  consumption-bounded ingress, HPACK with #354's collector and #356's
  validator, the `content-length` check, GOAWAY on errors, and the `Owned`
  adapter that dispatches through the seam. Out of scope: BDP growth, drains, keepalive, the Rack fallback's
  delivery order, retirement beyond abort, the timers.
- **Evidence:** h2spec against the gem's echo server, and its `x/net/http2`
  client peer; h2spec on Async h2c and TLS with the owned engine meets the
  [target](#h2spec-target), with the open questions' cases listed as expected
  results; these specs pass on the owned engine: `unary_spec.rb`,
  `streaming_spec.rb`, `connect_reset_spec.rb`, `grpc_frames_spec.rb`,
  `ingress_spec.rb`, `hosted_ingress_spec.rb` (including the #156
  shared-credit example in `support/response_credit_examples.rb`),
  `receive_window_spec.rb` with dynamic windows off,
  `connection_credit_spec.rb`, and the peer reset and output stop cases of
  `server_data_credit_spec.rb:79`; a non-gating CI lane.
- **Size:** 850 to 1,300 lines, of which 150 to 300 are the adapter (about
  the size of phase 0b's). Basis for the rest (inferred): async-http's HTTP/2 layer
  is 1,301 measured lines, of which the client-only `client.rb` and
  `response.rb` are 349, and today's server classes in `connection.rb` are
  511 measured lines.
- **Unblocks:** phase 2. If the prototype cannot meet the h2spec target or
  the spec list, stop and report before phase 2.

### Phase 2: server parity

- **Scope:** BDP receive windows, two-phase drains, `ServerKeepalive`
  enforcement, the full retirement seam, `request_body_timeout`,
  `response_body_timeout`, HEAD, gRPC trailers and gRPC-Web, the Rack fallback
  delivery order, connection observations, Falcon. May split into 2a (windows,
  keepalive, drains) and 2b (delivery, retirement, timeouts).
- **Evidence:** the full Async and Falcon suites, including the #350 timer
  cases (`server_data_credit_spec.rb:139, 159`) and the retirement case of
  `:79`, conformance and Go interop on both engines in CI; the owned lanes
  become required.
- **Size:** 800 to 1,300 lines on top of phase 1.
- **Unblocks:** phase 3.

### Phase 3: hardening on the owned engine

- **Scope:** #359's budgets, with the early-reset counter's definition and
  limit settled from its burst and delayed-dispatch specs; #357's deadline;
  the empty and small DATA budgets; the `async:hardening` probe lane (#360)
  run on both engines.
- **Evidence:** the probe matrix under both gate configurations, on both
  Rubies, Async and a two-worker Falcon; a trip spec and a near-limit
  legitimate-traffic spec per budget.
- **Size:** 300 to 500 lines plus the probe lane.
- **Unblocks:** the gate.

### Phase 4: go/no-go and the server flip

- **Scope:** run the gate, record its evidence in the PR, flip the server
  default, `docs/upgrading.md`, the README engine sections, the
  direct-exposure statement (#360).
- **Evidence:** the gate's six items.
- **Unblocks:** phase 5 and the client work.

### Phase 5: delete the server half of the upstream engine

- **Scope:** delete the server classes, contract rows and examples named in
  D8, and the owned/upstream CI dimension for the server.
- **Evidence:** suites green; contract rows down by the server rows.
- **Size:** removes the 511 measured lines of server classes in
  `connection.rb` plus the server-only parts of the shared modules (inferred:
  about 200 more).

### Phase 6: client prototype and parity

- **Scope:** the client role on the owned core, writing down the client seam
  against #352's merged outcome model; `Transport`, `ThreadedTransport`,
  `PerCallTransport` and `ConnectionManager`; a client reader scheduling
  checkpoint (the follow-up #353 leaves); client field list limits against a
  hostile server. May split into prototype and parity like phases 1 and 2.
- **Evidence:** the gem's client role against an `x/net/http2` server;
  client specs, `async:conformance:threaded` and `:per-call`,
  Go interop, the #327 to #339 and #352 regression specs on both engines.
- **Size:** 900 to 1,500 lines, of which 100 to 200 are the client adapter.
  Basis for the rest (inferred): today's client classes in
  `connection.rb` (`ClientOutput`, `ResponseStream`, `ClientConnection`) are
  502 measured lines over 349 measured lines of async-http client code, and
  #352 reshapes them with a net 29 more lines in `connection.rb`; the client
  also needs its control writer instance, id exhaustion and the
  `ConnectionManager` view.

### Phase 7: client go/no-go and flip

The gate for the client role, using the `threaded` and `per-call` groups of
`phase1` and client CPU for the throughput margin.

### Phase 8: delete the upstream engine

- **Scope:** delete the remaining shared modules' upstream code, the
  async-http and protocol-http2 contract rows, the selector and the engine CI
  dimension; update the study's comparison and `docs/design.md`.
- **Evidence:** contract rows reduced to the 15 that do not concern HTTP/2
  (14 async `List`, 1 io-stream) plus the new frame and HPACK rows.

### Size overall

Inferred: the server ranges of phases 0a to 3 add up to 2,700 to 4,200
lines, and the client's to 900 to 1,500, about 3,600 to 5,700 in all
including both adapters. Against that, phases 5 and 8 delete 1,955 measured
lines of `connection.rb` outside `Resource`, and the package stops using
2,853 measured upstream lines. The study's 2,000 to 3,500 covered a first implementation of both roles without the hardening set
and was called optimistic for parity; this range adds parity and hardening.

## Returning to upstream

The project returns to an upstream HTTP/2 layer only if all of these hold:

1. protocol-http2 decides send transitions before handoff (fixes for #38 and
   #43 released), and async-http's output writes END_STREAM before it closes a
   body.
2. Upstream has merged and released HTTP/2 fixes from outside contributors
   within a few weeks, more than once, so reports get answers.
3. Upstream offers the hardening set, or hooks for it that are public API:
   field list limits during decode, a reader scheduling checkpoint, reset
   budgets, §8 request validation and closed-stream handling.
4. Consumption-bounded ingress and our credit policies (stream credit on
   consumption, connection credit on receipt at a quarter window, BDP growth)
   are possible without overriding private methods.
5. The upstream stack passes the h2spec target and the hardening probe matrix
   through the seam.

**Cost of a return.** The seam makes a return an engine implementation, not a
rewrite: `ServerSession`, `ServerUpkeep`, `Resource`, `Ingress`, the
application and the seam-level specs stay. What has to be rebuilt is an
`Upstream` adapter over the new upstream release, of the size of phase 0b's
adapter plus whatever compensations the new release still needs. Today those
compensations are the 990 shared and 965 role-specific lines of
`connection.rb` (measured); criteria 1 to 4 are what would make them
unnecessary. The deleted adapter stays recoverable from the phase 5 and phase
8 commits.

## Risks

- **Ownership.** Every HTTP/2 state and hardening bug is the project's from
  phase 4 on. Upstream protocol-http2 fixes stop reaching the engine; the
  project watches protocol-http2's changelog, h2 and nghttp2 advisories and
  new HTTP/2 CVEs instead.
- **Exposure window.** #357 and #359 wait for the owned engine (decision 2),
  so the current stack keeps the slow-body slot exhaustion and the post-#353
  rapid-reset CPU cost until the server flip. The interim mitigation is the
  deployment advice #360 documents (mTLS, lower `max_concurrent_streams`,
  several processes).
- **Parity drift.** Behaviour the specs do not pin can change silently. The
  phase 0a spec move and running every suite on both engines limit that, and
  the gate needs the full matrix.
- **Estimates.** The size ranges are inferences; the phase 1b stop point exists
  so the prototype tests them early.
- **Two engines in CI** cost about 46 extra runner-minutes per affected run
  until phases 5 and 8.
- **async-http moving.** async-http now requires io-stream 0.15 on its main
  branch. The upstream engine stays patch-pinned, so a new async-http release
  does not reach it, but it can block other dependency updates until phase 8.
- **Frame-layer coupling remains.** protocol-http2's frame classes and
  protocol-hpack stay dependencies; a bug there still needs an upstream fix or
  a local frame class.

- **A public gem to support.** Independent use brings requests and reports
  beyond this project's needs. The unstable 0.x API and the non-goals limit
  that, but do not remove it.

## Second opinion

An independent reviewer (Codex, `gpt-6.3-astra`, high reasoning effort, run
read-only as a T3 Code child task on 2026-12-19) read the draft of this plan
and the study addendum against `8cc2d3b`. Its brief held Jim's decisions, the
requirements and the evidence (the hardening report and probes, the issues,
#352's diff, RFC 9113, the installed gems and h2's source), not this plan's
conclusions. Its verdict was "revise". Each factual correction below was
checked against the source it cites before being adopted.

Adopted:

- **Outcome model.** The draft's "first terminal fact decides" could not
  express #352's retained gRPC reset handler, its preserved HEADERS evidence
  or the server's split between committing END_STREAM, delivery and
  admission. D3 rule 3 now keeps six facts with explicit precedence and a
  lifetime past table removal.
- **Closed streams.** The draft answered HEADERS on a peer-closed stream
  with a stream error, which §5.1 does not offer, and treated a count-bounded
  memory as if eviction proved the peer saw a reset. The RFC rows now use
  minimal processing for HEADERS and for every unclassifiable id, keep
  `5.1/9,12` as justified exceptions (open question 10) and cover late
  WINDOW_UPDATE and RST_STREAM.
- **The reset budget.** h2's 20 is a gauge of reset streams still queued,
  which never rises when reset streams leave the queue at once. D5 now
  proposes a defined counter and leaves its limit to #359's specs (open
  question 8).
- **Phase gating.** The draft's prototype had to pass h2spec cases that
  phase 3 implemented, and #350 timer cases that phase 2 introduced. Basic
  state and frame validation and the `content-length` check moved into
  phase 1, which split into 1a and 1b with named spec files; phase 0 split
  into 0a and 0b.
- **Queue versus commit.** The new subsection in D3 fixes which point each
  effect belongs to, the drain cutoff timing, the full-queue failure,
  GOAWAY cutoffs that only fall, GOAWAY received by the server and SETTINGS
  order.
- **Seam ownership.** Setup before upkeep and the reader after it, read-only
  retirement views, Falcon's `processing_cancellation` call and its 501
  upgrade spec, and the client's publish-before-write ordering.
- **Gate.** Default and recommended configurations, per-probe conditions,
  a table of limits outside the engine, the Web conformance and health jobs
  in the CI estimate, and a benchmark comparison by matching variant and
  TLS mode with client CPU for the client gate.
- **Facts.** 14, not 16, header validation failures, with 2 `content-length`
  failures #356 leaves out (also corrected in the study's addendum); the
  zero WINDOW_UPDATE finding retracted; `next_stream_id` exhaustion; h2's
  small-frame budget, reset memory and empty-DATA allowance; padding checked
  in `unpack`; the HPACK keyword names; the `~> 0.29.2` requirement; the
  three body-close orders; measured versus inferred CONTINUATION stall
  outcomes; `mise run h2spec` per Ruby and `--rounds 5`; the upstream h2spec
  baseline moving after #356; the Async README's "HTTP/2 rows"; the server
  size ranges' sum.

Judgement calls, with both positions:

- **Benchmark drift.** The draft widened the throughput budget to the
  spread between the two upstream runs when that spread exceeded 5%, after
  the [benchmark plan](benchmarks.md)'s rule that budgets come from observed
  variation. The reviewer held that a widening budget lets a noisy machine
  hide a regression, and that drifted runs should be marked inconclusive and
  repeated. The plan adopts the reviewer's position; the cost is that a
  noisy machine can block the gate until a quieter run exists.
- **Skipped versus forgotten ids.** The reviewer asked the plan to
  distinguish skipped stream ids where necessary. The plan does not: every
  id the closed memory cannot classify gets minimal processing, which never
  fails a connection wrongly but answers late frames on skipped ids with
  silence instead of an error. Distinguishing them would need per-id history
  for the connection's life. Jim can overrule this with open question 10.

Not checked by the reviewer: upstream GitHub activity and CI timings, which
this plan's author gathered, and protocol-rack's installed method inventory,
because the Falcon bundle was not installed; phase 0a takes that inventory.
Decision 4 and D9 were added after the review, so the reviewer did not see
them.

## Open questions for Jim

1. **Selector mechanism.** An environment variable read once per process
   (recommended: no public API, works for specs, CI and bench) or a private
   constructor option?
2. **h2spec `5.3.1/1–2`.** Keep them as justified RFC 9113 exceptions
   (recommended: the self-dependency check belongs to the deprecated RFC 7540
   priority scheme) or implement the check for a full pass?
3. **Empty and small DATA budgets.** Adopt h2's semantics exactly: the
   per-stream allowance, 100 empty frames and the small-frame budget
   (recommended, once long-lived streaming, a multiplexed client and the Go
   and connect-es peers pass near it), or rely on the scheduling checkpoint
   alone?
4. **Stalled header blocks.** Bound the time from a HEADERS frame to its last
   CONTINUATION (recommended: reuse `request_body_timeout`'s 60 s), or leave it
   to keepalive as today?
5. **Locally reset stream memory.** Count-bounded only (recommended, per the
   RFC's advice against timers), or h2's count plus 5 s?
6. **Throughput margin.** A fixed 5% on calls/s and CPU per call and 10% on
   memory, with drifted runs repeated rather than the budget widened, as
   proposed?
7. **Deleting the old engine.** One minor release after the flip with
   `upstream` as an escape hatch (recommended), or in the flip release?
8. **Early-reset accounting.** Use the net early-reset counter D5 proposes,
   with a limit above twice the stream limit set from #359's burst and
   delayed-dispatch specs (recommended), or a per-interval rate? h2's 20
   does not transfer, because it is a queue gauge.
9. **Upstream.** Offer the owned engine's findings (validation, budgets) to
   socketry as issues under #92 once phase 3 lands, with your go-ahead per
   ask?
10. **HEADERS on a stream the peer closed.** Decode and drop them (minimal
    processing, recommended: it never fails a connection for a frame that
    may have been in flight), or answer with a connection `STREAM_CLOSED`
    error while the id is remembered, which passes h2spec `5.1/9,12`?
11. **Engine packaging.** A separate gem from phase 1a (recommended: its own
    bundle enforces the boundary) or a namespace inside connectrpc-async,
    extracted later? For a gem: its name (a neutral one fits independent use
    better than `connectrpc-http2`), and whether it shares this repository's
    version or has its own.

## Sources

- Repository at `8cc2d3b`: `gems/connectrpc-async/lib/connectrpc/async/`
  (`connection.rb`, `server_session.rb`, `server_upkeep.rb`,
  `upstream_contract.rb`, `application.rb`, `transport.rb`,
  `stream_exchange.rb`, `connection_manager.rb`, `keepalive_monitor.rb`,
  `ingress.rb`), `gems/connectrpc-falcon/lib/connectrpc/falcon/server.rb`,
  `scripts/h2spec/baseline.json`, `.github/workflows/ci.yml`,
  [development](../development.md), [design](../design.md),
  [support](../support.md), the [study](../research/http2-architecture-study.md).
- PR #352 at `1495775d` (description and diff), and #343.
- Issues #19, #156, #351, #353, #354, #355, #356, #357, #358, #359, #360, #21.
- The local hardening investigation (report and probes) the issues above
  summarize; its decisive probes become #360's lane.
- protocol-http2 0.29.2, protocol-hpack 1.5.1 and async-http 0.105.0 as
  installed by `mise run async:setup`; h2 0.4.21 from the cargo registry
  (`proto/mod.rs`, `proto/streams/streams.rs`, `proto/streams/counts.rs`,
  `proto/connection.rs`, `codec/framed_read.rs`).
- socketry/protocol-http2 [#38](https://github.com/socketry/protocol-http2/issues/38),
  [#42](https://github.com/socketry/protocol-http2/pull/42),
  [#43](https://github.com/socketry/protocol-http2/issues/43);
  socketry/async-http [#257](https://github.com/socketry/async-http/pull/257),
  [#258](https://github.com/socketry/async-http/pull/258), commit history to
  2026-12-19.
- [RFC 9113](https://www.rfc-editor.org/rfc/rfc9113.html) §§5.1, 5.4, 6, 8.1,
  10.5, and [summerwind/h2spec 2.6.0](https://github.com/summerwind/h2spec/releases/tag/v2.6.0).
