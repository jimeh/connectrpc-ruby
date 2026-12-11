# Parser and framing property tests

Status: plan, tracked in
[#33](https://github.com/jimeh/connectrpc-ruby/issues/33). Jim approved every
recommendation below on 2026-12-10, and the plan was corrected after the Codex
and Claude plan reviews. Base: `83d924b`. Branch: `docs/fuzzing-plan`. This PR
adds no library or spec code; each phase below ships as its own PR. File and
line references are to `83d924b` unless they name another revision. Upstream
references are connect-go v1.21.1 and grpc-go v1.85.0, the versions the
repository's Go peers pin (`interop/go.mod:6`, `interop/grpc/go.mod:7`), and
the gRPC protocol documents at grpc v1.76.0.

## Objective

Give the parsers that read peer-controlled bytes, and the framing writers whose
output peers parse, a second kind of evidence: bounded, seeded property tests
that compare each target with an oracle that is not the code under test, over
arbitrary chunking, boundary lengths, repeated or ambiguous fields, truncation
and malformed compressed data. A failure is a crash, a hang, input consumed or
output retained past a documented bound, a wrong error code or direction, or
success before a valid terminal or EOF. Every failure that is fixed leaves a
minimized, permanent regression case and the seed that found it.

The work stays tied to concrete parser and resource risks. Conformance and the
Go peers remain the interoperability evidence; property tests do not replace
them, and passing ones do not establish conformance or hard CPU or memory
bounds (see [What the evidence proves](#what-the-evidence-proves)).

## Verified facts

### Parsers that read peer bytes

Envelope framing, shared by Connect streaming and gRPC in both roles and by
gRPC-Web on the server, which is the only gRPC-Web role the library implements
(`lib/connectrpc/grpc_web.rb:4-5`):

- `Streaming::Framing#read_frame` reads a 5-byte prefix, validates flags and
  the length against the wire limit before reading the payload, then reads,
  optionally inflates and size-checks the payload
  (`lib/connectrpc/streaming/framing.rb:48-59`, `:90-111`). The terminal bound
  (`TERMINAL_LIMIT`, 64 KiB) is separate from the message bound (`:8`, `:92`,
  `:107`). `next_envelope?` validates the next prefix without reading its
  payload (`:63-70`).
- With `skip_data: true`, a data payload is discarded in 16 KiB pieces without
  inflating it or checking the decoded bound (`framing.rb:104`, `:121-128`); the
  session contract is that skipping "counts a message without decoding,
  inflating or observing it. Envelope bounds still apply"
  (`lib/connectrpc/streaming/session_messages.rb:17-18`), and a spec relies on a
  skipped flag-1 payload that is not gzip (`spec/grpc_spec.rb:163-166`).
- Request-side malformation is `invalid_argument` and response-side is
  `internal` (`framing.rb:130-132`); unnegotiated compression is `internal` in
  both directions (`:100`). gRPC overrides both to `internal`
  (`lib/connectrpc/streaming/strategy.rb:16-27`, the second class in that
  file). gRPC-Web rejects flags other than 0 and 1 as malformed and flag 1 as
  unnegotiated compression, so only flag 0 is accepted
  (`grpc_web.rb:106-113`).
- `exact` loops until it has `length` bytes. A `nil` or empty chunk is a clean
  end only before the first byte of a prefix, and a truncation anywhere else
  (`lib/connectrpc/streaming/framing_io.rb:37-49`). `read_chunk` asks for at
  most 16 KiB and rejects a chunk longer than the bytes `exact` still needs,
  not longer than the capped request (`:51-58`).

Terminal and end-of-input rules:

- A Connect streaming client accepts a terminal only after parsing it, checking
  the response count for single-response methods, and reading one byte to prove
  the body ended (`lib/connectrpc/streaming/session_completion.rb:77-109`).
  Only single-response methods check the count, so server-streaming and bidi
  responses may have zero messages before a valid terminal
  (`session_completion.rb:98-102`). EOF without a terminal is `internal`
  on the client and a clean request end on the server
  (`session_messages.rb:142-150`). A gRPC client takes its terminal from HTTP
  trailers at EOF (`session_completion.rb:54-66`).
- Single-request server methods are complete only at a clean end of input, and
  a surplus envelope is rejected from its header
  (`session_messages.rb:25-35`). The gRPC-Web server reads one more byte after
  the request message to reject a tail (`lib/connectrpc/grpc_web_server.rb:143`).
- Streaming terminals are JSON parsed with `max_nesting: 64`; any parse or shape
  error becomes `internal` "Malformed streaming terminal"
  (`lib/connectrpc/streaming/terminal.rb:5-14`). Unary error bodies use the
  same field rules but fall back to the HTTP status table on malformed JSON
  (`lib/connectrpc/protocol.rb:190-219`). A valid remote error's message is the
  peer's decoded message by design (`protocol.rb:217`, `terminal.rb:24-30`);
  for gRPC, a decoded rich status message takes precedence over `grpc-message`
  (`lib/connectrpc/grpc.rb:93-99`).
- Failure records: a parse failure with an internal cause reports that cause to
  the owner's `on_error` (`terminal.rb:11-13`, `framing.rb:116-117`) or records
  it on the lifecycle before raising the public error (`server.rb:362-363`,
  `:421-428`). A lifecycle may also record the public `Error`
  afterwards (`server.rb:198-199`, `lib/connectrpc/streaming/session.rb:122-131`);
  the first recorded failure is the call's error
  (`lib/connectrpc/instrumentation.rb:206-215`). When the deadline wins after a
  native gzip failure, the raw `Zlib` error is reported, not `Malformed`
  (`compression.rb:98-104`).

gRPC-Web input and output:

- `GRPCWeb::Input` decodes text bodies one complete base64 quartet at a time,
  carrying a partial quartet across reads, so padding may appear at every flush
  boundary (`lib/connectrpc/grpc_web_io.rb:7-84`). The gRPC-Web protocol allows
  that padding "whenever the runtime needs to flush a byte buffer"
  ([PROTOCOL-WEB.md#L100-L106](https://github.com/grpc/grpc/blob/v1.76.0/doc/PROTOCOL-WEB.md#L100-L106)).
  A `nil` or empty read ends the input (`grpc_web_io.rb:29-30`).
- It bounds the encoded bytes at `4 * (5 + wire_limit)` for text and the decoded
  bytes at `5 + wire_limit`. The encoded bound is checked on the raw read,
  before quartet decoding, and the decoded bound after it
  (`grpc_web_io.rb:11-12`, `:33-42`). Both checks run on every read, so which
  fires first depends on where the read boundaries fall. A declared
  Content-Length above the encoded bound is rejected before reading (`:13-17`).
  Noncanonical quartets and a short or partial body are `invalid_argument`
  (`:67`, `:77-80`). Ruby's strict `unpack1("m0")` already rejects nonzero
  unused bits, so a noncanonical quartet fails as "Malformed Web base64"
  (`:73-74`) and the re-encode check at `:67` does not fire on the supported
  Rubies; the Phase 3 model accepts either message. Valid text reaches the
  encoded bound before the decoded one only with many separately padded
  groups, since a one-byte group encodes to four bytes.
- The server writes the Web response terminal as a `0x80` frame of `key:
  value\r\n` lines, replaced by a minimal `grpc-status` terminal when
  `GRPCProtocol.terminal` rejects its binary status details or its field block
  (D3 item 3). The Web line check (`grpc_web.rb:96-101`) cannot fire once those
  checks pass, so it is not a planted fault. When even the minimal status cannot
  fit, the call raises `resource_exhausted` and the output is aborted
  (`spec/grpc_web_spec.rb:532-539`, `grpc_web_server.rb:100-102`). The server
  owns the order of messages and terminal (`grpc_web_server.rb:105-112`).
  `GRPCWeb::Output` base64-encodes each 12 KiB fragment and the terminal
  separately for text (`grpc_web_io.rb:86-109`).
- The official conformance runner has no gRPC-Web text axis
  (`docs/support.md:264`, `:288-289`).

Compression:

- `Compression.decode` walks concatenated gzip members with a cursor, inflating
  16 KiB input chunks and checking the output limit before every append
  (`lib/connectrpc/compression.rb:38-84`, `:112-118`). Empty input decodes to
  empty output (the loop at `:40` never runs). A member that consumes no input,
  or ends before `finished?`, raises `Malformed` with no native cause (`:64`,
  `:81`); a `Zlib::DataError` or `Zlib::BufError` becomes `Malformed` with the
  native error as its cause (`:46-47`). Members are decoded in order. The
  output limit is checked on each native output callback (`:79`, `:112-114`),
  while CRC and ISIZE are checked at a member's end. A member that both
  crosses the limit and fails validation can therefore fail either way: zlib
  may report the bad trailer before Ruby delivers the crossing callback.
- Each caller maps failures itself: a server request maps `Malformed` to
  `invalid_argument` (`lib/connectrpc/server.rb:355-365`), an envelope follows
  the framing direction (`framing.rb:113-119`), and a client response is
  `internal` on 200 and the HTTP fallback otherwise
  (`lib/connectrpc/client.rb:292-304`). Framing and the client also rescue
  other `Zlib::Error` classes; `Server#inflate_request` rescues only
  `Malformed`.
- The design states the bound: at most one 16 KiB native output callback beyond
  the retained payload, and no total allocation or hard CPU guarantee
  (`docs/design.md:201-207`). `spec/gzip_spec.rb:361-380` observes it by
  recording each native output callback and checking that inflation stops at
  the first one.

Query, header and status parsing:

- `GetQuery#parse` is a byte-level form parser
  (`lib/connectrpc/get_query.rb:21-40`, `:112-147`): known control values are
  truncated to 16 decoded bytes and field names to 12 without an error, and
  the bytes past the cap are still decoded and validated. Only `message` over
  `4 * ceil(wire_limit / 3)` fails `resource_exhausted` (`:27`, `:32-34`,
  `:139-143`). A truncated name cannot alias a key, because every key is at most
  11 bytes (`:9`). Unknown values are validated without being retained, and
  repeats of a known key are `invalid_argument`. URL-safe base64 is
  canonical-only (`:57-77`). The deadline is checked when the byte offset within
  a field, name or value is a multiple of 1,024 (`:116`, `:127`; D3 item 5
  gives the full schedule). The field scan
  advances one byte at a time, but `component` decoding, which serves names
  and values alike, advances three bytes for a percent escape (`:129-135`,
  `:144`), so escapes placed to straddle each multiple of 1,024 skip every
  check after the component's first byte. A field with no `=` is decoded
  entirely as its name (`:120`, `:27`). Today the work between checks in name
  or value decoding is bounded only by the field's length, which the GET query
  limit caps (by default about four times the request wire limit plus 1 KiB,
  `server.rb:47-48`, `:234`).
- Header values parsed by core: `connect-timeout-ms` (`server.rb:442-451`),
  `grpc-timeout` (`grpc.rb:151-161`), `grpc-status` (`grpc.rb:49-70`),
  `grpc-message` percent decoding (`grpc.rb:76-78`), with leading zeros in
  `grpc-status` accepted (`spec/grpc_spec.rb:14-20`), `grpc-status-details-bin`
  (`grpc.rb:109-120`, `lib/connectrpc/metadata.rb:19-36`), Content-Length
  (`protocol.rb:167-174`), Accept-Encoding weights (`protocol.rb:137-144`),
  `grpc-encoding` (`grpc.rb:176-186`) and the gRPC-Web Accept list, capped at
  8 KiB and 32 entries (`grpc_web.rb:24-60`). The timeout encoders saturate:
  `Deadline#timeout_ms` at ten digits (`lib/connectrpc/deadline.rb:45-48`) and
  `GRPCProtocol.timeout` at `99999999H` (`grpc.rb:163-174`); `timeout` and
  `request_deadline` share one unit table (`grpc.rb:23`).
- `Protocol.metadata` omits any field whose name or value is outside Connect's
  metadata contract (`protocol.rb:146-161`). `Protocol.headers` lower-cases
  every name first (`protocol.rb:92-95`).
- Observed at `83d924b` on Ruby 3.4.12, calling the server entry points
  directly: a header whose name is a UTF-8 string with an invalid byte
  (`"x-\xFF"`) makes `downcase` in `Protocol.headers` raise `ArgumentError`, and
  so does an invalid byte in a `content-type` value, through `GRPCWeb.intent?`
  (`grpc_web.rb:13-15`) or the codec match. On a server without instrumentation
  or a host lifecycle, `Server#call` answers 500 `internal` and reports the
  error to `on_error` once a Connect request reaches normalization: at
  `server.rb:189` for POST and `:235` for GET, both inside the generic rescue
  (`:201-207`). Once `process_call` is reached, a server without Connect answers
  415 and an unsupported method 405 before that (`server.rb:176-181`), and an
  oversized GET query fails first at `:234` (D2). A gRPC-Web-enabled server
  reaches the same GET path, because `request_protocol` classifies a Connect GET
  without touching the headers (`server.rb:65-73`); for any other request it
  normalizes first, in `cors_response` when a CORS policy covers the path and
  otherwise in the explicit `request_protocol` call (`server.rb:96-98`,
  `grpc_web_cors.rb:67-75`), so the name raises there before any 415 or 405.
  Once normalization runs on any other path, the `ArgumentError` escapes:
  - the public `request_protocol` (`server.rb:65-73`), reached through
    `start_call` (`:87`, `:108`), the gRPC-Web check in `Server#call` (`:98`)
    and `cors_response` (`lib/connectrpc/grpc_web_cors.rb:71`), and called
    directly by the Async host
    (`gems/connectrpc-async/lib/connectrpc/async/application.rb:45`, `:61`,
    `:77`, `:127`);
  - the `record_request_metadata` normalization with a host-supplied lifecycle
    (`server.rb:114`);
  - the native entry points `call_stream`
    (`lib/connectrpc/streaming/server.rb:20`), `call_grpc`
    (`lib/connectrpc/grpc_server.rb:37`) and `call_grpc_web`
    (`grpc_web_server.rb:32`), and `cors_response` itself
    (`grpc_web_cors.rb:75`).

  Invalid bytes in other parsed header values give mixed outcomes, observed
  the same way on a gRPC-Web server and by the round-3 plan reviewers:
  - `accept` with a UTF-8-tagged invalid value raises `ArgumentError` out of
    `Server#call` from the comma split in `GRPCWeb.representation`
    (`grpc_web.rb:29`), which `call_grpc_web` re-raises
    (`grpc_web_server.rb:56-64`); a binary-tagged value does not raise there;
  - `grpc-timeout` and `content-length` give `internal` "Internal error" with
    the `ArgumentError` sent to `on_error`, instead of `internal` "Invalid
    grpc-timeout" (`grpc.rb:154-155`) and `invalid_argument` "Invalid
    Content-Length" (`protocol.rb:167-174`);
  - `connect-timeout-ms` on a Connect GET gives 500, because GET parses the
    timeout on its own path (`server.rb:233-244`), while on a Connect POST it
    and `content-encoding` give 400 "Malformed request metadata"
    (`server.rb:421-428`);
  - ordinary metadata values are omitted.

  Whether any supported host can deliver such a name or value is not
  verified.

Package-owned parsers:

- hyper's `wire::Frames` follows HTTP/2 frame headers in both directions across
  arbitrary socket reads and writes. On the read side it records GOAWAY last
  stream ids and codes and the server's first SETTINGS; on the write side, the
  HEADERS stream ids and SETTINGS ACK the client offers. A malformed GOAWAY,
  one that raises the last stream id, a CONNECT request or a client frame it
  cannot follow sets `disabled`, after which no request counts as unprocessed;
  a first GOAWAY before the server's SETTINGS has completed sets `refused`; a
  server-frame reader that loses its place sets `started`, so the preface
  verdict never claims a missing preface
  (`gems/connectrpc-hyper/ext/connectrpc_hyper/src/wire.rs:70-95`, `:384-394`,
  `:213-243`, `:283-300`, `:303-466`). Its seven unit tests
  (`wire.rs:576-670`) feed hand-written frame sequences one byte at a time
  through two helpers (`:590-600`, `:614-624`); `hyper:check` runs them
  with `cargo test --locked --lib` (`gems/connectrpc-hyper/scripts/check.rb:12`).
- Three CONNECT reply readers apply the same head rules: core NetHTTP
  (`lib/connectrpc/transports/net_http.rb:160-162`, `:232-261`), the Async
  `ProxyTunnel` (`gems/connectrpc-async/lib/connectrpc/async/proxy_tunnel.rb:21-25`,
  `:61-135`) and hyper (`gems/connectrpc-hyper/ext/connectrpc_hyper/src/conn.rs:812-904`,
  whose comment names core's checks as its model at `:873-874`). Each caps the
  head at 10 MiB. Their surplus rules differ by mode: NetHTTP tunnels only
  HTTPS and rejects bytes read with the head; Async and hyper peek, consume
  only through the head's end, and reject surplus only in strict (TLS) mode,
  since an h2c server may speak first (`proxy_tunnel.rb:61-73`,
  `conn.rs:770-809`). Their surplus is only what the peek that found the head's
  end returned past it; the peek asks for at most 16 KiB or the room left under
  the cap, so bytes queued beyond that window are not seen
  (`proxy_tunnel.rb:92-110`, `conn.rs:830-866`). hyper's reader takes a
  concrete `Socket` over a `TcpStream` (`conn.rs:96-131`).
- The Async HTTP/1.1 client owns its status-line, Content-Length and
  transfer-coding checks and a 16 interim-response cap
  (`gems/connectrpc-async/lib/connectrpc/async/http1_connection.rb:20-80`),
  over protocol-http1's line and header parser. Falcon frames the body of a
  request that offers `Upgrade` normally (`gems/connectrpc-falcon/lib/connectrpc/falcon/http1.rb:335-340`)
  and has its own `connect-timeout-ms` check to bound body reads
  (`http1.rb:475-481`).
- HTTP/1.1 and HTTP/2 framing, HPACK, protobuf and JSON parsing are upstream:
  protocol-http1, protocol-http2, hyper/h2, google-protobuf and the json gem.
  The Async package owns receive-window accounting over protocol-http2
  (`docs/development.md:326`), not frame parsing.

### Existing evidence

- Framing specs read whole inputs or one byte at a time through a `fragment: 1`
  reader (`spec/streaming_spec.rb:23-34`, `:92`), and enumerate flags,
  truncations and limits as fixed examples (`:102-175`, `:299-305`).
- gRPC-Web specs cover separately padded groups and quartet-splitting chunks for
  fixed size lists (`spec/grpc_web_spec.rb:55`, `:115`, `:146`), fixed invalid
  bodies (`:216`) and text output fragments (`:463`).
- Gzip specs cover concatenated members, corrupt headers, CRC, ISIZE,
  truncation and trailing data, and an inflation bomb, each with fixed inputs
  (`spec/gzip_spec.rb:157`, `:166`, `:361`).
- GET specs enumerate base64 and query cases (`spec/get_spec.rb:107-128`) and
  the four independent bounds (`:219`).
- The Falcon suite covers its Upgrade framing and rejected input
  (`upgrade_spec.rb`, `rejected_input_spec.rb`, listed in
  `docs/development.md:348-350`).
- No spec generates inputs, chunkings or mutations. `Random` appears in specs
  only as fixed payload bytes (`spec/gzip_spec.rb:386`) and scripted backoff
  sequences.
- Conformance and the Go peers send well-formed traffic plus named error cases,
  segmented however their own writers flush. They cannot choose read
  boundaries inside a prefix or quartet, and the official runner has no Web
  text axis (`docs/support.md:288-289`).

### Tooling and CI

- CI runs only the `ci.yml` jobs that `CIScope::JOBS` maps
  (`scripts/ci_scope.rb:22-52`). A top-level `spec/*_spec.rb` selects `static`
  and `specs`; any other `spec/` path selects every job (`:73-76`). A path
  outside docs, gems and those rules, `lib/` included, also selects every job
  (`:209-214`). `spec/ci_scope_spec.rb:270-272` requires every gated `ci.yml`
  job to be mapped.
- The `specs` job runs `mise run test` on Ruby 3.4.12 and 4.0.9
  (`.github/workflows/ci.yml:111-143`); `async_specs` runs `async:test`
  (`ci.yml:391-427`); `hyper` runs `hyper:verify` (`ci.yml:999-1048`), which
  includes `hyper:check`.
- The lifecycle campaign is the precedent for a non-gating long run: a scheduled
  `soak.yml` matrix with a run deadline, a recorded seed, a report artifact and
  an alert issue (`.github/workflows/soak.yml`, `docs/ci.md:222-240`,
  `docs/development.md:883-947`). It runs RSpec with its own options file and
  helper, so SimpleCov never starts (`docs/development.md:903-905`). It first
  ran after merge, because a workflow can be dispatched only once its file
  exists on the default branch
  ([#99](https://github.com/jimeh/connectrpc-ruby/pull/99),
  [workflow_dispatch](https://docs.github.com/en/actions/reference/workflows-and-actions/events-that-trigger-workflows#workflow_dispatch));
  once it has run, it can be dispatched against another branch or tag. Alerts
  cover only the workflows listed in `.github/workflows/scheduled-alerts.yml:11`
  and `scripts/scheduled_alert.rb:18-22`.
- Tool pins stay exact and must be at least seven days old
  (`docs/development.md:492-498`, `Gemfile:7`). Every bundle is independent:
  root, Rails, Async, Falcon, hyper and the others each have their own Gemfile.
- hyper builds with Rust 1.98.0, checks MSRV 1.85 with `cargo build --lib`
  (`gems/connectrpc-hyper/scripts/msrv.rb:15`), and adds crates only through
  `hyper:cargo:update`, the seven-day age rule, `cargo deny`, `cargo audit` and
  the notices file.

### Tools considered

- pbt ([README at v1.0.0](https://github.com/ohbarye/pbt/blob/v1.0.0/README.md)):
  MIT, no runtime dependencies, Ruby >= 3.3; shrinking, seed replay, stateful
  tests and optional Ractor workers. Releases
  [0.9.0](https://rubygems.org/gems/pbt/versions/0.9.0) on 2026-11-23 and
  [1.0.0](https://rubygems.org/gems/pbt/versions/1.0.0) on 2026-11-27.
- prop_check ([README at v1.0.2](https://github.com/Qqwy/ruby-prop_check/blob/v1.0.2/README.md)):
  MIT, no runtime dependencies; generators with shrinking and RSpec use.
  [1.0.2](https://rubygems.org/gems/prop_check/versions/1.0.2) released
  2025-03-14.
- Ruzzy ([README at v0.8.0](https://github.com/trailofbits/ruzzy/blob/v0.8.0/README.md)):
  coverage-guided libFuzzer fuzzing of pure Ruby through a tracer script, built
  with a recent clang and run with an `LD_PRELOAD`ed sanitizer runtime. Version
  0.8.0 supports only Linux x86-64 and AArch64; Mac and Windows go through its
  Dockerfile. [0.8.0](https://rubygems.org/gems/ruzzy/versions/0.8.0) is
  AGPL-3.0-only, released 2026-04-27.
- cargo-fuzz requires a nightly Rust toolchain for its `-Z` sanitizer flags
  ([setup.md](https://github.com/rust-fuzz/book/blob/18cfe0e68cfee717392552d3511bac08458d2c01/src/cargo-fuzz/setup.md)).
  proptest 1.12.0 declares Rust 1.88, above hyper's MSRV, and 1.11.0 declares
  1.85 ([crates.io index entry](https://index.crates.io/pr/op/proptest)).

Release dates and licenses are from the RubyGems version pages and the
crates.io index on 2026-12-10.

## Decisions

Each decision gives the recommendation, then the alternatives considered.

### D1. Targets, ranked by risk

Risk is the product of exposure (peer-controlled bytes on a default path),
incremental state (behaviour that depends on read boundaries) and the cost of
the failure. Rank decides phase order.

| Rank | Target | Code | Failures it guards against | Why existing evidence misses it |
| --- | --- | --- | --- | --- |
| 1 | Envelope reader | `Streaming::Framing` and its gRPC and Web subclasses | Wrong frames or a hang when a prefix or payload splits across reads; payload read before the wire bound is checked; decoded bound skipped after inflate; wrong error code or direction; input over-read | Specs use whole or one-byte reads; peers choose their own segmentation |
| 2 | Terminal and end of input | `Session` receive, `accept_terminal`, `verify_tail`, `request_complete?`, gRPC trailers, Web tail check | Success before a valid terminal or EOF; a second terminal, data after a terminal or a missing terminal accepted; wrong response count | Fixed examples of each malformation, never combined or truncated at random points |
| 3 | gRPC-Web input and output | `GRPCWeb::Input`, `GRPCWeb.terminal`, `GRPCWeb::Output` | Wrong bytes when quartets and padding split across reads; encoded and decoded bounds checked on the wrong side of decoding; partial quartet or short Content-Length accepted; a response terminal that is missing, misplaced, mis-sized or over its limit | No conformance text axis; fixed size lists only |
| 4 | Gzip decode | `Compression.decode` and its three callers | Member boundary or trailing-data errors; output retained past the limit; a native error that escapes as an unexpected exception; caller mapping in the wrong direction | Fixed corrupt inputs, including single-byte CRC and ISIZE flips and a corrupt member after a valid one (`spec/gzip_spec.rb:166-183`); no randomized mutations |
| 5 | GET query | `GetQuery.parse`, `.payload`, `.decode_base64` | Wrong control values under percent-encoding variants; caps applied to encoded instead of decoded bytes; unknown values returned in the parsed controls; long gaps between deadline checks | Fixed query list |
| 6 | Header, status and timeout fields | The header parsers listed above, `Protocol.headers`, `Protocol.metadata`, `Server#request_protocol`, `cors_response` and the server entry points (`call`, `call_stream`, `call_grpc`, `call_grpc_web`) | An exception other than the documented `Error` (see the observed header-name case); wrong code or direction; Accept work beyond its caps | Each parser has a few fixed values |
| 7 | JSON terminals and error bodies | `Streaming.parse_terminal`, `Protocol.parse_error`, `wire_error_fields` | Exceptions other than the mapped ones on deep, wrong-typed or invalid-encoding JSON; local diagnostics leaking into public messages | Fixed shapes copied from connect-go's tolerated set |
| 8 | hyper frame tap | `wire::Frames` and the `Wire` record | A panic on a short or odd frame; a GOAWAY, SETTINGS, offered HEADERS or ACK missed or invented, or `disabled` or `refused` set wrongly, when headers split across reads; all of these drive retry eligibility and the preface verdict | Hand-written sequences split one byte at a time |
| 9 | CONNECT reply heads | NetHTTP, Async `ProxyTunnel`, hyper `proxy` | A head misclassified or its end missed across reads (including the three-byte carried scan); bytes after the head consumed; surplus accepted in strict mode or rejected for h2c | Fixed proxy replies per transport |

Later targets, outside these phases until a phase PR or issue adds them:

- The Async HTTP/1.1 client head checks (`http1_connection.rb:20-80`): its own
  status-line, Content-Length and transfer-coding policy over protocol-http1's
  parser. The fixed-case specs in `http1_transport_spec.rb` stay the evidence.
- Falcon's `connect_expires` (`falcon/http1.rb:475-481`): a property that it
  accepts exactly the values core's `request_deadline` accepts.
- The host input adapters that re-chunk bodies for core: Async
  `Internal::Input` (`gems/connectrpc-async/lib/connectrpc/async/internal.rb:330-373`)
  and Falcon's `HTTP1StreamInput`. Core treats an empty chunk as end of input,
  so an adapter that passed an empty body chunk through would end a request
  early. Whether the protocol-http bodies they wrap can yield one is not
  verified; the first step is to check that.

Falcon's Upgrade body framing is covered by its fixed specs and needs no
property: the choice is between two upstream framings, not a parser.

Excluded: upstream parsers (HTTP/1.1, HTTP/2, HPACK, protobuf, JSON), which
belong to their own projects, and handler or binding behaviour. A property may
still feed upstream parsers malformed input to check how our code maps their
errors.

Alternative: rank by line count or coverage gaps. Rejected: coverage does not
show read-boundary state or error direction, which are the main risks here.

### D2. Oracles

No property uses the code under test as its only oracle. Each property compares
the code with one of:

1. **A spec-level model.** A whole-buffer reference written in spec support from
   the protocol text, not from the implementation: the envelope grammar
   ([Connect protocol](https://connectrpc.com/docs/protocol/#streaming-request),
   `connectFlagEnvelopeEndStream` at
   [protocol_connect.go#L48](https://github.com/connectrpc/connect-go/blob/v1.21.1/protocol_connect.go#L48)),
   the gRPC field grammars and timeout units
   ([PROTOCOL-HTTP2.md#L31-L39](https://github.com/grpc/grpc/blob/v1.76.0/doc/PROTOCOL-HTTP2.md#L31-L39),
   [#L109-L114](https://github.com/grpc/grpc/blob/v1.76.0/doc/PROTOCOL-HTTP2.md#L109-L114)),
   whose `grpc-status` grammar (`1*DIGIT`) already allows the leading zeros the
   repository accepts (`spec/grpc_spec.rb:14-20`), widened where the repository
   deliberately accepts more, such as a zero `grpc-timeout` in any unit and with
   any allowed number of digits (`0S`, `000m`) as an already expired deadline,
   although the grammar asks for a positive value (`grpc.rb:154-160`,
   `spec/grpc_spec.rb:64`), the CONNECT reply head language below, and the
   repository's documented limits and error table. The model has no
   incremental state and no limits other than the documented ones.

   The CONNECT head model takes the HTTP/1.1 head grammar
   ([RFC 9112 section 4](https://www.rfc-editor.org/rfc/rfc9112.html#section-4),
   [section 5](https://www.rfc-editor.org/rfc/rfc9112.html#section-5)) as its
   baseline and restates it as the language all three readers share, apart from
   the bare-CR divergence D3 item 9 records (`net_http.rb:160-162`,
   `proxy_tunnel.rb:23-25`, `conn.rs:812-826`, `:875-894`): a line ends at
   `\r?\n` and the head at the first `\r?\n\r?\n`, so bare and mixed LF endings
   are accepted, which
   [RFC 9112 section 2.2](https://www.rfc-editor.org/rfc/rfc9112.html#section-2.2)
   permits but does not require; the version is only
   `HTTP/1.0` or `HTTP/1.1`, narrower than the grammar; the status line may end
   at the code with no space after it (`HTTP/1.1 200`), although the grammar
   requires one; the reason may hold any bytes except CR and LF, including
   controls the grammar excludes; and a field line is checked only for a
   `token:` prefix, not against the field-value grammar, so an obs-fold
   continuation line is rejected, where
   [section 5.2](https://www.rfc-editor.org/rfc/rfc9112.html#section-5.2)
   has a user agent replace it with a space. A shared corpus case pins
   each of these differences.

   Where a reader checks incrementally, the first error depends on where the
   read boundaries fall. The model then takes the case's read boundaries as
   input and reports the fault that becomes observable at the earliest read,
   breaking ties in the reader's documented check order: for envelopes, flags,
   then length against the wire bound, then the payload (`framing.rb:90-111`);
   for Web input, the read's size against `amount`, the encoded bound, quartet
   decoding, then the decoded bound (`grpc_web_io.rb:27-42`); for a Connect
   client-streaming response, the frame checks on a second data frame (flags,
   bounds, inflate), then its count check, then binding decode
   (`session_messages.rb:124-129`, `:152-170`); for a final gRPC status, the
   field block, then `grpc-status` cardinality, then a missing status (the HTTP
   fallback), then `grpc-message` cardinality, then status details, and only
   then the code and decoded message (`grpc.rb:80-99`); for a Connect GET, the
   query size check, then header normalization (`server.rb:235`, where an
   invalidly encoded name is the header-name finding), then deadline setup (a
   syntactically invalid timeout is deferred, while an invalidly encoded one
   raises `ArgumentError` there and ends as a 500 today), then `parse` faults,
   then the codec 415, then the body check: a deadline check, then
   `content-length` (a well-encoded invalid value is `invalid_argument`, while
   invalid UTF-8 raises in the pattern match and is the `content-length`
   value-side finding), then a positive length as 415 with no body read
   (`server.rb:281`, `spec/get_spec.rb:188`), and otherwise a one-byte read,
   another deadline check, and a non-empty body as 415 (`server.rb:278-286`,
   `protocol.rb:167-174`), then the `compression` control (`unimplemented`) and
   the `connect` version control (`invalid_argument`), then the missing message,
   the deferred timeout error, a deadline check and the unknown method
   (`server.rb:233-262`, `:278-299`, `:430-439`; precedence pinned by
   `spec/get_spec.rb:149-162`), and last the payload (`server.rb:264`): for
   base64, its alphabet, group shape, decoded size and finally its canonical
   unused bits (`get_query.rb:57-71`); for a plain message, UTF-8 validity and
   then size (`get_query.rb:47-52`). That GET order is `process_get`'s, which an
   uninstrumented Connect server reaches directly. Today a server with
   instrumentation or a host lifecycle normalizes headers in `Server#call` first
   (`server.rb:114`), and a gRPC-Web-enabled server does so for non-GET requests
   in `cors_response` when a CORS policy covers the path, or else in the
   explicit `request_protocol` call (`server.rb:96-98`), ahead of the 405 and
   415 checks (`server.rb:176-181`); there an invalidly encoded name precedes
   every other fault. The model takes that name's position from D9's fix. The
   Web reader asks its input for the smaller of `amount` and the encoded room
   left plus one, but checks the returned size against `amount`, so a return
   above the actual request but within `amount` reaches the encoded bound
   instead. The model still computes from whole fields, not from the reader's
   state. For any case with more than one fault, this model is authoritative,
   and the single-fault properties in D3 apply only to cases with one fault.
2. **A reference encoder.** Inputs are built from known values: messages are
   framed by a spec encoder, gzip members come from `Zlib::GzipWriter`, base64
   from `Array#pack`, queries from a form encoder with randomized escaping. The
   expected output is the known value, not a decode.
3. **A different implementation, as a secondary check.** gzip is cross-checked
   with `Zlib::GzipReader`, read in bounded `readpartial` pieces member by
   member under one output limit across all members. `unused` holds only the
   bytes the reader had already pulled past its member, so the next member
   starts at the input position minus that count
   ([zlib.c#L4063-L4074](https://github.com/ruby/zlib/blob/v3.2.3/ext/zlib/zlib.c#L4063-L4074),
   [#L4113](https://github.com/ruby/zlib/blob/v3.2.3/ext/zlib/zlib.c#L4113)).
   D3 item 4 gives the policy where they differ. The three CONNECT readers are
   checked against each other after each has been checked against the head
   model. Agreement between implementations never replaces the model, because
   hyper's reader and the Async one are ports of core's.

Successful decodes are checked against the model for every chunking, and
first errors against the model for that case's chunking, never by comparing
two chunkings of the parser with each other.

When the code and the oracle disagree, the disagreement is a finding to triage,
not automatically a code bug. A model or expectation changes only with a cited
source (a protocol document, a connect-go or grpc-go behaviour with a pinned
link, or a repository contract), recorded in the case's note.

Alternative: differential testing against the Go peers for every target.
Deferred: connect-go and grpc-go do not export their envelope readers, and a Go
harness per target costs a build and process boundary for each case. The pinned
Go toolchain stays available for one-off checks when a model is in doubt.

### D3. Properties per target

Every property also asserts the shared invariants in D4. Inputs come from a
grammar generator plus a mutator (flip, truncate, insert, duplicate, splice)
applied to valid inputs. Every input is fed under a random chunking whose
interior reads return 1 to 16,384 bytes and never more than the reader asked
for, as the existing `fragment` helper does (`spec/streaming_spec.rb:23-34`),
biased toward 1-byte, prefix-sized and boundary-crossing splits. Over-long reads
are separate generated cases. A `nil` or empty read means end of input to these
readers, so it appears only where the case ends its input, and premature end of
input is its own generated fault: clean before a prefix, truncation inside one
or inside a payload.

1. **Envelope reader.**
   - Fragmentation invariance: for every generated byte sequence and chunking,
     the frames read equal the model's, and the final outcome (clean end,
     terminal, or first error code and message) equals the model's for that
     chunking (D2).
   - Wire bound before payload: for a prefix with valid flags, a length above
     the applicable wire or terminal bound fails `resource_exhausted` after the
     reader has consumed exactly the 5 prefix bytes.
   - Decoded bound after inflate: a compressed payload within the wire bound
     whose inflated size exceeds the message or terminal bound fails
     `resource_exhausted`; at exactly the bound it succeeds.
   - Direction: each malformation's code matches the model's table for Connect
     request, Connect response, gRPC and Web request.
   - Skip path: with `skip_data: true`, data frames get the same flag, wire
     and truncation checks as a full read, while their payloads are neither
     inflated nor checked against the decoded bound. A skipped frame holding
     malformed or over-limit compressed data therefore passes, so the call
     reaches its terminal where a full read would fail first; the model
     predicts each path's outcome separately, and the terminal results are
     compared only for cases where both paths reach the terminal.
   - Over-long chunks: an input that returns more than `exact` still needs fails
     "Input exceeded requested fragment"; one that returns more than the 16 KiB
     request but no more than is still needed is accepted, as today.
2. **Terminal and end of input.** Generated response streams (data envelopes,
   terminals with and without errors, trailing bytes, truncation anywhere) run
   through the public client calls for each streaming method kind and gRPC unary
   over a scripted exchange, so each takes its real receive path: gRPC unary and
   client streaming drain surplus messages with `skip_data: true`
   (`lib/connectrpc/streaming/client_execution.rb:98-123`), and every frame
   after the first follows the skip-path rules in item 1. The scripted exchange
   keeps the production exchanges' contract: `response_trailers` raises
   `StreamStateError` until the response reaches EOF
   (`gems/connectrpc-async/lib/connectrpc/async/stream_exchange.rb:324-328`,
   `gems/connectrpc-hyper/lib/connectrpc/hyper/exchange.rb:47-51`), unlike the
   fixed gRPC fixture, which returns trailers at once and whose `finish` does
   nothing (`spec/grpc_spec.rb:98-104`), and scripts may make `finish` fail. A
   final field block without `grpc-status` reaches the parser's HTTP fallback
   (`grpc.rb:85-89`), while absent final HEADERS is the transport's failure, as
   hyper's `finish` raises "Missing final gRPC HEADERS" (`exchange.rb:59`); the
   corpus keeps both. A planted fault that reads trailers before EOF fails at
   the script. Connect unary has no envelopes; its error body is item 7's. The
   model sorts each into one of three outcomes:
   - valid OK completion: an OK terminal, then EOF, with exactly one response
     for unary and client streaming and any number including zero for server
     streaming and bidi; only this outcome succeeds;
   - valid remote failure: a well-formed error terminal, or non-OK gRPC trailers
     including a trailers-only response, then EOF; the call fails with the
     peer's error. A final `grpc-status` that is present but not a valid number,
     beside a valid `grpc-message` and no `grpc-status-details-bin`, is a remote
     failure with code `unknown` and the decoded peer message (`grpc.rb:84-99`),
     whereas the same value on a non-end-stream initial head fails locally with
     `unknown` "Malformed initial grpc-status" (`streaming/strategy.rb:50-52`).
     With status details present, a non-numeric final status fails `internal`
     "Invalid gRPC status details" before `grpc-message` is used (`grpc.rb:93`,
     `:109-120`). gRPC counts surplus responses and leaves cardinality to the
     terminal, where a non-OK status wins (`session_completion.rb:98-102`,
     `spec/grpc_spec.rb:176`); a surplus frame holding malformed gzip before
     non-OK trailers is a control where the remote status wins
     (`spec/grpc_spec.rb:164`, `:176-183`), and a surplus frame over the wire
     bound is the counter-control that still fails (`:185-190`). Connect checks
     a client-streaming call's count once a second data frame has passed its
     frame checks, so a well-formed second response fails `unimplemented` before
     a later error terminal is read, while a malformed or truncated second frame
     fails with its framing error (D2 order), which the corpus pins;
   - malformed: anything else, which fails with the model's first error.

   Transport completion comes last: after the terminal parse, the count check
   and, for Connect, `verify_tail`, the client calls `finish` before it raises
   a remote error or returns (`session_completion.rb:54-63`, `:77-91`). A
   script's failing `finish` therefore turns an OK completion or a valid
   remote failure into that failure, and ranks below the earlier checks. A
   script with no final HEADERS fails `finish` as production does, so that
   corpus case expects `internal` "Missing final gRPC HEADERS". The corpus
   pairs one response and valid OK trailers with a failing `finish` and with
   a succeeding one, and a planted fault that skips or swallows `finish`
   fails the property.

   The server side checks `request_complete?` and the Web tail check the same
   way. gRPC cases vary trailers-only heads and trailers.
3. **gRPC-Web input and output.**
   - Input: for raw bytes split into flush groups, each separately base64
     padded, then chunked arbitrarily, decoded bytes equal the raw bytes.
     Mutated encodings fail `invalid_argument` exactly when the model's quartet
     check fails and no earlier check rejects the same read.
   - Input bounds: each read checks the encoded bound on its raw bytes, then
     decodes, then checks the decoded bound, so the expected first error comes
     from the D2 model over the case's reads. Each bound is driven at, below
     and above its limit, with and without a declared Content-Length; valid
     input reaches the encoded bound only through many one-byte padded groups,
     so the encoded cases also use Content-Length and malformed input.
     Over-long reads cover both sides of the D2 rule: a return above `amount`
     fails `resource_exhausted` "Message exceeds byte limit"
     (`grpc_web_io.rb:33`), and a return above the clamped request but within
     `amount` fails "Encoded request exceeds byte limit" (`:34-36`).
   - Output: generated handlers (messages, errors, trailers near and over the
     status limits) run through the server's Web path with a recording output,
     so the server, not the harness, decides the order of writes. An independent
     Web response decoder in spec support reads the recorded bytes in binary and
     text. Its data frames must equal the messages the handler emitted, in
     order, with their lengths and bytes. A completed response then has exactly
     one `0x80` terminal, last, with a correct length and the expected
     `grpc-status` and fields. The model decides replacement the way
     `GRPCProtocol.terminal` does, before Web serialization: the binary status
     details from `codec.encode_status` are checked against the status limit
     (`grpc.rb:126-127`), then the field block, where each field counts its name
     and value plus 32 bytes and the details field's value is the base64
     spelling, against the smaller of the status wire limit and the gRPC field
     limit (`lib/connectrpc/grpc.rb:37-46`, `:122-143`). Over either, the
     terminal is the minimal replacement. The Web line size check that follows
     (`grpc_web.rb:96-101`) cannot fire once both pass, so the property does not
     plant a fault there. When even the minimal status cannot fit, the expected
     outcome is a `resource_exhausted` raise with the output aborted and no
     terminal written. The corpus keeps the status wire limits 44 and 43 as the
     boundary (`spec/grpc_web_spec.rb:532-539`), and adds a case whose binary
     details fit the status limit while their base64 spelling exceeds it and the
     field block still fits, which keeps the details.
4. **Gzip decode.**
   - Concatenated members of generated messages decode to their concatenation.
   - Policy against the bounded reference: empty input decodes to empty output
     by design (`GzipReader` rejects it). `GzipReader` also rejects header
     flag `0x02` as "multi-part"
     ([zlib.c#L2786-L2791](https://github.com/ruby/zlib/blob/v3.2.3/ext/zlib/zlib.c#L2786-L2791)),
     which [RFC 1952](https://www.rfc-editor.org/rfc/rfc1952.html) section 2.3.1
     defines as FHCRC
     and the decoder accepts, so the reference cannot decide FHCRC members by
     itself. For each FHCRC member, in order and before handing it to the
     reference, the harness checks the stored 16-bit header CRC against the
     low 16 bits of the CRC-32 of the header bytes before it, as section 2.3.1
     defines. A header that ends before its CRC, or a mismatch, is malformed,
     because it precedes any output. A match goes to the reference as a copy of
     the input from the member's start to the end of the input, with the flag
     cleared and the two CRC bytes removed, so output and limit decisions follow
     the rules below, and the next member starts in the original input at the
     member's start plus the copy-relative offset the reference reports plus
     two. The corpus pins a member of each kind, where the decoder returns the
     payload for a correct header CRC and raises `Malformed` for a corrupt one,
     and an FHCRC member followed by a plain member. The reference reads each
     member in bounded pieces under the same output limit, and members are
     decided in order: a member with no fault decodes, output past the limit is
     `resource_exhausted`, and a reader error is malformed. A member that both
     crosses the limit and fails validation, by a bad trailer or by corruption,
     may fail either way, because zlib can detect the error before Ruby delivers
     the crossing output callback; the corpus pins both sides of that boundary
     (a three-byte member under a two-byte limit is `resource_exhausted` with a
     valid trailer and `Malformed` with a corrupt CRC). Otherwise the decoder
     fails exactly when the reference rejects, and on success returns the same
     bytes.
   - Retention: the property records each native output callback as
     `spec/gzip_spec.rb:361-380` does, and asserts that inflation stops at the
     first callback whose output crosses the limit. That is the observable form
     of the design's bound. Whether the crossing chunk reached the internal
     buffer before the raise is not observable without inspecting private
     state, and the buffer is discarded with the error, so it is not claimed.
   - Callers: each caller's public code follows its documented mapping for
     `Malformed`, for every other `Zlib::Error` the inflater raises on generated
     input, and for over-limit output.
5. **GET query.**
   - For generated control and unknown fields with random percent-encoding, `+`
     for space and field order, parsed controls equal the model's, and unknown
     fields are absent from them; whether the parser buffers an unknown value
     before dropping it is not observed, so it is not claimed. Repeated known
     keys, malformed escapes and noncanonical base64 fail `invalid_argument`.
     Caps apply to decoded bytes, and the model follows the code's truncation
     rather than the protocol text, which sets no cap: a known control's value
     keeps its first 16 decoded bytes and a field name its first 12, with no
     error, while the bytes past the cap are still decoded and validated, as
     for unknown values. (Phase 4 correction: this item's `get_query.rb`
     references are to the file as #299 changed it.) Decoding faults surface
     in byte order (`get_query.rb:24-36`, `:130-154`): fields left to right,
     and within a field the name is decoded, then the repeat check runs, then
     value bytes are decoded in order, each escape before the cap check for
     that byte. Deadline checks follow their own schedule, which the model
     also follows, and each check precedes the bytes it covers: the field scan
     checks before reading each 1,024-byte run from the field's first byte,
     its `&` included (`:117`); name and then value decoding each check before
     their first byte and before any token that could end more than 1,024
     bytes after the last check, an escape (3 bytes) being the widest
     (`:133-136`); and one check follows the last field (`:37`). There is no
     separate check before each field, as there was at `83d924b`; the scan's
     first check takes its place. An expiry during a field's scan therefore
     precedes any decoding fault in that field. The
     corpus pins `message=AAAA%GG` (`invalid_argument`) and `message=AAAAA%GG`
     (`resource_exhausted`) under a wire limit of 3, whose `message` cap is 4,
     and a malformed name escape before an over-cap `message`
     (`invalid_argument`).
   - Payload: canonical padded and unpadded URL-safe base64, generated from
     known bytes, decodes to those bytes, and a plain `message` returns its
     bytes when they are valid UTF-8. Through the server, the GET query limit
     is set separately, while the `message` cap and the decoded limit both
     derive from the request wire limit (`get_query.rb:32`,
     `server.rb:47-48`, `:247`, `:264`), so inputs are chosen so that each
     bound fires alone under one wire limit, as `spec/get_spec.rb:219` does.
     Direct `GetQuery.parse` and `.payload` cases may vary the two separately.
     The decoded size is checked before decoding (`get_query.rb:64`), so an
     input that is valid in alphabet and shape, over the decoded limit, and
     has nonzero unused bits in its last group (such as `AAB=` under a
     one-byte limit) fails `resource_exhausted`, not `invalid_argument`.
   - Deadline cadence: with a deadline stub that counts checks and expires
     after N, parsing fails `deadline_exceeded`, and the property records the
     bytes scanned between consecutive checks. It asserts the intended bound of
     at most 1,024 scanned bytes between checks, generating escapes that
     straddle check offsets in names and values, including a field with no
     `=`. Today's `component` decoding has no such bound for either (see
     Verified facts), so the first straddling case is a phase 4 finding,
     handled under D9. If phase 4 leaves it pending, every case with an escape
     whose second or third byte sits at a multiple of 1,024 from its
     component's start, in a name or a value, runs in a pinned variant that
     asserts today's outcome, so the generated cases neither fail every run
     nor stop running.
6. **Header fields.**
   - Each parser is total over generated values: arbitrary bytes, both string
     encodings, invalid UTF-8, repeated entries and values at digit-count
     limits. It returns a value or raises the documented `Error` with the
     model's code; it never raises another exception. (Phase 4 correction: the
     parsers are total only over normalized headers, so the property passes
     its fields through `Protocol.headers` first. After D9's fix that reads a
     string that is invalid in its encoding, or whose encoding is not
     ASCII-compatible, as bytes. Server entry points and clients normalize
     first, the gRPC client's trailers-only HEADERS and trailers included.
     `Instrumentation.carrier` reads names the same way and keeps raw values;
     the Connect unary trailer snapshot (`Instrumentation.unary_carriers`)
     validates `Protocol.headers` fields, as the reply's trailers do. Two
     callers parse raw fields: the Net::HTTP transport passes
     `Net::HTTPResponse#get_fields("content-length")` to
     `Protocol.content_length!` (`net_http.rb:685`), and connectrpc-falcon's
     HTTP/1 Web input passes protocol-http1's fields to
     `GRPCProtocol.request_deadline` (`http1.rb:730`). A probe showed that
     both receive binary (ASCII-8BIT) strings, which the parsers reject with
     the documented `Error`; protocol-http1 also rejects a field name outside
     the token grammar before the host sees it. A raw invalid UTF-8 string
     passed straight to `Protocol.content_length!` still raises from its
     pattern match.)
   - Web `accept` caps: the property calls `GRPCWeb.representation` directly
     (a private constant, reached with `const_get`; `grpc_web.rb:123`), passes
     `accept` values whose `split` is counted, and counts calls to the per-entry
     parser (`GRPCWeb.accept_entry`), because the response is the same 406
     whichever guard rejects (`grpc_web.rb:24-36`). Counts are per call: an
     accepted request through a server entry point negotiates twice, in the
     preflight and again for the response (`grpc_web_server.rb:81`, `:48`),
     while one rejected by `accept` stops at the first. Total `accept` bytes
     over 8 KiB, summed across values, are rejected with no split, and exactly
     8 KiB is split; more than 32 raw elements are rejected with no entry
     parsed, while 32 valid entries parse each once. Raw elements are the
     comma-split pieces of each value, blanks and trailing empties included, and
     an entirely empty value counts as one element without a split, because
     `"".split(",", -1)` returns none (`grpc_web.rb:29`); the corpus seeds 32
     and 33 empty values from `spec/grpc_web_spec.rb:75-82`.
     Corpus cases pin two 4,100-byte values (rejected, no split) and 31 valid
     entries plus two blanks (rejected, no parse). Planted faults that move
     the byte cap below the split, or the entry cap below per-entry parsing,
     fail the property.
   - Timeouts: parsed values match the model's from the protocol's unit table
     with the zero widening, not from `TIME_UNITS`. The model computes the exact
     wire duration as a rational (amount times unit), and the parsed Float must
     be within a few ulps of that exact value, because the gRPC parser
     multiplies two Floats and the Connect parser divides by `1000.0`
     (`grpc.rb:158-159`, `server.rb:442-450`); for example `1921n` parses to
     `1.9210000000000003e-6`, one ulp above `1.921e-6`, and a corpus case pins
     it. Both parsers build a `Deadline` on the default monotonic clock, which
     adds the clock's value and keeps decaying (`deadline.rb:7-19`), so the
     property stubs that clock at zero through construction and observation,
     making `remaining` equal the parsed Float. The stub wraps only the parse
     and observation calls, so the per-case deadline and shrink cap keep real
     time. A zero `grpc-timeout` goes through `Deadline.expired`
     (`deadline.rb:21-27`) and is checked with `expired?`, while
     `connect-timeout-ms: 0` fails `invalid_argument` "Invalid Connect timeout"
     (`server.rb:446-447`). Encoder bounds compare the exact wire duration with
     the budget's exact value (`Float#to_r`), not two Floats. Encoder round
     trips run under a frozen clock at zero (`Deadline` takes a `clock:` and
     adds the budget to its value, `deadline.rb:11-19`, so a large clock value
     would absorb nanosecond budgets), so the tolerance measures only encoding,
     over Float budgets the format can represent: `GRPCProtocol.timeout` and
     `Deadline#timeout_ms` produce values within one unit of the budget and no
     less than the budget minus 1 ns, a tolerance for the budget's Float
     representation. The encoders do not round strictly upward (a budget of
     `0.001` encodes as `1` millisecond although its Float value is slightly
     larger), and the plan does not claim they do. Separate cases pin the
     saturated outputs (`99999999H` and ten digits) for budgets above them.
   - Every server entry point that takes a header map (`Server#call`,
     `request_protocol`, `call_stream`, `call_grpc`, `call_grpc_web` and the
     CORS path) never raises out for arbitrary names and values, including
     invalid bytes in every value a server parses. Each boundary has its own
     expected outcome: `request_protocol` only classifies, returning a protocol
     from the method and `content-type` and skipping header work for Connect GET
     (`server.rb:61-73`). The CORS path answers an allowed preflight with 204
     and its CORS fields when it owns the response, or keeps a supplied
     response's status and body and adds the CORS fields
     (`grpc_web_cors.rb:82-88`, `spec/grpc_web_spec.rb:395-400`). A supplied
     response whose own `access-control-*` fields conflict raises `internal`
     "Conflicting application CORS policy" (`grpc_web_cors.rb:112-116`); that
     response comes from the host, so the controls use compatible fields and the
     no-escape rule covers request headers only. It answers a disallowed origin
     or an oversized or invalid preflight with 403, and passes other requests
     on, decorated when the origin is allowed (`grpc_web_cors.rb:67-101`,
     `:121-142`). Both preflight paths have a control case. The dispatching
     entry points give a negotiation failure its bare HTTP status, such as 406
     for a malformed or unacceptable Web `accept` (`grpc_web_server.rb:71-83`),
     and give each malformed field value the documented RPC code for that field,
     not a generic `internal`. For a request that passes admission, an ordinary
     metadata field whose well-encoded name or a value is outside Connect's
     metadata contract does not reject the request: the whole field is omitted
     from the handler's request metadata, and adjacent valid fields are kept
     (`protocol.rb:146-161`). Admission comes first: gRPC and gRPC-Web count
     every field, including ones later omitted, against the field block
     (`grpc_server.rb:71`, `grpc_web_server.rb:115`), so a control enlarges an
     invalid field past that limit and expects `resource_exhausted` with no
     handler call. A name with invalid encoding is the header-name finding, and
     the property asserts the single outcome D9's fix sets for it, including the
     configuration controls D9 lists. This covers servers with and without
     instrumentation or a host-supplied lifecycle, with gRPC-Web enabled, and
     both Connect GET and POST. The public outcome is the same with and without
     instrumentation.
7. **JSON terminals and error bodies.** For generated JSON (valid shapes,
   wrong types, deep nesting, invalid encodings) and arbitrary bytes: the
   result is the model's error or the mapped `internal` or HTTP fallback, and no
   other exception escapes.
8. **hyper frame tap.** For generated frame sequences, including GOAWAYs shorter
   than 8 bytes, nonzero GOAWAY stream ids, SETTINGS and ACKs, HEADERS with and
   without CONTINUATION, and unknown kinds, fed under random splits through
   `Frames::read` and through the production `Tap` (`wire.rs:475-574`), whose
   inner stream is scripted so that each write returns pending, a partial count
   or an error independently of the bytes offered, and reports
   `is_write_vectored` either way so cases go through both `poll_write` and
   `poll_write_vectored` (`wire.rs:541-565`); vectored offers are split into
   random slices, with accepted counts that end inside a later slice and on
   slice boundaries, and each later write re-offers the bytes not yet accepted,
   as a real writer does. The record is checked after each write, before a later
   write accepts the offered bytes: the recorded GOAWAY id and code, `started`,
   `refused`, `acked`, the highest offered HEADERS stream and `disabled` equal a
   whole-buffer model. Retry answers (`Mark::unprocessed`, `Mark::unsent`)
   follow from that record as the model says, and nothing panics. The model
   takes offered and accepted bytes separately, because `Tap::wrote` commits the
   accepted prefix and scans the rest for offered HEADERS and a SETTINGS ACK
   (`wire.rs:485-520`). A planted fault that drops that scan result fails the
   property, and so does one that miscomputes the accepted prefix's slice split
   or stops `poll_write_vectored` from calling `wrote`; the corpus pins a
   partial vectored write whose accepted prefix crosses a slice boundary. h2
   0.4.20, the locked version, writes through `poll_write_buf`
   ([framed_write.rs#L146-L156](https://github.com/hyperium/h2/blob/v0.4.20/src/codec/framed_write.rs#L146-L156)),
   which calls `poll_write_vectored` when the transport reports support
   ([poll_buf.rs#L133-L139](https://github.com/tokio-rs/tokio/blob/tokio-util-0.7.20/tokio-util/src/util/poll_buf.rs#L133-L139)).
9. **CONNECT heads.**
   - Each reader is checked against the head model for generated heads (status
     lines, fields, bare `\n` and `\r\n` endings, surplus bytes): the
     classification (`200`, `407`, refused, failed) matches, no byte past the
     head end is consumed (Async and hyper), and a head over 10 MiB fails. The
     status is classified before surplus, so a valid `407` or other non-200
     head fails with its status in either mode (`proxy_tunnel.rb:125-135`,
     `net_http.rb:251-261`, `conn.rs:797-807`).
   - The readers diverge on a bare CR left at the end of a status-only head:
     hyper strips it before checking the status (`conn.rs:876-878`), while the
     Ruby readers' patterns reject it. The model carries reader-specific
     expectations for that input class, in generated cases as well as in the
     corpus, and phase 6 decides whether aligning them is a behaviour change
     worth making. Phase 6 kept both: RFC 9112 section 2.2 lets a recipient
     treat a bare CR as invalid or replace it with SP, and hyper's strip
     classifies these heads as replacing it with SP would, so each reader
     conforms. The corpus pins the divergence for every reader.
   - Cases carry the reader's mode and an arrival schedule: which bytes each
     read or peek can return. The model derives each reader's observation from
     it: for NetHTTP, the bytes its buffered read took with the head; for Async
     and hyper, the bytes past the head's end in the peek that found it, which
     asks for at most 16 KiB or the room left under the cap. Strict mode
     rejects observed surplus on a `200` and h2c leaves it. Then the three
     readers' results are compared for the same case where their observations
     agree, outside the recorded divergences.
   - The Ruby readers take scripted sockets. hyper's `tunnel` and `read_head`
     take a concrete `Socket` (`conn.rs:773-795`, `:830`), so phase 6 makes them
     generic over a private peek-and-consume trait plus `AsyncWrite + Unpin`,
     which a test implements; the test also asserts the CONNECT request bytes
     `tunnel` writes. Each peek returns the scheduled piece clipped to the
     window `read_head` asks for (at most 16 KiB or the room left), and an
     unconsumed remainder stays for the next peek, as TCP's `peek` does.
     `read_head` decides surplus from what each peek returned, so replay must
     reproduce those boundaries. The trait reaches the whole reply decision in
     `tunnel` after the request write, through `check_status` and the
     strict-mode surplus rejection (`conn.rs:794-807`), so the property asserts
     production's classification, not one the test derives from `read_head`'s
     result; phase 6's planted fault that accepts surplus in strict mode fails
     it. Alternative: a loopback pair with the test writing each piece after
     observing the previous one consumed. Rejected: TCP may coalesce writes into
     one peek, so the same seed can miss a regression that depends on where a
     peek ends. Driving only `head_end_at` and `check_status` would leave the
     carried three-byte scan untested and does not complete phase 6.

### D4. Shared invariants

Every case of every property also checks:

- **No unexpected exception.** Only `ConnectRPC::Error` (or the target's
  documented failure type, such as `ProxyFailure` or `Failure`) may leave the
  code under test. Any other exception fails the property as a crash, except for
  a `pending` finding (D7). Its corpus case passes only on the exact pinned
  outcome; a different exception, a hang or the corrected outcome still fails. A
  generated case counts as pending, not failed, only when it matches the
  marker's declared input predicate (the property, entry point, field and input
  class, such as invalid UTF-8 in that field) and reproduces the pinned outcome
  exactly: for an exception, its class, message and raising library frame; for a
  wrong response, its public code and message or HTTP status, and, when that
  response is a generic `internal` converted from a non-`Error` exception, the
  cause reported to `on_error` by class, message and raising library frame. That
  covers every conversion point: Connect's rescue (`server.rb:201-207`) and the
  streaming rescue that gRPC, gRPC-Web and `call_stream` share
  (`streaming/server.rb:117-125`, reporting through `server.rb:486-490`). A
  different failure inside the predicate, including another exception of the
  same class, fails, and outside the predicate every rule applies unchanged.
  This applies the same way to the D3 assertions a value-side finding breaks,
  such as item 6's documented code. The GET cadence finding instead uses D3 item
  5's pinned variant.
- **Safe public errors, trusted diagnostics.** For errors the library generates
  locally, the public message comes from the target's fixed set and never
  contains input bytes. For a valid remote error (a Connect error body or
  terminal, or `grpc-message` beside a final status, including a non-numeric
  one), the public message equals the model's decoded peer message, and no local
  diagnostic, such as a parse exception's text, reaches it; for gRPC, a decoded
  rich status message takes precedence over `grpc-message`. When a failure has
  an internal cause (a JSON, argument, codec or `Zlib` error, or
  `Compression::Malformed` with its native cause), a target that reports it to
  `on_error` reports that cause, and a lifecycle that records it records it as
  the first failure; a later record of the public `Error` is expected and
  allowed. A failure with no internal cause, such as a truncated envelope,
  records only the public `Error`. When the deadline wins after a native gzip
  failure, the model expects the raw `Zlib` error to be reported (Verified
  facts).
- **Bounded progress.** The scripted input counts data reads, end-of-input
  reads (`nil` or empty), bytes and scheduled waits (such as a CONNECT
  socket's `:wait_readable`) separately. Every data read makes progress; data
  reads are at most the bytes delivered plus the frames read plus a small
  constant; end-of-input reads are at most the tail reads the path makes
  legitimately (such as `verify_tail`'s one-byte read and the final empty
  read), a small constant per path; waits are at most those the schedule
  holds; and no single read asks for more than 16 KiB. A case that exceeds any
  of these fails as a hang.
- **Per-case deadline, in process.** For a loop that never reads but still
  yields, each Ruby case runs in a thread joined under a bounded per-case
  deadline. On expiry the property writes the case's failure file and fails with
  the case, the last read count and the thread's backtrace, then kills the
  thread and joins it under a second bound; if it has still not stopped, the run
  writes the case's finish record with a hang outcome, when a progress file is
  configured, and aborts. Each Rust case runs on a spawned thread whose result
  the test awaits with `recv_timeout`; on expiry the test writes the case's
  failure file and, when a progress file is configured, its finish record,
  writes the seed and index directly to `std::io::stderr()` (the harness
  captures test output and shows it only for a failed test that returns), and
  exits the process with a non-zero status. It does not panic, because the test
  harness catches a panicking test and runs the next one in the same process,
  beside the stuck thread ([rustc test
  harness](https://doc.rust-lang.org/rustc/tests/index.html)). Hang failures are
  not shrunk, since every attempt would wait out the deadline; the failure file
  holds the original case. A shrink attempt that times out ends shrinking: the
  worker writes the best case found so far, with the original failure's outcome,
  adds the timed-out attempt's input and configuration to the failure file as a
  separate, unshrunk hang case, writes the attempt's finish record with a hang
  outcome when a progress file is configured, then fails the property with the
  best case (Ruby) or exits (Rust). All three writes happen before the Ruby
  worker joins the attempt's thread, so a Ruby run that then aborts, because
  that thread does not stop, has already written them. Shrinking also has a
  total time cap, after which the best case so far is written and reported in
  the same way. Neither mechanism can act when the worker holds the process, for
  example a Ruby thread stuck in native code with the GVL.
- **Per-case deadline, out of process.** The campaign runs each lane under a
  supervisor process, as `scripts/soak.rb` does for the lifecycle campaign
  (`scripts/soak.rb:74-85`). Each lane runs its cases serially: RSpec in one
  process, and the Rust lane with `cargo test -- --test-threads=1`, because
  `hyper:check` runs `cargo test --locked --lib`
  (`gems/connectrpc-hyper/scripts/check.rb:12`), whose harness uses all
  available parallelism by default
  ([`--test-threads`](https://doc.rust-lang.org/rustc/tests/index.html#--test-threads-num_threads)).
  When a progress file is configured, which only the campaign does, the worker
  appends a start record before each case and a finish record after it, whatever
  the outcome, with the property, seed and index, to that file in the report
  directory; shrink attempts write their own pairs, which also carry the attempt
  number. The supervisor's per-case deadline exceeds the in-process deadline
  plus its join bound, so a case the worker can still report on is not killed by
  that deadline. When a started case has no finish record within it, the
  supervisor kills the worker's process group and writes the report naming that
  case, which replays from its seed. The run deadline is a hard cap: when it
  passes, the supervisor kills the worker whatever it is doing, and the report
  records a run-level timeout, naming the case in progress as incomplete (not
  failed) if there is one, or no case if the run was in setup or between cases.
  A forced kill keeps the case's identity and seed, not a backtrace or a
  minimized input. In the gating tier, a stall the in-process deadline cannot
  reach ends at the CI job timeout.
- Expiry only ever produces a failure, and no case waits on a fixed sleep.
- **Bounded consumption and retention.** Before a bound rejection, the code has
  consumed no more input than the model says it needs to decide, and, where a
  target exposes an output boundary (gzip callbacks, Web output writes), that
  output stops within the documented bound.

These are the only resource claims. Allocation is checked through input
consumption, observed output and the documented caps, never measured, so the
properties establish no RSS or CPU bound (`docs/design.md:207`).

### D5. Ruby tooling

Recommendation: a small seeded generator in spec support
(`spec/support/fuzz.rb`), with no new gem:

- `Fuzz.property(name, cases:) { |rng, input| ... }` runs a block over
  generated inputs from a `Random` seeded per case from the property's seed,
  which D7 derives from the run seed and the property name.
- Generators for bytes, boundary lengths, chunkings, envelope streams, gzip
  members, base64 groups, query fields and JSON values, each written against
  its model.
- A delta-debugging shrinker (ddmin) over the input bytes and the chunk list.
- Failure output: the property name, seed, case index, the case configuration,
  the original and minimized input (hex, truncated in the message, whole in the
  failure file) and a replay command.

Packages reach it with `require_relative`, as Async already loads
`spec/support/lifecycle_recorder` from the root
(`gems/connectrpc-async/spec/support/response_request_examples.rb:4`).

Alternatives:

- **pbt 1.0.0.** Mature shrinking and seed replay, no runtime dependencies.
  Rejected for now: each bundle that runs properties (root, Async) needs its
  own exact pin and lock update, 1.0.0 followed 0.9.0 by four days, and our
  generators are protocol grammars that pbt would wrap without replacing.
- **prop_check 1.0.2.** Stable and dependency-free; the same per-bundle cost.

### D6. Coverage-guided fuzzing

Recommendation: none now. Keep the corpus format (D7) to raw input bytes plus
a chunking and configuration, so a later libFuzzer-style harness can seed from
it.

- **Ruzzy.** It would add clang-built native installs, an `LD_PRELOAD`ed
  sanitizer runtime, a tracer process per target, a Linux-only campaign (Mac
  development only through Docker) and an AGPL-3.0-only development dependency
  to an MIT repository. Its strength, steering past branch conditions, matters
  less for parsers whose input grammar the generators already know. Revisit if
  the seeded campaign stops finding new outcomes while coverage of a target
  stays visibly incomplete.
- **cargo-fuzz for hyper.** It needs a nightly toolchain beside the pinned
  1.98.0 and MSRV 1.85, for about 260 lines of Rust frame and head parsing.

Rust properties use a seeded generator in a `#[cfg(test)]` module (a xorshift
PRNG, no new crate), run by the existing `cargo test --locked --lib`. The same
module holds a small ddmin over the frame bytes and the split list, and a
failure prints the seed, case index and hex input and writes a failure file
(D7), so Rust failures replay and minimize like Ruby ones.
Alternative: proptest 1.11.0, the newest release within MSRV. Rejected: a new
crate tree through `cargo deny`, `cargo audit`, notices and the age rule for a
few properties.

### D7. Corpus and reproducibility

- **Seeds.** Each property derives its seed from a run seed and its own name,
  so adding a property does not change the others' cases.
  `CONNECTRPC_FUZZ_SEED` sets the run seed; the gating tier uses a fixed one,
  the campaign a random one that it records. `CONNECTRPC_FUZZ_CASES` scales the
  case count; `CONNECTRPC_FUZZ_ONLY` selects properties by name.
- **Failures.** A failing case prints its replay command and writes the
  minimized case as a corpus entry to `vendor/fuzz/failures/<target>/` for
  core, `vendor/async/fuzz/failures/<target>/` for Async and
  `vendor/hyper/fuzz/failures/<target>/` for hyper. A campaign lane writes
  them under `failures/` in its report directory instead, so the uploaded
  report carries them.
- **Corpus.** Regression cases live in `spec/fixtures/fuzz/<target>.jsonl`, one
  JSON object per line, so a case replays without the generator that found it:
  - `property`: the property that runs it;
  - `config`: everything besides the bytes that decides the outcome, such as
    role, protocol, method kind, negotiated encoding, limits, declared
    Content-Length, head and trailer fields, CONNECT mode and queue schedule,
    and deadline expiry point;
  - `input` (hex) and `chunks` (read sizes, empty for one read);
  - `outcome`: the expected frames or values, or an error code and message;
  - `note`: what it guards and the source for the expectation;
  - `found`: seed and property, or an issue or PR;
  - `pending` (optional): an unfixed finding's issue number and its current,
    wrong outcome. The case must reproduce exactly that outcome. Any other
    outcome fails the run: a new crash, hang or different error, and also the
    correct outcome, so a fix that lands without removing the marker shows up. A
    marker may also declare an input predicate and pinned outcome for generated
    cases that reach the same finding (D4); the run summary counts them.

  CONNECT heads use the same fields in `spec/fixtures/fuzz/connect_head.jsonl`,
  and the frame tap uses `spec/fixtures/fuzz/frame_tap.jsonl`. hyper's Rust
  tests read both from the checkout through `CARGO_MANIFEST_DIR`. `cargo test`
  runs only from the checkout (`gems/connectrpc-hyper/scripts/check.rb:12`);
  the canary copies the whole checkout and runs only RSpec
  (`gems/connectrpc-hyper/scripts/canary.rb:3-7`, `:45`), and `hyper:cross`
  only builds (`gems/connectrpc-hyper/scripts/cross.rb:3-10`). The Rust tests parse that fixed shape with a
  small hand-written reader, with no JSON crate.
- **Promotion.** A fix PR adds the minimized case to the corpus with a reviewed
  expected outcome, so it replays first on every run of that target and stays
  after the generator changes. Cases are never deleted for passing; a case is
  removed only when the behaviour it pins is deliberately changed, with the
  reason in the PR. Each run's summary counts, per property, corpus cases run,
  pending cases, generated cases executed, generated cases a generator
  discarded, and properties skipped by `CONNECTRPC_FUZZ_ONLY`.

Alternative: raw `.bin` files per case in libFuzzer layout. Rejected for now:
the chunking, configuration and expected outcome are part of the case, and
JSON lines review cleanly in diffs.

### D8. Tasks and CI

**Gating tier.** Property specs are ordinary RSpec files tagged `:fuzz`:
`spec/fuzz_*_spec.rb` for core targets, `*_fuzz_spec.rb` in the Async suite
for its CONNECT reader, and Rust `fuzz_*` tests in `wire.rs` and `conn.rs`
for hyper. They run with a fixed seed and a case count sized to keep the added
time under about 15 seconds per Ruby lane, which phase 1 measures. They need no
new job and no `CIScope::JOBS` change:

| Change | Selected by | Runs the properties in |
| --- | --- | --- |
| `lib/**` | every job (`ci_scope.rb:209-214`) | `specs`, `async_specs`, `hyper` |
| `spec/fuzz_*_spec.rb` | `static`, `specs` (`ci_scope.rb:74`) | `specs` |
| `spec/support/fuzz.rb`, `spec/fixtures/fuzz/**` | every job (`ci_scope.rb:76`) | all of the above |
| Async or hyper sources and specs | that package's jobs | `async_specs`, `hyper` |

`mise run fuzz` runs the core `:fuzz` specs alone, accepting RSpec arguments,
for focused local runs; `async:fuzz` and `hyper:fuzz` do the same in their
packages.

Alternative: a dedicated `fuzz` job in `ci.yml` with its own `JOBS` entry and
path rule. Rejected: it would run on the same bundle and Rubies as `specs`,
duplicating setup for every change that already selects `specs`.

**Campaign tier.** `mise run fuzz:campaign` runs every core `:fuzz` spec with a
random recorded seed, a large case count and a run deadline. The case count
is sized, and measured in phase 2, so the run finishes within the deadline,
as the lifecycle campaign pairs `ROUNDS` with `DEADLINE`. Like the
lifecycle campaign it uses its own RSpec options file and helper, so SimpleCov
does not start; the campaign is not coverage evidence, and `mise run test`
keeps SimpleCov's full `lib/**` scope. For that to hold, the campaign's
options file sets its file pattern to the fuzz spec files only, because RSpec
loads every matching file before tag filtering and some root specs
`require "spec_helper"` themselves (`spec/generator_spec.rb:3`); the fuzz
spec files never require it either. Each Ruby lane checks that the coverage
helper stayed unloaded. A supervisor process (D4) runs
each lane and writes `vendor/fuzz/campaign/<Ruby>/`: a JSON lines log of
seeds, case counts and outcome histograms, the progress file, and any failure
files. The supervisor stops the run at its deadline, well before the job's
30-minute timeout, and ends a stalled case itself, so the report is written
whether a case fails, hangs cooperatively or stalls the process. A new
scheduled workflow, `fuzz.yml`, runs it nightly and on dispatch on both
Rubies, uploads the report for 14 days whatever the outcome, and joins
`scheduled-alerts.yml` and `scheduled_alert.rb` with the title
`Scheduled fuzz campaign failing`. Scheduled workflows are outside `ci.yml`,
so `CIScope` does not apply.

Phase 2 adds the workflow with the core lane only. Phase 5 adds a
`hyper:fuzz:campaign` lane (the Rust properties with a larger case count from
the environment, writing `vendor/hyper/fuzz/campaign/`), and phase 6 an
`async:fuzz:campaign` lane that runs the Async package's setup and bundle and
writes `vendor/async/fuzz/campaign/<Ruby>/`. Both run under the same supervisor.
Each phase that adds a lane meets the verification map's Campaign row for that
lane: a planted failure, a planted hang, a timed-out shrink attempt, a run
deadline expiring during an active case and one expiring in setup each exit
non-zero with the expected report, and a clean run at the configured count
finishes within the deadline. Phases 3 and 4, which add targets to the core
lane, show the clean run, and phase 6, which adds CONNECT properties to the core
and hyper lanes, shows it for both.

Alternatives: no campaign (gating tier only), which explores only the fixed
seeds; or a weekly schedule, which runs one seventh as many scheduled campaigns
at the same per-run budget.

### D9. Findings

A property failure during a phase is fixed in that phase's PR when the fix is
local to the target and the expected behaviour is clear from a cited source
(any phase PR that changes `lib/` also runs `rbs:check`, whose inventory
snapshot fails on changed private methods);
otherwise it becomes an issue, and the case lands in the corpus with `pending`
set to the issue number. A fix that changes a documented wire default or public
error follows `docs/support.md`'s contract rules like any other change.

The observed header-name case is phase 4's first corpus entry, and phase 4 fixes
it, as settled. The fix covers every path Verified facts lists as escaping:
`request_protocol` (reached through `start_call`, the gRPC-Web branch of
`Server#call`, `cors_response` and the Async host), the
`record_request_metadata` normalization, `call_stream`, `call_grpc`,
`call_grpc_web` and `cors_response`. No server entry point may raise on a header
map, and the public outcome must not depend on instrumentation or on whether
gRPC-Web is enabled. `process_call` already turns the error into a 500 inside
its rescue; the fix decides whether that outcome should become a 400 like other
malformed metadata, or whether normalization becomes total and the field is
omitted like other out-of-contract metadata. Whichever it chooses, the outcome
holds one position in the check order on every server configuration, so a
rejection on the lifecycle and gRPC-Web paths (`server.rb:96-98`, `:114`) moves
to where the plain path reaches it. The corpus pins an invalid name combined
with an oversized GET query, and with an unsupported method's 405, on a plain,
an instrumented and a gRPC-Web-enabled server.

The value-side cases in Verified facts (`content-type`, `accept`,
`grpc-timeout`, `content-length`, and `connect-timeout-ms` on GET), and invalid
UTF-8 in a preflight's `access-control-request-headers`, which raises
`ArgumentError` from its comma split (`grpc_web_cors.rb:128-130`), go through
the ordinary rule above. Phase 4 starts by recording each one's outcome at every
entry point D3 item 6 drives, then fixes it with the header-name fix when the
documented code is clear, or lands it as `pending` with an issue.

The GET deadline gap (D3 item 5) is phase 4's second finding: phase 4 either
makes `component` decoding, which serves names and values, check by scanned
bytes, or files an issue and keeps the straddling case as `pending`.

Phase 4 outcome: `Protocol.headers` and `Instrumentation.carrier` read a string
that is invalid in its encoding, or whose encoding is not ASCII-compatible
(such as UTF-16LE), as bytes (`Protocol.field_text`), so the name is omitted
like other out-of-contract metadata and every value-side case gets its field's
documented outcome; `upgrading.md` (0.5.2) lists the server and client results
that changed. The `ArgumentError` rescues in `Server#request_context` and
`Client#accept_response` no longer see header strings that raise and stay as
defensive paths. Every GET query deadline check now precedes the bytes it
covers: the field scan checks before reading each 1,024-byte run, its `&`
included, and `component` checks before its first byte and before any token
that could end more than 1,024 bytes after the last check, an escape (3 bytes)
being the widest. At most 1,024 bytes are read between two checks, across the
scan-to-name and name-to-value transitions; the property counts every byte
read, delimiters included, in the interval in which it was read. No case
landed as `pending`. Header names also fold with ASCII rules only now:
with Unicode rules a valid UTF-8 name such as `X-\u212A` (Kelvin sign) became
the ASCII metadata name `x-k`, and a corpus case pins its omission. Terminal
metadata now omits a field whose value is not a list, as `docs/streaming.md`
documents for invalid individual fields; before, `Metadata#[]=` wrapped one
string, `null` or `{}` as a value list. connect-go decodes the object as
`http.Header`, so `null` gives no values and a string or object value fails
the terminal as `internal`
([protocol_connect.go#L926-L929](https://github.com/connectrpc/connect-go/blob/v1.21.1/protocol_connect.go#L926-L929));
the repository omits such a field, as it already omitted non-string values
field by field.
The header models also accept that list parsers trim with Ruby's `strip`,
which removes NUL, VT, FF, CR and LF as well as the SP and HTAB of HTTP
whitespace; a valid field value holds none of the first five
([RFC 9110 section 5.5](https://www.rfc-editor.org/rfc/rfc9110.html#section-5.5)).

## What the evidence proves

A passing property shows that the code agreed with its oracle, under the D4
invariants, for the cases that seed and budget generated, and for every corpus
case that is not `pending`. It does not establish:

- conformance, which remains the official runner's profiles and ledgers and the
  independent Go peers (`docs/support.md:256-270`);
- that the oracle is right: a model can share a misreading with the code, which
  is why expectations cite sources;
- hard CPU, allocation or RSS bounds (`docs/design.md:207`): consumption and
  some output are counted, allocation is not measured;
- correctness of upstream parsers or of paths no property drives; or
- anything from a coverage percentage (`docs/development.md:153-154`).

Phase 1 adds a row for property tests to the evidence table in
`docs/support.md:260-265` with this wording.

## Non-goals

- Fuzzing upstream parsers, or hosts and transports end to end over sockets.
- The later targets in D1 and coverage-guided tooling (D6), until revisited.
- Performance or memory benchmarks.
- New runtime dependencies or public API.

## Phases

Each phase is one PR. Phases 2 to 6 depend on phase 1. Phases 3 to 6 also depend
on phase 2, because their evidence includes campaign runs and phases 5 and 6 add
campaign lanes. Phase 6 also depends on phase 5 for the Rust harness,
`hyper:fuzz` and the hyper lane. Otherwise the phases are independent, and their
order follows D1's rank.

| Phase | Scope | Packages | Evidence |
| --- | --- | --- | --- |
| 1 | `spec/support/fuzz.rb` (generators, shrinker, seeds, per-case deadline, failure files), corpus layout, `mise run fuzz`; envelope reader (rank 1) and terminal and end of input (rank 2); development and support docs | core | Properties fail first on planted faults (verification map); measured gating time |
| 2 | Campaign: `fuzz:campaign` and its helper, `fuzz.yml` with the core lane, alerts, `docs/ci.md` | core, workflows | `lint:workflows`, `scheduled_alert_spec.rb`, local `mise run fuzz:campaign` runs covering the verification map's Campaign row (planted failure, planted hang, timed-out shrink attempt, active-case and setup deadlines, and a clean run at the configured count) before merge; the first dispatched run after merge |
| 3 | gRPC-Web input and output (rank 3) and gzip decode (rank 4) | core | Planted faults; corpus seeded with the existing fixed cases that still apply; a clean `fuzz:campaign` run at the configured count (Campaign row) |
| 4 | GET query (rank 5), header fields (rank 6) including the header-name fix, JSON terminals and error bodies (rank 7) | core | Planted faults; the header-name case fails before its fix; the value-side and GET cadence cases fail before their fixes or land as `pending`; `rbs:check`; a clean `fuzz:campaign` run at the configured count (Campaign row) |
| 5 | hyper frame tap (rank 8): Rust properties, shrinker and failure files, `frame_tap.jsonl`, `hyper:fuzz`, the serial `hyper:fuzz:campaign` lane in `fuzz.yml` | core (the shared fixture), `connectrpc-hyper`, workflows | `hyper:check`, `hyper:msrv` unchanged; every CI job selected, since `spec/fixtures/fuzz/**` selects them all; lane evidence as in D8 |
| 6 | CONNECT heads (rank 9): shared case file, NetHTTP, Async and hyper properties with a scripted peek-and-consume driver that reaches `tunnel`'s reply decision, `async:fuzz`, the `async:fuzz:campaign` lane | core, `connectrpc-async`, `connectrpc-hyper`, workflows | Each reader's spec reads the shared file; `hyper:package` still builds; lane evidence as in D8 for the Async lane, and clean configured-count runs of the core, hyper and Async lanes |

## Verification map

| Concern | Evidence |
| --- | --- |
| A property can fail | Per target, one planted fault per failure class it claims makes the property fail at its assertion, with a minimized case; the fault is then reverted and the property rerun green. Examples: the wire bound moved after the payload read, the GET decoded-size check moved after base64 decoding, the GET missing-message check moved ahead of the `compression` check, a quartet carry dropped, a `Malformed` mapped to `internal` on a request, a terminal accepted before `verify_tail`, the Web server writing its terminal before the last message, the Web output dropping a data write, the gzip limit checked only after `inflate` returns, a CONNECT surplus accepted in strict mode, the carried scan in hyper's `read_head` shortened, a gRPC client reading trailers before EOF, a client that skips or swallows a failing `finish`, the Web `accept` byte cap moved below the split or its entry cap below per-entry parsing, `disabled` not set on an unknown frame kind. |
| A property accepts supported behaviour | Before planting faults, each property runs green on the unmodified code with the corpus seeded from the existing fixed specs plus the supported-behaviour controls D3 adds, including zero-message server streams, skipped compressed frames, leading-zero statuses, zero `grpc-timeout` values in every unit, a rejected `connect-timeout-ms: 0`, FHCRC members and h2c surplus. The header-name case fails first and is fixed in phase 4; the value-side and GET cadence findings either fail first and are fixed, or start as `pending` cases: value-side ones with an input predicate and pinned outcome that cover their generated variants (D4), and the cadence one with its pinned variant (D3 item 5). |
| Chunking matters | A planted fault that only fires when a prefix splits across reads is caught by the generated chunkings and not by the whole-input corpus case. |
| Hang detection | A planted loop on an empty read fails the end-of-input read budget; a planted loop that never reads fails the in-process deadline with its failure file, in Ruby and in Rust, and no later case starts in that Rust process; a campaign worker stopped with `SIGSTOP` is killed by the supervisor, and the report names the started case without a finish record and its seed, not a case that finished before it. |
| Determinism | Two runs with the same seed produce identical case logs; a new property leaves the others' cases unchanged. |
| Replay | The printed replay command reproduces a planted failure; the failure file loads as a corpus case with its configuration; a `pending` case that starts passing, or fails differently, fails the run; a planted different failure of the same exception class inside a pending predicate fails the run. |
| Runner pickup | RSpec output names each property and the run summary shows the D7 counts; `mise run fuzz` runs only the `:fuzz` examples. |
| CI selection | `mise run ci:scope -- origin/main HEAD` on each phase branch shows the expected jobs; `spec/ci_scope_spec.rb` stays green without changes. |
| Campaign | Phase 2's local campaign runs, one with a planted failure, one with a planted hang and one whose run deadline expires during an active case, exit non-zero and write their reports, the last naming the case as incomplete; a run whose deadline expires in setup reports a run-level timeout without a case; a planted shrink attempt that times out writes the best case, the separate hang case and the attempt's finish record; after merge, the first dispatched run uploads its report. Each phase that adds a lane or adds targets to one (phases 2 to 6) also shows a clean local run at the configured case count finishing within the run deadline, with its per-property totals and elapsed time; phases 5 and 6 repeat the failure runs, including the timed-out shrink attempt, for their lanes. |
| Packages | Phases 5 and 6 run `hyper:check`, `hyper:msrv`, `hyper:package` and `async:test`; nothing reaches a runtime dependency. |
| This plan | `mise run check`; links and anchors resolve. |

## Settled questions

Jim settled these on 2026-12-10, each as recommended:

1. D5: a seeded in-repo generator in `spec/support/fuzz.rb`, with no new gem.
2. D6: Ruzzy and cargo-fuzz are deferred; Rust properties use a seeded
   `#[cfg(test)]` generator with no new crate.
3. D8: a nightly, non-gating `fuzz.yml` campaign with alerts, in phase 2.
4. D9: the header-name case is phase 4's first corpus entry and is fixed
   there; no separate issue.

The plan reviews then corrected how these are carried out, without changing
any of them:

- Facts: Web framing is server-only and accepts only flag 0; skipping does not
  inflate or check the decoded bound; the header-name escape runs through
  `request_protocol`, also with gRPC-Web enabled; hyper's tests already split
  one byte at a time; Ruzzy 0.8.0 supports only Linux.
- D1 adds the Web response writer to rank 3 and lists the Async and Falcon
  owned checks as later targets.
- D3 draws chunk reads from 1 byte up and models end of input separately,
  allows zero-message server streams and bidi, fixes check order where two
  faults meet, models CONNECT mode and queued surplus, and covers hyper's
  offered HEADERS and `disabled` record.
- D4 separates locally generated errors from valid remote ones, adds a
  per-case deadline for loops that never read, and observes output retention.
- D7 stores each case's configuration and defines `pending`.
- D8 and the phases add campaign lanes with the phases that own them, and
  prove the campaign locally before merge because a new workflow can be
  dispatched only once it is on the default branch.

A second review round corrected the GET deadline gap (unbounded within a
value, not about 3 KiB) and the full list of header escape paths, made first
errors depend on the case's read boundaries, gave gzip a bounded reference and
an observable retention check, aligned the diagnostics invariant with how
lifecycles record failures, drove Web output through the server, modelled
what a CONNECT peek can see, required a hyper `Socket` driver in phase 6,
pinned `pending` outcomes, and made per-case deadlines stop stuck threads in
Ruby and Rust.

A third round listed the value-side header outcomes and routed them through
D9, split terminals into OK completion, remote failure and malformed, let a
gzip member that both crosses the limit and fails validation fail either way
and allowed FHCRC, made the D2 model authoritative for overlapping faults and
added the Web read-size check, set a 1 ns tolerance for timeout round trips
and the `0S` widening, classified CONNECT status before surplus and recorded
the bare-CR divergence, gave the campaign an out-of-process supervisor, and
gave Rust properties a shrinker, failure files and a crate-local corpus.

A fourth round fixed the Web over-long read rule (checked against `amount`,
not the clamped request), Connect's early client-streaming count check, the
end-of-input read budget, serial campaign lanes with start and finish records,
the gzip reference's next-member offset and cumulative limit, data-frame
checks on Web output, the zero-timeout widening in every unit with a frozen
clock, campaign failure files inside the report, and moved hyper's corpus to
`spec/fixtures/fuzz/`, which its tests read from the checkout.

A fifth round put Connect's count check after the second frame's framing
checks, drove terminals through the public client paths so gRPC drains
surplus as it does in use, made a timed-out Rust case exit its process,
ordered the campaign deadlines and finish records, added GET payload and
independent-limit properties, and fixed the timeout clock at zero.

A sixth round let the skip path and a full read reach different outcomes,
modelled the gRPC field-block accounting behind Web status replacement, gave
routing, CORS and dispatch their own expected header outcomes, made the run
deadline a hard cap that marks an active case incomplete, added GET's check
order with a grammar-valid control, restricted the campaign's file pattern
so SimpleCov stays unloaded, and wrote Rust timeout records to uncaptured
stderr.

A seventh round spelled out the CORS and negotiation outcomes per entry
point, wrote the full Connect GET order into the check-order model, separated
a non-numeric final `grpc-status` (a remote failure) from a malformed initial
one (a local failure), let an exact `pending` match override the crash rule
for that case only, tied Web status replacement to the gRPC terminal checks,
made a timed-out shrink attempt end shrinking under a total cap, and sized
the campaign case count to its deadline.

An eighth round added the `compression` and `connect` version checks to the
GET order, kept a supplied response's status on an allowed CORS preflight,
stated that invalid ordinary metadata is omitted field by field, gave
`pending` findings a declared scope for their generated variants, qualified
the non-numeric final status by the absence of status details, and kept a
timed-out shrink attempt as its own hang case.

A ninth round matched `pending` generated variants by input predicate and
exact outcome, including wrong responses, left the invalid-encoding header
name to D9's fix, scoped metadata omission to requests that pass the field
block, added header normalization, body-read deadline checks and the gRPC
status order to the check-order model, qualified supplied CORS responses,
and required a clean campaign run at the configured count for every lane.

A tenth round scoped the GET order to `process_get` and recorded where the
instrumented and gRPC-Web paths normalize headers first, required D9's fix
to give the invalid name one position on every configuration, added the
positive `content-length` shortcut, pinned the `on_error` cause for pending
generic `internal` responses, made phases 3 and 4 depend on phase 2, and
corrected the Web `accept` raising frame.

An eleventh round pinned the `on_error` cause at the streaming rescue too,
widened the CONNECT status line to the readers' accepted form without a
reason, chose the scripted peek-and-consume driver for hyper so replay keeps
peek boundaries, made phase 6 depend on phase 5, and listed the clean runs
for every lane phase 6 touches.

A twelfth round restated the CONNECT head model as the readers' shared
language (versions 1.0 and 1.1, any reason bytes but CR and LF, `token:`
field prefixes, no required space after the code), made the scripted hyper
driver clip peeks to the requested window and reach `tunnel`'s status and
strict-mode decision, and corrected the weekly-schedule comparison.

A thirteenth round compared timeouts as exact rationals with a Float
tolerance for the parser, drove the hyper frame tap through the production
`Tap` with scripted pending and partial writes, made the CONNECT driver
generic over writes too, added the line terminator and obs-fold rules and
the bare-CR exception to the shared head language, and scoped the observed
header-name 500 to requests that reach normalization.

A fourteenth round stubbed the monotonic clock at zero for the timeout
parsers so their Float is observable, required the frame tap to go through
vectored writes split across slices, separated the POST and GET
normalization sites in the header-name facts, and linked the RFC 9112
terminator and obs-fold rules.

A fifteenth round found nothing medium or higher; it scoped the header-name
415 and 405 to requests that reach `process_call`, separated the zero
`grpc-timeout` and rejected `connect-timeout-ms: 0` outcomes, kept the clock
stub off the per-case deadline, and credited the existing fixed gzip
mutations.

A sixteenth round stated that the status limit counts the binary status
details while the field block counts their base64 spelling, with a boundary
case, described CORS and the explicit `request_protocol` call as alternative
normalization routes, corrected the gzip evidence cell, and dropped an
unsourced upstream fuzzing claim.

A seventeenth round made the scripted gRPC exchange refuse trailers before
EOF and fail `finish` as the production exchanges can, separated a final
field block without `grpc-status` from absent final HEADERS, and limited the
GET retention claim to what the parsed controls show.

An eighteenth round placed transport `finish` last in the terminal model, so
its failure overrides an OK or remote outcome, stated the absent-HEADERS
corpus outcome, and made the Web `accept` caps observable by counting
per-entry parses.

A nineteenth round made the `accept` byte cap observable by counting splits,
stated that it sums all values and that the entry cap counts blanks, and
pinned a corpus case for each.

A twentieth round made the `accept` cap property call
`GRPCWeb.representation` directly, with counts per negotiation because an
accepted server request negotiates twice, and stated that an empty value
counts as one element without a split.

A twenty-first round had the gzip harness decide FHCRC members itself, by
checking the header CRC and handing a matching member to the reference with the
flag and CRC bytes removed, because the reference rejects every FHCRC member.

A twenty-second round made that check per member, treated a header that ends
before its CRC as malformed, mapped the reference's next-member offset back to
the original input, added an FHCRC member followed by a plain one to the
corpus, and stopped crediting existing specs with controls D3 adds.

A twenty-third round stated that known GET controls and field names are
truncated without an error, so the model follows the code, and made the FHCRC
offset mapping relative to the member's start.

A twenty-fourth round gave the order of faults inside GET `parse`, said that
bytes past a control's cap are still validated, and said the FHCRC copy runs
from the member's start.

A twenty-fifth round separated the GET deadline-check schedule from the byte
order of decoding faults, since the scan of a whole field checks the deadline
before its name is decoded.

A twenty-sixth round extended the GET deadline gap to names, which share the
value decoder, and gave the pinned variant's predicate for names and values.

No questions remain open.
