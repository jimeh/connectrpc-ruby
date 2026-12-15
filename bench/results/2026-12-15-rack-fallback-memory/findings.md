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

The growth is Ruby objects kept reachable during the load: finished Async
handler tasks and the responses they returned, including the payloads. It
is not a native leak, and not garbage the GC fails to collect. Old garbage
and memory that glibc keeps both follow from the retention. The link that
keeps the tasks is in async 2.46.0, the current release, and it affects the
native route as well as the Rack fallback:

- `Async::List#remove!` clears a removed node's `head` but leaves its `tail`
  pointing at the node that followed it when it was removed
  (`lib/async/list.rb`, the commented-out `# node.tail = nil`).
- Every request's handler task is a child of one session-wide task
  (`ConnectRPC::Async::ServerSession#dispatch` creates it under
  `@lifetime`). Handlers mostly finish in creation order, so a removed
  handler's `tail` usually points at a later handler, which is removed in
  turn with a `tail` of its own.
- A finished task keeps its result in its promise. A handler's result is
  its `Protocol::HTTP::Response`, whose body holds the response payload.
- So a finished handler that something still references keeps its successor
  at removal, that task's successor, and so on, with their responses. When
  handlers finish in creation order, that is every handler removed after it,
  and the chain grows while the reference lives. A closure created where a
  handler is in scope keeps it. The Rack fallback's request task block, for
  example, captures `RackGuard#call`'s locals, including `handler`.

Clearing `tail` on removal, applied from the bench side, removed the growth
in every run on both Rubies, both scenarios and both routes. Once a chain is
released, its promoted objects are old-generation garbage that only a major
GC frees. glibc keeps much of the freed memory, so RSS can stay high until
`malloc_trim`.

## Reproduction

Each Ruby ran two rounds. Each round ran each scenario with four variants:
`falcon-h1` and `falcon-h1-rack`, with and without the ablation. Round 2 ran
round 1's seeded order in reverse. Every run had a 240 s window, 24 times
phase 2's, and phase 2's driver configuration: Connect over HTTP/1.1
plaintext, one pooled connection per concurrent call. Growth is the
window's largest RSS sample minus its first, in MiB, taken before the heap
dump at 210 s. Each cell lists both rounds.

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
  0.13 million with the ablation. These comparisons are exploratory. The
  issue asked for a diagnosis, so no primary comparison was declared (D6).
- Growth arrives in steps. In the 30 s series in `summary.md`, for example,
  `4.0.9-falcon-h1-rack-1048576-c8-r1p4` reads 316, 813, 815, 1,883, then
  823 MiB.

## What the memory is

### Retained during the load

At 210 s into each window, the probe dumped the heap, ran a full GC with
immediate sweep, and dumped it again. Requests keep running during the
pair, which took 0.36-4.84 s. The second dump therefore holds what survived
the GC plus what the host allocated after it, including tasks that finished
after the GC and are already unreferenced. `holders.rb` finds the finished
Async tasks in the second dump (no fiber, no block left), the chains they
form task to task, and what references each chain's first task.

- Every control run's second dump had chains, the longest per run 26 to
  18,208 tasks. Every ablation run's longest chain was one task. So the link
  forms chains on both routes, and the ablation removes them.
- A chain shows retention only when something holds its first task. In 11
  of the 16 control runs, at least one chain's first task had a named
  holder: a closure environment or a fiber. The largest held chains were
  18,208 tasks in `3.4.12-falcon-h1-rack-65536-c64-r1p4`, with 1,371 MiB in
  the second dump, and 1,931 tasks of 1 MiB responses in
  `3.4.12-falcon-h1-rack-1048576-c8-r2p1`, with 2,690 MiB.
- A separate run in `anchors/` held a 44,656-task chain, with 3,212 MiB in
  the second dump. 44,464 of those tasks were already tasks in the first
  dump, so the chain persisted across the GC. It is held as described below.
- The other chains' first tasks had no named holder (see below). A chain
  whose first task nothing references is not retained, whatever its
  length: it shows the link forming. In the three native anchor dumps the
  longest chain is of this kind, and only 1 of 160, 3 of 115 and 67 of 223
  of its tasks had been tasks in the first dump, so they mostly finished
  during the pair. Age alone does not separate the two kinds: the rack `a1`
  anchor's 127-task chain is held by a closure environment, and only 1 of
  its tasks was in the first dump.
- Ablation runs had 44-140 MiB in the second dump: the requests in flight
  and the process's own objects.

`holders.rb` treats a task with no fiber and no block as finished. A task
whose block has returned while a child still runs passes that test without
being removed from its parent. Every task in the longest chain of the five
anchor dumps referenced exactly a promise and one task, the shape of a
removed task (`anchor.rb`'s tally in `anchors/`). The matrix dumps were
deleted after analysis, so their chains cannot be checked the same way.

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
during that run's 2.2 s pair, so some of those objects may have been
released during the pair rather than before it. This is the pattern phase 2
recorded: in its clearest run, live slots reached 2.0 million against about
0.2 million, and the 1 MiB run rose, fell and rose again.

### Memory glibc keeps

glibc returned some freed memory on its own. The largest growth,
`3.4.12-falcon-h1-rack-1048576-c8-r1p4`, peaked at 7,444 MiB RSS with
140 MiB in use by malloc and 7,299 MiB free in its arenas. One sample
earlier, 5,374 MiB had been in use. RSS fell to 2,895 MiB by the window's
end and to 1,343 MiB as the driver shut down.

After the load stopped, the driver exited and closed its connections, and
the host idled for 30 s. Then the probes ran: a census, a full GC, a second
census, `GC.compact` and `malloc_trim(0)`.

- The census walks every object, allocates as it goes, and triggered GCs in
  30 of the 32 runs. Its `memsize_of_all` (21-544 MiB at the first census,
  19-61 MiB at the second) is therefore not the heap as it stood. The
  samples are the record here.
- After the full GC, live slots were 101-112 thousand in every run, below
  or near every run's figure at the window's start (104-203 thousand), and
  `mallinfo2` counted 24-37 MiB in use by malloc. The live objects had
  returned to their pre-load count. The Ruby heap's pages had not: up to
  3,214 pages (about 200 MiB) stayed allocated after the GC, against 79-122
  at boot.
- RSS did not return. After the full GC it was at most 101 MiB below its
  value when the load stopped, for example 4,831 MiB in
  `3.4.12-falcon-h1-1048576-c8-r1p1`. `mallinfo2` counted 76-4,808 MiB free
  in glibc's arenas at that point, 4,808 MiB in that run. `GC.compact`
  returned at most 47 MiB. `malloc_trim(0)` brought every run down to
  60-241 MiB.

So the RSS that remains after a burst is freed memory glibc keeps, and a
trim shows it is reclaimable. The growth itself is retained Ruby objects.

## What holds a chain

`anchors/rack-3.4.12-a2.txt` follows the 44,656-task chain to what holds its
first task. That task is the local `handler` of `RackGuard#call`, which is
captured by the block of the request task that `RackGuard#call` starts
(`gems/connectrpc-falcon/lib/connectrpc/falcon/rack_guard.rb`). The block
is reached through the proc of an Async task fiber. That fiber references
its proc, one other fiber, an array and its thread, which suggests its
stack is gone. The trace stops at the fiber, so it does not show what keeps
the fiber itself.

`holders.jsonl` names the direct holder of each chain's first task. For the
longest chain of the 16 control runs, 5 were closure environments,
`IMEMO(env)`, 1 was a fiber and 10 had no named holder. On Ruby 3.4.12
(3 of the 10), that means no referrer and no root. The Ruby 4.0.9 reports
(7) came from an earlier `holders.rb` that also left a root-only holder
unnamed, and their dumps are deleted. In every anchor dump, rerun with the
current `holders.rb` and `anchor.rb`, the unattributed heads had no
referrer and `roots=[]`. Six of the 8 native-route
longest chains are unattributed, so on that route these dumps do not show
what holds a chain, though 3 of those 6 runs had shorter chains with a
named holder.

A Ruby closure keeps every local of the method that created it, so any
long-lived block in a method that has the handler in scope can start a
chain. Removing one such capture would leave the others. That is why the
ablation targets the link rather than the holders.

## Probes that ruled out alternatives

- **Uncollected garbage as the cause.** The ablation changed no GC setting
  and removed the growth, so garbage alone does not explain it. The garbage
  is what a chain leaves once it is released.
- **Allocator fragmentation as the cause.** The ablation kept RSS flat with
  the same allocator and settings. At the RSS peak of
  `4.0.9-falcon-h1-rack-65536-c64-r1p4`, malloc had 1,358 of 1,817 MiB in
  use, and once the objects were freed every run had 24-37 MiB in use.
  glibc's retention explains why RSS stays high afterwards, not why it rose.
  `MALLOC_ARENA_MAX` and jemalloc ablations were therefore not run. jemalloc
  is also not installed on this machine.
- **The harness's own per-call arrays.** `HostSide` appends a timestamp and
  a call id per call to two arrays, 16 bytes per call, about 8 MiB at
  500,000 calls. The ablation runs kept the same arrays and stayed flat.
- **Falcon's HTTP/1.1 disconnect watcher, Rack translation and Falcon's
  middleware as independent causes.** The ablation changed only
  `Async::List`. The watcher, the Rack adapter and the middleware ran as in
  the controls, and the growth was gone. They still contribute: the traced
  holder is a closure in `RackGuard#call`, and the fallback grew more than
  the native route in 7 of 8 pairs.

The ablation prepends to `Async::List`, so it also changes the lists inside
`Async::Barrier` and `Async::Semaphore`. The heap evidence is direct
task-to-task links, and `method/async_list_repro.rb` shows the same
retention with async alone, so the effect comes from the task children
list.

## Retiring `falcon:bench:http1` (#318)

The diagnosis needed neither the script nor the `--fallback --no-watcher`
ablation that no harness group runs. It reused the harness's host side and
Go driver, and the ablation removed the growth with the watcher running.

## What it suggests

- **Upstream.** The robust fix is in async: clear a node's `tail` once
  `List#remove!` has removed it. Clearing a finished task's result would
  break `Task#wait` and leave the links, and clearing links when a task
  finishes is unsafe while children keep it attached. `async-list-report.md`
  has a draft report with a reproduction that needs only async
  (`method/async_list_repro.rb`). Filing it needs Jim's go-ahead.
- **A library-side workaround** in connectrpc-async (which creates handler
  tasks) or connectrpc-falcon (whose Rack fallback adds a closure) is a
  separate decision. Options are in the pull request, not in this
  directory's scope.
- **Earlier baselines.** Falcon and the Async `Host` both create handler
  tasks through `ServerSession#dispatch`, so earlier memory figures for them
  may include this retention wherever a chain was held. They depend on
  window length and on timing, as phase 2's intermittent growth showed. The
  CPU findings stand. Retained objects add GC work, so some of the
  fallback's CPU spread at concurrency 64 may come from here. These runs do
  not measure that.

## Limits

- Two rounds per variant and no predeclared primary comparison. Every
  difference between routes is exploratory. The ablation result does not
  rest on a comparison of means: 15 of the 16 control runs grew by more
  than 50 MiB and all formed chains, while all 16 ablation runs stayed under
  50 MiB with no chain longer than one task.
- The seeded order put every control at position 1 or 4 and every ablation
  run at position 2 or 3, in both rounds. Position is therefore not
  balanced across the ablation contrast. The growth ranges overlap (6-49
  MiB against 22-7,231 MiB), but the classification does not: 15 of 16
  controls grew by more than 50 MiB against none of the 16 ablation runs,
  and the longest chains were 26-18,208 tasks against 1. That contrast is
  far larger than an order effect would plausibly be.
- Growth varies widely between rounds of the same variant, for example
  1,500 and 176 MiB for the Ruby 3.4.12 fallback at 64 KiB. A chain grows
  until its holder lets go, so its size depends on timing.
- The heap dump pair at 210 s takes 0.36-4.84 s and slows the host. Window
  figures stop before it. The pair is not an atomic snapshot, as the
  section on retained objects describes.
- The load average was recorded at the end of each run, not at the start
  as D6 asks. The Ruby 4.0.9 half ran while other work was on the host: the
  five-minute average was 2.0-6.8 at the end of its first 13 runs. Those
  runs were not rerun. The uncontended Ruby 3.4.12 half (1.28-1.72)
  reproduces every classification, and no conclusion depends on their
  sizes or CPU figures.
- The scripts were uncommitted when the matrix ran, and the harness's tree
  hash does not identify their contents. `holders.rb` started naming VM
  roots between the two Rubies, and nothing else changed during the matrix.
  After the matrix, RuboCop fixes changed layout only. Review then added
  failure handling (`drive.rb`, `matrix.rb`, `summarize.rb`), a start-of-run
  load average (`drive.rb`), a pre-walk memsize in the census (`probe.rb`)
  and the reference tally (`anchor.rb`). None of these changes a committed
  figure. `summarize.rb`, `holders.rb`, `anchor.rb` and the reproduction
  give the committed outputs. `drive.rb`, `probe.rb` and `matrix.rb` were
  not rerun.
- The full path to a fiber was traced for the 44,656-task chain only. The
  matrix records each chain head's direct holder, and 10 of the 16 longest
  chains have none.
- Only HTTP/1.1 at two payload and concurrency settings ran. HTTP/2
  (`falcon-h2`, `async-host`) also creates handlers through
  `ServerSession#dispatch`, and phase 2 saw growth in 2 of `falcon-h2`'s
  264 runs. These runs do not cover it.
