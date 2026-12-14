# Phase 2 findings

These findings come from the phase 2 baseline in this directory
(`results.jsonl`, rendered as `summary.md`). It ran from revision `9553c5bb` on
2026-12-14, 12:05Z to 17:39Z, on Ruby 3.4.12 and then Ruby 4.0.9. The machine
was a 6-vCPU KVM guest on a Ryzen 5 5600GT, the same one as phase 1. The Go
driver was pinned to CPUs 1-2 and the Ruby host to CPUs 3-4. The coordinator
confirmed that no other build, test or benchmark of this project ran during
the window. The host's resident services still ran. A load probe took the
one-minute load average every minute, from the start of the baseline to the end
of the component run: median 2.3, 95th percentile 3.1 and maximum 3.9 over
338 samples, including the benchmark's own load. The probe's log is not
committed.

The supervisor passed all 1,188 runs in 60 groups, and every run passed its
call checks, its connection reconciliation and, for a Ruby host, the check that
the host's request total equals the driver's on-wire calls.

Per D6 and D8, only the 24 predeclared five-round primary comparisons carry
findings. All 24 are on server CPU per 1,000 calls, with Connect and 1 KiB
messages, and all 24 have non-overlapping ranges. Assuming exchangeable runs,
the chance of at least one chance difference among 24 is about 17% if the
comparisons are independent, and at most about 19% by the union bound either
way (D6). Every other difference below is exploratory. Each can only propose a
primary comparison for a later run.

Every host is one process with its documented defaults, serving an echo handler
that does no application work. An application's own handler work adds to the
CPU per call and makes these differences a smaller share of it.

## Finding 1: Falcon's native route against its Rack fallback

Scenario: the three warm Connect 1 KiB groups over HTTP/1.1, plaintext and TLS,
YJIT off. `falcon-h1` serves the call on Falcon's native route.
`falcon-h1-rack` serves the same handler through `ConnectRPC::Rack` as Falcon's
fallback application. Each cell gives the median CPU seconds per 1,000 calls
across five rounds, with the range in brackets.

| Group | Ruby 3.4.12, `falcon-h1` vs `falcon-h1-rack` | Higher by | Ruby 4.0.9, `falcon-h1` vs `falcon-h1-rack` | Higher by |
| --- | --- | --- | --- | --- |
| host-connect-1k-c1 | 0.439 [0.436-0.445] vs 0.528 [0.525-0.539] | 20.2% | 0.415 [0.414-0.419] vs 0.504 [0.496-0.512] | 21.4% |
| host-connect-1k-c1 TLS | 0.480 [0.468-0.485] vs 0.566 [0.556-0.568] | 17.9% | 0.461 [0.454-0.465] vs 0.544 [0.540-0.550] | 17.9% |
| host-connect-1k-c8 | 0.353 [0.345-0.355] vs 0.425 [0.414-0.433] | 20.4% | 0.331 [0.327-0.336] vs 0.400 [0.388-0.410] | 20.9% |
| host-connect-1k-c8 TLS | 0.383 [0.381-0.394] vs 0.466 [0.459-0.501] | 21.5% | 0.363 [0.354-0.375] vs 0.434 [0.426-0.445] | 19.6% |
| host-connect-1k-c64 | 0.355 [0.352-0.368] vs 0.483 [0.456-0.580] | 35.8% | 0.334 [0.330-0.337] vs 0.499 [0.423-0.508] | 49.3% |
| host-connect-1k-c64 TLS | 0.391 [0.384-0.407] vs 0.495 [0.483-0.534] | 26.8% | 0.372 [0.362-0.378] vs 0.478 [0.460-0.510] | 28.3% |

In all 12 comparisons the Rack fallback uses more server CPU per call: 18-22%
more at concurrency 1 and 8, and 27-49% more at concurrency 64. This is the
declared execution-path pair (D4), so the difference belongs to the path as a
whole: routing, Rack translation and cancellation handling together. The runs
do not say how much each contributes.

Exploratory observations from the same runs:

- The fallback's result varies much more at concurrency 64. On Ruby 3.4.12 in
  plaintext its five runs cover 0.456-0.580, against 0.352-0.368 for the native
  route. On Ruby 4.0.9 they cover 0.423-0.508 against 0.330-0.337. In the
  three-round 64 KiB group at concurrency 64, one Ruby 4.0.9 run used 1.012 and
  the other two 0.626 and 0.638. The size of the concurrency 64 difference is
  therefore less certain than its direction.
- In some fallback runs the process's memory grew steadily through the window.
  The clearest is the run at 1.012: its RSS rose every second, from 608 to
  1,330 MiB over 8.7 seconds, while the other two rounds peaked at 215 and
  236 MiB. If calls completed at a steady rate, that is about 86 KiB for each
  one, with 64 KiB messages. Its resource interval recorded six major GCs and
  ended with 2.0 million live heap slots, against about 0.2 million in the
  other rounds. GC took 0.27 ms per call against 0.05.
  In the 1 MiB group at concurrency 8 on Ruby 4.0.9, one round rose from 267 to
  1,395 MiB, dropped to 455 and rose again to 1,483. The two slowest Ruby
  3.4.12 runs at 1 KiB and concurrency 64 peaked at 216 and 235 MiB, against
  62-69 MiB in the other three.
- RSS grew by more than 50 MiB inside the window in 14 of the fallback's 144
  runs, 5 of `falcon-h1`'s 144 (all at 1 MiB), 2 of `falcon-h2`'s 264 and none
  of `async-host`'s 264. The records do not show what holds the memory or
  whether it is released after the load stops. Growth does not explain all of
  the spread: on Ruby 4.0.9 at 1 KiB and concurrency 64, the slowest plaintext
  run had the lowest peak RSS.
- The fallback allocates 67-78 more objects per call in the warm 1 KiB groups
  (for example 649 against 571 at concurrency 1 on Ruby 3.4.12).
- The other payloads, the fresh-connection groups and the YJIT groups show the
  same direction, from 7% to 47% higher across both Rubies.

What it suggests:

- A documented limit. Serving RPCs on Falcon's native route costs less server
  CPU than mounting `ConnectRPC::Rack` as the fallback application. The Falcon
  README could say so where it describes `rack_app`.
- A proposal, ahead of the others here: a primary comparison of `falcon-h1`
  against `falcon-h1-rack` on RSS growth across the window, at 64 KiB with
  concurrency 64 and at 1 MiB with concurrency 8, with a window much longer
  than this baseline's 10 s. A diagnosis beside it would check whether the
  memory is still reachable, what holds it if so, and whether it is released
  when the load stops.

## Finding 2: Falcon over HTTP/1.1 against HTTP/2

Scenario: the same groups, with `falcon-h1` against `falcon-h2`, the same
Falcon listener and native route over the other HTTP version. The driver keeps
one HTTP/1.1 connection per concurrent call, and one HTTP/2 connection for all
of them.

| Group | Ruby 3.4.12, `falcon-h1` vs `falcon-h2` | Higher by | Ruby 4.0.9, `falcon-h1` vs `falcon-h2` | Higher by |
| --- | --- | --- | --- | --- |
| host-connect-1k-c1 | 0.439 [0.436-0.445] vs 0.708 [0.702-0.737] | 61.2% | 0.415 [0.414-0.419] vs 0.684 [0.675-0.689] | 64.6% |
| host-connect-1k-c1 TLS | 0.480 [0.468-0.485] vs 0.780 [0.771-0.793] | 62.5% | 0.461 [0.454-0.465] vs 0.739 [0.732-0.766] | 60.3% |
| host-connect-1k-c8 | 0.353 [0.345-0.355] vs 0.567 [0.544-0.582] | 60.5% | 0.331 [0.327-0.336] vs 0.525 [0.514-0.538] | 58.8% |
| host-connect-1k-c8 TLS | 0.383 [0.381-0.394] vs 0.616 [0.606-0.645] | 60.7% | 0.363 [0.354-0.375] vs 0.576 [0.562-0.594] | 58.9% |
| host-connect-1k-c64 | 0.355 [0.352-0.368] vs 0.614 [0.603-0.623] | 72.8% | 0.334 [0.330-0.337] vs 0.605 [0.584-0.608] | 81.0% |
| host-connect-1k-c64 TLS | 0.391 [0.384-0.407] vs 0.655 [0.653-0.669] | 67.7% | 0.372 [0.362-0.378] vs 0.629 [0.623-0.639] | 69.0% |

In all 12 comparisons HTTP/2 uses more server CPU per call: 59-65% more at
concurrency 1 and 8, and 68-81% more at concurrency 64. This compares two whole
pairings. The HTTP version and the driver's framing differ, and at concurrency 8
and 64 so does the number of connections, so the difference is not attributed to
anything narrower.

Exploratory observations from the same runs:

- Throughput follows. On Ruby 3.4.12 in plaintext, `falcon-h1` completed 2,079,
  2,827 and 2,817 calls/s at concurrency 1, 8 and 64, and `falcon-h2` 1,346,
  1,764 and 1,628.
- At concurrency 64 the HTTP/1.1 runs held 64 connections and the HTTP/2 runs
  one.
- The same direction holds for every other payload, and for fresh connections,
  where HTTP/2 used 63-121% more server CPU.
- With YJIT the difference was 53-54% at concurrency 1 and 39-42% at
  concurrency 8.

What it suggests:

- Guidance for `docs/support.md` or the Falcon README. For Connect unary calls
  from a client that can hold one connection per concurrent call, HTTP/1.1
  costs a Falcon worker less CPU per call than HTTP/2. HTTP/2 remains necessary
  for native gRPC and bidirectional streaming, and it needs far fewer
  connections. These runs use loopback, so they say nothing about networks
  where connection setup or latency matters.

## Where the limit was

At concurrency 8 and 64, every warm Ruby host run used 0.98-1.00 CPU, one busy
Ruby thread, though the host was pinned to two CPUs. The Go driver used
0.17-0.58 CPU of its two. The host process's CPU therefore set the pace in
those groups, and their throughput is close to the inverse of the CPU per call.
At concurrency 1 the host used 0.82-0.98 CPU and the driver 0.23-0.52. The two
take turns in a serial loop, so the pace there belongs to the pairing and the
limit is unresolved.

The hosts' per-second samples never show more than one handler in progress,
because the echo handler runs to completion without yielding. The records do
not show where the driver's other outstanding calls were: before their handler,
or after it with the response on its way.

## Other exploratory observations

These differences carry no finding. Figures are medians of server CPU seconds
per 1,000 calls unless stated otherwise. Where the text compares two groups,
their runs are not paired and the range rule does not apply.

- **Async `Host` against Falcon HTTP/2.** The two are close. In most groups the
  `async-host` median is up to 10% lower, often with overlapping ranges. It is
  higher without overlap only for Connect at 1 MiB on Ruby 3.4.12, by 19% at
  both concurrencies (4.84 against 4.08 at concurrency 1). There it ran 72
  major GCs per 1,000 calls against 2 for `falcon-h2`, and spent 0.98 ms of GC
  time per call against 0.24. On Ruby 4.0.9 it ran none at concurrency 1 and
  used 4% less CPU than `falcon-h2`. Proposed: a primary comparison of the two
  hosts at 1 MiB, with GC figures, on both Rubies.
- **Native gRPC against Connect on the same HTTP/2 host.** gRPC used more CPU
  per call in every size. For `falcon-h2` at concurrency 1 on Ruby 3.4.12 it
  was 1.04 against 0.71 at 1 KiB, and 13.5 against 4.08 at 1 MiB, with 7,464
  against 1,649 objects allocated per call. Proposed: a primary
  comparison of gRPC against Connect on the same HTTP/2 host at 1 MiB, in one
  interleaved group, on server CPU per 1,000 calls.
- **Fresh connections.** At 1 KiB and concurrency 1 on Ruby 3.4.12, one
  connection per call cost `falcon-h1` 0.76 and `falcon-h2` 1.56 in plaintext,
  and 1.34 and 2.21 with TLS. The plaintext warm groups used 0.44 and 0.71.
- **TLS.** On warm connections TLS added 3-12% where the ranges did not
  overlap. They overlapped for `falcon-h1-rack` at concurrency 64 on both
  Rubies and for both gRPC hosts at concurrency 64 on Ruby 3.4.12. On fresh
  connections it added 29-78%.
- **YJIT.** On Ruby 3.4.12 `falcon-h1` used 0.27 at concurrency 1 and 0.22 at
  concurrency 8 with YJIT, against 0.44 and 0.35 without. `falcon-h2` used 0.42
  and 0.31 against 0.71 and 0.57.
- **Ruby 4.0.9 against 3.4.12.** The Ruby 4.0.9 median was lower for 111 of the
  120 host entries. The summary never merges results across Rubies, and the
  Rubies ran in sequence, not interleaved.

## Component measurements (D4)

`bench:components` ran on Ruby 3.4.12 from the same revision, pinned to CPUs
1-2, after the baseline. Results are in
`../2026-12-14-phase2-components/results.jsonl`, which also repeats phase 1's
components. Phase 2 adds the rows below. Each figure is an isolated
observation, never subtracted from or compared as a share of an end-to-end
result. Times are thread CPU time per operation.

| Component | 16 B | 1 KiB | 64 KiB | 1 MiB |
| --- | --- | --- | --- | --- |
| core server Connect (`Server#call`) | 25.3 µs | 27.7 µs | 115 µs | 1,212 µs |
| core server gRPC (`call_grpc`) | 65.8 µs | 70.6 µs | 179 µs | 1,716 µs |
| host checker | 1.28 µs | 1.29 µs | 2.28 µs | 24.1 µs |

| Allocated objects per operation | 16 B | 1 KiB | 64 KiB | 1 MiB |
| --- | --- | --- | --- | --- |
| core server Connect | 57 | 56 | 60 | 120 |
| core server gRPC | 140 | 139 | 154 | 394 |
| host checker | 2 | 2 | 2 | 2 |

Every host runs the same request check on the same payload pattern, so every
host figure above includes that work.

## gRPC-Web demonstration

`../2026-12-14-phase2-demos/` holds `demo-grpc-web-hosts`, run from the same
revision after the baseline on Ruby 3.4.12: binary gRPC-Web unary, 1 KiB,
concurrency 8, plaintext, three rounds. It shows that the load mode drives
gRPC-Web against all three native hosts, and all 15 runs passed. Phase 4 owns
the gRPC-Web measurements, so it carries no comparison.

| Host | Throughput (calls/s) | Server CPU s per 1,000 calls |
| --- | --- | --- |
| `falcon-h1` | 1,369 [1,341-1,412] | 0.731 [0.708-0.742] |
| `falcon-h2` | 1,146 [1,142-1,175] | 0.873 [0.851-0.876] |
| `async-host` | 1,189 [1,185-1,196] | 0.840 [0.834-0.844] |

## Connection evidence and timing

- No warm run opened a connection inside its measurement window. Each HTTP/1.1
  run used exactly as many connections as its concurrency, and each HTTP/2 run
  used one. In the fresh-connection groups every call had its own connection.
- The HTTP/1.1 driver now caps its pool at the concurrency. Without the cap,
  Go's client can dial a spare connection that first carries a call inside the
  window, which failed 2 of 37 trial runs. Phase 1's Falcon group ran without
  the cap.
- The hosts read their counters up to 113 ms after the window's start and up to
  76 ms after its end, at most 1.1% of the 10 s window. The meter thread waits
  for the GVL behind the busy reactor thread. CPU, GC and allocation figures
  divide by the calls completed between the two reads, so the delay does not
  bias them. The Go processes' reads stayed within 12 ms.

## Retiring `falcon:bench:http1`

The plan asks phase 2 to propose whether to keep the script. The proposal is to
retire it, in its own issue and pull request. The harness now covers the same
modes at its own concurrencies (1, 8 and 64), with a checked response, server
CPU and an environment record:

| Script | Harness |
| --- | --- |
| default run | `host-connect-*`, `falcon-h1` |
| `--fallback` | `host-connect-*`, `falcon-h1-rack` |
| `--no-watcher` | `falcon-h1-16b-c1` and `falcon-h1-16b-c8` |
| `--server-cpu`, `--client-cpu` | `--cpus` |

For a quick check, `mise run bench -- --rounds 1 --warmup 1 --window 2
--variant falcon-h1 host-connect-16b-c1` takes the script's place. Retiring it
gives up at least:

- a second, independent HTTP/1.1 client that needs no Go build, which phase 1
  used to corroborate the watcher ablation;
- its workload: a fixed number of requests with a 7-byte message, over any
  number of connections (1 and 4 by default);
- the watcher ablation on the Rack fallback, `--fallback --no-watcher`, which
  no harness group runs.

`docs/plans/http1-disconnect.md` would keep its recorded numbers as history.

## What this baseline does not cover

- The cost of cancellation tokens, which rank 2 names beside the watcher, was
  not measured on its own. It is part of every host figure.
- Hosts have no first-call, open-loop or CPU-contention groups (D1), so the
  latencies in `summary.md` are closed-loop figures.
- Each host ran as one process. Nothing here describes several Falcon workers.

Phase 1 also proposed work on the rank 1 clients, which phase 2 does not cover
and which stays open: a per-call measurement of `ThreadedTransport`, its
throughput at concurrency 8 against 64 and under CPU contention as primary
comparisons, `PerCallTransport` against hyper `:per_call`, and a direct timing
of hyper's TLS client construction.
