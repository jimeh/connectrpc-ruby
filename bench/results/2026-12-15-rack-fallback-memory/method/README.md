# Method

These scripts produced the evidence in this directory for
[#316](https://github.com/jimeh/connectrpc-ruby/issues/316). They reuse the
phase 2 harness sides unchanged: `bench/ruby/host_server.rb` under the Falcon
launcher serves the Peer echo, and the Go peer's closed-loop `load` mode
drives it over HTTP/1.1 through the harness control protocol. Nothing in the
library or the harness changed.

| File | Role |
| --- | --- |
| `drive.rb` | Runs one host against the Go driver, then keeps the host alive after the load stops and runs the after-load probes. Appends a run record and every probe line to `results.jsonl`. |
| `probe.rb` | Loaded into the host process with `RUBYOPT=-r`. Samples once a second and runs probes on request. Also holds the Async ablation. |
| `holders.rb` | Reads one heap dump pair and reports old objects found only in the first dump, what the second dump holds, and the finished Async tasks in the second dump with the chains they form and each chain head's direct holder. |
| `matrix.rb` | Runs the matrix through `drive.rb`, analyzes each run's dump pair with `holders.rb` into `holders.jsonl`, and deletes the dumps. |
| `summarize.rb` | Renders `summary.md`'s tables from `results.jsonl` and `holders.jsonl`. The header above them is written by hand. |
| `anchor.rb` | Follows the longest chain in one second dump to what holds its first task, and tallies what the chain's tasks reference. Its output is in `../anchors/`. |
| `async_list_repro.rb` | The reproduction with async alone, for `../async-list-report.md`. |

## A run

1. `drive.rb` starts the host side with the probe loaded and pinned to CPUs
   3-4. It then starts the Go driver pinned to CPUs 1-2 with
   `GOMAXPROCS=2`, using phase 2's driver configuration: Connect, HTTP/1.1
   plaintext, one pooled connection per concurrent call.
2. Warm-up lasts 5 s and the window 240 s. At 210 s into the window the
   probe writes a heap dump pair: `ObjectSpace.dump_all` as the heap stands,
   then a full GC with immediate sweep, then a second dump. The pair took
   0.36-4.84 s in the matrix, and the host keeps serving requests meanwhile:
   2,097-24,808 objects in the anchor runs' second dumps were allocated
   after the first. So the second dump is not only what survived the GC.
   Window figures in `summary.md` use the samples before the dump.
3. At the window's end the Go driver finishes its calls and exits, which
   closes its connections. The host stays up, idle, for 30 s.
4. The probes then run in order, each followed by 2 s of samples: a class
   census, a full GC, a second census, `GC.compact` and `malloc_trim(0)`.
   The census walk allocates and can trigger GCs. Since the matrix it also
   records the heap's memsize and the GC counts before the walk.
5. The host side finishes, and its record and the driver's go into the run
   record with the run-level and per-process environment records (D6),
   sanitized as the harness sanitizes them. Since the matrix the run record
   also holds the load average at the start; the matrix's records have it
   only at the end.
6. `drive.rb` exits 1 when either side reports a failure, the driver
   completes no call in the window, a probe fails, or the ablation was
   requested and not installed. It stores that list in the run record as
   `failures`. `matrix.rb` then keeps that run's dumps and skips its
   analysis, and `summarize.rb` marks the run as failed in its per-run
   tables. A probe that never writes its completion marker, for example
   because the sampler thread died, makes `drive.rb` raise before it writes
   the run record. That run exits non-zero with no record, so it has no
   summary row.
   These checks were added after the matrix ran; every matrix run passed
   them.

Each sample records RSS (`VmRSS`) and its anonymous part, `GC.stat` (live
and free slots, pages, old objects and their limit, malloc and oldmalloc
increase and limits, GC counts), the last GC's `major_by`, and glibc's
`mallinfo2` (`uordblks` is memory malloc has handed out and not had back,
`fordblks` free memory it keeps).

## The ablation

With `PROBE_ASYNC_UNLINK=1` the probe prepends a module to `Async::List`, so
`remove!` also clears the removed node's `tail`. Async 2.46.0 clears only
`head`. The probe installs it once Async is loaded, before the host is
prepared, and records an `ablation` line. Nothing else changes.

## The matrix

```sh
mise run bench:peer
mise run falcon:setup
MISE_RUBY_VERSION=4.0.9 mise run falcon:setup
ruby bench/results/2026-12-15-rack-fallback-memory/method/matrix.rb \
  --out vendor/bench/rack-fallback/matrix --ruby 4.0.9 --machine NAME
ruby bench/results/2026-12-15-rack-fallback-memory/method/matrix.rb \
  --out vendor/bench/rack-fallback/matrix --ruby 3.4.12 --machine NAME
ruby bench/results/2026-12-15-rack-fallback-memory/method/summarize.rb \
  vendor/bench/rack-fallback/matrix/results.jsonl vendor/bench/rack-fallback/matrix/holders.jsonl
```

Each Ruby runs two rounds. Each round runs both scenarios (64 KiB at
concurrency 64, then 1 MiB at concurrency 8), and each scenario runs four
variants: `falcon-h1` and `falcon-h1-rack`, each with and without the
ablation. Round 1 uses a seeded order (seed 316) and round 2 the reverse, so
each variant runs in mirrored positions. With seed 316 that puts the
controls at positions 1 and 4 and the ablation runs at 2 and 3. `matrix.rb`
now appends its options and the order to `matrix.jsonl`, one line per
invocation. A run takes about 5
minutes, and the 32 runs took about 2 h 40 min.

## The anchor runs

`../anchors/` holds five more runs without the ablation, each with a 150 s
window, one heap dump pair at 140 s and a 2 s rest: the fallback at 64 KiB
and concurrency 64 on Ruby 3.4.12 (`a1`, `a2`) and the native route at the
same settings on Ruby 4.0.9 (`a1` to `a3`). They used `drive.rb` directly,
with earlier versions of the scripts (their run records hold the tree
hashes), for example:

```sh
ruby bench/results/2026-12-15-rack-fallback-memory/method/drive.rb   --ruby 3.4.12 --host falcon-h1-rack --payload 65536 --concurrency 64   --window 150 --rest 2 --dump-at 140 --tag a2   --dump-dir vendor/bench/rack-fallback/dumps   --out vendor/bench/rack-fallback/anchors.jsonl
ruby bench/results/2026-12-15-rack-fallback-memory/method/anchor.rb   vendor/bench/rack-fallback/dumps/3.4.12-falcon-h1-rack-65536-c64-a2-0-gc.jsonl
```

`anchors/holders.jsonl` is `holders.rb` on each pair, and the `.txt` files
are `anchor.rb` on each second dump.

`holders.rb` treats an `Async::Task` that references no fiber and no block as
finished. That also accepts a task whose block returned while a child still
runs, which is not yet removed from its parent. `anchor.rb`'s reference
tally checks a chain for that. A chain is a run of finished tasks linked
task to task. `holders.rb` names a chain head's direct holder by class, or
`ROOT(...)` for a VM root; that naming was added between the two halves of
the matrix. With it, an empty holder name means the head has no referrer
and no root in the dump. The Ruby 4.0.9 matrix reports came from the
earlier version, where a head held only by a root also shows an empty name,
and their dumps are deleted. In the anchor dumps, rerun with the current
version, no chain head was held by a root.
