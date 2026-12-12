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
  only within one table. `docs/plans/http1-disconnect.md:426-430` quotes those
  rounds.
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

- The lifecycle campaign (`mise.toml:1228-1243`) is non-gating, runs only on
  Linux, and reads RSS from `/proc`
  (`docs/development.md:1286-1301`,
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
- `docs/ci.md:456-472` already warns that hosted runner hardware allocation
  differs between runs and that local probes do not establish a hosted
  speedup.

### Go peers and schema

- `interop/` pins connect-go v1.21.1 and `interop/grpc/` pins grpc-go v1.85.0,
  both on Go 1.27.3 (`interop/go.mod:3-6`, `interop/grpc/go.mod:3-7`).
  `mise run setup:interop` installs the toolchain and checksum-locked modules.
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

## Decisions

Terms used below: a **scenario** is a workload (shape, protocol, payload,
concurrency, connection state). A **variant** is the host or client under
test with its options. A **run** is one timed window after a warm-up. A
**round** runs every compared variant once, in a seeded random order.

### D1. Scenarios, ranked by the decisions they serve

| Rank | Scenarios | Variants | Decision served |
| --- | --- | --- | --- |
| 1 | Plain-thread clients: Connect and native gRPC unary, warm and cold, with and without CPU-bound background threads | hyper `:pooled`, `ThreadedTransport`; cold: hyper `:per_call`, `PerCallTransport`, `NetHTTP` | hyper or `ThreadedTransport` for ordinary threads; one-off calls |
| 2 | Native hosts: Connect and gRPC unary | Falcon HTTP/1.1, Falcon HTTP/2, Async `Host` | Falcon HTTP/1.1 watcher and token cost; HTTP/1.1 or HTTP/2 guidance |
| 3 | Server streaming, both roles | Rank 1 clients that support it; rank 2 hosts | Streaming from threads; host streaming cost |
| 4 | Portable hosts: Connect unary and gRPC-Web unary | Rack and Rails on Puma; Falcon's Rack fallback; native Falcon as reference | Cost of the Rack and Rails paths against native |
| 5 | Reactor clients, and client and bidi streaming | Async `Transport`, `HTTP1Transport`, hyper with `http2: false`; hyper and Async `Transport` for client and bidi streams; Async `Host` and Falcon HTTP/2 serving them | Whether #71 should reopen; fiber application guidance |
| 6 | gRPC-Web server streaming, binary | Async `Host`, Falcon HTTP/1.1 and HTTP/2 | Browser-facing hosts |
| 7 | Resource scenarios: idle connections, sustained streams | Every host; pooled clients | Memory per connection and per stream |

Rank 1 comes first because it is the open recommendation in #21 and its
variants exist on every supported Ruby. Rank 2 follows because the watcher
cost is the one measured regression this repository has accepted. Ranks 3 to 7
add shapes and hosts in order of how many users they reach.

Parameters for every scenario, recorded with each run:

- **Protocols.** Connect with protobuf for every scenario; native gRPC where
  both sides support it; gRPC-Web binary in ranks 4 and 6. ProtoJSON and gzip
  appear only as codec variants (D4), because they change the codec cost and
  not the transport path.
- **Payloads.** 16 bytes, 1 KiB and 64 KiB of `payload` in every unary
  scenario, and 1 MiB as a transfer variant, below the 4 MiB default limit.
  16 bytes measures per-call overhead, 1 KiB a typical message, and 64 KiB
  crosses the 16 KiB streaming frame reads
  (`lib/connectrpc/streaming/framing_io.rb:51-58`) and the 64 KiB initial
  host stream window (`docs/support.md:550-551`). Streams send 1,000 messages of 16 bytes and
  1 KiB, and 100 of 64 KiB.
- **Concurrency.** 1, 8 and 64 calls in flight. For an HTTP/1.1 host,
  concurrency is the connection count. 64 stays below the Async transports'
  `max_requests: 128`, so admission never queues calls by default.
- **Connections.** Warm runs reuse connections opened during warm-up. Cold
  runs measure a new connection per call (`:per_call`, `PerCallTransport`,
  `NetHTTP`) and the first call on a new pooled transport, over h2c and TLS.
  TLS uses locally generated certificates as the interop specs do; mTLS is
  out of scope (D9).
- **Defaults.** Variants run with their documented defaults. A tuned variant,
  such as a larger `connection_limit`, is named as its own variant and never
  replaces the default.
- **Ruby and YJIT.** Every scenario runs on Ruby 3.4.12 and 4.0.9, the
  qualified versions (`docs/support.md:65-66`), with YJIT off. Phase baselines
  also run each scenario with YJIT on as a separate variant, because Rails
  8.1's defaults enable YJIT outside development and test
  ([`config.yjit`](https://guides.rubyonrails.org/configuring.html#config-yjit))
  and the result can differ by path. Results
  with different Rubies or YJIT states never merge.
- **CPU contention.** Rank 1 repeats the warm 16-byte, concurrency 1 and 8
  scenarios with four CPU-bound Ruby threads in the client process, the
  spike's method (`docs/plans/threaded-transport.md:115-133`), both at the
  default time slice and with `RUBY_THREAD_TIMESLICE=10`.

Alternatives: a full cross product of every axis, which would take hours per
phase and mostly measure combinations no decision depends on; or unary only,
which leaves #71 and streaming hosts without evidence.

### D2. Load generation and the harness

**Who generates load.** The side under test is always Ruby, and the other side
is a fixed peer:

- A Ruby client is measured against a Go server: connect-go for Connect and
  gRPC-Web, and grpc-go for native gRPC. The server is far from saturated
  (D5), so the client's cost dominates.
- A Ruby host is measured under load from an in-repo Go driver built on the
  pinned connect-go, whose clients switch from Connect to gRPC or gRPC-Web with
  [`WithGRPC()`](https://pkg.go.dev/connectrpc.com/connect@v1.21.1#WithGRPC) or
  [`WithGRPCWeb()`](https://pkg.go.dev/connectrpc.com/connect@v1.21.1#WithGRPCWeb),
  so one driver covers every protocol and shape in D1. The driver checks every response: a non-OK status, a wrong
  payload length or a missing trailer fails the run.

Both live in one Go module, `bench/peer/`, with `serve` and `load` modes as
`interop/main.go:201-217` dispatches modes. It requires the same connect-go,
grpc-go and protobuf versions as `interop/`, with a checksummed `go.sum`, and
reuses `Peer` from `interop/grpc/proto/peer.proto` through the `interop/grpc`
module as the hyper peer does. The payload size and stream message count come
from request headers, so the schema stays unchanged. The Ruby side uses the
generated `interop/grpc/ruby/peer_connect.rb`.

**Ruby drivers.** A Ruby client scenario runs in its own process under the
client's package bundle, through the package launcher. Thread transports use
one Ruby thread per concurrent call; reactor transports use one fiber per call
inside one reactor.

**Closed and open loop.** Each scenario has two modes:

- Closed loop: each of N workers starts its next call when the previous one
  finishes. It measures throughput at concurrency N. Its latencies are reported
  as service time at that concurrency, never as latency under load, because a
  slow response delays the next request and hides the wait (coordinated
  omission, as the wrk2 README describes).
- Open loop: a dispatcher schedules calls at a constant rate, and each call's
  latency runs from its intended start, not its actual one, as wrk2 and vegeta
  do. A worker pool larger than the expected in-flight count runs the calls; a
  call that waits for a free worker counts that wait. Rates are fixed
  fractions (25%, 50% and 75%) of the same run's closed-loop median at
  concurrency 64, so they are load points relative to the variant, not
  targets. The run records how many calls started late and by how much.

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
from its observed run-to-run spread and records them.

Alternatives:

- External tools (h2load, ghz, wrk2, vegeta). None covers Connect streaming or
  gRPC-Web, h2load does not check status, and each is another installed tool.
  They remain useful for an ad hoc cross-check of one unary scenario.
- A Ruby load driver for hosts. A Ruby generator saturates near the Ruby
  host's own rate, so it would measure itself.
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
  only with at least 1,000 calls and p99.9 only with at least 10,000.
- **CPU:** user and system time of each process over the window, from
  `/proc/<pid>/stat`, as CPU seconds per 1,000 calls and as utilization. This
  covers every thread of the process, so hyper's Tokio threads and
  `ThreadedTransport`'s owner thread count toward their client.
- **Memory:** `VmRSS` at the window's start and end and `VmHWM` from
  `/proc/<pid>/status`, for every process.
- **Ruby GC and allocations:** deltas over the window of `count`,
  `minor_gc_count`, `major_gc_count`, `time` and `total_allocated_objects`, per
  call, and `heap_live_slots` at the window's end.

Native memory outside Ruby's heap, such as hyper's Rust allocations, appears
only in RSS. GC counters see none of it, and reports say so beside every
hyper result. All memory figures are observations of one run on one machine,
never bounds; `docs/design.md:207` already disclaims a total allocation
guarantee.

Alternatives: in-process profilers (stackprof, vernier) or allocation tracing
as part of every run. They distort the timing they measure and add
dependencies; they stay a manual tool for an investigation (D4).

### D4. Attribution

A cost is attributed to a component only when the measurements separate it by
more than their spread (D6). Three methods, in order of preference:

1. **Component measurements.** In-process microbenchmarks with no socket,
   under the core bundle:
   - codec: `binding.encode` and `binding.decode` for each payload size, for
     protobuf and ProtoJSON;
   - envelope framing and gzip encode and decode for each payload size;
   - core server work: `Server#call` on encoded HTTP state, as a host-neutral
     caller does (`docs/support.md:164`);
   - core client work: a `Client` call through an in-process transport that
     returns a prepared response.

   Each reports time and allocations per operation. A run's end-to-end CPU per
   call minus these is the host or transport share, stated only when the
   difference exceeds both spreads.
2. **Connection and setup cost.** The difference between a cold and a warm
   run of the same scenario and payload, and between h2c and TLS. Cold runs
   also time the first call on a new pooled transport separately.
3. **Ablation.** As #279 did, a variant patched in the benchmark process
   disables or stubs one part, such as the watcher. This is a method for an
   investigation, never a shipped switch: the patch lives in the benchmark
   script, and the report names it.

Alternatives: deriving attribution from the lifecycle observer callbacks
(response start, request end). They add their own cost and measure only what
core sees, so they serve later investigations, not the baseline.

### D5. Reference peers and controls

- **Fixed peers.** The Go server and the Go driver are fixtures that hold the
  other side constant, not subjects. Reports list them under "Controls" and
  never in the same table as Ruby results.
- **Harness ceiling.** Each phase runs its scenarios once with Go on both
  sides under the same pinning. That shows what loopback, the machine and the
  harness allow. A Ruby result close to the ceiling may be harness-limited.
- **Saturation check.** A run fails its validity check when the fixed peer's
  CPU utilization reaches its CPU set's capacity during the window, because
  the peer, not the Ruby side, then limits the result. The report names it.
- **Wording.** Summaries say "the Go peer" and "the harness ceiling", never
  "Go is N times faster". Cross-runtime ratios are not computed.

Alternatives: grpc-go as the client for gRPC host scenarios. connect-go's gRPC
mode already exercises the host's gRPC path; grpc-go adds a second driver
without a decision depending on it. It can return as a control if a gRPC
result looks driver-specific.

### D6. Environment, repetition and results

**Environment record**, written once per results directory and checked on
every side:

- the repository revision and whether the tree was dirty, with a hash of the
  diff;
- the machine label given on the command line, the CPU model, logical and
  physical core counts, SMT state, the CPU frequency governor where readable,
  memory size, kernel release and load average at start;
- per process: its CPU affinity, `GOMAXPROCS` for Go;
- `RUBY_DESCRIPTION`, `RubyVM::YJIT.enabled?`, and the `RUBY_GC_*`,
  `RUBY_THREAD_TIMESLICE` and `MALLOC_ARENA_MAX` variables;
- every loaded gem's version, as the soak record does, OpenSSL versions,
  connectrpc-hyper's locked crate versions, and the Go version and module
  versions;
- the scenario, variant and every parameter in D1, the warm-up and window
  durations, the round count and the seed.

No hostname, user name or absolute path is recorded, so a results directory can
be committed as it is.

**Repetition.** A comparison runs at least three rounds, each running every
variant once in a seeded random order, as #279 alternated revisions. Reports
show the median of each variant's runs with its minimum and maximum. A
difference is reported only when the two variants' ranges across those rounds
do not overlap; otherwise the report says it is within the observed spread.
Results compare only within one results directory, since a machine's speed
drifts between sessions as #279 observed.

**Results.** Every run writes JSON lines to
`vendor/bench/<timestamp>-<label>/results.jsonl`: one environment record, then
one record per run and side with its counters and histogram, as the soak and
fuzz campaigns write JSON lines. The supervisor renders `summary.md` from it,
also after a failed or hung run, with a "Controls" section apart from the
results. `vendor/` is already ignored (`.gitignore:20`).

**Committed baselines.** Each phase PR commits its baseline run's
`results.jsonl` and `summary.md` under
`bench/results/<YYYY-MM-DD>-<label>/`. The PR body quotes the summary and the
findings section (D8). Ad hoc runs stay in `vendor/bench/`.

### D7. Tasks and CI

Tasks, each non-gating and in no `test` or `verify` task:

| Task | Runs |
| --- | --- |
| `mise run bench -- SCENARIO...` | The supervisor with the named scenarios; `--list` prints them. Accepts the variant, round, pinning, YJIT and label options. |
| `mise run bench:components` | D4's in-process component measurements under the core bundle. |
| `mise run bench:peer` | Builds the Go peer under `vendor/bench/go` with `GOFLAGS=-mod=readonly`, as the interop tasks do. |

`bench` depends on `setup:interop`, `bench:peer` and the package setups its
scenarios need (`async:setup`, `falcon:setup`, `hyper:setup`, `rack:setup`,
`setup:rails`). Mise dependencies are static, so phase 1 declares only what
its scenarios use, and later phases add theirs.

CI runs no measurement. Shared runners vary between runs
(`docs/ci.md:456-472`), and a scheduled job would record that variation
rather than the code's. A gating self-test, `spec/bench_harness_spec.rb`, runs
in the core `specs` job with stub sides and no package bundle. It requires:

- a side that returns a wrong payload or status to fail the run;
- a side that hangs past the run deadline to be killed, with a report that
  names it;
- histogram percentiles to match sorted samples within the bucket error;
- the environment record to carry every D6 field and no hostname or path;
- a run whose fixed peer is saturated to be marked invalid.

`scripts/ci_scope.rb` gains a `bench/` rule selecting `static` and `specs`,
so a change under `bench/` does not select every job; `spec/ci_scope_spec.rb`
covers the rule.

**Future regression budgets.** Before any budget gates anything, a separate
plan must record a series of same-revision runs on one named machine. A
budget for a metric is then set above the largest deviation that series shows,
and is derived again whenever the machine, the Ruby version or a dependency
changes. A budget never comes from a target or from another machine's runs.

Alternatives: a weekly non-gating `bench.yml` on `ubuntu-24.04` that uploads
raw results, to build a record of shared-runner variation. Deferred until
local baselines show how much variation the code itself has; it can be added
later without changing the harness.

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

Phase 2 replaces `http1_benchmark.rb` with the harness's Falcon HTTP/1.1
unary scenario. `mise run falcon:bench:http1` keeps its name and runs that
scenario through the harness, with `--fallback`, the connection counts and the
CPU options mapped to harness options. Phase 2 then reruns the #279 comparison
on one machine, so the harness and the old script are checked against each
other before the script goes. `docs/plans/http1-disconnect.md:426-430` keeps
its numbers as history.

## What the evidence proves

A baseline shows how one revision behaved on one machine, with one set of
dependencies, under synthetic loopback workloads. It supports comparisons
between variants measured in the same results directory, and it locates costs
that the component measurements separate. It does not predict another
machine's numbers, a real network's, or an application's whose handlers do
real work: #273 noted that a handler doing I/O sees a much smaller share of
per-request overhead. Memory figures are observations, never limits.

## Phases

Each phase is one PR, commits its baseline run (D6) and ends with findings
(D8). Phases 2 to 5 depend on phase 1. Otherwise their order follows D1's rank.

| Phase | Scope | Packages | Evidence |
| --- | --- | --- | --- |
| 1 | Harness: `scripts/bench.rb`, the shared Ruby histogram, record and `/proc` sampler, the Go peer's `serve` mode, `bench`, `bench:peer` and `bench:components` tasks, `spec/bench_harness_spec.rb`, the `bench/` CI scope rule, a development guide section. Rank 1 scenarios and the client component measurements | core, `connectrpc-async`, `connectrpc-hyper` (launcher commands only) | Self-test planted failures; harness ceiling; rank 1 baseline on both Rubies, YJIT off and on |
| 2 | The Go `load` mode; rank 2 scenarios; server component measurements; `falcon:bench:http1` on the harness | `connectrpc-async`, `connectrpc-falcon` | The #279 comparison rerun through both methods; rank 2 baseline |
| 3 | Rank 3: server streaming on clients and hosts | `connectrpc-async`, `connectrpc-falcon`, `connectrpc-hyper` | Rank 3 baseline |
| 4 | Rank 4 and rank 6: Rack and Rails on Puma, the Falcon Rack fallback, gRPC-Web | `connectrpc-rack`, `connectrpc-on-rails`, `connectrpc-async`, `connectrpc-falcon` | Rank 4 and 6 baselines |
| 5 | Rank 5 and rank 7: reactor clients, client and bidi streaming, idle connections and sustained streams | `connectrpc-async`, `connectrpc-falcon`, `connectrpc-hyper` | Rank 5 and 7 baselines; the #71 finding |

No phase changes a library's behaviour or public API. A launcher command
added to a package's `scripts/run.rb` is development tooling.

## Verification map

| Concern | Evidence |
| --- | --- |
| A broken side fails the run | `spec/bench_harness_spec.rb`: a planted wrong payload, a wrong status and a missing trailer each fail the run with a report naming the side; reverting the plant passes. |
| A hung side is reported | A planted side that never ends its window is killed at the run deadline, the report names it, and no process of its group survives. |
| Latency figures are right | Histogram percentiles match sorted samples within the bucket error; an open-loop run against a side planted to stall once shows the stall in every call scheduled during it, and a closed-loop run shows it in one. |
| Controls are honest | A run with a planted saturated peer is marked invalid; the harness ceiling appears only under "Controls". |
| Results reproduce | Two runs with the same seed run variants in the same order; the environment record carries every D6 field and no hostname or path. |
| Runner pickup | RSpec output names the self-test examples; `mise run bench -- --list` prints each phase's scenarios. |
| CI selection | `mise run ci:scope -- origin/main HEAD` on each phase branch selects `static` and `specs` for `bench/` paths; `spec/ci_scope_spec.rb` covers the rule. |
| Continuity with #279 | Phase 2 runs the old script and the harness on the same machine and revision, and reports both. |
| This plan | `mise run check`; links and anchors resolve. |

## Settled questions

Jim settled these on 2026-12-12, each as recommended:

1. D2: an in-repo Go driver on the pinned connect-go and grpc-go generates load
   against Ruby hosts; Ruby clients run against a fixed Go server.
2. D7: measurements run locally only, with a gating harness self-test; a
   scheduled job waits until local baselines show the code's own variation.
3. D6: each phase commits its baseline run under `bench/results/`; ad hoc runs
   stay in ignored `vendor/bench/`.
4. D1: Rack and Rails scenarios run on Puma in single mode, labelled as an
   unqualified host.
