# Parser and framing property tests

Status: plan, tracked in
[#33](https://github.com/jimeh/connectrpc-ruby/issues/33). Jim approved every
recommendation below on 2026-12-10. Base: `83d924b`.
Branch: `docs/fuzzing-plan`. This PR adds no library or spec code; each phase
below ships as its own PR. File and line references are to `83d924b` unless
they name another revision. Upstream references are connect-go v1.21.1 and
grpc-go v1.85.0, the versions the repository's Go peers pin
(`interop/go.mod:6`, `interop/grpc/go.mod:7`), and the gRPC protocol documents
at grpc v1.76.0.

## Objective

Give the parsers that read peer-controlled bytes a second kind of evidence:
bounded, seeded property tests that compare each parser with an oracle that is
not the parser under test, over arbitrary chunking, boundary lengths, repeated
or ambiguous fields, truncation and malformed compressed data. A failure is
either a crash, a hang, input consumed past a documented bound, a wrong error
code or direction, or success before a valid terminal or EOF. Every failure
that is fixed leaves a minimized, permanent regression case and the seed that
found it.

The work stays tied to concrete parser and resource risks. Conformance and the
Go peers remain the interoperability evidence; property tests do not replace
them, and passing ones do not establish conformance or hard CPU or memory
bounds (see [What the evidence proves](#what-the-evidence-proves)).

## Verified facts

### Parsers that read peer bytes

Envelope framing, shared by Connect streaming, gRPC and gRPC-Web in both roles:

- `Streaming::Framing#read_frame` reads a 5-byte prefix, validates flags and
  the length against the wire limit before reading the payload, then reads,
  optionally inflates and size-checks the payload
  (`lib/connectrpc/streaming/framing.rb:48-59`, `:90-111`). The terminal bound
  (`TERMINAL_LIMIT`, 64 KiB) is separate from the message bound (`:8`, `:92`,
  `:107`). `next_envelope?` validates the next prefix without reading its
  payload (`:63-70`), and `skip_payload` discards a payload in 16 KiB pieces
  (`:121-128`).
- Request-side malformation is `invalid_argument` and response-side is
  `internal` (`framing.rb:130-132`); unnegotiated compression is `internal` in
  both directions (`:100`). gRPC overrides both to `internal`
  (`lib/connectrpc/streaming/strategy.rb:16-27`, the second class in that file)
  and gRPC-Web accepts only flags 0 and 1 (`lib/connectrpc/grpc_web.rb:106-113`).
- `exact` loops until it has `length` bytes, treating `nil` or an empty chunk as
  a clean end only before the first byte of a prefix
  (`lib/connectrpc/streaming/framing_io.rb:37-49`). `read_chunk` asks for at
  most 16 KiB and rejects an input that returns more than it asked for
  (`:51-58`).

Terminal and end-of-input rules:

- A Connect streaming client accepts a terminal only after parsing it, checking
  the response count for single-response methods, and reading one byte to prove
  the body ended (`lib/connectrpc/streaming/session_completion.rb:77-109`). EOF
  without a terminal is `internal` on the client and a clean request end on the
  server (`lib/connectrpc/streaming/session_messages.rb:142-150`). A gRPC client
  takes its terminal from HTTP trailers at EOF (`session_completion.rb:54-66`).
- Single-request server methods are complete only at a clean end of input, and
  a surplus envelope is rejected from its header
  (`session_messages.rb:25-35`). The gRPC-Web server reads one more byte after
  the request message to reject a tail (`lib/connectrpc/grpc_web_server.rb:143`).
- Streaming terminals are JSON parsed with `max_nesting: 64`; any parse or shape
  error becomes `internal` "Malformed streaming terminal"
  (`lib/connectrpc/streaming/terminal.rb:5-14`). Unary error bodies use the
  same field rules but fall back to the HTTP status table on malformed JSON
  (`lib/connectrpc/protocol.rb:190-219`).

gRPC-Web input:

- `GRPCWeb::Input` decodes text bodies one complete base64 quartet at a time,
  carrying a partial quartet across reads, so padding may appear at every flush
  boundary (`lib/connectrpc/grpc_web_io.rb:7-84`). The gRPC-Web protocol allows
  that padding "whenever the runtime needs to flush a byte buffer"
  ([PROTOCOL-WEB.md#L100-L106](https://github.com/grpc/grpc/blob/v1.76.0/doc/PROTOCOL-WEB.md#L100-L106)).
- It bounds the encoded bytes at `4 * (5 + wire_limit)` for text and the decoded
  bytes at `5 + wire_limit`, separately (`grpc_web_io.rb:11-12`, `:33-42`), and
  rejects a declared Content-Length above the encoded bound before reading
  (`:13-17`). Noncanonical quartets and a short or partial body are
  `invalid_argument` (`:67`, `:77-80`).
- The official conformance runner has no gRPC-Web text axis
  (`docs/support.md:264`, `:288-289`).

Compression:

- `Compression.decode` walks concatenated gzip members with a cursor, inflating
  16 KiB input chunks and checking the output limit before every append
  (`lib/connectrpc/compression.rb:38-84`, `:112-118`). A member that consumes no
  input, or ends before `finished?`, is `Malformed` (`:64`, `:81`).
- Each caller maps `Malformed` itself: a server request is `invalid_argument`
  (`lib/connectrpc/server.rb:355-365`), an envelope follows the framing
  direction (`framing.rb:113-119`), and a client response is `internal` on 200
  and the HTTP fallback otherwise (`lib/connectrpc/client.rb:292-304`).
- The design states the bound: at most one 16 KiB native output callback beyond
  the retained payload, and no total allocation or hard CPU guarantee
  (`docs/design.md:201-207`).

Query, header and status parsing:

- `GetQuery#parse` is a byte-level form parser: known controls are capped at 16
  decoded bytes, `message` at `4 * ceil(wire_limit / 3)`, unknown values are
  validated without being retained, repeats of a known key are
  `invalid_argument`, and the deadline is checked every 1,024 bytes
  (`lib/connectrpc/get_query.rb:21-40`, `:112-158`). URL-safe base64 is
  canonical-only (`:57-77`).
- Header values parsed by core: `connect-timeout-ms` (`server.rb:442-451`),
  `grpc-timeout` (`lib/connectrpc/grpc.rb:151-161`), `grpc-status`
  (`grpc.rb:49-70`), `grpc-message` percent decoding (`grpc.rb:76-78`),
  `grpc-status-details-bin` (`grpc.rb:109-120`,
  `lib/connectrpc/metadata.rb:19-36`), Content-Length
  (`protocol.rb:167-174`), Accept-Encoding weights (`protocol.rb:137-144`),
  `grpc-encoding` (`grpc.rb:176-186`) and the gRPC-Web Accept list, capped at
  8 KiB and 32 entries (`grpc_web.rb:24-60`).
- `Protocol.metadata` omits any field whose name or value is outside Connect's
  metadata contract (`protocol.rb:146-161`). `Protocol.headers` lower-cases
  every name first (`protocol.rb:92-95`).
- Observed at `83d924b` on Ruby 3.4.12, calling `Server#call` directly: a header
  whose name is a UTF-8 string with an invalid byte (`"x-\xFF"`) makes
  `downcase` raise `ArgumentError`. Without instrumentation the call answers
  500 `internal` and reports the error to `on_error`, because the normalization
  at `server.rb:189` sits inside the generic rescue (`:201-207`). With
  instrumentation, `record_request_metadata` normalizes the headers at
  `server.rb:114`, whose rescue re-raises (`:119-121`), so the `ArgumentError`
  escapes `Server#call`. An invalid byte in a value is omitted and the call
  proceeds. Whether any supported host can deliver such a name is not
  verified.

Package-owned parsers:

- hyper's `wire::Frames` follows HTTP/2 frame headers in both directions across
  arbitrary socket reads and writes to read GOAWAY last stream ids and the
  server's first SETTINGS
  (`gems/connectrpc-hyper/ext/connectrpc_hyper/src/wire.rs:303-466`). Its seven
  unit tests use whole frames (`wire.rs:576-670`); `hyper:check` runs them with
  `cargo test --locked --lib` (`gems/connectrpc-hyper/scripts/check.rb:12`).
- Three CONNECT reply readers apply the same head rules: core NetHTTP
  (`lib/connectrpc/transports/net_http.rb:160-161`, `:232-261`), the Async
  `ProxyTunnel` (`gems/connectrpc-async/lib/connectrpc/async/proxy_tunnel.rb:21-25`,
  `:92-135`) and hyper (`gems/connectrpc-hyper/ext/connectrpc_hyper/src/conn.rs:812-904`,
  whose comment names core's checks as its model at `:873-874`). Each caps the
  head at 10 MiB. NetHTTP consumes what it reads; Async and hyper peek and
  consume only through the head's end.
- HTTP/1.1 and HTTP/2 framing, HPACK, protobuf and JSON parsing are upstream:
  protocol-http1, protocol-http2, hyper/h2, google-protobuf and the json gem.
  The Async package owns receive-window accounting over protocol-http2
  (`docs/development.md:326`), not frame parsing.

### Existing evidence

- Framing specs read whole inputs or one byte at a time through a `fragment: 1`
  reader (`spec/streaming_spec.rb:23-34`, `:92`), and enumerate flags,
  truncations and limits as fixed examples (`:102-175`, `:299-305`).
- gRPC-Web specs cover separately padded groups and quartet-splitting chunks for
  fixed size lists (`spec/grpc_web_spec.rb:55`, `:115`, `:146`), and fixed
  invalid bodies (`:216`).
- Gzip specs cover concatenated members, corrupt headers, CRC, ISIZE,
  truncation and trailing data, and an inflation bomb, each with fixed inputs
  (`spec/gzip_spec.rb:157`, `:166`, `:361`).
- GET specs enumerate base64 and query cases (`spec/get_spec.rb:107-128`) and
  the four independent bounds (`:219`).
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
- The `specs` job runs `mise run syntax` and `mise run test` on Ruby 3.4.12 and
  4.0.9; the `hyper` job runs `hyper:verify`, which includes `hyper:check`.
- The lifecycle campaign is the precedent for a non-gating long run: a
  scheduled `soak.yml` matrix with a run deadline, a recorded seed, a report
  artifact and an alert issue (`.github/workflows/soak.yml`,
  `docs/ci.md:222-240`, `docs/development.md:883-947`). Alerts cover only the
  workflows listed in `scheduled-alerts.yml:11` and
  `scripts/scheduled_alert.rb:20-21`.
- Tool pins stay exact and must be at least seven days old
  (`docs/development.md:492-498`, `Gemfile:7`). Every bundle is independent:
  root, Rails, Async, Falcon, hyper and the others each have their own Gemfile.
- hyper builds with Rust 1.98.0, checks MSRV 1.85 with `cargo build --lib`
  (`gems/connectrpc-hyper/scripts/msrv.rb:15`), and adds crates only through
  `hyper:cargo:update`, the seven-day age rule, `cargo deny`, `cargo audit` and
  the notices file.

### Tools considered

- [pbt](https://github.com/ohbarye/pbt/blob/v1.0.0/README.md) 1.0.0 (MIT, no
  runtime dependencies, Ruby >= 3.3, released 2026-11-27 after 0.8.0 on
  2026-11-22): shrinking, seed replay, stateful tests and optional Ractor
  workers.
- [prop_check](https://github.com/Qqwy/ruby-prop_check/blob/v1.0.2/README.md)
  1.0.2 (MIT, no runtime dependencies, released 2025-03-14): generators with
  shrinking and RSpec use.
- [Ruzzy](https://github.com/trailofbits/ruzzy/blob/v0.8.0/README.md) 0.8.0
  (AGPL-3.0-only, released 2026-04-27): coverage-guided libFuzzer fuzzing of
  pure Ruby through a tracer script, built with a recent clang, run with an
  `LD_PRELOAD`ed sanitizer runtime, on Linux and Apple Silicon macOS.
- [cargo-fuzz](https://github.com/rust-fuzz/book/blob/master/src/cargo-fuzz/setup.md)
  requires a nightly Rust toolchain for its `-Z` sanitizer flags.
  [proptest](https://crates.io/crates/proptest) 1.12.0 declares Rust 1.88,
  above hyper's MSRV; 1.11.0 declares 1.85.

Release dates and licenses are from the RubyGems and crates.io APIs on
2026-12-10.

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
| 3 | gRPC-Web input | `GRPCWeb::Input` | Wrong bytes when quartets and padding split across reads; encoded and decoded bounds checked on the wrong side of decoding; partial quartet or short Content-Length accepted | No conformance text axis; fixed size lists only |
| 4 | Gzip decode | `Compression.decode` and its three callers | Member boundary or trailing-data errors; output retained past the limit; a native error that escapes as an unexpected exception; caller mapping in the wrong direction | Fixed corrupt inputs; no mutation of valid members |
| 5 | GET query | `GetQuery.parse`, `.payload`, `.decode_base64` | Wrong control values under percent-encoding variants; caps applied to encoded instead of decoded bytes; unknown values retained; deadline not checked during long fields | Fixed query list |
| 6 | Header, status and timeout fields | The header parsers listed above, `Protocol.headers` and `Protocol.metadata` | An exception other than the documented `Error` (see the observed header-name case); wrong code or direction; Accept work beyond its caps | Each parser has a few fixed values |
| 7 | JSON terminals and error bodies | `Streaming.parse_terminal`, `Protocol.parse_error`, `wire_error_fields` | Exceptions other than the mapped ones on deep, wrong-typed or invalid-encoding JSON; trusted diagnostics leaking into public messages | Fixed shapes copied from connect-go's tolerated set |
| 8 | hyper frame tap | `wire::Frames` | A panic on a short or odd frame; a GOAWAY or SETTINGS missed or invented when headers split across reads, which drives retries and the preface verdict | Whole-frame unit tests only |
| 9 | CONNECT reply heads | NetHTTP, Async `ProxyTunnel`, hyper `proxy` | The three readers disagreeing on a head; a head end missed across reads; bytes after the head consumed | Fixed proxy replies per transport |

Excluded: upstream parsers (HTTP/1.1, HTTP/2, HPACK, protobuf, JSON), which
their own projects test and fuzz; the Async HTTP/1.1 client head check
(`HTTP1Connection#read_head`), a thin layer over protocol-http1's line parser
that a later phase can add; and handler or binding behaviour. A property may
still feed upstream parsers malformed input to check how our code maps their
errors.

Alternative: rank by line count or coverage gaps. Rejected: coverage does not
show read-boundary state or error direction, which are the main risks here.

### D2. Oracles

No property uses the parser under test as its only oracle. Each property
compares the parser with one of:

1. **A spec-level model.** A whole-buffer reference written in spec support
   from the protocol text, not from the implementation: the envelope grammar
   ([Connect protocol](https://connectrpc.com/docs/protocol/#streaming-request),
   `connectFlagEnvelopeEndStream` at
   [protocol_connect.go#L48](https://github.com/connectrpc/connect-go/blob/v1.21.1/protocol_connect.go#L48)),
   the gRPC field grammars
   ([PROTOCOL-HTTP2.md#L31-L33](https://github.com/grpc/grpc/blob/v1.76.0/doc/PROTOCOL-HTTP2.md#L31-L33),
   [#L109-L114](https://github.com/grpc/grpc/blob/v1.76.0/doc/PROTOCOL-HTTP2.md#L109-L114)),
   and the repository's documented limits and error table. The model is
   deliberately simple: no incremental state, no limits other than the
   documented ones.
2. **A reference encoder.** Inputs are built from known values: messages are
   framed by a spec encoder, gzip members come from `Zlib::GzipWriter`, base64
   from `Array#pack`, queries from a form encoder with randomized escaping. The
   expected output is the known value, not a decode.
3. **A different implementation.** gzip validity is checked against
   `Zlib::GzipReader.zcat`, and the three CONNECT readers are checked against
   each other and against one shared case file.

Chunking invariance is checked against the model for every chunking, not by
comparing two chunkings of the parser with each other.

When the parser and the oracle disagree, the disagreement is a finding to
triage, not automatically a parser bug. A model or expectation changes only
with a cited source (a protocol document, a connect-go or grpc-go behaviour
with a pinned link, or a repository contract), recorded in the case's note.

Alternative: differential testing against the Go peers for every target.
Deferred: connect-go and grpc-go do not export their envelope readers, and a Go
harness per target costs a build and process boundary for each case. The pinned
Go toolchain stays available for one-off checks when a model is in doubt.

### D3. Properties per target

Every property also asserts the shared invariants in D4. Inputs come from a
grammar generator plus a mutator (flip, truncate, insert, duplicate, splice)
applied to valid inputs, and every input is fed under a random chunking with
reads of 0 to 16,384 bytes, biased toward 1-byte, prefix-sized and
boundary-crossing splits.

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
     request, Connect response, gRPC and Web.
   - Skip path: `skip_data: true` applies the same bounds and outcome as a full
     read, without decoding.
2. **Terminal and end of input.** For generated response streams (data
   envelopes, terminals with and without errors, trailing bytes, truncation
   anywhere) driven through a client session over a scripted exchange:
   success only when the model sees data, exactly one valid terminal and EOF,
   with the method's response count; otherwise the first error matches the
   model. The server side checks `request_complete?` and the Web tail check the
   same way. gRPC cases vary trailers-only heads and trailers.
3. **gRPC-Web input.** For raw bytes split into flush groups, each separately
   base64 padded, then chunked arbitrarily: decoded bytes equal the raw bytes.
   Mutated encodings fail `invalid_argument` exactly when the model's quartet
   check fails. Encoded and decoded bounds are checked independently at, below
   and above each limit, with and without a declared Content-Length.
4. **Gzip decode.** Concatenated members of generated messages decode to their
   concatenation. Mutated or truncated members: the decoder fails exactly when
   `Zlib::GzipReader.zcat` rejects the input or the result exceeds the limit,
   and on success returns the same bytes. Output beyond the limit fails
   `resource_exhausted` without returning bytes. Each caller's public code
   follows its documented mapping.
5. **GET query.** For generated control and unknown fields with random
   percent-encoding, `+` for space and field order: parsed controls equal the
   model's. Repeated known keys, malformed escapes and noncanonical base64 fail
   `invalid_argument`. Caps apply to decoded bytes. With a deadline that
   expires after N checks, parsing fails `deadline_exceeded` before consuming
   more than about 1,024 bytes past the Nth check.
6. **Header fields.** Each parser is total over generated values: arbitrary
   bytes, both string encodings, invalid UTF-8, repeated entries and values at
   digit-count limits. It returns a value or raises the documented `Error` with
   the model's code; it never raises another exception. Encoders round-trip:
   `GRPCProtocol.timeout` and `Deadline#timeout_ms` produce values the parsers
   accept as no shorter than the original budget and within one unit of it.
   `Server#call` with arbitrary header maps returns a response, with and without
   instrumentation, and never raises out.
7. **JSON terminals and error bodies.** For generated JSON (valid shapes,
   wrong types, deep nesting, invalid encodings) and arbitrary bytes: the
   result is the model's error or the mapped `internal` or HTTP fallback, and no
   other exception escapes.
8. **hyper frame tap.** For generated frame sequences, including GOAWAYs
   shorter than 8 bytes, nonzero GOAWAY stream ids, SETTINGS ACKs and unknown
   kinds, fed to `Frames::read` and `Frames::walk` under random splits: the
   recorded GOAWAY id, code, `started` and `acked` equal a whole-buffer model,
   and nothing panics.
9. **CONNECT heads.** For generated heads (status lines, fields, bare `\n`
   and `\r\n` endings, surplus bytes) and random read splits: all three readers
   reach the same classification (`200`, `407`, refused, failed), consume
   nothing past the head end (Async and hyper), and reject a head over 10 MiB.
   Surplus detection depends on what the socket has queued, so it is checked
   only for single-read cases.

### D4. Shared invariants

Every case of every property also checks:

- **No unexpected exception.** Only `ConnectRPC::Error` (or the target's
  documented failure type, such as `ProxyFailure` or `Failure`) may leave the
  parser. Any other exception fails the property as a crash.
- **Safe public errors, trusted diagnostics.** Public messages come from the
  target's fixed set and never contain input bytes. Where a target reports the
  original exception (`on_error`, `record_failure`), the reported object is the
  original native error, not the public one.
- **Bounded progress.** The scripted input counts calls and bytes. Every call
  that returns data makes progress; the number of read calls is at most the
  bytes delivered plus the frames read plus a small constant; and no single
  read asks for more than 16 KiB. A case that exceeds its call budget fails as a
  hang instead of looping, so no wall-clock watchdog is needed for the
  synchronous targets.
- **Bounded consumption.** Before a bound rejection, the parser has consumed no
  more input than the model says it needs to decide.

These are the only resource claims. Allocation is checked through input
consumption and the documented caps, never measured, so the properties
establish no RSS or CPU bound (`docs/design.md:207`).

### D5. Ruby tooling

Recommendation: a small seeded generator in spec support
(`spec/support/fuzz.rb`), with no new gem:

- `Fuzz.property(name, cases:, seed:) { |rng, input| ... }` runs a block over
  generated inputs from a `Random.new(seed)` derived per property and case.
- Generators for bytes, boundary lengths, chunkings, envelope streams, gzip
  members, base64 groups, query fields and JSON values, each written against
  its model.
- A delta-debugging shrinker (ddmin) over the input bytes and the chunk list.
- Failure output: the property name, seed, case index, the original and
  minimized input (hex, truncated in the message, whole in the failure file)
  and a replay command.

Packages reach it with `require_relative`, as Async already loads
`spec/support/lifecycle_recorder` from the root
(`gems/connectrpc-async/spec/support/response_request_examples.rb:4`).

Alternatives:

- **pbt 1.0.0.** Mature shrinking and seed replay, no runtime dependencies.
  Rejected for now: each bundle that runs properties (root, Async, Falcon,
  hyper) needs its own exact pin and lock update, its 1.0.0 followed 0.8.0 by
  five days, and our generators are protocol grammars that pbt would wrap
  without replacing.
- **prop_check 1.0.2.** Stable and dependency-free; the same per-bundle cost.

### D6. Coverage-guided fuzzing

Recommendation: none now. Keep the corpus format (D7) to raw input bytes plus a
chunking, so a later libFuzzer-style harness can seed from it.

- **Ruzzy.** It would add clang-built native installs, an `LD_PRELOAD`ed
  sanitizer runtime, a tracer process per target and an AGPL-3.0-only
  development dependency to an MIT repository. Its strength, steering past
  branch conditions, matters less for parsers whose input grammar the
  generators already know. Revisit if the seeded campaign stops finding new
  outcomes while coverage of a target stays visibly incomplete.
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
  JSON object per line: `input` (hex), `chunks` (read sizes, empty for one
  read), the expected `outcome` (frames or values, or an error code and
  message), `note` (what it guards and the source for the expectation) and
  `found` (seed and property, or an issue or PR). CONNECT heads use a plain
  `<class> <hex>` line format in `spec/fixtures/fuzz/connect_head.txt` so the
  hyper Rust test can read it with the standard library only.
- **Promotion.** A fix PR adds the minimized case to the corpus with a reviewed
  expected outcome, so it replays first on every run of that target and stays
  after the generator changes. Cases are never deleted for passing; a case is
  removed only when the behaviour it pins is deliberately changed, with the
  reason in the PR.

Alternative: raw `.bin` files per case in libFuzzer layout. Rejected for now:
the chunking and the expected outcome are part of the case, and JSON lines
review cleanly in diffs.

### D8. Tasks and CI

**Gating tier.** Property specs are ordinary RSpec files tagged `:fuzz`:
`spec/fuzz_*_spec.rb` for core targets, `*_fuzz_spec.rb` in the Async and
hyper suites for their targets, and Rust `fuzz_*` tests in `wire.rs` and
`conn.rs`. They run with a fixed seed and a case count sized to keep the added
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

**Campaign tier.** `mise run fuzz:campaign` runs every `:fuzz` spec with a
random recorded seed, a large case count and a run deadline, without SimpleCov,
and writes `vendor/fuzz/campaign/<Ruby>/` (a JSON lines log of seeds, case
counts and outcome histograms, plus any failure files). A new scheduled
workflow, `fuzz.yml`, runs it nightly and on dispatch for core and the Async
targets on both Rubies, and `hyper:fuzz:campaign` for the Rust properties,
under a 30-minute job timeout. It uploads the report for 14 days and joins
`scheduled-alerts.yml` and `scheduled_alert.rb` with the title `Scheduled fuzz
campaign failing`. Scheduled workflows are outside `ci.yml`, so `CIScope`
does not apply.

Alternatives: no campaign (gating tier only), which explores only the fixed
seeds; or a weekly schedule, which halves the cost and the exploration.

### D9. Findings

A property failure during a phase is fixed in that phase's PR when the fix is
local to the target and the expected behaviour is clear from a cited source;
otherwise it becomes an issue, and the case lands in the corpus marked
`pending` with the issue number, skipped until the fix. A fix that changes a
documented wire default or public error follows `docs/support.md`'s contract
rules like any other change.

The observed header-name case is phase 4's first corpus entry: `Server#call`
must not raise on a header map, with or without instrumentation, and the
public outcome must not depend on instrumentation.

## What the evidence proves

A passing property shows that the parser agreed with its oracle, under the D4
invariants, for the cases that seed and budget generated, and for every corpus
case. It does not establish:

- conformance, which remains the official runner's profiles and ledgers and the
  independent Go peers (`docs/support.md:256-270`);
- that the oracle is right: a model can share a misreading with the code, which
  is why expectations cite sources;
- hard CPU, allocation or RSS bounds (`docs/design.md:207`): consumption is
  counted, allocation is not measured;
- correctness of upstream parsers or of paths no property drives; or
- anything from a coverage percentage (`docs/development.md:153-154`).

Phase 1 adds a row for property tests to the evidence table in
`docs/support.md:260-265` with this wording.

## Non-goals

- Fuzzing upstream parsers, or hosts and transports end to end over sockets.
- Coverage-guided tooling (D6), until revisited.
- Performance or memory benchmarks.
- New runtime dependencies or public API.

## Phases

Each phase is one PR. Phases 2 to 6 depend on phase 1 and are otherwise
independent; their order follows D1's rank.

| Phase | Scope | Packages | Evidence |
| --- | --- | --- | --- |
| 1 | `spec/support/fuzz.rb` (generators, shrinker, seeds, failure files), corpus layout, `mise run fuzz`; envelope reader (rank 1) and terminal and end of input (rank 2); development and support docs | core | Properties fail first on planted faults (verification map); measured gating time |
| 2 | Campaign: `fuzz:campaign`, `fuzz.yml`, alerts, `docs/ci.md` | core, workflows | `lint:workflows`, `scheduled_alert_spec.rb`, one dispatched run on the branch |
| 3 | gRPC-Web input (rank 3) and gzip decode (rank 4) | core | Planted faults; corpus seeded with the existing fixed cases that still apply |
| 4 | GET query (rank 5), header fields (rank 6) including the header-name finding, JSON terminals and error bodies (rank 7) | core | Planted faults; the header-name case fails before its fix |
| 5 | hyper frame tap (rank 8): Rust properties and `hyper:fuzz`, `hyper:fuzz:campaign` | `connectrpc-hyper` | `hyper:check`, `hyper:msrv` unchanged |
| 6 | CONNECT heads (rank 9): shared case file, NetHTTP, Async and hyper properties, `async:fuzz` | core, `connectrpc-async`, `connectrpc-hyper` | Each reader's spec reads the shared file; `hyper:package` still builds |

## Verification map

| Concern | Evidence |
| --- | --- |
| A property can fail | Per target, one planted fault per failure class it claims (for example, the wire bound moved after the payload read, a quartet carry dropped, a `Malformed` mapped to `internal` on a request, a terminal accepted before `verify_tail`) makes the property fail at its assertion, with a minimized case; the fault is then reverted and the property rerun green. |
| Chunking matters | A planted fault that only fires when a prefix splits across reads is caught by the generated chunkings and not by the whole-input corpus case. |
| Hang detection | A planted loop on an empty read fails the call-budget check, not a wall-clock timeout. |
| Determinism | Two runs with the same seed produce identical case logs; a new property leaves the others' cases unchanged. |
| Replay | The printed replay command reproduces a planted failure; the failure file loads as a corpus case. |
| Runner pickup | RSpec output names each property, and `mise run fuzz` runs only the `:fuzz` examples. |
| CI selection | `mise run ci:scope -- origin/main HEAD` on each phase branch shows the expected jobs; `spec/ci_scope_spec.rb` stays green without changes. |
| Campaign | Phase 2's dispatched run uploads its report and, with a planted failure, exits non-zero. |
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

No questions remain open.
