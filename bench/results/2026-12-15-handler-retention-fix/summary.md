# Handler retention fix: rerun summary

Rendered by
[`../2026-12-15-rack-fallback-memory/method/summarize.rb`](../2026-12-15-rack-fallback-memory/method/summarize.rb)
from `results.jsonl` and `holders.jsonl`. The header above the tables is
written by hand.

The runs used #316's `drive.rb` unchanged, against revision `0b195c13` of
the #322 branch with a clean tree, without the ablation
(`PROBE_ASYNC_UNLINK` unset). That branch's `Internal::ListUnlink` was
installed and active in both Rubies' bench bundles. The eight rerun runs
(`-p322`) ran on 2026-12-15 from 11:25Z to 12:05Z, each with a 240 s
window, a 30 s rest and no heap dump. Their window figures therefore cover
the whole 240 s, where #316's stop at the dump at 210 s. The two
confirmation runs (`-p322d1`, `-p322d2`) ran from 12:07Z to 12:17Z with a
heap dump pair at 210 s, analyzed by #316's `holders.rb`. Their window
figures stop at the dump.

The machine was the 6-vCPU KVM guest on a Ryzen 5 5600GT that #316 used,
with the Go driver pinned to CPUs 1-2 (`GOMAXPROCS=2`) and the Ruby host to
CPUs 3-4. Both Rubies loaded the same stack as #316: async 2.46.0,
async-http 0.105.0, falcon 0.57.0, protocol-rack 0.23.0, protocol-http
0.72.1, io-stream 0.14.0, io-event 1.22.3, rack 3.2.9, with no `RUBY_GC_*`
or `MALLOC_ARENA_MAX` setting. The connectrpc gems still report 0.5.4,
loaded from the branch. The Go driver was go1.27.3. Every run passed its
call checks.

The load average was recorded at each run's start and end, and no other
work ran on the host. The five-minute average was 1.32-1.88 at the start
and end of the eight rerun runs. It rose to 2.22 by the end of the first
confirmation run, which wrote a heap dump pair, and `holders.rb`
analyzed that pair between the two confirmation runs. The second
confirmation run started at 2.22 and ended at 2.46.

Growth is the window's largest RSS sample minus its first, in MiB.

| Run | Calls | RSS start / max / end (MiB) | Growth | Old objects max | Majors |
| --- | --- | --- | --- | --- | --- |
| 3.4.12-falcon-h1-rack-65536-c64-p322 | 393498 | 133 / 144 / 139 | 11 | 119907 | 3 |
| 3.4.12-falcon-h1-65536-c64-p322 | 460105 | 122 / 133 / 132 | 11 | 109366 | 29 |
| 3.4.12-falcon-h1-rack-1048576-c8-p322 | 79087 | 218 / 234 / 213 | 16 | 107917 | 405 |
| 3.4.12-falcon-h1-1048576-c8-p322 | 88672 | 183 / 202 / 201 | 19 | 107847 | 34 |
| 4.0.9-falcon-h1-rack-65536-c64-p322 | 421749 | 137 / 155 / 155 | 18 | 113809 | 3 |
| 4.0.9-falcon-h1-65536-c64-p322 | 508245 | 164 / 177 / 174 | 13 | 109869 | 1 |
| 4.0.9-falcon-h1-rack-1048576-c8-p322 | 81820 | 242 / 272 / 230 | 30 | 128261 | 217 |
| 4.0.9-falcon-h1-1048576-c8-p322 | 90552 | 193 / 246 / 212 | 54 | 139435 | 26 |
| 4.0.9-falcon-h1-1048576-c8-p322d1 | 93058 | 170 / 249 / 249 | 80 | 122091 | 36 |
| 4.0.9-falcon-h1-1048576-c8-p322d2 | 91838 | 188 / 251 / 216 | 64 | 127819 | 30 |

After the load stopped (RSS in MiB; Ruby memsize and malloc in use in MiB). The census walks every object and itself triggers GCs, so its memsize is not the heap as it stood at rest:

| Run | RSS at stop | RSS after rest | memsize at first census | RSS after full GC | memsize at second census | malloc in use after GC | RSS after trim |
| --- | --- | --- | --- | --- | --- | --- | --- |
| 3.4.12-falcon-h1-rack-65536-c64-p322 | 139 | 139 | 46 | 137 | 16 | 20 | 64 |
| 3.4.12-falcon-h1-65536-c64-p322 | 131 | 131 | 36 | 131 | 19 | 20 | 63 |
| 3.4.12-falcon-h1-rack-1048576-c8-p322 | 213 | 213 | 66 | 213 | 12 | 27 | 58 |
| 3.4.12-falcon-h1-1048576-c8-p322 | 201 | 201 | 32 | 201 | 13 | 28 | 67 |
| 4.0.9-falcon-h1-rack-65536-c64-p322 | 154 | 154 | 45 | 153 | 14 | 20 | 66 |
| 4.0.9-falcon-h1-65536-c64-p322 | 175 | 175 | 51 | 174 | 17 | 20 | 66 |
| 4.0.9-falcon-h1-rack-1048576-c8-p322 | 231 | 231 | 63 | 232 | 10 | 26 | 55 |
| 4.0.9-falcon-h1-1048576-c8-p322 | 224 | 224 | 31 | 200 | 10 | 27 | 55 |
| 4.0.9-falcon-h1-1048576-c8-p322d1 | 253 | 253 | 41 | 256 | 10 | 27 | 69 |
| 4.0.9-falcon-h1-1048576-c8-p322d2 | 231 | 231 | 57 | 233 | 10 | 27 | 67 |

RSS in MiB / live heap slots in thousands, every 30 s from the window's start (the heap dump runs at 210 s and the load stops at 240 s):

- 3.4.12-falcon-h1-rack-65536-c64-p322: 133/150, 134/164, 137/155, 138/152, 137/163, 138/150, 139/161, 140/152, 138/154, 139/135
- 3.4.12-falcon-h1-65536-c64-p322: 122/135, 127/137, 127/134, 125/141, 128/140, 131/137, 130/147, 130/137, 131/138, 131/127
- 3.4.12-falcon-h1-rack-1048576-c8-p322: 218/109, 221/103, 221/103, 221/108, 223/111, 224/110, 215/109, 214/109, 213/108, 213/114
- 3.4.12-falcon-h1-1048576-c8-p322: 183/109, 184/108, 188/108, 188/112, 184/111, 183/109, 202/109, 187/110, 201/105, 201/110
- 4.0.9-falcon-h1-rack-65536-c64-p322: 137/154, 145/155, 148/166, 149/165, 150/155, 151/174, 152/158, 153/155, 155/163, 154/136
- 4.0.9-falcon-h1-65536-c64-p322: 164/154, 172/154, 170/154, 171/157, 171/163, 175/154, 174/157, 173/150, 174/159, 175/136
- 4.0.9-falcon-h1-rack-1048576-c8-p322: 242/112, 246/114, 245/116, 252/105, 244/113, 236/119, 252/119, 249/114, 230/119, 231/124
- 4.0.9-falcon-h1-1048576-c8-p322: 193/106, 204/128, 235/110, 225/108, 208/115, 204/105, 242/111, 195/108, 224/104, 224/109
- 4.0.9-falcon-h1-1048576-c8-p322d1: 170/110, 226/112, 237/115, 244/113, 247/117, 249/108, 249/116, 249/122, 253/107, 253/113
- 4.0.9-falcon-h1-1048576-c8-p322d2: 188/109, 245/106, 242/104, 215/121, 227/118, 216/106, 246/119, 216/110, 231/113, 231/119

Heap dump pairs during the load (holders.rb). The second dump follows a full GC, but requests keep running during the pair, so it also holds objects allocated after the GC, and the first dump holds objects released during the pair:

| Run | Dump | Second dump memsize (MiB) | Finished tasks in second dump | Holding a response | Longest chain | Old objects in the first dump only (MiB) |
| --- | --- | --- | --- | --- | --- | --- |
| 4.0.9-falcon-h1-1048576-c8-p322d1 | 0 | 77 | 46 | 0 | 1 | 28 |
| 4.0.9-falcon-h1-1048576-c8-p322d2 | 0 | 56 | 56 | 0 | 1 | 24 |
