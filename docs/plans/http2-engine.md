# Plan: an owned HTTP/2 engine for connectrpc-async

Status: plan. Jim decided on 2026-12-19 to build option (d1) of the [HTTP/2
architecture
study](../research/http2-architecture-study.md#revisit-on-2026-12-19): an
HTTP/2 connection and stream layer owned by this project, on protocol-http2's
frames and `Framer` and on protocol-hpack, server role first. Base: `8cc2d3b`.
The plan merged as #367. Each phase below ships as its own PR or PRs. File and
line references are to `8cc2d3b` unless they name another revision, so "today"
in the tables below predates #352 (`e97c34c`), #356's fix in PR #366
(`1f5eaee`), #354's fix in PR #369 (`2f09b26`) and #353's fix in PR #368
(`e7b87b2`) except where a row names them. The plan was checked by an independent reviewer; see [Second
opinion](#second-opinion).

Throughout, **measured** means read from the repository, the installed gems or
a CI run, and **inferred** means an estimate whose basis is stated next to it.

## Why now

The study's 2026-12-17 decision held (d1) in reserve until the in-place
adapter failed to contain recurring state defects, a prototype established
parity, and the project accepted ongoing HTTP/2 hardening ownership. Jim
revisited it on 2026-12-19:

- **Hardening ownership is no longer optional.** The Async `Host` and Falcon
  must be safe to expose directly: TLS or mTLS terminates in the connectrpc
  server, and any proxy does TCP passthrough only. A local hardening
  investigation found the stack unsafe for that (one connection's frame flood
  stops every connection in the process, an HPACK bomb stalls the reactor for
  seconds, a few stalled bodies hold every admission slot). The fixes, tracked
  in #353 to #360, are connection and stream policy that the project builds
  itself, today by hooking async-http and protocol-http2 internals.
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
  validation (`8.1.2/1`, `8.1.2.1/1–4`, `8.1.2.2/1–2`, `8.1.2.3/1–7`). PR #366
  fixed those and `5.1.1/2` on the current stack, which leaves 10. Two are
  `content-length` checks (`8.1.2.6/1–2`). The other nine of the 25 are stream
  state (`5.1/8,11`, `5.1.1/2`, `6.3/1–2`, and the RFC 7540 expectations `5.1/9,12`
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
   (reset budget) and #357 (body deadline) wait for the owned engine. #357 has
   since been built for both engines: `ServerSession` owns its timer, and
   today's engine needed no change of its connection or stream state. #353
   (reader fairness) and #352 (client consolidation) finish on the current
   stack. All four have merged: #352 (`e97c34c`), #356's fix (PR #366,
   `1f5eaee`), #354's fix (PR #369, `2f09b26`) and #353's fix (PR #368,
   `e7b87b2`).
3. **Keep the way back open.** A narrow engine seam that today's async-http
   path also implements; protocol-http2's frames and `Framer` and
   protocol-hpack used only through their public API; written criteria for
   returning to upstream. After the default flips, delete the old engine
   rather than keep two long-term.
4. **Generic and spec-compliant** (added on 2026-12-19, after the second
   opinion). The engine's scope comes from this project's requirements, but it
   is a general HTTP/2 implementation, not hard-coupled to Connect RPC or
   gRPC. It ships as its own independently usable gem, `connectrpc-http2`.
   [D9](#d9-a-standalone-engine-gem) turns this into a boundary, and
   [D10](#d10-gem-versions) covers how the gems are versioned.
5. **Gem versions** (2026-12-19). The twelve existing gems stay on one
   version, and only `connectrpc-http2` is versioned separately. This is
   [D10](#d10-gem-versions)'s option B.
6. **Frames on streams the peer closed** (2026-12-19). They end the
   connection, as the [closed-stream table](#frames-on-closed-streams) sets
   out, instead of being dropped. Amended the same day: on the server, DATA
   after the client's own reset resets only that stream, once, and the connection
   stays open. HEADERS there still end it. For the client, decision 7 leads to
   other rules.
7. **Specifications first, with Go's concessions** (2026-12-19). Follow the
   RFCs. Where the Go implementations (net/http and grpc-go) make a concession,
   make a similar one and document it here, so that the engine stays compatible
   with the reference implementations of Connect and gRPC. The
   [closed-stream table](#frames-on-closed-streams) applies this in two more
   places than decision 6 names. On 2026-12-21 Jim applied it to content that
   ends short of its `content-length` (see
   [the message model](#the-http-message-on-a-stream)).

## Goals

- **One HTTP/2 connection and stream layer the project owns,** in Ruby on
  async, for both roles. Every stream state transition is decided by code in
  this repository, before the frame that causes it is handed to the socket.
- **A general HTTP/2 engine.** RFC 9113 decides its behaviour, and it knows
  nothing about Connect, gRPC, Rack or this project's hosts. Our requirements
  decide which optional features it has and in what order they are built.
- **Direct exposure.** The Async `Host` and Falcon meet the hardening policy
  set below with parity-first defaults, and pass the hardening probe matrix in
  a documented recommended configuration.
- **Conformance.** h2spec passes on every server target, or each remaining
  case has a written RFC 9113 justification.
- **No change for applications.** The public API, the extension SPI, the wire
  defaults in the [supported 0.x contract](../support.md) and the
  `Protocol::HTTP` objects the Rack fallback and Falcon middleware receive stay
  as they are, except the hardening defaults that #353 to #360 introduce.
- **Fewer upstream internals.** The 49 async-http and protocol-http2 rows of
  the [upstream
  contract](../../gems/connectrpc-async/lib/connectrpc/async/upstream_contract.rb)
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
  `table_size:`; the compressor and decompressor take `table_size_limit:`.)
  #354's collector is built on that `<<` call, which is behaviour rather than
  documented API. PR #369 therefore made protocol-hpack a direct dependency
  (`>= 1.5.1, < 2`) with contract rows and specs, but no patch pin.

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
objects. [D1](#what-middleware-calls-on-our-objects) lists the methods that
protocol-rack 0.23.1 and Falcon 0.57 call on them. Falcon's
`upgrade_spec.rb:132-142`
expects a 501 for `upgrade` fields, `:protocol` and extended CONNECT over
HTTP/2. PR #366 settled how that fits with header validation, and the owned
engine keeps its result: a request with a connection-specific field such as
`upgrade`, or a GET with `:protocol`, is reset with `PROTOCOL_ERROR` before
dispatch, and extended CONNECT still reaches Falcon's 501.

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
phase 0b moves to the seam. The instance-variable count understates the work.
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
  bytes (`proto/connection.rs:98-107`). A frame under 256 bytes costs its
  shortfall, a frame over 256 refills by the excess, and a small frame's cost
  returns when the application takes it out of the buffer
  (`counts.rs:124-147`). Empty non-final DATA has its own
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

The seam is the set of calls in [the seam today](#the-seam-today), which
describes the code before phase 0c, reduced to named methods on two internal
objects, an engine connection and an engine stream, plus a factory. Every
consumer calls only these. Both engines implement them: `Upstream`, which is
today's `ServerConnection` and `ClientConnection` themselves, without a wrapper
object, and `Owned`, a thin adapter over the engine gem in
[D9](#d9-a-standalone-engine-gem). The RPC-specific parts, such as
`exchange=`, belong to the adapter, and the engine below it does not have them.
Nothing in the seam is public API or SPI; it
lives under `ConnectRPC::Async::Internal` and its signatures follow the
private inventory rules in [RBS guidance](../rbs.md). The comment on
`Internal::H2` (`lib/connectrpc/async/h2.rb`) is the contract an engine
implements.

Server side, as phase 0c built it. The last column is the
[D9](#api-the-d1-seam-on-it) call, or the adapter's own work:

| Seam method | Used by | `Owned` |
| --- | --- | --- |
| `H2.server(io, resource:, admission:, stream_limit:, max_header_list_size:, windows:, clock:, control_timeout:, write_timeout:)` | `ServerSession#setup_connection` | `ServerConnection.new` with `Settings`, `Limits` and callbacks |
| `setup` | same, bounded by `handshake_timeout` | `handshake` |
| `start_control(parent)` | `ServerUpkeep#start`, before its timers | Starts the adapter's work task, which runs what callbacks defer; queued frames wait for `start` |
| `start_reading` | `ServerSession#serve`, after `keep_up` | `start`, and the adapter's reader task, which waits for the connection's end and decides what it means for the resource |
| `each { \|request\| ... }` returning a response or `H2::REFUSAL` | same | `accept`, with a task per stream; `REFUSAL` resets with CANCEL, as an accepted stream cannot be refused with REFUSED_STREAM |
| `goaway_notice(debug)`, `queue_ping(payload)`, `goaway(debug, code:)`, each returning a handle to wait on | `ServerUpkeep` | `goaway_notice`, `ping`, then `goaway`, or `abort` for a code other than `NO_ERROR`; the handle is a promise that a transient task resolves with `flush` |
| `send_ping(payload)`, both roles | `KeepaliveMonitor` | `ping`, `flush` |
| `open_streams?`, `busy?`, `writer_tasks`, both roles | `Resource`, `ServerUpkeep` | For `open_streams?`, whether any of the adapter's streams has its last frame unwritten, as `stream_count` falls when END_STREAM is committed; `stream_count`, `writers`, the adapter's output tasks, and the workers that close a response body |
| `open_stream_count`, both roles | Observers, probes and the soak | The number of those streams |
| `cancel_processing`, `output_tasks`, both roles | `Resource` | The adapter's, over streams whose cancellation or output task is still live, including ones the engine already removed |
| `engine_tasks`, both roles | `Resource` | `tasks`, whose children end with the connection too |
| `reader_task`, both roles | `Resource` | The adapter's reader task, which outlasts the engine's `reader` until the end is decided, as today's reader does |
| `final_goaway`, `goaway_received?`, both roles | `Resource` | `goaway` and `flush`; `goaway_received` |
| `defer_close=`, `close!`, `finish_close(error)`, `read_budget`, both roles | `Resource` | `stop(error)` for `close!`, `close` for `finish_close`; `read_budget` gives the engine's `READ_BATCH` and `READ_SLICE`; the rest is the adapter's |
| `engine`, `resource`, `retiring?`, both roles | Spec probe, admission, `Application` | The adapter's |
| Stream: `connection`, `closed?`, `declared_length`, `exchange=`, `bound_input`, `bound_output`, `processing_cancellation`, `detach_cancellation`, `dispatch_finished?`, and the marker module `H2::ServerStream` | `ServerSession`, `Application`, `Internal.headers`, `RackGuard` | `read(timeout:)`, `write(timeout:)`, `on_close`, `on_reset`, and the adapter's. `Owned::Stream#id` too, which only the spec probe and `server_data_credit_spec.rb` read |
| Stream: `reclaim_input`, `finish_input`, `input_stalled` | `Ingress`; on `Owned`, its own request body | `read`, `close_read`, `reset`; see below |
| Request: `stream`, `interim_response` | `ServerSession`, `Application`, `RackGuard` | The adapter's; `write_headers` with an interim head |

Owned request bodies are `Owned::Input`, which reads from the engine stream
on demand, not `Ingress`. The engine's buffer already holds the stream's
credit until the application reads, as `Ingress` does on upstream, so feeding
`Ingress` from it would buffer every byte twice, and a task that pumped the
engine into `Ingress` would return credit before the application consumed it
([D4](#d4-flow-control-and-write-scheduling)). `Owned::Stream` keeps
`reclaim_input` (nothing to do), `finish_input` and `input_stalled`, so the
seam's names hold on both engines.

What an engine calls back:

| Callback | On | From `Owned` |
| --- | --- | --- |
| `reserve_admission`, `refuse_admission`, `complete_admission` | `ServerSession` | `admit`; `on_close` and `wait.reset_written?`; the end of a dispatch task |
| `stream_written`, `answers_pings?`, then for a PING `ping_violation?`, the ACK and `violate` | `ServerUpkeep` | `Observer#stream_writing`, `#ping_received` |
| `stream_opened`, `frame_read`, `ping_acknowledged`, `changed` | `Resource` | `Observer#stream_opened`, `#frame_received`, `#ping_acknowledged`, `#capacity_changed` and `#goaway_received` |
| `track`, `maintain`, `abort`, `outlives_peer?`, `peer_departed!`, and its retirement state | `Resource` | Dispatch tasks, `tasks`, `Observer#ended` |
| `finished?`, `raw_failed?` | `Resource` | The adapter's `retiring?`, as upstream's reads them. Phase 1b part 2 made `raw_failed?` public for it |
| `Internal::EngineObserver` | The load soak | The same seven points (phase 0b). The server's two, `reset_received` and `credit_wait`, come from `Observer#reset_received` and `#credit_waiting` |

The first version of these tables differed where the code showed it was wrong:

- The factory takes the whole configuration and `setup` takes nothing. D9 wants
  settings and limits at construction, and the keys of a SETTINGS hash are
  protocol-http2 constants.
- There is no `http2?` predicate. A connection from a hosting `http1:` callable
  need not have one, and async-http builds the request object, so a predicate
  there would need a subclass. The session asks whether the resource is an
  `Internal::Resource`, and `Application` tests for the marker module, because
  it must ignore foreign streams of any shape.
- There is no `queue_control(frame)`, `reset(stream, code)` or
  `last_peer_stream_id`. The control writer, the write watchdog and the cutoff
  belong to the engine, so only the engine handles frames and stream resets, and
  the host names what it wants sent.
- `retirement_roots` stays in `Resource`, which orders the tasks.
  `processing_cancellations` became `cancel_processing`, because each listener's
  escape has to be kept apart. The host only asks `guard_waiting?` and
  `outputs_pending?` together, as `busy?`.

Client side (#352 merged as `e97c34c`): the same factory and retirement view,
plus opening a stream in two steps. `reserve_stream` returns a stream with no
id and writes nothing; `send_request(stream, request)` writes the head and may
yield. Today these are `create_response` and `write_request` under
`synchronize(dispatch: true)`. The rest is `read_response`, the stream's
outcome object (#352's `ClientOutcome`: `headers?`, `complete?`, `early?`,
`retryable?`, `error`), the gRPC field accessors, `output_task`,
`reset_in_cleanup`, and the `ConnectionManager` view (`closed?`,
`goaway_received?`, `maximum_concurrent_streams`, `reusable?`, `close`,
`send_ping`). Phase 6b writes it down. The two steps keep today's ordering:
the caller publishes the response object and marks a gRPC call on the reserved
stream before any write that can yield, so a reset or GOAWAY that arrives
during the head write finds the stream, and the guarded reroute boundary stays
where `transport.rb:178-214` puts it.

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
  body that fails closes before the stream is reset. A Rack streaming body is
  read like any other ([2b, part 2](#phases-2a-and-2b-server-parity)).
- **Specs talk to the seam.** A spec that needs engine internals asserts on
  seam state (stream state, outcome, window, queue depth) through a small
  spec-only probe, not on instance variables.

#### What middleware calls on our objects

Read from the installed sources of protocol-rack 0.23.1, Falcon 0.57.0,
protocol-http 0.72.1's `ContentEncoding` and async-http-cache 0.4.6, then
checked by recording the calls other gems made on HTTP/2 requests, request
bodies and Rack responses during the 151 examples of 12 Falcon spec files that
exercise the fallback, on Ruby 3.4.12.
The trace found no protocol-rack call that the sources did not show. The
`Owned` adapter has to support all of them:

| Object | Caller | Methods |
| --- | --- | --- |
| Request | protocol-rack, every fallback request | `path`, `authority`, `scheme`, `method`, `version`, `protocol`, `headers`, `body`, `head?`, `peer` (then `ip_address`), and `respond_to?(:hijack?)` with `hijack?` |
| Request | protocol-rack's `Rewindable` middleware, if an application adds it | `body=` |
| Request | `ContentEncoding` | `headers` |
| Request | async-http-cache, with Falcon's `cache: true` | `authority`, `method`, `path`, `headers` (including `set` and `delete`), `body`, `protocol`, `head?` |
| Request | Falcon's `Verbose`, `Redirect` and `Proxy`, which this package does not install | `method`, `path`, `version`, `headers`, `authority`, `authority=`, `scheme`, `remote_address` |
| Request | This project | `respond_to?(:stream)`, which is how `ServerSession`, `Application` and `RackGuard` tell HTTP/2 from HTTP/1, `stream.processing_cancellation`, `scheme=` and the readers above |
| Request body | protocol-rack's `Input` and adapter | `length`, `empty?`, `read`, `close(error)` and, when the application rewinds its input, `rewind`, which may return false |
| Response | The engine, replacing async-http's `send_response` | `status`, `headers` (`header`, then `trailer!` before the head is sent), `body`, `close` |

Three consequences for the adapter:

- The request itself reaches the application as `env["protocol.http.request"]`,
  so an application can call any public `Protocol::HTTP::Request` method. The
  adapter keeps building a subclass of it rather than an object with only the
  methods above.
- protocol-rack deletes `content-type` from the request's headers, so the
  adapter must pass headers that can be modified.
- `hijack?` must stay false for HTTP/2, and `peer` must answer for TLS and
  plain sockets.

### D2. The selector

`ConnectRPC::Async::Internal::H2.engine(role)` names the engine of `:client` or
`:server`, and `ServerSession` (and, from phase 6, `Transport` and
`ConnectionManager`) builds its connections with it. The selector reads
`CONNECTRPC_ASYNC_H2_ENGINE` once, when the gem is required: `upstream` (the
default until the flip) or `owned`. A name that no role has an engine for raises
`ArgumentError` from the require, as does any other value, the empty string
included. Since phase 1b, `owned` runs the server role on the engine gem and
the client role on `upstream`; before it, `owned` failed every run. A
warning is not enough: conformance, h2spec and the browser fixture send stderr
to a file, so a pass on upstream would look like a pass on the owned engine.
Once one role has an owned engine, the other uses `upstream`, and the tools
whose runs count as evidence have to report each role's engine. The bench
harness does, and refuses a run whose measured side uses another engine than the
requested one; the dual-engine specs fail on one. The variable is development
and CI tooling, documented in
[development](../development.md#http2-engine-probes-and-selections) like the
`CONNECTRPC_FUZZ_*` variables, and not part of the [supported
contract](../support.md#application-apis-extension-spis-and-internals). No
constructor option, so no public signature changes. A spec that needs another
value requires the gem in a fresh process.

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
   between reading a stream's state and changing it. It decodes the field block of
   HEADERS before that, [in pieces](#decoding-a-field-block). It never writes a frame
   itself. Replies it owes (SETTINGS ACK, PING ACK, RST_STREAM, WINDOW_UPDATE,
   GOAWAY) are decided by the reader and queued on the control writer. Their
   state effects apply at once, except those the
   [publication table](#queueing-committing-and-completing) defers. Today protocol-http2 writes the SETTINGS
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
   `connection.rb:1186-1252` at `e97c34c`) and today's server
   (`server_session.rb:608-629`):
   - Peer evidence outlives later local facts. Response HEADERS after a
     GOAWAY refusal veto a replay, and invalid or contradictory gRPC response
     HEADERS stay recorded instead of being masked by a later reset.
   - A peer reset that arrives before a GOAWAY decides the stream. A GOAWAY
     whose last id is below a stream refuses that stream in any state that is
     not closed, including one whose head is still being written. A later
     GOAWAY may lower the cutoff and refuse more streams.
   - A failed request head write overrides a provisional peer reset that
     arrived before response HEADERS, and makes the outcome
     `connection_lost`. One exception keeps today's supported retry: when a
     GOAWAY had already refused the stream, and our own retirement had not
     started, the refusal stands, because it proves the peer did not process
     the stream. A graceful GOAWAY that accepts the stream proves nothing, so
     a head write that fails after it is `connection_lost`.
   - When a GOAWAY leaves no stream but a head write is still running, the
     connection retires only after that write returns, within the caller's
     cleanup bound.
   - An early response (§8.1) is a normal end. The server may reset the
     request side with `NO_ERROR` after its END_STREAM, and the client keeps
     the response. Whether to stop an unfinished upload is the caller's
     choice; the Async adapter stops it, as today.
   - The engine records this evidence. Whether a call is sent again stays the
     adapter's decision, from the call's shape, its retry count and its
     deadline. A stream whose head was never written has no id, and the
     adapter can move it to another connection.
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

Each frame passes five points, and each effect belongs to one of them:

| Point | Where | Effects |
| --- | --- | --- |
| Reserve | A stream writer waits for the guard; a control frame takes a slot in the `ControlWriter` queue | None on the stream. A full control queue fails the connection at once, as `ControlWriter#write` does today (`server_upkeep.rb:74-86`) |
| Commit | Under the guard for stream writers; at enqueue or at publication for control frames, by family (below) | The stream transition and outcome facts are applied. From here every writer is refused the frames the new state forbids |
| Publish | Under the guard, just before encoding | The frame is checked again and dropped if obsolete; effects that must follow wire order are applied |
| Handoff | `Framer#write_frame`, then `flush` | Wire-visible once flushed. A raise fails the connection and records `write_failed` |
| Complete | The flush returns; the control writer resolves the frame's promise | Delivery facts (END_STREAM written) and drain progress |

Frames of one stream that are ready together, a head, a DATA frame and trailers,
pass commit, handoff and completion as one: see
[D4](#d4-flow-control-and-write-scheduling).

The control queue and the stream writers are two lines into one guard, so
queueing a control frame does not fix its place on the wire. Each family
therefore says what is decided when queued and what waits for publication, as
`ReceiveWindows` does today (`connection.rb:76-135, 250-282`):

| Frame | Decided when queued | At publication |
| --- | --- | --- |
| RST_STREAM | The stream is closed; its writers are refused | Dropped if the peer's own RST_STREAM arrived first (§6.4), unless it answers DATA that came after that reset; its completion still resolves |
| GOAWAY | The cutoff | Carries the lowest cutoff decided so far |
| SETTINGS ACK | The peer's values are processed in order. Window, frame size and concurrency limits apply at once, because the peer already accepts them | HPACK encoder size changes apply here, so the size update opens the first field block after the ACK. One ACK per SETTINGS frame, in order |
| Our SETTINGS | Nothing | Appended to the pending list, so ACKs match wire order. A larger receive window is accepted from here, because the peer may use it before its ACK reaches us; a smaller value binds the peer only after its ACK |
| WINDOW_UPDATE, stream | Nothing; credit is only marked due | The amount is taken and the local window raised. Dropped if the stream is closed or half-closed (remote) |
| WINDOW_UPDATE, connection | Credit is reserved and coalesced into one pending frame | The amount is taken |
| PING and PING ACK | Nothing | The send time is stamped |

The preface is the exception: `setup` reads the peer's first SETTINGS and
writes our SETTINGS and that ACK itself, before any other writer exists.

The engine also specifies:

- **Drain cutoffs.** `ServerUpkeep#run_drain` freezes the cutoff before it
  queues the final GOAWAY, after the PING ACK or its fallback
  (`server_upkeep.rb:538-559`). From that moment the owned engine refuses
  HEADERS above the cutoff with `REFUSED_STREAM`, even before the GOAWAY is
  written, and the client may retry them (§6.8). Streams at or below the
  cutoff keep running. A later GOAWAY, error or not, may keep or lower the
  last stream id but never raise it.
- **A full queue has no final GOAWAY.** When the control queue is full, the
  connection fails without a guaranteed error GOAWAY and its owner closes the
  socket, as today. Every other `failing` path queues its GOAWAY as the last
  control frame.
- **Stream limit.** Our own `MAX_CONCURRENT_STREAMS` is enforced before the
  peer's ACK, as today.
- **GOAWAY received by the server.** The server records it, keeps serving
  open streams and retires the connection when they finish. With NO_ERROR that
  is a clean end. Any other code becomes the connection's error once the
  connection ends without one of its own, however the peer closes it.
- **A queued frame keeps only what it needs.** A peer that does not read can
  have 1,024 control frames queued, so none refers to the frame, stream or
  header list that caused it. A reset keeps the stream's record and a window
  update its stream id. A SETTINGS ACK keeps at most two table sizes, the
  smallest and the last.

Connection states, and the actor that decides each transition:

| From | To | Decided by | When |
| --- | --- | --- | --- |
| `preface` | `open` | Reader | Server: valid client preface and first SETTINGS read. Client: first server SETTINGS read. A bad preface or a first frame other than SETTINGS is a connection `PROTOCOL_ERROR`. |
| `open` | `draining(cutoff)` | Upkeep (idle, age, `drain_tls`, session close) | When the final GOAWAY is queued: the cutoff is frozen as the highest stream id the peer opened at that moment. The two-phase drain (GOAWAY at 2^31-1, PING, then the cutoff) stays as `ServerUpkeep#run_drain` does it. |
| `open` | `goaway_received(last_id, code)` | Reader | Client: streams above `last_id` get outcome `refused`, retryable under the existing rules. Server: no new effect on open streams; the connection retires when they finish. |
| any | `failing(code)` | Reader on a connection error; control writer on a budget breach; upkeep on `too_many_pings`; the control queue when full | The GOAWAY with the error is the last frame queued, except when the queue is full, where the connection closes without one. |
| any | `closed` | The engine's shutdown operation ([D9](#d9-a-standalone-engine-gem)); in connectrpc-async only `Resource` calls it | After writers stop and the engine's tasks are joined. |

Stream states follow RFC 9113 §5.1. Push is disabled, so the reserved states
exist only to reject frames. Transitions:

| From | Event | To | Decided by |
| --- | --- | --- | --- |
| `idle` | HEADERS received (server) | `open`, or `half_closed_remote` with END_STREAM | Reader, once the id is valid and the block is decoded, before message validation, so a malformed head can be answered with a stream error (an idle stream cannot be reset) |
| `idle` | HEADERS committed (client) | `open`, or `half_closed_local` with END_STREAM | Writer, under the guard before handoff |
| `open` | END_STREAM committed | `half_closed_local` | Writer, before handoff |
| `open` | END_STREAM received | `half_closed_remote` | Reader |
| `half_closed_local` | END_STREAM received | `closed(complete)` | Reader |
| `half_closed_remote` | END_STREAM committed | `closed(complete)` | Writer, before handoff |
| any open or half-closed | RST_STREAM received | `closed(peer_reset, code)` | Reader |
| any open or half-closed | RST_STREAM committed | `closed(local_reset, code)` | Whoever queues it (writer, reader through the control writer, upkeep, retirement), when queued; the frame follows |
| any open or half-closed | connection lost or failed | `closed(connection_lost, error)` | Shutdown, before it stops writers |
| any open or half-closed (client) | GOAWAY received with a lower last id | `closed(refused)` | Reader, also for a stream whose head is being written |
| reserved, no id yet (client) | GOAWAY received | no stream; the caller may use another connection | Reader |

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

#### Decoding a field block

A block can take tens of milliseconds to decode, and the whole reactor would wait.
So a HEADERS frame is received in two parts. `Model::Connection#decode` turns the
block into fields, or into the error that makes it undecodable, and calls back
after every 64 bytes of it, between two fields and within a Huffman-coded string.
`#receive` then applies the frame with that result, in one step as before. The
model has no clock and does not know Async: the reader decides in the callback
whether other tasks get a turn, once 1 ms passed.

Whatever happens in such a turn has the effect it has before the frame arrived:

- Decoding changes only the HPACK state of what is received, which nothing but the
  reader uses. The reader reads nothing else meanwhile, so blocks are decoded, and
  frames applied, in wire order.
- The stream opens when the frame is applied. A GOAWAY that fixes the cutoff during
  the decode does not cover it, so it is refused with `REFUSED_STREAM`, and the
  client may send it again. An error GOAWAY does not cover it either. A stream that
  closes during the decode of its trailers ignores them, by the
  [table](#frames-on-closed-streams).
- Once the connection ended, decoding stops at the next callback. `receive` then
  only notes the stream id, as for any frame after the end. A cancel of the reader
  arrives in its turn and ends the connection, and the reader notes the id as it stops.
  Either way that is after `Observer#ended`: a host that compares `goaway` there and
  once the reader is done sees that a stream was lost.
- `close` goes on: its GOAWAY goes out, and it waits for the peer to leave, at most
  1 s, whether the reader decodes, pauses or waits for input. An idle or keepalive
  deadline that passes acts through a GOAWAY or the end of the connection, as above.
- Our own SETTINGS can be written during a decode. The limits are those enforced
  when it began, because the block was sent before the peer could see the new ones.
- One thing is noted early, outside of a step: for a client, that the response began.
  HEADERS are evidence against a retry from their arrival.
- `Observer#frame_received` comes after the decode, right before the step. So nothing
  happens between the two, as for every other frame, and what an observer raises there
  does not hide what is wrong with the frame. If the end of the connection stopped the
  decode, it is called only while `ended` still waits, as it does behind a blocked write.
- A client's request can take the id of HEADERS that are being decoded, if a server
  answers a stream before it opened. Such a response counts, although the id was idle
  when it arrived. x/net v0.65.0 does the same: `ReadFrame` decodes the whole block
  before `processHeaders` looks the stream up. A client cannot rule this out anyway,
  as the server may just have sent its answer a moment later.

#### The HTTP message on a stream

Stream states do not say whether a HEADERS or DATA frame is legal within its
message, so each direction of a stream also has a message state (§8.1):

| Message state | Accepts | Next |
| --- | --- | --- |
| `head` | Request: one HEADERS block. Response: interim (1xx) blocks, which must not carry END_STREAM, then one final block. DATA here is malformed | `content`, `done` with END_STREAM, or `tunnel` |
| `content` | DATA; one HEADERS block with END_STREAM, the trailers, without pseudo-header fields. HEADERS without END_STREAM is malformed | `done` |
| `tunnel` | DATA only, in both directions, after a 2xx response to CONNECT (§8.5) | `done` with END_STREAM, per direction |
| `done` | Nothing | |

- **Three separate steps on receipt.** Opening the stream (the id, §5.1.1),
  validating the message (§8.1.1 to §8.3) and offering it to the application
  are different events with different failures: a connection error, a stream
  `PROTOCOL_ERROR`, and a refusal.
- **Malformed messages** are a stream `PROTOCOL_ERROR`. A server may send a
  response such as 400 "prior to closing or resetting the stream" (§8.1.1), so
  after a complete response the reset follows only if the request is still
  open. A client never accepts a malformed response.
- **`content-length`** is compared with DATA payload without padding. The
  first excess byte makes the message malformed. It is not compared for
  responses to HEAD, for 204 and 304, or in a tunnel.
- **Content that ends short** of its `content-length`, at END_STREAM on DATA or
  on trailers, is malformed under §8.1.1, but the engine resets nothing. The
  message ends as usual, and the application's `read` raises
  `ContentLengthError`, with both sizes, once it has returned the content that
  came. Not resetting is Go's concession ([decision 7](#jims-decisions)).
  x/net v0.60.0's server resets only for an excess (`processData`: "sender
  tried to send more than declared Content-Length") and fails just the body's
  read for a short end (`endStream`: "request declared a Content-Length of %d
  but only wrote %d bytes"). Its client does the same for a response: the body's
  read returns `io.ErrUnexpectedEOF` (`transportResponseBody.Read`), so the
  engine applies the rule to both roles. Go's server gives only a formatted
  error; Jim chose a class of its own on 2026-12-21, so that a caller can tell
  this case apart without reading the message.
  It matters for Connect: connect-go answers a server's early error by ending
  its request at once, so a reset for the short request could overtake the
  error response it had read. A head with END_STREAM and a nonzero
  `content-length` stays malformed, as [phase 1a](#phase-1a-the-engine-gem-and-its-pure-model)
  decided: an application that sees `headers_only?` may never read, and so
  never learn that the length was wrong. The same message with an empty DATA
  frame for its END_STREAM is now accepted, and the smuggling defence of phase
  1a then rests on the application, or the adapter, treating the read's error
  as fatal. The Async adapter does: `Owned::Input` raises it as today's
  `EOFError` from every read ([part 2](#part-2-the-owned-adapter)).
- **CONNECT.** The engine accepts a valid plain CONNECT. A successful one
  turns the stream into a tunnel, where an ended direction does not end the
  other and the early-response rule does not apply. The Async host keeps
  rejecting CONNECT, in its adapter.
- **Sending** follows the same states: the engine refuses a call that would
  produce a malformed message.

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
| §5.1, §5.1.1, §5.4.2, §6.1, §6.4: frames on closed streams | One table, [below](#frames-on-closed-streams) | protocol-http2 ignores DATA on closed ids, charging the window (`connection.rb:431-445`); `ServerConnection#receive_headers` decodes and drops every lower id (`connection.rb:1677-1695`), so h2spec `5.1/8,9,11,12` fail, as did `5.1.1/2` before PR #366 |
| §5.1 "other signals" may upgrade closed-stream frames to `PROTOCOL_ERROR`; timers SHOULD NOT be used | Not used. The memory is count-bounded; [open question 5](#open-questions-for-jim) covers h2's time bound | n/a |
| §5.1.1 a new stream id must exceed every id the peer opened; otherwise connection `PROTOCOL_ERROR`; skipped ids close implicitly | Reader, by the same table | Our override bypassed the check (h2spec `5.1.1/2`). Since PR #366, HEADERS with request pseudo-header fields on an absent lower id are a connection `PROTOCOL_ERROR`; other HEADERS there are still decoded and dropped |
| §5.1.1 id exhaustion: an endpoint that runs out of ids opens a new connection | Client: the connection stops being reusable once the next id would pass 2^31-1; `ConnectionManager` opens a replacement and calls in flight finish. Server: nothing to do, because frame parsing masks the reserved bit, so no id past 2^31-1 arrives | `next_stream_id` increments without a check (`connection.rb:174-180`); frame encoding raises later |
| §5.1.2 HEADERS over the advertised `MAX_CONCURRENT_STREAMS` is a stream `REFUSED_STREAM` | Reader, counting open streams plus refused streams whose reset is unwritten, enforced before the client's ACK | `ServerConnection#receive_headers` and `streams_toward_limit` (`connection.rb:1677-1919`) |
| §5.4 at most one stream error per stream; the first wins | Outcome owner: the first `commit_reset` wins; later ones are no-ops. On [closed streams](#frames-on-closed-streams) this holds while the engine remembers that it answered the id | Scattered `closed?` checks |
| §5.4.1 connection error: GOAWAY with the last processed id and the error, then close TCP | Reader or control writer moves to `failing`; the control writer writes the GOAWAY within `frame_write_timeout`; shutdown closes | protocol-http2 `read_frame` rescues and sends GOAWAY on the reader (`connection.rb:208-231`) |
| §5.4.1 a NO_ERROR GOAWAY may be followed by an error GOAWAY | Allowed: a drain can end in `failing` | Same |
| §5.4.2 RST_STREAM is the last frame on a stream; never answer RST_STREAM with RST_STREAM | Writers refuse frames after `commit_reset`; the engine never answers RST_STREAM with a reset. The one reset it queues for a stream the peer reset answers DATA on the server; see the table below | protocol-http2 |
| §5.4.3 TCP loss with open streams: not retryable | Outcome `connection_lost`; only `refused` (REFUSED_STREAM or above the GOAWAY id) stays retryable, as in the [refused-stream retry](../../gems/connectrpc-async/README.md#reroutes-and-the-refused-stream-retry) | `ClientOutcome#retryable?` (#352) |

#### Frames on closed streams

The engine remembers how recent ids closed, in a bounded memory: closed
streams, and the ranges of ids the peer skipped. Each holds at most twice our
advertised `MAX_CONCURRENT_STREAMS` entries, at least 50 (h2's count rule).
HEADERS are always decoded first, and DATA always charged to the connection
window and credited back, whatever the outcome, as x/net's `processData` does.
The rows cover both roles unless they name one. Only a client can skip ids,
since the server opens no streams.

| How the id closed | HEADERS | DATA | WINDOW_UPDATE, RST_STREAM |
| --- | --- | --- | --- |
| We reset it | Dropped: it may have been in flight (§5.1) | Dropped | Ignored |
| The peer reset it | Server: connection `STREAM_CLOSED` (§5.1). Client: dropped, see below | Server: stream `STREAM_CLOSED` (§6.1) as in net/http, but once per stream; a departure from §6.4, see below. Client: dropped | Ignored |
| Both sides sent END_STREAM | Server: connection `STREAM_CLOSED` (§5.1). Client: dropped, see below | Server: stream `STREAM_CLOSED` (§6.1), once per stream, as h2 and net/http do. Client: dropped | WINDOW_UPDATE ignored; the first RST_STREAM reaches any reset subscriber the stream still has (D3 rule 3) |
| The peer skipped it | Connection `PROTOCOL_ERROR` (§5.1.1) | Stream `STREAM_CLOSED` (§6.1), once per stream while remembered, see below | Ignored |
| A GOAWAY refused it (client) | Dropped, see below | Dropped | Ignored |
| Forgotten | Dropped | Dropped | Ignored |

A peer's frames arrive in the order it sent them. HEADERS after the peer's own
RST_STREAM or END_STREAM are therefore a peer error, never a frame that was in
flight. net/http also fails the connection for HEADERS on an old id. Only our
own reset can cross a legitimate frame, and a forgotten id might be one of
those, so it gets minimal processing. The cost of the server's connection errors
is that one faulty client loses its other streams. Jim accepted that cost
([decision 6](#jims-decisions)): dropping the frames would have spared those
streams but failed h2spec `5.1/9,12`.

On the server, DATA after the peer's own reset is the exception, because
legitimate clients send it. protocol-http2 0.29.2's `Stream#send_reset_stream`
writes the frame before it closes the stream, so an output task keeps sending
while that write waits on a full socket. Phase 0a measured an upload reset while
the server had stopped reading: a stock async-http 0.105.0 client sent 18 DATA
frames after its RST_STREAM, and connectrpc-async 0.5.6, the latest release,
sent one. The current client, with #352, sent none. Ending the connection would
cost such a client every other call on it.

The RFC does not settle the answer. §6.1 asks for a stream `STREAM_CLOSED` error,
while §6.4 forbids sending frames on a stream after receiving its RST_STREAM.
x/net v0.60.0 answers with that stream error (`processData`) and grpc-go v1.85.0
drops the DATA (`handleData`); neither ends the connection. The engine sends the
stream error, at most once per stream while it remembers the id, and drops later
DATA ([decisions 6 and 7](#jims-decisions)). h2spec `5.1/8` accepts it.

Two rules follow from [decision 7](#jims-decisions) alone. The RFC allows stricter
answers in both, and neither Go implementation gives them:

- **The client drops late HEADERS and DATA,** also on a stream that a GOAWAY
  refused. grpc-go's client ignores both on a stream it no longer has, and so
  does x/net's. The engine decodes the HEADERS, so that HPACK stays in sync, and
  drops them, so one faulty response does not cost the connection's other calls.
  Two limits stay: DATA on an id the client never opened is a connection
  `PROTOCOL_ERROR`, and DATA past the connection window is a connection
  `FLOW_CONTROL_ERROR`. x/net's client does both, but checks only that an id is
  below its next one, so it drops DATA on a lower even id. While the stream's
  outcome record is held, the HEADERS still count there as evidence against a
  replay ([rule 3](#d3-the-state-model)), as in today's client: a call the
  server refused and then answered is not sent again. h2spec `5.1/9,12` test
  servers only. A stream that is still half-closed (remote) is not closed, so
  HEADERS and DATA there stay a stream error.
- **The server keeps the connection on skipped ids.** x/net resets the stream for
  DATA and ignores WINDOW_UPDATE and RST_STREAM; grpc-go ignores all three. Both
  end the connection for HEADERS, as the engine does.

**Once per stream, in bounded memory.** A closed stream's entry notes that its
DATA was answered. A skipped id has no entry of its own, only a range, so
answering it adds one that says the id was skipped and answered. That entry can
drop out before the range does. The id then counts as unanswered, and its next
DATA gets another reset. Once the range has dropped out too, the id is forgotten
and its DATA is dropped. A client that walks through many skipped ids can
therefore cause many resets, but never more than one per DATA frame it sends. The
control queue bounds those that are unwritten: it holds 1,024 frames, and the
connection fails when another is queued while it is full. x/net keeps no record of
skipped ids, resets on every such frame and relies on its own queue limit of
10,000. These resets also count towards the
[budget for stream errors](#d5-the-hardening-policy-set), except for DATA after the
client's own reset.

#### Frame rules the engine adds

The frame classes leave these checks to their user. The engine makes them in
one step around `unpack`:

- DATA, HEADERS, RST_STREAM and PRIORITY on stream 0, and GOAWAY on another
  stream, are connection `PROTOCOL_ERROR`s.
- A CONTINUATION that arrives as a frame of its own is a connection
  `PROTOCOL_ERROR`, because `Framer` already consumed the legitimate ones
  (§6.10).
- Payloads shorter than their mandatory fields, such as GOAWAY under 8 bytes
  or HEADERS with a truncated priority field, are a `FRAME_SIZE_ERROR` before
  `unpack` runs (§4.2). A PRIORITY whose length is not 5 is a stream
  `FRAME_SIZE_ERROR` (§6.3, h2spec `6.3/1–2`).
- WINDOW_UPDATE: the reserved bit is masked, because `WindowUpdateFrame#unpack`
  returns all 32 bits. A zero increment is a `PROTOCOL_ERROR` on its stream or
  the connection (§6.9). An overflow is a `FLOW_CONTROL_ERROR` on its stream or
  the connection (§6.9.1).
- A SETTINGS window change that overflows any stream's window is a connection
  `FLOW_CONTROL_ERROR` (§6.9.2).
- Unknown frame types are ignored (§5.5).
- PRIORITY_UPDATE (RFC 9218) is ignored after its stream and length checks.
- After the peer acknowledges a smaller `SETTINGS_HEADER_TABLE_SIZE` of ours,
  its next field block must start with a table size update at or below it.
  Otherwise the connection ends with `COMPRESSION_ERROR` (§4.3.1). Our encoder
  sends the smallest size it passed through, then the final one (RFC 7541
  section 4.2), and never uses a table above 4,096 bytes.

Cases the closed-stream table does not name:

- A completed stream that then gets the peer's RST_STREAM moves to the "peer
  reset it" row.
- Our `STREAM_CLOSED` reset does not move a stream to the "we reset it" row.
  The peer ended its side first, so a server still treats later HEADERS as a
  peer error.
- A client stream id that was never opened, and any even id, is idle.

### D4. Flow control and write scheduling

**Ingress stays consumption-bounded (#19).** The owned engine's stream buffer
does what
[`Ingress`](../../gems/connectrpc-async/lib/connectrpc/async/ingress.rb) does
for `Stream#process_data` (`connection.rb:844-866`), and the request body reads
from it on demand ([D1](#d1-the-engine-seam)). Stream credit
returns only for bytes the application consumed or the engine discarded
(padding) on a stream that can still receive, once a quarter of the stream
window is due, as grpc-go's `inFlow.onRead`. A closed or half-closed (remote)
stream never gets a WINDOW_UPDATE. Connection credit returns on receipt at a
quarter of the connection window, as grpc-go's `trInFlow.onData`, queued on
the control writer without yielding (`ReceiveWindows#request_window_update`).
`BDPEstimator` growth and the 1 MiB host ceiling carry over. DATA on closed or
refused streams is charged to the connection window and its credit returned.
Over-credit resets the stream with `FLOW_CONTROL_ERROR`, or fails the
connection at connection level, as today ([ingress flow
control](../../gems/connectrpc-async/README.md#ingress-flow-control)).

**Egress reads and debits credit in one step.** A DATA writer, holding the
guard, computes `min(stream send window, connection send window, peer
SETTINGS_MAX_FRAME_SIZE, 256 KiB, chunk)`, debits both windows and hands the
frame to the framer with no yield in between. Credit waits happen outside the
guard, on the connection's condition, and the response's
`response_body_timeout` timer spans the whole wait. That is the shape #156 and
#350 reached by patching around protocol-http2: #156 was a cancel that yielded
between reading the window and spending it; #350 a cancelled write that leaked
credit debited before the guard. With one owned path there is no second place
to debit. Credit waiters wake on stream credit, connection credit, a SETTINGS
change, the end of their stream and connection failure; each rechecks under
the guard. The credit timer expires only a wait that has no credit: a writer
with credit that is queued for the guard is bounded by the frame write timeout
instead, which is #350's distinction. One timer spans a frame's waits
(`Timing::Bound`): it starts at the first moment without credit, runs on when a
sibling takes the credit first, and stops once the frame has its turn. If it
expires while the writer is queued for the guard without credit, it raises into
that writer. That is the one place where the engine raises into a fiber, and it
is safe because the writer is marked as queued only until it gets the guard. If
credit is there at the expiry, the writer goes on, and times out at once if it
then loses that credit. An expiry looks only at its own writer. Empty DATA
with END_STREAM needs no credit (§6.9.1). `SETTINGS_INITIAL_WINDOW_SIZE`
changes apply to every stream's send window, which may go negative (§6.9.2);
the reader applies them, and writers only read windows under the guard.

**Write scheduling stays the single FIFO frame guard.** One `Async::Semaphore`
serializes frame writes, as `Connection#synchronize` does
(`connection.rb:304-331`); a writer holds it for one write: one header block, or
one DATA frame (at most 256 KiB, or less if the peer's frame size is smaller) with
the head and the trailers of its own stream that go with it. So control frames and
siblings interleave between writes. The control writer keeps its
queue bound and deadlines (`ControlWriter`, `server_upkeep.rb:33-140`) and
gains a client instance in phase 6, replacing
`ClientConnection#write_receive_windows`. A dedicated writer task per
connection (grpc-go's loopy writer) is a later option, not part of this plan:
the guard model is what the existing specs and the write watchdog assume.

Today's engine has three bounds, and so has the owned one since phase 2a, as
`Limits`: `frame_write_timeout` for a stream's frame, `control_write_timeout`
for a control frame's own write (100 ms from the Async host), and
`control_timeout` for a control frame from when it was queued (keepalive's
timeout, or 20 seconds). A queued frame that waits for a write with a bound of
its own fails the connection no earlier than that write would, and the frames
behind a late write count again from its end, as in `ControlWriter`. One
long-lived task watches each distinct length, so no write or queued frame arms a
timer. The peer's TCP progress renews every write, where today's engine renews
only a stream's.

The windows grow as today: the engine's `BandwidthEstimator` is a generic copy of
`BDPEstimator`, which stays beside it until the upstream engine is deleted
([phase 8](#phase-8-delete-the-upstream-engine) for the client role). A sample
queues the connection credit that is due and then its PING, whose round trip
counts from its write. Growth queues a WINDOW_UPDATE for the connection, if its
window is smaller, before the SETTINGS that raise the streams' windows.

**DATA frames are capped at 256 KiB**, or the peer's SETTINGS_MAX_FRAME_SIZE as last
applied when the frame is committed. x/net's server writes up to the peer's size and
its client up to 512 KiB of that, and net/http clients advertise 1 MiB. grpc-go never
writes more than 16 KiB and advertises that, so a grpc-go peer sees no change. Today's
engine writes up to the peer's size, without a cap. The first cap here was 16 KiB,
which cost about a fifth of the throughput of 1 MiB calls to an x/net client: each
frame is a turn of the guard, a write and up to two WINDOW_UPDATEs to read.

The measurements below compare `owned` with today's engine on 2026-12-22, with Ruby
3.4.12 and an x/net client that has 8 calls on one h2c connection unless noted. The
host processes of both engines, two or three of each, took turns in short bursts on
one CPU of a shared machine. CPU per call is the 25th percentile and calls/s the 75th,
which other work on the machine disturbs least. These are not gate runs, which use
medians, both Rubies, and 1 and 64 concurrent calls for 1 KiB messages. The 64 KiB
groups, which the gate also compares, were not measured. Two runs of the same code
differ by a few points, so differences of that size between caps say little.

For a 1 MiB Connect echo:

| Cap | 16 KiB | 64 KiB | 256 KiB | 1 MiB |
| --- | --- | --- | --- | --- |
| CPU per call | +37% | +14% | +5.5% | +5.3% |
| Calls/s | -21% | -4% | +1% | -4% |

Later, on a quieter machine, 128 KiB gave +8.5% CPU and -2.8% calls/s, next to +4.4%
and -1.1% for 256 KiB. So 256 KiB is at the 5%
[margin](#gono-go-gate-for-flipping-the-default), and inside it in the later runs. It
is the smallest cap tried that gets there, and a larger one gains no throughput. The
cap is a constant, not a `Limits` field. The one gain from a larger cap was lower
latency, by up to 16 ms with a slow peer, below.

A larger cap lowers latency. In milliseconds, the median (90th percentile) of a small
call and of a PING while four 1 MiB responses are always running on the same
connection:

| | Today's | 16 KiB | 64 KiB | 256 KiB | 1 MiB |
| --- | --- | --- | --- | --- | --- |
| Small call | 10 (24) | 30 (54) | 18 (35) | 16 (34) | 12 (26) |
| PING | 6 (15) | 27 (48) | 10 (26) | 9 (19) | 7 (19) |
| Small call, peer reads 20 MB/s | 298 (331) | 593 (602) | 375 (409) | 316 (334) | 302 (316) |
| PING, peer reads 20 MB/s | 270 (300) | 566 (578) | 367 (385) | 299 (311) | 283 (303) |

With a slow peer the wait is for what the kernel has already buffered. With a fast one
it is for the host's CPU, and the medians stay above today's.

What the cap costs is memory and time while a peer does not read:

- A connection whose write is blocked holds the frame's slice and the output buffer,
  whose capacity Ruby doubles as it grows: about 770 KiB, and about 1.3 MiB with
  TLS, where OpenSSL's Ruby code has a copy. It is one write for each connection.
  Today's engine holds the peer's whole frame size in the same way.
- A cancel that comes after a frame is committed waits for up to 256 KiB to reach
  the socket.
- The write bounds need no change. A frame is one write under `frame_write_timeout`,
  and a control frame behind it fails no earlier than that write. Without a
  `frame_write_timeout`, `control_timeout` counts for the control frame, as in today's
  engine, so a peer has to take the DATA frame before it in that time. Off Linux, where
  the peer's progress does not renew `frame_write_timeout`, a peer has to take 256 KiB
  instead of 16 KiB within it, about 4 KB/s with the default of 60 seconds. Today's
  engine asks for the peer's whole frame size there.

**Throughput with this cap**, three processes of each engine:

| Group | CPU per call | Median CPU per call | Calls/s |
| --- | --- | --- | --- |
| Connect 1 KiB | +7.5% | +8.1% | -7.4% |
| Connect 1 KiB, TLS | +7.0% | +7.1% | -6.4% |
| gRPC 1 KiB | +10.9% | +12.3% | -9.8% |
| gRPC 1 KiB, TLS | +11.4% | +9.9% | -9.8% |
| Connect 1 MiB | +3.0% | +4.8% | -2.5% |
| Connect 1 MiB, TLS | -5.7% | +1.0% | +3.8% |
| gRPC 1 MiB | +4.3% | +2.4% | -3.2% |

**Small messages are outside the margin with 8 concurrent calls.** #385 reported less
of a gap, and none for Connect, from fewer passes of another tool on a busier machine.
The engine as of #385 measures the same here, so the gap did not grow. It is about 40
us for a Connect call and 85 us for a gRPC call, which has one more frame to write and
more fields. With one gRPC call at a time it was about 3%.

No single cause explains it. Both engines make about the same number of method calls
for a gRPC call (6,475 against 6,426), allocate about the same, and switch tasks as
often. Interleaved profiles of gRPC 1 KiB give these estimates, in points of today's
CPU per call:

- About 5: the engine's own Ruby code takes 25% where the code that it replaces takes
  20%, spread over many methods with none above 0.8%.
- 1.5 to 2: more bandwidth probes, 0.37 per call against 0.21, probably because each
  PING returns sooner. A probe's WINDOW_UPDATE and PING are two writes.
- About 1: the adapter counts all live streams each time the resource changes, where
  today's asks for a size. This grows with the streams that are open at once. At 80
  concurrent calls it was still about 1.
- The rest is not attributed.

Tried and left out: waking the connection's waiters only when a step could concern
them, returning early where no callback or deadline is pending, and checking and
encoding fields with less work. Together they gave 0 to 3 points, depending on the
group, and brought none inside the margin. The first also made it harder to see that
no waiter misses its wake-up.

What is left to try, by what it could give:

- Write a response's last DATA with its trailers. Built since, with its head as
  well: see [below](#one-write-for-a-response).
- Write the control frames that are queued together in one turn of the guard: 1.5 to
  2 points. Each of them has a deadline and a settlement of its own, which the
  watchdog and the handling of a failed write rely on.
- Probe less often once the windows no longer grow: 1 to 2 points, but it departs
  from grpc-go's rule.
- Let the adapter stop counting at the first open stream: about 1 point. Built
  since, in part 2 of [phase 2b](#phases-2a-and-2b-server-parity).

The margin stays (Jim, 2026-12-22). What closed the gap is the next section.

#### One write for a response

A gRPC response of one small message was four writes: HEADERS, a DATA frame with
the envelope's 5-byte prefix, one with its payload, and the trailers. A unary Connect
response was three: HEADERS, DATA, and an empty DATA frame with END_STREAM. Each was a
turn of the guard, a write to the socket, and mostly a switch between the handler's
task and the output's. Now a response that is ready is one write, as grpc-go's
`loopyWriter` puts what is queued into one flush.

**The rule:** content waits for nothing. It shares a write with what ends the
response only if the RPC has already ended, without an error, when the output takes the
content from the body. The head shares it too if that was so before the head was
written. The adapter asks the response's body (`rpc_complete?`), and only the bodies of
RPCs answer: a fallback application's content may come from anywhere, so its frames go
out as before. A handler that sends a message and then waits has the message delivered
first, and so does one whose application still works after it, or fails then.

It is decided once for each chunk. If the RPC ends while its last content waits for
credit or for its turn, the end is a write of its own, as before. Deciding again would
need a callback from inside the guard, to save one write of a response that a slow peer
holds up.
A wrapper around such a body answers for it only if it does no more than observe the
close, as Falcon's two do. Any other could take long over content that is ready.

- `ServerStream#write` takes `head:` and `trailers:`
  ([D9](#api-streams-both-roles); Jim, 2026-12-22). With `trailers:` alone a gRPC
  response would still be two writes.
- A payload joins its envelope's prefix while that is still queued (`OutputBody`).
  Core writes them apart, for every transport. It happens on the owned engine only,
  so today's frames do not change.
- A response that is ready before its head goes out needs no output task. The
  dispatch worker writes it.

What this changes of the guarantees, and what it does not:

- **One turn was one frame, and is now one write.** It has at most one DATA frame,
  with the cap above, and the header blocks of that stream. Siblings and control
  frames wait for no more content than before, plus those blocks.
- The write bounds count for the whole write. It ends the connection if it fails, as
  one frame did, and the stream's outcome then has `end_written?` false.
- A cancel that comes during the write takes effect once all of it is written. It can
  no longer come between the last content and the end. Nor can a reset, once the write
  has begun. Until then either stops the whole of it.
- **Flow control is the same.** The head needs no credit and does not wait for it.
  With too little for all of the content, what fits goes out at once, and the end goes
  with the last part. The time without credit counts as before.
- What cannot be sent raises before any of it is sent, also trailers that are over
  gRPC's field limit. Before, the content was sent first.
- A body still closes after END_STREAM is written, and learns whether it was.

Measured on 2026-12-22 and 23 with 1 KiB messages against the bench's Go driver,
before and after this change, each against today's engine: CPU time per call and
calls per second, medians of 20 half-second windows for each engine, taken in turns
with the host on one CPU. The last column is the interquartile range of CPU time.

| Host, Ruby | Load | Before | After | CPU per call, today's engine and after |
| --- | --- | --- | --- | --- |
| Async, 3.4.12 | gRPC, 1 call | +6.7% / -5.6% | -12.8% / +12.3% | 1,095-1,120 and 956-998 us |
| Async, 3.4.12 | gRPC, 1 call, TLS | +5.9% / -4.4% | -12.1% / +11.0% | 1,163-1,191 and 1,005-1,053 us |
| Async, 3.4.12 | gRPC, 64 calls | +5.6% / -4.8% | -15.7% / +18.3% | 897-919 and 758-787 us |
| Async, 3.4.12 | gRPC, 64 calls, TLS | +6.3% / -6.3% | -16.7% / +19.9% | 972-1,014 and 816-848 us |
| Async, 4.0.9 | gRPC, 1 call | +6.6% / -4.2% | -10.8% / +10.8% | 1,062-1,099 and 937-966 us |
| Async, 4.0.9 | gRPC, 64 calls | +8.0% / -7.3% | -17.6% / +20.9% | 884-913 and 728-759 us |
| Falcon, 3.4.12 | gRPC, 64 calls | +8.0% / -7.9% | -14.5% / +16.4% | 949-971 and 807-850 us |
| Async, 3.4.12 | Connect, 1 call | +7.1% / -4.6% | 0.0% / -1.2% | 737-768 and 741-772 us |
| Async, 3.4.12 | Connect, 64 calls | +6.0% / -5.7% | -6.8% / +6.9% | 628-650 and 579-607 us |

These are not the gate's settings, whose comparison is still to be run. gRPC-Web,
streams of many messages and memory were not measured. With 64 KiB messages and 16
calls the machine was busy: gRPC was within 3% of today's engine, and Connect 5% to
10% ahead. What a gRPC call at 64 calls costs on the Async host went from 4.06
socket writes to 1.06, from 8.6 fiber switches to 4.2, and from 9,540 objects to
8,300.

### D5. The hardening policy set

Each limit follows the parity policy the hardening issues use: grpc-go and
net/http first, stricter only for a Ruby-specific hazard, and then generous or
opt-in. The Ruby hazard is concrete: one reactor serves every connection in a
process, and admission is a host-wide pool.

The engine owns each HTTP/2 limit's mechanism and takes its value as
configuration, with the values below as safe defaults. Limits whose "enforced"
column names `ServerSession` or `ServerUpkeep` are this project's policy and
stay outside it, as do `request_body_timeout`, `request_body_deadline` and
`response_body_timeout`: the engine offers waits with a deadline on an
injected clock, and the adapter picks the value per route and names the error.
In the last column, "existing" marks behaviour this project keeps, an issue
number marks a limit that issue derives from the parity column, and "new"
marks an addition of this plan. Where this project's reply differs from the
plain RFC error (a 400 response, the `too_many_pings` debug data), the caller
supplies it.

| Limit | Default | Parity | Enforced in the owned engine | Tracked |
| --- | --- | --- | --- | --- |
| Reader scheduling checkpoint | Yield after 32 applied frames, or once 1 ms has passed since the last yield, whichever comes first. The time counts every socket read, so large header blocks and frames split into many TLS records count in full. Within a field block, yield each time 1 ms passed | Go: one goroutine per connection, no rule. C-core's `max_requests_per_read = 32` counts request starts per read, not frames | Reader loop, after a whole frame is applied; also [between two pieces of a field block](#decoding-a-field-block), before its frame is applied; also while a draining connection discards input | #353 (merged, current stack) |
| Undispatched streams per connection | Never above the stream limit: a stream reset before dispatch leaves the queue at once | async-http enqueues at HEADERS and skips closed streams only at dequeue, which grew to 227,160 entries under rapid reset before #353. Its checkpoint now lets the queue drain every 32 frames | Dispatch queue | #359 |
| <a id="early-resets"></a>Early resets: peer resets of streams not yet accepted | A net count that rises with each and falls, not below zero, when the application accepts a stream. Over 10 times the stream limit, at least 100, or over 1,000 without a stream limit, GOAWAY `ENHANCE_YOUR_CALM` with `too_many_early_resets`. Not an option | h2's 20 is a gauge of reset streams still in its accept queue (see [reference implementations](#reference-implementations)). net/http counts early resets only once a connection reaches its handler cap. grpc-go blocks the reader on its handler quota | `Model::Budgets`, on RST_STREAM and on `accept`; the connection fails once the frame had its whole effect | #359 (built, owned engine) |
| Stream errors that the peer causes | `Limits#stream_errors`, 1,024 over the connection's life, then GOAWAY `ENHANCE_YOUR_CALM` with `too_many_stream_errors`. [Which ones count](#what-the-budgets-count) is below | h2: `DEFAULT_LOCAL_RESET_COUNT_MAX = 1024`, which h2 also lets its caller change. C-core pauses reads at 10,000 induced frames, with a 20,000 hard limit | `Model::Budgets`, once per event; the connection fails once the frame had its whole effect | #359 (built, owned engine) |
| Running handlers | `max_requests: 128` host-wide (unchanged). The engine gem's `run` also starts no more blocks per connection than the stream limit | No cap per process in Go, but x/net starts at most `MAX_CONCURRENT_STREAMS` handlers per connection (`serverConn.scheduleHandler`); the grpc gem uses a 30-thread pool | `ServerSession`; `ServerConnection#run` | existing |
| Concurrent streams | `max_concurrent_streams: 100`, at most `max_requests`, enforced before the ACK, `REFUSED_STREAM` | net/http 250; grpc-go `MaxUint32`; C-core unlimited | Reader at HEADERS | existing |
| Field list size | 64 KiB, advertised as `SETTINGS_MAX_HEADER_LIST_SIZE`, counted as name + value + 32 while decoding; over the limit, keep decoding to stay in sync and refuse the stream: 431, or RST_STREAM `ENHANCE_YOUR_CALM` for gRPC, trailers and an incomplete request. A fragment larger than twice (the unused budget plus the limit), or any further fragment once the list is over, ends the connection with `PROTOCOL_ERROR` | net/http about 1 MiB; grpc-go 1.85 16 MiB (an 8 KiB switch exists, off by default); C-core 8 KiB soft, 16 KiB hard; h2 16 MiB | #354's bounded collector inside the decode step | #354 (merged, current stack) |
| CPU time of large field lists | After a HEADERS frame whose list counts more than 8,192 bytes or is over the limit, the reader does not read that connection for 3 times the thread CPU time that decoding and applying the frame took, without that of the tasks that ran meanwhile. Not an option | Not found in the references read. Go decodes on the connection's own goroutine, so it needs no rule | Reader, after the frame is applied, on the connection's clock | new (built, owned engine) |
| Encoded field block | At most 8 CONTINUATIONs, so 147,456 bytes at our frame size | Go fails the connection when a fragment exceeds twice the remaining field budget | protocol-http2 frame layer (`Continued::LIMIT`) | report F9 |
| HPACK dynamic table | 4,096 bytes, the default; table size updates above it are a `COMPRESSION_ERROR` | RFC 7541 default | protocol-hpack `table_size_limit:` | existing |
| HPACK input | Connection `COMPRESSION_ERROR` for an integer over nine continuation bytes or above 2^32-1, a truncated integer or string, a string literal over the field list limit, and more than two table size updates or one after a field | x/net `readVarInt` and `maxStrLen`; RFC 7541 §4.2 | `HeaderList::Decompressor` in the decode step | #354 (merged, current stack) |
| Request field validation | RFC 9113 §8.2 and §8.3 rules, stream `PROTOCOL_ERROR` before dispatch. PR #366 sends no response first, even where Go answers 400, and the owned engine keeps that | net/http `checkValidHTTP2RequestHeaders` and httpguts; grpc-go `operateHeaders` | #356's validator, after decode and before admission | #356 (merged, current stack) |
| `content-length` against DATA | Stream `PROTOCOL_ERROR` as soon as DATA exceeds it, whether or not the application reads. Content that ends short resets nothing, and its `read` raises `ContentLengthError`, as in Go. Exceptions in [the message model](#the-http-message-on-a-stream) | RFC 9113 §8.1.1; h2spec `8.1.2.6/1–2`; x/net `processData` and `endStream` | Stream, on receive | #351 |
| Control frame queue | 1,024 queued frames, then the connection fails | x/net `maxQueuedControlFrames = 10000`; grpc-go throttles reads at 10,000 | `ControlWriter::MAX_PENDING` (unchanged) | existing |
| PING enforcement | `ServerKeepalive` defaults (`min_time: 5`, third strike sends `too_many_pings`) | grpc-go `MinTime` 5 min, 2 strikes; the grpc gem 5 min, 2 strikes | `ServerUpkeep` (unchanged) | existing |
| Empty and small non-final DATA frames | None beyond the scheduling checkpoint, decided from phase 3's measurements (Jim, 2026-12-23) | h2: 100 empty frames per connection beyond a per-stream allowance, and a budget that small frames drain and large or released ones refill (see [reference implementations](#reference-implementations)) | Reader | new |
| PRIORITY, PRIORITY_UPDATE, SETTINGS and unknown-frame floods | Scheduling checkpoint only; measured in the probe lane | No count limit found in the references read for this plan | Reader | report F1 |
| WINDOW_UPDATE | Zero increment is `PROTOCOL_ERROR`; overflow past 2^31-1 is `FLOW_CONTROL_ERROR` | RFC 9113 §6.9, §6.9.1 | Reader | existing in protocol-http2, rebuilt. The report's zero-increment finding (F10) came from a probe that ignored x/net's refusal to write a zero increment |
| Request body progress | `request_body_timeout: 60` per wait (unchanged) | No per-read bound in Go | Stream input timer | existing |
| Request body total | Opt-in `request_body_deadline:`, default nil, from HEADERS to END_STREAM, for unary input (unary, server-streaming and fallback requests); releases the slot | net/http `ReadTimeout`, off by default; grpc-go none | `ServerSession`, a timer on the session clock, for both engines | #357 (built, both engines) |
| Response credit | `response_body_timeout: 60` per wait for unary and client-streaming responses; streaming responses exempt | Go: no credit bound | Egress credit wait | existing (#156, #350) |
| Frame write | `frame_write_timeout: 60`, renewed by TCP_INFO progress | Go `WriteByteTimeout` off | `WriteWatchdog` (unchanged) | existing |
| Idle and handshake | `idle_timeout: 60`, `handshake_timeout: 10` | grpc-go: idle infinite, handshake 120 s | `ServerSession`, `ServerUpkeep` (unchanged) | existing |
| Stalled header block | No limit of its own (Jim, 2026-12-23). A CONTINUATION that never arrives holds the reader inside `read_frame` and at most 147 KB. Measured: with no other stream the connection ended at idle expiry, after 60.0 s; with another stream it was still open after 80 s, when the test ended. From the code, it lasts as long as that stream does, which the body timeouts and keepalive bound | Not found in the references read | Reader; `ServerUpkeep` | report §6 |

Every new limit gets a raw-frame spec that trips it and a spec showing that
legitimate traffic near it passes. For the reset budgets that means #359's
two cases, a client cancelling twice the stream limit in normal use and briefly
delayed dispatch, in pairs and in bursts. Hosts get no option for any of them,
except those #354 and #357 already make options.

<a id="what-the-budgets-count"></a>**What the budgets count.** Both are the
server's, for one connection.

| Counts as a stream error | Does not count |
| --- | --- |
| A malformed request or an extended CONNECT, once, whether a response, a reset or both answer it | A request that `admit` or a drain refuses |
| DATA or HEADERS after END_STREAM, malformed trailers, content over its `content-length` or its stream's window, a WINDOW_UPDATE of 0 or past 2^31-1 on a stream, a PRIORITY of the wrong size on an open stream | A reset that the application asks for |
| DATA on an id that the client skipped, or on a stream that both sides had ended | DATA after the client's own reset, which async-http sends in normal use |
| A request over the stream limit, if the client has acknowledged our SETTINGS and its open streams alone reach the limit that it may know | Any other refusal for the stream limit, such as when a queued refusal of a stream that the client already reset takes the last place |
| | A request or trailers over the field list limit. The setting is advisory, and the pause bounds the cost |

An early reset is the client's RST_STREAM for an open stream that `accept` has not
returned. One after that does not count: the stream limit bounds how many handlers
run at once, not how fast a client replaces them.

The pause covers every inbound frame of the connection, so all its streams wait
for content, WINDOW_UPDATE, resets and PING answers, and deadlines go on. Writers
with credit and `accept` continue. What one
list costs to decode has no tight bound of its own, only what 9 frames can hold with
the defaults, 147 KB. The costliest we know of takes 38 to 48 ms on Ruby 3.4.12: long
Huffman-coded strings in all fragments but the last, where the list passes the limit,
and then thousands of fields of one or two bytes. Decoding it in pieces keeps it from
holding up siblings, and the pause keeps it from taking most of the CPU: without one,
[a single connection takes all of it](#phase-3-hardening-on-the-owned-engine). The
pause after that list is up to about 145 ms. It has no cap, and each large
list has its own. The end of the connection, `stop`, a cancel and a graceful
`close` end it at once, and a connection that is closing does not pause. CPU time
instead of elapsed time keeps other work on the machine out of it, and the size
test keeps a garbage collection during a small request from causing a pause.

DATA gets no budget because the [measurements](#phase-3-hardening-on-the-owned-engine)
show no need: 1.7 million empty frames in 10 s left a sibling's p99 at 4.3 ms.
h2's accounting would not carry over in any case. `IngressQueue#push` merges
payloads into chunks (`ingress.rb:17-31`), so the engine no longer knows frame
sizes when the application reads, and h2's refund needs them. An existing spec
also sends 512 padding-only frames and expects success (`ingress_spec.rb:58-73`),
while h2 counts those as empty.

The early-reset counter keeps three things apart that h2's single gauge
combines: dispatch queue occupancy (the row above it, bounded by the stream
limit), handler admission (`max_requests`, in `ServerSession`) and protocol
accounting (the counter itself and the count of stream errors). A gauge of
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

#359's budgets are on the owned engine only. Until that is the default, the
rapid-reset CPU cost after #353 (hardening report F2 residue) stays open. That
is decision 2's trade-off, recorded under [risks](#risks). On both engines, an
operator can end the slow-body slot exhaustion (F4) with
`request_body_deadline`, except on client-streaming and bidi routes.

### D6. What is reused, and what it needs

| Unit | Used through | Needs |
| --- | --- | --- |
| protocol-http2 frame classes and `Framer` | `Framer.new(io_stream)`, `read_connection_preface`, `write_connection_preface`, `read_frame(max)`, `write_frame`, `flush`; each frame's `pack`, `unpack`, flags and `stream_id` | Stays pinned to the 0.29 patch series (`~> 0.29.2` in `connectrpc-async.gemspec:42-45`); new contract rows for these methods replace today's 20; the reader dispatches on the frame class, not `apply`; PRIORITY is parsed by the engine because `FRAMES` has no class for it |
| protocol-hpack | `Compressor#encode`, `Decompressor#decode(collector)` with `table_size_limit:`, `Context` with `table_size:` | PR #369 made it a direct dependency (`>= 1.5.1, < 2`), with contract rows for the methods `HeaderList::Decompressor` overrides or calls, and specs for the call order it relies on, including that `decode` appends with `<<`. The methods are public, but that order is not a documented API, so the engine gem needs the same rows and specs |
| #354's `HeaderList` (collector and bounded decompressor) | The decode step | Moves into the engine gem. Engine-independent: takes the block, its fragment sizes, the HPACK context and the limit, and returns the fields or an over-limit result; no `ServerConnection` state |
| #356's validator | After decode, before admission | Moves into the engine gem. Engine-independent: takes decoded fields and returns the stream error; the stream-id ordering check it adds to `ServerConnection#receive_headers` is rebuilt in the owned reader |
| #353's scheduling checkpoint (`ReadBudget`) | Reader loop | The budget, its constants and its specs carry over; the specs count reads through a seam observation instead of wrapping `read_frame`. The refill rule carries over too: io-stream flushes output before each socket read, so a reader that yields could wait behind a blocked response write. PR #368 skips that flush with `UnflushedRefill`. The owned engine does not need that: its writer has an output buffer of its own, so io-stream's is always empty and the flush returns at once. `writing_spec.rb` in the engine gem fails if a blocked write stops the reader |
| `IngressQueue`, `BDPEstimator`, `ReceiveWindows`' credit policy | Input buffer, stream and connection credit | Generic versions in the engine gem; `ReceiveWindows` is rebased from protocol-http2's `Window` and `PendingSettings` onto owned window and settings records |
| `Ingress` | Request and response bodies | Stays in connectrpc-async: it subclasses a `Protocol::HTTP` body (`ingress.rb:52`), and reads from the engine's buffer |
| `ControlWriter`, `WriteWatchdog` | Control path, write deadlines | Generic versions in the engine gem: today both call `Resource` directly (`server_upkeep.rb:33-140, 234-340`). Built in phase 1b as one `WriteWatchdog` that times frame writes and the control queue, and ends the connection when its `wait` returns |
| `ServerUpkeep`, `KeepaliveMonitor` | Idle, age, drain and PING policy | Stay in connectrpc-async, through the seam |
| `Resource` | Retirement | Unchanged, through the seam |
| `ResponseOutput` delivery order | Response bodies | Rebuilt on the owned stream with today's three cases: a successful passthrough body gets END_STREAM before it closes, so `rack.response_finished` sees a reset (#282, #336); a failed body closes before the reset. Streaming bodies are read as passthrough ones, so they have the same order (2b, part 2) |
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
- **`5.3.1/1–2` (self-dependency), unless open question 2 decides
  otherwise.** RFC 9113 dropped the check with the RFC 7540 priority scheme;
  passing them means keeping a deprecated check.

That is 145 of 147 on Async h2c, Async TLS and Falcon TLS, and 144 on Falcon
h2c. All four are measured and pinned since phase 2b (`async-*-owned` and
`falcon-*-owned`). `5.1/8,9,11,12` and `5.1.1/2` pass through the
[closed-stream table](#frames-on-closed-streams); phase 1a confirms that
h2spec accepts a connection error where the table sends one. The
inventory has an engine dimension, so the upstream engine's result and the
owned engine's are both pinned while both run. The upstream baseline changed
with PR #366 (the 14 header validation cases and `5.1.1/2` pass: 137 of 147 on
three targets, 136 on Falcon h2c), and can change again before the flip, so the
owned engine is compared with the baseline of its own base revision.

#### The engine's own suite

The engine gem is tested without ConnectRPC code: h2spec against a minimal
echo server built on the gem alone, both roles against Go's `x/net/http2`
peers, unit specs for the RFC mapping, and the property tests. This suite
covers what RPC traffic rarely uses, including trailers in both directions,
informational (1xx) responses, HEAD, bodiless responses, plain CONNECT (§8.5)
as a byte tunnel, padding and unknown frame types. The four h2spec targets
above stay, because they test the integration.

#### The existing suites

- **Async and Falcon specs** run on both engines in CI from phase 2b (D8). A
  spec that is about upstream behaviour (`upstream_contract_spec.rb`, the
  "worked around" examples) is tagged to the upstream engine and deleted with
  it.
- **Moving specs to the seam.** Phase 0b replaces instance-variable reads and
  engine stubs (32 Async and 3 Falcon files read engine instance variables;
  8 stub or prepend), direct engine construction in spec support and engine
  subclasses with seam probes and factories, on today's engine, before any
  owned code exists. That makes the same spec meaningful on both engines.
  Each spec that runs on both engines also asserts, through the seam, which
  engine handled its connection, so a fallback to `upstream` cannot pass as
  owned-engine evidence. `upstream_contract_spec.rb` keeps its examples for
  async `List` and io-stream, which outlive both engines.
- **An inventory per example, not per file.** `spec/engine_inventory.yml` in
  the Async and Falcon gems says for every example which role it tests, its
  peer, the engine it applies to, and any approved behaviour change. Until phase
  2b it also said whether it was in the prototype's set, which the owned lanes
  ran. They now run every example that the owned engine serves (`h2_owned`). Files mix these, so a file has one rule and lists
  the examples that differ from it by description. `engine_inventory_spec.rb`
  fails when a loaded example has no classification or a rule matches nothing,
  so a new spec file needs an entry. Phase 0a measured role and peer by tracing
  both suites, 1,911 Async and 834 Falcon examples at `1f5eaee`.
- **Nine examples carry the `content-length` kind:** today a wrong length
  appears as an `EOFError` at the reader, and `+3`, `0xa` or `1_0` count as a
  length, while the owned engine resets the stream for an excess or a length
  that is not plain digits, which it never dispatches (`ingress_spec.rb`,
  `backend_headers_spec.rb`). A short length resets nothing on the owned engine
  either: its `read` raises `ContentLengthError` after the content, which the
  adapter raises as today's `EOFError`. The short examples of `ingress_spec.rb`
  (`2` for `"a"`, and `3` for `""`, which only an empty END_STREAM DATA frame
  ends) assert that on the owned engine: no reset, and every read after the
  content raises. Three examples of `connect_reset_spec.rb` send
  HEADERS after a peer's reset and expect no replay and siblings that continue.
  The client's closed-stream rules keep both. Phase 1b added three kinds,
  `peer-reset-discard` and `connection-credit`, with two `ingress_spec.rb`
  examples each, and `credit-coalescing`, with one
  ([part 2](#part-2-the-owned-adapter)).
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
  control-frame floods, HPACK bomb, stalled bodies, idle sockets, the HTTP/1
  head flood) become a non-gating `async:hardening` task with the measurement
  rules #360 lists, run per engine. It is a flip gate (D8), not a CI gate.
  Phase 0a builds it and defines the probe contract, so the upstream engine's
  results exist before the owned engine is compared with them. The contract is
  [hardening probes](hardening-probes.md): what each probe sends and reports,
  its windows, bounds and pass conditions.

### D8. Migration

**Order of work.** Phases 0 to 5 cover the server role, then phases 6 to 8
the client. See [phases](#phases).

**CI cost while both engines run.** Measured on the 2026-12-17 `main` run
[50039623557](https://github.com/jimeh/connectrpc-ruby/actions/runs/50039623557):
the eight Async and Falcon spec and interop jobs took 46 runner-minutes (Async
specs 12 and 14, Falcon specs 7 and 5, each interop job 2). An `engine` matrix
dimension on `async_specs`, `async_interop`, `falcon_specs` and
`falcon_interop` adds about 46 runner-minutes to every run that selects them.
Two more jobs run HTTP/2 hosts and need owned-engine evidence too:
`browser_grpc_web`, which runs the Web conformance inventories
(`async:conformance:web`, `falcon:conformance:web`), and `health`, which runs
the grpc-go health interop; their durations were not measured for this plan.
Wall time stays the same only while enough runners are free to run the extra
jobs in parallel. New jobs need their `CIScope::JOBS` mapping
(`spec/ci_scope_spec.rb` enforces it).

Built in phase 2b: the owned lanes are required. They are two jobs of their own,
`async_owned` and `falcon_owned`, not a matrix dimension, because an engine
change would otherwise run every upstream lane too. Each runs what the engine
serves: the `h2_owned` examples, h2spec, server conformance and gRPC-Web, and
the Go peers. The upstream jobs already run the rest, such as the client role,
HTTP/1 and the packages. `health` and `browser_grpc_web` run their owned engine
part as one more step. The manual h2spec workflow has the engine as a
matrix dimension. On 2026-12-22 the four owned jobs took 21 runner-minutes in run
[51084559157](https://github.com/jimeh/connectrpc-ruby/actions/runs/51084559157)
(Async 6 and 7, Falcon 4 each).

The engine gem also needs its own job for its suite, on both Rubies.

#### Go/no-go gate for flipping the default

A role's default flips only when, on the same revision and both Rubies, the
common items and that role's items hold. Phase 0a fixed every threshold and
configuration below with the [upstream baseline](../../bench/results/2026-12-20-h2-engine-baseline/findings.md)
of 2026-12-20, before the first comparative run; changing one later needs Jim's
approval.

**Common**

1. Every Async and Falcon suite, conformance profile and Go interop job for
   the role passes on the owned engine, in CI, and so does the engine gem's
   own suite.
2. `async:soak`, and `falcon:soak` and `bench:load-soak` for the server, show
   no new retained tasks or edge-path errors.
3. **Throughput margin**: median calls/s at least
   95% of the upstream engine's, and CPU per call at most 105%. Only
   closed-loop groups that record both count, each compared with its own TLS
   mode and variant, never pooled. First-call groups record neither, and
   open-loop groups take their rate from each run's own calibration
   (`bench/lib/runner.rb:282-313`), so two engines would get different loads.
   Open-loop latency may be reported when both engines share one calibration.
   Runs follow the [measurement rules](#measurement-rules). The budget is
   fixed: if the two runs of one engine differ by more than 5%, the result is
   inconclusive and is repeated, not widened.
4. No open review finding against the owned engine is classed as a bug.

**Server**

5. h2spec meets the target above.
6. The throughput margin holds for `async-host` and `falcon-h2` in the
   [compared](#compared-groups) `host-*` and `host-fresh-*` groups of `phase2`,
   with server CPU. Memory: the `fleet`
   held-stream groups stay within 10% of upstream, and so do the load soak's
   [two memory figures](#soak-memory), each on its own.
7. The hardening probe matrix passes with the conditions below.

**Client**

8. The margin holds for `threaded` in the [compared](#compared-groups) `warm-*`
   groups of `phase1` and `per-call` in its `fresh-*` groups, with client CPU.
9. Memory within 10% of upstream for an Async client holding many idle
   connections (`async-idle` in the `fleet-idle-*` groups) and many idle
   streams (`async-streams` in `fleet-streams-*`).
10. The gem's client suite passes against `x/net/http2` and raw-frame servers,
    including a hostile server (header floods, GOAWAY and reset sequences).

Phase 0a gives `bench`, `bench:load-soak` and `async:hardening` an `--engine`
option for both roles. It sets the [selector](#d2-the-selector), and each
measured side reports the engine it really used, so a run on the wrong engine
fails.

<a id="compared-groups"></a>**Compared groups.** The gate compares 12 of the 26
server groups and 12 of the 26 client groups: `*-16b-c1`, `*-1k-c1`, `*-1k-c64`,
`*-64k-c8` and `*-1m-c8`, for Connect and gRPC. They cover one call at a time, 64
at once, and the larger messages. With the whole matrix a comparison of both roles
takes about 19 hours, with these groups about 13. Jim chose them on 2026-12-20,
before any run on the owned engine and before the baseline's results arrived. Both
Rubies, the four passes, the three rounds and every limit stay, and so do the
memory groups, the soak and the probes.

The other groups are no longer covered, so a regression that only they would show
goes unnoticed. Among them are the 16-byte groups with 8 or 64 calls at once,
`*-1k-c8`, and the larger messages at other concurrencies. The fresh-connection
groups are down to `*-fresh-*-1k-c1`, without `*-fresh-*-1k-c8`. `bench:gate run
--full` measures the whole matrix, for example to look into a close result. Neither
set counts as an incomplete gate.

The server and the client comparison run separately, each before its own flip. The
server's has the `host-*` and `push-*` groups, the soak and the probes, about 9.6
hours. The client's has the `warm-*`, `fresh-*` and `fleet-*` groups, about 3.3.
The report of each names the other role's items as left out, which is expected.
Under `owned`, `bench:load-soak` runs every lane with an upstream client, as the gate
judges only its servers.

**Baseline.** Two upstream passes of the whole matrix ran on 2026-12-20. All 256
cells settled under the rules below and no limit changed. The
[findings](../../bench/results/2026-12-20-h2-engine-baseline/findings.md) have the drift, the
probes' verdicts and what the baseline cannot show.

<a id="measurement-rules"></a>**Measurement rules.** Jim approved the number of
rounds and the extension on 2026-12-19, before any gate run. `bench:gate` applies
them, so whoever runs it chooses nothing after seeing a result.

- A cell is one Ruby, benchmark group, variant and TLS mode. Its passes run back
  to back on one machine with pinned CPUs (the load soak alone is unpinned), in counterbalanced order (upstream,
  owned, owned, upstream), so that slow drift of the machine hardly separates
  them. A baseline has two upstream passes.
- Every pass has 3 rounds, and its figure is their median. One load soak of 20 s
  is one round of its cells.
- A cell fails when one of its metrics misses its limit without drift. If two
  passes of one engine differ by more than 5% in a metric and none failed that
  way, the cell is inconclusive.
- **Extension.** A group gets 2 more rounds, in every pass of every engine, if in
  one of its cells two passes of one engine differ by more than 5%, or a ratio is
  within 3 percentage points of its limit for calls/s and CPU per call, 4 for
  held-stream memory, or 1 for the load soak's memory, with both ends included. Until then none of its cells has a verdict.
  All 5 rounds then count together, and the result is final unless it is
  inconclusive.
- **Repeat.** A group with a cell that is inconclusive with 5 rounds is measured
  again from the start, with all 5 rounds in every pass. Limits do not move, and
  rounds of two measurements never count together. A cell that was decided keeps
  its pass or fail: the repeat decides only the inconclusive ones. The report
  shows every measurement and where a later one contradicts a kept verdict.
- **Failed attempts.** A pass counts only if its tool finished, on the gate's own
  revision, engine, rounds and CPU sets, with every figure present. If a pass
  fails that check or is interrupted, all passes of its group are measured again,
  so that the passes compared always ran back to back. Earlier attempts are kept,
  and the report lists them with their cause and any limit they missed. If
  the results of any attempt are lost or changed, the gate starts over.
- **Probes.** The probe matrix runs once per engine, since its conditions are
  limits and not comparisons. It runs again only when a probe could not be
  measured, or for a cause outside the server that is written down when the
  rerun starts. The earlier results are kept, and a probe's earlier failure
  counts unless the written cause explains that failure.

Three rounds cost little accuracy. The table resamples the rounds of the
committed baselines in `bench/results` (144 server, 72 client and 24 memory
cells). The distances above are the three-round ratio errors, rounded up at the
limit; the soak's is derived [below](#soak-memory). Resampling covers the noise
within one run, not drift over hours, which is why a cell's passes run back to
back.

| Measure | Equal passes differ by over 5%: 5 rounds | 3 rounds | Ratio error, 95th percentile: 5 rounds | 3 rounds |
| --- | --- | --- | --- | --- |
| Server calls/s | 1.9% | 2.6% | 2.4% | 2.6% |
| Server CPU per call | 2.4% | 2.8% | 2.6% | 2.9% |
| Client calls/s | 1.3% | 1.9% | 2.3% | 2.6% |
| Client CPU per call | 0.8% | 1.4% | 2.2% | 2.3% |
| Held-stream RSS growth | 4.0% | 5.0% | 2.9% | 3.2% |

<a id="soak-memory"></a>**Load soak memory.** The soak is judged on its two
servers, since item 9 covers the client, by two figures after the final GC: what
glibc has allocated (`uordblks + hblkhd`) and the bytes in live heap slots. Jim
chose them on 2026-12-19, before the baselines. Each must stay within 10% of
upstream on its own, because neither covers the other: glibc's figures leave out
Ruby's heap slots, and those leave out what objects keep outside their slot. The
report also shows peak RSS, RSS after GC and the number of live slots. They have
no limit and no part in a verdict, an extension or a repeat. A count of slots
treats one of 40 bytes like one of 640.

RSS is too noisy for a 10% limit. In eight equal soaks on Ruby 3.4.12 the Async
server's peak was 61 to 62 MB twice and 71 to 75 MB six times, because Ruby's heap
grows once by about 11 MB at a random time, which can be after the soak's 20 s.
Two passes of the same engine can land on either side, and rounds do not average
that out: resampled, two equal engines would fail in about 3% of comparisons, and
one that uses 20% more memory would pass in about 2%.

What is in use after the final GC is far steadier. The table has the largest
difference between equal soaks of both servers, in later runs: six of 20 s and four
of 60 s on 3.4.12, and three of 20 s on 4.0.9.

| After the final GC | 3.4.12, 20 s | 3.4.12, 60 s | 4.0.9, 20 s |
| --- | --- | --- | --- |
| RSS | 6.3% | 7.0% | 4.7% |
| Allocated by glibc (`uordblks + hblkhd`), 21 to 24 MB | 0.7% | 0.3% | 0.1% |
| Live heap slots, 94,000 to 103,000 | <0.1% | <0.1% | <0.1% |
| Bytes in live heap slots, 5.0 to 5.6 MB | <0.1% | <0.1% | <0.1% |

The distance of 1 percentage point comes from these 13 soaks and the four of a
gate rehearsal, two on each Ruby. Each set (20 s and 60 s on 3.4.12, and 4.0.9) was
resampled 20,000 times per server into a comparison at the limit: four passes of
three soaks, each pass its median, with the owned passes 10% above the upstream
ones. The 95th percentile of the ratio's error was at most 0.55 points for glibc's
figure and 0.04 for slot bytes, and the largest error of all was 0.70. The other
distances round their error up in the same way. RSS after GC had up to 5.7 points.

**Probe configurations:**

- **Default:** every option at its default, `request_body_deadline` off.
- **Recommended:** TLS, and separately mTLS, with `request_body_deadline: 30`,
  `max_concurrent_streams: 32`, `max_requests: 128`, and two processes or
  Falcon workers.

| Probe | Pass condition |
| --- | --- |
| All | A sibling connection's calls all succeed, with p99 latency, read after the body, within the larger of 2× its unloaded p99 and 25 ms. Peak RSS stays within 100 MB of the idle process. The stalled-body probe replaces the first condition |
| Rapid reset, and malformed requests | The connection ends with GOAWAY `ENHANCE_YOUR_CALM` from the early-reset or stream-error budget |
| Large field lists, valid and over the limit | The first condition judges them |
| Control-frame floods (PING, SETTINGS, PRIORITY, WINDOW_UPDATE, empty DATA) | PING floods end with `too_many_pings` or the full-queue failure. The control queue never exceeds 1,024 frames |
| HPACK bomb in one frame | Only the stream is refused over the field list limit (431, or RST_STREAM `ENHANCE_YOUR_CALM` for gRPC), and a later request on the same connection succeeds |
| HPACK bomb across CONTINUATION frames | The connection ends with GOAWAY `PROTOCOL_ERROR`, because a fragment exceeds the remaining budget or follows an exceeded list. A new connection is then served |
| Malformed HPACK input (an integer that runs on for 140 KB) | The connection ends with GOAWAY `COMPRESSION_ERROR`. A new connection is then served |
| Stalled bodies | Recommended: every stalled slot is released within `request_body_deadline` plus 1 s, and sibling calls then succeed. Default: slots stay held, and siblings are refused within their own deadline instead of hanging. This is a documented exposure, not a pass for direct exposure |
| Idle sockets | A silent handshake closes within `handshake_timeout` plus 1 s. An idle HTTP/2 connection closes within `idle_timeout` plus the drain's 5 s PING wait and 1 s EOF grace (`server_upkeep.rb:389-390`). Occupancy up to `max_connections` meanwhile stays a documented limit |
| HTTP/1 head flood (Falcon) | 431 and close at 1 MiB (#355) |

The 25 ms floor is there because 2× an unloaded p99 of a few milliseconds is
within scheduling noise. In one pilot that p99 ranged from 3 to 12 ms, so the
limit moved between 6 and 24 ms, and a process that was not attacked missed it by
0.2 ms. With every sibling call served, header blocks refused once a second gave 7
to 25 ms. The PING flood, which does hurt siblings, gave 40 ms or more. Jim
confirmed the floor as final on 2026-12-20, after the baseline: unloaded p99s were
2.4 to 8.8 ms there, and the highest p99 under an attack that has this limit was
14.2 ms.

An engine can slow its siblings several times over and stay under the floor. The
gate's report therefore lists every probe's sibling p99, before and during the
attack, for both engines side by side. That table has no limit and decides nothing.

The direct-exposure statement names the recommended configuration it was
tested with, for TLS and for mTLS. It does not cover the default
configuration, where a client can hold admission slots with stalled bodies.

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

The engine is its own gem, `connectrpc-http2`, under `gems/`, with its own
bundle, tasks, coverage and CI job like the other packages here, and usable
without the `connectrpc` gem. Its code lives in `ConnectRPC::HTTP2`
(`lib/connectrpc/http2.rb`), following the naming of the other packages. The
reason is reliability: a package that cannot see RPC code has to get its
behaviour from RFC 9113, and can be tested against other HTTP/2
implementations directly. Use by others is a benefit, not a requirement that
drives scope.

**Boundary.**

- **Dependencies:** async, io-stream, protocol-http2 (frames and `Framer`) and
  protocol-hpack. No ConnectRPC gem, async-http, Rack or protobuf.
  connectrpc-async depends on the engine, never the reverse.
- **Interface:** below. Accepting or refusing a stream, connection failure,
  reset and completion are callbacks or events.
- **Not in the interface:** `grpc?`, `exchange=`, admission, `Resource`,
  deadlines in RPC terms, Rack hooks, and `Protocol::HTTP` objects. These
  belong to the `Owned` adapter in connectrpc-async.
- **Enforcement:** a spec loads the gem in its own bundle and fails if
  `ConnectRPC` has any constant other than `HTTP2`, or if async-http is
  loaded. A second check rejects
  references to RPC, gRPC or Rack names in its `lib/`.

**Two contracts.** The engine owns protocol and message state, input buffering
and credit, its writers, its own tasks (the reader and the control writer),
failure notification and a complete shutdown. `close` stops writers, joins
those tasks and closes the IO, which is all an ordinary caller needs.
connectrpc-async's adapter owns the host's task tree, admission, processing
cancellation, route timeouts, `Protocol::HTTP` bodies and raw-first
retirement. For the last, shutdown also comes in parts: `Resource` can close
the socket itself, then `stop(error)` and join the `tasks` view.

The API was settled in phase 1a. Jim approved it on 2026-12-19, after one
Codex and one Claude review of its first version:

```ruby
# Server. The block runs in its own task per accepted stream.
connection = ServerConnection.new(io,
  settings: Settings::DEFAULT, limits: Limits.new,
  admit: ->(stream) { !busy? },                   # false sends REFUSED_STREAM
  reject: ->(r) { [[":status", "431"]] if r.reason == :header_list_size })
connection.run do |stream|
  next stream.reset(ErrorCode::CONNECT_ERROR) if stream.headers.assoc(":method").last == "CONNECT"

  stream.write_headers([[":status", "200"]])
  while (bytes = stream.read(timeout: 60))        # nil at the end; returns credit
    stream.write(bytes, timeout: 60)
  end
  stream.write_trailers([["x-checksum", "1"]])
end

# Client
connection = ClientConnection.new(io, settings: Settings::DEFAULT, limits: Limits.new)
connection.handshake(timeout: 10)
connection.start(parent: task)
stream = connection.reserve                       # no id, nothing written, never waits
begin
  stream.on_end { stream.reset(ErrorCode::NO_ERROR) } # early response: stop the upload
  stream.write_headers(fields)                    # assigns the id
  stream.write(body, end_stream: true)
  head = stream.read_headers(timeout: 30) { |interim| }
  while (bytes = stream.read(timeout: 30)) do out << bytes end
  stream.trailers
rescue StreamError, ConnectionError, UnavailableError
  retry_elsewhere if stream.wait.unprocessed?     # the engine never retries
ensure
  stream.close
end
```

"Non-yielding" below means that a call returns without suspending the calling
fiber. Starting or cancelling an Async task yields, because Async transfers to
the other fiber at once. Signalling a condition or resolving a promise does
not.

**Proof:** the gem's specs and README run this server and client through open,
body, trailers, drain and failure with no other code.

**Compliance and scope.** RFC 9113 requirements are implemented whether or
not an RPC client uses them. Optional features are added when this project
needs them. Where the RFC allows a choice, the engine takes the one that is
safest for any HTTP/2 peer, not the one that suits gRPC. Where Go (x/net,
grpc-go, connect-go) makes a concession the RFC does not, the engine makes a
similar one and documents it, so that it stays compatible with the reference
implementations ([decision 7](#jims-decisions)). Hardening can be stricter than
the RFC asks, as a configurable limit.

**Releases.** The gem can stay unreleased until the server flip, with the
`owned` selector available only in the repository. It must be published no
later than the first connectrpc-async release that depends on it, and its
README marks the API as unstable for 0.x.

#### API: public names

| Name | Built in |
| --- | --- |
| `ServerConnection`, `ServerStream`, `Rejection`, `Observer` | 1b |
| `ClientConnection`, `ClientStream` | 6a |
| `Settings`, `Limits`, `Outcome`, `ErrorCode` (integer constants only) | 1a |
| `Error`, `ConnectionError`, `StreamError`, `UnavailableError`, `StateError`, `TimeoutError` | 1a |
| `ContentLengthError` | 1b, after part 1 (Jim, 2026-12-21) |

All live in `ConnectRPC::HTTP2`. The pure model (`ConnectRPC::HTTP2::Model`) is
internal. 1a implements it for both roles, plus the value types and errors.
Connection and stream classes are specified only, without stubs.

#### API: streams, both roles

| Method | Yields | Meaning |
| --- | --- | --- |
| `id` | no | nil until a client head is committed |
| `headers` | no | The peer's validated head; on a client the final one, nil before it arrives |
| `headers_only?` | no | The peer's head carried END_STREAM. Describes the head, not the current state |
| `read(timeout: nil)` | yes | Up to 16 KiB, nil at the end of content. Returns stream credit for what it hands out |
| `trailers` | no | nil when there were none. `StateError` until the peer's END_STREAM has arrived |
| `write_headers(fields, end_stream: false)` | yes | Server: interim heads (not 101), then one final head |
| `write(bytes, head: nil, trailers: nil, end_stream: false, timeout: nil)` | yes | Returns once every byte is handed to the socket. The timer runs from the first wait without credit until a frame is admitted. Server: `head` is the final head, sent before `bytes`, and `trailers` end the response after them, each in one write with the DATA frame next to it (Jim, 2026-12-22) |
| `head_sent?` | no | Server: the final head was committed |
| `write_trailers(fields)`, `close_write` | yes | End our side. No trailers in a CONNECT tunnel |
| `close_read` | no | Discards unread and future content and returns its stream credit while the peer can still send |
| `reset(code = CANCEL)` | no | Closes now and queues RST_STREAM. Returns whether this call decided it. Sends nothing without an id. `REFUSED_STREAM` raises `ArgumentError` once `accept` returned the stream (section 8.7) |
| `close` | no | The caller is done. Resets an unfinished stream: `NO_ERROR` when the response is complete, else `CANCEL`. Runs `on_close` first, then drops the other callbacks |
| `wait(timeout: nil)` | yes | Until the stream is closed and its last frame is written or dropped. Returns the `Outcome` |
| `outcome` | no | Snapshot |
| `on_end { }` | no | The peer's END_STREAM arrived. A client uses it to stop an upload after an early response |
| `on_reset { \|code\| }` | no | The peer's RST_STREAM, also after a normal completion, until `close` |
| `on_close { \|outcome\| }` | no | Once, when the stream closes for any reason, `close` included |

- Registering a callback after its event runs it at once, in the caller.
- Once the peer's END_STREAM has arrived, `read` and `trailers` deliver the
  whole message, whichever side resets afterwards. A reset before it discards
  buffered content, and `read` raises `StreamError`.
- Content that ended short of its `content-length` resets nothing. `read`
  returns what came, then raises `ContentLengthError`, whose `declared` and
  `received` give both sizes, and so does `trailers`
  ([the message model](#the-http-message-on-a-stream)).
- A stream that is reserved or unfinished holds a concurrency slot until
  `close`, so `close` belongs in an `ensure`. A client stream that we reset
  holds its slot until the RST_STREAM is written, because the server counts it
  until then (§5.1.2).

#### API: outcomes

| Fact | Meaning |
| --- | --- |
| `result` | nil until decided, then one of the values below. The first decision stands |
| `code`, `error` | The reset code, and the error that decided it |
| `early?` | The response ended before the request did |
| `headers_received?` | Any response HEADERS arrived: interim, malformed, or after a refusal |
| `end_written?`, `reset_written?` | Our END_STREAM, our RST_STREAM, reached the socket |
| `unprocessed?` | Proof under section 8.7 that the peer did not process the request |

| `result` | When |
| --- | --- |
| `:complete` | The response's END_STREAM was received (client) or committed (server). In a tunnel, both directions ended |
| `:peer_reset`, `:local_reset` | An RST_STREAM came first |
| `:refused` | REFUSED_STREAM, or above a GOAWAY's last id |
| `:unsent` | The client head was never committed |
| `:connection_lost` | The connection ended first, or the head write failed partway |

`unprocessed?` is true for `:refused` and `:unsent` unless `headers_received?`.
It can turn false later, when a contradictory HEADERS arrives, and never true
again, so a caller that retries reads it after `wait`. `wait` ends when the
stream is closed and our last frame is written, not when the peer can send no
more, so HEADERS that arrive after the caller read the outcome cannot call a
retry back. Only a peer that breaks section 8.7 sends them. A caller that has to
rule that out waits until the connection has ended before it reads the outcome. A refusal by GOAWAY that
came before a failed head write stands, as [D3](#d3-the-state-model) says. `error` still shows
the failed write, so the adapter can keep today's narrower rule.

#### API: connections

| Method | Yields | Meaning |
| --- | --- | --- |
| `run { \|stream\| }` (server) | yes | `handshake`, `start`, a task per stream, then cancel and join those tasks and `close`. No more of those tasks run at once than our `max_concurrent_streams`; nil means no bound. nil, or the `ConnectionError`; nil also when `close` or `stop` without an error ended its handshake |
| `handshake(timeout:)`, `start(parent:)`, `accept` | yes | The parts of `run` |
| `reserve` (client) | no | A stream with no id; takes a slot, writes nothing. Raises `UnavailableError`; never waits |
| `goaway(code = NO_ERROR, debug: "")` | no | Freezes and returns the cutoff, queues GOAWAY. Never raises a cutoff. After the connection ended without one, returns the highest stream id and does nothing else; that id still follows the streams the peer opened before it left, until the reader is done. The connection goes on, whatever the code; `abort` is the way to fail it |
| `goaway_notice(debug: "")` | no | GOAWAY at 2^31-1; freezes nothing |
| `ping(payload)` | no | Queues a PING; the ACK reaches the observer |
| `flush(timeout: nil)` | yes | True once every frame queued so far is written or no longer needed, false if the connection ended first. Raises `TimeoutError` if `timeout` expires |
| `abort(code, debug: "")` | no | Connection error: closes every stream, the GOAWAY is the last frame |
| `drain(timeout:, debug: "")` | yes | Two-phase GOAWAY, then waits until no stream is open and the last frame of each is written or dropped, resets as well. A client sends one GOAWAY |
| `close(error = nil, timeout: 1)` | yes | Does not wait for streams. Writes a final GOAWAY within `timeout`, stops and joins the engine's tasks, closes the IO. Idempotent. Never waits for the calling task. Two cancels of `run`'s task while it shuts down cut a close in progress short, as its timeout would |
| `stop(error = nil)` | yes | Partial shutdown: closes every stream and runs its `on_close`, then cancels the engine's tasks. No GOAWAY; leaves the IO alone |
| `tasks`, `writers` | no | The engine's tasks; caller tasks writing or waiting for the write guard |
| `reader` | no | The task that reads, also in `tasks`; nil before `start`. Added in phase 1b: `Resource` needs it to tell the peer's own close from a local abort, and to stop reading before a drain discards input |
| `open?`, `error`, `goaway_received`, `peer_settings`, `stream_count` | no | State |
| `reusable?`, `available?` (client) | no | Can ever, and can now, take another stream. `reusable?` is false for good after either side's GOAWAY, the last id or a failure |

The bound on `run`'s tasks is for a client that resets its requests: that frees
the stream's slot at once, but the task and the content it buffered stay until it
ends. x/net has the same bound. A stream that waits for a task keeps its slot, so
the stream limit also bounds how many wait. A host that calls `accept` itself,
such as `ServerSession`, sets its own bound.

A caller that needs to know when exactly one GOAWAY or PING is written calls
`flush` in a task that it starts right after queueing the frame. Async runs a new
task at once, so nothing else can be queued before the `flush`, and later frames
do not extend it. `shutdown_spec.rb` holds this.

A frame that is no longer needed, such as the window update of a stream that
ended, is dropped and counts as written
([question 14](#open-questions-for-jim)). An expired `timeout` raises
`TimeoutError`; the frames stay queued.

The connection ends as soon as the peer's input does, as in x/net, also when the
peer shut down only its sending side. That is an error if a stream is open, or if
the last frame of one or the reply to a rejected request is not written yet. A
reset that is still queued is no error, because a peer that left does not need it
(Jim, 2026-12-20).

Two rare cases stay, for a peer whose input ends. Once `close` or the end of `run`
has begun, how the peer leaves no longer matters, so `run` returns nil even if that
cuts the blocked reply to a rejected request. And `drain` can return while the last
frame of a stream is still being written, as the connection has ended by then.

`run` gives each block the cancels it needs before it returns, however often its
task is cancelled: a first one, and a second once the connection is closed for a
block that deferred the first. When a `close` came first, `run` makes the first
cancels while that close runs or after it. A block that is writing defers its
first cancel. The second comes after the close, which shuts the socket down and
waits until no caller is writing, so no cancel cuts a block's frame. Cancels of
`run`'s task wait for that close, which a timeout bounds: one second for the close
that `run` starts, or the timeout of a `close` that came first. That one may have
none, so once its task has been cancelled twice while it shuts down, `run` cuts
the close short, as its timeout would, and returns without waiting for the blocks
to end. A block can outlive it then if it yields while it ends, as a write does
that hands its turn on to the next writer, or for good if it ignores its cancels,
such as one that rescues them or defers again after the second. Async cancels such
a block once more when `run`'s task ends cancelled.

A GOAWAY, or a lowered stream limit, can arrive between `reserve` and
`write_headers`. The limit and connection are checked again before the id is
assigned; `write_headers` then raises `UnavailableError` and the result is
`:unsent`.

#### API: callbacks

`admit`, `reject`, stream callbacks and observer methods must not yield, sleep
or do IO. They may call any non-yielding method. They run after the state change
is complete, except `Observer#frame_received` and `#reset_received` (before the
frame is applied) and `#stream_writing` (before the write). A task that writes a
frame runs none of the others between the frame's commit and the end of its
write. It runs those that wait once the write succeeded or failed, before it
hands the write guard to the next writer. While its write is blocked, another
task that changes the connection, such as the reader, runs them instead, so what
one throws reaches whichever task ran it. Each one is isolated: if one raises,
the others still run, then the connection fails once with `INTERNAL_ERROR`.

- `admit.(stream)` only decides. It runs at HEADERS time for a valid head
  within every limit. False refuses; the refusal is committed before any other
  callback sees it.
- `reject.(rejection)` may return a response head for a request the engine will
  not deliver. The response ends the stream if the request had ended;
  otherwise a reset follows.

  | `rejection.reason` | Reset with a response | Reset without one |
  | --- | --- | --- |
  | `:malformed`, `:extended_connect` | `PROTOCOL_ERROR` | `PROTOCOL_ERROR` |
  | `:header_list_size` | `NO_ERROR` | `ENHANCE_YOUR_CALM` |

- `Observer`: `frame_received`, `reset_received`, `ping_received`,
  `ping_acknowledged`, `goaway_received`, `stream_opened`, `stream_writing`,
  `credit_waiting`, `capacity_changed`, and `ended(error_or_nil)` exactly once.
  A base class, so new events do not break existing observers. Phase 1b settled
  the arguments, which hold no protocol-http2 object:

  | Method | Arguments |
  | --- | --- |
  | `frame_received` | Type number, stream id, payload length without CONTINUATION frames |
  | `reset_received` | Stream id and code of every whole RST_STREAM, right after `frame_received`, also for a closed or unknown stream. Added in phase 2a for the load soak |
  | `ping_received`, `ping_acknowledged` | The payload. The answers to `drain`'s own PING and to the ones that measure bandwidth are reported as well |
  | `goaway_received` | Last stream id, code, debug data |
  | `stream_opened` | The `ServerStream` that `admit` took |
  | `stream_writing` | The stream, the frame's type number and length |
  | `credit_waiting` | The `ServerStream` whose `write` is about to wait for credit, once per wait, outside the write guard. Added in phase 2a for the load soak |
  | `capacity_changed` | The new `stream_count`, which fell |
  | `ended` | The `ConnectionError`, or nil. Always the last event |

#### API: cancellation and errors

- `Task#cancel` on a writing task stops before the next write or finishes the
  current one. `Async::Task#with_timeout` raises into the fiber and is not
  deferred, so around a write it can cut a frame and fail the connection. Use
  `timeout:`, or cancel a child task.
- `run`: a block that raises resets its stream with `INTERNAL_ERROR` and the
  error surfaces in that task. Its own stream's `StreamError` and
  `ConnectionError` are swallowed, so a peer cannot fill the log with resets,
  and so is its `ContentLengthError`.
- `ConnectionError` and `StreamError` have `code`, `remote?` and `cause`.
- A received field value may start or end with SP or HTAB, which RFC 9113
  section 8.2.1 calls malformed. Go's httpguts accepts it, and so does #366.
  The engine refuses to send such a value.
- Invalid outgoing fields raise `ArgumentError`; a call the state forbids
  raises `StateError`. Neither changes the stream.

#### API: values

- `Settings.new` is the RFC's initial values, which is what a peer that omits a
  setting means. `Settings::DEFAULT` is ours: 100 streams, 64 KiB header list,
  push off.
- `Limits`: local values that are not SETTINGS. In 1a: `connection_window`
  65,535 and `control_frames` 1,024. 1b adds `frame_write_timeout`. 2a adds
  `control_timeout` and `control_write_timeout`, which are
  `frame_write_timeout` unless given (nil means no bound), and
  `receive_window_limit`, nil by default: only a value above
  `initial_window_size` lets the receive windows grow. 3 adds `stream_errors`,
  1,024 (D5). Closed stream memory
  stays internal (open question 5).
- Local settings are fixed at construction, but for `initial_window_size`, which
  growth raises.
- Both constructors take `clock:`, monotonic by default ([D5](#d5-the-hardening-policy-set)).

#### API: the D1 seam on it

| Seam need | Here |
| --- | --- |
| Setup before upkeep, reader after it | `handshake`, build `ServerUpkeep`, `start` |
| `reserve_admission`, `refuse_admission(request, written)` | `admit`; `on_close` feeds the adapter's queue, whose task calls `wait.reset_written?` |
| `processing_cancellation` | `on_close`, and `on_reset` for a late CANCEL |
| `bound_input`, `bound_output`, `reclaim_input`, `finish_input` | `read(timeout:)`, `write(timeout:)`, `close_read` |
| 400, 431, 501 | `reject`; plain CONNECT through `accept` |
| `run_drain` | `goaway_notice`, `ping`, `flush`, `goaway`, `flush` |
| `control_timeout:`, `write_timeout:`, `windows[:limit]` | `Limits#control_timeout`, `#frame_write_timeout`, `#receive_window_limit` |
| `too_many_pings` | `abort(ENHANCE_YOUR_CALM, debug:)`, `flush` |
| `Resource` raw-first retirement | Close the socket, `stop(error)`, join `tasks` and `writers` |
| Pool retirement | `Observer#ended`, `reusable?` |
| `reserve_stream`, `send_request`, `ClientOutcome` | `reserve`, `write_headers`, `outcome` |
| gRPC fields, `exchange=`, `Protocol::HTTP` objects | Adapter only |

Additive later, so not decided now: computing the head under the guard (a
deadline header that is not stale after a queue wait, phase 6) and receive
window growth (phase 2).

### D10. Gem versions

Today all twelve gems share one version: one root Release Please component,
one `v0.x.y` tag and one changelog
([releasing](../releasing.md#one-version-train)), and
[support](../support.md#match-the-connectrpc-package-versions) requires the
same version of every gem. Jim raised `connectrpc-http2` as the point to
start allowing different versions, and chose option B below on 2026-12-19
([decision 5](#jims-decisions)). Release Please supports that: a package
entry per gem, component tags, `exclude-paths`, and the `linked-versions`
plugin for groups that stay in step ([manifest docs,
17.6.0](https://github.com/googleapis/release-please/blob/v17.6.0/docs/manifest-releaser.md)).
This repository's own release tooling does too since phase 3b.

| Option | For | Against |
| --- | --- | --- |
| **A. One train**, with the engine in it | Least tooling work: one more name in the train's inventories, archive counts and checks | The engine gets a release for every RPC change, and its 0.x minor bumps carry RPC breaking changes. Users outside ConnectRPC cannot read its version |
| **B. One train plus an independent engine** (chosen) | The engine's version describes the engine. The twelve existing gems keep the same-version rule, which they need: "native packages also use private core implementation" (support.md) | Release tooling must handle two release units |
| **C. A synced core group**, with integrations (OTel, Prometheus, Yabeda, Health, Sentry, Hyper) independent | Integrations release only when they change | Each integration must first stop using private core code, or state and test a range of core versions |
| **D. Every gem independent** | Versions always reflect changes | C's cost for the Async, Falcon, Rack and Rails packages too, plus a compatibility matrix to support and test |

B fits because the engine is the only gem with no dependency on
core. It also builds the multi-unit tooling that C and D need, so moving an
integration out of the train later becomes a decision per gem, made once its
use of core is public API only. That decision is not part of this plan.

What B needs before the engine's first release. [Phase
3b](#phase-3b-release-tooling-for-a-second-release-unit) built the tooling;
[releasing](../releasing.md#release-units) describes it and the steps that
remain:

- **Release Please:** a second package, `gems/connectrpc-http2`, with its own
  changelog and a `connectrpc-http2-v0.x.y` tag, and that path in the root
  package's `exclude-paths`, so engine commits do not release the train. Each
  unit has its own release PR, config and manifest. `typecheck` and `docs/plans`
  are excluded too, because engine changes usually touch them.
- **Preparation:** `release-please.yml` and `release_preparation.rb` work per
  unit, and keep the rule that release-branch content is read as data, never run
  with the App token.
- **Candidates:** paths and records carry the unit's name, so two units with
  the same version and commit do not collide. The publisher's tag check and
  `release.yml`'s triggers are per unit, and the Hyper platform gems stay a
  requirement of the train only.
- **Order:** the engine is released and verified on RubyGems.org before a
  train release introduces or raises its minimum. Workflow concurrency is per
  tag and does not order them, so the train's publisher checks that the engine
  version it needs exists. Raising the range for an engine minor release is an
  open point for phase 4: the repository's path bundles cannot resolve between
  the two PRs ([releasing](../releasing.md#order-between-units)).
- **Dependency:** gemspecs derive internal requirements from their own
  version (`local_requirement`). connectrpc-async names the engine's range
  explicitly instead, `~> 0.x.y` with the tested release as its floor. The
  `floors:*` and `canary:*` tasks skip every local `connectrpc-*` gem
  (`dependency_floors.rb:57-58`, `dependency_canary.rb:109`), so
  `release:compatibility` runs connectrpc-async against the lowest and the
  newest allowed engine.
- **Until the first release:** repository bundles use the engine by path.
  The published connectrpc-async does not declare it, and its `owned` selector
  raises a clear error when the gem is missing. Package checks prove that the
  built connectrpc-async works without it.
- **Support:** the same-version rule names the train's gems and excludes
  `connectrpc-http2`, whose supported range is the gemspec's. The engine's
  first release includes its public signatures, its surface inventory and the
  installed signature check.

## Phases

Each phase is one PR the coordinator can hand to a worker. Line estimates
cover production code and are inferred unless marked measured.

| Phase | Needs |
| --- | --- |
| 0a harness and baselines | nothing |
| 0b specs on the seam | 0a. #352, #353, #354 and #356, which edit `connection.rb`, have all merged |
| 0c seam and adapter | 0b |
| 1a engine gem, pure model | #354 and #356 (both merged), whose units move in. Independent of 0b and 0c |
| 1b server prototype | 0c, 1a |
| 2a, 2b server parity | 1b |
| 3 hardening | 2b |
| 3b release tooling | 1a |
| 4 server flip | 3, 3b |
| 5 delete server half | a release after 4 (open question 7) |
| 6a, 6b client | 4; 6a can overlap 5 |
| 7 client flip, 8 final deletion | 6b, then 7 |

### Phase 0a: harness and baselines

- **Scope:** the `async:hardening` probe task and its contract; the Async
  client memory workload; the bench's engine variant field; the per-example
  inventory ([D7](#d7-conformance-and-tests)); the `Protocol::HTTP::Request`
  methods protocol-rack and Falcon call. No library changes.
- **Evidence:** upstream-engine results for every gate item, from which the
  gate's thresholds and configurations are fixed: the
  [baseline](../../bench/results/2026-12-20-h2-engine-baseline/findings.md)
  of 2026-12-20.
- **Delivery:** two PRs. The first has the probes, their
  [contract](hardening-probes.md) and the engine field, the second the client
  memory workload, the inventory, the method list, the baselines and the
  fixed gate values. The thresholds in [D8](#d8-migration) are final.

### Phase 0b: specs on the seam

- **Scope:** the spec-only seam probes and the observation hooks the load
  soak needs; move server specs off instance variables, engine stubs, direct
  engine construction and engine subclasses onto them; the engine assertion
  each dual-engine spec makes; tags from the inventory. No library behaviour
  change.
- **Evidence:** `async:verify`, `falcon:verify`, `bench:load-soak` controls
  replay on the moved hooks.
- **Size:** about 100 lines of library hooks plus spec edits across the
  roughly 40 files in [specs below the seam](#specs-that-reach-below-the-seam)
  (inferred).
- **Probes.** `spec/support/engine_probe.rb` in the Async gem is the only way
  a server spec of the Async and Falcon suites reaches an engine's internals.
  `spec/support/engine_probe/upstream.rb` is the only file that knows today's,
  and documents what each probe promises. Phase 1b adds one such file for the
  owned engine and lists it in `EngineProbe::ENGINES`. Specs may call the D1
  seam methods and a stream's `id` directly.
- **Engine assertion.** The probe records every server connection a Host,
  ServerSession or Falcon worker process makes, when its `Resource` takes it.
  After each example whose inventory entry says `engine: any` and a server
  role, the suite fails the example unless the engine named by
  `CONNECTRPC_ASYNC_H2_ENGINE`, by default `upstream`, served all of them and
  there was at least one.
- **Observation hooks.** `Internal::EngineObserver`
  (`lib/connectrpc/async/engine_observer.rb`) has the seven points the load
  soak counted by prepending to engine classes. A connection keeps the
  observer it was built with. Without one, each point costs a nil check, and
  none is on the path of a DATA frame.
- **Left for phase 6.** These specs still reach into our client's connection,
  because a probe for it would design the client seam: `client_send_spec.rb`,
  `connect_reset_spec.rb`, `refused_retry_spec.rb`,
  `connection_admission_spec.rb`, `connection_reroute_spec.rb`,
  `half_open_spec.rb`, `grpc_frames_spec.rb` (crossed responses),
  `soak_harness_spec.rb` (undelivered input), and the client half of one
  example each in `get_spec.rb`, `grpc_outgoing_fields_spec.rb`,
  `stream_cleanup_spec.rb` and `teardown_outcome_spec.rb`. The unit
  examples of `BDPEstimator`, `WriteWatchdog` and the pinned reader lifecycle,
  and `upstream_contract_spec.rb`, test today's engine only and stay
  `engine: upstream`. Examples of the owned adapter's own seams, which no
  peer can drive on today's engine, are `engine: owned` and run only when it
  is selected.
- **Outside the two suites.** These still reach into the upstream engine and
  have to move before they run on the owned one: wire holds in the
  OpenTelemetry gem's `completion_spec.rb`, `native_spec.rb` and
  `streaming_spec.rb` and the Sentry gem's `native_spec.rb`, the health gem's
  `async_host_spec.rb`, and the lifecycle campaign's
  `soak/support/sampler.rb` and `stuck_frame_soak.rb`.

### Phase 0c: the seam and the `Upstream` adapter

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
- **Built:** the selector, the factory and the seam's contract in
  `lib/connectrpc/async/h2.rb`; the seam methods of
  [D1](#d1-the-engine-seam) on today's classes; `Resource`, `ServerSession`,
  `ServerUpkeep`, `KeepaliveMonitor` and `Application` calling only those.
  `Ingress` and `RackGuard` already did. The control writer and the write
  watchdog now belong to `ServerConnection`, and `ServerUpkeep` keeps policy
  only. The library diff is 332 added and 196 removed lines; about 50 of the
  added ones are the contract's comment, and 40 moved within a file.
- **Cost,** counted from the code:
  - Per connection: no new object that stays. The control writer and the
    watchdogs are built before the preface instead of after it, so a connection
    that fails its setup now builds them too.
  - Per request: the same calls, apart from a marker module in place of a class
    in one type check.
  - Per DATA frame written: two calls to time the write instead of five, because
    they no longer pass through `ServerUpkeep`. A received frame that returns
    connection credit saves two forwarding calls and an array.
- **Still naming upstream outside the adapter,** which is `connection.rb`,
  `h2.rb` and the control writer and watchdog in `server_upkeep.rb`:
  - `upstream_contract.rb`, whose job it is. `header_list.rb` raises
    protocol-http2's `ProtocolError`, and belongs to the engine
    ([D6](#d6-what-is-reused-and-what-it-needs)).
  - `ServerUpkeep#violate` takes the ENHANCE_YOUR_CALM code from protocol-http2,
    whose value is the RFC's.
  - The client until phase 6: `transport.rb`, and `internal.rb`, which maps
    `Protocol::HTTP2::Error` to a failure reason.
  - Test tools. `conformance/native_observation.rb` prepends to `RequestStream`
    and `scripts/window_benchmark.rb` to `ServerConnection`, so both observe
    nothing on the owned server. `bench/lib/hardening/stats.rb` prepends to
    `ControlWriter`, and the lifecycle campaign's sampler reads `streams` and
    `writers`.
- **For phase 1b:**
  - Adding `owned` to the selector makes it valid while the client still uses
    upstream. Conformance, h2spec, interop, the lifecycle campaign and the
    browser fixture must then name or check the engine of the role they test.
  - D9's `tasks` does not say which task is the reader. `Resource` needs
    `reader_task` to tell the peer's own close from a local abort, and to stop
    reading before a drain discards input.
  - `violate` and `refuse_admission` may yield, and D9's callbacks must not, so
    the adapter calls them from a task of its own. `ping_violation?` and
    `reserve_admission` never yield.
  - Dispatch returns `REFUSAL` only on a connection or session that is already
    retiring, because admission refuses at HEADERS. D9 raises `ArgumentError`
    for REFUSED_STREAM after `accept`, so the adapter ends such a stream with
    another code. Its socket has failed, so the peer sees neither.
  - A GOAWAY or PING handle covers the frames queued up to that call.
    `violate` waits on it from a later task, where a bare `flush` would also
    wait for frames queued in between.

### Phase 1a: the engine gem and its pure model

- **Scope:** the engine gem's skeleton (bundle, tasks, CI job, boundary
  checks) and its API, settled from the [D9](#d9-a-standalone-engine-gem)
  sketch. In it, with no sockets: the connection, stream and message states,
  the outcome record, the closed-stream table, the publication rules, the
  frame rules, #354's collector, #356's validator and the `content-length`
  check; the contract rows for `Framer` and protocol-hpack.
- **Evidence:** the frame-sequence property test against a reference model
  written from the tables in D3, for both roles; the bounded collector
  property; specs for every row of the RFC mapping, closed-stream, message and
  publication tables, including several outstanding SETTINGS changes with
  HPACK table reductions and increases; the boundary checks.
- **Size:** 650 to 950 lines plus package files. Basis (inferred):
  protocol-http2's `stream.rb` is 470 measured lines and its `connection.rb`
  673; the model replaces most of the first and the frame dispatch of the
  second, and adds the message states and the outcome record.

- **Built:** about 1,450 lines of code, more than estimated: the estimate did
  not count the value types, the control queue, the settings bookkeeping or the
  client role's sending half. Both properties run in `http2:test`, because the
  model lives there. Decisions made on the way:
  - A `content-length` with no content (a request or response whose head has
    END_STREAM) is malformed, as §8.1.1 says. x/net's server accepts it. The
    engine does not, because forwarding a length that the content does not have
    is how requests get smuggled through an HTTP/1.1 hop, such as the Rack
    fallback behind a proxy.
  - A response may repeat an identical `content-length`, as RFC 9110 §8.6 allows
    and x/net's client does. A request may not, as today.
  - A reserved stream that the connection can no longer open stays reserved
    until it is reset or the connection ends, and is then `:unsent`.
  - `:refused` is an outcome only the server can cause. A client that resets with
    REFUSED_STREAM is `:local_reset` there and `:peer_reset` on the server.
  - Our stream and header list limits apply from the start, before the peer has
    seen them, as in x/net. Other settings wait for publication or the ACK.
  - An error GOAWAY names the last stream that passed the header list limit, so
    a request turned away for its size stays safe to retry.
  - A HEADERS frame counts as evidence against a retry when its header arrives,
    also if its block cannot be decoded or the Framer fails on the rest of it.
    The Framer's error does not say which frame that was, so the reader of phase
    6a passes what the public `Framer#read_header` returned. That is the first
    frame of a field block. HEADERS for another stream that break into an
    unfinished block end the connection without counting for that stream. If the
    server had refused it, the request stays safe to retry, on the server's own
    word.
  - `remote_ended` is reported before `stream_closed`, also when a callback ends
    our side first. After a callback reset or released the stream it is not
    reported, unless END_STREAM had already closed the stream before a reset.
    `ended` is reported once, but events that the same step caused can follow it.
  - Our decoder accepts a table up to the largest size we published, before the
    ACK, as x/net does.
  - Our initial SETTINGS and WINDOW_UPDATE are queued whatever the limit on
    control frames is, and count against it until the writer takes them.
  - The engine checks `:authority` only for being present on CONNECT, and leaves
    its syntax, and a `host` field that differs from it, to the application.
    x/net does the same. Phase 2's adapter must take the authority from
    `:authority`.
  - On sending, the engine refuses malformed HTTP/2, not every misuse of HTTP: a
    `content-length` on a 204, content on a 205 or a status of 600 pass, as in
    x/net.
  - The sink must not raise: an exception from inside a `commit_*` call loses a
    frame that HPACK has already encoded. Phase 1b isolates every callback.

### Phase 1b: server prototype on h2c and TLS

Two parts: the engine gem's server runtime, then the adapter that puts it
behind the seam.

#### Part 1: the engine gem's server runtime

- **Scope:** `ServerConnection`, `ServerStream`, `Rejection` and `Observer` over
  the model, on h2c and TLS: the reader with the scheduling checkpoint, the
  write path under the guard, the control writer, the write watchdog, static
  receive windows with consumption-bounded input, callbacks, drain and shutdown.
- **Evidence:** the README's server, which is D9's sketch, run as written by a
  spec and by an `x/net/http2` client; that client against the gem's echo server
  over h2c and TLS (`http2:interop`); h2spec against the same server
  (`http2:h2spec`), which meets the [target](#h2spec-target) with 145 of 147 on
  both transports and both Rubies; socket-level specs for flow control,
  callbacks, cancellation, shutdown in every state and leaks.
- **Built:** about 1,140 lines of code and 380 of comments, more than the 700 to
  1,000 estimated. The model changes take about 150 of them. The rest of the
  excess is the approved API itself (two public classes), shutdown from every
  state and under cancellation, and the watchdog's second job, the control
  queue's deadline. Decisions made on the way:
  - The model now remembers the stream of the one frame that is being written.
    Looking it up by id lost `end_written?` when `on_close` closed the stream
    during its last write.
  - The error that closed a stream is kept apart from its outcome. After an
    early response the outcome stays `:complete`, but `read` still raises.
  - Application callbacks run from one queue per connection after the model's
    step, never while a frame is written. When one raises, the others still run.
  - `accept` retires the connection once the client sent GOAWAY and no stream is
    left, with a GOAWAY of its own. Until then, streams that the client still
    opens are served, as in x/net.
  - `close` sends no second final GOAWAY when `goaway` or `accept` already sent
    one. `close(error)` sets the connection's error, and the GOAWAY it sends is
    still NO_ERROR. `abort` is the call that sends a code.
  - After `close`'s GOAWAY the peer has one second to leave, as x/net's
    `goAwayTimeout`, so a TCP reset does not destroy the GOAWAY.
  - A transport that is reset after the peer's GOAWAY with NO_ERROR, with no
    stream open, is a clean end. After a GOAWAY with another code, a connection
    that ends without an error of its own reports that code, also from `close`
    and `stop`.
  - A committed frame is written, or the connection ends, whatever leaves the
    write: an exception, a cancel, or an observer's `throw`.
  - A callback that raises something other than a StandardError, such as
    `Async::Cancel`, or that uses `throw`, does not keep the other callbacks or
    any step of the shutdown from running. Only then does it reach the caller.
  - The connection ends when its reader or its control writer ends for any
    reason, such as a cancel from outside.
  - The task that closes the connection also cancels `run`'s blocks. Each cancel
    yields, and `run`'s own task can be cancelled there any number of times.
  - The model drops its streams when the connection ends. A stream that the
    caller holds keeps its outcome and the content that arrived.
  - A single header string over the field list limit is a connection error, as in
    the bounded collector, so `reject` never sees it. `reject` gets a list whose
    sum is over the limit.
  - Two writers whose writes never block do not alternate after each frame. The
    semaphore resumes the next writer inside `release`, before the first one is
    back in the queue, so one of them can write several frames in a row. A
    blocked write restores the order.
- **No randomized runtime test.** A trial ran about 7,500 random scenarios over
  socket pairs on both Rubies (handlers that write, read, cancel, reset and
  raise, against a peer that checks windows and states). It found nothing. The
  model's property test and the specs above cover what it could show, so the
  gem does not carry it.
- **Cost,** measured against a plain async-http 0.105.0 server in the same
  process layout, on 3.4.12. On 4.0.9 the figures are within about 10% of these,
  except that async-http sends a frame in 23 us:

  | Per | Objects | Ruby method calls | Server CPU |
  | --- | --- | --- | --- |
  | Request with a 6-byte response | 135, async-http 167 | 540, async-http 455 | 162 us, async-http 178 us |
  | 16 KiB DATA frame received, 64 KiB windows | 21, async-http 13 | 185, async-http 86 | 70 us, async-http 45 us |
  | The same, 1 MiB windows | 11, async-http 7 | 103, async-http 51 | 30 us, async-http 17 us |
  | 16 KiB DATA frame sent | 9, async-http 10 | 71, async-http 52 | 27 us, async-http 28 us |

  Async-http checks less of what arrives than this engine, and connectrpc-async
  adds its own checks on top of it. The same client against today's
  `ConnectRPC::Async::ServerSession`, with fixed windows of the same size and a
  plain callable as its application, on 3.4.12:

  | Per | Objects | Ruby method calls | Server CPU |
  | --- | --- | --- | --- |
  | Request | 223 | 890 | 310 us |
  | 16 KiB DATA frame received, 64 KiB windows | 31 | 213 | 84 us |
  | The same, 1 MiB windows | 13 | 86 | 31 us |
  | 16 KiB DATA frame sent | 11 | 95 | 34 us |

  These include the session's own work, such as admission and a handler task for
  each request, which the adapter will add to this engine too. So the engine costs
  no more CPU than today's for each DATA frame, and the
  [gate](#gono-go-gate-for-flipping-the-default) has to settle requests. Receiving
  with small windows is the path to watch. No single method dominates its cost.

#### Part 2: the `Owned` adapter

- **Scope:** the adapter that dispatches through the seam. Out of scope: BDP
  growth, drains, keepalive, the Rack fallback's delivery order, raw-first
  retirement beyond abort, the timers.
- **Evidence:** h2spec meets the [target](#h2spec-target) on Async h2c and TLS;
  the examples the [inventory](#the-existing-suites) marks
  `prototype: true` pass on the owned engine. They come from
  `unary_spec.rb`, `streaming_spec.rb`,
  `ingress_spec.rb`, `hosted_ingress_spec.rb` (with the #156 shared-credit
  example), `receive_window_spec.rb` with dynamic windows off,
  `connection_credit_spec.rb`, the server examples of `grpc_frames_spec.rb`,
  and the peer reset and output stop examples of `server_data_credit_spec.rb`.
  The examples that guard the review corrections are in the set as well:
  `owned_adapter_spec.rb` and `server_stream_end_spec.rb`, the two trailer
  resets of `header_list_size_spec.rb`, the six `fallback_close_retirement_spec.rb`
  examples that a stopped output's body close passes (a close within
  `close(grace:)`, under a cancelled session owner, releasing an admission
  slot, one deferred cancellation forced once, and the two closes that start
  once retirement ends a body read), and "holds a fallback's slot while its
  body closes after END_STREAM" (`fallback_delivery_window_spec.rb`).
  `connect_reset_spec.rb` has no server examples. A non-gating CI lane.
- **Size:** `lib/connectrpc/async/owned.rb` has 548 lines of code and 80 of
  comments (721 with blank lines), after the review corrections. `Connection`
  takes 217 lines of code: 84 for the seam's connection methods and 133 for
  admission, dispatch, a request's cleanup, the end of serving and the work
  queue. `Stream` takes 220: 157 write the response as today's
  `ResponseOutput` does (the head, the body task, trailers, the body's close on
  failure, its stop under retirement, the gRPC field checks) and end the
  stream (refusal, resets, request trailers and their gRPC limit, release),
  and 63 hold its state, read its input and build its request. The request
  and its body take 37, the error mapping and flush handles 41, the observer
  18, and the refusal handle and field conversion 15. The gRPC field rules it shares with upstream live in
  `lib/connectrpc/async/grpc_fields.rb`.
- **What it must know:**
  - Phase 0c's list [for phase 1b](#phase-0c-the-seam-and-the-upstream-adapter)
    still applies, except that `reader` now exists.
  - Callbacks can run in any fiber that calls the engine, often the reader. They must
    not yield, so work that can wait belongs in a task of the adapter's.
  - `on_close` can run before the stream's last frame is written. Delivery facts
    come from `wait`.
  - `stop` cancels the engine's tasks and leaves the socket open. For raw-first
    retirement, shut the socket down, call `stop(error)`, join `tasks` and
    `writers`, and close it last. Closing it first raises into those fibers on
    Ruby 4, and does not wake them on 3.4.
  - A second cancel, or `with_timeout` around a write, can cut a frame and end
    the connection. Use `timeout:`, or cancel once.
  - A call on a stream of a lost connection raises the connection's error, so the
    adapter maps `ConnectionError` as well as `StreamError`.
- **Unblocks:** phase 2. If the prototype cannot meet the h2spec target or
  the spec list, stop and report before phase 2.
- **Built:** `CONNECTRPC_ASYNC_H2_ENGINE=owned` serves the server role on the
  engine gem through `Internal::H2::Owned` (`lib/connectrpc/async/owned.rb`)
  and leaves the client role on `upstream`. Decisions made on the way:
  - The selector requires the engine gem only when `owned` is selected. The
    gemspec does not name it; the Async Gemfile has it as a path gem, so
    `async:package` checks that an installed archive runs without it and that
    `owned` then fails with a `LoadError` naming it. Since phase 2b the Falcon,
    OpenTelemetry and health Gemfiles have it too.
    `CIScope::OPT_IN_PATHS` keeps the path gem out of Async's
    dependents, so an engine change selects the jobs with an owned lane, not
    every Async consumer.
  - Callbacks never yield. What may wait (a refused stream's admission, a PING
    violation, stopping an output task) goes to a queue that the adapter's work
    task drains; `start_control` starts that task. Since phase 2a, the adapter's
    reader task decides what the end of the connection means for the resource
    ([below](#phases-2a-and-2b-server-parity)).
  - A GOAWAY or PING handle is a promise that a transient task resolves with
    `flush`. `goaway` with a code other than NO_ERROR is `abort`. Retirement
    flushes the terminal GOAWAY for at most one second, as the engine's
    `close` does, before the resource shuts the socket down; `close!` is
    `stop(error)` and `finish_close` is `close`.
  - Writes use `timeout:`, and on a live connection an output task is
    cancelled at most once, by a peer's reset or an abnormal close. The
    exception is upstream's too: during a forced raw abort
    (`Resource#finished?`, whose retirement shuts the socket down before it
    cancels the workers), `force_output` may cancel an output task a second
    time, which can cut a frame write on the socket that is already shut
    down.
    Engine errors become the protocol-http2 and protocol-http errors that the
    host already handles, so `ServerSession`, `Ingress` and `Application` did
    not change.
  - The engine refuses no stream it has accepted with REFUSED_STREAM, so the
    session's `REFUSAL` resets with CANCEL.
  - Request bodies are `Owned::Input`, which reads from the engine stream on
    demand, not `Ingress` ([D1](#d1-the-engine-seam)). It lets go of the
    stream at its end, the stream's first error and its close, as
    `Ingress#retire` and `close` do; every read after an error raises that
    error again. Every error a read of the stream raises is the stream's, so
    a connection the engine lost ends the body too. A caller's own timeout or
    cancel interrupts a read and ends nothing.
  - A lost connection's error carries its cause: the socket's error, which
    passes through, or the engine's own, which is mapped. The write
    watchdog's `TimeoutError` becomes an `IOError`, the class today's watchdog
    raises, for the body and for `retirement_error`.
  - Content that ends short of its `content-length` raises today's
    `EOFError` ("Expected N bytes, M bytes short!") from the body, never a
    clean end, whether DATA or an empty END_STREAM DATA frame ended it.
  - A stream that closes before `accept` returns it (a peer's HEADERS and
    RST_STREAM read together, as in a rapid reset) leaves the connection's
    stream table at once. An accepted stream stays until its worker, and so
    its response output, finished.
  - A stream that completed normally keeps its output task: only an abnormal
    close stops it, so a body whose `close` yields after END_STREAM finishes
    before delivery is reported, as in `ResponseOutput#finish_body`. A
    worker that retirement cancels stops its output as upstream's
    `stop_output` does: once, and once more if that started the body's
    close, so that a close deferring cancellation is forced through once, and
    it waits for the output before it finishes.
  - Delivery comes from the stream's `wait`: `reset_written?` for a refusal,
    `end_written?` for a response. The exchange finishes in an `ensure`, also
    when the worker is cancelled while it waits.
  - A gRPC request's trailers over `GRPCProtocol::FIELD_LIMIT` reset the
    stream with ENHANCE_YOUR_CALM as they arrive, as today, and the body's end
    raises instead of exposing them, where today it ends cleanly without them. The engine's `max_header_list_size` alone
    admits them when it is set above 65,536. Content short of its
    `content-length` takes precedence (see the differences below).
  - Connection errors that the engine's model detects itself, with no
    protocol-http2 cause (a flow-control violation, the control queue's
    overflow), reach `retirement_error` and the bodies as protocol-http2
    errors, through the same mapping as stream calls.
  - An item of the work queue that raises ends the work task, which Async
    reports as before, and a new task takes the items after it.
  - `retiring?` reads `Resource#raw_failed?`, which became public for it; the
    upstream connection reads it the same way ([D1](#d1-the-engine-seam)).
  - Both engines check a gRPC request's field block size against
    `GRPCProtocol::FIELD_LIMIT` and detect `application/grpc` content types,
    compared as opaque bytes, through `Internal::GRPCFields`. Upstream's
    detection on a received head (`Stream#receive_initial_headers`, both
    roles) keeps its own comparison of the decoded values, since `downcase`
    raises on a value that is not valid UTF-8 and the opaque comparison
    would not, which would change upstream's errors.
  - The spec probe's connection window is 65,536, so a probe connection sends
    `WINDOW_UPDATE(1)` at once (`connection-credit` below). With 65,535, a
    peer that spends the whole RFC window before any credit is published gets
    a FLOW_CONTROL_ERROR, because the engine counts only credit it has
    written.
  - The engine gem changed one message: a padding error reads "The padding
    exceeds the frame". The prototype example "keeps native malformed-padding
    errors for request input" (`ingress_spec.rb`) matches the error with
    `/padding/`, which upstream's message meets and "Padding exceeds the
    frame" does not.
- **Approved behaviour changes,** three kinds more in the inventory:
  `peer-reset-discard` (a peer's RST_STREAM before END_STREAM, NO_ERROR
  included, ends the request body with that error and drops what was not read;
  two `ingress_spec.rb` examples), `connection-credit` (a connection window
  above 65,535 is sent at once; two examples) and `credit-coalescing` (a
  stream WINDOW_UPDATE takes all the credit due when it is written, so up to
  a quarter of the window can stay unsent, as in x/net; one example,
  "accounts padding-only request credit", which expects the credit sent and
  pending to add up to 131,072 with less than 16,384 pending). Each example
  branches on `engine_change?` and states the owned engine's expectation.
- **Client-visible differences** beyond those kinds, each a phase 2 decision:
  - Not one after all: the session's `REFUSAL` resets with CANCEL, which clients
    do not retry, but no client gets that reset. Phase 2b measured it
    ([below](#phases-2a-and-2b-server-parity)).
  - A gRPC request over the header list limit whose `content-type` comes after
    the limit got 431 instead of RST_STREAM(ENHANCE_YOUR_CALM), because the
    engine's `Rejection` drops the fields past the limit. Phase 2b fixed it with
    `Rejection#content_type`.
  - A request with two `content-type` fields got 415 instead of 400. Phase 2b
    fixed it.
  - A gRPC request whose content ends short of its `content-length` and whose
    trailers are over `GRPCProtocol::FIELD_LIMIT` is not reset with
    ENHANCE_YOUR_CALM. The engine's `trailers` raises the short content's
    error before it returns the fields, so the adapter cannot measure them:
    the fields never reach the application, and the body raises the short
    body's `EOFError`, so the request still fails. Today's engine resets the
    stream as the trailers arrive. Measuring them would need an engine API
    change. `owned_adapter_spec.rb` states it.
  - Malformed or duplicate `content-length` resets the stream with
    PROTOCOL_ERROR before dispatch (the `content-length` kind).
  - After a peer's GOAWAY on a connection with no open streams, both engines
    close at once. The owned one sends its own GOAWAY first
    ([below](#phases-2a-and-2b-server-parity)).
- **Left for later phases then, and built since:** raw-first retirement beyond
  abort came in part 1 of [phase 2b](#phases-2a-and-2b-server-parity), the Rack
  fallback's delivery order, HEAD and body timeouts in part 2, and gRPC-Web and
  Falcon in part 3. Receive window growth,
  two-phase drains, `ServerKeepalive` enforcement, `control_timeout`, the 100 ms
  control write and the receive window spec probes came in
  [phase 2a](#phases-2a-and-2b-server-parity).
  The gRPC field limits on outgoing heads and trailers pass their examples.
- **Evidence** (2026-12-21, Ruby 3.4.12 unless stated): the prototype set
  passes 79 of 79 on owned on 3.4.12 and 4.0.9, with the engine assertion on.
  `async:h2spec:owned`: 145 pass, 2 fail, 0 differences on both Rubies. Owned
  server conformance: Connect gzip 246 of 246 and identity 262 of 262 in
  each of 7 runs after the review corrections; gRPC 305 and 265 of 265
  before them. The full owned `async:test`, file by file: 156 failures on
  3.4.12 and 157 on 4.0.9, grouped below. Upstream `async:verify` and
  `falcon:verify` pass unchanged. A leak check of clean closes, client
  resets, vanished clients and aborts shows no growth over 1,000 rounds.
  Before the review corrections, a 20-second owned load soak passed the
  transport and Async lanes and reported the four refused lanes as not run,
  and the bench, interleaved upstream and owned over `host-connect-1k-c8` and
  `host-grpc-1k-c8`, h2c and TLS, found that owned serves 1.5% to 9.2% more
  calls per second at 1.4% to 8.4% less host CPU per call.

### Phases 2a and 2b: server parity

- **2a (built):** BDP receive windows, two-phase drains, `ServerKeepalive`
  enforcement, connection observations, and the two host values that the
  engine's `Limits` did not have: keepalive's `control_timeout`, and 100 ms for a
  control frame's own write ([D4](#d4-flow-control-and-write-scheduling)).
- **The end of a connection in a drain (2a).** A drain is clean only if the peer
  left and lost nothing, with today's verdict as the reference. The adapter
  notes the first event that ends the connection, with whether it cut off any
  work, and no later event changes that. A GOAWAY with an error code during a
  drain is such an event, and there any work that is left counts, such as a
  handler or its cleanup. A stream is open until its last frame is written, and a
  peer that sent GOAWAY has left once no stream is open, also if the drain starts
  only after that. An end that the engine's reader found reaches
  `Resource#abort` from the adapter's reader task, which `abort` takes for the
  peer leaving. A failure of ours, such as a write bound or a failed write,
  reaches it from a task of its own. After a peer's GOAWAY that ends a drain, the
  adapter stops only the engine's reader, so a control frame that is being
  written finishes, or fails at its own bound; today's has only the drain's
  grace left then. Differences from today's:
  - A GOAWAY with an error code ends today's connection at once. The owned engine
    still serves the streams that are open. If it came before the drain, today's
    drain has nothing left to do and reports true, where the owned one still
    waits for those streams, and reports false if the connection's end cuts one
    off.
  - After a failed write, the engine ignores a GOAWAY that it still reads. If that
    has an error code and only a handler's cleanup is left, the drain reports
    true where today's reports false. Accepted, as the peer lost nothing.
  - After a failed write, the engine reads what the peer sent before it left only
    to learn which streams that opened. A stream that the peer opened and then
    reset there, or opened after one PING too many, still counts as lost, so the
    drain reports false where today's reports true. Accepted, as the safe side.
  - The reply to a rejected request (431 or 501) holds no stream, so a drain does
    not wait for one that is still unwritten when the peer leaves, and does not
    fail. Accepted (Jim, 2026-12-22), so the engine gets no API for it.
  - A reply to a rejected request forgives PINGs when it is queued. Today's does
    when it is written.
  - A peer that makes us owe too many control frames fails an empty drain. Today's
    drain reports true, as its reader aborts then. Read from the code.
  - Input that follows the peer's GOAWAY in the same read still counts, though
    nothing was open at the GOAWAY: new HEADERS, one PING too many, or a GOAWAY
    with an error code. The drain can report false where today's reports true.
    Accepted, as the safe side.
  - A stream that we reset stays open until the reset is written or the peer resets
    it too. If the peer sends content after its END_STREAM, or a request body times
    out after our END_STREAM, or the peer ends its request once our reset is queued,
    and the peer then leaves before our reset is written, the drain reports false
    where today's reports true. Accepted, as the safe side.
  - If the client breaks the protocol in the same read as its request, so that the
    stream is reset before a worker accepts it, the stream does not count as open. A
    client that leaves a drain before that reset is written then leaves it true.
    Today's is false if the reader writes the reset itself, as after a flow-control
    overflow.
  - A peer that breaks the protocol and leaves before our GOAWAY is written fails
    the drain. Today's reports true. Accepted, as the safe side.
  - One PING too many ends the open streams at once, so a response that a handler
    finishes after it is lost. In a drain, today's engine still sends that.
- **2b, part 1 (built): connection retirement and refused requests.**
  - A retired connection is one whose resource aborted. The host shuts its socket
    down first and closes the engine after that (`close!`). A response that goes
    on in between fails with `UnusableConnection` at its next head or chunk, and
    a body that ends there closes with the retirement's error and is no failure.
    A write or a request body read that waits on the engine then can get the
    retirement's error before the cancel reaches it, where today it always gets
    the cancel. A handler can rescue that error; the cancel follows.
    After `close!` the engine refuses every write, trailer and control frame.
    What waited for the engine's write guard or for credit before the abort,
    a control frame that was already queued, and the reset that ends such a
    response's stream can still start in between, and fail on the dead socket. No
    byte of them reaches the peer. The engine needs no
    writer entry for the specs: the owned probe's late writer tries each way that
    the adapter and the engine have to start a frame, and fails the example if
    one gets through.
  - When a connection is lost, retirement alone stops the output tasks, each
    once, and it stops a transient one as a root. The adapter's work task stops
    an output only for a reset.
  - The session's `REFUSAL` never reaches the wire, on either engine. Full
    admission is refused at HEADERS, with REFUSED_STREAM. What is left for the
    dispatch to refuse is a request of a connection or session that is already
    aborting, whose socket is shut down before another task runs, so the client
    reads EOF and no reset. An application never sees such a request, and no
    request that it saw gets REFUSED_STREAM (`refused_request_spec.rb`, on both
    engines). For such an abort, today's engine counts one rejected request on
    the observer. The owned one counts it only if the dispatch goes on before
    the engine's stream has closed.
  - After a peer's GOAWAY on a connection with no open streams, both engines
    close within about 2 ms, for code 0 or 2, whether or not a request came
    before. Neither waits for the peer's EOF, as this plan had assumed of
    today's. The owned engine writes GOAWAY(last id, NO_ERROR) first. Kept: RFC
    9113 section 6.8 asks an endpoint to send GOAWAY before it closes, and x/net
    does.
  - The credit that a refused request returns is 40,000 bytes in one frame, or
    32,768 if the credit is written between two reads. The shared example takes
    both on the owned engine, under `connection-credit`, which Jim extended to it
    on 2026-12-22.
  - A retired connection leaves no task and no socket
    (`ended_connection_spec.rb`), after an abort during a response, a frame error
    and a peer's GOAWAY.
- **2b, part 2 (built): fallback bodies, HEAD and body timeouts.**
  - A response body closes with what became of its response. After a read or a
    write that failed, the close comes first and the reset follows. At the
    body's end, END_STREAM or the trailers come first, and the close gets nil only
    if they were written before any reset from the peer. Otherwise it gets, in
    this order, the peer's reset, the retirement's error, the stream's own error,
    or the error of that last write. The adapter reads the engine's outcome only
    then, because a last frame that fails adds its error after `on_close` ran.
  - The dispatch worker owns a body until its close or its output task starts, so
    a body closes once on every path. A HEAD response's body closes on the worker,
    before HEADERS, so a field that the close adds is still sent. That close, and
    that of a body whose stream was reset while its HEADERS flushed, count among
    `writer_tasks`, so retirement interrupts one that defers its cancel. A response
    that never reached its stream, because the stream was reset before the
    application returned it or because building its head failed, is closed in
    `finish_request`. Neither engine registers that close, so retirement waits for
    one there that defers its cancel. #341 is about another case, a close that
    starts after retirement's cancel.
  - Once END_STREAM is written and the application has closed the request body, a
    request that is still open is reset with NO_ERROR at once, as today. The
    response body's close may still run then, and may itself wait for the client.
    After END_STREAM a stream stays open until its request has ended or a reset is
    written, so a drain that the client leaves before that reports false, as today.
    An end of the request that comes once our reset is queued does not count.
  - An output that resets its own stream, as after a timeout, is not cancelled for
    it. The body's close can take its time, and holds the admission slot.
  - `response_body_timeout` follows today's rules through the engine's
    `Timing::Bound` ([D4](#d4-flow-control-and-write-scheduling)).
    `request_body_timeout` already did. The adapter now records that timeout
    before it resets the stream, whose listeners can read the body.
  - Streaming bodies (`stream?`) have no path of their own on either engine. The
    session's `StreamingBody` runs one with a queue of eight chunks, and the output
    reads it through `read` like any other body (#393, 2026-12-23). Until then
    protocol-http ran the body from its `read` and queued what it wrote without a
    limit: one whose client took 5 bytes wrote 1,000,000.
    - Passing `stream?` and `call` on would have needed a path in the owned
      adapter, and changes to today's, whose streaming path never closes the body.
      It would also miss a body in an upstream wrapper that hides `stream?`, such
      as protocol-http's `Completable`, which protocol-rack uses for
      `rack.response_finished`, and would let an application's thread write frames.
    - The queue is a `Thread::Queue`, since threads write, too. It was one
      chunk long at first. Beside a thread that keeps the CPU busy, each change
      between a writing thread and the output takes 100 to 200 ms, so 40 chunks took
      8.1 s with one slot and 1.0 s with eight. Jim chose eight (2026-12-23).
    - A write does not wait in that queue. It registers its chunk and waits for its
      turn in a queue of its own. When there is room, the chunk that was registered
      first goes in line and its write is woken. So an interrupted write keeps no
      room from the others, and takes its chunk back. If its turn has come by then,
      it raises although its chunk is sent.
    - Ruby (3.3 to 4.0, and master on 2026-12-23) can crash when it wakes all that
      wait in a `Queue` or `SizedQueue`, as closing or resizing one does. It keeps a
      pointer to the next waiter while it calls the fiber scheduler, and does not
      notice if a thread switch lets that waiter leave. Waking one waiter is safe,
      and here no queue has a second one, unless an application reads its own output
      with `stream.output.read`, which nothing in Rack asks for. The first version
      let the writes wait in a `SizedQueue`, and crashed without a forced switch when
      1,000 tasks waited in a write and a thread closed the stream. With few waiters
      about 34,000 rounds did not crash, and Jim first accepted the risk. He then
      chose to avoid it (2026-12-23), since on a busy server even a rare crash could
      come daily.
    - Nothing waits for the lock either. Reads, writes and the end only note what
      they want, and whoever gets the lock without waiting does the work of all.
      Ruby loses the wake-up of a mutex, too, when the task that it was for is
      cancelled ([Bug #22719](https://bugs.ruby-lang.org/issues/22719), fixed on
      master on 2026-12-23). With a lock to wait for, a cancelled write could leave
      the output and another write waiting. A shared queue of signals could leave a
      write beside free room, and a condition variable can turn a task's
      cancellation into a `ThreadError`.
    - The end of a response wakes all writes at once. Passed on from one to the
      next, 60 threads that waited beside a busy one took 6.1 s to end, not 0.2 s.
    - A write that is interrupted when its turn has just come is still due that
      wake-up, which would end the fiber's next wait at once. So it lets the wake-up
      pass before it goes on, also if another thread has yet to send it.
      This holds for writes. An output that is cancelled just after a chunk came
      can still be due its own wake-up, as with any body that protocol-http reads
      from a queue. A write under a scheduler that is not Async's own, also one that
      wraps it, does not wait for its wake-up. Nor is a thread covered that is
      interrupted twice within microseconds, before its write has begun to clean up:
      the wake-up can then end its next wait, and a chunk that was still waiting can
      be sent although its write raised. Ruby shares its interrupt mask between the
      fibers of a thread, so a write cannot hold one while it waits.
    - An output that ends early closes the queue, so that the writes that wait raise,
      before it runs the body's close, which may wait for the writer. If another
      thread is just giving turns, that thread ends them. The rest is
      Async's cancellation of a task's children, which can interrupt the writer's
      cleanup. A write that starts later raises the cancellation itself, as
      protocol-http has it, so that Async goes on to the tasks below. The Host adds
      what Async leaves out: it cancels the body's task when the output fails instead
      of being cancelled, and what is left below that task when it fails or returns
      after its response was cut short.
    - An earlier version cancelled the tasks itself, before the close, and only once
      each, to let their cleanup finish. It took three rounds of corrections, and
      its guard still kept a task from the cancellation that Async relies on, so
      `close(grace:)` could hang. Jim chose the simpler rule (2026-12-23), for which
      an application defers cancellation where its cleanup has to wait.
    - The body's fiber is a child of the output task, so `dispatch_finished?`
      waits for it, and the admission slot with it.
  - The host asks `open_streams?`, which stops at the first open stream, in place
    of `open_stream_count.zero?`. With 100 open streams the check takes 0.7 µs
    instead of 7.1 µs, and with one 0.7 µs instead of 0.5 µs (Ruby 3.4.12).
  - Client-visible or application-visible differences from today's engine:
    - A NO_ERROR reset closes an unsent body with a `StreamError` of that code,
      not STREAM_CLOSED (`peer-reset-code`, approved by Jim, 2026-12-22).
    - A HEAD body's close holds no frame guard, so its siblings go on meanwhile.
    - Request content that arrives in the same reactor turn as the
      `request_body_timeout` expires still counts, before the reader resumes.
      Today the timer wins. Kept, as the engine always looks at what a wait is
      ready for first.
    - If a reset comes after END_STREAM was written, while the request is still
      open and the body's close still runs, the call counts as completed. Today it
      counts as aborted, though the body's close got no error either way.
    - If the client resets a stream that we reset too, while END_STREAM is still
      being written, the body's close gets the client's reset, and the call counts
      as aborted. Today the close gets STREAM_CLOSED if the application closed the
      request with an error. Otherwise, as after a request body timeout or malformed
      trailers, it gets no error, and the call can count as completed.
    - If writing the NO_ERROR reset that follows END_STREAM fails, the response
      body's close and the call get no error, as the whole response was written.
      The call still counts as aborted if retirement starts before it ends. Today
      both get the socket's error, and so does an application that closes the
      request then, as that waits for the write.
    - A fallback's response whose content does not match its own `content-length`
      header is reset with INTERNAL_ERROR, and its body's close gets an error.
      Content past the length is not sent, and content that ends short sends its
      DATA and then the reset. Today sends the content as it is, with END_STREAM.
      Such a response is malformed (RFC 9113 section 8.1.1). Go's HTTP/2 server
      refuses content past the length in `Write`, and does not check a short end.
      The owned engine keeps this (Jim, 2026-12-22).
- **2b, part 3 (built): rejected and malformed requests, gRPC-Web, Falcon and CI.**
  - Falcon needed no change in its own code: its HTTP/2 connections run on the
    `ServerSession` it shares with Async, and so on the owned adapter. Its HTTP/1
    resource stays as it is. gRPC-Web needed its share of gRPC's field limits: a
    raised `max_header_list_size` leaves its headers and trailers, in both
    directions, bound by `GRPCProtocol::FIELD_LIMIT`, as today.
  - A request whose header fields protocol-http finds invalid, such as two
    `content-type` fields, gets 400 without reaching the session, its admission or
    its hooks, as today. The adapter answers it from its dispatch worker.
  - A request trailer that protocol-http does not take as a trailer resets the
    stream with PROTOCOL_ERROR as it arrives, as today, and none of the trailers
    reach the application, nor does content that it had not read yet. Two
    exceptions are below.
  - A gRPC request over the header list limit is reset with ENHANCE_YOUR_CALM, as
    today, also if its `content-type` comes after the limit. For that the engine's
    public API gains `Rejection#content_type` (Jim, 2026-12-22): the first
    `content-type` of the whole field block, which the decoder already kept.
  - The owned engine writes a 431 as a control frame, without a worker. The two
    examples that hold such a worker stay with today's engine, and two of the owned
    engine's own state what holds there.
  - The lifecycle campaign, `bench`'s `falcon-h2` entry and every lane of
    `bench:load-soak`, the controls included, run on either engine.
  - Client-visible or application-visible differences from today's engine:
    - When an application cancels its own request task, as Falcon's Rack fallback
      can, the stream is reset with INTERNAL_ERROR, which is what net/http does for
      `ErrAbortHandler`. Today it stays unanswered until its connection retires
      (`abandoned-request`, approved by Jim, 2026-12-22; four Falcon examples).
    - The 400 has no content. Today's has a `text/plain` body with the name of
      protocol-http's error class. A request with two `content-type` fields of which
      only the second is gRPC's also gets it when it is over gRPC's field limit,
      where today's is reset with ENHANCE_YOUR_CALM.
    - Header fields that protocol-http fails to parse with another error get that
      400 too. Two `authorization` fields, one of them not valid UTF-8, raise
      `Encoding::CompatibilityError`, which ends the whole connection today.
    - A forbidden trailer after content that is short of its `content-length` is not
      reset, like an oversized gRPC one ([above](#part-2-the-owned-adapter)): the
      body raises the short content's `EOFError`, and the application can still
      respond. One that arrives when the response has already ended is not reset
      either, since its stream is then complete.
    - A 431 that waits to be written takes no place in the stream limit, and is
      dropped if the client resets its stream. What bounds them is the engine's limit
      on control frames that wait (`Limits#control_frames`, 1,024), which ends the
      connection. Today each one holds a stream and a worker until it is written.
- **After part 3 (built): [one write for a response](#one-write-for-a-response).**
  Client-visible or application-visible differences from today's engine, for RPCs only:
  - The frames of a response are fewer, and arrive together: an envelope's prefix and
    a payload of up to 16,379 bytes are one DATA frame (not in gRPC-Web's text form,
    which encodes each), and so can two empty messages be. The last DATA frame of a
    response without trailers has END_STREAM, where today an empty one follows it.
  - The handler can go on sooner after its first message, before the response has
    started. Still at most one fragment of up to 16 KiB waits, now with a whole small
    message where it was only the prefix.
  - A response whose trailers cannot be sent, because an application's are over
    gRPC's field limit, is reset without its last content, and without its head if
    all of it was ready. Today the content goes out before the reset.
- **Evidence** (2026-12-22, Ruby 3.4.12 and 4.0.9): the full Async and Falcon
  suites on both engines, including the #350 timer cases
  (`server_data_credit_spec.rb`) and its retirement example. On owned, h2spec,
  conformance with gRPC-Web and Go interop for both hosts, the browser fixture and
  the health interop. On 3.4.12, one short run each of `async:soak`, `falcon:soak`,
  `bench:load-soak` and `bench`'s `falcon-h2` entry on owned.
- **Size:** 800 to 1,300 lines for both. Basis (inferred): the units that move
  or are rebuilt are `ReceiveWindows` (209 measured lines), `BDPEstimator`
  (96), `WriteWatchdog` (107), `ResponseOutput` (95), and `HeadBody` with
  `RequestStream` (192), about 700 in all, plus adapter code.
- **Work list from phase 2's probe.** The spec probe is complete: the owned
  side has every probe the dual-engine examples call, except the receive
  window ones that 2a builds (`BANDWIDTH_PING`, `grows_windows?`,
  `bandwidth_estimate`, `receive_window_limit`, `freeze_bandwidth_clock`,
  `announced_stream_window`, `receive_window_target`,
  `stream_receive_window`). Its `socket=` now replaces the socket under the
  engine's reads and its frame output, so a `FrameGate` sees every frame,
  PING ACKs included, and `server_stream` builds stream 1 from a peer's
  HEADERS. Every probe uses the engine's or adapter's own objects; none
  needed a change to either, and one prepend only records the body each
  response's output reads. A probe that injects a frame write's failure
  runs inside the engine's handling of it, and gRPC trailers go through the
  adapter's own output. The probe file may use the engine's internals (Jim,
  2026-12-21), so an engine refactor can break it. Most hooks wrap a method:
  `around_read`, `after_data` and `on_credit_wait` a private one of the
  engine, and `around_frame`, `after_flush`, `on_frame_read`,
  `on_stream_created` and `on_credit_returned` one of its internal
  transport, dispatch or model. Others, such as `socket=` and
  `queued_control_frames`, read or set instance variables. Two go further:

  - `queue_refusal` pushes a RST_STREAM onto the model's control queue. An
    engine method such as `refuse(stream_id)`, which reports whether the
    reset was written, would replace it; the model's own `refuse` is private
    and reports nothing.
  - `around_ping` and `on_reset_received` take the frame that the reader's
    step applies from that step's block, and fail the connection if it stops
    naming one. A method of the engine that applies one frame, such as
    `apply(frame)`, which the reader calls and a probe can wrap, would
    replace that. The observer cannot: it may not wait, and its
    `frame_received` has no payload.

  The dual-engine server set is 862 examples. On the owned engine 88 of them
  fail on Ruby 3.4.12 and 4.0.9, the same examples on both. Each was read at
  its failure:

  | Phase | Cause | Examples | Left | Files with examples left |
  | --- | --- | --- | --- | --- |
  | 2a, done | Receive window growth, and the probes above | 9 | 0 | |
  | 2a, done | Two-phase drains | 13 | 0 | |
  | 2a, done | The too_many_pings GOAWAY of a read goes out in the same control write as the ACKs | 1 | 0 | |
  | 2a, done | Keepalive's `control_timeout` and the 100 ms control write | 10 | 0 | |
  | 2b, done | Body timeouts with today's deadlines and sibling rules, the #350 timer cases | 14 | 0 | |
  | 2b, done | Rack fallback delivery and close errors, HEAD | 10 | 0 | |
  | 2b, done | Retirement beyond abort | 13 | 0 | |
  | 2b, done | A writer that enters after retirement | 4 | 0 | |
  | 2b, done | Admission at HEADERS | 2 | 0 | |
  | 2b, done | Header list rejection: `content-type` past the limit (an engine API change), a held 431 | 4 | 0 | |
  | 2b, done | The lifecycle campaign's sampler reads today's engine (`streams`, `writers`) | 5 | 0 | |
  | 2b, done | A forbidden request trailer is dropped, not reset | 1 | 0 | |
  | 2b, done | Duplicate `content-type` (415, not 400), and `content-length` not yet branched | 2 | 0 | |

  2a leaves 38 of the 862 failing, the same ones on both Rubies. It also adds 20
  shared examples, which pass on both engines, so the set is now 882. It fixed the 33
  examples of its own rows and 17 of 2b's: 11 of the body timeouts, five of the
  retirement and one admission example. The body timeout examples depend neither
  on the shorter control bounds nor on the control writer waking before the
  watchdog, as two perturbations show. Which part of 2a fixed them was not
  isolated. Part 2 of 2b checked the deadlines and sibling rules themselves.

  Part 1 of 2b fixed the 13 that were left of its three rows, and one of the
  fallback's: a body cut off by a lost connection now closes with that error. 24
  were left, the same ones on both Rubies.

  Part 2 fixed the 12 of the body timeout and fallback rows, and adds 14 shared
  examples, which pass on both engines. Of the set's 907 examples 12 still fail, the
  same ones on both Rubies. The prototype set passes 312 of 312 on 3.4.12 and
  4.0.9.

  Part 3 fixed 10 of those 12, and the two that hold a 431's worker are now
  today's engine's own, so none is left. The lanes now run every server example
  on owned, 945 for Async and 342 for Falcon: 1,255 shared by both engines, of
  which 17 state an approved change, and 32 of the owned engine's own.

  Two bounds were left to judge. [Phase 3](#phase-3-hardening-on-the-owned-engine)
  kept the first and did not take up the second. Unwritten 431s are bounded only by
  `Limits#control_frames`. A Rack streaming body had no limit on what it queues, on
  either engine, which #393 fixed.

  The examples that failed at a missing probe or a gate that never fired
  now fail, where they still do, at the behaviour they test. The outgoing gRPC
  field limits (12 examples), reader fairness (5), teardown outcomes and
  stream cleanup pass on owned. Three causes needed a decision rather than
  code (all Jim, 2026-12-22):

  - `fallback_delivery_window_spec.rb` (4 examples): a reset read while
    a stream's END_STREAM DATA or trailers flush leaves the engine's
    outcome `:complete`, decided when END_STREAM was committed, so the
    body's close got nil instead of the reset. The Rack body's close gets the
    reset, as today. Part 2 built it.
  - `host_fallback_spec.rb:173`: the adapter reports a peer's NO_ERROR reset
    of an unsent body as code 0, the code that the peer sent; today's engine
    reports STREAM_CLOSED (5). An approved change of the owned engine, which the
    example states under `peer-reset-code`.
  - `support/server_keepalive_examples.rb:1989`: at HEADERS refusal the
    owned engine returns 40,000 bytes of connection credit where today's
    returns 32,768. The approved `connection-credit` change covers it.

  Two examples of `header_list_size_spec.rb` wait for a worker that writes the
  431 under the frame guard. The owned engine writes it through its own reject
  and starts no worker, so they are `engine: upstream`, and two `engine: owned`
  ones state its expectation.

  The seven client-role examples outside the set that failed with the owned
  Host (`retirement_reader_spec.rb`, `dynamic_receive_window_spec.rb`,
  `connection_credit_spec.rb`) were probe errors, as was the both-role
  `dynamic_receive_window_spec.rb` example of a Transport's BDP PINGs, which
  is in the set. The probe's lifecycle events asked only the selected
  engine, so the Transport's reader went unseen, and `bandwidth_ping` gave
  the owned server's payload where the Transport's was meant. All eight pass
  on owned; their inventory entries stand. The `upstream_contract_spec.rb`
  example that fails on owned counts upstream's frame guards on both ends,
  and it is `engine: upstream`, as the inventory says, so it is not in the
  owned set.

  `resource_retirement_ownership_spec.rb` no longer hangs, so the set includes
  it. The hang was the probe's: its `hold_writes` held the guard without
  registering the task as a writer, as today's `synchronize` does, so a
  holder's own `Resource#abort` waited for itself. Each of three orders of the
  file then ended with the four failures of the table's row. The example that
  hung stops at that refusal; with one added to the probe for a trial, it
  passed to its end, and without the registration it hung again. The four
  showed a missing seam, not how owned's writers behave: their late writer was
  a `transmit` that commits no frame, where a stream's write checks the
  stream's state first. Since 2b's part 1 it is the probe's `late_write`, which
  starts real frames.

  The owned Connect conformance flake, `request-exceeds-server-limit` (server
  stream), came from the engine's former reset for a request body short of
  its declared `content-length`: connect-go ends the request short after it
  reads the error response, and the reset could overtake that response.
  Since #381 the engine resets only for content past the declared length,
  and `Owned::Input` raises today's `EOFError` for a short end. Seven owned
  identity runs since then pass 262 of 262.

### Phase 3: hardening on the owned engine

- **Scope:** #359's budgets; #357's deadline, which is built in `ServerSession`
  and so runs on both engines; the decision on empty and small DATA budgets, from
  measurements; the `async:hardening` lane (#360) run on both engines.
- **Built:** `Model::Budgets` with the two counters, and the reader's pause after a
  large field list, all in the engine gem and for its server role
  ([D5](#d5-the-hardening-policy-set)). Jim settled the four decisions behind them
  on 2026-12-23. How it works:
  - The counters only record. The connection fails at the end of
    `Model::Connection#receive`, after the frame that used a budget up had its whole
    effect: the reset or reply is queued, the connection credit returned and the
    stream's end reported. Nothing is queued after the GOAWAY, so `flush` still says
    that every frame was written. A failure that came first stays, so a control
    queue that the same frame overflows still ends the connection without a GOAWAY.
  - The model has no clock. It says whether the last field list was large, and the
    reader measures and waits.
  - The hosts needed no change. They get a budget as a
    `Protocol::HTTP2::ProtocolError` with its message and code 11, on the path of
    any other connection failure. As with those, a client that sent GOAWAY before,
    and has no stream open, counts as having left, so the host sees no error then.
    The client still gets the GOAWAY.
  - The probes gained `malformed-flood` and `large-list-flood`
    ([hardening probes](hardening-probes.md)). The harness now also observes the
    control queue of the owned engine. Before, it reported 0 there without having
    looked.
- **Measured before the change** (2026-12-23, owned engine, Async host, default
  configuration, Ruby 3.4.12): one attack connection for 10 s on loopback, with
  server and prober on separate CPUs, one run each unless noted. "p99" is the
  sibling connection's, before and during the attack. Every sibling call succeeded,
  the server used a whole CPU, and its peak RSS was at most 56 MB.

  | Traffic | Volume | p99, ms |
  | --- | --- | --- |
  | HEADERS and RST_STREAM (`rapid-reset`) | about 90,000 streams | 4.2 to 10.0 |
  | 64 HEADERS, then their resets | 76,000 streams | 4.6 to 10.6 |
  | A reset only after dispatch was proven | 21,600 streams | 4.7 to 18.3 (today's engine: 25,500 streams, 3.8 to 15.1) |
  | Malformed requests | 222,000 streams | 5.1 to 12.9 |
  | Requests over the stream limit | 116,000 | 4.6 to 13.9 |
  | DATA on skipped ids | 624,000 frames | 5.2 to 11.6 |
  | HEADERS, RST_STREAM and DATA | 48,000 of each | 3.6 to 11.6 |
  | Empty DATA | 1.71 million frames | 3.6 to 4.3 |
  | DATA of 1 byte | 1.26 million frames | 4.1 to 6.2 |
  | Empty DATA with 255 bytes of padding | 839,000 frames | 4.6 to 5.8 |
  | 16 KB field lists over the limit, two runs | 968 and 1,060 | 3.5 to 81 and 4.1 to 80 (today's engine: 74.9) |
  | Valid lists of about 1,800 fields, two runs | 2,938 and 2,970 | 4.5 to 57 and 4.4 to 62 |

  - Large field lists were the only traffic that held up siblings for long. With a
    prototype pause of 3 times the CPU time, two runs each gave a p99 of 15.0 and
    16.4 ms for lists over the limit, at 37% and 36% CPU, and 14.3 ms twice for
    valid ones, at 58% CPU. A pause of 1 times that was not enough: 23.7 ms at 58%
    CPU and 45.8 ms at 98%, one run each.
  - The early-reset counter's peak was 200 for a client that cancelled twice a
    stream limit of 100, and 400 for four times. With a limit of 32 it was 64 and
    128. It made no difference whether dispatch was prompt, was held up for 200 ms
    or found every handler busy. A client with 100 callers that cancelled 13% of its
    calls peaked at 38, a flood at 62,098, and resets after dispatch at 0.
- **Measured after the change** (2026-12-23, Ruby 3.4.12, 10 s, one run each unless
  noted): the probes that these budgets touch, on both engines, on the Async host
  in the `default` configuration and on Falcon with two workers in
  `recommended-tls`. "p99" is the attacked process's sibling, before and during the
  attack. Every sibling call succeeded, and the control queue held at most 23 frames.

  | Probe | Host | Owned engine | p99, ms | CPU | Today's engine | p99, ms | CPU |
  | --- | --- | --- | --- | --- | --- | --- | --- |
  | `rapid-reset` | Async | pass, 34 connections ended | 4.4 to 12.2 | 96% | fail, stays open | 5.8 to 10.1 | 100% |
  | | Falcon | pass, 54 ended | 4.3 to 9.2 | 55% | fail, stays open | 4.6 to 8.5 | 100% |
  | `malformed-flood` | Async | pass, 90 ended | 4.4 to 16.2 | 93% | fail, stays open | 3.3 to 14.3 | 99% |
  | | Falcon | pass, 41 ended | 3.1 to 10.5 | 50% | fail, stays open | 3.2 to 11.0 | 97% |
  | `large-list-flood`, one-frame lists | Async | under the limit, four runs | 16.7 to 21.3 during | 41% to 42% | over it | 4.1 to 78.5 | 100% |
  | | Falcon | under the limit, four runs | 17.2 to 24.6 during | 40% | over it | 6.9 to 73.8 | 99% |
  | `large-list-flood`, also with a list in 9 frames | Async | **fail**, two runs | 59.0 and 60.0 during | 35% to 36% | fail, two runs | 174 and 182 during, from 61 and 62 calls | 100% |
  | | Falcon | **fail**, two runs | 59.7 and 60.8 during | 35% | fail, two runs | 172 and 180 during, from 93 and 61 calls | 97% to 100% |
  | The same, [decoded in pieces](#decoding-a-field-block) | Async | pass, nine runs | 2.9 to 9.0, then 9.0 to 12.6 | 37% to 40% | | | |
  | | Falcon | pass, eight runs | 3.5 to 9.0, then 8.4 to 18.5 | 37% to 39% | | | |
  | `empty-data-flood` | Async | pass | 5.3 to 4.6 | 100% | pass | 4.5 to 4.7 | 100% |
  | | Falcon | pass | 4.4 to 4.5 | 97% | pass | 4.3 to 4.4 | 100% |
  | `hpack-bomb-frame` | Async | pass | 4.9 to 10.1 | 15% | pass | 5.5 to 9.1 | 14% |
  | | Falcon | pass | 6.3 to 13.7 | 16% | pass | 5.8 to 9.5 | 15% |

  - A client that opens a new connection as soon as one ends keeps the Async host's
    CPU busy, at 93% to 96%. The budgets end the connection, not the client.
  - **`large-list-flood` needed decoding in pieces.** The reviews found lists in
    several frames that cost more than one in a single frame, and the probe sends the
    costliest we know of as well. The pause kept the reactor at under 40% CPU, but
    could not divide the 45 to 58 ms that decoding one such list took. A prototype of a
    faster Huffman decoder alone left 22 to 31 ms.
  - Today's engine leaves the sibling fewer calls in 10 s than the 100 that the
    harness asks for, so it marks that p99 as not measured, which makes the verdict a
    failure. The table's figures for that list only describe those few calls.
- **Decoding in pieces** (2026-12-23, owned engine, Ruby 3.4.12). How it works is in
  [D3](#decoding-a-field-block).
  - The longest step between two looks at the clock was 0.6 to 1.0 ms of CPU time, for
    fields of two bytes that each replace an entry of the dynamic table, and otherwise
    a garbage collection, up to 5.5 ms. Applying a valid list of 1,800 fields adds
    0.6 ms. So a list holds the reactor for about 2 ms at a time.
  - protocol-hpack decodes a Huffman-coded string in one call, 13 ms for one of 64 KiB.
    `HTTP2::Huffman` walks protocol-hpack's own table, and can stop after every
    64 bytes. A spec compares the two on random and malformed codes. It allocates no
    String per byte, so it is faster for short strings, and the costliest list went
    from 57 to 73 ms to 38 to 48. It has no table of its own.
  - Ordinary calls: the block of a first request, 279 bytes, takes 78 µs instead of 115
    to 118, with 75 objects instead of 408. A later one, 10 bytes of indexes, takes
    15.5 to 16.8 µs instead of 16.1 to 16.3, with the same 26 objects. A whole call on
    the engine's echo server went from 304 to 307 µs of its CPU time to 269 to 276, four
    runs each.
  - The runs in the table had a load average below 5 on 6 CPUs when they started. The
    18.5 ms came while it rose to 7. Above that, other work on the machine decides the
    result: at 10 one Async run failed with 31 ms, and at 20 to 35 the p99 was
    about 25 ms or more before the attack began.
  - `rapid-reset`, `malformed-flood` and `hpack-bomb-frame` still pass on both hosts:
    12.7, 17.5 and 8.0 ms on Async and 9.2, 10.4 and 6.4 ms on Falcon, one run each.
  - x/net would not end the probe's connections earlier. Its `readMetaFrame` (v0.65.0),
    given each block with our limit, read all nine frames of the costliest and called
    the list truncated, as we do. It differs in two ways that do not matter here. It
    ends the connection at a CONTINUATION that follows an invalid field, where we decode
    the rest of the block and reset the stream. And it does not Huffman-decode dropped
    literals that do not go into the dynamic table, where we decode and check them.
  - The pause stays at 3 times. It no longer decides what one attack connection does to
    a sibling, but it bounds the CPU and helps when several attack at once. A sibling on
    the engine's echo server, with every attack connection sending the probe's lists,
    pinned to one CPU and with another worker busy on the machine:

    | Attack connections | Pause | Median, ms | p99, ms | CPU |
    | --- | --- | --- | --- | --- |
    | 1, 5 s, one run | 3 | 0.6 | 4.8 | 30% |
    | | 2 | 0.7 | 13.0 | 37% |
    | | 1 | 1.0 | 4.0 | 54% |
    | | none | 2.0 | 4.0 | 100% |
    | 4, 4 s, two runs | 3 | 2.4 and 3.1 | 10.6 and 16.2 | 74% and 75% |
    | | 2 | 4.3 and 4.6 | 22.7 and 14.0 | 84% and 80% |
    | | 1 | 5.8 and 6.0 | 9.7 and 18.9 | 97% and 88% |
    | | none | 7.8 and 7.8 | 23.8 and 12.6 | 96% and 99% |
    | 8, 4 s, two runs | 3 | 8.6 and 9.4 | 19.7 and 22.3 | 91% and 87% |
    | | none | 16.9 and 16.6 | 34.4 and 24.2 | 97% and 99% |
    | 16, 5 s, one run | 3 | 22.5 | 112.1 | 80% |

  - **Several connections still hold up siblings.** Each one that decodes takes its turn
    of 1 to 2 ms, so a turn of the reactor grows with their number. Before the change,
    4 connections gave a p99 of 119 ms. After it, 8 stay near the limit of 25 ms and 16
    do not. Nothing here limits how many connections one client opens.
- **Control queue:** it stays at 1,024 frames. An unwritten 431 of our hosts holds
  817 bytes and a reset 497, so a full queue is under 1 MB. A caller of the engine
  gem whose `reject` returns large fields holds more.
- **Client-visible differences** from today's engine, which has none of these:
  - A connection ends with GOAWAY `ENHANCE_YOUR_CALM` and `too_many_early_resets`
    after more than 10 times the stream limit in early resets. That can meet a
    client without bad intent. 100 callers with deadlines of 20 ms on an overloaded
    server peaked at 17,658 (43,406 calls cancelled, 13 finished). They lose the
    connection and open another.
  - A connection ends with GOAWAY `ENHANCE_YOUR_CALM` and `too_many_stream_errors`
    at the first stream error after 1,024 over its life. A proxy that puts many users on one
    long connection is the likeliest to notice.
  - After a large field list, all streams of its connection wait, for 3 times
    what it took, for what the client sends next. That is up to about 145 ms for
    the costliest list we know of. No list is refused that was accepted before.
    Two examples of `reader_fairness_spec.rb` state it (`header-list-pause`): the
    flood's next read may come only after the sibling's call. The shared keepalive
    examples run without the pause, as their clock moves only when they move it.
- **What this does not cover:**
  - The budgets are for one connection. A client with several has the budgets of
    each, and nothing counts per address or for the whole process.
  - A client that never acknowledges SETTINGS is not charged for requests over the
    stream limit. They are refused.
  - A client that resets each stream only once it was accepted has no limit. It
    reached 2,160 streams/s at full CPU, with a sibling p99 of 18.3 ms (today's
    engine: 15.1).
  - The figures are from one attack connection on one machine over loopback, mostly
    from one run each.
- **Evidence:** a trip spec and a near-limit legitimate-traffic spec per budget,
  and the property test, whose reference model knows both budgets and whose
  sequences use up each, and the probes above. The whole matrix under both gate
  configurations, on both Rubies, is part of the gate in phase 4.
- **Unblocks:** the gate.

### Phase 3b: release tooling for a second release unit

**Built.** The engine's releases are off, and one line in
`.github/release-please-config.connectrpc-http2.json` turns them on. The result
differs from the first text of [D10](#d10-gem-versions) in two points, both
found by running the pinned Release Please 17.6.0 on copies of this repository:

- Each unit has its own Release Please config and manifest, instead of a second
  package in one config with `separate-pull-requests`. With a shared manifest,
  both release PRs edit the same file. Merging one leaves the other in conflict,
  and Release Please does not rebuild a PR whose body is unchanged.
- The engine uses `release-type: simple`, with its `version.rb` as an annotated
  extra file. The `ruby` type ignores `tag-separator` and would tag
  `connectrpc-http2/v0.1.0`.

- **Scope:** D10's option B: the Release Please package and
  `release-please.yml`, `ReleaseTrain`, `release_preparation.rb`, the
  candidate, the publisher, `release.yml`, the installed compatibility check
  between connectrpc-async and the engine, `docs/releasing.md` and the
  same-version rule in `docs/support.md`. It can run alongside phases 1b to 3.
- **Evidence:** the release specs and `release:check`, covering an engine-only
  release, a train-only release, both together, both at the same version, and
  recovery from a partial release of either. Publishing needs Jim's separate
  authorization, as always.
- **Size:** not estimated and not in the total below. The release scripts were
  1,047 measured lines before it, and most of them assumed one unit.
- **Unblocks:** phase 4, which is the first release that needs the engine.

### Phase 4: go/no-go and the server flip

- **Scope:** run the gate, record its evidence in the PR, flip the server
  default, `docs/upgrading.md`, the README engine sections, the
  direct-exposure statement (#360).
- **Evidence:** the gate's common and server items.
- **Unblocks:** phase 5 and the client work.

### Phase 5: delete the server half of the upstream engine

- **Scope:** delete the server classes, contract rows and examples named in
  D8, and the owned/upstream CI dimension for the server.
- **Evidence:** suites green; contract rows down by the server rows.
- **Size:** removes the 511 measured lines of server classes in
  `connection.rb` plus the server-only parts of the shared modules (inferred:
  about 200 more).

### Phases 6a and 6b: client prototype and parity

- **Scope:** the client role on the owned core, writing down the client seam
  against #352's merged outcome model; `Transport`, `ThreadedTransport`,
  `PerCallTransport` and `ConnectionManager`; a client reader scheduling
  checkpoint (the follow-up #353 leaves); client field list limits against a
  hostile server. 6a is the gem's client role and its own evidence; 6b is the
  adapter and parity.
- **Evidence:** the gem's client role against an `x/net/http2` server;
  client specs, `async:conformance:threaded` and `:per-call`,
  Go interop, the #327 to #339 and #352 regression specs on both engines.
- **Size:** 900 to 1,500 lines, of which 100 to 200 are the client adapter.
  Basis for the rest (inferred): today's client classes in
  `connection.rb` (`ClientOutput`, `ResponseStream`, `ClientConnection`) are
  514 measured lines over 349 measured lines of async-http client code, and
  #352 added a net 53 lines to `connection.rb`; the client
  also needs its control writer instance, id exhaustion and the
  `ConnectionManager` view.

### Phase 7: client go/no-go and flip

The gate's common and client items, then the flip.

### Phase 8: delete the upstream engine

- **Scope:** delete the remaining shared modules' upstream code, the
  async-http and protocol-http2 contract rows, the selector and the engine CI
  dimension; update the study's comparison and `docs/design.md`.
- **Evidence:** contract rows reduced to the 15 that do not concern HTTP/2
  (14 async `List`, 1 io-stream) plus the new frame and HPACK rows.

### Size overall

Inferred, production engine and adapter code only: the server ranges of phases
0b to 3 add up to 2,850 to 4,450 lines, and the client's to 900 to 1,500,
about 3,750 to 5,950 in all. Specs, the harness, package files and phase 3b
are extra. Against that, phases 5 and 8 delete 1,955 measured lines of
`connection.rb` outside `Resource`, and the package stops using 2,853 measured
upstream lines. The study's 2,000 to 3,500 covered a first implementation of
both roles without the hardening set and was called optimistic for parity;
this range adds parity and hardening.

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
5. The upstream stack passes, through the seam, what the engine passed to
   replace it: the h2spec target, the hardening probe matrix, the client retry,
   late reset and retirement specs, and the installed dependency checks.

**Cost of a return.** The seam makes a return an engine implementation, not a
rewrite: `ServerSession`, `ServerUpkeep`, `Resource`, `Ingress`, the
application and the seam-level specs stay. What has to be rebuilt is an
`Upstream` adapter over the new upstream release, of the size of phase 0c's
server adapter and the client adapter of phase 6b, plus whatever
compensations the new release still needs. Today those
compensations are the 990 shared and 965 role-specific lines of
`connection.rb` (measured); criteria 1 to 4 are what would make them
unnecessary. `connectrpc-http2` would also still have its own users to support
or to notify. The deleted adapter stays recoverable from the phase 5 and phase
8 commits.

## Risks

- **Ownership.** Every HTTP/2 state and hardening bug is the project's from
  phase 4 on. Upstream protocol-http2 fixes stop reaching the engine; the
  project watches protocol-http2's changelog, h2 and nghttp2 advisories and
  new HTTP/2 CVEs instead.
- **Exposure window.** #359 waits for the owned engine (decision 2), so the
  current stack keeps the post-#353 rapid-reset CPU cost until the server flip.
  The interim mitigation is the deployment advice #360 documents (TLS or mTLS in
  the server, lower `max_concurrent_streams`, several processes). The slow-body
  slot exhaustion no longer waits: #357's `request_body_deadline` works on both
  engines, but only where an operator sets it.
- **Parity drift.** Behaviour the specs do not pin can change silently. The
  phase 0b spec move and running every suite on both engines limit that, and
  the gate needs every suite to pass on the owned engine.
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

### Round 1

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
  minimal processing where a frame may be in flight and cover late
  WINDOW_UPDATE and RST_STREAM. Round 2 corrected the rest.
- **The reset budget.** h2's 20 is a gauge of reset streams still queued,
  which never rises when reset streams leave the queue at once. D5 now
  defines a counter of its own (open question 8).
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

Judgement call, with both positions:

- **Benchmark drift.** The draft widened the throughput budget to the
  spread between the two upstream runs when that spread exceeded 5%, after
  the [benchmark plan](benchmarks.md)'s rule that budgets come from observed
  variation. The reviewer held that a widening budget lets a noisy machine
  hide a regression, and that drifted runs should be marked inconclusive and
  repeated. The plan adopts the reviewer's position; the cost is that a
  noisy machine can block the gate until a quieter run exists.
Not checked by the reviewer: upstream GitHub activity and CI timings, which
this plan's author gathered, and protocol-rack's installed method inventory,
because the Falcon bundle was not installed; phase 0a takes that inventory.

### Round 2

Jim asked for a second review after adding decision 4. The same model at the
same effort, in a fresh task with no memory of round 1, read the plan with D9
and D10. Its verdict was again "revise". The load-bearing claims were checked
against the code, RFC 9113, x/net and h2 before being adopted. It confirmed the
overall direction, the measured totals other than those below, the reset gauge
reading and option B for versions.

Adopted:

- **Closed streams.** Round 1's fixes contradicted each other: skipped ids got
  minimal processing while `5.1.1/2` had to pass, and a peer-reset stream got a
  reset that another row forbade. One table now covers each way an id closes.
  The plan's reason for tolerating HEADERS on peer-closed streams was also
  wrong: frames arrive in order, so they cannot have been in flight.
- **GOAWAY outcomes.** The plan would have dropped a retry the client supports
  today, when a head write fails after a GOAWAY already refused the stream, and
  applied refusal only to idle streams.
- **Message states.** Stream states alone could not decide interim responses,
  trailers, HEAD, `content-length` exceptions, CONNECT or a malformed first
  HEADERS.
- **Publication.** Queueing a control frame does not fix its wire order. D3 now
  says, per frame family, what waits until the frame is encoded, including the
  SETTINGS ACK and HPACK size changes, and that a larger receive window is
  accepted before its ACK.
- **Engine API.** Two contracts, a sketch for both roles, callback and
  retention rules, and the operations missing from the seam.
- **Gate.** Split by role, with only groups that record the gated metrics, a
  client memory workload, exact probe configurations, and a direct-exposure
  claim limited to the tested configuration, for TLS as well as mTLS.
- **Frame rules, the spec inventory, h2's budget refunds, the release
  integration, phase dependencies and sizes.** The client basis is 514 lines,
  not 502, and #352 added 53 lines to `connection.rb`, not 29.

No finding was rejected. The thresholds in the gate and the small-DATA
decision were provisional until phases 0a and 3 measure them; phase 0a has since
made the thresholds [final](#gono-go-gate-for-flipping-the-default). The reviewer ran
no tests and did not check upstream activity, CI timings or the grpc-go and
C-core figures beyond the issues and the report.

## Open questions for Jim

1. **Selector mechanism.** An environment variable read once per process
   (recommended: no public API, works for specs, CI and bench) or a private
   constructor option?
2. **h2spec `5.3.1/1–2`.** Keep them as justified RFC 9113 exceptions
   (recommended: the self-dependency check belongs to the deprecated RFC 7540
   priority scheme) or implement the check for a full pass?
3. **Empty and small DATA budgets.** Answered on 2026-12-23: none. The scheduling
   checkpoint is enough by phase 3's measurements
   ([D5](#d5-the-hardening-policy-set)).
4. **Stalled header blocks.** Answered on 2026-12-23: no limit of their own. One
   holds at most 147 KB and the connection, which idle expiry ends if nothing else
   is open ([D5](#d5-the-hardening-policy-set)).
5. **Locally reset stream memory.** Count-bounded only (recommended, per the
   RFC's advice against timers), or h2's count plus 5 s?
6. **Throughput margin.** Answered on 2026-12-20: a fixed 5% on calls/s and CPU
   per call and 10% on memory, with drifted runs repeated rather than the budget
   widened ([go/no-go gate](#gono-go-gate-for-flipping-the-default)).
7. **Deleting the old engine.** One minor release after the flip with
   `upstream` as an escape hatch (recommended), or in the flip release?
8. **Early-reset accounting.** Answered on 2026-12-23: the net counter, with a
   limit of 10 times the stream limit and at least 100
   ([D5](#early-resets)). h2's 20 does not transfer, because it is a queue gauge.
9. **Upstream.** Offer the owned engine's findings (validation, budgets) to
   socketry as issues under #92 once phase 3 lands, with your go-ahead per
   ask?
10. **DATA after the peer's own reset.** Answered on 2026-12-19: the server
    sends one stream `STREAM_CLOSED` reset per stream, and the connection stays open
    ([decision 6](#jims-decisions), [closed-stream table](#frames-on-closed-streams)).
11. **Sibling latency limit of the hardening probes.** Answered on 2026-12-19:
    the larger of 2× the sibling's own unloaded p99 and a fixed floor. The floor
    is 25 ms, final since 2026-12-20
    ([go/no-go gate](#gono-go-gate-for-flipping-the-default)).
12. **Resets that answer DATA on closed streams.** Answered on 2026-12-23: they
    count towards the 1,024 stream errors that end a connection, except for DATA
    after the client's own reset. A long-lived async-http client that cancels many
    uploads on full sockets sends that in normal use. Only the control queue limits
    a client that sends it on purpose ([D5](#what-the-budgets-count)).
13. **Two rules stricter than both Go implementations.** Answered on 2026-12-20:
    keep both. RFC 9113 asks for or allows each, today's engine has the first, and
    we know of no client or server that breaks them.
    - On the server, DATA past the connection window ends the connection. x/net's
      server resets only the stream, and grpc-go's does not check.
    - In the client, HEADERS, WINDOW_UPDATE and RST_STREAM on an id that was never
      opened end the connection, as §5.1 requires. Both Go clients ignore them.
14. **What `flush` says about a frame that was not needed.** Answered on
    2026-12-20: `flush` is true once every frame queued before it is written or no
    longer needed, and false only if the connection ended first. A queued window
    update is dropped when its stream ends first. Nothing is lost then, and a
    caller that flushes a GOAWAY should not see false for it.

## Sources

- Repository at `8cc2d3b`: `gems/connectrpc-async/lib/connectrpc/async/`
  (`connection.rb`, `server_session.rb`, `server_upkeep.rb`,
  `upstream_contract.rb`, `application.rb`, `transport.rb`,
  `stream_exchange.rb`, `connection_manager.rb`, `keepalive_monitor.rb`,
  `ingress.rb`), `gems/connectrpc-falcon/lib/connectrpc/falcon/server.rb`,
  `scripts/h2spec/baseline.json`, `.github/workflows/ci.yml`,
  [development](../development.md), [design](../design.md),
  [support](../support.md), the [study](../research/http2-architecture-study.md).
- PR #352, reviewed at `1495775d` and merged as `e97c34c` with the same
  `connection.rb`, and #343.
- Issues #19, #156, #351, #353, #354, #355, #356, #357, #358, #359, #360, #21.
- The local hardening investigation (report and probes) the issues above
  summarize; its decisive probes become #360's lane.
- protocol-http2 0.29.2, protocol-hpack 1.5.1 and async-http 0.105.0 as
  installed by `mise run async:setup`; h2 0.4.21 from the cargo registry
  (`proto/mod.rs`, `proto/streams/streams.rs`, `proto/streams/counts.rs`,
  `proto/connection.rs`, `codec/framed_read.rs`).
- socketry/protocol-http2
  [#38](https://github.com/socketry/protocol-http2/issues/38),
  [#42](https://github.com/socketry/protocol-http2/pull/42),
  [#43](https://github.com/socketry/protocol-http2/issues/43);
  socketry/async-http [#257](https://github.com/socketry/async-http/pull/257),
  [#258](https://github.com/socketry/async-http/pull/258), commit history to
  2026-12-19.
- [RFC 9113](https://www.rfc-editor.org/rfc/rfc9113.html) §§5.1, 5.4, 6, 8.1,
  10.5, and [summerwind/h2spec
  2.6.0](https://github.com/summerwind/h2spec/releases/tag/v2.6.0).
