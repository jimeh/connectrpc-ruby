# Rack fallback memory: matrix summary

Rendered by `method/summarize.rb` from `results.jsonl` and `holders.jsonl`.
The matrix ran on 2026-12-15 from 01:27Z to 04:08Z, Ruby 4.0.9 and then Ruby
3.4.12, from revision `115b7c6d` with this directory's scripts uncommitted.
Each run record holds the harness's tree-state hash, which covers tracked
changes and the names of untracked files, so it does not identify the
scripts' contents. The matrix used `matrix.rb`'s defaults: two rounds, seed
316, a 240 s window, the heap dump at 210 s and a 30 s rest. The machine was
the 6-vCPU KVM guest on a Ryzen 5 5600GT that phases 1 and 2 used, with the
Go driver pinned to CPUs 1-2 and the Ruby host to CPUs 3-4. Both Rubies
loaded async 2.46.0, async-http 0.105.0, falcon 0.57.0, protocol-rack
0.23.0, protocol-http 0.72.1, io-stream 0.14.0, io-event 1.22.3, rack 3.2.9
and the connectrpc gems at 0.5.4, with no `RUBY_GC_*` or `MALLOC_ARENA_MAX`
setting. The Go driver was go1.27.3 with `GOMAXPROCS=2`. All 32 runs passed
their call checks, and all 16 ablation runs recorded the ablation before
warm-up.

The load average was recorded at the end of each run only; D6 asks for the
start. The Ruby 4.0.9 half ran while other work was on the host: the
five-minute average at the end of its first 13 runs was 2.0-6.8, and of its
last three 1.56-1.79. The Ruby 3.4.12 half stayed at 1.28-1.72. The figures
below are memory figures, and the uncontended Ruby 3.4.12 half reproduces
every classification. CPU figures from these runs are not used.

Run ids are `RUBY-HOST-PAYLOAD-cCONCURRENCY-rROUNDpPOSITION`, with
`-unlink` for the Async ablation (`method/README.md`). The seeded order put
the controls at positions 1 and 4 and the ablation runs at 2 and 3 in both
rounds, so position is not balanced across that contrast. Growth is the
window's largest RSS sample minus its first. The window runs 240 s, and
these figures stop at the heap dump at 210 s.

| Run | Calls | RSS start / max / end (MiB) | Growth | Old objects max | Majors |
| --- | --- | --- | --- | --- | --- |
| 4.0.9-falcon-h1-65536-c64-r1p1 | 472922 | 164 / 399 / 250 | 235 | 136147 | 22 |
| 4.0.9-falcon-h1-rack-65536-c64-r1p2-unlink | 365128 | 140 / 148 / 147 | 8 | 127623 | 7 |
| 4.0.9-falcon-h1-65536-c64-r1p3-unlink | 466503 | 173 / 185 / 180 | 12 | 109332 | 1 |
| 4.0.9-falcon-h1-rack-65536-c64-r1p4 | 351145 | 193 / 1817 / 1816 | 1624 | 2438650 | 61 |
| 4.0.9-falcon-h1-1048576-c8-r1p1 | 73181 | 262 / 437 / 288 | 175 | 104717 | 675 |
| 4.0.9-falcon-h1-rack-1048576-c8-r1p2-unlink | 71572 | 275 / 317 / 287 | 42 | 115924 | 662 |
| 4.0.9-falcon-h1-1048576-c8-r1p3-unlink | 83436 | 245 / 294 / 267 | 49 | 104895 | 741 |
| 4.0.9-falcon-h1-rack-1048576-c8-r1p4 | 74839 | 316 / 1884 / 824 | 1569 | 243732 | 708 |
| 4.0.9-falcon-h1-rack-65536-c64-r2p1 | 327560 | 215 / 1768 / 1705 | 1552 | 2482523 | 33 |
| 4.0.9-falcon-h1-65536-c64-r2p2-unlink | 453848 | 171 / 186 / 183 | 15 | 109931 | 1 |
| 4.0.9-falcon-h1-rack-65536-c64-r2p3-unlink | 398632 | 139 / 148 / 147 | 8 | 125740 | 16 |
| 4.0.9-falcon-h1-65536-c64-r2p4 | 506623 | 169 / 191 / 177 | 22 | 111219 | 2 |
| 4.0.9-falcon-h1-rack-1048576-c8-r2p1 | 79815 | 423 / 1955 / 1392 | 1532 | 257878 | 795 |
| 4.0.9-falcon-h1-1048576-c8-r2p2-unlink | 88732 | 262 / 292 / 282 | 30 | 104816 | 777 |
| 4.0.9-falcon-h1-rack-1048576-c8-r2p3-unlink | 79462 | 294 / 319 / 271 | 25 | 117548 | 719 |
| 4.0.9-falcon-h1-1048576-c8-r2p4 | 87874 | 254 / 414 / 325 | 159 | 104726 | 824 |
| 3.4.12-falcon-h1-65536-c64-r1p1 | 454296 | 146 / 1130 / 978 | 984 | 293751 | 187 |
| 3.4.12-falcon-h1-rack-65536-c64-r1p2-unlink | 383566 | 130 / 164 / 162 | 34 | 118964 | 6 |
| 3.4.12-falcon-h1-65536-c64-r1p3-unlink | 463904 | 127 / 144 / 139 | 17 | 109845 | 21 |
| 3.4.12-falcon-h1-rack-65536-c64-r1p4 | 319149 | 129 / 1630 / 1630 | 1500 | 2224447 | 123 |
| 3.4.12-falcon-h1-1048576-c8-r1p1 | 81176 | 246 / 4913 / 4913 | 4667 | 155554 | 960 |
| 3.4.12-falcon-h1-rack-1048576-c8-r1p2-unlink | 77725 | 248 / 254 / 253 | 6 | 108024 | 1057 |
| 3.4.12-falcon-h1-1048576-c8-r1p3-unlink | 88038 | 237 / 276 / 249 | 39 | 105619 | 175 |
| 3.4.12-falcon-h1-rack-1048576-c8-r1p4 | 57018 | 213 / 7444 / 2895 | 7231 | 750355 | 1434 |
| 3.4.12-falcon-h1-rack-65536-c64-r2p1 | 376591 | 130 / 306 / 272 | 176 | 288779 | 47 |
| 3.4.12-falcon-h1-65536-c64-r2p2-unlink | 456682 | 129 / 146 / 139 | 17 | 111957 | 5 |
| 3.4.12-falcon-h1-rack-65536-c64-r2p3-unlink | 373950 | 137 / 145 / 145 | 7 | 123154 | 7 |
| 3.4.12-falcon-h1-65536-c64-r2p4 | 477567 | 141 / 434 / 365 | 293 | 160931 | 58 |
| 3.4.12-falcon-h1-rack-1048576-c8-r2p1 | 61901 | 218 / 3577 / 3577 | 3359 | 364997 | 1124 |
| 3.4.12-falcon-h1-1048576-c8-r2p2-unlink | 87007 | 249 / 278 / 268 | 28 | 105731 | 150 |
| 3.4.12-falcon-h1-rack-1048576-c8-r2p3-unlink | 69174 | 212 / 243 / 240 | 31 | 108233 | 1156 |
| 3.4.12-falcon-h1-1048576-c8-r2p4 | 83420 | 268 / 700 / 311 | 431 | 107474 | 636 |

After the load stopped (RSS in MiB; Ruby memsize and malloc in use in MiB). The census walks every object and itself triggers GCs, so its memsize is not the heap as it stood at rest:

| Run | RSS at stop | RSS after rest | memsize at first census | RSS after full GC | memsize at second census | malloc in use after GC | RSS after trim |
| --- | --- | --- | --- | --- | --- | --- | --- |
| 4.0.9-falcon-h1-65536-c64-r1p1 | 257 | 257 | 40 | 257 | 22 | 24 | 72 |
| 4.0.9-falcon-h1-rack-65536-c64-r1p2-unlink | 149 | 149 | 38 | 148 | 19 | 24 | 70 |
| 4.0.9-falcon-h1-65536-c64-r1p3-unlink | 179 | 179 | 39 | 178 | 21 | 24 | 69 |
| 4.0.9-falcon-h1-rack-65536-c64-r1p4 | 1776 | 1776 | 104 | 1763 | 37 | 27 | 158 |
| 4.0.9-falcon-h1-1048576-c8-r1p1 | 311 | 311 | 100 | 284 | 22 | 37 | 66 |
| 4.0.9-falcon-h1-rack-1048576-c8-r1p2-unlink | 283 | 283 | 93 | 285 | 20 | 35 | 74 |
| 4.0.9-falcon-h1-1048576-c8-r1p3-unlink | 268 | 268 | 91 | 271 | 19 | 34 | 79 |
| 4.0.9-falcon-h1-rack-1048576-c8-r1p4 | 825 | 825 | 21 | 828 | 24 | 35 | 73 |
| 4.0.9-falcon-h1-rack-65536-c64-r2p1 | 1677 | 1677 | 63 | 1671 | 38 | 32 | 109 |
| 4.0.9-falcon-h1-65536-c64-r2p2-unlink | 186 | 186 | 42 | 186 | 21 | 24 | 69 |
| 4.0.9-falcon-h1-rack-65536-c64-r2p3-unlink | 149 | 149 | 38 | 149 | 19 | 24 | 70 |
| 4.0.9-falcon-h1-65536-c64-r2p4 | 180 | 180 | 42 | 178 | 21 | 24 | 70 |
| 4.0.9-falcon-h1-rack-1048576-c8-r2p1 | 1392 | 1392 | 133 | 1396 | 22 | 34 | 72 |
| 4.0.9-falcon-h1-1048576-c8-r2p2-unlink | 275 | 276 | 81 | 278 | 19 | 35 | 68 |
| 4.0.9-falcon-h1-rack-1048576-c8-r2p3-unlink | 283 | 283 | 50 | 248 | 19 | 34 | 64 |
| 4.0.9-falcon-h1-1048576-c8-r2p4 | 326 | 326 | 61 | 329 | 19 | 35 | 74 |
| 3.4.12-falcon-h1-65536-c64-r1p1 | 980 | 980 | 41 | 979 | 24 | 25 | 76 |
| 3.4.12-falcon-h1-rack-65536-c64-r1p2-unlink | 164 | 164 | 41 | 164 | 21 | 26 | 71 |
| 3.4.12-falcon-h1-65536-c64-r1p3-unlink | 141 | 141 | 44 | 140 | 23 | 25 | 67 |
| 3.4.12-falcon-h1-rack-65536-c64-r1p4 | 2676 | 2676 | 25 | 2682 | 61 | 37 | 241 |
| 3.4.12-falcon-h1-1048576-c8-r1p1 | 4914 | 4914 | 544 | 4831 | 20 | 35 | 63 |
| 3.4.12-falcon-h1-rack-1048576-c8-r1p2-unlink | 240 | 240 | 21 | 240 | 21 | 35 | 62 |
| 3.4.12-falcon-h1-1048576-c8-r1p3-unlink | 248 | 248 | 56 | 248 | 21 | 36 | 60 |
| 3.4.12-falcon-h1-rack-1048576-c8-r1p4 | 1343 | 1343 | 30 | 1343 | 21 | 35 | 76 |
| 3.4.12-falcon-h1-rack-65536-c64-r2p1 | 348 | 348 | 41 | 347 | 22 | 25 | 79 |
| 3.4.12-falcon-h1-65536-c64-r2p2-unlink | 142 | 142 | 44 | 140 | 24 | 24 | 67 |
| 3.4.12-falcon-h1-rack-65536-c64-r2p3-unlink | 146 | 146 | 43 | 145 | 21 | 24 | 69 |
| 3.4.12-falcon-h1-65536-c64-r2p4 | 341 | 341 | 41 | 341 | 24 | 26 | 72 |
| 3.4.12-falcon-h1-rack-1048576-c8-r2p1 | 2537 | 2537 | 22 | 2436 | 25 | 36 | 78 |
| 3.4.12-falcon-h1-1048576-c8-r2p2-unlink | 268 | 268 | 52 | 252 | 21 | 36 | 64 |
| 3.4.12-falcon-h1-rack-1048576-c8-r2p3-unlink | 240 | 240 | 21 | 208 | 21 | 35 | 60 |
| 3.4.12-falcon-h1-1048576-c8-r2p4 | 344 | 344 | 21 | 323 | 20 | 35 | 61 |

RSS in MiB / live heap slots in thousands, every 30 s from the window's start (the heap dump runs at 210 s and the load stops at 240 s):

- 4.0.9-falcon-h1-65536-c64-r1p1: 164/149, 172/152, 228/153, 171/163, 173/167, 292/179, 293/180, 250/178, 256/180, 257/177
- 4.0.9-falcon-h1-rack-65536-c64-r1p2-unlink: 140/161, 144/160, 144/158, 146/159, 147/164, 146/176, 147/159, 147/165, 148/159, 149/149
- 4.0.9-falcon-h1-65536-c64-r1p3-unlink: 173/153, 177/154, 174/167, 174/167, 177/150, 180/165, 179/156, 180/164, 179/153, 179/157
- 4.0.9-falcon-h1-rack-65536-c64-r1p4: 193/167, 286/207, 492/203, 418/210, 735/217, 732/286, 730/402, 1816/2511, 1776/202, 1776/202
- 4.0.9-falcon-h1-1048576-c8-r1p1: 262/105, 281/107, 279/104, 287/106, 287/106, 289/107, 294/102, 288/107, 310/104, 311/111
- 4.0.9-falcon-h1-rack-1048576-c8-r1p2-unlink: 275/109, 286/112, 272/114, 294/117, 303/112, 284/113, 271/109, 287/114, 283/113, 283/117
- 4.0.9-falcon-h1-1048576-c8-r1p3-unlink: 245/105, 254/106, 265/103, 267/101, 283/106, 267/106, 275/106, 267/106, 268/104, 268/109
- 4.0.9-falcon-h1-rack-1048576-c8-r1p4: 316/108, 813/118, 815/117, 1883/107, 823/117, 823/105, 821/112, 824/109, 824/115, 825/118
- 4.0.9-falcon-h1-rack-65536-c64-r2p1: 215/203, 215/205, 1019/1459, 1746/206, 1754/1464, 1705/246, 1705/274, 1705/1097, 1676/262, 1677/260
- 4.0.9-falcon-h1-65536-c64-r2p2-unlink: 171/162, 172/164, 173/156, 181/159, 181/150, 181/170, 183/151, 183/160, 186/162, 186/128
- 4.0.9-falcon-h1-rack-65536-c64-r2p3-unlink: 139/157, 139/165, 143/159, 143/172, 144/169, 145/162, 146/169, 147/160, 149/158, 149/134
- 4.0.9-falcon-h1-65536-c64-r2p4: 169/151, 174/152, 179/151, 179/156, 180/168, 176/160, 178/162, 177/162, 180/155, 180/135
- 4.0.9-falcon-h1-rack-1048576-c8-r2p1: 423/133, 1387/112, 1388/110, 1390/108, 1390/113, 1391/109, 1392/123, 1392/117, 1392/116, 1392/122
- 4.0.9-falcon-h1-1048576-c8-r2p2-unlink: 262/107, 275/103, 274/104, 283/104, 284/103, 280/106, 282/105, 282/106, 275/103, 276/109
- 4.0.9-falcon-h1-rack-1048576-c8-r2p3-unlink: 294/112, 249/112, 282/114, 265/115, 266/119, 290/119, 282/104, 271/113, 283/106, 283/112
- 4.0.9-falcon-h1-1048576-c8-r2p4: 254/109, 265/101, 272/104, 315/107, 335/107, 325/104, 325/104, 325/105, 326/104, 326/110
- 3.4.12-falcon-h1-65536-c64-r1p1: 146/143, 620/231, 560/204, 663/242, 664/217, 1080/333, 1105/238, 978/269, 979/242, 980/255
- 3.4.12-falcon-h1-rack-65536-c64-r1p2-unlink: 130/150, 130/147, 134/156, 134/150, 134/149, 162/171, 164/171, 162/168, 164/167, 164/172
- 3.4.12-falcon-h1-65536-c64-r1p3-unlink: 127/148, 135/137, 134/147, 135/140, 138/135, 139/141, 140/134, 139/138, 140/130, 141/120
- 3.4.12-falcon-h1-rack-65536-c64-r1p4: 129/156, 161/177, 275/196, 275/208, 273/215, 310/364, 291/227, 1630/2271, 2679/3715, 2676/3728
- 3.4.12-falcon-h1-1048576-c8-r1p1: 246/105, 401/113, 307/106, 370/106, 371/104, 371/104, 4796/156, 4913/114, 4914/112, 4914/118
- 3.4.12-falcon-h1-rack-1048576-c8-r1p2-unlink: 248/112, 242/104, 252/109, 252/107, 253/109, 253/110, 253/111, 253/105, 240/108, 240/113
- 3.4.12-falcon-h1-1048576-c8-r1p3-unlink: 237/107, 264/106, 259/106, 257/108, 244/108, 261/106, 260/106, 249/105, 248/106, 248/111
- 3.4.12-falcon-h1-rack-1048576-c8-r1p4: 213/110, 2254/292, 1693/113, 379/105, 379/111, 4628/505, 2880/161, 2895/106, 2895/105, 1343/111
- 3.4.12-falcon-h1-rack-65536-c64-r2p1: 130/157, 189/195, 193/209, 251/296, 286/228, 285/236, 292/243, 272/183, 348/198, 348/189
- 3.4.12-falcon-h1-65536-c64-r2p2-unlink: 129/141, 133/137, 137/142, 144/138, 146/140, 140/148, 140/149, 139/141, 142/141, 142/120
- 3.4.12-falcon-h1-rack-65536-c64-r2p3-unlink: 137/153, 139/161, 141/154, 141/158, 143/158, 143/156, 144/158, 145/160, 146/153, 146/139
- 3.4.12-falcon-h1-65536-c64-r2p4: 141/147, 202/145, 198/146, 391/183, 379/188, 379/188, 380/200, 365/189, 341/183, 341/189
- 3.4.12-falcon-h1-rack-1048576-c8-r2p1: 218/108, 322/106, 321/109, 338/111, 326/125, 332/106, 2512/179, 3577/412, 2537/287, 2537/293
- 3.4.12-falcon-h1-1048576-c8-r2p2-unlink: 249/107, 262/105, 255/105, 262/107, 270/104, 262/107, 274/104, 268/108, 265/104, 268/109
- 3.4.12-falcon-h1-rack-1048576-c8-r2p3-unlink: 212/109, 214/106, 237/104, 239/103, 240/107, 240/105, 240/107, 240/104, 240/106, 240/112
- 3.4.12-falcon-h1-1048576-c8-r2p4: 268/103, 280/106, 309/105, 328/104, 310/105, 315/106, 354/105, 311/107, 339/105, 344/111

Heap dump pairs during the load (holders.rb). The second dump follows a full GC, but requests keep running during the pair, so it also holds objects allocated after the GC, and the first dump holds objects released during the pair:

| Run | Dump | Second dump memsize (MiB) | Finished tasks in second dump | Holding a response | Longest chain | Old objects in the first dump only (MiB) |
| --- | --- | --- | --- | --- | --- | --- |
| 4.0.9-falcon-h1-65536-c64-r1p1 | 0 | 96 | 219 | 155 | 155 | 0 |
| 4.0.9-falcon-h1-rack-65536-c64-r1p2-unlink | 0 | 63 | 301 | 97 | 1 | 1 |
| 4.0.9-falcon-h1-65536-c64-r1p3-unlink | 0 | 88 | 215 | 151 | 1 | 1 |
| 4.0.9-falcon-h1-rack-65536-c64-r1p4 | 0 | 68 | 477 | 192 | 192 | 1346 |
| 4.0.9-falcon-h1-1048576-c8-r1p1 | 0 | 112 | 57 | 49 | 46 | 0 |
| 4.0.9-falcon-h1-rack-1048576-c8-r1p2-unlink | 0 | 135 | 91 | 38 | 1 | 17 |
| 4.0.9-falcon-h1-1048576-c8-r1p3-unlink | 0 | 128 | 51 | 43 | 1 | 10 |
| 4.0.9-falcon-h1-rack-1048576-c8-r1p4 | 0 | 169 | 215 | 103 | 103 | 2 |
| 4.0.9-falcon-h1-rack-65536-c64-r2p1 | 0 | 50 | 382 | 134 | 120 | 499 |
| 4.0.9-falcon-h1-65536-c64-r2p2-unlink | 0 | 47 | 162 | 98 | 1 | 3 |
| 4.0.9-falcon-h1-rack-65536-c64-r2p3-unlink | 0 | 44 | 221 | 65 | 1 | 4 |
| 4.0.9-falcon-h1-65536-c64-r2p4 | 0 | 53 | 160 | 96 | 84 | 18 |
| 4.0.9-falcon-h1-rack-1048576-c8-r2p1 | 0 | 87 | 85 | 40 | 28 | 19 |
| 4.0.9-falcon-h1-1048576-c8-r2p2-unlink | 0 | 109 | 56 | 48 | 1 | 47 |
| 4.0.9-falcon-h1-rack-1048576-c8-r2p3-unlink | 0 | 76 | 83 | 40 | 1 | 17 |
| 4.0.9-falcon-h1-1048576-c8-r2p4 | 0 | 83 | 54 | 46 | 46 | 27 |
| 3.4.12-falcon-h1-65536-c64-r1p1 | 0 | 87 | 182 | 118 | 118 | 375 |
| 3.4.12-falcon-h1-rack-65536-c64-r1p2-unlink | 0 | 58 | 240 | 56 | 1 | 1 |
| 3.4.12-falcon-h1-65536-c64-r1p3-unlink | 0 | 51 | 125 | 61 | 1 | 1 |
| 3.4.12-falcon-h1-rack-65536-c64-r1p4 | 0 | 1371 | 36536 | 18227 | 18208 | 0 |
| 3.4.12-falcon-h1-1048576-c8-r1p1 | 0 | 571 | 500 | 492 | 220 | 5 |
| 3.4.12-falcon-h1-rack-1048576-c8-r1p2-unlink | 0 | 140 | 60 | 18 | 1 | 19 |
| 3.4.12-falcon-h1-1048576-c8-r1p3-unlink | 0 | 45 | 14 | 6 | 1 | 11 |
| 3.4.12-falcon-h1-rack-1048576-c8-r1p4 | 0 | 125 | 83 | 34 | 33 | 32 |
| 3.4.12-falcon-h1-rack-65536-c64-r2p1 | 0 | 58 | 176 | 38 | 26 | 1 |
| 3.4.12-falcon-h1-65536-c64-r2p2-unlink | 0 | 62 | 118 | 54 | 1 | 1 |
| 3.4.12-falcon-h1-rack-65536-c64-r2p3-unlink | 0 | 52 | 186 | 34 | 1 | 1 |
| 3.4.12-falcon-h1-65536-c64-r2p4 | 0 | 75 | 129 | 65 | 65 | 0 |
| 3.4.12-falcon-h1-rack-1048576-c8-r2p1 | 0 | 2690 | 5243 | 2618 | 1931 | 2 |
| 3.4.12-falcon-h1-1048576-c8-r2p2-unlink | 0 | 69 | 15 | 7 | 1 | 11 |
| 3.4.12-falcon-h1-rack-1048576-c8-r2p3-unlink | 0 | 78 | 53 | 15 | 1 | 14 |
| 3.4.12-falcon-h1-1048576-c8-r2p4 | 0 | 112 | 50 | 42 | 40 | 40 |
