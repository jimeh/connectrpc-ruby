# Fleet findings

These findings come from the fleet baseline in this directory (`results.jsonl`,
rendered as `summary.md`), which follows D10 of [the
plan](../../../docs/plans/benchmarks.md#d10-fleet-scenarios-pushing-to-hundreds-of-servers).
It ran from revision `d9eb1728` on 2026-12-14 21:55Z to 2026-12-15 00:29Z, on
Ruby 3.4.12 and then Ruby 4.0.9. The machine was the 6-vCPU KVM guest on a Ryzen
5 5600GT that phases 1 and 2 used. The Ruby process under test and the Go peer
each had two CPUs of their own: the Ruby client and the Go subscriber CPUs 1-2,
the Go server fleet and the Ruby host CPUs 3-4. The coordinator confirmed that
no other build, test, benchmark or review ran during the window. The host's
resident services still ran. Unlike phase 2, no load probe ran beside this
baseline. The environment record has the load average at the start, 1.96, which
includes the resident services. What argues against interference is the spread:
each pair of variants ran interleaved, and the ranges across rounds stayed
narrow, for example 7,055.2-7,058.3 ms for one silent group.

Everything ran on loopback, over TLS, with Connect, protobuf and 1 KiB
messages. The handlers do no application work. Network round trips, a message
broker and the application's own work all add to these figures.

The supervisor passed all 470 runs in 48 groups. Every run passed its
exactly-once reconciliation: each server or client received each message once,
on the connection or stream generation its variant implies, and each faulty
server failed the way its fault requires.

Per D6 and D8, only the 10 predeclared five-round primary comparisons carry
findings, five on each Ruby. Six have ranges that do not overlap, the same three
pairs on both Rubies. Assuming exchangeable runs, two groups of five runs fail
to overlap by chance with probability 2/252, so the chance of at least one
chance difference among the 10 is about 7.6% if they are independent, and at
most 7.9% by the union bound. Every other difference below is exploratory and
can only propose a comparison for a later run. No comparison crosses the two
designs, because the network decides between them first (D10).

## Finding 1: pooled connections against a connection per call

Scenario: `fleet-call-n1000`, one hyper `Transport` broadcasting to 1,000
healthy servers from 32 threads. `hyper-warm-t32` keeps one pooled connection
per server, primed before the window. `hyper-per-call-t32` uses
`connections: :per_call`. The metric is the time from queuing the first server
to the last call's return, as the median over a run's broadcasts and then over
five rounds.

| Ruby | `hyper-warm-t32` | `hyper-per-call-t32` | Warm lower by |
| --- | --- | --- | --- |
| 3.4.12 | 143.1 ms [139.8-146.3] | 372.2 ms [365.4-402.1] | 61.6% |
| 4.0.9 | 144.0 ms [137.6-145.7] | 375.4 ms [371.0-389.5] | 61.6% |

On loopback, a new TLS connection for each call made a broadcast to 1,000
servers about 2.6 times as long as a broadcast over open connections. A
network adds a round trip or more to each new connection, which per-call runs
pay on every call.

Exploratory observations from the same groups:

- The open connections have a price. At 1,000 servers the warm sender held 1,009
  open files and peaked at 134 MB RSS on Ruby 3.4.12. The per-call sender held
  41 and peaked at 54 MB.
- `hyper-cold-*` builds a new `Transport` for each broadcast, so each call opens
  a pooled connection. It took 321-377 ms at 1,000 servers on Ruby 3.4.12, close
  to per call (362-418 ms), so the cost is the new TLS connection rather than
  the per-call mode itself.
- The figures grow about linearly with the fleet. On Ruby 3.4.12 with 32
  threads, warm broadcasts took 13.9, 68.6 and 143.1 ms at 100, 500 and 1,000
  servers, and per-call ones 36.5, 182.6 and 372.2 ms.

What it suggests: a documented trade-off, which the guide states. Nothing in
the library changes.

## Finding 2: threads against appliances that do not answer

Scenario: `fleet-silent-n1000`, warm pooled broadcasts to 1,000 servers of which
every 20th, 50 in all, never accepts a connection. Each call has a 1 s
deadline. `hyper-warm-t8` and `hyper-warm-t64` differ only in the thread count.

| Ruby | `hyper-warm-t8` | `hyper-warm-t64` | 64 threads lower by |
| --- | --- | --- | --- |
| 3.4.12 | 7,056.2 ms [7,055.2-7,058.3] | 1,158.7 ms [1,156.8-1,168.0] | 83.6% |
| 4.0.9 | 7,057.0 ms [7,055.2-7,057.9] | 1,148.4 ms [1,144.7-1,154.6] | 83.7% |

Each call to a silent server holds its thread for the whole deadline. The
completion follows `ceil(50 / threads)` waves of 1 s: 7 waves with 8 threads, 2
with 32 (2,068 ms on Ruby 3.4.12) and 1 with 64. With 64 threads the healthy
servers had all answered after 158 ms. Every call to a silent server failed,
and none was refused.

Exploratory observations from the same groups:

- With 64 threads, 500 of the 4,500 failed calls over five rounds, on each Ruby,
  ended as `unavailable` caused by `connect_timeout` rather than at their
  deadline. These are calls that joined a dial that an earlier call had started
  10 s before, which the reconciliation requires of that outcome.
- Per call at 32 threads took 2,185 ms against 2,068 ms pooled. The extra time
  is in the healthy servers' part: the last of them answered after 1,186 ms,
  against 1,067 ms.
- Refusing servers cost little. With 50 refusing servers among 1,000, warm
  broadcasts at 32 threads took 153.1 ms on Ruby 3.4.12 and 144.7 ms on 4.0.9,
  against 143.1 and 144.0 ms with none. The two groups ran separately, so
  their runs are not paired.

What it suggests: a documented limit, already in the guide: a short deadline
and enough threads bound a broadcast to unanswering appliances. The guide's
estimate becomes the number of waves.

## Finding 3: how fast a host takes a fleet back

Scenario: `push-reconnect-n1000`, 1,000 Go clients that each hold a server
stream on a TLS connection of their own. The Go side closes every connection at
once, and every client dials again at once, without jitter. The metric is the
time from the first close until the last client has decoded the hello on its
new stream, as the median over the cycles in a run and then over five rounds.
Both hosts run one reactor with `max_requests` and `max_connections` at 4,096.

| Ruby | `async-host` | `falcon-h2` | Async `Host` lower by |
| --- | --- | --- | --- |
| 3.4.12 | 3,236.3 ms [3,109.6-3,298.1] | 4,644.1 ms [4,621.7-4,690.2] | 30.3% |
| 4.0.9 | 3,078.6 ms [2,954.9-3,139.4] | 4,474.3 ms [4,267.8-4,674.1] | 31.2% |

Both hosts used 100% of one CPU throughout the window, so the reconnect was
bound by the host's one thread. That is about 3.1-3.2 ms of host time for each
returning client on the Async `Host`, and 4.5-4.6 ms on Falcon. Both serve the
streams through the same native HTTP/2 application, so something on Falcon's
connection path costs about 1.4 ms more for each new TLS connection. The runs
do not show what.

Exploratory observations from the same groups:

- The difference grows with the fleet. On Ruby 3.4.12 the two took 244 and
  264 ms at 100 clients, 1,479 and 1,843 ms at 500, and 3,236 and 4,644 ms at
  1,000. Per client, that is 2.4, 3.0 and 3.2 ms on the Async `Host`, and
  2.6, 3.7 and 4.6 ms on Falcon.
- Every cycle's old streams ended and its confirming broadcast reached every
  client. No client was refused, even at 1,000 clients without jitter.

What it suggests: a diagnosis in its own issue, reported to the coordinator.
A profile of one reconnect cycle on each host would show where Falcon spends
the extra time. For the guide, the measured cost per reconnecting appliance
sizes the jitter: on this machine, 200 appliances a second would keep a host
about 60% busy on the Async `Host` and about 90% on Falcon.

## Comparisons within the observed spread

- `fleet-call-n1000`, `hyper-warm-t8` against `hyper-warm-t64`: 148.5 against
  153.0 ms on Ruby 3.4.12 and 150.8 against 148.0 ms on 4.0.9. The sender used
  1.6 of its two CPUs at every thread count, so on loopback more threads did not
  shorten a healthy broadcast. On a network each call waits for a round trip,
  and the thread count sets how many wait at once.
- `push-broadcast-n1000`, `async-host` against `falcon-h2`: 123.8 against
  123.6 ms on Ruby 3.4.12 and 119.8 against 122.5 ms on 4.0.9.

## Other exploratory observations

These differences carry no finding.

- **One message to every stream.** Broadcasts to held streams took 11.4-11.8,
  58.8-59.3 and 119.8-123.8 ms at 100, 500 and 1,000 clients, across both hosts
  and Rubies. At 1,000 clients the host used about 14% of one CPU for one
  broadcast a second, about as long as each broadcast took. The median
  client received the message about 100 ms after publication, about 80% of the
  way through the broadcast. The records do not show why most messages arrive
  late in the broadcast.
- **One message to one stream.** The median latency was 0.29-0.34 ms and the
  99th percentile 0.60-1.03 ms on both hosts, with the same figures at 100, 500
  and 1,000 clients. The size of the fleet did not slow down a single push.
- **Memory per idle server.** The RSS growth from 100 to 1,000 idle servers,
  divided by 900, was 43.2-43.8 kB per pooled hyper connection in the sender,
  and 279-304 kB per held stream in the host: 279-285 kB on the Async `Host` and
  298-304 kB on Falcon, across both Rubies. The 500-server points lie close to
  the line. A held stream has its own TLS connection, HTTP/2 connection state
  and fibers, and the records do not show which part takes the memory. This
  was also reported to the coordinator as a possible diagnosis.
- **Idle CPU.** Without keepalive, 1,000 idle pooled connections used no
  measurable CPU in the sender. With a PING every 10 s they used 0.4% of one
  CPU. 1,000 idle held streams with the host's PING every 10 s used 2.7-3.2%.
  An application would choose a longer interval and use less.
- **Ruby 4.0.9 against 3.4.12.** The medians are close in most groups. The
  summary never merges results across Rubies, and the Rubies ran in sequence.

## Where the limit was

- **Direct calls, healthy fleet:** the Ruby sender. It used 1.6 of its two CPUs
  on warm connections and 1.6-1.85 with new ones, while the Go fleet used
  1.0-1.65 of its two.
- **Direct calls, silent servers:** the deadline and the thread count. The
  sender used 4-33% of one CPU.
- **Held streams, mass reconnect:** the host's one thread, at 100% of one CPU.
- **Held streams, broadcast:** the host's one thread during each broadcast,
  about 120 ms of every second at 1,000 clients.

## The benchmark's host and the guide's example

The benchmark's handler waits on a queue of its own, which the publisher fills
(D10). The guide's example hub keeps one shared log and wakes every handler
with a condition, so no queue per stream can grow. Both wake one fiber per
stream for each broadcast and write one message on each stream. The example's
`load_state` and resynchronization paths are not part of the benchmark.

## What this baseline does not cover

- Networks. On loopback a new connection costs no round trip, and a call
  waits for none.
- An appliance that vanishes while its connection is open. The silent servers
  never accept a connection, so a pooled connection to them never exists. The
  guide describes the difference and the keepalive setting that covers it.
- Reconnects with jitter, which spread the handshakes the reconnect group
  sends at once.
- Several processes, held streams over HTTP/1.1 on Falcon, larger messages,
  and longer keepalive intervals.

## Proposals

Each becomes its own issue, tracked from #35:

- Profile one mass reconnect cycle on the Async `Host` and on Falcon at 1,000
  clients, to find the extra 1.4 ms for each new connection on Falcon's path
  (finding 3).
- Measure what one idle held stream holds: TLS buffers, HTTP/2 connection
  state, fiber stacks and the handler's own objects, to see whether the
  280-300 kB can come down.
- A fleet scenario where servers vanish after their connections are open,
  with and without client keepalive, to measure how long a pooled sender keeps
  failing.
