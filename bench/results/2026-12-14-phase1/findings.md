# Phase 1 findings

These findings come from the phase 1 baseline in this directory
(`results.jsonl`, rendered as `summary.md`). It ran from revision `e25d7fb7` on
2026-12-14, 03:30Z to 09:10Z, on Ruby 3.4.12 and then Ruby 4.0.9. The machine
was a 6-vCPU KVM guest on a Ryzen 5 5600GT. The client and driver were pinned
to CPUs 1-2 and the server to CPUs 3-4. The coordinator confirmed that no other
build, test or benchmark ran during the window, and the environment record's
machine label says so. The host's resident services still ran. The load
average at the start was 3.5. The `bench` task runs the Go peer's tests and
build just before the first group, and the records do not show what else
contributed.

The supervisor passed all 1,272 runs in 88 groups, and every run passed its
call checks and connection reconciliation. Outside the CPU-contention groups,
which make the client wait for the GVL on purpose, client-side
resource-interval skew stayed within 50 ms of the window boundaries, at most
0.5% of the 10 s window, with the largest in the concurrency-64 groups.
Server-side skew stayed within about 6 ms, except at the start of the Falcon
c8 group's window, where it reached 103 ms on both Rubies.

Per D6 and D8, only the 28 predeclared five-round primary comparisons carry
findings. All 28 have non-overlapping ranges. Assuming exchangeable runs,
the chance of at least one chance difference among 28 is about 20% if the
comparisons are independent, and at most about 22% by the union bound either
way (D6). Every other difference below is exploratory. Each can only
propose a primary comparison for a later run.

## Finding 1: hyper `:pooled` against `ThreadedTransport`, warm 1 KiB

Scenario: the six warm 1 KiB closed-loop groups (Connect and gRPC, at
concurrency 1, 8 and 64), each plaintext and TLS, on both Rubies, with YJIT
off. That makes 24 primary comparisons on throughput.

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
margin by median is 151-156% at concurrency 1 on Connect, 400-466% at
concurrency 8 and 64 on Connect, and 418-551% on gRPC.

Exploratory observations from the same runs:

- Concurrency 8 and 64 are separate groups that ran one after the other, so
  their runs are not paired and the range rule does not apply between them.
  On Connect, `ThreadedTransport`'s median throughput at concurrency 64 was
  within 3% of its median at concurrency 8, slightly lower in all four cells.
  On gRPC its median rose from 8 to 64: by 9% on Ruby 3.4.12 (604 to 660
  calls/s plaintext, 581 to 633 TLS) and by 14-15% on Ruby 4.0.9 (615 to 707
  plaintext, 589 to 672 TLS).
- In every one of these cells, the `ThreadedTransport` client process used
  0.89-1.04 CPU in individual runs (cell medians 0.96-1.04), though it was
  pinned to two CPUs. The Go server used 0.15-0.39 CPU in individual runs. On
  Connect, the server never had more than 3 calls in flight in a per-second
  sample, while the client kept 8 or 64 outstanding. On gRPC at concurrency
  64, it held up to 54. hyper `:pooled`'s client used 1.54 CPU (median) at
  Connect concurrency 8 on Ruby 3.4.12.
- `ThreadedTransport`'s cell medians were 0.68-2.25 ms of client CPU per call
  (0.67-2.32 ms in individual runs). By cell median, that is 3.1-3.5 times
  hyper's on Connect and 3.6-5.5 times on gRPC. The two are compared as whole
  variants (D4), so these runs say nothing about which part of the call path
  the CPU went to.
- Under CPU contention, with four CPU-bound Ruby threads in the client
  (`contention-connect-16b-c1-tsdefault`, 16 B, 3 rounds), the
  `ThreadedTransport` p50 was 1,216 ms on Ruby 3.4.12 (1,214 ms on 4.0.9) and
  hyper's 405 ms on both. With `RUBY_THREAD_TIMESLICE=10` they were 121 ms and
  40 ms on both. The earlier spike measured 1.2 s for the prototype and
  explained it as about 12 GVL waits per call
  (`docs/plans/threaded-transport.md:115-133`). These runs do not count waits.

What it suggests:

- A documented limit. In these groups, `ThreadedTransport` completed 15-40%
  as many calls per second as hyper `:pooled` (hyper completed 2.5 to 6.5
  times as many), on both Rubies, plaintext and TLS, with YJIT off. hyper
  `:pooled` is the choice for throughput.
- Proposals, each its own issue since phase 1 changes no library code:
  - a direct measurement of `ThreadedTransport`'s per-call path, counting
    thread handoffs, reactor wake-ups and GVL waits per call, to find where
    its client CPU goes;
  - a primary comparison of `ThreadedTransport` at concurrency 8 against 64
    on Connect and on gRPC, to test whether its throughput is bounded per
    process;
  - a primary comparison of the two variants under CPU contention, at five
    rounds.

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
the ranges do not overlap in all four comparisons. Over each run's lifetime,
the unpatched server started exactly one watcher per request, and the patched
server started none.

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

- A documented limit, with no change proposed. On the harness's 16-byte
  echo, which checks the request and builds the response but does no
  application work, the parked watcher from #279 raises Falcon's server CPU
  per call by 5.6-6.6%. These runs do not measure the effect for a handler
  that does application work. The watcher gives HTTP/1.1 disconnect
  detection. Phase 2's findings propose whether to retire
  `falcon:bench:http1` (see the plan's "Existing tasks").

## Other exploratory observations

These differences carry no finding. Each proposes a primary comparison for a
later run.

- **`PerCallTransport` cost.** On Ruby 3.4.12, in `fresh-connect-1k-c1`,
  `PerCallTransport` completed 490 calls/s at 2.0 CPU s per 1,000 calls.
  `NetHTTP`, which also opens a connection per call, completed 1,706 calls/s
  at 0.54 CPU s. `PerCallTransport` did not gain from concurrency: it
  completed 464 calls/s at concurrency 8 on Connect, and 297 and 267 on gRPC
  at concurrency 1 and 8. Proposed primary comparison: `PerCallTransport`
  against hyper `:per_call` in the fresh-connection groups.
- **First call with TLS.** On Ruby 3.4.12, in `first-call-connect`, hyper's
  first TLS call in a new process took 32.6-32.8 ms in both connection modes
  (median of 60), against 1.7 ms in plaintext. `ThreadedTransport` took 18.0
  ms with TLS and 3.5 ms without. In `first-call-grpc`, hyper took 32.8 ms
  with TLS and 1.8-1.9 ms without, and `ThreadedTransport` 19.6 ms and 5.1 ms.
  The first-call groups are reported as a whole (D4). A direct timing of
  hyper's TLS client construction would show whether loading trust roots
  makes the difference.
- **YJIT.** With YJIT on Ruby 3.4.12, `yjit-connect-1k-c8` reached 2,242
  calls/s for `ThreadedTransport` and 9,748 for hyper. Without YJIT, the warm
  group reached 1,415 and 7,069. These are different groups, so the numbers
  are not paired.
- **Ruby 4.0.9 against 3.4.12.** Ruby 4.0.9's throughput median was higher
  for 53 of the 56 warm entries, for example 7,595 against 7,069 calls/s for
  hyper in `warm-connect-1k-c8`. The summary never merges results across
  Rubies, and the Rubies ran in sequence, not interleaved.

## Component measurements (D4)

`bench:components` ran on Ruby 3.4.12 from the same revision, pinned to CPUs
1-2, after the baseline. Results are in
`../2026-12-14-components/results.jsonl`. Each figure is an isolated
observation, never subtracted from or compared as a share of an end-to-end
result. CPU is thread CPU time per operation.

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

## Concurrency demonstrations

`../2026-12-14-demos/` holds the two demonstrations, run from the same
revision after the baseline.

- `demo-stream-limit`: the Go server allows 4 concurrent streams and holds
  each response for 20 ms. `ThreadedTransport` at concurrency 16 reached 177
  calls/s, against a ceiling of 200, on 1 connection. The Go server had 4
  calls in flight in 25 of its 30 per-second samples, and never more. The
  client's `pending_calls`, the calls waiting for stream capacity, was 12 in
  25 of its 30 samples and 8 in the other 5. Paired by time, 24 samples show
  both 4 in flight and 12 pending.
- `demo-one-connection`: `ThreadedTransport` and hyper `:pooled` at
  concurrency 8. Each used 1 client connection, the Go server accepted 1, and
  the client's `pending_calls` stayed at 0.

## Connection evidence

Every pooled run outside the first-call groups opened no connection inside
its measurement window. First-call runs have no measurement window; each
started 20 processes, and the server accepted 20 connections per run. In the
Falcon c8 group, the Go driver's dial records show 8-9 connections per run,
none inside the measurement window. The Go reference in the same group,
pooled HTTP/1.1 from Go's `net/http`, accepted 8-11. The records do not show
why more than 8 opened; concurrent dials while the pool fills is the likely
cause, but it is an inference. Ruby clients use server-side evidence. That
evidence cannot detect a swap between two overlapping per-call calls
(contract R1).
