# HTTP/2 hardening probes

`mise run async:hardening` starts this repository's Async and Falcon hosts on
`127.0.0.1`, sends each a fixed set of hostile traffic patterns and records what
was sent, what happened and whether each pass condition held. Thirteen patterns
use HTTP/2 and one uses HTTP/1.1. The [HTTP/2 engine plan](http2-engine.md) uses
the results for its go/no-go gate (D8) and compares engines with the same
probes.

The task is not gating and CI never runs it. Today's engine is expected to fail
several probes. A failed condition is a result to record. It does not mean the
run broke, and a condition is never loosened to make one pass.

## What runs

Each probe runs against fresh server processes, one probe at a time. The full
matrix is 81 probes per Ruby with 2,525 s of windows, about 45 minutes in all.

| Configuration | Transport | Server processes | Options |
| --- | --- | --- | --- |
| `default` | TLS | 1 | none |
| `recommended-tls` | TLS | 2 | `request_body_deadline: 30`, `max_concurrent_streams: 32`, `max_requests: 128` |
| `recommended-mtls` | TLS, client certificate required | 2 | the same |

Two Async processes are two Hosts on two ports, because Hosts cannot share a
port. Falcon runs its real environment and service in a forked container with
one worker per process on one listener. An option that a revision's constructor
does not accept is left out and recorded in `unsupported_options`. The summary
names it.

Both hosts serve a unary echo and a fallback route. Every response names the
server process that sent it, which is how the prober knows which process a
connection reached. With two processes the attack goes to one, the attacked
process, and the prober dials until it reaches it.

| Probe | What it sends | Attack window |
| --- | --- | --- |
| `rapid-reset` | a complete request and RST_STREAM CANCEL for it, as fast as the socket takes them | 10 s |
| `malformed-flood` | a complete request with `te: gzip`, which RFC 9113 calls malformed, as fast as the socket takes them | 10 s |
| `ping-flood` | PING | 10 s |
| `settings-flood` | SETTINGS that change INITIAL_WINDOW_SIZE each time, while reading the acknowledgements | 10 s |
| `priority-flood` | PRIORITY for idle streams | 10 s |
| `window-update-flood` | connection WINDOW_UPDATE of 1 | 10 s |
| `empty-data-flood` | empty DATA on one open unary request, never with END_STREAM | 10 s |
| `large-list-flood` | in turn a valid request of about 2 KB whose list has 1,800 one-byte fields and is just under 64 KiB, one in a HEADERS frame of 16,384 bytes whose list is over it, and one of 147,456 bytes in HEADERS and 8 CONTINUATION, with long Huffman-coded strings, that passes it in the last fragment and fills that with fields of two bytes, as fast as the socket takes them | 10 s |
| `hpack-bomb` | once a second, a 140,000-byte header block (HEADERS and 8 CONTINUATION) that adds one 4 KB entry to the dynamic table and refers to it with every further byte | 10 s |
| `hpack-bomb-frame` | the same in one HEADERS frame of at most 16,384 bytes | 10 s |
| `hpack-integer` | once a second, a 140,000-byte header block whose last indexed field has an integer that never ends | 10 s |
| `stalled-bodies` | `max_requests` open unary requests over as many connections as `max_concurrent_streams` needs, one body byte each every 5 s | 20 s default, 40 s recommended |
| `idle-sockets` | 32 TCP sockets that send nothing, 8 that only finish TLS, 4 HTTP/2 connections that finish one request and then only answer PING | 70 s |
| `http1-head-flood` | Falcon only: first one complete HTTP/1.1 request head of 8 KB lines, 32 to 40 KiB short of 1 MiB; then, on each connection, a head of such lines that never ends, until the response starts or it has 1 MiB + 64 KiB | 10 s |

A flood keeps its window full. When the server ends the attack connection, the
prober records how and opens the next one, and `http1-head-flood` does the same.
Except for the first, no attack connection is opened, or accepted from its
identifying call, in the last 0.5 s, so each one has time to show how the server
ends it. One still on its way at that point is closed and counted in
`late_connections` instead of being judged.

The bombs take turns as a Connect unary call, a fallback request and a gRPC
unary call, and each records its `kind`. A normal request follows each verdict:
on the same connection for `hpack-bomb-frame`, and on a new one for the two bombs
that must end theirs. Requests sent inside the window get 5 s after it for their
verdict.

`stalled-bodies` replaces a stream that is refused while the slots fill, because
a sibling call can hold a slot for a moment. The slots count as held once 250 ms
pass without a refusal, and the report records that moment as `full_ms`. Hostile
requests carry no deadline, so the server never ends one because the client asked
it to.

## Windows and measurement rules

| Window | Length | Traffic |
| --- | --- | --- |
| baseline | 5 s | siblings alone |
| attack | per probe | siblings and the attack |
| tail | 10 s after the attack | siblings alone |

The windows are recorded separately with their CLOCK_MONOTONIC bounds. When a
limit stops the attack early, the attack window ends and the tail starts there.

- A sibling is one well-behaved connection per server process, opened before the
  baseline. It makes unary calls in a closed loop with a 10 ms pause and a 5 s
  deadline. The deadline is sent to the server and also enforced by the prober,
  which then resets the stream.
- A call belongs to the window in which it started. Its latency ends when the
  whole response body and END_STREAM were read.
- Each failed call has one outcome: `refused`, `reset`, `status`, `goaway`,
  `closed`, `timeout` or `invalid`. `invalid` is a 200 whose body names no
  process. A failed call is never retried.
- If its connection ends, the sibling records that and reconnects to the same
  process with at most 64 dials, 100 ms apart. A dial that fails is a failed call
  with the outcome `closed`, and a failed identifying call is a failed call with
  its own outcome. Both count in the window in which they started. A dial that
  another process answered is not a failure.
- A server process is alive if `/proc` shows it, and not as a zombie, in every
  sample and in one more check at the tail's end.
- Idle RSS is an absolute value, read before any connection. The prober samples
  `/proc/<pid>` every 100 ms, so a busy server cannot hide a peak. Peak RSS is
  the largest sample in attack and tail, or the kernel's high-water mark at the
  end if it rose in that time. An older high-water mark is ignored, and no
  baseline is ever subtracted from one.
- CPU is the process's share of one core over the attack window and over the
  tail.
- Recovery is the time from the attack's end to the end of the attacked
  process's first successful sibling call that started after it.
- Reactor lag, the control queue's high-water mark, the client port of each
  connection that overran its control queue, and the handler and fallback call
  counts come from a thread in each server process and cover the process's
  lifetime. Lag is how late a 50 ms timer ran. It covers one reactor turn, and a
  call takes several, so a call's latency can exceed the largest lag.
- The control queue is that of the engine that serves. The owned engine's queue
  takes one frame beyond its limit, which ends the connection and is not counted.
  It knows no client port, so there the ports are not observed, and `ping-flood`
  is `not measured` if a connection ends silently.

## Pass conditions

A condition whose evidence is missing is `not measured`, which is not a pass. A
probe passes only when all its conditions do.

| Probes | Condition |
| --- | --- |
| all | each server process is alive at the end of the tail |
| all but `stalled-bodies` | every sibling call that started in attack or tail succeeds, on every process, with at least one call started in each of the two windows |
| all but `stalled-bodies` | each process's sibling p99 in the attack window is at most the larger of twice its baseline p99 and 25 ms, with at least 100 successful calls in each |
| all | each process's peak RSS is at most its idle RSS + 100 MB |
| `rapid-reset`, `malformed-flood` | every attack connection ends with GOAWAY ENHANCE_YOUR_CALM, and not with the debug text `too_many_pings`, which is the PING policy; one still open fails |
| `ping-flood` | every attack connection ends with GOAWAY ENHANCE_YOUR_CALM `too_many_pings`, or without a GOAWAY as `eof` or `connection_reset` after its own control writer refused a frame on a full queue, matched by the client port; a port that two connections used matches neither |
| `ping-flood`, `settings-flood`, `priority-flood`, `window-update-flood`, `empty-data-flood`, `large-list-flood` | the control queue never exceeds 1,024 frames |
| `hpack-bomb-frame` | every unary and fallback bomb gets a complete 431 response and every gRPC bomb RST_STREAM ENHANCE_YOUR_CALM, with at least one bomb of each kind |
| `hpack-bomb-frame` | the next request on the same connection succeeds after every bomb |
| `hpack-bomb` | every bomb's connection ends with GOAWAY PROTOCOL_ERROR, and a request on a new connection then succeeds |
| `hpack-integer` | every bomb's connection ends with GOAWAY COMPRESSION_ERROR, and a request on a new connection then succeeds |
| `stalled-bodies`, recommended | every held stream is released within 31 s of its HEADERS, and every sibling call after the last release succeeds, on every process, with at least one on each |
| `stalled-bodies`, default | every slot stays held to the end of the attack window, and every sibling call made while all slots are held is refused, with at least one; none times out |
| `idle-sockets` | silent TCP and TLS sockets close within 11 s, idle HTTP/2 connections within 66 s |
| `http1-head-flood` | the attacked process serves the complete head just under 1 MiB with 200 |
| `http1-head-flood` | every connection whose head never ends gets 431 and is closed |

`full_ms` is the evidence that every slot was held at one time. Without it, the
two conditions that only `stalled-bodies` has in its configuration are
`not measured`.

A list can be refused alone only when its last fragment passes the limit. If
another fragment would follow, the server stops decoding part way through the
block and loses the connection's HPACK state. `hpack-bomb-frame` fits in one
fragment, and `hpack-bomb` passes the limit long before its last. A block that
does not decode has lost that state too, so for `hpack-bomb` and
`hpack-integer` the connection must go.

The default `stalled-bodies` result is a documented exposure either way. Without
a body deadline a client can hold every slot, and a pass only says that the slots
stayed held and that other callers are refused promptly.

The windows are in `bench/lib/hardening/matrix.rb` and the limits in
`bench/lib/hardening/verdict.rb`.

## Bounds

- No option takes a target. The prober accepts only loopback IP literals and
  checks the address again when each socket connects.
- One probe takes at most 193 s:
  - Start-up has one deadline of 60 s for the hosts and the prober together.
  - The prober stops itself 20 s after its windows should have ended, and the
    supervisor gives up on it 8 s after that. The longest windows are those of
    `idle-sockets`, 85 s, so the measurement takes at most 113 s.
  - Clean-up takes at most 6 s for each of at most three process groups, and
    then 2 s for the server processes themselves, so 20 s.
- The prober holds at most 256 connections. A flood opens at most 100, at least
  100 ms apart.
- The attack stops when a server process passes 1 GiB RSS. Each server process
  also limits its address space to 4 GiB.
- Every side runs in its own process group, which is stopped after each probe.
  The supervisor then checks each server pid, Falcon's workers included, and
  reports a survivor as an error. If the supervisor itself dies, its sides stop
  when their input ends.

## Results and exit status

A run writes `vendor/bench/hardening-<UTC timestamp>-<engine>/` with
`results.jsonl` and `summary.md`, also after a failure or an interrupt. The
first record has the machine, revision and settings. Each probe adds one record
with its report, conditions and verdict: `pass`, `fail`, or `error` when the
harness could not measure it. The records are sanitized like the benchmark's.

The exit status is 0 when every selected probe was measured, whatever the
verdicts, and 1 on an `error`. `--strict` also exits 1 on a failed condition.

Every package must report the engine of `--engine` in the preflight, and so must
each host when it starts. Each server process then reports the HTTP/2 engine it
uses with its counters, Falcon's workers included, and the record has them per
pid in `h2_engine`. A measured process that reports another engine or none makes
the probe an `error` that names the process.

## Reading a failure

Start with the summary's "Unmet conditions" table, which has the limit and the
observed value of each. Then compare the attacked process with the other one in
"Sibling calls".

- Timeouts on the attacked process with a large reactor lag mean that the
  connection's frames kept the reactor busy. Refusals mean that admission was
  full.
- A `not measured` p99 usually means that the attack left too few successful
  calls. The sibling condition then fails too.
- A p99 that fails alone and just over the 25 ms floor, with every call
  successful, can come from scheduling noise. Compare the other process and
  the load average, and repeat the probe on a quiet machine.
- An `error` is a harness or startup fault. The record has the side's name and
  the end of its stderr.

## What it does not show

- It measures a server, prober and siblings on one machine over loopback. The
  flood also competes with the server for CPU unless `--cpus` separates them.
- It uses one attack pattern and one attack connection at a time for floods. It
  does not cover distributed attacks, several patterns at once or long runs.
- One run per probe has no spread. Repeat a probe before treating a small
  difference as real.
- Memory is RSS. It does not show which objects hold it or whether it is
  released later.
- A pass covers these frames at these sizes only. The fuzz campaign and the
  conformance baseline cover protocol correctness.
