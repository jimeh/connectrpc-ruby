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
  Server-streaming and bidi responses may have zero messages before a valid
  terminal (`spec/streaming_spec.rb:813`). EOF without a terminal is `internal`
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
  peer's decoded message by design (`protocol.rb:217`, `terminal.rb:24-30`,
  `lib/connectrpc/grpc.rb:97-99`).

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
  (`grpc_web_io.rb:11-12`, `:33-42`). A declared Content-Length above the
  encoded bound is rejected before reading (`:13-17`). Noncanonical quartets
  and a short or partial body are `invalid_argument` (`:67`, `:77-80`). Valid
  text reaches the encoded bound before the decoded one only with many
  separately padded groups, since a one-byte group encodes to four bytes.
- The server writes the Web response terminal as a `0x80` frame of
  `key: value\r\n` lines, replaced by a minimal `grpc-status` terminal when it
  exceeds the status wire limit (`grpc_web.rb:93-104`). `GRPCWeb::Output`
  base64-encodes each 12 KiB fragment and the terminal separately for text
  (`grpc_web_io.rb:86-109`).
- The official conformance runner has no gRPC-Web text axis
  (`docs/support.md:264`, `:288-289`).

Compression:

- `Compression.decode` walks concatenated gzip members with a cursor, inflating
  16 KiB input chunks and checking the output limit before every append
  (`lib/connectrpc/compression.rb:38-84`, `:112-118`). Empty input decodes to
  empty output (the loop at `:40` never runs). A member that consumes no input,
  or ends before `finished?`, raises `Malformed` with no native cause (`:64`,
  `:81`); a `Zlib::DataError` or `Zlib::BufError` becomes `Malformed` with the
  native error as its cause (`:46-47`). Members are decoded in order, so the
  first of an over-limit output and a later malformed member decides the
  outcome.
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
  recording each native output callback.

Query, header and status parsing:

- `GetQuery#parse` is a byte-level form parser: known controls are capped at 16
  decoded bytes, `message` at `4 * ceil(wire_limit / 3)`, unknown values are
  validated without being retained, and repeats of a known key are
  `invalid_argument` (`lib/connectrpc/get_query.rb:21-40`, `:112-147`).
  URL-safe base64 is canonical-only (`:57-77`). The deadline is checked when
  the byte offset within a field or value is a multiple of 1,024
  (`:116`, `:127`); a percent escape advances the offset by three
  (`:129-135`, `:144`), so a run of escapes can skip check points and leave up
  to about 3 KiB between checks.
- Header values parsed by core: `connect-timeout-ms` (`server.rb:442-451`),
  `grpc-timeout` (`grpc.rb:151-161`), `grpc-status` (`grpc.rb:49-70`),
  `grpc-message` percent decoding (`grpc.rb:76-78`), `grpc-status-details-bin`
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
- Observed at `83d924b` on Ruby 3.4.12, calling `Server#call` directly: a header
  whose name is a UTF-8 string with an invalid byte (`"x-\xFF"`) makes
  `downcase` in `Protocol.headers` raise `ArgumentError`. On a Connect-only
  server without instrumentation, the call answers 500 `internal` and reports
  the error to `on_error`, because the normalization at `server.rb:189` sits
  inside the generic rescue (`:201-207`). With instrumentation, or with
  gRPC-Web enabled, the `ArgumentError` escapes `Server#call`. The public
  `request_protocol` normalizes headers outside any rescue
  (`server.rb:65-73`) and is reached through `start_call` (`:87`, `:108`) and
  the gRPC-Web check (`:98`); with a host-supplied lifecycle, the
  normalization for `record_request_metadata` (`:114`) raises outside the
  generic rescue too. The Async host calls `request_protocol` directly before
  dispatch (`gems/connectrpc-async/lib/connectrpc/async/application.rb:45`,
  `:61`, `:77`, `:127`). An invalid byte in a value is omitted and the call
  proceeds. Whether any supported host can deliver such a name is not
  verified.

Package-owned parsers:

- hyper's `wire::Frames` follows HTTP/2 frame headers in both directions across
  arbitrary socket reads and writes. On the read side it records GOAWAY last
  stream ids and codes and the server's first SETTINGS; on the write side, the
  HEADERS stream ids and SETTINGS ACK the client offers. A malformed GOAWAY,
  a CONNECT request or a client frame it cannot follow sets `disabled`, after
  which no request counts as unprocessed; a server-frame reader that loses its
  place sets `started`, so the preface verdict never claims a missing preface
  (`gems/connectrpc-hyper/ext/connectrpc_hyper/src/wire.rs:70-90`,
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
  only through the head's end, and reject queued surplus only in strict (TLS)
  mode, since an h2c server may speak first (`proxy_tunnel.rb:61-73`,
  `conn.rs:770-809`). hyper's reader takes a concrete `Socket` over a
  `TcpStream` (`conn.rs:96-131`).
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
- The lifecycle campaign is the precedent for a non-gating long run: a
  scheduled `soak.yml` matrix with a run deadline, a recorded seed, a report
  artifact and an alert issue (`.github/workflows/soak.yml`,
  `docs/ci.md:222-240`, `docs/development.md:883-947`). It runs RSpec with its
  own options file and helper, so SimpleCov never starts
  (`docs/development.md:903-905`). It first ran after merge, because GitHub
  dispatches only workflows on the default branch
  ([#99](https://github.com/jimeh/connectrpc-ruby/pull/99)). Alerts cover only
  the workflows listed in `.github/workflows/scheduled-alerts.yml:11` and
  `scripts/scheduled_alert.rb:20-21`.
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
  [proptest 1.12.0](https://crates.io/crates/proptest/1.12.0) declares Rust
  1.88, above hyper's MSRV;
  [1.11.0](https://crates.io/crates/proptest/1.11.0) declares 1.85.

Release dates and licenses are from the RubyGems and crates.io version pages
and APIs on 2026-12-10.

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
| 4 | Gzip decode | `Compression.decode` and its three callers | Member boundary or trailing-data errors; output retained past the limit; a native error that escapes as an unexpected exception; caller mapping in the wrong direction | Fixed corrupt inputs; no mutation of valid members |
| 5 | GET query | `GetQuery.parse`, `.payload`, `.decode_base64` | Wrong control values under percent-encoding variants; caps applied to encoded instead of decoded bytes; unknown values retained; long gaps between deadline checks | Fixed query list |
| 6 | Header, status and timeout fields | The header parsers listed above, `Protocol.headers`, `Protocol.metadata` and `Server#request_protocol` | An exception other than the documented `Error` (see the observed header-name case); wrong code or direction; Accept work beyond its caps | Each parser has a few fixed values |
| 7 | JSON terminals and error bodies | `Streaming.parse_terminal`, `Protocol.parse_error`, `wire_error_fields` | Exceptions other than the mapped ones on deep, wrong-typed or invalid-encoding JSON; local diagnostics leaking into public messages | Fixed shapes copied from connect-go's tolerated set |
| 8 | hyper frame tap | `wire::Frames` and the `Wire` record | A panic on a short or odd frame; a GOAWAY, SETTINGS, offered HEADERS or ACK missed or invented, or `disabled` not set, when headers split across reads; all of these drive retry eligibility and the preface verdict | Hand-written sequences split one byte at a time |
| 9 | CONNECT reply heads | NetHTTP, Async `ProxyTunnel`, hyper `proxy` | A head misclassified or its end missed across reads; bytes after the head consumed; surplus accepted in strict mode or rejected for h2c | Fixed proxy replies per transport |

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
their own projects test and fuzz, and handler or binding behaviour. A property
may still feed upstream parsers malformed input to check how our code maps
their errors.

Alternative: rank by line count or coverage gaps. Rejected: coverage does not
show read-boundary state or error direction, which are the main risks here.

### D2. Oracles

No property uses the code under test as its only oracle. Each property compares
the code with one of:

1. **A spec-level model.** A whole-buffer reference written in spec support
   from the protocol text, not from the implementation: the envelope grammar
   ([Connect protocol](https://connectrpc.com/docs/protocol/#streaming-request),
   `connectFlagEnvelopeEndStream` at
   [protocol_connect.go#L48](https://github.com/connectrpc/connect-go/blob/v1.21.1/protocol_connect.go#L48)),
   the gRPC field grammars and timeout units
   ([PROTOCOL-HTTP2.md#L31-L33](https://github.com/grpc/grpc/blob/v1.76.0/doc/PROTOCOL-HTTP2.md#L31-L33),
   [#L109-L114](https://github.com/grpc/grpc/blob/v1.76.0/doc/PROTOCOL-HTTP2.md#L109-L114)),
   the HTTP/1.1 head grammar for CONNECT replies, and the repository's
   documented limits and error table. The model has no incremental state and no
   limits other than the documented ones. It also encodes the documented order
   in which checks fire (D3), so that a case with two faults has one expected
   outcome.
2. **A reference encoder.** Inputs are built from known values: messages are
   framed by a spec encoder, gzip members come from `Zlib::GzipWriter`, base64
   from `Array#pack`, queries from a form encoder with randomized escaping. The
   expected output is the known value, not a decode.
3. **A different implementation, as a secondary check.** gzip validity is
   cross-checked with `Zlib::GzipReader.zcat` (D3 item 4 gives the policy where
   they differ), and the three CONNECT readers are checked against each other
   after each has been checked against the head model. Agreement between
   implementations never replaces the model, because hyper's reader and the
   Async one are ports of core's.

Chunking invariance is checked against the model for every chunking, not by
comparing two chunkings of the parser with each other.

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
interior reads return 1 to 16,384 bytes, biased toward 1-byte, prefix-sized and
boundary-crossing splits. A `nil` or empty read means end of input to these
readers, so it appears only where the case ends its input, and premature end
of input is its own generated fault: clean before a prefix, truncation inside
one or inside a payload.

1. **Envelope reader.**
   - Fragmentation invariance: for every generated byte sequence and chunking,
     the frames and the final outcome (clean end, terminal or first error code
     and message) equal the model's.
   - Wire bound before payload: a length above the applicable wire or terminal
     bound fails `resource_exhausted` after the reader has consumed exactly the
     5 prefix bytes.
   - Decoded bound after inflate: a compressed payload within the wire bound
     whose inflated size exceeds the message or terminal bound fails
     `resource_exhausted`; at exactly the bound it succeeds.
   - Direction: each malformation's code matches the model's table for Connect
     request, Connect response, gRPC and Web request.
   - Skip path: with `skip_data: true`, data frames get the same flag, wire and
     terminal-bound checks and the same terminal outcome as a full read, while
     their payloads are neither inflated nor checked against the decoded bound,
     so malformed or over-limit compressed data passes when skipped.
   - Over-long chunks: an input that returns more than `exact` still needs fails
     "Input exceeded requested fragment"; one that returns more than the 16 KiB
     request but no more than is still needed is accepted, as today.
2. **Terminal and end of input.** For generated response streams (data
   envelopes, terminals with and without errors, trailing bytes, truncation
   anywhere) driven through a client session over a scripted exchange, success
   happens exactly when the model sees a valid terminal followed by EOF and a
   response count the method allows: exactly one for unary and client
   streaming, any number including zero for server streaming and bidi.
   Otherwise the first error matches the model. The server side checks
   `request_complete?` and the Web tail check the same way. gRPC cases vary
   trailers-only heads and trailers.
3. **gRPC-Web input and output.**
   - Input: for raw bytes split into flush groups, each separately base64
     padded, then chunked arbitrarily, decoded bytes equal the raw bytes.
     Mutated encodings fail `invalid_argument` exactly when the model's quartet
     check fails.
   - Input bounds: the encoded bound is checked on raw bytes before decoding and
     the decoded bound after, so when both are exceeded the model expects the
     encoded rejection first. Each bound is driven at, below and above its
     limit, with and without a declared Content-Length; valid input reaches the
     encoded bound only through many one-byte padded groups, so the encoded
     cases also use Content-Length and malformed input.
   - Output: for generated responses (messages, errors, trailers near and over
     the status limits), an independent Web response decoder in spec support
     reads the bytes `GRPCWeb::Output` and `GRPCWeb.terminal` produce, in binary
     and text. It finds exactly one `0x80` terminal, last, with a correct
     length, the expected `grpc-status` and fields, or the minimal replacement
     when the status exceeds its limit.
4. **Gzip decode.**
   - Concatenated members of generated messages decode to their concatenation.
   - Policy against `Zlib::GzipReader.zcat`: empty input decodes to empty output
     by design (zcat rejects it), and the reference is applied member by member
     under the same output limit, so the first failure in member order, an
     over-limit output or a malformed member, decides the expected outcome.
     Otherwise the decoder fails exactly when the reference rejects, and on
     success returns the same bytes.
   - Retention: the property records each native output callback as
     `spec/gzip_spec.rb:361-380` does, and asserts that the bytes yielded
     before a `resource_exhausted` failure never exceed the limit plus one
     16 KiB callback.
   - Callers: each caller's public code follows its documented mapping for
     `Malformed`, for every other `Zlib::Error` the inflater raises on generated
     input, and for over-limit output.
5. **GET query.**
   - For generated control and unknown fields with random percent-encoding,
     `+` for space and field order, parsed controls equal the model's.
     Repeated known keys, malformed escapes and noncanonical base64 fail
     `invalid_argument`. Caps apply to decoded bytes.
   - Deadline cadence: with a deadline stub that counts checks and expires
     after N, parsing fails `deadline_exceeded`, and the property records the
     bytes scanned between consecutive checks. It asserts today's bound (one
     field scan of 1,024 bytes, or up to about 3 KiB in a run of escapes).
     Phase 4 decides whether to tighten the cadence to count scanned bytes; if
     it does, the bound becomes 1,024.
6. **Header fields.**
   - Each parser is total over generated values: arbitrary bytes, both string
     encodings, invalid UTF-8, repeated entries and values at digit-count
     limits. It returns a value or raises the documented `Error` with the
     model's code; it never raises another exception.
   - Timeouts: parsed values equal the model's from the protocol's unit table,
     not from `TIME_UNITS`. Encoder round trips run over budgets the format can
     represent: `GRPCProtocol.timeout` and `Deadline#timeout_ms` produce values
     that parse to no less than the remaining budget and within one unit of
     it. Separate cases pin the saturated outputs (`99999999H` and ten digits)
     for budgets above them.
   - `Server#call` and `Server#request_protocol` with arbitrary header maps
     never raise out. This covers servers with and without instrumentation, and
     with gRPC-Web enabled. The public outcome is the same with and without
     instrumentation.
7. **JSON terminals and error bodies.** For generated JSON (valid shapes,
   wrong types, deep nesting, invalid encodings) and arbitrary bytes: the
   result is the model's error or the mapped `internal` or HTTP fallback, and no
   other exception escapes.
8. **hyper frame tap.** For generated frame sequences, including GOAWAYs
   shorter than 8 bytes, nonzero GOAWAY stream ids, SETTINGS and ACKs, HEADERS
   with and without CONTINUATION, and unknown kinds, fed under random splits
   through `Frames::read` and through the write and scan paths the `Tap` uses:
   the recorded GOAWAY id and code, `started`, `acked`, the highest offered
   HEADERS stream and `disabled` equal a whole-buffer model. Retry answers
   (`Mark::unprocessed`, `Mark::unsent`) follow from that record as the model
   says, and nothing panics.
9. **CONNECT heads.**
   - Each reader is checked against the head model for generated heads (status
     lines, fields, bare `\n` and `\r\n` endings, surplus bytes): the
     classification (`200`, `407`, refused, failed) matches, no byte past the
     head end is consumed (Async and hyper), and a head over 10 MiB fails.
   - Cases carry the reader's mode and a queue schedule: which bytes are
     already queued when the head ends. The model then decides surplus: NetHTTP
     rejects bytes read with the head; Async and hyper reject queued surplus in
     strict mode and leave it for an h2c server. Then the three readers' results
     are compared for the same case.
   - The Ruby readers take scripted sockets. hyper's `read_head` takes a
     concrete `Socket`, so phase 6 decides between a private peek-and-consume
     trait that a test can implement and a loopback pair with the test writing
     each piece after observing the previous one consumed. Until then the Rust
     properties drive `head_end_at` and `check_status` directly.

### D4. Shared invariants

Every case of every property also checks:

- **No unexpected exception.** Only `ConnectRPC::Error` (or the target's
  documented failure type, such as `ProxyFailure` or `Failure`) may leave the
  code under test. Any other exception fails the property as a crash.
- **Safe public errors, trusted diagnostics.** For errors the library generates
  locally, the public message comes from the target's fixed set and never
  contains input bytes. For a valid remote error (a Connect error body or
  terminal, or `grpc-message`), the public message equals the model's decoded
  peer message, and no local diagnostic, such as a parse exception's text,
  reaches it. Where a target reports a diagnostic (`on_error`,
  `record_failure`), the reported object is the internal one, never the public
  `Error`: `Compression::Malformed`, with its native `Zlib` error as `cause`
  when there was one, a JSON or argument error, or a `CodecError`.
- **Bounded progress.** The scripted input counts calls and bytes. Every call
  that returns data makes progress; the number of read calls is at most the
  bytes delivered plus the frames read plus a small constant; and no single
  read asks for more than 16 KiB. A case that exceeds its call budget fails as a
  hang. As a backstop for a loop that never reads, each case runs in a thread
  joined under a bounded per-case deadline; on expiry the property fails with
  the case, the last read count and the thread's backtrace. Asserting failure
  at that deadline never assumes success, and no case waits on a fixed sleep.
- **Bounded consumption and retention.** Before a bound rejection, the code has
  consumed no more input than the model says it needs to decide, and, where a
  target exposes an output boundary (gzip callbacks, Web output writes), it has
  produced no more than the documented bound.

These are the only resource claims. Allocation is checked through input
consumption, observed output and the documented caps, never measured, so the
properties establish no RSS or CPU bound (`docs/design.md:207`).

### D5. Ruby tooling

Recommendation: a small seeded generator in spec support
(`spec/support/fuzz.rb`), with no new gem:

- `Fuzz.property(name, cases:, seed:) { |rng, input| ... }` runs a block over
  generated inputs from a `Random.new(seed)` derived per property and case.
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
PRNG, no new crate), run by the existing `cargo test --locked --lib`.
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
  minimized case to `vendor/fuzz/failures/<target>/` as a corpus entry.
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
  - `pending` (optional): the issue number of an unfixed finding, which makes
    the case run as an expected failure that must still fail, so a fix that
    lands without removing the marker shows up.

  CONNECT heads use the same fields in `spec/fixtures/fuzz/connect_head.jsonl`;
  the hyper Rust test reads its fields with a small hand-written parser for
  that fixed shape, with no JSON crate.
- **Promotion.** A fix PR adds the minimized case to the corpus with a reviewed
  expected outcome, so it replays first on every run of that target and stays
  after the generator changes. Cases are never deleted for passing; a case is
  removed only when the behaviour it pins is deliberately changed, with the
  reason in the PR. Each run's summary counts corpus cases run, pending cases
  and generated cases separately.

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
random recorded seed, a large case count and a run deadline. Like the
lifecycle campaign it uses its own RSpec options file and helper, so SimpleCov
does not start; the campaign is not coverage evidence, and `mise run test`
keeps SimpleCov's full `lib/**` scope. It writes `vendor/fuzz/campaign/<Ruby>/`
(a JSON lines log of seeds, case counts and outcome histograms, plus any
failure files). A new scheduled workflow, `fuzz.yml`, runs it nightly and on
dispatch on both Rubies under a 30-minute job timeout, uploads the report for
14 days whatever the outcome, and joins `scheduled-alerts.yml` and
`scheduled_alert.rb` with the title `Scheduled fuzz campaign failing`.
Scheduled workflows are outside `ci.yml`, so `CIScope` does not apply.

Phase 2 adds the workflow with the core lane only. Phase 5 adds a
`hyper:fuzz:campaign` lane (the Rust properties with a larger case count from
the environment), and phase 6 an `async:fuzz:campaign` lane that runs the
Async package's setup and bundle. Each phase that adds a lane shows that the
lane ran its properties and kept its report when a planted failure made it
exit non-zero.

Alternatives: no campaign (gating tier only), which explores only the fixed
seeds; or a weekly schedule, which halves the cost and the exploration.

### D9. Findings

A property failure during a phase is fixed in that phase's PR when the fix is
local to the target and the expected behaviour is clear from a cited source;
otherwise it becomes an issue, and the case lands in the corpus with `pending`
set to the issue number. A fix that changes a documented wire default or public
error follows `docs/support.md`'s contract rules like any other change.

The observed header-name case is phase 4's first corpus entry. The fix covers
`Protocol.headers` callers outside a rescue: `request_protocol`, reached
through `start_call`, the gRPC-Web branch of `Server#call` and the Async host;
the `record_request_metadata` normalization; and `process_call`. `Server#call` and `request_protocol` must not raise
on a header map, and the public outcome must not depend on instrumentation or
on whether gRPC-Web is enabled.

## What the evidence proves

A passing property shows that the code agreed with its oracle, under the D4
invariants, for the cases that seed and budget generated, and for every corpus
case. It does not establish:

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

Each phase is one PR. Phases 2 to 6 depend on phase 1. Phases 5 and 6 also
depend on phase 2 for their campaign lanes. Otherwise the phases are
independent, and their order follows D1's rank.

| Phase | Scope | Packages | Evidence |
| --- | --- | --- | --- |
| 1 | `spec/support/fuzz.rb` (generators, shrinker, seeds, per-case deadline, failure files), corpus layout, `mise run fuzz`; envelope reader (rank 1) and terminal and end of input (rank 2); development and support docs | core | Properties fail first on planted faults (verification map); measured gating time |
| 2 | Campaign: `fuzz:campaign` and its helper, `fuzz.yml` with the core lane, alerts, `docs/ci.md` | core, workflows | `lint:workflows`, `scheduled_alert_spec.rb`, a local `mise run fuzz:campaign` with a planted failure before merge; the first dispatched run after merge |
| 3 | gRPC-Web input and output (rank 3) and gzip decode (rank 4) | core | Planted faults; corpus seeded with the existing fixed cases that still apply |
| 4 | GET query (rank 5), header fields (rank 6) including the header-name fix, JSON terminals and error bodies (rank 7) | core | Planted faults; the header-name case fails before its fix |
| 5 | hyper frame tap (rank 8): Rust properties, `hyper:fuzz`, the `hyper:fuzz:campaign` lane in `fuzz.yml` | `connectrpc-hyper`, workflows | `hyper:check`, `hyper:msrv` unchanged; lane evidence as in D8 |
| 6 | CONNECT heads (rank 9): shared case file, NetHTTP, Async and hyper properties, `async:fuzz`, the `async:fuzz:campaign` lane | core, `connectrpc-async`, `connectrpc-hyper`, workflows | Each reader's spec reads the shared file; `hyper:package` still builds; lane evidence as in D8 |

## Verification map

| Concern | Evidence |
| --- | --- |
| A property can fail | Per target, one planted fault per failure class it claims makes the property fail at its assertion, with a minimized case; the fault is then reverted and the property rerun green. Examples: the wire bound moved after the payload read, a quartet carry dropped, a `Malformed` mapped to `internal` on a request, a terminal accepted before `verify_tail`, a Web terminal written before the last message, gzip output appended before the limit check, a CONNECT surplus accepted in strict mode, `disabled` not set on an unknown frame kind. |
| A property accepts supported behaviour | Before planting faults, each property runs green on the unmodified code with the corpus seeded from the existing fixed specs, including zero-message server streams, skipped compressed frames and h2c surplus. |
| Chunking matters | A planted fault that only fires when a prefix splits across reads is caught by the generated chunkings and not by the whole-input corpus case. |
| Hang detection | A planted loop on an empty read fails the call-budget check; a planted loop that never reads fails the per-case deadline with its backtrace. |
| Determinism | Two runs with the same seed produce identical case logs; a new property leaves the others' cases unchanged. |
| Replay | The printed replay command reproduces a planted failure; the failure file loads as a corpus case with its configuration; a `pending` case that starts passing fails the run. |
| Runner pickup | RSpec output names each property and the run summary counts corpus, pending and generated cases; `mise run fuzz` runs only the `:fuzz` examples. |
| CI selection | `mise run ci:scope -- origin/main HEAD` on each phase branch shows the expected jobs; `spec/ci_scope_spec.rb` stays green without changes. |
| Campaign | Phase 2's local campaign run with a planted failure exits non-zero and writes its report; after merge, the first dispatched run uploads its report. Phases 5 and 6 repeat this for their lanes. |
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
  dispatched only from the default branch.

No questions remain open.
