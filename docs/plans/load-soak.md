# Sustained load soak

[Issue #342](https://github.com/jimeh/connectrpc-ruby/issues/342) asks how
often real socket scheduling takes the HTTP/2 paths covered by deterministic
specs. Measure one revision under repeatable loopback traffic. The
[lifecycle campaign](lifecycle-campaign.md) owns correctness and resource
retirement assertions. The [benchmarks](benchmarks.md) own comparisons.
The relay, probes and injected faults affect throughput here.

## Workloads

`mise run bench:load-soak` runs these workloads in order. Each has 64
closed-loop callers, bounded call deadlines and a separate process for each
role. Use Connect with protobuf and identity encoding.

| Client | Server | Traffic |
| --- | --- | --- |
| Async Transport | connect-go | Unary and a small share of multi-message client streams to observe refusal causes |
| Go driver | Async Host | Native unary and plain fallback responses |
| Go driver and Async Transport, 32 callers each | Falcon HTTP/2 | Native unary from both clients and Rack fallback responses to Go |
| Go driver | Falcon HTTP/1.1 Rack fallback | Steady 64 KiB unary echoes, one pooled connection per caller |

Use h2c for the first three. Mix 90% 1 KiB and 10% 64 KiB unary payloads.
Use 192 KiB responses on a dedicated fallback path for 10% of Go driver
requests over h2c. Record the actual traffic mix. Keep the last workload
free of faults and restarts to expose growth like the
[handler retention finding](../../bench/results/2026-12-15-handler-retention-fix/findings.md).

Measure 20 seconds per workload by default. For the recorded run use
`--duration 300 --roll-every 60` on Ruby 4.0.9, a total of 20 measured
minutes. Keep warm-up and cleanup separate. The short run checks operation
only. Record the seed, settings, revision and environment.

## Rolling restarts and faults

- Every 6 seconds by default, start a replacement listener inside the
  long-lived server process. Switch new dials to it through a loopback Go
  TCP relay once ready. Keep existing sockets paired, propagating half-close
  and resets. Leave clients running. Drain the old server with graceful
  GOAWAY and shutdown, using Ruby `close(grace: 3)` or Go `Shutdown` with
  a 3-second deadline followed by `Close` on expiry. Record actual timing,
  traffic on the new generation and the old generation's outcome. Finish
  the final generation separately.
- Set both peers' receive windows to 64 KiB per stream and 256 KiB per
  connection. Disable Ruby's dynamic growth. Account for the initial
  65,535 bytes when setting the Go client's connection increment. Count
  Ruby output credit waits by payload size.
- Select 0.1% of eligible calls by seed for a Go server abort before reading
  the body or a Go driver cancellation on receipt of response headers.
  This is a synthetic rate. Separate selected faults, actual injections,
  peer-observed resets by code and final call outcomes. A server abort
  sends INTERNAL_ERROR. Refusals are a distinct observation.

## Observations

Use one bench-only Ruby file for private probes. Install them only in the
soak and its checks. Validate targets before installation and keep reader
callbacks nonblocking. Use public connection observers, completion callbacks
and error causes where sufficient. What only the HTTP/2 engine knows comes from
the Async gem's private `Internal::EngineObserver`, which the probes set before
any connection exists. No production switches.

Report each count with its opportunities. Distinguish zero observations
among eligible events from no opportunities or missing instrumentation.

| Path | Observe |
| --- | --- |
| #317 | Request head writes, peer resets received and the first reset before response HEADERS during the same stream's request head write. Keep the historical key `held_reset`. The client now handles the reset immediately without buffering it. |
| #329 | Response heads and GOAWAYs overlapping a request head flush, including which streams the GOAWAY refused. |
| #334 | Count a GOAWAY refusal during a request head write only if the stream was still active when the GOAWAY arrived. Count `writer_registered` when the drained connection captures that refused head's writer. Exclude waits for accepted writes. |
| #337 | Streaming attempts, refusals and final error causes, including producer failures. |
| #282 | Fallback requests, peer resets before END_STREAM and the subset after body EOF. Distinguish other close errors. |
| #338 | Drains, active streams and outstanding fallback closes at retirement and grace expiry. Report elapsed time and last observations even if shutdown hangs. |

Use the bench side processes, control protocol, environment sanitization
and payload checks. Give the Go peer a separate soak mode. Use bounded
counters in place of per-call ledgers. Separate logical calls, unsent
reroutes and retries. Treat repeated Go connection acquisitions as attempt
evidence only to the extent verified by tests.

Stream JSONL into `vendor/bench/` and render Markdown including partial
runs. Show throughput, error rates by code and cause, drain and edge counts
by workload and generation. Sample each process once a second for RSS and
heap trends. Include Ruby live slots, old objects, GC counts and a post-load
full GC sample. On supported glibc systems record `mallinfo2` in-use, mapped
and free bytes. Mark unavailable values explicitly. RSS alone cannot
establish retention.

Record a deadline overrun before cleanup, including the last known generation
state. Distinguish a forced drain from a hung side. Bound the run and use
the bench supervisor's process-group TERM and KILL cleanup. Broken controls,
missing required observations, stalled callers and corrupt payloads
invalidate a run. Check each caller group for new call starts. More than
five sampled seconds without a new start fails the run. Separately report
intervals longer than five seconds without an increase in cumulative
successes across generations, including any observed recovery. Use only
consecutive measurement samples. A group can keep starting calls on
deadline while making no successful progress. No thresholds apply to
successes, error rates or memory growth.

Validate the recorded environment, controls, per-role samples, roll and
drain schedule, final snapshots and outcomes before accepting completion.
Require explicit observations for Ruby HTTP/2 listener gauges, including
zeros at retirement and when a connection drains or reaches grace expiry.
Omit unsupported gauges on HTTP/1.1 Rack.

## Verification

- Core RSpec exercises accounting, report parsing and incomplete or failed
  runs. Go tests cover fault selection, bounded reporting, retries, relay
  switchover, half-close and resets.
- Local preflight in the package bundles must positively exercise the probes
  over real sockets. Reuse deterministic spec scenarios where useful. Keep
  holds and their counts out of measurements. Run short smoke checks on
  Ruby 3.4.12 and 4.0.9.
- CI checks the harness and peer through existing jobs. Keep the soak and
  backend preflight local. No dispatch workflow, TLS matrix, worker scaling
  study or automated leak diagnosis.
- Commit one quiet-machine run from a clean tree under
  `bench/results/<date>-load-soak/` with its summary, findings, limitations
  and reproduction commands.
