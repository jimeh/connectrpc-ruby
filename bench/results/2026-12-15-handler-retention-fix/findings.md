# Handler retention fix: rerun findings

This directory reruns the reproduction from
[#316](https://github.com/jimeh/connectrpc-ruby/issues/316)
([findings](../2026-12-15-rack-fallback-memory/findings.md)) against the
fix for [#322](https://github.com/jimeh/connectrpc-ruby/issues/322).
`summary.md` has the per-run tables and the environment.

The fix has two parts. connectrpc-async clears a removed `Async::List`
node's `tail`, and hosts no longer return responses from their per-request
tasks. The rerun loads the library as shipped, without #316's bench-side
ablation.

## Result

The retention #316 found is gone on both Rubies, at both payload settings
and on both routes:

- Seven of the eight rerun runs grew by 11-30 MiB. In #316, the runs
  without the ablation grew by 22-7,231 MiB, and 15 of those 16 grew by
  more than 50 MiB.
- The two confirmation runs took heap dumps. They found no chain longer
  than one task and no finished task holding a response. In #316's dumps
  of the same cell, both controls had a chain of 46 tasks, and even the
  ablation runs had 43-48 finished tasks holding a response.

The eighth rerun run is Ruby 4.0.9 `falcon-h1` at 1 MiB and concurrency 8.
It grew by 54 MiB, and the two confirmation runs of that cell grew by 80
and 64 MiB. That growth is not retention. It is free memory that glibc
keeps in its arenas, as the next section shows.

| Ruby | Scenario | `falcon-h1` | `falcon-h1-rack` |
| --- | --- | --- | --- |
| 4.0.9 | 64 KiB, c64 | 13 | 18 |
| 4.0.9 | 1 MiB, c8 | 54 (confirmation runs: 80, 64) | 30 |
| 3.4.12 | 64 KiB, c64 | 11 | 11 |
| 3.4.12 | 1 MiB, c8 | 19 | 16 |

## The 1 MiB `falcon-h1` cell on Ruby 4.0.9

Three runs of this cell crossed the 50 MiB line that #316 used to classify
growth. Each one shows the same pattern:

- **No chains and no held responses.** The confirmation runs' second dumps
  held 46 and 56 finished tasks. None held a response, and the longest
  chain was one task.
  - The tasks' promises referenced only their own mutex and condition
    variable, plus an `HTTP1Resource` in 8 of them. There is one such
    resource per connection, and concurrency 8 means eight connections.
  - In #316, the controls of this cell held 46 and 49 responses in chains
    of 46. The ablation runs still held 43 and 48 responses, through task
    results, each in a chain of one.
- **Live objects stayed flat.** Live slots stayed between 104 and 128
  thousand in every 30 s sample, and old objects peaked at 122-139
  thousand. #316's ablation runs of this cell peaked at 104-105 thousand
  old objects.
- **The growth is free memory in glibc's arenas.** These figures are from
  `mallinfo2`, in MiB, at each window's first sample and at its largest RSS
  sample:

  | Run | RSS | In use by malloc | Free in the arenas |
  | --- | --- | --- | --- |
  | `-p322` | 192 → 246 | 102 → 106 | 69 → 120 |
  | `-p322d1` | 169 → 253 | 89 → 118 | 58 → 116 |
  | `-p322d2` | 187 → 251 | 76 → 93 | 89 → 140 |

  The Ruby heap also grew by 17-31 pages of 64 KiB, about 1-2 MiB.
- **Most of the rise comes early.** In the confirmation runs most of it
  arrived within the first 30 s (170 → 226 and 188 → 245 MiB). After that,
  RSS rose slowly or moved up and down within a range. In the `-p322` run it
  oscillated between 193 and 242 MiB, and its maximum came 42 s into the
  window.
- **The starting point is lower, not the peak higher.** These runs started
  their windows at 169-193 MiB RSS. #316's ablation runs of the cell started
  at 245-262 MiB and peaked at 292-294 MiB. These runs peaked at 246-253 MiB.
  So their larger growth figure comes from a lower first sample. It is not
  a higher peak.
- **Everything was released.** After the load, a full GC left 27 MiB in use
  by malloc, and `malloc_trim(0)` brought RSS down to 55-69 MiB, as in every
  other run.

Growth measured from the window's first sample is sensitive to where glibc's
arenas stand when the window opens, and at 1 MiB per body that can differ by
tens of MiB between runs. #316's ablation runs reached 49 MiB in this cell,
just under the line.

## Reproduction

```sh
mise run bench:peer
mise run falcon:setup
MISE_RUBY_VERSION=4.0.9 mise run falcon:setup
method=bench/results/2026-12-15-rack-fallback-memory/method
for ruby in 3.4.12 4.0.9; do
  for scenario in "65536 64" "1048576 8"; do
    set -- $scenario
    for host in falcon-h1-rack falcon-h1; do
      ruby "$method/drive.rb" --ruby "$ruby" --host "$host" \
        --payload "$1" --concurrency "$2" --window 240 --rest 30 \
        --tag p322 --machine NAME --out vendor/bench/322/results.jsonl
    done
  done
done
# Confirmation runs, tags p322d1 and p322d2:
ruby "$method/drive.rb" --ruby 4.0.9 --host falcon-h1 --payload 1048576 \
  --concurrency 8 --window 240 --rest 30 --dump-at 210 \
  --dump-dir vendor/bench/322/dumps --tag p322d1 --machine NAME \
  --out vendor/bench/322/results.jsonl
ruby "$method/holders.rb" \
  vendor/bench/322/dumps/4.0.9-falcon-h1-1048576-c8-p322d1-0-live.jsonl \
  vendor/bench/322/dumps/4.0.9-falcon-h1-1048576-c8-p322d1-0-gc.jsonl
```

Each line of `holders.jsonl` wraps `holders.rb`'s output as
`{"run", "dump", "report"}`, the shape `matrix.rb` writes. The dumps were
deleted after the analysis.

## Limits

- Each cell ran once, and the 1 MiB `falcon-h1` cell on Ruby 4.0.9 ran three
  times. This is a check that the fix removes the retention, not a
  comparison of means.
- Only the eight rerun runs record a full 240 s window. The confirmation
  runs' window figures stop at the dump, as #316's do.
- Only HTTP/1.1 ran, as in #316. The HTTP/2 hosts (`falcon-h2`,
  `async-host`) create handlers through the same
  `ServerSession#dispatch`. The library's `task_retention_spec.rb` covers
  them over HTTP/2, but no bench run here does.
