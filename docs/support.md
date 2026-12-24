# Supported 0.x profile and compatibility

Use this guide to choose a protocol, host and runtime combination, and to
understand which APIs and wire behavior the supported 0.x profile preserves.
It records the contract agreed in
[#27](https://github.com/jimeh/connectrpc-ruby/issues/27).

**Release 0.4.0 adopts this profile.** From 0.4.0, every ConnectRPC gem
follows this contract, within the environment, capabilities and limits this
guide records. The [adoption record](#adoption) lists the qualification
evidence. This document does not authorize publication, release preparation,
deployment or a 1.x promise.

For a specific integration, start with the [environment](#qualified-environment)
and [protocol and host matrix](#protocol-and-host-matrix). The
[API boundaries](#application-apis-extension-spis-and-internals) and
[compatibility policy](#compatibility-and-package-versions) define what 0.4.0
and later 0.x releases preserve. The [evidence map](#what-the-evidence-establishes)
explains what has been exercised and where qualification is limited.

This guide describes the source on `main`. For a release, read it at that
release's tag. Reading source for this guide adds no runtime qualification. The
[#26 disposition ledger](https://github.com/jimeh/connectrpc-ruby/issues/26)
distinguishes source inspection and historical probes from current runtime
evidence.

## Compatibility and package versions

From 0.4.0, which adopts this profile, patch releases preserve the documented
application API, extension SPI and wire defaults within their 0.x minor series.
This includes documented options, generated caller contracts, error behavior,
limits, timing and resource policies, and observable tracing conventions.
Interoperability policies marked **provisional** under
[deliberate policies](#deliberate-policies-and-limitations) are the exception:
that section defines how a release may change them.

Breaking changes belong in minor releases. Their migration notes must explain
the affected calls, configuration, wire behavior and generated code. A minor
release may require regeneration when its migration notes say so. Generated
code has no blanket compatibility guarantee across minor releases.

Deprecations and replacements must be described in the relevant documentation
and migration notes. No fixed deprecation period, maintenance duration, response
SLA or 1.x compatibility guarantee is promised. These rules do not turn internal
Ruby methods into extension points.

### Match the ConnectRPC package versions

Support requires the **same version** of `connectrpc` and every optional
ConnectRPC gem used by the application: `connectrpc-rack`, `connectrpc-on-rails`,
`connectrpc-async`, `connectrpc-falcon`, `connectrpc-testing`, `connectrpc-otel`,
`connectrpc-prometheus`, `connectrpc-yabeda`, `connectrpc-health`,
`connectrpc-sentry` and, since 0.3.0, `connectrpc-hyper`.
Only the packages actually used need to be installed.

`connectrpc-http2`, the HTTP/2 engine, is not part of this rule. It has its own
version, and its supported versions are the range in the gemspec of the gem that
depends on it. It is not released yet, and no ConnectRPC gem depends on it.

Existing gemspec ranges of the form `~> M.m.0` allow patch versions to differ.
An installable combination is not necessarily supported. This policy adds no
runtime version guard and does not itself change gemspec dependency ranges;
[development](development.md#gem-dependency-constraints) owns that policy. Native packages
also use private core implementation, so their compatibility cannot be inferred
from the public SPI alone.

## Qualified environment

The qualified environment is **Ubuntu 24.04 on x86_64**, **MRI 3.4.12 or
4.0.9**, and **Bundler 4.0.23**. Both MRI versions apply to the rows below
unless a row says otherwise. Development locks are not committed: every CI run
and fresh checkout resolves the newest versions the gemspecs and Gemfiles
allow, within a three-day Bundler cooldown, and CI repeats that daily. A separate Ruby 3.4.12
lane pins each runtime dependency to its declared floor (see
[development](development.md#fresh-resolution-and-the-lowest-allowed-lane)).
The [CI workflow](../.github/workflows/ci.yml) defines the executed combinations;
[Mise tasks](../mise.toml) define their local equivalents.

| Integration | Tested range | Scope of the evidence |
| --- | --- | --- |
| Core, Rack, Testing | google-protobuf 4.36.2 (exact development pin); Rack newest allowed and floor 3.2.7 where used | Portable Rack socket checks use rackup/WEBrick |
| Puma disconnect middleware | Puma newest allowed 8.x, at least 8.1.0 (development dependency only) | `ConnectRPC::Rack::PumaDisconnect` only, on Linux: cancellation under in-process Puma over TCP and TLS and with Rails 8.1; a UNIX socket gets no signal. Puma is not otherwise a qualified Rack host |
| Native Async | async, async-http, protocol-http2 and the rest of the stack at newest allowed and at the gemspec floors (async 2.46.0, async-http 0.107.0, protocol-http2 0.30.0). async-http, protocol-http2, protocol-hpack and io-stream are patch-pinned; async is guarded coupling, checked at require, and takes the floor-and-cap range `>= 2.46.0, < 3` (see [dependency constraints](development.md#gem-dependency-constraints)) | Requires an application-owned Async reactor and thread |
| Falcon | Falcon and its native stack at newest allowed and at the floors (Falcon 0.57.0) | Native RPC and explicit Rack/Rails fallback have separate execution contracts |
| Rails supported profile | Newest Rails/Action Pack 8.1.x | Native unary controller execution on both MRI versions |
| Rails lowest allowed | The Action Pack floor 8.1.4.1 | MRI 3.4.12 only (`floors:rails`) |
| OpenTelemetry | Newest allowed API, SDK, Rack and NetHTTP instrumentation, plus the API floor 1.11.1 | Tested coexistence includes native Rails 8.1. Since 0.5.1, response start and request end offset attributes on both roles. Other SDK/instrumentation combinations need their own evidence |
| Prometheus metrics | prometheus-client newest allowed 5.x, plus the floor 5.0.0 | Default and `DirectFileStore` stores; real Rack, Async and Falcon hosts. Since 0.5.1, the response start histograms from real core calls, including a native gRPC preflight rejection on an Async host. Rails relies on the Rack path plus documentation |
| Yabeda metrics | yabeda newest allowed 0.x, plus the floor 0.16.0 | Declaration and values through `yabeda/testing`; yabeda-prometheus naming is checked structurally, not installed |
| Health service | google-protobuf newest allowed 4.x, plus the floor 4.36.2; grpc-go 1.85.0 health client and reference server | Check and List on real Rack, Async and Falcon hosts, Watch on Async and Falcon; grpc-go client over h2c, TLS and mTLS against Async and Falcon workers |
| Sentry | sentry-ruby, sentry-rails and sentry-opentelemetry newest allowed 7.x, plus the floor 6.7.0 | Real SDK with an in-memory transport; sentry-rails with native Rails 8.1 and ActiveRecord, Rack, native Async/Falcon and ThreadedTransport. Since 0.5.1, response start and request end offsets as span data, including the nested server span limit on Rack. Fiber hosts require `hub_isolation_level = :fiber` |
| Hyper transport | The committed `Cargo.lock` (hyper 1.13.1, h2 0.4.21, tokio 1.54.1, rustls 0.23.48 with aws-lc-rs 1.19.0), built with Rust 1.98.0 and at the declared MSRV 1.85; rb_sys newest allowed and the floor 0.9.130 for the source gem; grpc-go 1.85.0 and connect-go 1.21.1 peers | Calls from plain threads; async 2.46.0's worker pool only for the Ruby 4.0 offload specs. Since 0.5.1, connection observations through core's `ConnectionObserver` with a recording sink, not a real Prometheus or Yabeda registry. Platforms: [below](#connectrpc-hyper-platforms) |

The official browser fixture runs against both MRI server versions. Its
[artifact pins](../browser/artifacts.json) and [JS lock](../browser/bun.lock)
select grpc-web 2.1.1, google-protobuf 4.0.3, Playwright 1.64.1, Chromium
156.0.8078.4, Node 24.22.1 and Bun 1.4.4. Its protocol and TLS limitations are
listed [below](#grpc-web).

The Ruby `>= 3.4` gemspec floor and broader dependency ranges allow installation;
testing the newest and lowest allowed releases does not qualify every matching
version between them. Likewise, platform entries in `mise.lock` and the committed
tool locks do not prove runtime compatibility. macOS, Windows, ARM, JRuby,
TruffleRuby, Puma beyond the Puma disconnect middleware's evidence above, every
Rack server, and every combination of allowed framework and dependency versions
are outside this supported environment. This
does not assert they fail.
connectrpc-hyper's prebuilt gems are the one exception, described next.

### connectrpc-hyper platforms

Since 0.3.0, connectrpc-hyper ships a source gem and platform gems that carry
its Rust extension for Ruby 3.4 and 4.0. CI and the release workflow
cross-build every platform gem twice in digest-pinned `rbsys/<platform>:0.9.130`
images and publish only archives that installed and passed smoke calls on a
native runner for their OS and architecture with both MRI versions. Every row
below gates the release:

| Platform gem | Built | Installed and exercised |
| --- | --- | --- |
| `x86_64-linux` (glibc 2.29+) | CI | Offline install and smoke calls on Ubuntu 24.04 x86_64; the full specs and interop run against source builds on the same image |
| `aarch64-linux` (glibc 2.29+) | CI | Offline install and smoke calls on native Ubuntu 24.04 arm64 runners |
| `x86_64-linux-musl`, `aarch64-linux-musl` | CI | Offline install and smoke calls in the official `ruby:3.4-alpine` and `ruby:4.0-alpine` images on the matching architecture. musl hosts need `libgcc_s` |
| `arm64-darwin` (macOS 11+) | CI | Offline install and smoke calls on a macOS 15 arm64 runner |
| `x86_64-darwin` | CI | Offline install and smoke calls on a macOS 15 Intel runner |
| `x64-mingw-ucrt` | CI | Provisional: offline install and smoke calls on Windows Server 2025; the specs that apply off Linux and a Go interop subset also run there and gate CI |
| `aarch64-mingw-ucrt` | CI | Provisional: offline install and smoke calls on Windows 11 arm64; the specs that apply off Linux and a Go interop subset also run there and gate CI |
| Source gem | CI | The published source gem compiles at install time and passes smoke calls on Ubuntu 24.04 x86_64; an offline build from the packaged `Cargo.lock` and a pre-fetched crate cache is also checked. Needs Rust 1.85+, libclang and a C compiler |

Smoke calls are real Connect unary calls over cleartext HTTP/1.1 and TLS
against a local server. The two Windows platforms are provisional for
connectrpc-hyper only; every other package keeps the Ubuntu x86_64 profile.
Their install and smoke calls gate the release, and their spec and interop job
gates CI. Expect the Windows platforms to change or be withdrawn without a minor
release while they are provisional.

The transport verifies TLS with rustls, not OpenSSL, so it is stricter than
NetHTTP and the Async transports: server certificates that are CN-only, X.509
v1, a single-label wildcard or a CA certificate used as the leaf fail
verification; encrypted private keys and keys aws-lc-rs cannot sign with
(Ed448) raise `ArgumentError`; and `SSL_CERT_FILE` or `SSL_CERT_DIR` replaces
the platform roots instead of adding to them. See the
[package guide](../gems/connectrpc-hyper/README.md#tls).

## Protocol and host matrix

U means unary, SS server streaming, CS client streaming, and bidi bidirectional
streaming. H1 means HTTP/1.1 and H2 means HTTP/2 in these tables. Each entry
is a profile capability within the HTTP, security and evidence scope its row
states.

### Connect

Connect clients default to protobuf (`:proto`) and identity encoding. ProtoJSON
requires `codec: :json`; servers accept both codecs. Gzip, client GET and optional
integrations require explicit configuration. Gzip negotiation and independent
wire and decoded limits remain those in the [unary guide](unary.md#compress-with-gzip) and
[streaming guide](streaming.md).

Every unary entry below supports POST and eligible GET. GET is opt-in on the
client and restricted to methods declared `:no_side_effects`. It never enables
replay or fallback. Server routing and authentication remain application owned.
Host-neutral and Testing entries operate on encoded HTTP state without owning
a socket.

| Endpoint | RPC shapes | HTTP and security evidence | Owning evidence |
| --- | --- | --- | --- |
| Host-neutral `Server#call` | U | Host-supplied HTTP state and bounded input | Core specs, `rbs:check` API callers and installed consumers |
| Default NetHTTP client | U | H1 TCP, one connection per call and no pooling; verified TLS, and since 0.3.0 custom trust (`ca_file:`), mTLS and `http://` proxies from the environment or `proxy:`, with `CONNECT` tunnels for HTTPS. TLS and proxies are qualified in focused specs, outside the plaintext official profile | `test:conformance`, `test:interop`, `test:interop:get`, core TLS/proxy/cancellation specs and `async:package` |
| Rack middleware | U | Portable unary translation; official socket profile is H1 TCP via rackup/WEBrick. No portable TLS/mTLS qualification. Since 0.5.0, the opt-in Puma disconnect middleware's cancellation over Puma H1 TCP and TLS on Linux; a UNIX socket gets no signal | `test:conformance`, `test:interop`, `rack:test`, `rack:package` |
| Native Rails controller | U | Portable unary execution through explicit routes. No separate Rails TLS/mTLS qualification | `test:rails`, `check:package:rails`, `generation:check:rails`; no exact Rails conformance inventory |
| Testing transport | U | In process; no HTTP socket or security negotiation | `testing:test`, `testing:package`; not independent interoperability evidence |
| Async Host | U/SS/CS/bidi | H2 prior-knowledge h2c, verified TLS `h2`, mTLS | `async:interop`, `async:interop:streaming`, `async:conformance`, native specs and installed callers |
| Falcon native server | U/SS/CS on H1; U/SS/CS/bidi on H2 | H1 TCP/TLS/mTLS and H2 h2c/TLS/mTLS | `falcon:interop`, `falcon:interop:streaming`, `falcon:conformance`, `falcon:conformance:http1`, native specs and installed callers |
| Async `Transport` | U/SS/CS/bidi | H2 h2c, verified TLS `h2`, mTLS; since 0.3.0 `http://` proxies (explicit, or the environment proxy for the origin's scheme as in NetHTTP) through HTTP `CONNECT` for h2c and TLS | `async:interop`, `async:interop:streaming`, `async:conformance`, native specs including local `CONNECT` proxy specs, and installed callers |
| Async `ThreadedTransport` | Connect U/SS; gRPC U/SS | H2 h2c, verified TLS `h2`, mTLS; from any thread; since 0.3.0 `http://` proxies through `CONNECT`, as `Transport` | `async:conformance:threaded`, `async:interop` unary, `async:interop:streaming` and `async:interop:grpc` cases from plain threads, threaded specs including local `CONNECT` proxy specs, and installed generated callers |
| Async `PerCallTransport` (since 0.3.0) | Connect U/SS; gRPC U/SS | H2 h2c, verified TLS `h2`, mTLS; one connection per call to the request URL's origin, from any thread or inline in a reactor; `http://` proxies (explicit, or the environment proxy for the URL's scheme as in NetHTTP) through HTTP `CONNECT` for h2c and TLS | `async:conformance:per-call`, `async:interop` unary, `async:interop:streaming` and `async:interop:grpc` cases from plain threads and inside a reactor, per-call specs including local `CONNECT` proxy specs, and installed generated callers |
| Async `HTTP1Transport` | U/SS/CS | H1 TCP, verified TLS/mTLS; accepts only H1 ALPN or absent ALPN; since 0.3.0 `http://` proxies, with `CONNECT` for HTTPS origins and absolute-form forwarding for `http://` origins, as NetHTTP | `async:conformance:http1`, `async:interop:http1`, H1 specs including local `CONNECT` and forward proxy specs, and installed generated callers |
| Hyper `Transport` (since 0.3.0) | U/SS/CS/bidi on H2; U/SS/CS with `http2: false` | H2 h2c, verified rustls TLS `h2`, mTLS; H1 TCP/TLS; from any thread without a reactor. Streaming over a TLS connection that negotiated `http/1.1` fails before any request. Since 0.5.1, an HTTP/2 dial waits for the server's preface within `connect_timeout`, and `connection_observer:` publishes connection events | `hyper:test`, `hyper:interop` (connect-go over h2c, TLS, mTLS and H1), `hyper:package`, platform smoke jobs and installed callers |

The standalone Async Host remains strict H2. Selecting `HTTP1Transport` for a
client does not add H1 to that Host.

NetHTTP is the dependency-free client: one Connect unary call per HTTP/1.1
connection, from any thread. It verifies TLS and, since 0.3.0, takes a custom CA,
a client certificate and HTTP proxies (see
[NetHTTP TLS and proxies](unary.md#nethttp-tls-and-proxies)). It does not pool
or reuse connections; the Async transports are the pooled and HTTP/2 options.

Native clients require an application-owned Async reactor. Construction, I/O
and close run on its reactor and thread; foreign-thread cancellation only
signals that owner. The exception is `ThreadedTransport`: it drives the H2
`Transport` from one owner thread per process for callers on any thread. It
supports Connect unary (POST and GET) and server streaming, and native gRPC
unary and server streaming; stream blocks run on the caller's thread. Since
0.3.0, `PerCallTransport` supports the same shapes over one connection per
call: inline on the caller's reactor inside one, and on a short-lived owner
thread per call elsewhere. There is no ordinary-thread client or bidi
streaming in connectrpc-async; since 0.3.0, connectrpc-hyper's `Transport`
provides every shape from any thread.
The H2 `Transport` manages its own connections: shared attempts outside RPC
lifecycles, capped jittered backoff, opt-in wait-for-ready, count and request-byte
admission, rerouting only of calls that wrote nothing, replacement of a
gracefully draining GOAWAY connection within `connection_limit + max_draining`
live sockets with an optional drain timeout, and one resend of a Connect unary call
whose stream the server provably never processed. Native gRPC unary calls and
streams are never resent.
Each H1 connection has one exclusive lease through EOF and cleanup, so long
streams can occupy all leases. Native handlers do not acquire Rails callbacks
or security policy merely because Falcon also hosts a Rails fallback.

### Native gRPC

Native gRPC is an explicitly enabled protocol, separate from Connect.
Server `:auto` means Connect plus native gRPC only. Both native gRPC and
[gRPC-Web](#grpc-web) require protobuf and a status codec.

| Endpoints | RPC shapes | HTTP, codecs and compression | Owning evidence |
| --- | --- | --- | --- |
| Async Transport, Async Host, Falcon native server | U/SS/CS/bidi | H2 h2c, verified TLS and mTLS; protobuf, identity or opt-in per-message gzip; no GET | `async:conformance:grpc`, `falcon:conformance:grpc`, `async:interop:grpc`, `falcon:interop:grpc` and installed generated callers |
| Async `PerCallTransport` (since 0.3.0) | U/SS | H2 h2c, verified TLS and mTLS, one connection per call, optionally tunnelled through an `http://` proxy with `CONNECT`; protobuf, identity or opt-in per-message gzip; no GET | `async:conformance:per-call`, `async:interop:grpc` and per-call specs |
| Hyper `Transport` (since 0.3.0) | U/SS/CS/bidi | H2 h2c, verified rustls TLS and mTLS; protobuf; no GET; from any thread | `hyper:interop` against grpc-go over h2c, TLS and mTLS, including trailers-only responses, and `hyper:test` |

NetHTTP, Rack, Rails, Testing, HTTP1Transport, Falcon H1 and the hyper
transport with `http2: false` do not provide native gRPC.

### gRPC-Web

Web must be enabled explicitly and has no Ruby client mode. Every row below
uses protobuf and identity encoding only. Binary and text refer to Web's wire
representations, not different message codecs.

| Server or adapter | RPC shapes and wire formats | HTTP and security evidence | Owning evidence |
| --- | --- | --- | --- |
| Async native server | U/SS binary and text | H2 h2c/TLS; mTLS identity in focused SDK-backed specs | `async:conformance:web` for binary; `browser:verify` for browser text/binary behavior; `otel:test` for identity and ownership |
| Falcon native server | U/SS binary and text | H1 TCP/TLS and H2 h2c/TLS; mTLS identity in focused SDK-backed specs | `falcon:conformance:web`, `browser:verify`, independent binary Go control and `otel:test` |
| Rack through rackup/WEBrick | U binary/text | Portable H1 TCP evidence; no qualified TLS/mTLS profile | `rack:conformance:web` is exact binary evidence; `rack:test` covers binary/text translation |
| Native Rails controller | U binary/text | Explicit POST/OPTIONS routes and private protocol/status/CORS hooks | `browser:verify`, Rails and OTel specs; no exact Rails Web conformance ledger |
| Testing transport | Manual encoded U binary/text | In process only | `testing:test`, `rbs:package` manual encoded requests; no browser/network claim |

Official grpc-web browser clients exercise binary/text unary and incremental
**text** SS on native hosts. Binary SS wire interoperability is a separate
connect-go check. Binary XHR buffers responses, so binary SS wire support does
not promise incremental browser delivery.

The browser fixture deliberately ignores fixture TLS errors. It does not
qualify verified TLS or browser client-certificate selection; native wire and
SDK mTLS checks are separate. See the [Web guide](grpc-web.md) for explicit
CORS, Rails CSRF/origin policy and bounds. Web CS/bidi, JSON, per-message
compression and whole-body compression are outside the profile.

### Unsupported combinations

Portable adapters reject streaming before reading input or invoking handlers;
incapable clients reject it before codecs or I/O. There is no H1 bidi,
HTTP/1.0 Connect streaming, HTTP/3, implicit protocol fallback, RPC replay,
new backend, or ordinary-thread client bidi streaming outside the hyper
transport, in this contract. Faraday is outside the profile.

## What the evidence establishes

Each capability row names its evidence. These checks answer different questions:

| Evidence | What it establishes | What it does not establish |
| --- | --- | --- |
| Official conformance profiles and ledgers | Exact scheduled cases, with complete execution accounting | Exhaustive conformance for every library capability or host configuration |
| Independent Go peers | Cross-implementation behavior for the exercised calls | Coverage of unexercised protocol or configuration axes |
| Browser checks | Behavior of the pinned official browser client against the fixtures | A text axis in the official conformance runner, or verified browser TLS |
| Installed typed consumers | Packaging, signature discovery and generated caller contracts | Independent protocol interoperability |
| [Property tests](development.md#property-tests) | Agreement with an independent model, under the shared invariants, for the seeded generated cases and every corpus case not marked `pending` | Conformance; that the model is right; hard CPU, allocation or RSS bounds; upstream parsers or paths no property drives; anything from a coverage percentage |

The official runner is connectconformance 1.0.6. Its embedded reference is
distinct from the repository's [connect-go 1.21.1 peer](../interop/go.mod) and
[grpc-go 1.85.0 peer](../interop/grpc/go.mod), built with Go 1.27.3. Report
independent peers, official profiles, local specs and browser checks separately.

### Read the selected profiles narrowly

The [conformance guide](../conformance/README.md), selected YAML profiles,
`cases*.json` inventories and owning ledgers define the exact cases. Their
coverage differs by endpoint:

- `test:conformance` selects portable Connect U/GET over plaintext H1.
  `profile-native-{identity,gzip}.yaml` selects H2 Connect streaming, not native
  unary/GET. Native unary/GET evidence comes from independent peers, focused
  specs and installed callers, not that streaming ledger.
- `profile-http1-{identity,gzip}.yaml` selects Falcon Connect SS/CS.
  `profile-native-http1-client-{identity,gzip}.yaml` separately selects native H1
  client U/GET/SS/CS, including TLS/client certificates. Server and client
  inventories are not interchangeable.
- `profile-grpc-{identity,gzip}.yaml` selects H2 gRPC in all four shapes.
  `profile-web-{async,falcon,rack}.yaml` selects binary Web with host-specific
  HTTP/shape axes and no client-certificate axis. The official runner has no Web
  text axis. Rails browser/spec coverage is not a Rails conformance ledger.

`rbs:check` checks supported callers, exact negative diagnostics, source and
inventory. `rbs:package` checks normal installed signature discovery and real
generated consumers in both package composition orders. Package tasks use fresh
external GEM_HOME environments.

[CI](ci.md) assigns these tasks to scoped bundles and both Ruby lanes where
specified. Use `mise tasks` for actual task names. No passing count substitutes
for an executed profile, a ledger's complete accounting or a missing test axis.

## Application APIs, extension SPIs and internals

The owning gem's shipped `sig/` and manifest, the health gem's generated
`rbs/grpc_health_v1` bridge, the [RBS guide](rbs.md), and
[`typecheck/surface.json`](../typecheck/surface.json) define the compatibility
boundary. The inventory uses three classifications:

| Classification | Meaning for callers |
| --- | --- |
| `supported` | Application APIs covered by the patch compatibility policy |
| `spi` | Deliberate extension interfaces, covered by that policy within their documented ownership and runtime constraints |
| `internal` | Implementation details with no patch extension guarantee |

Ruby public visibility alone does not establish a compatibility promise.
RBS describes callable shapes; the protocol and package guides describe runtime
ownership and constraints.

Supported APIs include method and service declarations, core and generated
client operations, Server configuration, metadata, errors, contexts and their
`on_cancel` listeners, cancellation sources/tokens, interceptor registration
(`interceptors:`) with the `ClientUnaryCall`, `ServerUnaryCall`,
`ClientStreamCall` and `ServerStreamCall` call objects (including the
`ServerStreaming` subclasses) and `InterceptorStateError`, scoped readers/writers/duplex
endpoints, the health registry and its generated `grpc.health.v1` client, and the
optional packages' documented constructors, lifecycle and configuration
operations. Generated service factories, typed handlers and installed generated
client contracts are included. Optional protobuf, framework and generated health
message bridges remain explicit opt-ins with their documented finite coverage.

The extension SPIs cover these boundaries. Binding, cancellation and lifecycle
interfaces are shared with streaming and gRPC execution.

- Shared interfaces and unary execution: `_Binding`, `_Transport`, `_Input`, invokers,
  `_Cancellation`, and the `_ClientUnaryInterceptor`, `_ClientStreamInterceptor`,
  `_ServerUnaryInterceptor` and `_ServerStreamInterceptor` interceptor
  interfaces.
- Streaming and gRPC: `_StreamingTransport`, `_StreamExchange`, streaming I/O,
  `_GRPCTransport`, `_GRPCStreamExchange` and `_GRPCStatusCodec`.
- Server hosting and observation: native publication/output interfaces,
  including `_GRPCWebOutput` and, since 0.5.10, the optional `_AtomicOutput`,
  host lifecycle handles, subscriber/observer
  callbacks, and the host `Server#start_call` and `Server#cors_response`
  methods. Since 0.4.0 it also covers the host `Server#request_protocol` and
  `Server#rpc_for` methods ([design](design.md#rpc-lifecycle-observation)),
  `Deadline#monotonic_expiry` for transports, and the Rack framework adapter
  `transfer_response`
  ([connectrpc-rack](../gems/connectrpc-rack/README.md#framework-adapters)).
  Since 0.5.0 it also covers the `connectrpc.cancellation` Rack env key, whose
  value a host supplies and which must satisfy `_Cancellation`
  ([connectrpc-rack](../gems/connectrpc-rack/README.md#host-cancellation-token)).
  Since 0.5.1 it also covers the optional `response_started` and
  `request_ended` observer callbacks and their `Instrumentation::ResponseStart`
  and `Instrumentation::RequestEnd` records
  ([design](design.md#rpc-lifecycle-observation)).

Rails' private configuration hooks are also deliberate extension points. The
inventory classifies the Web protocol/status/CORS hooks as `supported`, and the
service/binding/handlers/limits/instrumentation/interceptors hooks and request/context/method
readers as `spi`.

Use each interface within its documented bounded reads, completion, reactor
affinity and original-processor ownership rules. An SPI does not grant access
to private objects its implementation happens to expose. Protocol, compression
and parser helpers, cancellation arbitration, interceptor continuations and
chains, private lifecycle bookkeeping, native socket/lease/session helpers and
generator implementation are internal unless explicitly classified otherwise.
Their observable supported behavior still falls under patch compatibility.

The [strict source list](../typecheck/source.rb) is finite. Consumer coverage
does not mean all optional implementation is checked.

## Deliberate policies and limitations

The [#27](https://github.com/jimeh/connectrpc-ruby/issues/27) policy review on
2026-11-17 compared each deliberate interoperability policy with connect-go
1.21.1, connect-es 2.3.0 and grpc-go 1.85.0, then classified it:

- **Promised** policies follow the
  [compatibility rules](#compatibility-and-package-versions): patch releases
  preserve them, and only a minor release with migration notes changes them.
- **Provisional** policies are kept but remain under review. Any minor release
  may change one, with release notes. A patch release may also relax a
  provisional rejection, so that it accepts peer behavior it rejects today, but
  never makes one reject more.

| Policy | Classification | Follow-up |
| --- | --- | --- |
| [Native Connect client completion](#native-client-completion) | Deadline drain promised; bound without a deadline provisional | None |
| [Native gRPC rich status](#native-grpc-rich-status) | Provisional | None |
| [Falcon Connect H1 retirement](#falcon-connect-h1-retirement) | Streaming behavior promised; unary and Web read, budgets provisional | None |
| [Server cancellation signal](#delivery-cancellation-and-metadata) | Promised on native HTTP/2 hosts and Falcon HTTP/1.1, and for Rack and Rails through a host-injected token, which Falcon's fallback and the opt-in Puma middleware supply; other Rack hosts have no disconnect signal | None |

The other entries in this section describe scope and accepted limitations, and
follow the ordinary compatibility rules.

### Native client completion

After its terminal envelope, a native Connect streaming client reads until HTTP
EOF and then requires the transport's `finish` to succeed. Extra bytes fail
with `internal`. With an RPC deadline, core adds no tail timer: the deadline
bounds the tail read and `finish`, and a peer that never sends EOF fails the
call with `deadline_exceeded`. Without one, both must complete within 30
absolute seconds of the terminal, and a stalled tail fails with
`unavailable`. Limits a transport applies to every wait remain, such as the
HTTP/1.1 transport's 1-second cleanup allowance inside `finish` and
connectrpc-hyper's native ceiling of about 115 days per wait. This is neither
a gRPC timer nor a NetHTTP unary timeout. The
[streaming guide](streaming.md#completion-policy) defines recovery and cleanup
budgets.

The deadline behavior is **promised**. connect-go 1.21.1 also drains to EOF
bounded only by its context deadline, and rejects extra data. The 30-second
bound for calls without a deadline is **provisional**. connect-go, and
connect-es 2.3.0 after a successful terminal, wait for EOF without a timer, so
a peer that never closes holds their stream indefinitely. The bound stops that, and still leaves a
correct server time to close: after a successful handler, library servers send
the terminal envelope before `processing_finished` lifecycle observation, and
their EOF waits for that observation, which can include a synchronous exporter.
Before 0.4.0 the bound was one second and applied even with a deadline;
[#102](https://github.com/jimeh/connectrpc-ruby/issues/102) relaxed it.

Two differences from the reference clients are deliberate. connect-go ignores
an uncoded read error after a complete end-stream message. This client fails
the call with the read's error, because a terminal is only a candidate until its
HTTP tail and transport cleanup succeed. That error is usually `unavailable`.
Since 0.5.4, an HTTP/2 reset there has
[its own code](../gems/connectrpc-async/README.md#connect-stream-resets). connect-es
throws a remote error as soon as it reads the end-stream message. This client
verifies the tail first, as connect-go does.

Native gRPC requires actual final H2 HEADERS and EOF, as gRPC itself does, and
has no tail timer. That requirement follows the ordinary compatibility rules.

### Native gRPC rich status

Native gRPC clients reject each of these with a safe `internal` error:
malformed or duplicate `grpc-status-details-bin`, details on an OK status, a
rich status code that differs from `grpc-status`, an invalid detail type URL,
and duplicate `grpc-status` or `grpc-message` fields. The
[gRPC guide](grpc.md) defines the full status parsing rules.

This policy is **provisional**. No reference client rejects all of these
cases. grpc-go 1.85.0 also fails a code mismatch and invalid base64 with
`internal`. It ignores details that repeat or do not parse as a
`google.rpc.Status`, keeping `grpc-status`, and accepts details on OK only when
their code is also OK. connect-go 1.21.1 fails malformed
details, but lets a rich code replace `grpc-status` and ignores details on OK.
connect-es 2.3.0 also lets the rich status replace `grpc-status`, and reports
malformed details as `data_loss`.
Strict handling never silently drops rich data. The cost is an `internal` error
where grpc-go would report the server's own code, which takes a misbehaving
server to trigger. A later release may relax it toward grpc-go.

### Falcon H1 request heads

Since 0.5.7, Falcon limits each H1 request head to 1 MiB by default over TCP
and TLS, before RPC or Rack dispatch. `http1_max_request_head_bytes:` sets the
inclusive limit on the request line and headers, including whitespace and all
CRLFs through the blank line. protocol-http1's per-line guard still applies, and
a line it rejects gets HTTP 400. Its smaller default head and field count limits
do not apply. On aggregate overflow Falcon writes an empty HTTP 431 and closes
without processing later requests. A
peer still sending may see a reset.
See the [Falcon guide](../gems/connectrpc-falcon/README.md#http1-request-head-limit).

### HTTP/2 header list limit

Since 0.5.7, the Async `Host` and Falcon advertise
`SETTINGS_MAX_HEADER_LIST_SIZE`, 64 KiB by default, on every HTTP/2
connection and enforce it while decoding each header block, whether or not
the client acknowledged it. `max_header_list_size:` sets it. Each field counts
name and value bytes plus 32. The size check runs before request field
validation. A request over the limit gets an empty HTTP 431 before RPC or
fallback dispatch. A gRPC or gRPC-Web request, a request whose kept
pseudo-header fields are incomplete or invalid, and request trailers over it
get `RST_STREAM(ENHANCE_YOUR_CALM)`. A header block fragment larger than
twice the unused part of the limit plus the whole limit fails the connection
with `GOAWAY(PROTOCOL_ERROR)`, following the CVE-2023-45288 guard in Go's
`golang.org/x/net/http2`, which adds a trailer budget; once a list is over
the limit, any later fragment does. HPACK integers over nine continuation
bytes or above 2^32-1, string literals longer than the limit before or after
Huffman decoding, blocks that end inside an integer or before a literal, and
misplaced or excess dynamic table size updates fail it with
`GOAWAY(COMPRESSION_ERROR)`. Go's `net/http`
allows about 1 MiB and grpc-go 16 MiB; the lower default bounds per-field
decoding work on the shared Ruby reactor. Raising the limit helps Connect and
fallback requests only: gRPC and gRPC-Web field blocks stay bound by core's
64 KiB gRPC field limit. See the
[Async guide](../gems/connectrpc-async/README.md#header-list-limit).

Since 0.5.10, the native HTTP/2 client transport advertises and enforces a limit
of its own, 10 MiB for each response header block, as Go's `net/http` client
does. A larger one fails its call with `resource_exhausted`; see
[Response header lists](../gems/connectrpc-async/README.md#response-header-lists).

### Falcon Connect H1 retirement

Since 0.3.0, Falcon reads the remainder of incomplete original Connect H1
server- and client-streaming input before it writes the response, as Go's
`net/http` server does:

1. Incomplete input disables connection reuse. Before writing the response
   head, Falcon reads up to 256 KiB of the unread body (`maxPostHandlerReadBytes`).
   A declared `Content-Length` remainder of 256 KiB or more is not read. A
   chunked read returns at most 64 KiB, so the last one can pass the limit by
   less than that; `net/http` stops at 256 KiB plus one byte. Each read wait is
   bounded by `request_body_timeout` and the whole read by the Connect deadline
   and, for server streams, by `request_body_deadline` (since 0.5.9, off by
   default), as `ReadTimeout` bounds it for `net/http`. A stalled, expired or
   malformed remainder still receives the response. While the read runs, Falcon
   holds the original processor's remaining output in memory, so processing
   never waits on the read.
2. A head published before any response output, such as client-stream headers
   sent before the handler reads its input, is written first, and the
   remainder is read before the first output chunk. A bidi 505 and an
   unanswered `Expect: 100-continue` request are answered without the read, as
   `net/http` leaves full-duplex and unanswered expect-continue bodies unread.
3. Original processing finishes, for any RPC outcome, and Falcon delivers the
   full response. It then half-closes raw TCP writes and waits without reading
   until **500 ms after the actual final HTTP flush** (`rstAvoidanceDelay`).
   Admission and socket ownership last through retirement and original
   processing join, and a pipelined request is never parsed or dispatched.

Since 0.3.1, a Connect unary request and rejected native gRPC-Web input get the
same read, with the same limits and bounds; the valid `grpc-timeout` bounds the
whole Web read. Without a deadline, only each read wait and the 256 KiB limit
bound the read, so drain grace and owner shutdown are the last bounds. An
unanswered `Expect: 100-continue` request is answered without it. Unlike
streaming input, and as on `net/http`, the connection stays open for the next
request when the read reaches EOF and no earlier read of the body failed.
Otherwise the response carries `Connection: close`, still reaches the client
after a stalled, expired or malformed remainder, and the connection closes after
it as in step 3. Admission ends with delivery, as before; the socket is held
through the close delay. The connection task reads a unary remainder once
processing finishes. The original Web processor reads its own, before it
releases the staged terminal and rejection head. Before 0.3.1, async-http read a
unary remainder after the reply with no byte cap, bounded only by the
connection's idle timeout. It never read a partly read chunked remainder, so the
next request on that connection waited until the idle timeout closed it. Web
cleanup had one 100 ms allowance and reset the connection when it expired.

Cooperative timers can overshoot and cannot preempt arbitrary native or
application work.

The streaming behavior is **promised**: reading the remainder before the
response head (or before the first output chunk after an early head), no reuse
after incomplete input, no pipelined dispatch on a retiring connection, and
admission and socket ownership through retirement. The unary and Web read added
in 0.3.1 is **provisional**, as are the budgets: the 256 KiB read limit and the
500 ms close delay. These follow Go's `net/http` server. Besides the chunked
overshoot above, two differences remain. Falcon never reuses a connection after
incomplete streaming input, even when the read reaches EOF, and it reads when
the client sent `Connection: close`, which `net/http` skips. Before 0.3.0 Falcon
wrote the streaming response first and discarded input for at most 100 ms
afterwards, so a client that paused its upload past the 500 ms close could fail
its late write and lose the response.

### HTTP/2 request fields

Since 0.5.7, the Async `Host` and Falcon validate decoded HTTP/2 request
fields before RPC or fallback dispatch. Invalid fields reset the stream with
`PROTOCOL_ERROR`. Names must be lowercase HTTP tokens. Values cannot contain
control bytes other than horizontal tab. As in Go's `httpguts`, ordinary
values may still start or end with a space or tab. This differs from
[RFC 9113 §8.2.1](https://www.rfc-editor.org/rfc/rfc9113#section-8.2.1).
The hosts reject `connection`, `keep-alive`, `proxy-connection`,
`transfer-encoding` and `upgrade`. Only one `te` field is allowed, with
the value `trailers` (case-insensitive).

Request pseudo-headers must precede ordinary fields and occur at most once.
Requests need a method, scheme and nonempty path, except for plain CONNECT,
which needs an authority and omits scheme and path. Both hosts reset plain
CONNECT. Falcon rejects extended CONNECT with 501. The Async `Host` keeps
its usual routing and returns 501 for extended CONNECT routed to a configured
fallback, before calling it.
Trailers must end the stream and contain no pseudo-headers. Invalid trailers
reset the stream and fail a pending body read. The handler may already have
started by then.

Opening a request on a skipped lower stream ID fails the connection with
`PROTOCOL_ERROR`. Trailers for a stream the server already refused are
decoded and discarded to keep the HPACK table in sync.

### HTTP/2 keepalive and connection age

The Async `Host` and the Falcon native HTTP/2 listener own their HTTP/2
connections and offer server keepalive PINGs, grpc-go PING enforcement and
graceful idle and age drains (`ServerKeepalive`). Rails and Rack hosts cannot:
Puma serves HTTP/1.1, and HTTP/2 to those applications is terminated by a proxy
or a third-party server that owns the connection. Configure keepalive, PING
enforcement and connection age limits there, for example Envoy's
`max_connection_duration` or nginx's `keepalive_timeout`.

Since 0.3.0, the same hosts limit streams per HTTP/2 connection
(`max_concurrent_streams`, default 100) below the host-wide `max_requests`
(default 128), refuse a stream over either limit with `REFUSED_STREAM`, and
reset a stalled request body (`request_body_timeout`, default 60 seconds) with
`CANCEL`, except for client and bidi streams. Since 0.5.9, an opt-in
`request_body_deadline` also ends a body that keeps arriving but takes too long,
with the same exception, on HTTP/2 and on Falcon's HTTP/1.1. Since 0.5.9,
`request_body_timeout` also ends a request on Falcon's HTTP/1.1 whose handler
waits that long for body bytes, except for client streams. Raise it if clients
pause for longer than that during an upload. `close(grace:)`,
managed Falcon worker stop and `drain_tls` use the same two-phase GOAWAY drain,
with debug data `graceful_stop` or `tls_rotation`, and keep serving streams
opened before its cutoff. For Rails and Rack hosts the proxy owns these limits
too, for example Envoy's HTTP/2 `max_concurrent_streams` or nginx's
`http2_max_concurrent_streams` and `client_body_timeout`.

Since 0.3.0, the same hosts stop accepting while a worker holds
`max_connections` (default 1024) connections, so new peers wait in the listen
backlog or reach a sibling Falcon worker instead of being reset, and resource
accept errors such as `EMFILE` retry with a warning and a delay capped at 1
second instead of stopping the listener. An identity that expires while
published keeps being served and is reported once as `:expired`. Some ways to
hold a slot remain by design, as in grpc-go and connect-go: idle client-streaming
and bidi calls, server-streaming and bidi responses whose peer keeps the
connection healthy but grants no flow-control credit, and a peer that grants a
little credit just within each `response_body_timeout`. Per-client connection
limits belong in a proxy. The
[Async guide](../gems/connectrpc-async/README.md#connection-capacity) owns these
policies.

Since 0.3.0, the Async hosts and HTTP/2 client transports take
`stream_receive_window` and `connection_receive_window` (default 16 MiB,
announced with a WINDOW_UPDATE right after SETTINGS). The stream window is also
the per-stream ingress bound. It starts at 64 KiB on hosts and 4 MiB on
`Transport` and `ThreadedTransport`, as in Go's net/http2 client. A stream moves
at most one stream window per round trip, so by default the stream windows
grow at run time from BDP PINGs, as grpc-go's do, up to `max_receive_window`
(default 1 MiB on hosts and 16 MiB on `Transport` and `ThreadedTransport`). The
connection window grows only when the estimate exceeds
`connection_receive_window`. With dynamic windows each stream's unread payload
is bounded by the larger of `stream_receive_window` and `max_receive_window`.
`dynamic_receive_windows: false` keeps both windows static. See
[flow-control windows](../gems/connectrpc-async/README.md#flow-control-windows)
for the memory ceilings.
For Rails and Rack hosts the proxy owns these windows, for example Envoy's
`initial_stream_window_size` and `initial_connection_window_size`.

Since 0.3.0, the Async `Host` and Falcon's native HTTP/2 listener also bound
peers that stop reading responses. A unary, client-streaming or fallback
response that waits `response_body_timeout` (default 60 seconds) for
flow-control credit is reset with `CANCEL`, like nginx's `send_timeout`. Each
HTTP/2 frame write must finish within `frame_write_timeout` (default 60
seconds), or the connection is aborted; nil turns it off. That second bound
applies to every RPC shape, and control frames queued behind a stalled write
wait for it rather than for the keepalive timeout. A write blocked on a full
send buffer finishes only after the peer drains a large part of it, about 950 KB
on Linux defaults. On Linux 4.6 and later, such a write is renewed for another
bound whenever the socket's `TCP_INFO` shows that the peer acknowledged new data
while unsent data was queued, so a peer whose TCP acknowledgements keep
advancing, however slowly, stays connected, and one that stops is aborted one to
two bounds after the later of its last progress and the write's start. On other platforms and older kernels each write keeps a fixed
deadline, which a slow peer can miss while still reading; raise
`frame_write_timeout` there for slow links. grpc-go has no flow-control wait
bound and no frame write bound, but sets `TCP_USER_TIMEOUT` to its keepalive
timeout, so the kernel fails a connection whose sent data stays unacknowledged,
or unsent behind a zero window, that long; a peer that keeps reading slowly
resets it. The Linux renewal applies the same idea, checked once per bound. Go's
`golang.org/x/net/http2` server has no credit bound either; its
`WriteByteTimeout` is off by default, and `http.Server.WriteTimeout` limits the
whole response of every stream shape, which is why streaming servers leave it
off. See [Stream
admission](../gems/connectrpc-async/README.md#stream-admission).

Since 0.5.10, both options also apply on Falcon's HTTP/1.1. A response whose
client takes no bytes for `frame_write_timeout`, or for a shorter
`response_body_timeout` unless it is a server stream, ends with a connection
reset and frees its admission slot. Progress renews the wait on Linux as above.
Raise the options if clients pause for longer while they read a response. See
[Response write timeout on
HTTP/1.1](../gems/connectrpc-falcon/README.md#response-write-timeout-on-http11).

`async:interop:keepalive` checks client keepalive, PING enforcement, BDP PINGs
and the age drain between the pinned grpc-go peer and the Async `Transport` and
`Host`. `falcon:interop:grpc` checks only the age drain through real Falcon
workers over TLS; Falcon's PING enforcement and server PINGs are covered by its
specs.

### Delivery, cancellation and metadata

Processing, delivery, cleanup and admission are independent facts. Full native
write and cleanup do not prove peer receipt or TLS close_notify. A stuck H2
frame may fail its connection and siblings during bounded cleanup. Retention and
byte limits do not bound total RSS, parser/HPACK allocation, codec work or
application CPU.

The server cancellation signal is **promised** on the native HTTP/2 hosts: the
Async `Host` and Falcon over HTTP/2. A call's Context is cancelled,
with reason `:canceled`, while its handler still runs when:

- the peer resets the stream with `RST_STREAM`, whatever its code;
- the host resets the stream abnormally, for example a stalled request body, a
  flow-control violation or a failed response write;
- the connection is lost or torn down: peer EOF or reset, a keepalive or frame
  write abort, a `too_many_pings` decision, `close(grace:)` once its grace
  expires or with `grace: 0`, and owner abort.

The signal is also **promised** on Falcon's native HTTP/1.1 path, for Connect
unary and streaming and gRPC-Web calls. A call's Context is cancelled, with
reason `:canceled`, while its handler still runs when:

- the peer's EOF arrives after the request body is complete, including a
  client half-close (`shutdown(SHUT_WR)`) and a TLS `close_notify`;
- the peer resets the connection, or its TLS session fails;
- a request body read fails because the peer reset or closed early, or, since
  0.5.9, because `request_body_timeout` or `request_body_deadline` expired;
- a response write fails on the transport or, since 0.5.10, because
  `frame_write_timeout` or `response_body_timeout` expired;
- the host stops hard: `close(grace:)` once its grace expires or with
  `grace: 0`, and owner abort.

A later request on a connection already known gone starts cancelled. A
graceful drain that finishes within its grace, normal completion and a byte
the host reads from a pipelined next request do not cancel; after that byte the
call is watched no further, as on Go's `net/http`. The host watches only once
the request body is complete, so a client-stream handler still reading its
input is not watched until it reaches EOF. A request body read to the
connection's end, as with a transfer coding other than chunked, is never
watched: the peer's EOF ends that body, and the call continues normally.

Context observes the signal before teardown resumes or stops the handler, so
`on_cancel` listeners have run and `cancelled?` is true when the handler
unwinds. On HTTP/2, a client half-close (END_STREAM), normal completion and a
graceful drain that finishes within its grace never cancel, and neither does the
`RST_STREAM(NO_ERROR)` that ends a stream after both sides finished. HTTP/1.1
has no request-level half-close, so there the transport's EOF cancels. This
follows grpc-go 1.85.0, which cancels a handler on any peer reset and when its
transport closes, and Go's `net/http`, which connect-go uses. Cancellation stays
cooperative: a reset does not stop the handler task. A handler that reaches a
commit point or `check!` after the signal finishes `canceled`, and so does a
request read that the reset fails, which is not reported to `on_error`. A
handler that retirement interrupts records its `Async::Cancel` as the error,
usually without a status code. Listeners must stay short and nonblocking. They
may now run in a host task, such as the connection reader, a request body timer,
Falcon's HTTP/1.1 disconnect watcher or connection task, or a connection's or
the host's cleanup task, so a listener that calls a blocking host API, such as
`close`, breaks that rule.

`ConnectRPC::Rack`, and so Rails, cancels Context through the token a host
injects as `env["connectrpc.cancellation"]`. Falcon's Rack fallback and, since
0.5.0, the opt-in `ConnectRPC::Rack::PumaDisconnect` middleware for Puma 8.1 or
a later 8.x release are the bundled hooks. In Falcon's fallback, on HTTP/1.1 a
failed interim (100 or 103) write while the app runs, a hard stop and a
connection already known gone cancel the token, as on the native path. Its
watcher starts once a listener registers on the token from the request's own
thread and the request body is complete, which core does for every call that
builds a Context, and then follows the native watcher's rules. Reading
the end of the body on another thread does not start it by itself.
A failed `rack.input` read keeps its outcome. On HTTP/2 it injects the request
stream's own token, so the HTTP/2 rules above apply, including a
reset during a `rack.input` read. Core stops observing the token when the call
commits, and the HTTP/1.1 watcher stops when the fallback app returns. Under
Puma, the middleware polls Puma's `puma.connection_closed?` predicate every
`interval:` seconds (default 0.1) on one thread per process for each request
whose token has a listener, and cancels the token when the TCP connection has
closed, half-closed or reset; listeners may then run on that thread. It stops
polling the request before it returns to Puma. The predicate sees TCP state
only, so a UNIX socket, a platform without `Socket::TCP_INFO` and a TLS
`close_notify` without a FIN get no signal, and a FIN after pipelined data
cancels. Puma skips the response to a client that closed or half-closed. A Rack
or Rails host without a hook has no peer disconnect signal: EOF, disconnect and
host shutdown do not cancel Context, and a handler whose peer has gone keeps
running until it finishes or its deadline expires. Such a host writes the
response only after the application returns, so not even a failed write
reaches a running handler; deadlines are the bound there.

A Rack fallback over HTTP/2, on Falcon or through protocol-rack behind the Async
`Host`'s `fallback:`, runs its `rack.response_finished` callbacks once the
stream has written the frame that ends the response (END_STREAM), with no
error. When the stream does not write it, the callbacks get an error. A peer
reset or connection loss before the response's HEADERS are written, before the
body starts, or after the last body chunk and before END_STREAM passes the error
that closed the stream. A reset while the body is being written passes the
output task's cancellation. `ConnectRPC::Rack` then finishes the call with
delivery `aborted`, as a native route's delivery would. Some responses still
report a clean completion, because the callbacks run before the stream's
outcome is known. On both hosts, protocol-rack's response conversion closes the
body of a response to a HEAD request, or of one with status 204, 205 or 304,
before the HEADERS are written. Behind the Async `Host`, it also runs the
callbacks during conversion for a nil body. Connect responses never use those
statuses and Connect calls never use HEAD, so for `ConnectRPC::Rack` these
cases affect only a HEAD request to an RPC path, which gets an error response.

Rack env normalization loses the distinction between underscore and hyphen
request metadata names. NetHTTP and rackup/WEBrick also coalesce some repeated
fields. Native metadata acceptance is not narrowed to compensate.

On a native HTTP/2 host and on Falcon HTTP/1.1, any peer reset, connection loss
or retirement cancels a health Watch stream's Context and releases its watcher
at once; on Falcon HTTP/1.1 that includes the peer's EOF. Once Falcon reads a
byte of a pipelined next request on the Watch's connection, it watches the Watch
no further, as on Go's `net/http`, and the Watch keeps its watcher until its
next send attempt fails, connection retirement or `shutdown`. Changes that
coalesce back to the status it last sent cause no send; `max_watchers` bounds
that cost.
See the [health guide](../gems/connectrpc-health/README.md#watch-streams-the-server-cannot-see-end).

OTel never records the convention's `rpc.method_original` attribute for unknown
methods: a server call carries no request path, and the adapter does not derive
the attribute from the `url_path` that client calls carry. This is a documented
limitation, not full semantic-convention compliance. SDK/exporter ownership and
blocking remain application responsibilities.

## Adoption

Release 0.4.0 adopts this profile. The audit, lifecycle and policy-review gates
below closed first. Qualification then ran the CI, installed-caller and
protocol gates this guide declares, as listed below, and the 0.4.0 release notes
and [upgrade notes](upgrading.md#040) record the adoption. Any 1.x release
would come later, after the contract has proven stable for some time.

### Qualification

Commit `825358c` on `main` was qualified on 2026-12-06:

- A manually dispatched [CI run](https://github.com/jimeh/connectrpc-ruby/actions/runs/47679589903)
  selected and passed every job in the [CI workflow](../.github/workflows/ci.yml).
  These include the official conformance profiles, the independent Go peer
  interop for core, Async, Falcon, health and connectrpc-hyper, the browser
  gRPC-Web fixture, every package's specs and installed-package checks, the RBS
  consumers, the Rails 8.1 lane, the lowest-allowed dependency lanes, and every
  connectrpc-hyper platform build and smoke job.
- A [lifecycle campaign run](https://github.com/jimeh/connectrpc-ruby/actions/runs/47679593197)
  passed all four lanes: Async and Falcon on both MRI versions.

Before the 0.4.0 release PR merges, its own head is qualified again with the
same gates: a manually dispatched CI run, because pull request CI runs only the
jobs its diff selects, and a lifecycle campaign run. Those run links are
recorded on the release PR. Merging that PR remains the separate release
decision.

### Closed gates

- **Audit.** [#26](https://github.com/jimeh/connectrpc-ruby/issues/26) closed
  on 2026-11-16 with a final disposition for every finding. L12, the Rack
  metadata-name limitation, is an accepted residual limitation, disclosed
  [above](#delivery-cancellation-and-metadata) and in the
  [Rack guide](../gems/connectrpc-rack/README.md). Every other finding is
  resolved, as listed under [audit dispositions](#audit-dispositions).
- **Lifecycle validation.**
  [#99](https://github.com/jimeh/connectrpc-ruby/pull/99), merged as `1cb5647`,
  delivered [#34](https://github.com/jimeh/connectrpc-ruby/issues/34): a
  non-gating campaign that repeats connection churn, GOAWAY, cancellation,
  slow and failing peers, TLS rotation, keepalive and shutdown across the native
  clients and hosts, and requires every owned resource to retire. It found no
  library defects. The [`soak.yml`](../.github/workflows/soak.yml) run on
  `1cb5647` on 2026-11-17 passed all four lanes: Async and Falcon on both MRI
  versions. [CI](ci.md#lifecycle-campaign) describes the nightly schedule.
- **Policy review.** Completed on 2026-11-17 and recorded under
  [deliberate policies](#deliberate-policies-and-limitations). Its follow-ups,
  [#102](https://github.com/jimeh/connectrpc-ruby/issues/102) and
  [#103](https://github.com/jimeh/connectrpc-ruby/issues/103), change only
  provisional policies and did not gate adoption.

### Audit dispositions

Each entry keeps its #26 audit ID. #48 repaired a separate lifecycle finding
reported during #44.

- #39 resolved H1/M2 and the core part of M1; #40 resolved L17's archive modes.
- [#47](https://github.com/jimeh/connectrpc-ruby/pull/47), merged as `073f95a`,
  resolved M3. Falcon fallback caching defaults to `cache: false`, with explicit
  opt-in through `ConnectRPC::Falcon::Server.new` or `server_options`. Native RPC
  stays outside fallback cache middleware. The [Falcon guide](../gems/connectrpc-falcon/README.md#rack-fallback-caching)
  retains the opt-in cache semantics and application responsibilities.
- [#50](https://github.com/jimeh/connectrpc-ruby/pull/50), merged as `95ecf9f`,
  resolved M4. Each Async Host listener retried named transient accept errors
  with bounded backoff, and the sixth consecutive retried failure or any other
  listener error stopped the Host. Since 0.3.0
  ([#117](https://github.com/jimeh/connectrpc-ruby/issues/117)), resource
  errors retry indefinitely with a delay capped at 1 second, `ECONNABORTED` and
  `EINTR` retry at once, and Falcon's native listener follows the same policy.
  Any other listener error still stops the Host, and `Host#wait` raises the
  original cause after cleanup. The
  [Async guide](../gems/connectrpc-async/README.md#accept-errors) owns the
  retried errors, delays and lifecycle semantics. This repair does not explain
  historical H2 client failures.
- [#48](https://github.com/jimeh/connectrpc-ruby/pull/48), merged as `63b70f4`,
  repaired custom observer detach unwind. Every successful attachment receives
  one reverse-order detach attempt even when another detach raises a fatal
  exception or throws. [Design](design.md#rpc-lifecycle-observation) keeps the
  observer's own exception-safety obligations.
- [#61](https://github.com/jimeh/connectrpc-ruby/pull/61) resolves L4 and L7. A
  gRPC client stops reading a rejected-media response body at the first byte
  past 262,144 bytes, and a surplus unary request envelope fails before its
  payload is read or decoded, as the [gRPC guide](grpc.md) describes.
- [#79](https://github.com/jimeh/connectrpc-ruby/pull/79) resolves L13-L16.
  L13: the generator reserves the stdlib top-level roots the core runtime loads,
  such as `URI`, `Zlib`, `Net` and `OpenSSL`. Roots outside that closure, such
  as optional gem roots (`Async`, `Sentry`) or `Bundler`, stay unreserved, so
  generated modules may still share or replace them. L14: an unmatched native
  or Web conformance selector fails before the runner starts. L15: the backend
  gRPC interop tasks run the peer generation check through their own bundle
  and no longer reach root `setup`. L16: gemspec manifests no longer depend on
  the working directory, and a direct `gem build` from the wrong directory now
  fails instead of packaging another package's files.
- [#81](https://github.com/jimeh/connectrpc-ruby/pull/81) resolves L8, L9 and
  L11. Server outcomes record request metadata when processing begins, every
  server Context keeps mutable request metadata, and OTel uppercases only gRPC
  and gRPC-Web status codes in `error.type`, as
  [design](design.md#rpc-lifecycle-observation) and the
  [OTel guide](../gems/connectrpc-otel/README.md) describe.
- [#84](https://github.com/jimeh/connectrpc-ruby/pull/84) resolves L1, L2,
  L3, L5 and L6. Errors that core normalizes from a rescued exception carry no
  `cause`; lifecycle observers receive the original (L1). Transports receive a
  read-only `CallCancellation::View` without completion methods (L2). A
  binding exception other than `CodecError` reaches the client caller unchanged
  (L3). Core calls a stream exchange's `close_send` at most once (L5). A nil
  server response is `internal` on every protocol (L6). The
  [design](design.md) and [streaming guide](streaming.md#custom-transport-spi)
  own these contracts.
- [#96](https://github.com/jimeh/connectrpc-ruby/pull/96) resolves L10
  and the host part of M1. L10: when an Async HTTP/2 unary call is cancelled,
  reaches its deadline or has its task stopped while its upload waits for
  flow-control credit, the client now resets the stream with
  `RST_STREAM(CANCEL)` instead of the pinned async-http's `INTERNAL_ERROR`.
  Native servers then treated only a peer `CANCEL` as explicit cancellation;
  [#103](https://github.com/jimeh/connectrpc-ruby/issues/103) later widened
  that signal. A stream
  upload cancelled while it waits for credit takes the same path. Servers send
  no cancellation reset: handler cancellation is an ordinary `canceled`
  response, and a client reset or lost connection closes the stream without
  another frame. M1: the Async and Falcon hosts pass each exchange, publication,
  rejected Web input and Rack completion the exception from its own unwind
  instead of reading `$ERROR_INFO`. Before the change, only async-http's
  HTTP/1 malformed-request response reached a host site with an unrelated
  exception, and no RPC exchange was live there. The Falcon Rack completion
  body still reads `$ERROR_INFO` on an argless close, because protocol-rack
  closes a rejected Rack response from its own rescue clause without passing
  the exception.
- L12 is the accepted Rack adapter limitation described above.
  [#46](https://github.com/jimeh/connectrpc-ruby/pull/46), merged as `805bb80`,
  resolved L18's documentation drift.

Release automation ([#36](https://github.com/jimeh/connectrpc-ruby/issues/36))
is described in [releasing](releasing.md).
