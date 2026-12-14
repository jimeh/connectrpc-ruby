# Phase 1 findings

These findings come from the phase 1 baseline in this directory
(`results.jsonl`, rendered as `summary.md`). It ran from revision `e25d7fb7` on
2026-12-14, 03:30Z to 09:10Z, on Ruby 3.4.12 and then Ruby 4.0.9. The machine
was a 6-vCPU KVM guest on a Ryzen 5 5600GT. The client and driver were pinned
to CPUs 1-2 and the server to CPUs 3-4. The coordinator confirmed that no other
build, test or benchmark ran during the window, and the environment record's
machine label says so. The host's resident services still ran. The load
average at the start was 3.5, from the Go peer's tests and build, which the
`bench` task runs just before the first group.

The supervisor passed all 1,272 runs in 88 groups, and every run passed its
call checks and connection reconciliation. Outside the CPU-contention groups,
which make the client wait for the GVL on purpose, client-side
resource-interval skew stayed within 50 ms of the window boundaries, at most
0.5% of the 10 s window, with the largest in the concurrency-64 groups.
Server-side skew stayed within about 6 ms, except at the start of the Falcon
c8 group's window, where it reached 103 ms on both Rubies.

Per D6 and D8, only the 28 predeclared five-round primary comparisons carry
findings. All 28 have non-overlapping ranges. With 28 comparisons, the chance
of at least one chance difference is about 20% (D6). Every other difference
below is exploratory. Each can only propose a primary comparison for a later
run.

## Finding 1: hyper `:pooled` against `ThreadedTransport`, warm 1 KiB

Scenario: the six warm 1 KiB closed-loop groups (Connect and gRPC, at
concurrency 1, 8 and 64), each plaintext and TLS, on both Rubies. That makes 24
primary comparisons on throughput.

| Group | Ruby 3.4.12, hyper vs threaded (calls/s) | Ruby 4.0.9, hyper vs threaded (calls/s) |
| --- | --- | --- |
| warm-connect-1k-c1 | 2973 [2958-3013] vs 1186 [1066-1199] | 3070 [3067-3117] vs 1215 [1202-1220] |
| warm-connect-1k-c1 TLS | 2850 [2738-2898] vs 1115 [1104-1116] | 2894 [2814-2946] vs 1136 [1127-1153] |
| warm-connect-1k-c8 | 7069 [6562-7219] vs 1415 [1166-1470] | 7595 [7514-7674] vs 1479 [1462-1502] |
| warm-connect-1k-c8 TLS | 7041 [6516-7121] vs 1342 [1280-1383] | 7587 [7545-7678] vs 1378 [1352-1398] |
| warm-connect-1k-c64 | 7246 [7149-7327] vs 1387 [1372-1412] | 7734 [7673-7811] vs 1452 [1432-1457] |
| warm-connect-1k-c64 TLS | 7259 [6842-7318] vs 1303 [1283-1312] | 7673 [7629-7834] vs 1355 [1349-1362] |
| warm-grpc-1k-c1 | 2495 [2482-2526] vs 479 [475-482] | 2660 [2578-2750] vs 489 [460-505] |
| warm-grpc-1k-c1 TLS | 2424 [2348-2448] vs 452 [441-459] | 2562 [2491-2650] vs 461 [442-483] |
| warm-grpc-1k-c8 | 3526 [3470-3550] vs 604 [591-615] | 3839 [3734-3998] vs 615 [606-620] |
| warm-grpc-1k-c8 TLS | 3552 [3435-3607] vs 581 [567-593] | 3834 [3764-3902] vs 589 [578-594] |
| warm-grpc-1k-c64 | 3419 [3286-3456] vs 660 [646-684] | 3732 [3656-3787] vs 707 [694-720] |
| warm-grpc-1k-c64 TLS | 3460 [3419-3517] vs 633 [632-655] | 3762 [3738-3808] vs 672 [668-688] |

Each cell gives the median across five rounds, with the range in brackets. In
every comparison, hyper `:pooled` is higher and the ranges do not overlap. The
margin by median is 151-155% at concurrency 1 on Connect, 400-466% at
concurrency 8 and 64 on Connect, and 418-551% on gRPC.

What it shows beyond the primary metric (exploratory):

- `ThreadedTransport` stops scaling at concurrency 8. Its throughput at 64 is
  within a few percent of its throughput at 8: about 1,400 calls/s on Connect
  and 600-700 on gRPC. The Go reference over the same h2 topology reached
  14,500-21,800 calls/s.
- At that plateau, its client uses one CPU. At concurrency 8, Ruby 3.4.12
  completes 1,415 calls/s at 0.705 CPU s per 1,000 calls, which is 0.998 CPU,
  and gRPC completes 604 calls/s at 1.695 CPU s, which is 1.02 CPU. The client
  was pinned to two CPUs. hyper `:pooled` used 7,069 calls/s at 0.217 CPU s,
  which is 1.53 CPU. The `ThreadedTransport` client's throughput is therefore
  bounded by its per-call CPU on the one thread that holds the GVL.
- Its per-call CPU is 3.3 times hyper's on Connect and 4.1 times on gRPC.
  `bench:components` measured the shared core client path, a `Client` call
  through an in-process transport, at 31 µs per 1 KiB call in isolation. The
  two variants are compared as whole variants (D4), so this attributes no
  share of the difference to any component.
- Under CPU contention, with four CPU-bound Ruby threads in the client and
  Ruby's default 100 ms thread timeslice (`contention-connect-16b-c1-tsdefault`),
  the `ThreadedTransport` p50 is 1,216 ms and hyper's is 405 ms. One wait for
  the GVL behind the four threads takes about 400 ms, so `ThreadedTransport`
  waits about three times per call and hyper once. This matches the 1.2 s
  serial calls of the earlier spike. With `RUBY_THREAD_TIMESLICE=10` the two
  become 121 ms and 40 ms.

What it suggests:

- A documented limit. `ThreadedTransport` serves synchronous callers at up to
  about 1,400 Connect or 600 gRPC calls per second per process on this
  machine. It waits for the GVL about three times per call when other Ruby
  threads compete for CPU. hyper `:pooled` is the choice for throughput.
- A proposal: directly measure `ThreadedTransport`'s per-call path (thread
  handoffs, the reactor's wake-ups, gRPC trailer handling) to find where its
  0.7-1.7 ms of CPU per call goes. Phase 1 changes no library code, so this
  becomes its own issue.

## Finding 2: Falcon HTTP/1.1 watcher ablation

Scenario: `falcon-h1-16b-c1` and `falcon-h1-16b-c8`, with the Go driver
sending 16-byte Connect calls over pooled HTTP/1.1 to Falcon's native route,
on both Rubies. That makes 4 primary comparisons on server CPU per 1,000 calls.
`falcon-native-no-watcher` adds only the patch that keeps the HTTP/1.1 watcher
from starting (#279's ablation). Both variants load the same instrumentation.

| Group | Ruby 3.4.12, watcher vs none (CPU s/1000 calls) | Ruby 4.0.9, watcher vs none (CPU s/1000 calls) |
| --- | --- | --- |
| falcon-h1-16b-c1 | 0.4177 [0.4158-0.4224] vs 0.3935 [0.3873-0.4003] | 0.3935 [0.3903-0.4041] vs 0.3708 [0.3569-0.3767] |
| falcon-h1-16b-c8 | 0.3304 [0.3266-0.3375] vs 0.3129 [0.3097-0.3180] | 0.3075 [0.2984-0.3153] vs 0.2883 [0.2857-0.2917] |

With the watcher, server CPU per call is higher by 5.6-6.6% (by median), and
the ranges do not overlap in all four comparisons. The instrumentation shows
the cause. Over each run's lifetime, the unpatched server started exactly one
watcher per request, and the patched server started none.

Throughput cross-check through both tools (exploratory, and only the sign and
spread of the patched-minus-unpatched difference):

| Tool | Ruby | Concurrency | Unpatched | Patched | Sign |
| --- | --- | --- | --- | --- | --- |
| harness, Go driver, 5 rounds | 3.4.12 | 1 | 2186 [2172-2211] | 2341 [2295-2366] | patched higher, no overlap |
| harness, Go driver, 5 rounds | 3.4.12 | 8 | 3022 [2960-3054] | 3194 [3144-3226] | patched higher, no overlap |
| harness, Go driver, 5 rounds | 4.0.9 | 1 | 2311 [2265-2336] | 2472 [2432-2559] | patched higher, no overlap |
| harness, Go driver, 5 rounds | 4.0.9 | 8 | 3250 [3171-3326] | 3460 [3426-3496] | patched higher, no overlap |
| `falcon:bench:http1`, 3 alternating pairs | 3.4.12 | 1 connection | 3561-3588 | 3829-3915 | patched higher, no overlap |
| `falcon:bench:http1`, 3 alternating pairs | 3.4.12 | 8 connections | 4446-4559 | 4634-4700 | patched higher, no overlap |

The script rows show the range of each invocation's median across 5 runs, in
requests/s. Its individual runs did not overlap either: 3363-3653 against
3795-3984 on one connection, and 4335-4595 against 4624-4742 on eight. The
script ran right after the baseline, on the same revision and CPU pinning,
with `--connections 1,8` to match the harness's groups. Its watcher counts
were 20,000 starts per unpatched run and 0 per patched run. The difference
has the same sign in both tools and lies outside each tool's spread, so the
tools corroborate each other.

What it suggests:

- A documented limit. On a no-op 16-byte echo, the parked watcher from #279
  still costs about 6% of Falcon's server CPU per call, and 6-7% of
  throughput as the Go driver measures it. Real handlers do more work per
  call, so the share in an application will be smaller. The watcher gives
  HTTP/1.1 disconnect detection, so this proposes no change to it. Phase 2's
  findings propose whether to retire `falcon:bench:http1` (see the plan's
  "Existing tasks").

## Exploratory observations

These differences carry no finding. Each proposes a primary comparison for a
later run.

- **`PerCallTransport` cost.** On Ruby 3.4.12, in `fresh-connect-1k-c1`, `PerCallTransport`
  completed 490 calls/s at 2.0 CPU s per 1,000 calls. `NetHTTP`, which also
  opens a connection per call, completed 1,706 calls/s at 0.54 CPU s.
  `PerCallTransport` did not gain from concurrency: it completed 464 calls/s
  at concurrency 8 on Connect and 267 on gRPC. Proposed primary comparison:
  `PerCallTransport` against hyper `:per_call` in the fresh-connection
  groups.
- **First call with TLS.** On Ruby 3.4.12, hyper's first TLS call in a new
  process took 32.6-32.8 ms in both connection modes (median of 60), against
  1.7 ms in plaintext. `ThreadedTransport` took 18.0 ms with TLS, against 3.5
  ms without. The first-call groups are reported
  as a whole (D4). A direct timing of hyper's TLS client construction would
  show whether the difference is loading trust roots.
- **YJIT.** With YJIT on Ruby 3.4.12, `yjit-connect-1k-c8` reached 2,242
  calls/s for `ThreadedTransport` and 9,748 for hyper. Without YJIT, the warm
  group reached 1,415 and 7,069. These are different groups, so the numbers
  are not paired.
- **Ruby 4.0.9 against 3.4.12.** Ruby 4.0.9's throughput median was higher for
  51 of the 56 warm entries, for example 7,595 against 7,069 calls/s for
  hyper in `warm-connect-1k-c8`. The
  summary never merges results across Rubies, and the Rubies ran in
  sequence, not interleaved.

## Component measurements (D4)

`bench:components` ran on Ruby 3.4.12, pinned to CPUs 1-2, after the
baseline. Results are in `../2026-12-14-components/results.jsonl`. Each figure is
an isolated observation and is never subtracted from an end-to-end result.
CPU is thread CPU time per operation.

| Component | 16 B | 1 KiB | 64 KiB | 1 MiB |
| --- | --- | --- | --- | --- |
| protobuf encode | 0.28 µs | 0.66 µs | 15.6 µs | 282 µs |
| protobuf decode | 1.27 µs | 1.49 µs | 13.5 µs | 249 µs |
| ProtoJSON encode | 0.30 µs | 4.17 µs | 194 µs | 3,156 µs |
| ProtoJSON decode | 1.57 µs | 6.05 µs | 200 µs | 2,966 µs |
| envelope frame | 2.97 µs | 3.22 µs | 37.7 µs | 472 µs |
| envelope read | 4.26 µs | 4.67 µs | 44.3 µs | 444 µs |
| gzip encode | 4.64 µs | 17.7 µs | 229 µs | 3,740 µs |
| gzip decode | 2.92 µs | 5.49 µs | 45.8 µs | 640 µs |
| core client call | 29.1 µs | 31.3 µs | 69.5 µs | 667 µs |
| harness checker | 0.11 µs | 0.11 µs | 0.12 µs | 0.20 µs |

The harness's own call checker costs about 0.11 µs per call, under 0.1% of
the fastest measured Ruby call.

## Concurrency demonstrations

`../2026-12-14-demos/` holds the two demonstrations, run after the baseline
on the same revision.

- `demo-stream-limit`: the Go server allows 4 concurrent streams and holds
  each response for 20 ms. `ThreadedTransport` at concurrency 16 reached 177
  calls/s, against a ceiling of 200. In each per-second sample, the Go server
  had at most 4 calls in flight on 1 connection. The client's
  `pending_calls` showed the other 12 waiting for stream capacity.
- `demo-one-connection`: `ThreadedTransport` and hyper `:pooled` at
  concurrency 8. Each used 1 client connection, the Go server accepted 1, and
  the client's `pending_calls` stayed at 0.

## Connection evidence

Every pooled run opened no connection inside its measurement window. The
pooled HTTP/1.1 groups at concurrency 8 accepted 8-11 connections each. Go's
`net/http` and the driver dial concurrently while the pool fills during
warm-up, and the pool closes the extra idle connections. Ruby clients use
server-side evidence. That evidence cannot detect a swap between two
overlapping per-call calls (contract R1).
