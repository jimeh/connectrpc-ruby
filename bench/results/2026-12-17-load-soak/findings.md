# Sustained load soak, 17 December 2026

The Async Host stopped completing responses on one HTTP/2 connection.
All 64 callers hit their four-second deadline six times. Calls succeeded
again on a new connection after the first listener switch. A separate
socket test reproduced lost connection credit when a peer canceled a
response before its queued DATA frame could be written.

The [summary](summary.md) says **passed** because all four workloads ran
and their evidence passed validation. The [soak](../../../docs/plans/load-soak.md)
has no error-rate or memory threshold. The [raw events](events.jsonl)
include 3,600 one-second process samples, separate controls and final
counters for each of the 16 listeners. The summary was regenerated from
those unchanged events after adding the check for periods without
successful calls. The original Rack events contain zero placeholders for
HTTP/2 stream and body gauges. Those gauges were unavailable on HTTP/1.1.

## Where the Async Host stalled

The Go driver reached 27,935 successful calls at the 37 s sample. That count
held through 60 s. There was one injected cancellation between 36 and 37 s
and none during the plateau. The first deadline burst followed the stall.
Receive windows stayed fixed throughout the workload.

| Elapsed seconds | Successful calls | Deadlines | Host handler calls | Host CANCEL frames | Fallback EOFs |
| --- | ---: | ---: | ---: | ---: | ---: |
| 37 | 27,935 | 0 | 28,028 | 29 | 2,789 |
| 41 | 27,935 | 64 | 28,092 | 93 | 2,789 |
| 45 | 27,935 | 128 | 28,156 | 157 | 2,789 |
| 49 | 27,935 | 192 | 28,220 | 221 | 2,789 |
| 53 | 27,935 | 256 | 28,284 | 285 | 2,789 |
| 57 through 60 | 27,935 | 320 | 28,348 | 349 | 2,789 |
| 61, old listener only | 27,935 | 384 | 28,348 | 413 | 2,789 |

The driver kept sending requests. The Host ran the handlers, built 320
more responses and entered 320 more credit waits between 37 and 60 s
(262 small, 31 large and 27 fallback). It held 64 active streams at each
sample. Fallback resets before END_STREAM rose from 4 to 43, then to 45
on the old listener. There were no resets after body EOF and no active
fallback closes at retirement. The two pending bodies at drain start both
closed.

The first switch came at 60 s, well after the stall began. The old
listener drained in 0.555 s, within its three-second grace period. All
64 outstanding calls hit their deadlines and the Host received 64 more
CANCEL frames. No further call succeeded on that connection. By 61 s
the new connection had 439 successes. No other generation recorded a
deadline.

The recorded run counted response objects and credit waits. It had no
frame trace or task dump. Host stderr contained only startup warnings,
and relay and driver stderr were empty. The samples cannot identify the
individual canceled frames or establish that a particular reset exhausted
the window.

### Separate diagnostic runs

On the same revision and Ruby, an 88 s Async-only replay with a switch at
78 s reproduced the stall by 15 s. Temporary probes counted Host debits,
completed frame writes, Go HTTP/2 reads and both ends' connection windows.
The connection counters include warm-up. The driver recorded 14 injected
cancels and zero deadlines in the measured interval up to that sample.

- All 64 Host response tasks had `await_credit` in their backtraces.
  The smallest remaining stream window was 62,571 bytes. The connection
  send window was zero.
- Ruby had debited 322,038,703 bytes. Ruby completed DATA writes for
  321,776,559 bytes and Go read exactly that many. The gap consumed the
  entire 262,144-byte connection window. Go still had 262,144 bytes of
  receive credit and zero unsent credit.
- Response HEADERS kept reaching Go through the relay. DATA stayed flat
  through 75 s. New calls succeeded after the switch. The blockage was
  on the Host's response DATA path.

A minimal h2c test isolated the ordering without Go, the relay, a drain or
a timer. To reproduce with the Async package's socket helpers:

1. Return a buffered fallback body for a GET. Pause the first read after
   the peer sees the response headers. Hold the server connection's
   `synchronize` guard in a sibling task.
2. Release a 16,384-byte chunk. Wait for the response writer to queue on
   the guard. Available connection credit fell from 65,535 to 49,151.
3. Send RST_STREAM(CANCEL) from the peer. Wait for the body to close with
   `Async::Cancel` and the queued writer to exit, then release the guard.
4. Check the credit and read a sibling GET on the same connection. The peer
   received only the sibling's DATA. The credit check failed at 49,151
   bytes instead of 65,535 before the sibling request.

[ResponseOutput and Output](../../../gems/connectrpc-async/lib/connectrpc/async/connection.rb)
call async-http's `send_data`. In protocol-http2 0.29.2,
`Stream#write_data` debits both windows via `consume_remote_window`
before `write_frame`. The queued writer's backtrace showed
`Connection#synchronize` waiting in `@frame_guard.acquire`, before
`defer_cancel` or socket I/O. The peer reset stopped the output through
async-http's `Stream#closed` and `Output#stop`. The unwritten frame left
its debit behind. Repeating this can starve every stream on a connection.
The issue is tracked in [#346](https://github.com/jimeh/connectrpc-ruby/issues/346).

[Falcon HTTP/2](../../../gems/connectrpc-falcon/lib/connectrpc/falcon/server.rb)
uses the same Async server session and response writer. It is exposed to
the same ordering, although neither of its clients stalled in this run.

The Async Transport uses `ClientOutput#admit` to take the guard before
checking credit and sending request DATA. Its existing
[guard-wait example](../../../gems/connectrpc-async/spec/half_open_spec.rb)
passed alongside the failing Host test. This rules out the same ordering
in that client path. The diagnostic probes and test were temporary.
The artifacts here contain only the original four-workload run.

## Outcomes and edge paths

| Client and target | Calls | Successful | Other outcomes | Error rate |
| --- | ---: | ---: | --- | ---: |
| Async to connect-go | 263,095 | 262,847 | 248 internal errors | 0.0943% |
| Go to Async Host | 201,233 | 200,663 | 186 injected cancels and 384 deadlines | 0.2833% |
| Go to Falcon HTTP/2 | 118,652 | 118,532 | 120 injected cancels | 0.1011% |
| Async to Falcon HTTP/2 | 115,490 | 115,490 | None | 0% |
| Go to Falcon HTTP/1.1 Rack | 58,048 | 58,048 | None | 0% |

- The Go server aborted all 248 selected requests before reading their
  bodies. Async saw 248 INTERNAL_ERROR resets. Its 237 remote errors and
  11 stream errors account for the 248 failures. All 11 streaming errors
  also surfaced in producers. None of 13,386 stream attempts was refused.
- Four of 263,099 Async request heads to Go were refused by GOAWAY.
  All four had retry decisions and retry heads. Async rerouted 54 unsent
  calls to Go and two to Falcon. Neither Go driver on HTTP/2 repeated an
  acquisition or header write within a call.
- Across both Async clients, no reset was held during a head flush
  (0/248), and no response head (0/378,337) or GOAWAY (0/13) overlapped
  one. None of the four GOAWAY refusals occurred during a head flush,
  leaving no opportunity for writer registration. The separate controls
  did exercise those paths.
- Async Host saw 570 CANCEL frames, matching the 186 injected cancels
  plus 384 deadlines. Falcon saw 196 CANCEL frames across two clients
  with 120 injected cancels. The probes did not match resets to call IDs.
  Fallback resets before END_STREAM affected 63/20,335 Async responses
  and 14/11,970 Falcon responses. None of those 77 followed body EOF.
- All 12 rolling and four final listener drains finished gracefully. One
  Falcon connection had a fallback close in progress at drain start.
  No measured connection reached grace expiry. The separate expiry
  control saw two pending bodies, one inside close, then zero of each.

## Memory

The table compares the samples at 59 and 299 s and the final sample after
shutdown and full GC. RSS and glibc arena values are MiB. Object counts
are in thousands. The process stays alive across listener changes.

| Ruby process | RSS | Live slots | Old objects | Arena in use | Arena free |
| --- | --- | --- | --- | --- | --- |
| Async client to Go | 80.2 / 87.8 / 82.4 | 166.0 / 173.0 / 94.8 | 98.4 / 127.9 / 94.4 | 36.6 / 42.3 / 18.9 | 11.1 / 12.4 / 30.0 |
| Async Host | 85.3 / 120.8 / 120.7 | 167.5 / 259.6 / 93.2 | 99.9 / 97.1 / 93.2 | 33.3 / 61.3 / 18.2 | 18.2 / 20.6 / 64.0 |
| Async client to Falcon | 69.5 / 73.2 / 73.2 | 131.3 / 134.8 / 93.6 | 94.5 / 96.6 / 93.4 | 30.0 / 27.9 / 18.0 | 12.5 / 17.5 / 27.4 |
| Falcon HTTP/2 | 92.0 / 121.0 / 121.5 | 186.7 / 232.1 / 101.1 | 111.4 / 116.2 / 101.1 | 38.0 / 50.6 / 19.6 | 19.8 / 35.0 / 66.2 |
| Falcon Rack HTTP/1.1 | 144.7 / 141.5 / 141.6 | 151.5 / 157.9 / 100.4 | 107.4 / 107.9 / 100.2 | 75.0 / 81.0 / 19.4 | 37.2 / 25.1 / 87.8 |

The steady 64 KiB, 64-caller Rack workload did not show sustained growth
like the [earlier retention case](../2026-12-15-handler-retention-fix/findings.md).
Both Ruby HTTP/2 servers kept higher RSS after GC while live slots and
arena bytes in use fell. Free arena space accounted for 64 to 66 MiB at
that point. One run without heap dumps cannot rule out retention.

## Reproduction

Use a clean checkout of `39e11ed8ee5bb78a79d873b74b93e9fd6f1cd62a`
on quiet Linux. This run used Ruby 4.0.9, Go 1.27.3 and six cores.
The driver and Host used fixed 64 KiB stream and 256 KiB connection
windows. The seed selects synthetic faults, but scheduling can change
which calls race. The relay, probes and faults affect throughput. Use the
[benchmark harness](../../../docs/plans/benchmarks.md) for comparisons.

```sh
MISE_RUBY_VERSION=4.0.9 mise run setup ::: async:setup ::: falcon:setup
date -u
uptime
cat /proc/loadavg
MISE_RUBY_VERSION=4.0.9 mise run bench:load-soak -- --duration 300 --roll-every 60 --seed 342
date -u
uptime
cat /proc/loadavg
```

The start and end observations bracket the whole task, including peer
checks and socket controls. The environment event sampled load again
after the peer build.

```text
Thu Dec 17 03:17:26 AM UTC 2026
 03:17:26 up 55 days, 19:07,  1 user,  load average: 1.32, 3.57, 4.49
1.32 3.57 4.49 1/1719 261806
Thu Dec 17 03:38:09 AM UTC 2026
 03:38:09 up 55 days, 19:27,  1 user,  load average: 1.58, 2.20, 2.99
1.58 2.20 2.99 1/1675 324246
```
