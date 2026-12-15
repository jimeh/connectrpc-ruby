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
| `holders.rb` | Reads one heap dump pair and reports what the full GC freed, what survived, and the reachable finished Async tasks and the chains they form. |
| `matrix.rb` | Runs the matrix through `drive.rb`, analyzes each run's dump pair with `holders.rb` into `holders.jsonl`, and deletes the dumps. |
| `summarize.rb` | Renders `summary.md` from `results.jsonl` and `holders.jsonl`. |
| `async_list_repro.rb` | The reproduction with async alone, for `../async-list-report.md`. |

## A run

1. `drive.rb` starts the host side with the probe loaded and pinned to CPUs
   3-4. It then starts the Go driver pinned to CPUs 1-2 with
   `GOMAXPROCS=2`, using phase 2's driver configuration: Connect, HTTP/1.1
   plaintext, one pooled connection per concurrent call.
2. Warm-up lasts 5 s and the window 240 s. At 210 s into the window the
   probe writes a heap dump pair: `ObjectSpace.dump_all` as the heap stands,
   then a full GC with immediate sweep, then a second dump. The pair takes
   0.8-4.8 s, and the host keeps serving requests meanwhile: 4,000-21,000
   objects in the second dump of the anchor runs were allocated after the
   first. Window figures in `summary.md` use the samples before the dump.
3. At the window's end the Go driver finishes its calls and exits, which
   closes its connections. The host stays up, idle, for 30 s.
4. The probes then run in order, each followed by 2 s of samples: a class
   census, a full GC, a second census, `GC.compact` and `malloc_trim(0)`.
5. The host side finishes, and its record and the driver's go into the run
   record with the run-level and per-process environment records (D6),
   sanitized as the harness sanitizes them.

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
each variant runs in mirrored positions. A run takes about 5 minutes, and the
32 runs took about 2 h 40 min.

`holders.rb` treats an `Async::Task` that references no fiber and no block as
finished. A chain is a run of finished tasks linked task to task. The Ruby
4.0.9 reports list a chain head held only by a VM root under an empty holder
name. The 3.4.12 reports name it `ROOT(...)`, after a change made between the
two halves.
