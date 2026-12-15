# Rack fallback memory growth: findings

This directory answers
[#316](https://github.com/jimeh/connectrpc-ruby/issues/316). Phase 2
([findings](../2026-12-14-phase2/findings.md), Finding 1) saw RSS grow by
more than 50 MiB inside its 10 s window in 14 of 144 runs of
`falcon-h1-rack`, where `ConnectRPC::Rack` serves RPCs as Falcon's fallback
application. It saw the same in 5 of 144 runs of the native route
`falcon-h1`. The records did not show what held the memory or whether it was
released.

`summary.md` has the per-run tables and the environment. `method/README.md`
describes the scripts and how to rerun them. `async-list-report.md` is a
draft upstream report. Nothing has been filed.

## Conclusion

The growth is Ruby objects that stay reachable during the load: finished
Async handler tasks and the responses they returned, including the payloads.
They are not a native leak, and not garbage the GC fails to collect. Old
garbage and memory that glibc keeps both follow from the retention. The holder is in async 2.46.0, the current release, and it
affects the native route as well as the Rack fallback:

- `Async::List#remove!` clears a removed node's `head` but leaves its `tail`
  pointing at the node that followed it (`lib/async/list.rb`, the
  commented-out `# node.tail = nil`).
- Every request's handler task is a child of one session-wide node
  (`ConnectRPC::Async::ServerSession#dispatch` creates it under `@lifetime`).
  Handlers finish roughly in creation order, so each removed handler's
  `tail` points at the next one, which is removed in turn with a `tail` of
  its own.
- A finished task keeps its result in its promise. A handler's result is
  its `Protocol::HTTP::Response`, whose body holds the response payload.
- So any one finished handler that something still references keeps every
  handler removed after it, with their responses, and the chain grows as long
  as that reference lives and the server has requests in flight. Any closure
  created where a handler is in scope keeps it. The Rack fallback's request
  task block, for example, captures `RackGuard#call`'s locals, including
  `handler`.

Clearing `tail` on removal, applied from the bench side, removed the growth
in every run on both Rubies, both scenarios and both routes. The chains are
therefore necessary for the growth. Once a chain is released, its promoted
objects are old-generation garbage that only a major GC frees. After they
are freed, glibc keeps the memory, so RSS stays near its peak until
`malloc_trim`.

## Reproduction

Each Ruby ran two counterbalanced rounds. Each round ran each scenario with
four variants: `falcon-h1` and `falcon-h1-rack`, with and without the
ablation. Every run had a 240 s window, 24 times phase 2's, and phase 2's
driver configuration: Connect over HTTP/1.1 plaintext, one pooled connection
per concurrent call. Growth is the window's largest RSS sample minus its
first, in MiB, taken before the heap dump at 210 s. Each cell lists both
rounds.

| Ruby | Scenario | `falcon-h1` | `falcon-h1` unlinked | `falcon-h1-rack` | `falcon-h1-rack` unlinked |
| --- | --- | --- | --- | --- | --- |
| 4.0.9 | 64 KiB, c64 | 235, 22 | 12, 15 | 1,624, 1,552 | 8, 8 |
| 4.0.9 | 1 MiB, c8 | 175, 159 | 49, 30 | 1,569, 1,532 | 42, 25 |
| 3.4.12 | 64 KiB, c64 | 984, 293 | 17, 17 | 1,500, 176 | 34, 7 |
| 3.4.12 | 1 MiB, c8 | 4,667, 431 | 39, 28 | 7,231, 3,359 | 6, 31 |

- With a long window the growth is not intermittent. All 8 fallback runs
  grew by 176-7,231 MiB, and 7 of 8 native runs by 159-4,667 MiB. None of
  the 16 ablation runs grew by 50 MiB or more. Their largest growth was
  49 MiB.
- The fallback grew more than the native route in 7 of the 8 pairs. Its peak
  old-generation object count reached 2.2-2.5 million in three of the four
  64 KiB runs, against at most 0.3 million for the native route and
  0.13 million with the ablation. These comparisons are exploratory. The issue asked for
  a diagnosis, so no primary comparison was declared (D6).
- Growth arrives in steps. In the 30 s series in `summary.md`, for example,
  `4.0.9-falcon-h1-rack-1048576-c8-r1p4` reads 316, 813, 815, 1,883, then
  823 MiB.

## What the memory is

### Reachable during the load

At 210 s into each window, the probe dumped the heap, ran a full GC with
immediate sweep, and dumped it again. The second dump holds the objects
reachable after that GC, plus whatever the host allocated after it, since
requests keep running during the 0.8-4.8 s pair. `holders.rb` counts
the finished Async tasks in it (no fiber, no block left) and the chains they
form task to task.

- In every control run the reachable finished tasks formed chains. The
  longest chain per run was 26 to 18,208 tasks long. In every ablation run
  the longest chain was one task.
- The largest snapshots: `3.4.12-falcon-h1-rack-65536-c64-r1p4` had
  1,371 MiB reachable after the full GC, with an 18,208-task chain.
  `3.4.12-falcon-h1-rack-1048576-c8-r2p1` had 2,690 MiB reachable, with a
  1,931-task chain of 1 MiB responses. A separate run in `anchors/` had
  3,212 MiB reachable, with a 44,656-task chain.
- Ablation runs kept 44-140 MiB reachable at the same point, the requests
  in flight and the process's own objects.

A snapshot catches a chain at whatever length it has then. A chain stops
being reachable when its holder lets go of its first task, so most
snapshots show far less than the run's peak.

### Old garbage once released

A retained response survives several minor GCs and is promoted, so once its
chain is released it waits for a major GC. Live slots in the 30 s series
swing accordingly: `4.0.9-falcon-h1-rack-65536-c64-r2p1` reads 1,459, 206,
1,464 and 246 thousand. In `4.0.9-falcon-h1-rack-65536-c64-r1p4`, 1,346 MiB
of old objects were in the first dump and not the second, most of it
798,569 strings. They include 18,995 HTTP/1.1 requests with their Rack
inputs and responses, about 19,000 completed calls. Requests kept running
during that run's 2.2 s pair, so some of them may have been released during
the pair rather than before it. This is the pattern phase 2
recorded: in its clearest run, live slots reached 2.0 million against about
0.2 million, and the 1 MiB run rose, fell and rose again.

### Memory glibc keeps

After the load stopped, the driver exited and closed its connections, and
the host idled for 30 s:

- An idle process runs no GC, so the old garbage stayed. Ruby's
  `memsize_of_all` before a forced GC was 21-544 MiB.
- After a full GC, `memsize_of_all` was 19-61 MiB in every run, and
  `mallinfo2` counted 23-37 MiB that malloc had handed out and not had back.
  Live slots were 101-112 thousand after the probes, below or near every
  run's figure at the window's start (103-215 thousand). The Ruby heap
  therefore returned to its pre-load size.
- RSS did not return. After the full GC it was at most 101 MiB below its
  value at the stop, for example 4,831 MiB with 20 MiB of Ruby memsize in
  `3.4.12-falcon-h1-1048576-c8-r1p1`. `mallinfo2` counted 76-4,808 MiB free
  in glibc's arenas at that point, 4,808 MiB in that run. `GC.compact`
  returned at most 47 MiB. `malloc_trim(0)` brought every run down to
  60-241 MiB.

So the RSS that remains after a burst is glibc keeping freed memory, which
only an explicit trim returns. The growth itself is reachable Ruby objects.

## What holds a chain

`anchors/rack-3.4.12-a2.txt` follows the 44,656-task chain to what holds its
first task. That task is the local `handler` of `RackGuard#call`, which is
captured by the block of the request task that `RackGuard#call` starts
(`gems/connectrpc-falcon/lib/connectrpc/falcon/rack_guard.rb`). The block
is reached through the proc of an Async task fiber. That fiber references
only its proc, one other fiber and its thread, so its stack is gone, and
other fibers still reference it.

The matrix's `holders.jsonl` names the holder of each chain's first task.
For the longest chain of the 16 control runs:

- 5 were held by a closure environment, `IMEMO(env)`.
- 1 was held by a fiber.
- 10 had an empty holder name. On Ruby 3.4.12, where `holders.rb` names VM
  roots, that means the dump records no referrer and no root for the task
  (3 runs). On Ruby 4.0.9 the empty name also covers VM roots, so those 7
  runs and the `anchors/` native runs are unattributed.

A Ruby closure keeps every local of the method that created it, so any
long-lived block in a method that has the handler in scope can start a
chain. Removing one such capture would leave the others. That is why the
ablation targets the link rather than the holders.

## Probes that ruled out alternatives

- **Uncollected garbage as the cause.** The ablation changed no GC setting
  and removed the growth, so garbage alone does not explain it. A full GC
  during the load freed up to 1,346 MiB of old objects in one run, and left
  up to 2,690 MiB reachable in another. The garbage is what a chain leaves
  once it is released.
- **Allocator fragmentation as the cause.** The ablation kept RSS flat with
  the same allocator and settings. At the RSS peak of
  `4.0.9-falcon-h1-rack-65536-c64-r1p4`, malloc had 1,358 of 1,817 MiB in
  use, and once the objects were freed every run had 23-37 MiB in use.
  glibc's retention explains why RSS stays high afterwards, not why it rose.
  `MALLOC_ARENA_MAX` and jemalloc ablations were therefore not run. jemalloc
  is also not installed on this machine.
- **The harness's own per-call arrays.** `HostSide` appends a timestamp and a
  call id per call to two arrays, 16 bytes per call, about 8 MiB at
  500,000 calls. The
  ablation runs kept the same arrays and stayed flat.
- **Falcon's HTTP/1.1 disconnect watcher, Rack translation and Falcon's
  middleware.** The ablation changed only `Async::List`. The watcher, the
  Rack adapter and the middleware ran as in the controls, and the growth
  was gone.

## Retiring `falcon:bench:http1` (#318)

The diagnosis needed neither the script nor the `--fallback --no-watcher`
ablation that no harness group runs. It reused the harness's host side and
Go driver, and the ablation removed the growth with the watcher running.

## What it suggests

- **Upstream.** The robust fix is in async: clear `tail` in
  `List#remove!`, or drop a finished task's links or result.
  `async-list-report.md` has a draft report with a reproduction that needs
  only async (`method/async_list_repro.rb`). Filing it needs Jim's go-ahead.
- **A library-side workaround** in connectrpc-async (which creates handler
  tasks) or connectrpc-falcon (whose Rack fallback adds a closure) is a
  separate decision. Options are in the pull request, not in this
  directory's scope.
- **Earlier baselines.** Falcon and the Async `Host` both create handler
  tasks through `ServerSession#dispatch`, so earlier memory figures for
  them may include this retention wherever a chain formed. They depend on window length and on timing, as phase 2's
  intermittent growth showed. The CPU findings stand. Retained objects add
  GC work, so some of the fallback's CPU spread at concurrency 64 may come
  from here. These runs do not measure that.

## Limits

- Two rounds per variant and no predeclared primary comparison. Every
  difference between routes is exploratory. The ablation result does not
  rest on a comparison of means: all 16 control runs formed chains and 15
  grew by more than 50 MiB, while all 16 ablation runs stayed under 50 MiB
  with no chain longer than one task.
- Growth varies widely between rounds of the same variant, for example
  1,500 and 176 MiB for the Ruby 3.4.12 fallback at 64 KiB. A chain grows
  until its holder lets go, so its size depends on timing.
- The heap dump pair at 210 s takes 0.8-4.8 s and slows the host. Window
  figures stop before it. The pair is not an atomic snapshot, as the
  section on reachable objects describes.
- Six Ruby 4.0.9 runs ended with a one-minute load average of 2.9-11.7 from
  other work on the host. Each still matches the other round of its variant
  on the classification: chains for the controls, and flat RSS with no
  chain for the ablations. They were not rerun because no conclusion here depends on their
  sizes or CPU figures.
- The scripts were uncommitted when the matrix ran. `holders.rb` started
  naming VM roots between the two Rubies, and nothing else changed during
  the matrix. RuboCop fixes afterwards changed layout only. `summarize.rb`,
  `holders.rb`, `anchor.rb` and the reproduction give the committed outputs
  after those fixes. `drive.rb`, `probe.rb` and `matrix.rb` were not rerun.
- The full path to a fiber was traced for the 44,656-task chain only. The
  matrix records each chain head's direct holder, and 10 of the 16 longest
  chains have none named.
