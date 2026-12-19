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
(`interop/go.mod:3`). D10 was added later, with
[#309](https://github.com/jimeh/connectrpc-ruby/issues/309), against
`45b48ef8`.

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
  one admitting HTTP/2 connection per origin and `:per_call` opens one per
  call (`gems/connectrpc-hyper/README.md:80`,
  `gems/connectrpc-hyper/lib/connectrpc/hyper/transport.rb:30`). Over
  HTTP/1.1 the pool keeps at most two idle keep-alive connections per origin
  and closes the rest (`gems/connectrpc-hyper/README.md:184-186`,
  `gems/connectrpc-hyper/ext/connectrpc_hyper/src/pool.rs:66`, `:1156-1158`). Its waits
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
  [#318](https://github.com/jimeh/connectrpc-ruby/issues/318) retired the task
  and the script after phase 2 (see [Existing tasks](#existing-tasks)); these
  line references describe the script and `mise.toml` as they were when this
  plan was written.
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
  baselines" (`docs/plans/threaded-transport.md:73-90`, `:115-133`). Under four
  CPU-bound threads the serial p50 rose from about 0.9 ms to about 1.2 s,
  because MRI hands the GVL to a thread waking from I/O only after the running
  thread's 100 ms time slice (`gems/connectrpc-async/README.md:1433-1437`).

Each package launcher runs a named script under its own bundle, for example
`interop` and `exec` for Falcon
(`gems/connectrpc-falcon/scripts/run.rb:33`, `:44-45`) and `window_benchmark`
for Async (`gems/connectrpc-async/scripts/run.rb:41-46`).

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
  `:34-43`, `:78-85`, `docs/ci.md:222-240`). Scheduled workflows report failures through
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
  ([transport.go](https://github.com/golang/go/blob/go1.27.3/src/net/http/transport.go#L62)).
- grpc-go serves its own listener through `grpc.Server.Serve`, not through
  `net/http` (`interop/grpc/main.go:235-238`), so `net/http`'s server hooks
  never see its connections.
- connect-go clients ask for gzipped responses by default
  ([client.go](https://github.com/connectrpc/connect-go/blob/v1.21.1/client.go#L30-L33)),
  and connect-go handlers register gzip by default
  ([handler.go](https://github.com/connectrpc/connect-go/blob/v1.21.1/handler.go#L383)).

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
**round** runs every compared variant once, in a seeded, counterbalanced
order (D6). A **group** is the set of variants one comparison covers, such as hyper
`:pooled` and `ThreadedTransport` on one scenario, interleaved round by round.
A group can hold a variant in both plaintext and TLS form, so a TLS
comparison stays inside one group (D4).

### D1. Scenarios, ranked by the decisions they serve

| Rank | Scenarios | Variants and calling model | Decision served |
| --- | --- | --- | --- |
| 1 | Plain-thread clients: Connect and native gRPC unary, warm and cold, with and without CPU-bound background threads | One Ruby thread per call: hyper `:pooled`, `ThreadedTransport`; cold: hyper `:per_call`, `PerCallTransport` (on its owner thread), `NetHTTP` (Connect only) | hyper or `ThreadedTransport` for ordinary threads; one-off calls |
| 2 | Native hosts: Connect and gRPC unary | Falcon HTTP/1.1 (Connect only), Falcon HTTP/2, Async `Host`, and Falcon's Rack fallback over HTTP/1.1 | Falcon HTTP/1.1 watcher and token cost; HTTP/1.1 or HTTP/2 guidance |
| 3 | Server streaming, both roles | Rank 1 clients that support it; rank 2 hosts | Streaming from threads; host streaming cost |
| 4 | Portable hosts: Connect unary and gRPC-Web unary | Rack and Rails on Puma; native Falcon as reference | Cost of the Rack and Rails paths against native |
| 5 | Reactor and HTTP/1.1 clients, and client and bidi streaming | One fiber per call in one reactor: Async `Transport`, `HTTP1Transport`. One thread per call: hyper with `http2: false`. Client and bidi streams: hyper from threads, Async `Transport` from fibers; Async `Host` and Falcon HTTP/2 serving them. HTTP/1.1 client and server streams: `HTTP1Transport` against Falcon HTTP/1.1 | The cost of the existing client and bidi streaming paths, as evidence for #71; fiber application guidance |
| 6 | gRPC-Web server streaming, binary | Async `Host`, Falcon HTTP/1.1 and HTTP/2 | Browser-facing hosts |
| 7 | Resource scenarios: idle connections, sustained streams | Every host; pooled clients, except the cells rank 8 covers (D10) | Memory per connection and per stream |
| 8 | Pushing to a fleet of 100, 500 and 1,000 servers (D10) | Direct calls: hyper `:pooled` and `:per_call` from 8, 32 and 64 threads. Held server streams: Async `Host`, Falcon HTTP/2 | Guidance for applications that push to many servers ([#309](https://github.com/jimeh/connectrpc-ruby/issues/309)) |

Rank 1 comes first because it is the open recommendation in #21 and its
variants exist on every supported Ruby. Rank 2 follows because the watcher
cost is the one measured regression this repository has accepted; phase 1
already measures that cost with one rank 2 group, Falcon HTTP/1.1 Connect
unary with and without the watcher, so both decisions have evidence from the
first phase. Ranks 3 to 7
add shapes and hosts in order of how many users they reach. Rank 8 was added
later for #309 and ships before ranks 3 to 7, which it does not depend on. A
hyper variant
never runs inside a reactor, because a call there blocks every sibling fiber
(`gems/connectrpc-hyper/README.md:470-474`).

Parameters for every scenario, recorded with each run:

- **Protocols.** Connect with protobuf for every scenario; native gRPC where
  both sides support it; gRPC-Web binary in ranks 4 and 6, against hosts only,
  since Ruby has no gRPC-Web client (`docs/support.md:225`). Phase 2 adds
  gRPC-Web unary to the Go driver's load mode and proves it against the Ruby
  hosts with one demonstration group outside the matrix; ranks 4 and 6 own
  its scenarios. ProtoJSON and
  gzip appear only as component measurements (D4), because they change the
  codec cost and not the transport path. Every other run uses identity
  encoding. connect-go asks for and serves gzip by default (see Verified
  facts), so the Go peer turns compression off on both sides, and each side
  records the encodings it saw; a run whose observed encoding differs from
  its scenario's fails its validity check.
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
  as length.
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
    only at concurrency 8 or less. A closed-loop run records any rejection
    as an admission result and fails its validity check, so a rejection
    never reads as latency; in open loop a rejection is one of a call's
    outcomes (D2).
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
  - *first call in a new process*: one run is 20 fresh client processes,
    each timing only its first call, with no warm-up. The run reports the
    minimum, median and maximum of the 20 first calls and no throughput. A
    first call pays for everything not yet started or loaded, such as
    hyper's native runtime, `ThreadedTransport`'s owner thread, lazy loading
    and the first TLS context, so the result is reported as a whole and never
    attributed to one of them. Phase 1 defines the timed boundary, including
    whether constructing the transport is inside it, and records it.
  - *fresh connection*: calls in a process that has already made calls,
    each on a new connection. The per-call variants (hyper `:per_call`,
    `PerCallTransport`, `NetHTTP`) are always in this state after warm-up.
  - *reused connection*: the pooled variants (hyper `:pooled`,
    `ThreadedTransport`, and the Async transports in rank 5) after warm-up,
    which reuse connections opened during it.

  The connection rule (D3) applies per variant, not per group: a pooled
  variant in a fresh-connection group is still checked as pooled. Each
  closed-loop warm or fresh-connection cell either declares full reuse, and
  then fails if a pooled variant opens a connection, or declares that it
  measures a pool's default churn, and then reports the connections opened.
  Open-loop cells record connections opened with their outcome (D2), and
  first-call cells are exempt, since every first call dials. Hyper over HTTP/1.1 at its defaults keeps
  only two idle connections, so its rank 5 cells above concurrency 2 measure
  churn; so do Rack and Rails cells unless phase 4 shows Puma keeps every
  connection alive.

  TLS uses locally generated certificates as the interop specs do; mTLS is
  out of scope (D9). Warm runs use plaintext for every cell and add TLS for
  the 1 KiB cells, in the same group as their plaintext runs. First-call and
  fresh-connection runs use the 1 KiB payload.
- **Defaults.** Variants run with their documented defaults. A tuned variant
  is named as its own variant and never replaces the default.
- **Ruby and YJIT.** Every scenario runs on Ruby 3.4.12 and 4.0.9, the
  qualified versions (`docs/support.md:65-66`), with YJIT off. Phase baselines
  also run a subset with YJIT on, in its own groups: 1 KiB, warm closed
  loop, plaintext, concurrency 1 and 8. Rails 8.1's defaults enable YJIT outside development
  and test
  ([`config.yjit`](https://guides.rubyonrails.org/configuring.html#config-yjit)),
  and the result can differ by path. Results with different Rubies or YJIT
  states never merge.
- **CPU contention.** Rank 1 repeats the warm 16-byte, concurrency 1 and 8
  Connect scenarios with four CPU-bound Ruby threads in the client process,
  the spike's method (`docs/plans/threaded-transport.md:115-133`), both at the
  default time slice and with `RUBY_THREAD_TIMESLICE=10`. These runs report
  throughput and latency only (D3), with their completed call count. The spike
  saw serial calls of about 1.2 s under contention, so a run may complete
  only a few calls; these cells are exploratory (D6) and show p50 only.
- **Rack and Rails host.** Puma 8.x in single mode, one process, with its
  thread count set to the scenario's concurrency and recorded. Summaries label
  it as an unqualified host (`docs/support.md:78`).
- **Phase 1 matrix.** Rank 1 per round, for the 2 pooled variants (hyper
  `:pooled`, `ThreadedTransport`) and 2 protocols unless stated. This list is
  the matrix; `mise run bench -- --list` prints the same cells:
  - warm closed loop: 16 bytes, 1 KiB and 64 KiB at concurrency 1, 8 and 64,
    and 1 MiB at 1 and 8, in plaintext: 22 groups and 44 runs. The six 1 KiB
    groups also hold each variant over TLS: 12 more runs;
  - warm open loop: 1 KiB in plaintext at 3 rates, calibrated from the 1 KiB
    plaintext group at concurrency 64 (D2): 6 groups and 12 runs;
  - CPU contention: Connect, 16 bytes, concurrency 1 and 8, 2 time slices:
    4 groups and 8 runs;
  - YJIT on: the two pooled variants, 1 KiB, plaintext, concurrency 1 and 8:
    4 groups and 8 runs, which share the Go reference of the matching YJIT-off
    group;
  - Falcon watcher ablation: Falcon HTTP/1.1 native, with and without the
    watcher-never-started patch, Connect unary, cleartext HTTP/1.1,
    16 bytes, concurrency 1 and 8, under the Go driver: 2 groups and 4 runs;
  - first call in a new process: 1 KiB, one group per protocol, with every
    rank 1 variant (`NetHTTP` is Connect only) in plaintext and TLS: 18 runs;
  - fresh connection: 1 KiB at concurrency 1 and 8, one group per protocol
    and concurrency, with hyper `:per_call`, `PerCallTransport`, `NetHTTP`
    (Connect only) and hyper `:pooled` for the D4 pair, in plaintext and TLS:
    28 runs;
  - Go references (D5), one per wire topology in each closed-loop group
    except the first-call, CPU contention and YJIT groups: 28 for the warm
    groups, 20 for the fresh-connection groups and 2 for the Falcon groups,
    so 50 runs.

  That is 184 runs per round. Three rounds on two Rubies at about 15 seconds a
  run take about 4.6 hours. The primary groups (D6), the six warm 1 KiB
  closed-loop groups and the two Falcon groups with their references, run
  two more rounds: 42 runs a round, about 42 minutes more. This is an
  estimate from the matrix, not a measurement; first-call runs take a
  different time, and phase 1 records the actual time.
- **Phase 2 matrix.** Rank 2 per round, every Ruby host under the Go driver
  with its documented defaults: `falcon-h1` (Falcon's native route over
  cleartext HTTP/1.1 or TLS, Connect only), `falcon-h1-rack` (Falcon's Rack
  fallback, `ConnectRPC::Rack` as the native server's `rack_app`, Connect
  only), `falcon-h2` (the same Falcon listener as `falcon-h1`, driven over
  HTTP/2: h2c with prior knowledge, or ALPN over TLS) and `async-host`
  (`ConnectRPC::Async::Host`, strict HTTP/2). Connect runs all four hosts,
  and gRPC runs `falcon-h2` and `async-host`. This list is the matrix;
  `mise run bench -- --list` prints the same cells:
  - host warm closed loop: the phase 1 warm cells, 16 bytes, 1 KiB and
    64 KiB at concurrency 1, 8 and 64 and 1 MiB at 1 and 8, in plaintext,
    with every host over TLS too in the 1 KiB groups: 22 groups and 84 runs;
  - host fresh connection: 1 KiB at concurrency 1 and 8, one group per
    protocol and concurrency, the Go driver opening one connection per call
    against every host in plaintext and TLS: 4 groups and 24 runs;
  - host YJIT on: 1 KiB, plaintext, concurrency 1 and 8, every host of the
    protocol: 4 groups and 12 runs, which share the Go references of the
    matching YJIT-off group;
  - Go references (D5), one per wire topology in each warm and
    fresh-connection group: 42 for the warm groups and 12 for the
    fresh-connection groups, so 54 runs.

  That is 174 runs per round. Hosts have no first-call groups (a first call
  under the Go driver would time Go, not Ruby), no open-loop groups and no
  CPU-contention groups, which stay rank 1's. The primary groups (D6), the
  three Connect 1 KiB warm groups, run two more rounds: 36 runs a round. At
  about 16 seconds a run, three rounds plus the primary rounds take about
  2.6 hours per Ruby, an estimate from the matrix. A gRPC-Web demonstration
  group outside the matrix, `demo-grpc-web-hosts` (binary, 1 KiB,
  concurrency 8, plaintext, `falcon-h1`, `falcon-h2` and `async-host` with
  Go references from connect-go's gRPC-Web handler), runs by name.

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
  grpc-go for native gRPC. Whether the server limited a run is never
  assumed; D5 says what evidence can show it.
- A Ruby host is measured under load from an in-repo Go driver built on the
  pinned connect-go, whose clients switch from Connect to gRPC or gRPC-Web with
  [`WithGRPC()`](https://pkg.go.dev/connectrpc.com/connect@v1.21.1#WithGRPC) or
  [`WithGRPCWeb()`](https://pkg.go.dev/connectrpc.com/connect@v1.21.1#WithGRPCWeb),
  so one driver covers every protocol and shape in D1. For HTTP/1.1 it sets
  `MaxIdleConnsPerHost` to the run's concurrency, because Go's default keeps
  only two idle connections per host and would reopen the rest during a warm
  run, and caps `MaxConnsPerHost` at the concurrency too: `net/http` races a
  new dial against a connection being returned, and phase 2 smoke runs showed
  an uncapped pool keeping that spare connection idle through the warm-up and
  first using it in the window, which fails the full-reuse rule (D3). The cap
  applies to every HTTP/1.1 driver, phase 1's included: its `go:h1-*`
  references and the Falcon watcher groups' driver. The merged phase 1
  baseline (`bench/results/2026-12-14-phase1/`) ran those with an uncapped
  pool, so a phase 1 rerun does not use the driver behind that baseline.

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
  unary, an end-of-stream message without an error for Connect streams,
  `grpc-status: 0` in the HTTP trailers for native gRPC, and `grpc-status: 0`
  in the final trailer frame of the body for gRPC-Web
  ([PROTOCOL-WEB.md](https://github.com/grpc/grpc/blob/v1.76.0/doc/PROTOCOL-WEB.md),
  `spec/grpc_web_spec.rb:51`).

The check compares against the patterns generated before the warm-up, and
it must cost the same for every variant in a group. `bench:components`
measures its time and allocations per payload size, and summaries state that
cost beside the client results it is part of. A Ruby host runs its own
request check (`bench/lib/host_check.rb`) in the Peer handler: the call id,
the declared size and the payload against the pattern for that call id. A
benchmark-only `ConnectRPC::Server` subclass records each request's encoding
at whichever core entry the host reaches (`call`, `call_stream`,
`call_grpc` or `call_grpc_web`), since core rejects a compressed request
before any handler runs; the hook count must equal the handler count, so a
host or protocol the hook misses fails. A call id that reaches the handler
twice fails the host too. `bench:components` measures the host
check too, and summaries show it beside the host results.

**Ruby drivers.** A Ruby client scenario runs in its own process under the
client's package bundle, through the package launcher, with the calling model
D1 gives each variant.

**Closed and open loop.** Open loop runs only for the groups a phase's matrix
names, in phase 1 the warm 1 KiB plaintext open-loop groups. Every other group
except the first-call groups runs closed loop.

- Closed loop: each of N workers starts its next call when the previous one
  finishes. It measures throughput at concurrency N. Its latencies are reported
  as closed-loop latency at that concurrency, which includes any queueing
  inside the client, such as `HTTP1Transport`'s leases (D1). They are never
  reported as latency under load, because a slow response delays the next
  request and hides the wait (coordinated omission, as the wrk2 README
  describes).
- Open loop: a dispatcher schedules calls at a constant rate, and each call's
  latency runs from its intended start, not its actual one, as wrk2 does.

The plan fixes what open-loop results must satisfy. Phase 1 chooses the
mechanisms and proves each property in the self-test (verification map):

- *Every call ends.* The cohort is every call whose intended start falls
  inside the window. Each call has a deadline counted from its intended
  start, and ends in exactly one outcome: completed, rejected by the
  transport, timed out at the deadline, or failed check. A failed check fails
  the run, as in closed loop. The drain after the window lasts until every
  cohort call has ended, which the deadline bounds, so no call is left
  unresolved. Phase 1 sets the deadline well above the largest closed-loop
  latency the calibration group observed, since its call count may be too
  low to show p99.9, and records it.
- *Latency is time to success.* The cohort's distribution is time to
  successful completion. A completed call succeeded before the deadline; a
  rejected or timed-out call had no success by it, even if a rejection
  returned at once. So a percentile is exact, within the histogram's bucket
  error, while completed calls fill its rank, and once unsuccessful calls
  reach it, it is shown as "no success by the deadline". The counts of each
  outcome are always shown beside the percentiles.
- *Excess load waits alike.* The worker pool that runs the calls is no
  larger than the smallest admission budget among the group's variants, such
  as the Async transports' 128 calls (D1), so a variant with a budget does
  not reject calls that another variant would queue. A call waiting for a
  free worker counts that wait.
- *Throughput is what the window completed.* Achieved throughput counts the
  calls completed inside the window over its length, and the backlog at the
  window's end is recorded. A run that falls behind and catches up during
  the drain therefore does not report the offered rate as achieved.
- *The result is facts, not a label.* A run reports its achieved throughput
  against the offered rate, its backlog at the window's end, its late starts
  with their delay, and its outcome counts. It carries no "sustained" verdict,
  because a run can complete every call within the deadline while falling
  behind; variants at one rate compare on these facts and on the percentiles
  that stay exact.
- *Connections may grow.* A connection opened during an open-loop window is
  recorded with the outcome rather than failing the run, since a pool can
  grow under a burst at any rate. In closed loop, a pooled variant in a
  full-reuse cell still opens none during its window (D1, D3).

Open-loop rates are absolute and shared by every variant in a group, so hyper
and `ThreadedTransport` are compared at the same offered load. They come from
a named calibration group, the closed-loop group with the same variants,
protocol and payload in plaintext at concurrency 64, which runs first; its
TLS variants do not count. The rates are 25%, 50% and 75% of the slowest variant's throughput in
that group's first round. The rates are recorded; they are load points
relative to the group, not targets.

**Isolation.** Client, server and load driver are separate processes on
loopback. A supervisor, `scripts/bench.rb`, starts them, pins each to a
disjoint CPU set with `taskset` when given one, as `http1_benchmark.rb` did,
and sets `GOMAXPROCS` for a Go side to the size of its CPU set so the value is
explicit and recorded. Pinning is optional because it needs a machine with
spare cores; an unpinned run is recorded as unpinned. The supervisor follows
the soak and fuzz supervisors: its own process group per side, a run deadline
and a cleanup budget, and a report even when a side hangs or fails.

**Measurement window.** Each run warms up for a fixed duration, then measures
for a fixed duration. The supervisor marks the window's start and end on every
side through a control pipe, as `http1_benchmark.rb` stopped its server through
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
- A drain deadline without per-call deadlines. Calls still outstanding at the
  drain's end have unknown latency, which leaves every percentile they could
  reach uncertain, and one stuck call reads the same as an overload.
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
  merge. A fixture of recorded samples must produce the same buckets in
  both. Reports show p50, p90, p99, p99.9 and the maximum. A run shows p99
  only with at least 1,000 calls and p99.9 only with at least 10,000. In open
  loop, the distribution is time to success (D2).
- **Concurrency observed:** the harness's outstanding calls, started and
  not finished, as their own gauge; calls admitted and calls waiting inside
  the client only where the variant exposes them, and otherwise reported as
  unknown rather than inferred; in-flight calls and open connections on the
  Go side. A Ruby host reports its handler executions in flight, and the Go
  driver its outstanding calls and open connections (dialed and not yet
  closed). All are sampled each second through the window, as RSS is. Phase 1
  names each gauge's source per variant. It shows the distinction with a Go
  server whose stream limit is set below the concurrency, so
  `ThreadedTransport` calls wait for a stream, and with an HTTP/2 run whose
  calls share one connection. Phase 5 repeats it for `HTTP1Transport`'s
  leases.
- **Connections:** two kinds of evidence, both from the Go side, the same
  way for every Go library. Totals: the server counts sockets accepted on
  its listener, and the driver counts completed dials. grpc-go never reaches
  `net/http`'s server hooks (see Verified facts), so those hooks would miss
  half of rank 1. Assignment: each measured call records which connection
  carried it and its HTTP version, for example through a connection id the
  Go server attaches at accept and returns with each response. Totals alone
  cannot show assignment: Go may hand a request a different connection from
  the one its dial opened
  ([transport.go](https://github.com/golang/go/blob/go1.27.3/src/net/http/transport.go#L141-L144)).
  The rule applies per variant, in the cells D1 names. In a full-reuse cell,
  a pooled variant's calls all use connections that were ready before the
  window, on the declared HTTP version, and the window opens none. A
  per-call variant's calls each use the connection that was opened for that
  call, after it started, and that no other call used. The evidence differs
  by side, and each run record names it. The Go driver, the Go references
  and the self-test stubs pair the client's local port with the port the Go
  server accepted (`port-paired`). Ruby clients use server-side assignment
  (`server-side`): the connection the ledger recorded for the call carried
  only that call and was accepted between the call's start and end. That
  cannot detect two overlapping per-call Ruby calls that swap connections,
  and the summary says so. Ruby hosts keep no ledger, so their runs use
  driver-side evidence (`driver-side`): the Go driver's dials, each per-call
  dial naming the call whose transport made it, and each call's local port
  from `GotConn`, plus the host's lifetime request total. A per-call call
  must use the connection its own dial opened, and each per-call dial must
  carry exactly its call, so a swap, an extra dial or an unused dial fails; a
  full-reuse cell's window dials nothing. The total the host's core entry
  hook counted must equal the driver's on-wire calls, and a mismatch names
  the side that is short. Driver-side evidence never reads the host's
  accepts. A churn cell reports its
  connections opened instead. A call that ended before reaching the wire,
  such as an immediate rejection or an open-loop call that timed out before
  dispatch, records no connection and is counted by its outcome; a call
  that reached the wire without a connection record fails the run. A run
  that measures a window and records no call, or completes none inside the
  window, fails. Go tests
  in `bench/peer/` prove totals and assignment against the real connect-go
  and grpc-go servers and the real driver.
- **CPU:** CPU time of each process over the window, as CPU seconds per 1,000
  calls and as utilization, with user and system time from
  `/proc/<pid>/stat` beside it. This
  covers every thread of the process, so hyper's Tokio threads and
  `ThreadedTransport`'s owner thread count toward their client. Phase 1
  showed that reading `/proc` from a Ruby side waits for the GVL, up to
  about 200 ms behind a busy reactor, so a Ruby side takes the per-call
  figures from `CLOCK_PROCESS_CPUTIME_ID`, which counts the same threads
  without releasing the GVL, and divides by the calls completed between the
  reads it actually made. The harness's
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
streams, counted at each sample from both sides, at two or more
counts. They report memory per connection or stream as the slope of RSS
against that count above the quiescent baseline. Their records carry zero
completed calls, and the summary reads them without a throughput.

CPU and memory come from Linux's `/proc`, so baselines run on Linux; RSS
figures are labelled as kernel-reported, since `proc_pid_status(5)` warns
that they can be inaccurate. Native memory outside Ruby's heap, such as hyper's
Rust allocations, appears only in RSS. GC counters see none of it, and reports say so beside every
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
   - core server work: `Server#call` on encoded HTTP state for Connect, as a
     host-neutral caller does (`docs/support.md:164`), and `call_grpc` over
     HTTP/2 for gRPC, the entry native hosts use, each validated on one call
     (success status and the echoed payload) before timing, so a
     measurement never times an error path;
   - the harness's call checker and the host request check.

   They are isolated observations: in a full call, cache state, GC,
   contention and overlap change what a component costs. They identify
   candidates for direct measurement, and are not subtracted from anything.
2. **Matched comparisons.** Two variants that differ in one configuration
   attribute a difference to that configuration, never to a narrower
   component. Both run in one interleaved group on the same payload and
   concurrency, and the difference must pass D6's rule. The declared pairs:
   - *connection mode*: hyper `:per_call` against hyper `:pooled`, in the
     fresh-connection groups. The modes differ in connection setup and in
     multiplexing, so the result is a connection-mode difference;
   - *TLS*: a variant's plaintext runs against its TLS runs in the same group;
   - *execution path*: a host's native path against its Rack fallback, which
     differ in routing, translation and cancellation handling.

   First calls in a new process are reported as a whole (D1).
   `PerCallTransport`, `ThreadedTransport` and `NetHTTP` differ from each
   other in more than one configuration, so they are compared as whole
   variants. A narrower claim, such as the share of a connection-mode
   difference spent in the TLS handshake, needs a direct timing or an
   ablation (item 3).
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
  other side constant, not subjects. The run metadata names them, and their
  Go reference runs appear in a "Go references" section, never in the same
  table as Ruby results.
- **Pairing results.** Throughput, latency and process CPU per call
  describe a Ruby variant within its pairing with the fixed peer: the peer's
  frame sizes, flow control and batching shape all three. Two Ruby variants
  against the same fixed peer compare as pairings.
- **Go references.** Every closed-loop group, except the first-call, CPU
  contention, YJIT and fleet (D10) groups, carries a Go-to-Go reference run for each wire
  topology its variants use: HTTP version, connection security, and pooled
  or per-call connections. A reference has the same protocol, payload,
  concurrency and CPU pinning as the Ruby variants. First-call runs time a
  first call in a new process, which a Go process does not match; CPU
  contention runs load the Ruby process on purpose; YJIT groups share the
  YJIT-off group's reference.
- **What a reference supports.** It shows what loopback, the machine and the
  harness allowed for that shape with Go on both sides, and nothing about a
  Ruby pairing. Either Go endpoint can limit it, so a Ruby result near, above
  or below the reference is not a verdict on which side limited the Ruby
  run, and it never suppresses a comparison. A finding that says the peer
  was not the limit must show it for that pairing, such as from the peer's
  CPU and in-flight calls (D3), or state that the limit is unresolved.
- **Wording.** Summaries say "the Go peer" and "the Go reference", never
  "Go is N times faster". Cross-runtime ratios are not computed.

Alternatives for detecting peer limits: per-thread CPU of the peer, which
misses work that Go spreads across OS threads; and a rerun with more peer
capacity, which cannot add capacity to a serial loop and changes connection
topology when the driver is split. Neither proves the peer was not the limit
for a given pairing, so the plan reports the Go reference and leaves that
claim to findings that show it.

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
  hash of the diff (a committed baseline must come from a clean tree); the machine label given on the command line, the CPU
  model, logical and physical core counts, SMT state, the CPU frequency
  governor where readable, memory size, kernel release and load average at
  start; the scenario, variant and every parameter in D1, the warm-up, window
  and drain durations, the open-loop rates, the round count and the seed;
- per process: its CPU affinity and `GOMAXPROCS` for Go; `RUBY_DESCRIPTION`,
  `RubyVM::YJIT.enabled?`, and the `RUBY_GC_*`, `RUBY_THREAD_TIMESLICE` and
  `MALLOC_ARENA_MAX` variables for Ruby; every gem the process loaded with its
  version, as the soak record does; OpenSSL versions; connectrpc-hyper's locked
  crate versions and runtime worker count where loaded; the Go version and
  module versions for Go.

No hostname, user name or absolute path is recorded, including in failure
messages and backtraces, which the supervisor rewrites relative to the
repository, so a results directory can
be committed as it is. Development locks are not committed and bundles resolve
the newest allowed versions (`docs/support.md:67-69`), so a later run may
resolve different versions. When a later run is read beside a committed
baseline, its summary lists every version that differs, as a note on drift;
it reports no differences across results directories.

**Repetition.** A comparison runs at least three rounds, each running every
variant of the group once in a seeded, counterbalanced order, as #279
alternated revisions. Reports show the median of each variant's runs with its minimum and
maximum. A difference is reported only when the two variants' ranges across
those rounds do not overlap; otherwise the report says it is within the
observed spread. Range overlap is a descriptive rule, not a significance
test. If the 2n runs of two variants over n rounds were exchangeable, their
ranges would fail to overlap by chance with probability 2 / C(2n, n): 10% at
three rounds and 0.8% at five. A position effect, such as a slower first run
in each round, breaks that assumption; with order drawn at random each
round, the chance rate can rise toward 2 / 2^n, 6.25% at five rounds. The
supervisor therefore counterbalances order, so each variant takes each
position as equally often as the round count allows and, for each primary
pair, each member runs before the other in as many rounds as the count
allows, since a fixed relative order would confound carryover from one with
the other. It records each run's position so a summary can show a position
effect.

Each phase names its primary comparisons in advance, each as a pair, a
scenario and one primary metric, and runs their groups for five rounds. Only
a primary comparison can carry a finding (D8). Every other comparison,
including other metrics of a primary pair, runs or reads as exploratory; an
exploratory difference can only propose a primary comparison for a later
run. The summary states how many primary comparisons it made, so a reader
can weigh chance differences across them: phase 1 makes 28 across both
Rubies. At 0.8% each, the chance of at least one chance difference is about
20% if the comparisons are independent and at most about 22% by the union
bound, even with exchangeable runs. Phase 1's primary comparisons:

- hyper `:pooled` against `ThreadedTransport` in the six warm 1 KiB
  closed-loop groups, plaintext and TLS, on throughput;
- the Falcon watcher ablation in its two groups, on server CPU per call.

Phase 2 makes 24 across both Rubies, 12 per Ruby: about 17% for at least one
chance difference if independent, at most about 19%. Each is in the three
Connect 1 KiB warm host groups (concurrency 1, 8 and 64), on server CPU per
1,000 calls:

- `falcon-h1` against `falcon-h1-rack`, plaintext and TLS: D4's execution
  path pair, which also renders as an attribution;
- `falcon-h1` against `falcon-h2`, plaintext and TLS: rank 2's HTTP/1.1 or
  HTTP/2 guidance, a comparison of whole pairings that is never attributed
  to a narrower component.

The fleet phase makes 10 across both Rubies, which D10 lists.

Results compare only within one results directory, since a machine's speed
drifts between sessions as #279 observed.

**Results.** Every run writes JSON lines to
`vendor/bench/<timestamp>-<label>/results.jsonl`: the environment records, then
one record per run and side with its counters, cohort accounting and
histogram, as the soak and fuzz campaigns write JSON lines. The supervisor
renders `summary.md` from it, also after a failed or hung run, with a
"Go references" section apart from the results. `vendor/` is already ignored
(`.gitignore:20`).

**Committed baselines.** Each phase PR commits its baseline run's
`results.jsonl` and `summary.md` under
`bench/results/<YYYY-MM-DD>-<label>/`, with its findings (D8) in
`findings.md`. Evidence runs the findings cite, such as demonstrations and
component measurements, go in sibling directories. The PR body quotes the
summary and the findings section. Other ad hoc runs stay in `vendor/bench/`.

Alternatives:

- The HdrHistogram log format. It needs a library in Ruby and in Go; the
  shared log-linear histogram is a few dozen lines in each.
- CSV. It cannot hold a histogram or nested environment fields without a
  second file.
- Not committing results (see [Settled questions](#settled-questions)).
- Confidence intervals or a bootstrap instead of range overlap. Three or
  five rounds are too few for either to mean much, and range overlap's chance
  rate and its assumption can be stated plainly.
- Five rounds for every group. That adds about two thirds to each phase's
  run time for comparisons no decision rests on.

### D7. Tasks and CI

Tasks, each non-gating and in no `test` or `verify` task:

| Task | Runs |
| --- | --- |
| `mise run bench -- SCENARIO...` | The supervisor with the named scenarios; `--list` prints them. Accepts the variant, round, pinning, YJIT and label options, and a development-only `--plant` that injects a self-test fault into every run, marks the summary as not a baseline, and is rejected before anything starts when a selected run has no side that takes it. |
| `mise run bench:load-soak` | The separate [sustained load soak](load-soak.md) uses the side supervisor, payload patterns and a dedicated Go peer mode. Its [local controls and measurements](../development.md#sustained-load-soak) stay outside the comparison matrix and CI. |
| `mise run bench:components` | D4's in-process component measurements under the core bundle. |
| `mise run bench:peer` | Downloads the module's dependencies into `vendor/interop/mod`, then vets, tests and builds the Go peer under `vendor/bench/go` with `GOFLAGS=-mod=readonly`, as the interop tasks do. The Go tests include D3's connection counts. |

`bench` depends on `bench:peer` and nothing else. Each scenario names the
package bundles its sides need, and the supervisor stops before starting
anything when one is missing, naming the setup task to run (`setup`,
`async:setup`, `falcon:setup`, `hyper:setup`, `rack:setup` or `setup:rails`). So a host
scenario never needs Rust, and a client scenario never needs Rails.

CI runs no measurement. Hosted runner hardware allocation can differ
(`docs/ci.md:466-470`), and a scheduled job would record the runners'
variation rather than the code's. CI checks the harness:

- A gating self-test, `spec/bench_harness_spec.rb`, runs in the core `specs`
  job with stub sides and no package bundle. It also checks that
  `bench/peer/go.mod` requires the same connect-go, grpc-go and protobuf
  versions as `interop/go.mod` and `interop/grpc/go.mod`.
- The core `interop` job, which already installs Go, runs `mise run
  bench:peer`, so a change that breaks the peer's build or its connection
  counts fails CI.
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
- A CI performance gate or a scheduled measurement job (D7).
- Networks other than loopback. Added latency stays with
  `async:bench:windows`.
- mTLS, proxies and `CONNECT` tunnels, multi-process scaling (Falcon worker
  counts, Puma clustered mode) and gRPC-Web text, until a decision needs them.
- Comparisons across machines or with other implementations.

### D10. Fleet scenarios: pushing to hundreds of servers

[#309](https://github.com/jimeh/connectrpc-ruby/issues/309) asks what it costs
one Ruby process to push messages to hundreds of separate servers. Two designs
do that, and they run in different places:

- **Direct calls.** The central service is the client. One connectrpc-hyper
  `Transport` makes one unary call to each server.
- **Held streams.** The central service is the host. Each server holds one
  server-streaming call open, and the host pushes messages down it.

The runs describe each design. No comparison crosses them, because which one
fits depends first on whether the central service can reach the servers.

**Common shape.** Connect with protobuf, TLS, 1 KiB messages, YJIT off, one
Ruby process under test on its own CPU set, and a Go peer for the whole fleet
on another. The fleet size N is 100, 500 or 1,000. A group holds one N, so
variants compare within one fleet size. Every fleet run raises no library
default except those listed below, and the records carry each value.

**How N servers are simulated.**

- *Direct.* One Go process listens on one ephemeral 127.0.0.1 port per server.
  hyper pools by origin, which includes the port, so each port is its own
  pool. One leaf certificate naming 127.0.0.1 serves every port, since a
  certificate does not name a port. The peer records every connection and call
  with the index of the server that accepted it. Its connection table is keyed
  by both ends of the socket, because a client's source port can repeat across
  destination ports.
- *Held.* One Go process holds N streams, each on its own `http.Transport` and
  so on its own TLS connection, without session resumption.
- *Limits.* The direct peer holds the most descriptors, N listeners and N
  connections, and a reconnecting held host can briefly hold old and new
  connections. The supervisor refuses a fleet run when the soft
  `RLIMIT_NOFILE` is below 2N + 512. Per-call runs reuse ephemeral ports
  across destinations, so N destinations do not share one range of about
  28,000. A mass reconnect sends N handshakes to one listener at once. Both
  hosts listen with Ruby's `Socket::SOMAXCONN`, which the kernel caps at
  `net.core.somaxconn`. A host that keeps accepting can manage with less, but
  a full queue would turn the result into a measure of SYN retries, so the
  reconnect group is refused when either value is below N. The environment
  record gains both values, `RLIMIT_NOFILE`, `tcp_max_syn_backlog` and the
  ephemeral port range, and each side samples its open files.

Feasibility probes on the baseline machine on 2026-12-14 held 1,000 streams on
each host and 1,000 pooled connections in hyper without an error. They ran
beside other work and are not results.

**Direct broadcasts.** K calling threads, already started, take servers from
one queue. A broadcast starts just before the first server is queued and
completes when the last of its N calls has returned, with success or an error.
That is what the application waits for, and it is the primary metric.
Broadcasts run back to back. A run reports the median, minimum and maximum
over the broadcasts that started in its window, and lets the last one finish
in the drain, so a slow broadcast is never left out. Beside it:

- the time until the last healthy server had decoded and checked its message,
  from the peer's clock, which leaves out the response and the faulty servers;
- the latency of each successful call from its own start, without its wait in
  the queue, as a histogram. Failed calls are counted by outcome instead.

Three connection states:

- *Pooled, warm.* Before the schedule starts, the client primes each healthy
  server with one checked call. Faulty servers are not called, so no dial to
  one exists when the window starts.
- *Pooled, cold.* Each broadcast uses a new `Transport`, built before its
  timer starts and closed after it stops. hyper builds its TLS configuration
  in the first dial, so that cost is inside the broadcast. The process is
  warm: hyper's runtime has started and the code is loaded.
- *Per call.* `connections: :per_call`. The client is primed here too, so a
  fault run's first broadcast does not carry one-off start-up work.

Cold is proved per call, as D3 proves a per-call connection: the server saw
the connection accepted between that call's start and end, and it carried only
that call. Warm is proved per server, as D3's full-reuse rule does: every call
of a measured broadcast, including those that end in the drain, used the one
connection that completed the priming call, and no other was accepted.

**Faulty servers.** Every 20th server, so 5%, is replaced by a faulty one for
the whole run. Both kinds stay on loopback and need no privileges:

- *Refusing:* the port is bound and never listens, so the kernel answers each
  connection attempt with a reset and no other process can take the port.
- *Not answering:* the port listens with a backlog of 0, and the peer fills its
  accept queue with one connection it never accepts. Linux then drops further
  SYNs, as a network drops them when a host is off. Accepting the connection
  and never answering was the alternative. To a call without a connection both
  end at the same deadline, and the full queue is the usual failure of an
  appliance that is powered off.

Before it reports ready, the peer dials every faulty port itself and requires a
refusal from the first kind and a 200 ms timeout from the second.

Every call in a fault run has a 1 s deadline, and the expected outcome is
checked by its cause, not only by its code, so one kind of fault cannot stand
in for the other. A refusing server gives `unavailable` caused by hyper's
`refused` failure. A silent one gives `deadline_exceeded` at the deadline. A
pooled call may also end there as `unavailable` caused by `connect_timeout`:
hyper shares one dial per origin, a call's deadline ends only its own wait, and
a later call that joins the dial ends when the dial reaches `connect_timeout`
(10 s). That outcome is accepted only when an earlier call to the same server
started the dial about 10 s before. The probes saw both outcomes, and runs
report how many calls ended in each way.

Healthy servers keep their warm connections in the pooled variant. With F
silent servers and K threads, the threads wait about F / K seconds in total,
so completion here follows from the deadline, the thread count and how the
faulty servers fall, more than from the library.

Fault runs use the pooled variant at 32 threads for every N. At N = 1,000 they
add per call, and the thread counts where they matter, which is against silent
servers. They leave out cold pooled runs: a faulty server has no connection in
either state, and the healthy groups already measure what cold adds. Every
healthy combination repeated under both faults would add 44 runs a round and
put the baseline near four hours.

**Held pushes.** The handler registers its client, sends one hello message and
then waits on a queue per stream. A publisher task in the host's reactor puts
one message on each queue. The guide's example instead keeps one shared log and
wakes every handler at once. Both wake one fiber per stream for each message.

- *Identity.* A client names itself by index and generation, counted from its
  first connection. The host keys registrations by both, and a handler that
  ends removes only its own generation, so a late cleanup cannot drop the
  stream that replaced it. `context.on_cancel` closes the queue, which wakes a
  handler whose client has gone (`docs/streaming.md`).
- *Coordination.* The Go side steers the host with unary calls on a separate
  connection that is counted apart: `confirm` asks for a broadcast to one
  generation, and `end` asks the host to finish. `end` returns once the
  publisher has published every slot, after which each handler returns
  normally. Every stream is read to its successful end-of-stream message, so
  a trailing duplicate is seen and no side waits for the other's record, and a
  stream that ends before `end` was asked for fails the run. Only streams that
  a reconnect closed on purpose are exempt.
- *What one push measures.* The host reads `CLOCK_MONOTONIC` just before it
  queues the first message, and the Go client reads the same clock when it has
  decoded the message. The two processes share one host clock, so the
  difference needs no synchronization, and a negative one fails the run. It
  covers waking the stream's fiber, encoding, TLS, HTTP/2 framing, loopback
  and Go's decoding. It leaves out a message broker and the network.
- *Schedule.* Pushes have absolute slots from the window's start, half an
  interval off the whole seconds at which the sides sample themselves. The
  publisher shares the host's reactor, so it can run late. It then publishes
  late and never skips a slot. Latency runs from the actual publication, and
  the lateness against the slot is reported beside it.
- *Broadcast.* One message to every client, one slot a second. It completes
  when the last client has decoded it, and a run reports the median over its
  slots. A broadcast that starts before the previous one completed fails the
  run, because the two would then share the figure.
- *One client.* One message to one client, 100 slots a second in turn across
  the fleet, as a latency histogram.
- *Mass reconnect.* The Go side closes every TCP connection at once and every
  client dials again at once, without jitter. That is the worst case, and the
  reason the guide asks for jitter. A cycle starts just before the first close
  and finishes when the last client has decoded the hello on its new stream.
  Then, outside the timed part, the host waits at most 10 s for the old
  handlers to end, broadcasts once to the new generation, and the cycle counts
  only when each client received that broadcast. The next cycle starts after
  it. A run reports the median over the cycles that started in its window. A
  failed attempt fails the run, since the settings leave room for every
  client. Restarting the host was the alternative. It adds the application's
  boot time, which is not the library's.

Host settings: `max_requests` and `max_connections` are 4,096, because both
defaults (128 and 1,024) are below what N = 1,000 needs. They must cover twice
the fleet, since a reconnecting client's old stream can still be counted while
its new one opens. Everything else stays at its default except `keepalive` in
idle runs.

**Idle fleets.** Each side takes its quiescent RSS before the fleet connects.
A direct run then opens one pooled connection per server, and a held run opens
every stream, and both stay idle for a 20 s window. They report RSS, the Ruby
side's open files and its CPU use. The direct group compares hyper's default,
no keepalive, with keepalive on and `permit_without_calls`. Held runs have the
host's keepalive on. The PING interval is 10 s, shorter than an application
would choose, so that at least one round of PINGs falls in the window; idle
CPU at a longer interval is lower. The Go side checks at every sample that the
same N connections are still open, and counts those that received bytes during
the window: all N with keepalive on and none without it, or the run fails. The
counter sits below TLS, so it shows idle traffic rather than PING frames. The
runs without keepalive show that nothing else causes that traffic.

Memory per server is (ΔRSS at 1,000 - ΔRSS at 100) / 900, where ΔRSS is a
run's median RSS in the window above its quiescent RSS, with the N = 500
result beside it to show a departure from a line. It is the increment for one
connected server in the whole Ruby process: connection, TLS state, and for a
held stream its fiber, queue and registration.

**Async client memory.** Two more workloads were added after the fleet baseline
for the [HTTP/2 engine gate](http2-engine.md#gono-go-gate-for-flipping-the-default),
which needs the memory of connectrpc-async's client role. They compare two
engines of that client with each other, never with hyper, and have no primary
comparison. Both run `ConnectRPC::Async::Transport` with its defaults, one per
server, in one reactor on one thread.

- *Idle connections.* `async-idle` in `fleet-idle-nN` holds one pooled
  connection to each of N servers without keepalive, under the same checks as
  the hyper entry without keepalive.
- *Held streams.* `async-streams` in `fleet-streams-nN` holds N open Connect
  server streams on N / 100 servers, so 100 on each connection. That is the
  default stream limit of this project's hosts, and the Go server sets the same
  limit. Each stream receives one checked message before the window and nothing
  moves until the window ends. Then the client cancels every stream, and a
  stream that does not end fails the run. Memory per stream is computed as it is
  per server, with N counting streams.

**Exactly once, and on the intended connections.** Both sides write what they
did, and the supervisor compares it with an expectation it derives itself from
the run's parameters: the servers or clients 0 to N - 1, the faulty indexes
and the push slots. Two sides that agree on the same omission still fail.

- *Direct.* A call id names its broadcast and its server. Each pair has exactly
  one client record and, for a healthy server, exactly one handled call in the
  peer's ledger, accepted on that server's own port. A faulty server has the
  expected error and no ledger entry. A missing pair, a repeated one, a call on
  another server's port, or a connection count other than the variant's fails
  the run and names the first server concerned.
- *Held.* Every slot has one push, with the targets the slot implies. Every
  target receives it exactly once and in order on its current generation, and
  no other client receives it. At every sample both sides count exactly the N
  expected clients, one stream each, outside reconnect cycles. Each stream has
  its own connection, so the Go side's dials equal N for each generation.
- *Held by the Async client.* Streams 0 to N - 1 are each opened once, on the
  server their number implies, and each carries its one message. Each server has
  one connection with at most 100 streams. No stream ends before the window
  does, the server counts N open streams at every sample, and no connection
  receives a byte in the window.
- The payload and encoding checks of D2 apply to every message, with
  `connect-content-encoding` read for streams. The records behind these checks
  stay out of `results.jsonl`, which keeps counts.

**What the harness gains.** Fleet groups carry their own N, warm-up and window,
and their entries carry the thread count and connection state, which are
group-wide today. A fleet run has its own reconciliation, because the existing
one requires calls inside the window, which idle and held runs do not have.
The summary gains completion time, time until every client is back and the
idle figures, and the primary rule (D6) reads the first two. The supervisor,
control protocol, ordering, environment record and existing groups stay as
they are.

**Matrix.** Per round:

| Groups | Entries per N | Runs |
| --- | --- | --- |
| `fleet-call-nN` | warm, cold and per call, each at 8, 32 and 64 threads | 27 |
| `fleet-refused-nN` | pooled at 32 threads; at N = 1,000 also per call | 4 |
| `fleet-silent-nN` | pooled at 32 threads; at N = 1,000 also pooled at 8 and 64, and per call at 32 | 6 |
| `fleet-idle-nN` | pooled, without and with keepalive; `async-idle` | 9 |
| `fleet-streams-nN` | `async-streams` | 3 |
| `push-broadcast-nN` | `async-host`, `falcon-h2` | 6 |
| `push-one-nN` | `async-host`, `falcon-h2` | 6 |
| `push-idle-nN` | `async-host`, `falcon-h2`, keepalive on | 6 |
| `push-reconnect-nN` | `async-host`, `falcon-h2` | 6 |

That is 73 runs a round. The warm-up is 3 s, since priming or connecting the
fleet happens before it. It repeats the run's own work, except in fault and
idle runs, where nothing runs. The window is 10 s, or 20 s for the silent, idle,
held-stream and reconnect groups, whose events are slower. Three rounds on two
Rubies, with two more for the primary groups, are 506 runs and 2.5 hours of
schedule. The fleet baseline ran before the Async client memory entries
existed: 67 runs a round and 470 in all, 2.3 hours of schedule, and about 2.8
hours with process start, drain and reconciliation by estimate. The smoke
runs replace that estimate. If it exceeds three hours, the groups without a
primary comparison run on Ruby 3.4.12 only, decided before the baseline starts,
so the scenarios and rounds stay whole.

**Primary comparisons**, all at N = 1,000, five per Ruby and so ten in all:

1. `fleet-call`: pooled warm against per call at 32 threads, on broadcast
   completion time;
2. `fleet-call`: pooled warm at 8 against 64 threads, on completion time;
3. `fleet-silent`: pooled at 8 against 64 threads, on completion time;
4. `push-broadcast`: `async-host` against `falcon-h2`, on completion time;
5. `push-reconnect`: `async-host` against `falcon-h2`, on time until every
   client is back.

At 0.8% each, the chance of at least one chance difference is at most about 8%,
under D6's assumption of exchangeable runs. The second and third together show what concurrency buys on a healthy loopback
fleet and what it buys when servers do not answer.

**No Go references.** A Go client or host for a fleet would be another
program to write and would support no comparison here. The records carry the
peer's CPU use instead, so a reader can see how busy it was. D5's rule on
naming the limiting side still applies.

**Overlap with rank 7 and phase 5.** This replaces two of rank 7's cells: idle
pooled hyper connections over HTTP/2, and idle server streams held on the Async
`Host` and Falcon's HTTP/2 listener. Phase 5 keeps idle connections without a
stream, Falcon HTTP/1.1 and the Rack and Rails hosts, the Async pooled clients
(beyond the memory of `Transport`, above),
plaintext, and sustained streams that carry steady traffic.

**The guide.** `docs/fleets.md` explains both designs to readers with and
without direct access to their servers. Its examples live in `examples/push/`:
`direct_sender.rb` (hyper) with `direct_appliance.rb`, and `stream_hub.rb` with
`stream_appliance.rb` (Async). The hub replays from a log instead of queueing
messages per stream, which the measured host does; both wake one fiber per
stream and send the same message. `example:verify` runs the held-stream pair,
including a dropped connection and replay. The hyper package's specs run
`direct_sender.rb` against TLS servers, since the `examples` CI job has no Rust
toolchain.

## Existing tasks

`async:bench:windows` stays as it is: it answers a tuning question through a
latency proxy that the harness does not model.

`falcon:bench:http1` stayed through phase 1, with one development-only
addition. This paragraph keeps the plan as written, and its line references
point at the script before phase 1. The script's hand-written Ruby client
measures the same host as the harness's Go driver does, so absolute numbers
will differ between the two. Phase 1 runs #279's "watcher never started"
ablation against the unpatched server through both tools on one revision.
The script has no ablation option
(`gems/connectrpc-falcon/scripts/http1_benchmark.rb:23-39`), so phase 1 adds
one. The server child it spawns (`:112`) always requires the shared
instrumentation the harness uses, which counts watcher starts, and the
option adds only the patch that disables the watcher, as it is after #279.
Both variants therefore load the same instrumentation, and only the patched
one disables the watcher, so each run shows that the
unpatched server started the watcher and the patched one did not without
the two differing in anything else. The two tools run different workloads:
the script sends a fixed 7-byte message, a 5-byte name, over 1 and 4
connections (`:23`, `:78-79`), and the harness runs its Falcon group's cells
(D1). The script reports only throughput (`:134-144`), so the cross-check
compares throughput in both tools, as an exploratory consistency check
apart from the primary server CPU comparison (D6). It compares only the sign
of the throughput difference, patched minus unpatched, and its spread, never
values, and alternates patched and unpatched invocations as #279 did. When
the difference has the same sign in both and lies outside each tool's
spread, the tools corroborate each other. Otherwise the cross-check is
reported as inconclusive, with both results, which is a valid outcome: the
remaining watcher cost may be within either tool's spread.
`docs/plans/http1-disconnect.md:426-430` keeps its numbers as history.

Phase 2's findings proposed retiring it
([`2026-12-14-phase2/findings.md`](../../bench/results/2026-12-14-phase2/findings.md#retiring-falconbenchhttp1)),
and [#318](https://github.com/jimeh/connectrpc-ruby/issues/318) removed the
task and the script. The harness covers its default run (`falcon-h1`), its
Rack fallback (`falcon-h1-rack`), its watcher ablation (`falcon-h1-16b-c1` and
`falcon-h1-16b-c8`) and its CPU pinning (`--cpus`). No harness group runs the
watcher ablation on the Rack fallback; the Rack fallback memory diagnosis
([#316](https://github.com/jimeh/connectrpc-ruby/issues/316)) needed neither
the script nor that ablation
([`2026-12-15-rack-fallback-memory/findings.md`](../../bench/results/2026-12-15-rack-fallback-memory/findings.md#retiring-falconbenchhttp1-318)).
The [development guide](../development.md#benchmarks) gives the harness
command for a quick Falcon HTTP/1.1 check.

## What the evidence proves

A baseline shows how one revision behaved on one machine, with one set of
dependencies, under synthetic loopback workloads. It supports comparisons
between variants measured in the same results directory, and attribution
through matched comparisons and ablations. Throughput, latency and process CPU
per call describe a Ruby variant paired with the fixed Go peer. Component measurements show
isolated costs, not shares of an end-to-end call. It does not predict another
machine's numbers, a real network's, or an application's whose handlers do
real work: #273 noted that a handler doing I/O sees a much smaller share of
per-request overhead. Memory figures are observations, never limits.

## Phases

Each phase is one PR, commits its baseline run (D6) and ends with findings
(D8). Phase 2 depends on phase 1, and phases 3 to 5 depend on phases 1 and 2,
because they drive Ruby hosts with phase 2's load mode. Phase 4's gRPC-Web
server streaming also needs phase 3's streaming load mode and checker. Otherwise their order
follows D1's rank. The Go `load` mode grows with the shapes each phase needs.

| Phase | Scope | Packages | Evidence |
| --- | --- | --- | --- |
| 1 | Harness: `scripts/bench.rb`, the shared Ruby histogram, record and `/proc` sampler, the call checker, the Go peer's `serve` mode and a unary `load` mode for the Go references and the Falcon group, `bench`, `bench:peer` and `bench:components` tasks, `spec/bench_harness_spec.rb`, the Go peer's tests, the `interop` job step, the `bench/` CI scope rule, a development guide section. Rank 1 scenarios; the Falcon HTTP/1.1 watcher ablation group from rank 2; every D4 component measurement except core server work | core, `connectrpc-async`, `connectrpc-falcon`, `connectrpc-hyper` (launcher commands only), workflows | Self-test planted failures; the Go tests against both Go servers; Go references; the watcher ablation through both tools (see [Existing tasks](#existing-tasks)); rank 1 baseline on both Rubies with the YJIT subset, primary groups at five rounds |
| 2 | The Go `load` mode against Ruby hosts: Connect and gRPC in the matrix, gRPC-Web unary as a demonstration (ranks 4 and 6 own its scenarios); the rest of rank 2 including the Falcon Rack fallback, with no host first-call, open-loop or CPU-contention groups; core server component measurements | `connectrpc-async`, `connectrpc-falcon` | Go references for each Ruby host and wire topology; planted host and driver faults on the real hosts; rank 2 baseline |
| 3 | Rank 3: server streaming on clients and hosts; streaming in the `load` mode | `connectrpc-async`, `connectrpc-falcon`, `connectrpc-hyper` | Rank 3 baseline |
| 4 | Rank 4 and rank 6: Rack and Rails on Puma, gRPC-Web | `connectrpc-rack`, `connectrpc-on-rails`, `connectrpc-async`, `connectrpc-falcon` | Rank 4 and 6 baselines |
| 5 | Rank 5 and rank 7: reactor and HTTP/1.1 clients, client and bidi streaming, idle connections and sustained streams | `connectrpc-async`, `connectrpc-falcon`, `connectrpc-hyper` | Rank 5 and 7 baselines; the #71 finding |
| Fleet (#309) | Rank 8: the Go peer's fleet modes, the Ruby fleet client and host sides, exactly-once reconciliation; the fleet guide and its examples. Depends on phase 2 only | `connectrpc-async`, `connectrpc-falcon`, `connectrpc-hyper` | Planted missed, duplicate and miscounted deliveries on stub and real sides; rank 8 baseline; the guide's examples run by `example:verify` and the hyper specs |

No phase changes a library's behaviour or public API. A launcher command
added to a package's `scripts/run.rb` is development tooling.

## Verification map

| Concern | Evidence |
| --- | --- |
| A broken side fails the run | `spec/bench_harness_spec.rb` for Ruby sides and `bench/peer/` Go tests for Go sides: a planted same-length payload corruption, a short stream, a wrong status, a missing gRPC status trailer and an unexpected gzip encoding each fail the run with a report naming the side; reverting the plant passes. The gRPC-Web load mode passes against connect-go's gRPC-Web handler, and against a raw handler a valid body trailer frame passes while a missing or non-zero one fails. |
| A Ruby host checks every request | The self-test's stub host runs the real `HostSide`: a corrupt response or an error status names the driver, and a corrupt request, a gzip request, requests that bypass the entry hook or a call id handled twice name the host. A call id outside the uint64 range fails the check instead of matching another call's payload. The entry hook on a real core `Server` records a gzip request that core rejects before its handler, and counts Connect and gRPC requests once each. Against each real host, `--plant driver=corrupt_request` and `--plant driver=gzip_request` fail naming the host, and `--plant server=corrupt` and `--plant server=status` fail naming the Go driver. |
| Both sides' failures are kept | A bad request that fails both sides keeps both failures and names the host, whose request check failed; a response plant still names the client. |
| Driver-side evidence assigns connections | The stub host with a stub client that records dials as the Go driver does: an overlapping swap, an extra unused per-call dial, an empty call list, host totals one short of or above the driver's, malformed host totals and a pooled dial in the window each fail; unplanted pooled and per-call runs pass. The Go tests check that each per-call dial names its call and has its call's port, that pooled dials name none, that the open-connections gauge rises with an observed dial and returns to zero after its observed close, and that an HTTP/1.1 pool of 8 workers dials at most 8 connections over repeated startups. |
| A hung side is reported | A planted side that never ends its window is killed at the run deadline, the report names it, and no process of its group survives. |
| Latency figures are right | Histogram percentiles match sorted samples within the bucket error, and a shared fixture of samples produces the same buckets in Ruby and Go. A stub server planted to pause every response once for a known time: at concurrency 1, a closed-loop run shows the pause in one call, and an open-loop run shows it in every call scheduled during the pause. |
| Open-loop accounting | A pause longer than the deadline yields timed-out calls, and a stub that rejects some calls at once yields immediate rejections; in both, ranks they reach show "no success by the deadline", lower ones stay exact, and the outcome counts add up to the cohort. A stub that falls behind during the window and completes every call within the deadline reports achieved throughput below the offered rate and a nonzero backlog, with no "sustained" label. A stub with an admission budget below the worker pool fails the self-test's pool check. |
| Order is counterbalanced (phase 2) | Over five rounds of `host-connect-1k-c8` (eight host entries and four primary pairs), each member of each pair runs before the other in 3 or 2 rounds for 20 seeds, and the same seed gives the same order. |
| Order is counterbalanced | Over five rounds of the phase 1 warm 1 KiB group (four Ruby entries, two variants in plaintext and TLS, and two Go references), each entry takes each position as equally often as five allows, each member of each primary pair runs before the other in as many rounds as five allows (3 to 2 either way, for the plaintext and the TLS pair alike), the records carry each run's position, and the same seed gives the same order. |
| References stay references | A stub variant planted above, at and below its Go reference gets the same treatment in each case: no verdict about which side limited it and no suppressed comparison; a group missing a reference renders with it marked missing; references appear only under "Go references". |
| Window counters are right | `spec/bench_harness_spec.rb` for Ruby sides and `bench/peer/` Go tests for Go sides: a stub completes a known number of calls before, inside and after marked window boundaries, and the side reports only the calls inside. The host side counts window requests and resource-interval requests the same way, at the time the handler has built the response; a response whose construction raises is not counted. |
| Selection and pinning hold | The self-test: `--variant` keeps the host entries, references and pairs a selection still needs; a host side runs under its package launcher on the server CPU set, with TLS material, YJIT in YJIT groups and plants, and the Go driver takes the driver set. A planted selection with a run no side can plant is rejected, naming the group, entries and role. The exact phase 2 inventory and its 24 primary comparisons match this plan. |
| Components measure success | `bench:components` validates one core server Connect and gRPC call before timing each and aborts otherwise. |
| Connections are counted and assigned | `bench/peer/` Go tests: a client that opens a known number of connections is counted exactly by the connect-go and grpc-go servers' accept counts and by the driver's dial count, and each call's recorded connection matches the one that carried it. In the self-test, a closed-loop full-reuse stub that opens a connection fails; a per-call stub that reuses a connection fails even when the totals match, and so does one that uses a connection opened during warm-up, or two overlapping calls that each use the connection opened for the other (port-paired evidence; a Ruby client's server-side evidence cannot detect that swap); a pooled variant in a fresh-connection group passes when it opens none; an open-loop immediate rejection with no connection record passes the connection check, and an on-wire call without one fails. |
| Concurrency is observed | Phase 1 local evidence: with a Go server stream limit below the concurrency, `ThreadedTransport` calls wait and the gauges show it, and an HTTP/2 run shows its calls on one connection. Phase 5 repeats it with `HTTP1Transport` leases all held. |
| Attribution stays declared | A stub group with a planted difference between `PerCallTransport` and `NetHTTP` stubs renders no attribution; the hyper connection-mode pair renders a labelled connection-mode difference only when both run in one group and pass D6's rule. |
| The ablation took effect | In phase 1, the shared instrumentation's watcher-start count is nonzero for every unpatched run and zero for every patched run, through both tools. |
| First calls are timed | The self-test starts 20 stub processes and records 20 first-call timings at phase 1's boundary; a process that fails before its first call fails the run. |
| Results reproduce | Two runs with the same seed run variants in the same order; the run and per-process records carry every D6 field and no hostname or path. |
| The peer builds | The `interop` job runs `bench:peer`; the self-test fails when `bench/peer/go.mod` and the interop modules require different versions. |
| A fleet push arrives exactly once (D10) | The self-test with stub sides: a skipped server, a server called twice, a call recorded on another server's port, a faulty server that succeeds, a silent server that refuses, and a healthy one that fails each fail the run and name the server; a push one client misses, receives twice, receives out of order or receives though it was not a target fails and names the client, and so do a whole broadcast missing from both sides, a target both sides leave out, and a duplicate after the last push, and either side's messages repeated under a generation that does not exist. The unplanted runs pass. Against the real sides, planted `miss` and `duplicate` faults on the direct client and on both hosts fail the same way. |
| A fleet has the intended connections and streams (D10) | The self-test: an extra connection to one server, a warm run that dials in its window, a warm connection that never completed a priming call, a cold call on a reused connection, calls in every connection state that name no known connection, calls on another server's connection, N - 1 streams, an extra stream, one client holding two streams while another has none, and an idle fleet that loses a connection each fail. For the Async client's held streams so do a missing, an extra or a repeated stream, two connections to one server, a stream that ends early or outlives its cancellation, and bytes in the window. Against the real sides, a planted extra connection and a missing stream fail. The Go tests drive the fleet modes with connect-go: calls land on the right server index, a refusing port refuses, a silent port times out a dial, the per-connection read count sees a PING, a reconnect closes and reopens every stream and releases the old transports, and a stream the host ends unasked fails the run. |
| Fleet timing is right (D10) | The self-test: a broadcast that starts in the window and ends after it is counted, one that overlaps the previous held broadcast fails, a late publisher reports its lateness and skips no slot, a receipt before its publication fails, a late cleanup of an old generation leaves the new one registered, a reconnect cycle without its confirming broadcast fails, and so do a stream without a hello and a cycle that connects before it starts or at another time than its last hello, overlaps the previous cycle, has a dial outside it or after its hello, has its confirming broadcast outside it, or follows a stream that ended before it was dropped. A window that holds no scheduled push is refused before the run. |
| Fleet results render and select (D10) | The exact fleet inventory, its per-entry settings and its 10 primary comparisons match this plan; a summary renders from a fixture of recorded fleet runs, including idle runs without calls, and a group with a failed run yields no comparison. |
| The guide's examples run (D10) | `example:verify` runs the held pair with several appliances, drops a connection and checks the replay, and restarts the hub on appliances with and without commands, which must resynchronize, and load their state only after the new hub accepted them; a hyper spec runs `direct_sender.rb` against healthy and refusing TLS servers; a root spec requires the guide's Ruby excerpts to match the example files. |
| Runner pickup | RSpec output names the self-test examples; `mise run bench -- --list` prints the phase 1, phase 2 and fleet scenarios. |
| CI selection | `spec/ci_scope_spec.rb` covers the `bench/` rule: a change only under `bench/` selects `static`, `specs` and `interop`. A phase branch that also changes `scripts/`, `mise.toml` or workflows selects more, which is expected. |
| This plan | Every cited range read against its claim; links and anchors resolve. |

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

Codex and Claude reviewed five drafts of this plan in PR #301. The review
history is in that PR; these are the outcomes that shaped the decisions:

- Attribution never subtracts component costs, and comes only from declared
  pairs in one interleaved group and from ablations.
- Open-loop runs give every call a deadline from its intended start, so every
  call ends; latency is time to success, and a rank that unsuccessful calls
  reach shows "no success by the deadline".
- Go references show what the harness allowed per wire topology and give no
  verdict on a Ruby pairing; results are framed as pairings with the fixed
  peer.
- Connections are counted at the Go side's accept and dial, which covers
  grpc-go as well as `net/http`, and each call that reached the wire records
  the connection that carried it.
- Findings rest only on predeclared five-round primary comparisons with one
  metric each, run in counterbalanced order, because range overlap at three
  rounds, or with a position effect, reports chance differences too often.
- Where earlier drafts specified mechanisms that reviews kept finding wrong,
  the plan states the property and phase 1 proves its mechanism in the
  self-test or the Go tests.
