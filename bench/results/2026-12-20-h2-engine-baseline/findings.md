# HTTP/2 engine baseline findings

This is the upstream baseline that phase 0a of [the
plan](../../../docs/plans/http2-engine.md#gono-go-gate-for-flipping-the-default)
asks for: the whole gate, measured twice on today's engine. It shows how far two
equal measurements drift apart, and what today's engine does under the hardening
probes. It compares no engines. `gate.json` has the settings and every attempt,
`attempts/` the raw records, and `gate.md` is rendered from both:

```sh
mise run bench:gate:report -- bench/results/2026-12-20-h2-engine-baseline
```

The run used revision `8002f1bf`, on Ruby 3.4.12 and 4.0.9, from 00:01 to 09:40 UTC
on 2026-12-20, with the first unit at 00:02. The machine was the 6-vCPU KVM guest on a Ryzen 5 5600GT that earlier
baselines used. The client had CPUs 0-1, the server 2-3 and the load driver 4-5; the
soak was unpinned. No other build, test or benchmark ran in that time, but the
host's resident services did. The load average was 0.23 to 3.39. Everything ran on
loopback, so absolute figures say little about a real network.

It measured the whole matrix, 26 server and 26 client groups. Jim later reduced the
gate to [12 of each](../../../docs/plans/http2-engine.md#compared-groups). These were
chosen before the results arrived, which therefore played no part in the choice.

## Outcome

- All 280 units passed at their first attempt, and no probe was run again.
- All 256 cells have a baseline, and none stayed inconclusive. No limit changed.
- Three of the 128 benchmark groups drifted by more than 5% and got two more rounds,
  all on 3.4.12. One settled. Two were then measured again and settled there. No
  repeat contradicted a decided cell.

| Group | Cell | 3 rounds | 5 rounds | Repeat |
| --- | --- | --- | --- | --- |
| `host-fresh-connect-1k-c8` | `falcon-h2`, TLS | 5.4% | 5.0% | - |
| `host-fresh-grpc-1k-c8` | `falcon-h2` | 9.0% | 5.5% | 4.0% |
| `push-broadcast-n1000` | `async-host` | 6.0% | 6.7% | 0.4% |

## Drift between equal passes

The figures are the cells' final ones. A drift counts as final up to 5%.

| Measure | Cells | Median | 95th percentile | Largest |
| --- | --- | --- | --- | --- |
| Server calls/s | 144 | 1.0% | 3.5% | 5.0% |
| Server CPU per call | 144 | 0.9% | 3.5% | 5.0% |
| Client calls/s | 72 | 0.8% | 2.2% | 3.1% |
| Client CPU per call | 72 | 0.9% | 2.2% | 2.3% |
| RSS growth | 36 | 0.5% | 3.2% | 3.9% |
| Soak, allocated by glibc | 4 | <0.1% | <0.1% | <0.1% |
| Soak, bytes in live slots | 4 | <0.1% | <0.1% | <0.1% |

The soak's two judged figures were almost identical in both passes, while RSS after
the final GC drifted by 0.4 to 3.0%. This supports judging the former.

## Hardening probes

59 probes pass and 10 fail on each Ruby, the same ones on both. Both are known gaps:

- **Rapid reset**, 6 probes: no configuration of either host ends the connection.
  Tracked in #359.
- **Stalled bodies**, the 4 recommended configurations: the slots are never released,
  because there is no `request_body_deadline` yet.

Before an attack, sibling calls had a p99 of 2.4 to 8.8 ms, 3.9 ms in the median of
230 measurements. Where the 25 ms floor applies, the highest p99 during an attack was
14.2 ms, in `window-update-flood` on 3.4.12, in the process that was not attacked.
No probe was near the floor, and Jim confirmed it as final. Stalled bodies have no such
limit. Under them the attacked process served only a few sibling calls, so it has no
meaningful p99: the highest, 29.3 ms, is that of 34 calls.

## What it does not show

- It has two passes, so a cell's drift is one difference and not a distribution.
- Both passes of a group ran back to back. The baseline says nothing about drift
  between days, so its figures must not be compared with a later run on the owned
  engine. The gate measures both engines in one run for that reason.
- It covers one machine and Linux only.
