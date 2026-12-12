# Performance and memory baselines

Status: plan, tracked in
[#35](https://github.com/jimeh/connectrpc-ruby/issues/35). Jim settled the open
questions on 2026-12-12, each as recommended (see
[Settled questions](#settled-questions)). Base: `167e1f6`. Branch:
`docs/benchmarks-plan`. This PR adds no library, benchmark or spec code; each
phase below ships as its own PR. File and line references are to `167e1f6`
unless they name another revision. Upstream references are connect-go v1.21.1
and grpc-go v1.85.0, the versions the repository's Go peers pin
(`interop/go.mod:6`, `interop/grpc/go.mod:7`), and Go 1.27.3
(`interop/go.mod:3`).

## Objective

Measure the supported hosts and transports on representative RPC workloads, so
that performance and memory decisions rest on recorded evidence rather than on
assumptions about fibers, threads or native code. Every run records the
environment it ran in and keeps its raw results, and a run on the same machine
can be repeated from one command.

The first decisions the measurements serve are the ones the project already
faces: whether connectrpc-hyper's `Transport` or connectrpc-async's
`ThreadedTransport` should be the recommended client for ordinary threads
([#21](https://github.com/jimeh/connectrpc-ruby/issues/21) names that
comparison under #35), whether `ThreadedTransport` needs client and bidi
streaming (closed as not planned in
[#71](https://github.com/jimeh/connectrpc-ruby/issues/71) unless #35 shows a
need), and what Falcon's HTTP/1.1 disconnect watcher still costs after
[#279](https://github.com/jimeh/connectrpc-ruby/pull/279).

As #35 requires, the plan invents no performance targets, claims no universal
speedups and gives no hard memory guarantees. Regression budgets come only from
observed variation, and none gates anything in this plan. It selects no new
backend and no codec offloading model.

## Verified facts

### What is measured

Hosts, from the protocol and host matrix (`docs/support.md:164-175`,
`:216-218`, `:231-234`):

- Rack middleware (portable unary) and the native Rails controller (portable
  unary), with Connect, and gRPC-Web unary binary and text
  (`docs/support.md:166-167`, `:233-234`).
- The Async `Host`: Connect and native gRPC in all four shapes over strict
  HTTP/2 (h2c, TLS, mTLS), and gRPC-Web unary and server streaming
  (`docs/support.md:169`, `:177-178`, `:216`, `:231`).
- The Falcon native server: Connect unary, server and client streaming over
  HTTP/1.1, all four shapes over HTTP/2, native gRPC over HTTP/2, and gRPC-Web
  unary and server streaming over both (`docs/support.md:170`, `:216`, `:232`).

Clients:

- `ConnectRPC::Transports::NetHTTP`: Connect unary only, one HTTP/1.1
  connection per call, no pooling or reuse, from any thread
  (`docs/support.md:165`, `:180-184`).
- The Async `Transport`: all four shapes over HTTP/2, inside an
  application-owned reactor (`docs/support.md:171`, `:186-188`). It defaults to
  `connection_limit: 1` and `max_requests: 128`
  (`gems/connectrpc-async/lib/connectrpc/async/transport.rb:14-17`).
- `ThreadedTransport`: Connect unary and server streaming, and native gRPC
  unary and server streaming, from any thread, through one owner thread per
  process (`docs/support.md:172`, `:188-191`), with the same connection
  defaults (`gems/connectrpc-async/lib/connectrpc/async/threaded_transport.rb:295-298`).
- `PerCallTransport`: the same shapes over one connection per call, inline in
  a reactor or on a short-lived owner thread per call elsewhere
  (`docs/support.md:173`, `:192-194`).
- `HTTP1Transport`: Connect unary, server and client streaming over HTTP/1.1,
  in a reactor, `connection_limit: 4` by default (`docs/support.md:174`,
  `gems/connectrpc-async/lib/connectrpc/async/http1_transport.rb:14`).
- The hyper `Transport`: all four shapes and native gRPC over HTTP/2 from any
  thread, and Connect unary, server and client streaming with `http2: false`
  (`docs/support.md:175`, `:218`). `connections: :pooled` (the default) shares
  one admitting connection per origin and `:per_call` opens one per call
  (`gems/connectrpc-hyper/README.md:80`,
  `gems/connectrpc-hyper/lib/connectrpc/hyper/transport.rb:30`). Its waits
  release the GVL (`gems/connectrpc-hyper/README.md:456`).

Bounds that limit payload sizes: the default request and response limit is
4 MiB (`lib/connectrpc/protocol.rb:20`, `lib/connectrpc/server.rb:11-12`).
There is no total allocation or hard CPU guarantee
(`docs/design.md:201-207`). A binding owns message encoding and decoding
through `encode` and `decode` (`docs/design.md:42-43`).

### How this repository has measured before

- `mise run falcon:bench:http1` (`mise.toml:474-477`) runs
  `gems/connectrpc-falcon/scripts/http1_benchmark.rb`. A Connect unary echo is
  served by one in-process Falcon server in a child process, and the parent
  sends sequential requests over persistent connections, one client thread per
  connection, after an untimed warm-up on the same connections. It reports
  the median of several runs (`http1_benchmark.rb:3-9`, `:125-145`). It can
  route the echo through the Rack fallback (`:56-63`) and pin each process
  with `taskset` (`:15-18`, `:108-116`). The client is hand-written HTTP/1.1
  over a raw socket that fails on anything but a 200 (`:83-106`). It records
  the Ruby version but not the machine, the dependencies or YJIT (`:122-124`).
- [#273](https://github.com/jimeh/connectrpc-ruby/pull/273) used that method
  before the task existed: 20,000 sequential requests per run, five runs after
  a warm-up, the median reported. It measured about 20% lower Falcon HTTP/1.1
  unary keep-alive throughput with the new disconnect watcher, and located most
  of it in the per-request watcher task by disabling watcher creation.
- [#279](https://github.com/jimeh/connectrpc-ruby/pull/279) added the task. It
  pinned server and client to separate CPUs, alternated the two revisions over
  three rounds of five runs, and reported every round's median. It attributed
  cost by patching the server process to disable or stub one part at a time:
  about 48 µs per request for the watcher, and about 9 µs for core's handling
  of a host cancellation token, shared with HTTP/2 and left alone. It warned
  that the machine ran slower than for an earlier table, so results compare
  only within one table. `docs/plans/http1-disconnect.md:426-430` quotes an
  earlier run of the same method (3,133 to 3,419 requests per second on one
  connection), not #279's final rounds.
- `mise run async:bench:windows` (`mise.toml:283-286`) times HTTP/2 bodies
  through a local added-latency proxy to compare receive windows, as a median
  of runs, and is non-gating (`gems/connectrpc-async/scripts/window_benchmark.rb:1-19`).
  The Async README's flow-control table came from it
  (`gems/connectrpc-async/README.md:2151`).
- The `ThreadedTransport` plan's spike measured throughput and p50/p99 of a
  64-byte echo, and serial call latency while four other threads ran Ruby
  code. It called its numbers "indicative, not baselines; #35 owns performance
  baselines" (`docs/plans/threaded-transport.md:73-79`, `:115-133`). Under four
  CPU-bound threads the serial p50 rose from about 0.9 ms to about 1.2 s,
  because MRI hands the GVL to a thread waking from I/O only after the running
  thread's 100 ms time slice (`gems/connectrpc-async/README.md:1433-1437`).

Each package launcher runs a named script under its own bundle, for example
`http1_benchmark` and `exec` for Falcon
(`gems/connectrpc-falcon/scripts/run.rb:41-44`) and `window_benchmark` for
Async (`gems/connectrpc-async/scripts/run.rb:41-46`).

### Load, soak and fuzz tooling

- The lifecycle campaign (`mise.toml:1228-1243`) is non-gating and exercised
  on Linux. It reads RSS from `/proc` and reports it as missing where `/proc`
  is absent (`docs/development.md:1286-1301`,
  `gems/connectrpc-async/soak/support/baseline.rb:66-71`). It reports RSS and
  GC live slots and never asserts them (`docs/development.md:1326-1327`). Its
  environment record holds the revision, `RUBY_DESCRIPTION`, OpenSSL versions,
  the platform, every loaded gem's version, the seed and the run settings
  (`gems/connectrpc-async/soak/support/report.rb:32-38`), written as JSON lines
  that a supervisor renders into `summary.md` (`docs/development.md:1341-1350`).
- `soak.yml` runs it nightly and on dispatch only, on `ubuntu-24.04`, and
  uploads the report whatever the outcome (`.github/workflows/soak.yml:7-10`,
  `:34-43`, `docs/ci.md:222-240`). Scheduled workflows report failures through
  one alert issue each (`docs/ci.md:281-296`).
- `scripts/fuzz_campaign.rb` supervises a worker in its own process group with
  a stall deadline and a run deadline, and renders a report that names the case
  that was running (`scripts/fuzz_campaign.rb:9-22`, `:30-43`).
- `docs/ci.md:456-472` warns that hosted runner hardware allocation can
  differ and that local probes do not establish a hosted speedup.

### Go peers and schema

- `interop/` pins connect-go v1.21.1 and `interop/grpc/` pins grpc-go v1.85.0,
  both on Go 1.27.3 (`interop/go.mod:3-6`, `interop/grpc/go.mod:3-7`).
  `mise run setup:interop` installs the toolchain and downloads the `interop/`
  module's checksum-locked dependencies into `vendor/interop/mod`
  (`mise.toml:131-136`).
- The core `interop` CI job installs Go and runs `test:interop`
  (`.github/workflows/ci.yml:221`, `:237-238`); `CIScope::JOBS` maps it to the
  core package (`scripts/ci_scope.rb:27`). The hyper peer module builds only in
  the hyper jobs, through `hyper:peer`.
- `interop/grpc/proto/peer.proto:8-13` defines `Peer` with `Unary`,
  `ServerStream`, `ClientStream` and `Bidi` on a `Message` that carries a
  `bytes payload` (`:4-7`). Its Go code is in `interop/grpc/gen/` and its Ruby
  Connect glue in `interop/grpc/ruby/peer_connect.rb`, both from
  `grpc:generation:build`. The connectrpc-hyper peer module already reuses
  that schema through the `interop/grpc` module
  (`gems/connectrpc-hyper/interop/go.mod:5-9`).

### Hosts for Rack and Rails

Puma 8.x is a development dependency of the Rack and Rails bundles for the
disconnect middleware (`gems/connectrpc-rack/Gemfile:11-13`,
`gems/connectrpc-on-rails/Gemfile:14-16`). The support profile says Puma is not
otherwise a qualified Rack host; the portable socket profile is
rackup/WEBrick (`docs/support.md:77-78`, `:166`).

### CI scoping

`scripts/ci_scope.rb` selects every job for a path outside its rules and
outside `gems/` (`scripts/ci_scope.rb:73-85`, `:167-176`, `:209-211`), so a new
top-level directory needs its own `PATH_RULES` entry, as `browser/` has
(`:83`).

### Client connection behaviour

- `HTTP1Transport` gives each connection one exclusive lease through EOF and
  cleanup; operations waiting for a lease count toward `max_requests`, and
  with the defaults four long streams occupy every slot
  (`gems/connectrpc-async/README.md:1527-1531`).
- A hyper call inside an Async reactor blocks the reactor thread and every
  sibling task until it finishes, unless Ruby 4.0's worker pool offloads it
  (`gems/connectrpc-hyper/README.md:470-474`).
- Go's `net/http` keeps at most `DefaultMaxIdleConnsPerHost = 2` idle
  connections per host unless `MaxIdleConnsPerHost` is set
  ([transport.go](https://github.com/golang/go/blob/go1.27.3/src/net/http/transport.go#L62)),
  and `httptrace.GotConnInfo.Reused` reports whether a request reused a
  connection
  ([trace.go](https://github.com/golang/go/blob/go1.27.3/src/net/http/httptrace/trace.go#L297)).
  On the server side, `http.Server.ConnState` reports each accepted
  connection as `StateNew`
  ([server.go](https://github.com/golang/go/blob/go1.27.3/src/net/http/server.go#L3148),
  [`StateNew`](https://github.com/golang/go/blob/go1.27.3/src/net/http/server.go#L3369)).

### Upstream load tools

- wrk2 produces "a constant throughput load" and measures latency "from the
  time the transmission _should_ have occurred", which avoids coordinated
  omission ([wrk2 README](https://github.com/giltene/wrk2#a-note-about-wrk2s-latency-measurement-technique)).
  It documents HTTP/1.1 only.
- ghz load-tests gRPC only, with a constant rate (`--rps`), a worker count
  (`-c`) and streaming options ([ghz options](https://ghz.sh/docs/options)).
- h2load speaks HTTP/2, HTTP/1.1 (`--h1`) and HTTP/3, has a per-client
  `--rps`, `--duration` and `--warm-up-time`, and reports median, p95 and p99
  ([h2load(1)](https://nghttp2.org/documentation/h2load.1.html)). It sends
  fixed request bodies and does not interpret gRPC or Connect status.
- vegeta attacks at a constant rate, supports HTTP/2 and h2c, and reports
  percentiles and HDR histogram output
  ([vegeta README](https://github.com/tsenart/vegeta)).

None of them speaks the Connect protocol's streaming envelopes or gRPC-Web, so
none can drive every scenario below.

### Runtime facts

- `GC.stat` documents `count`, `time` (milliseconds), `minor_gc_count`,
  `major_gc_count`, `total_allocated_objects` and `heap_live_slots`
  ([Ruby 3.4 `GC.stat`](https://docs.ruby-lang.org/en/3.4/GC.html#method-c-stat)).
- `RubyVM::YJIT.enabled?` reports whether YJIT is on; the module may be absent
  on unsupported platforms
  ([Ruby 3.4 `RubyVM::YJIT`](https://docs.ruby-lang.org/en/3.4/RubyVM/YJIT.html)).
- Go's default `GOMAXPROCS` comes from the logical CPU count, the process's
  CPU affinity mask and, on Linux, its cgroup CPU limit
  ([runtime](https://pkg.go.dev/runtime#GOMAXPROCS),
  [Go 1.25](https://go.dev/doc/go1.25#runtime)).
- `VmHWM` in `/proc/<pid>/status` is the peak resident set size
  ([proc_pid_status(5)](https://man7.org/linux/man-pages/man5/proc_pid_status.5.html)),
  and writing `5` to `/proc/<pid>/clear_refs` resets that peak to the current
  RSS, since Linux 4.0
  ([proc_pid_clear_refs(5)](https://man7.org/linux/man-pages/man5/proc_pid_clear_refs.5.html)).

## Decisions

Terms used below: a **scenario** is a workload (shape, protocol, payload,
concurrency, connection state). A **variant** is the host or client under
test with its options. A **run** is one timed window after a warm-up. A
**round** runs every compared variant once, in a seeded random order. A
**group** is the set of variants one comparison covers, such as hyper
`:pooled` and `ThreadedTransport` on one scenario.

### D1. Scenarios, ranked by the decisions they serve

| Rank | Scenarios | Variants and calling model | Decision served |
| --- | --- | --- | --- |
| 1 | Plain-thread clients: Connect and native gRPC unary, warm and cold, with and without CPU-bound background threads | One Ruby thread per call: hyper `:pooled`, `ThreadedTransport`; cold: hyper `:per_call`, `PerCallTransport` (on its owner thread), `NetHTTP` (Connect only) | hyper or `ThreadedTransport` for ordinary threads; one-off calls |
| 2 | Native hosts: Connect and gRPC unary | Falcon HTTP/1.1 (Connect only), Falcon HTTP/2, Async `Host`, and Falcon's Rack fallback over HTTP/1.1 | Falcon HTTP/1.1 watcher and token cost; HTTP/1.1 or HTTP/2 guidance |
| 3 | Server streaming, both roles | Rank 1 clients that support it; rank 2 hosts | Streaming from threads; host streaming cost |
| 4 | Portable hosts: Connect unary and gRPC-Web unary | Rack and Rails on Puma; native Falcon as reference | Cost of the Rack and Rails paths against native |
| 5 | Reactor and HTTP/1.1 clients, and client and bidi streaming | One fiber per call in one reactor: Async `Transport`, `HTTP1Transport`. One thread per call: hyper with `http2: false`. Client and bidi streams: hyper from threads, Async `Transport` from fibers; Async `Host` and Falcon HTTP/2 serving them | Whether #71 should reopen; fiber application guidance |
| 6 | gRPC-Web server streaming, binary | Async `Host`, Falcon HTTP/1.1 and HTTP/2 | Browser-facing hosts |
| 7 | Resource scenarios: idle connections, sustained streams | Every host; pooled clients | Memory per connection and per stream |

Rank 1 comes first because it is the open recommendation in #21 and its
variants exist on every supported Ruby. Rank 2 follows because the watcher
cost is the one measured regression this repository has accepted; phase 1
already measures that cost with one rank 2 group, Falcon HTTP/1.1 Connect
unary with and without the watcher, so both decisions have evidence from the
first phase. Ranks 3 to 7
add shapes and hosts in order of how many users they reach. A hyper variant
never runs inside a reactor, because a call there blocks every sibling fiber
(`gems/connectrpc-hyper/README.md:470-474`).

Parameters for every scenario, recorded with each run:

- **Protocols.** Connect with protobuf for every scenario; native gRPC where
  both sides support it; gRPC-Web binary in ranks 4 and 6, against hosts only,
  since Ruby has no gRPC-Web client (`docs/support.md:225`). ProtoJSON and
  gzip appear only as component measurements (D4), because they change the
  codec cost and not the transport path.
- **Payloads.** 16 bytes, 1 KiB and 64 KiB of `payload` in every unary
  scenario, and 1 MiB as a transfer variant at concurrency 1 and 8 only,
  below the 4 MiB default limit and the Async transports' request-byte budget
  (see Concurrency).
  16 bytes measures per-call overhead, 1 KiB a typical message, and 64 KiB
  spans several 16 KiB streaming frame reads
  (`lib/connectrpc/streaming/framing.rb:9`,
  `lib/connectrpc/streaming/framing_io.rb:51-58`). Streams send 1,000
  messages of 16 bytes and 1 KiB, and 100 of 64 KiB. Each payload is a fixed
  pattern per size, generated before the warm-up, with the call and message
  index in a fixed-size header, so the checker in D2 verifies content as well
  as length without allocating inside the window.
- **Concurrency.** 1, 8 and 64 calls offered at once. Offered calls are not
  always active on the wire, so each run also records admitted calls and
  active connections and streams (D3):
  - For an HTTP/1.1 host, the Go driver opens one connection per concurrent
    call.
  - The Async `Transport` and `ThreadedTransport` admit up to
    `max_requests: 128` calls by default, and at most 16 MiB of pending
    request bytes (`gems/connectrpc-async/lib/connectrpc/async/connection_policy.rb:42`);
    a call past either budget is rejected
    (`gems/connectrpc-async/lib/connectrpc/async/threaded_transport.rb:142`).
    The default cells stay inside both: 64 calls of at most 64 KiB, and 1 MiB
    only at concurrency 8 or less. A run records any rejection as an admission
    result and fails its validity check, so a rejection never reads as
    latency.
  - hyper has no admission budget (`gems/connectrpc-hyper/README.md:307-310`);
    its `:pooled` connection multiplexes calls up to the peer's
    `SETTINGS_MAX_CONCURRENT_STREAMS` (`gems/connectrpc-hyper/README.md:134-136`).
    The Go server's limit is recorded, and the Async `Host` allows 100 streams
    by default (`gems/connectrpc-async/lib/connectrpc/async/host.rb:44`), so
    64 calls fit on one connection.
  - `HTTP1Transport` at its defaults has four leases, so at 8 and 64 the extra
    calls wait for a lease and the run measures that queueing. A tuned variant
    with `connection_limit` equal to the concurrency measures the transport
    without it.
  - `NetHTTP`, hyper `:per_call` and `PerCallTransport` open one connection per
    call.
- **Connections.** Plaintext means h2c for an HTTP/2 variant and cleartext
  HTTP/1.1 for an HTTP/1.1 variant (`NetHTTP`, Falcon HTTP/1.1,
  `HTTP1Transport`, hyper with `http2: false`). Three connection states, each
  measured in plaintext and over TLS:
  - *process-first use*: one run is 20 fresh client processes, each timing
    only its first call, with no warm-up. It includes runtime start (hyper's native
    runtime, `ThreadedTransport`'s owner thread). The run reports the minimum,
    median and maximum of the 20 first calls and no throughput.
  - *fresh connection*: calls in a process that has already made calls,
    each on a new connection. The per-call variants (hyper `:per_call`,
    `PerCallTransport`, `NetHTTP`) are always in this state after warm-up.
    The connection count (D3) must equal the call count.
  - *reused connection*: the pooled variants (hyper `:pooled`,
    `ThreadedTransport`, and the Async transports in rank 5) after warm-up,
    which reuse connections opened during it.

  TLS uses locally generated certificates as the interop specs do; mTLS is
  out of scope (D9). Warm runs use plaintext for every cell and add TLS for
  the 1 KiB cells.
- **Defaults.** Variants run with their documented defaults. A tuned variant
  is named as its own variant and never replaces the default.
- **Ruby and YJIT.** Every scenario runs on Ruby 3.4.12 and 4.0.9, the
  qualified versions (`docs/support.md:65-66`), with YJIT off. Phase baselines
  also run a subset with YJIT on as a separate variant: 1 KiB, closed loop,
  concurrency 1 and 8. Rails 8.1's defaults enable YJIT outside development
  and test
  ([`config.yjit`](https://guides.rubyonrails.org/configuring.html#config-yjit)),
  and the result can differ by path. Results with different Rubies or YJIT
  states never merge.
- **CPU contention.** Rank 1 repeats the warm 16-byte, concurrency 1 and 8
  Connect scenarios with four CPU-bound Ruby threads in the client process,
  the spike's method (`docs/plans/threaded-transport.md:115-133`), both at the
  default time slice and with `RUBY_THREAD_TIMESLICE=10`. These runs report
  throughput and latency only (D3).
- **Rack and Rails host.** Puma 8.x in single mode, one process, with its
  thread count set to the scenario's concurrency and recorded. Summaries label
  it as an unqualified host (`docs/support.md:78`).
- **Run time.** Phase 1's rank 1 matrix per round, for 2 pooled variants and
  2 protocols unless stated:
  - warm closed loop in plaintext: 3 payloads at 3 concurrencies plus 1 MiB at
    2, so 44 runs;
  - warm closed loop over TLS, 1 KiB at 3 concurrencies: 12 runs;
  - open loop, 1 KiB in plaintext at 3 rates: 12 runs;
  - CPU contention, Connect only, 2 concurrencies and 2 time slices: 8 runs;
  - process-first use, 9 variant and protocol pairs (`NetHTTP` is Connect
    only) in plaintext and TLS: 18 runs;
  - fresh connection, 5 per-call variant and protocol pairs in plaintext and
    TLS at concurrency 1 and 8: 20 runs.

  That is 114 runs per round. Each closed-loop group also runs the matched
  control (D5): 22 warm plaintext groups, 6 TLS groups and 8 fresh-connection
  groups add 36, for 150 runs per round. At about 15 seconds each, three
  rounds on two Rubies take about 4 hours, plus the YJIT subset and the
  Falcon group. This is an estimate from the matrix, not a measurement;
  process-first runs take a different time, and phase 1 records the actual
  time.

Alternatives:

- A full cross product of every axis. It takes many hours per phase and mostly
  measures combinations no decision depends on.
- Unary only. It leaves #71 and streaming hosts without evidence.
- rackup/WEBrick for Rack and Rails, which matches the qualified portable
  profile, but its own cost would dominate. Puma clustered mode measures
  process scaling (D9). Falcon's Rack fallback alone would leave Rails and Puma
  applications without evidence.

### D2. Load generation and the harness

**Who generates load.** The side under test is always Ruby, and the other side
is a fixed peer:

- A Ruby client is measured against a Go server: connect-go for Connect, and
  grpc-go for native gRPC. The server is far from saturated (D5), so the
  client's cost dominates.
- A Ruby host is measured under load from an in-repo Go driver built on the
  pinned connect-go, whose clients switch from Connect to gRPC or gRPC-Web with
  [`WithGRPC()`](https://pkg.go.dev/connectrpc.com/connect@v1.21.1#WithGRPC) or
  [`WithGRPCWeb()`](https://pkg.go.dev/connectrpc.com/connect@v1.21.1#WithGRPCWeb),
  so one driver covers every protocol and shape in D1. For HTTP/1.1 it sets
  `MaxIdleConnsPerHost` to the run's concurrency, because Go's default keeps
  only two idle connections per host and would reopen the rest during a warm
  run.

Both live in one Go module, `bench/peer/`, with `serve` and `load` modes, as
`interop/main.go:201-217` dispatches modes. It requires the same connect-go,
grpc-go and protobuf versions as `interop/`, with a checksummed `go.sum`, and
reuses `Peer` from `interop/grpc/proto/peer.proto` through the `interop/grpc`
module as the hyper peer does. The payload size, the stream message count and
the bidi pattern come from request headers, so the schema stays unchanged.
The Ruby side uses the generated `interop/grpc/ruby/peer_connect.rb`.

**Checking every call.** Both the Go peer and the Ruby drivers check each call
against what the scenario defines, and a failed check fails the run:

- every payload's bytes match the precomputed pattern and carry the expected
  index, not only the expected length;
- a stream carries exactly the expected number of messages; bidi sends `k`
  messages and expects each echoed before the next is sent;
- the call completes as its protocol defines success: HTTP 200 for Connect
  unary, an end-of-stream message without an error for Connect streams, and
  `grpc-status: 0` in the trailers for gRPC and gRPC-Web.

The check compares against the patterns generated before the warm-up and
allocates nothing per call, so its cost stays small and identical across
variants. `bench:components` measures it per payload size, and summaries
state that cost beside the client results it is part of.

**Ruby drivers.** A Ruby client scenario runs in its own process under the
client's package bundle, through the package launcher, with the calling model
D1 gives each variant.

**Closed and open loop.** Every group runs closed loop. A group with a
matching closed-loop calibration group (below) also runs open loop:

- Closed loop: each of N workers starts its next call when the previous one
  finishes. It measures throughput at concurrency N. Its latencies are reported
  as service time at that concurrency, never as latency under load, because a
  slow response delays the next request and hides the wait (coordinated
  omission, as the wrk2 README describes).
- Open loop: a dispatcher schedules calls at a constant rate, and each call's
  latency runs from its intended start, not its actual one, as wrk2 does. A
  worker pool larger than the expected in-flight count runs the calls; a call
  that waits for a free worker counts that wait.

Open-loop accounting follows the intended arrival time:

- The run's cohort is every call whose intended start falls inside the window.
  Each is reconciled as completed, failed, or outstanding.
- After the window, the run drains for a bounded time. A call still
  outstanding at the drain deadline is censored: its latency is unknown.
- A run with no censored calls reports the cohort's latency distribution.
  A run with any censored call did not sustain the offered rate, and is
  reported as *overloaded at that rate*, with its achieved throughput and its
  completed, failed and censored counts. It reports no cohort percentiles,
  because censored latencies make every rank uncertain; the completed calls'
  latencies are shown only under a "completed calls only, biased low" label.
  Being overloaded at a rate is itself the comparison's result.
- Late starts are counted and their delay recorded.

Open-loop rates are absolute and shared by every variant in a group, so hyper
and `ThreadedTransport` are compared at the same offered load. They come from
the calibration group: the closed-loop group with the same variants,
protocol, payload and connection security at concurrency 64, which runs
first. Only warm groups have one, so fresh-connection and process-first
groups run closed loop only. The rates are 25%, 50% and 75%
of the slowest variant's throughput in that group's first round. The rates
are recorded; they are load points relative to the group, not targets.
Open-loop runs cover the 1 KiB payload.

**Isolation.** Client, server and load driver are separate processes on
loopback. A supervisor, `scripts/bench.rb`, starts them, pins each to a
disjoint CPU set with `taskset` when given one, as `http1_benchmark.rb` does,
and sets `GOMAXPROCS` for a Go side to the size of its CPU set so the value is
explicit and recorded. Pinning is optional because it needs a machine with
spare cores; an unpinned run is recorded as unpinned. The supervisor follows
the soak and fuzz supervisors: its own process group per side, a run deadline
and a cleanup budget, and a report even when a side hangs or fails.

**Measurement window.** Each run warms up for a fixed duration, then measures
for a fixed duration. The supervisor marks the window's start and end on every
side through a control pipe, as `http1_benchmark.rb` stops its server through
stdin (`:70-72`), and each side replies with its counters (D3). Phase 1 starts
with 5 seconds of warm-up and 10 seconds of measurement, then sets the values
from its observed run-to-run spread and records them. The supervisor runs
all rounds of one group before the next group, so the runs it compares are
minutes apart rather than hours.

Alternatives:

- External tools (h2load, ghz, wrk2, vegeta). None covers Connect streaming or
  gRPC-Web, and h2load does not read gRPC or Connect status. Each is another
  installed tool. They remain useful for an ad hoc cross-check of one unary
  scenario.
- A Ruby load driver for hosts. A Ruby generator saturates near the Ruby
  host's own rate, so it would measure itself.
- Rates relative to each variant's own capacity. That compares variants at
  different offered loads.
- Extending `interop/` or the hyper peer module. Benchmarks would then change
  modules that interop evidence depends on.

### D3. Metrics

Per run and per side:

- **Throughput:** completed calls per second; for streams also messages and
  payload bytes per second.
- **Latency:** per call, from start (intended start in open loop) to the end
  of the response; for streams also time to the first response message. Stored
  as a log-linear histogram with sub-microsecond resolution at the low end and
  a bounded relative error, implemented identically in Ruby and Go so runs
  merge. Reports show p50, p90, p99, p99.9 and the maximum. A run shows p99
  only with at least 1,000 calls and p99.9 only with at least 10,000. An
  overloaded open-loop run reports no percentiles (D2).
- **Concurrency on the wire:** calls admitted and waiting, and active
  connections and streams, sampled at the window's boundaries.
- **Connections opened:** the Go side counts connections opened during the
  window, whichever role it plays: the Go server through `ConnState`
  (`StateNew`), and the Go driver through `httptrace.GotConnInfo.Reused`. A
  warm window must open none, so a run whose pool churns fails its validity
  check, and a fresh-connection window must open one per call.
- **CPU:** user and system time of each process over the window, from
  `/proc/<pid>/stat`, as CPU seconds per 1,000 calls and as utilization. This
  covers every thread of the process, so hyper's Tokio threads and
  `ThreadedTransport`'s owner thread count toward their client. The harness's
  own threads in a Ruby side (the dispatcher and the control-pipe reader)
  measure their CPU with `CLOCK_THREAD_CPUTIME_ID` and report it separately.
- **Memory:** a quiescent `VmRSS` before load; `VmRSS` sampled each second
  through the window; and `VmHWM` after resetting it through `clear_refs` at
  the window's start, so it is the window's peak rather than the process
  lifetime's. Where the reset is refused, the report labels `VmHWM` as a
  lifetime peak.
- **Ruby GC and allocations:** deltas over the window of `count`,
  `minor_gc_count`, `major_gc_count`, `time` and `total_allocated_objects`, per
  call, and `heap_live_slots` at the window's end.

CPU-contention runs (D1) report no CPU, GC or allocation figures per call,
because the four CPU-bound threads share the process's counters.

Rank 7's resource scenarios hold a verified number of idle connections or open
streams, counted at each sampling boundary from both sides, at two or more
counts. They report memory per connection or stream as the slope of RSS
against that count above the quiescent baseline. Their records carry zero
completed calls, and the summary reads them without a throughput.

Native memory outside Ruby's heap, such as hyper's Rust allocations, appears
only in RSS. GC counters see none of it, and reports say so beside every
hyper result. All memory figures are observations of one run on one machine,
never bounds; `docs/design.md:207` already disclaims a total allocation
guarantee.

Alternatives: in-process profilers (stackprof, vernier) or allocation tracing
as part of every run. They distort the timing they measure and add
dependencies; they stay a manual tool for an investigation (D4).

### D4. Attribution

Component measurements are reported on their own, and an end-to-end
difference is attributed to a component only through a matched comparison.
The harness never subtracts component timings from end-to-end CPU: the
components overlap (core client and server work include the codec), and the
clocks and conditions differ, so a remainder would carry systematic error that
no spread check reveals.

1. **Component measurements.** In-process microbenchmarks with no socket,
   under the core bundle, each reporting wall time, thread CPU time
   (`CLOCK_THREAD_CPUTIME_ID`) and allocations per operation:
   - codec: `binding.encode` and `binding.decode` for each payload size, for
     protobuf and ProtoJSON;
   - envelope framing and gzip encode and decode for each payload size;
   - core client work: a `Client` call through an in-process transport that
     returns a prepared response;
   - core server work: `Server#call` on encoded HTTP state, as a host-neutral
     caller does (`docs/support.md:164`).

   They show what each component costs in isolation, and they bound which
   components can matter for a payload size. They are not subtracted from
   anything.
2. **Matched comparisons.** Two end-to-end variants that differ in one thing
   attribute the difference to that thing, when their ranges do not overlap
   (D6):
   - connection setup: hyper `:per_call` against hyper `:pooled`, the one pair
     that differs only in connection mode;
   - runtime start: a variant's process-first use against its fresh
     connection runs;
   - TLS: a variant's plaintext against its TLS runs;
   - Rack translation: a host's native path against its Rack fallback.

   `PerCallTransport`, `ThreadedTransport` and `NetHTTP` differ from each
   other in more than connection state, so they are compared as whole
   variants, without attributing the difference to a component.
3. **Ablation.** As #279 did, a variant patched in the benchmark process
   disables or stubs one part, such as the watcher, and is compared with the
   unpatched variant in the same group. This is a method for an investigation,
   never a shipped switch: the patch lives in the benchmark script, and the
   report names it.

Alternatives: deriving a host or transport share by subtracting component
costs, rejected above; or deriving attribution from the lifecycle observer
callbacks (response start, request end), which add their own cost and measure
only what core sees, so they serve later investigations, not the baseline.

### D5. Reference peers and controls

- **Fixed peers.** The Go server and the Go driver are fixtures that hold the
  other side constant, not subjects. Reports list them under "Controls" and
  never in the same table as Ruby results.
- **Matched control.** Every closed-loop group, except the process-first and
  CPU contention groups, includes one control variant
  with Go on both sides: the fixed peer against its Go counterpart, with the
  same protocol, payload, concurrency, connection and stream counts and CPU
  pinning as the Ruby variants. The control shows that the fixed peer
  sustained that throughput in that exact shape, whatever limits it, whether
  CPU, a serial per-connection loop or flow control. A Ruby result whose range
  lies wholly below the control's range was not limited by the fixed peer. A
  Ruby result that overlaps the control is reported as *possibly
  peer-limited*, never as the Ruby side's own limit. The check rests on one
  assumption the reports state: the fixed peer does about the same work per
  call whichever implementation is on the other side.
  Process-first runs measure process and runtime start, which a Go process
  cannot match, and CPU contention runs load the Ruby process on purpose, so
  neither has a control.
- **Harness ceiling.** The same controls show what loopback, the machine and
  the harness allow for each shape.
- **Wording.** Summaries say "the Go peer" and "the harness ceiling", never
  "Go is N times faster". Cross-runtime ratios are not computed.

Alternatives for detecting peer limits: per-thread CPU of the peer, which
misses work that Go spreads across OS threads; and a rerun with more peer
capacity, which cannot add capacity to a serial loop and changes connection
topology when the driver is split. The matched control covers both cases
with one mechanism.

Alternatives for the driver: grpc-go as the load driver for gRPC host
scenarios. connect-go's
gRPC mode already exercises the host's gRPC path; grpc-go adds a second driver
without a decision depending on it. It can return as a control if a gRPC
result looks driver-specific. grpc-go stays the server for native gRPC client
scenarios (D2).

### D6. Environment, repetition and results

**Environment record.** The supervisor writes a run-level record, and each
side writes a per-process record, since sides run under different bundles:

- run level: the repository revision and whether the tree was dirty, with a
  hash of the diff; the machine label given on the command line, the CPU
  model, logical and physical core counts, SMT state, the CPU frequency
  governor where readable, memory size, kernel release and load average at
  start; the scenario, variant and every parameter in D1, the warm-up, window
  and drain durations, the open-loop rates, the round count and the seed;
- per process: its CPU affinity and `GOMAXPROCS` for Go; `RUBY_DESCRIPTION`,
  `RubyVM::YJIT.enabled?`, and the `RUBY_GC_*`, `RUBY_THREAD_TIMESLICE` and
  `MALLOC_ARENA_MAX` variables for Ruby; every gem the process loaded with its
  version, as the soak record does; OpenSSL versions; connectrpc-hyper's locked
  crate versions where loaded; the Go version and module versions for Go.

No hostname, user name or absolute path is recorded, so a results directory can
be committed as it is. Development locks are not committed and bundles resolve
the newest allowed versions (`docs/support.md:67-69`), so a later run may
resolve different versions; the summary lists every version that differs from
a committed baseline it is compared with.

**Repetition.** A comparison runs at least three rounds, each running every
variant of the group once in a seeded random order, as #279 alternated
revisions. Reports show the median of each variant's runs with its minimum and
maximum. A difference is reported only when the two variants' ranges across
those rounds do not overlap; otherwise the report says it is within the
observed spread. Results compare only within one results directory, since a
machine's speed drifts between sessions as #279 observed.

**Results.** Every run writes JSON lines to
`vendor/bench/<timestamp>-<label>/results.jsonl`: the environment records, then
one record per run and side with its counters, cohort accounting and
histogram, as the soak and fuzz campaigns write JSON lines. The supervisor
renders `summary.md` from it, also after a failed or hung run, with a
"Controls" section apart from the results. `vendor/` is already ignored
(`.gitignore:20`).

**Committed baselines.** Each phase PR commits its baseline run's
`results.jsonl` and `summary.md` under
`bench/results/<YYYY-MM-DD>-<label>/`. The PR body quotes the summary and the
findings section (D8). Ad hoc runs stay in `vendor/bench/`.

Alternatives:

- The HdrHistogram log format. It needs a library in Ruby and in Go; the
  shared log-linear histogram is a few dozen lines in each.
- CSV. It cannot hold a histogram or nested environment fields without a
  second file.
- Not committing results (see [Settled questions](#settled-questions)).
- Confidence intervals or a bootstrap instead of range overlap. Three rounds
  are too few for either to mean much; range overlap is the conservative rule
  for that count.

### D7. Tasks and CI

Tasks, each non-gating and in no `test` or `verify` task:

| Task | Runs |
| --- | --- |
| `mise run bench -- SCENARIO...` | The supervisor with the named scenarios; `--list` prints them. Accepts the variant, round, pinning, YJIT and label options. |
| `mise run bench:components` | D4's in-process component measurements under the core bundle. |
| `mise run bench:peer` | Downloads the module's dependencies into `vendor/interop/mod`, then vets and builds the Go peer under `vendor/bench/go` with `GOFLAGS=-mod=readonly`, as the interop tasks do. |

`bench` depends on `bench:peer` and nothing else. Each scenario names the
package bundles its sides need, and the supervisor stops before starting
anything when one is missing, naming the setup task to run (`async:setup`,
`falcon:setup`, `hyper:setup`, `rack:setup` or `setup:rails`). So a host
scenario never needs Rust, and a client scenario never needs Rails.

CI runs no measurement. Hosted runner hardware allocation can differ
(`docs/ci.md:466-470`), and a scheduled job would record the runners'
variation rather than the code's. CI checks the harness:

- A gating self-test, `spec/bench_harness_spec.rb`, runs in the core `specs`
  job with stub sides and no package bundle. It also checks that
  `bench/peer/go.mod` requires the same connect-go, grpc-go and protobuf
  versions as `interop/go.mod` and `interop/grpc/go.mod`.
- The core `interop` job, which already installs Go, runs `mise run
  bench:peer`, so a change that breaks the peer's build fails CI.
- `scripts/ci_scope.rb` gains a `bench/` rule selecting `static`, `specs` and
  `interop`, so a change under `bench/` does not select every job;
  `spec/ci_scope_spec.rb` covers the rule. Paths under `interop/` already
  select every job.

**Future regression budgets.** Before any budget gates anything, a separate
plan must record a series of same-revision runs on one named machine. A
budget for a metric is then set above the largest deviation that series shows,
and is derived again whenever the machine, the Ruby version or a dependency
changes. A budget never comes from a target or from another machine's runs.

Alternatives: a weekly non-gating `bench.yml` on `ubuntu-24.04` that uploads
raw results, to build a record of shared-runner variation. Deferred until
local baselines show how much variation the code itself has; it can be added
later without changing the harness. One `bench` task depending on every
package setup was also considered; it would make every scenario need Rust,
Rails and Go.

### D8. Findings

Each phase PR ends with a findings section. A finding states the scenario, the
measured difference with its spread, and what it suggests: a specific change,
a documented limit, or nothing. Proposals become their own issues, tracked
from #35 and #21; no phase changes library code to act on its own findings.

### D9. Non-goals

- Performance targets, universal speedup claims or hard memory bounds.
- Selecting a new backend or a codec offloading model.
- A CI gate or scheduled job (D7).
- Networks other than loopback. Added latency stays with
  `async:bench:windows`.
- mTLS, proxies and `CONNECT` tunnels, multi-process scaling (Falcon worker
  counts, Puma clustered mode) and gRPC-Web text, until a decision needs them.
- Comparisons across machines or with other implementations.

## Existing tasks

`async:bench:windows` stays as it is: it answers a tuning question through a
latency proxy that the harness does not model.

`falcon:bench:http1` also stays as it is in this plan. Its hand-written Ruby
client measures the same host as the harness's Go driver does, so absolute
numbers will differ between the two. Phase 1 runs #279's "watcher never
started" ablation against the unpatched server through both tools on one
revision. When the difference has the same sign in both and lies outside each
tool's spread, the tools corroborate each other. Otherwise the cross-check is
reported as inconclusive, with both results, which is a valid outcome: the
remaining watcher cost may be within either tool's spread. Phase 2's findings
propose whether to retire the script. `docs/plans/http1-disconnect.md:426-430`
keeps its numbers as history.

## What the evidence proves

A baseline shows how one revision behaved on one machine, with one set of
dependencies, under synthetic loopback workloads. It supports comparisons
between variants measured in the same results directory, and attribution
through matched comparisons and ablations. Component measurements show
isolated costs, not shares of an end-to-end call. It does not predict another
machine's numbers, a real network's, or an application's whose handlers do
real work: #273 noted that a handler doing I/O sees a much smaller share of
per-request overhead. Memory figures are observations, never limits.

## Phases

Each phase is one PR, commits its baseline run (D6) and ends with findings
(D8). Phase 2 depends on phase 1, and phases 3 to 5 depend on phases 1 and 2,
because they drive Ruby hosts with phase 2's load mode. Otherwise their order
follows D1's rank. The Go `load` mode grows with the shapes each phase needs.

| Phase | Scope | Packages | Evidence |
| --- | --- | --- | --- |
| 1 | Harness: `scripts/bench.rb`, the shared Ruby histogram, record and `/proc` sampler, the call checker, the Go peer's `serve` mode and a unary `load` mode for the harness ceiling and the Falcon group, `bench`, `bench:peer` and `bench:components` tasks, `spec/bench_harness_spec.rb`, the `interop` job step, the `bench/` CI scope rule, a development guide section. Rank 1 scenarios; the Falcon HTTP/1.1 watcher ablation group from rank 2; every D4 component measurement except core server work | core, `connectrpc-async`, `connectrpc-falcon`, `connectrpc-hyper` (launcher commands only), workflows | Self-test planted failures; matched controls; the warm and per-call connection counts; the watcher ablation through both tools (see [Existing tasks](#existing-tasks)); rank 1 baseline on both Rubies with the YJIT subset |
| 2 | The Go `load` mode against Ruby hosts for every protocol, with HTTP/1.1 connection reuse checks; the rest of rank 2 including the Falcon Rack fallback; core server component measurements | `connectrpc-async`, `connectrpc-falcon` | Matched controls for each Ruby host; the connection counts with the Go driver; rank 2 baseline |
| 3 | Rank 3: server streaming on clients and hosts; streaming in the `load` mode | `connectrpc-async`, `connectrpc-falcon`, `connectrpc-hyper` | Rank 3 baseline |
| 4 | Rank 4 and rank 6: Rack and Rails on Puma, gRPC-Web | `connectrpc-rack`, `connectrpc-on-rails`, `connectrpc-async`, `connectrpc-falcon` | Rank 4 and 6 baselines |
| 5 | Rank 5 and rank 7: reactor and HTTP/1.1 clients, client and bidi streaming, idle connections and sustained streams | `connectrpc-async`, `connectrpc-falcon`, `connectrpc-hyper` | Rank 5 and 7 baselines; the #71 finding |

No phase changes a library's behaviour or public API. A launcher command
added to a package's `scripts/run.rb` is development tooling.

## Verification map

| Concern | Evidence |
| --- | --- |
| A broken side fails the run | `spec/bench_harness_spec.rb`: a planted same-length payload corruption, a short stream, a wrong status and a missing gRPC status trailer each fail the run with a report naming the side; reverting the plant passes. |
| A hung side is reported | A planted side that never ends its window is killed at the run deadline, the report names it, and no process of its group survives. |
| Latency figures are right | Histogram percentiles match sorted samples within the bucket error. A side planted to stall once: at concurrency 1, a closed-loop run shows the stall in one call, and an open-loop run shows it in every call scheduled during the stall. |
| Open-loop accounting | A stall planted across the window's end leaves calls outstanding at the drain deadline; the run is reported as overloaded at that rate, the completed, failed and censored counts add up to the scheduled calls, and the summary shows no cohort percentiles. |
| Controls are honest | A Ruby stub variant planted to match the control's throughput is reported as possibly peer-limited, and one planted at half of it is not; a group without its control fails to render; controls appear only under "Controls". |
| Warm means warm | A stub planted to report one new connection during a warm window fails the run's validity check, and a per-call stub that reuses a connection fails it too. From phase 1, the Falcon HTTP/1.1 group runs with the Go side's real connection count. |
| Results reproduce | Two runs with the same seed run variants in the same order; the run and per-process records carry every D6 field and no hostname or path. |
| The peer builds | The `interop` job runs `bench:peer`; the self-test fails when `bench/peer/go.mod` and the interop modules require different versions. |
| Runner pickup | RSpec output names the self-test examples; `mise run bench -- --list` prints each phase's scenarios. |
| CI selection | `mise run ci:scope -- origin/main HEAD` on each phase branch selects `static`, `specs` and `interop` for `bench/` paths; `spec/ci_scope_spec.rb` covers the rule. |
| This plan | `mise run check`; links and anchors resolve. |

## Settled questions

Jim settled these on 2026-12-12, each as recommended:

1. D2: an in-repo connect-go driver, in a module pinned to the same Go,
   connect-go and grpc-go versions as `interop/`, generates load against Ruby
   hosts; Ruby clients run against connect-go and grpc-go servers.
2. D7: measurements run locally only, with a gating harness self-test; a
   scheduled job waits until local baselines show the code's own variation.
3. D6: each phase commits its baseline run under `bench/results/`; ad hoc runs
   stay in ignored `vendor/bench/`.
4. D1: Rack and Rails scenarios run on Puma in single mode, labelled as an
   unqualified host.

Codex and Claude reviewed the first draft. Their findings were applied without
changing these decisions:

- D4 no longer subtracts component costs from end-to-end CPU; attribution
  comes from matched comparisons and ablations, and connection state splits
  into process-first use, fresh and reused.
- Open-loop runs account for every scheduled call, censor calls outstanding at
  the drain deadline, and use rates shared by every variant in a group.
- Phase 1 gains a unary `load` mode for the harness ceiling, and phases 3 to 5
  depend on phase 2.
- Calls are checked for content, message count and protocol completion; warm
  HTTP/1.1 runs check connection reuse.
- Runs record admitted calls and active connections; `HTTP1Transport`'s lease
  queueing is named, with a tuned variant.
- Memory adds a quiescent baseline, per-second RSS and a window peak; rank 7
  reports a slope against verified counts.
- The peer saturation check uses per-thread CPU and a headroom rerun.
- CI builds the Go peer in the `interop` job and checks its versions against
  the interop modules.
- `falcon:bench:http1` stays, and an ablation cross-checks it.
- `bench` depends only on the Go peer; the supervisor names missing setups.

A second round of both reviews checked those corrections. Its material
findings were applied the same way:

- Process-first use is a run of fresh processes timing their first call, and
  plaintext covers `NetHTTP`'s HTTP/1.1.
- The Async transports' 16 MiB request-byte budget bounds the default cells,
  and a rejection fails the run's validity check; hyper has no admission
  budget.
- Censored open-loop calls are stored apart from the histogram, and the
  percentiles and maximum they could reach are shown as lower bounds.
- The peer-limit check relies on the busy-thread signal for a serial
  bottleneck, and a headroom rerun that cannot add capacity is inconclusive.
- Phase 1 runs the Falcon HTTP/1.1 watcher ablation through both tools, with
  an inconclusive outcome allowed, and its baseline includes headroom reruns.
- The call checker compares against precomputed patterns, and its cost is
  measured and stated.
- Open-loop rates come from a named closed-loop group, the run-time estimate
  is recounted, and the warm reuse check runs as phase 2 local evidence with
  a burst after the pool fills.

A third round found that several second-round corrections were themselves
wrong in the same components. Instead of patching them again, those
components were redesigned, and both reviewers then reviewed them afresh:

- An open-loop run with any censored call is reported as overloaded at that
  rate, with counts and no cohort percentiles; the lower-bound rule is gone.
  Open loop runs only for warm groups with a calibration group.
- One matched Go control variant per closed-loop group replaces the
  busy-thread check and the headroom rerun. A Ruby result counts as not
  peer-limited only when its range lies wholly below the control's.
- The Go side counts new connections through `ConnState` and
  `GotConnInfo.Reused`: a warm window opens none and a per-call window opens
  one per call, from phase 1. The burst procedure is gone.
- Connection setup is attributed only between hyper `:per_call` and
  `:pooled`; other per-call variants are compared as whole variants.
- Plaintext means h2c or cleartext HTTP/1.1 by variant, and the run-time
  estimate includes the controls.
