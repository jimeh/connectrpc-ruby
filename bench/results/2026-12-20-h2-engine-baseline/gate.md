# HTTP/2 engine gate

Limits and method: `docs/plans/http2-engine.md`, D8. This report is an upstream baseline.

- Revision: 8002f1bf7290c637017b94cbebb3daa21590baf4
- Machine: ryzen5-5600gt-kvm; AMD Ryzen 5 5600GT with Radeon Graphics, 6 logical CPUs; kernel 6.8.0-147-generic
- CPU pinning: client 0-1, server 2-3, driver 4-5; the soak is unpinned
- Rubies: 3.4.12, 4.0.9; items: server, client, memory, soak, hardening
- Speed groups: 26 of the matrix's 26 server groups, 26 of the matrix's 26 client groups; the gate compares `*-16b-c1`, `*-1k-c1`, `*-1k-c64`, `*-64k-c8`, `*-1m-c8`
- Passes: upstream, upstream; rounds 3, groups extended to 5: 3
- Load average (1 min) at the units' starts and ends: 0.23 to 3.39
- Units measured: 280 of 280

## Overview

| Item | Cells | baseline | needs more rounds | inconclusive | not measured |
| --- | --- | --- | --- | --- | --- |
| server | 144 | 144 | 0 | 0 | 0 |
| client | 72 | 72 | 0 | 0 | 0 |
| memory | 36 | 36 | 0 | 0 | 0 |
| soak | 4 | 4 | 0 | 0 | 0 |

A cell is one Ruby, group and variant with its TLS mode; nothing is pooled across cells. Values are medians over a pass's rounds. Drift is the difference of an engine's two passes relative to the smaller one, the larger of both engines. A metric that misses its limit without a drift of more than 5.0% fails its cell. Otherwise a metric with more drift makes the cell inconclusive. Needs more rounds means that the rules add rounds before they judge the cell. A cell that was decided keeps its verdict when its group is repeated for another cell.

Shown for information, without a limit or a say in any verdict: peak RSS, kB; RSS after GC, kB; live slots after GC, count.

## Repeated groups

Every measurement of each cell whose group was repeated. The first final verdict counts. Verdicts that a later measurement contradicts: 0.

| Group | Cell | Measurement | calls/s: ratio, drift | CPU s per 1,000 calls: ratio, drift | RSS growth, kB: ratio, drift | Verdict |
| --- | --- | --- | --- | --- | --- | --- |
| 3.4.12/host-fresh-grpc-1k-c8 | falcon-h2 | first | -, 5.5% | -, 5.5% | -, - | inconclusive |
| 3.4.12/host-fresh-grpc-1k-c8 | falcon-h2 | repeat 1 | -, 4.0% | -, 3.8% | -, - | baseline (counts) |
| 3.4.12/host-fresh-grpc-1k-c8 | falcon-h2+tls | first | -, 0.4% | -, 0.3% | -, - | baseline (counts) |
| 3.4.12/host-fresh-grpc-1k-c8 | falcon-h2+tls | repeat 1 | -, 4.1% | -, 4.1% | -, - | baseline |
| 3.4.12/host-fresh-grpc-1k-c8 | async-host | first | -, 0.6% | -, 1.2% | -, - | baseline (counts) |
| 3.4.12/host-fresh-grpc-1k-c8 | async-host | repeat 1 | -, 3.7% | -, 3.6% | -, - | baseline |
| 3.4.12/host-fresh-grpc-1k-c8 | async-host+tls | first | -, 1.7% | -, 1.7% | -, - | baseline (counts) |
| 3.4.12/host-fresh-grpc-1k-c8 | async-host+tls | repeat 1 | -, 1.3% | -, 1.1% | -, - | baseline |
| 3.4.12/push-broadcast-n1000 | async-host | first | -, - | -, - | -, 6.7% | inconclusive |
| 3.4.12/push-broadcast-n1000 | async-host | repeat 1 | -, - | -, - | -, 0.4% | baseline (counts) |
| 3.4.12/push-broadcast-n1000 | falcon-h2 | first | -, - | -, - | -, 1.3% | baseline (counts) |
| 3.4.12/push-broadcast-n1000 | falcon-h2 | repeat 1 | -, - | -, - | -, 4.9% | baseline |

## Ruby 3.4.12

### Server

| Group | Variant | Metric | Pass 1 upstream | Pass 2 upstream | Drift | Cell |
| --- | --- | --- | --- | --- | --- | --- |
| host-connect-16b-c1 | falcon-h2 | calls/s | 1232 | 1248 | 1.3% | baseline |
| host-connect-16b-c1 | falcon-h2 | CPU s per 1,000 calls | 0.7811 | 0.7830 | 0.2% | baseline |
| host-connect-16b-c1 | async-host | calls/s | 1213 | 1271 | 4.8% | baseline |
| host-connect-16b-c1 | async-host | CPU s per 1,000 calls | 0.7956 | 0.7660 | 3.9% | baseline |
| host-connect-16b-c8 | falcon-h2 | calls/s | 1638 | 1645 | 0.4% | baseline |
| host-connect-16b-c8 | falcon-h2 | CPU s per 1,000 calls | 0.6107 | 0.6077 | 0.5% | baseline |
| host-connect-16b-c8 | async-host | calls/s | 1697 | 1684 | 0.8% | baseline |
| host-connect-16b-c8 | async-host | CPU s per 1,000 calls | 0.5892 | 0.5923 | 0.5% | baseline |
| host-connect-16b-c64 | falcon-h2 | calls/s | 1496 | 1515 | 1.3% | baseline |
| host-connect-16b-c64 | falcon-h2 | CPU s per 1,000 calls | 0.6678 | 0.6592 | 1.3% | baseline |
| host-connect-16b-c64 | async-host | calls/s | 1514 | 1531 | 1.1% | baseline |
| host-connect-16b-c64 | async-host | CPU s per 1,000 calls | 0.6602 | 0.6525 | 1.2% | baseline |
| host-connect-1k-c1 | falcon-h2 | calls/s | 1213 | 1224 | 0.9% | baseline |
| host-connect-1k-c1 | falcon-h2 | CPU s per 1,000 calls | 0.7954 | 0.7965 | 0.1% | baseline |
| host-connect-1k-c1 | async-host | calls/s | 1234 | 1228 | 0.4% | baseline |
| host-connect-1k-c1 | async-host | CPU s per 1,000 calls | 0.7856 | 0.7879 | 0.3% | baseline |
| host-connect-1k-c1 | falcon-h2+tls | calls/s | 1094 | 1108 | 1.4% | baseline |
| host-connect-1k-c1 | falcon-h2+tls | CPU s per 1,000 calls | 0.8963 | 0.8838 | 1.4% | baseline |
| host-connect-1k-c1 | async-host+tls | calls/s | 1113 | 1125 | 1.1% | baseline |
| host-connect-1k-c1 | async-host+tls | CPU s per 1,000 calls | 0.8763 | 0.8664 | 1.1% | baseline |
| host-connect-1k-c8 | falcon-h2 | calls/s | 1583 | 1617 | 2.1% | baseline |
| host-connect-1k-c8 | falcon-h2 | CPU s per 1,000 calls | 0.6267 | 0.6187 | 1.3% | baseline |
| host-connect-1k-c8 | async-host | calls/s | 1637 | 1658 | 1.3% | baseline |
| host-connect-1k-c8 | async-host | CPU s per 1,000 calls | 0.6114 | 0.6032 | 1.4% | baseline |
| host-connect-1k-c8 | falcon-h2+tls | calls/s | 1479 | 1482 | 0.2% | baseline |
| host-connect-1k-c8 | falcon-h2+tls | CPU s per 1,000 calls | 0.6760 | 0.6731 | 0.4% | baseline |
| host-connect-1k-c8 | async-host+tls | calls/s | 1533 | 1524 | 0.6% | baseline |
| host-connect-1k-c8 | async-host+tls | CPU s per 1,000 calls | 0.6528 | 0.6564 | 0.6% | baseline |
| host-connect-1k-c64 | falcon-h2 | calls/s | 1468 | 1487 | 1.3% | baseline |
| host-connect-1k-c64 | falcon-h2 | CPU s per 1,000 calls | 0.6807 | 0.6721 | 1.3% | baseline |
| host-connect-1k-c64 | async-host | calls/s | 1490 | 1510 | 1.3% | baseline |
| host-connect-1k-c64 | async-host | CPU s per 1,000 calls | 0.6708 | 0.6613 | 1.4% | baseline |
| host-connect-1k-c64 | falcon-h2+tls | calls/s | 1388 | 1370 | 1.3% | baseline |
| host-connect-1k-c64 | falcon-h2+tls | CPU s per 1,000 calls | 0.7198 | 0.7293 | 1.3% | baseline |
| host-connect-1k-c64 | async-host+tls | calls/s | 1385 | 1394 | 0.7% | baseline |
| host-connect-1k-c64 | async-host+tls | CPU s per 1,000 calls | 0.7214 | 0.7167 | 0.7% | baseline |
| host-connect-64k-c1 | falcon-h2 | calls/s | 951 | 954 | 0.3% | baseline |
| host-connect-64k-c1 | falcon-h2 | CPU s per 1,000 calls | 1.0234 | 1.0240 | 0.1% | baseline |
| host-connect-64k-c1 | async-host | calls/s | 959 | 950 | 0.9% | baseline |
| host-connect-64k-c1 | async-host | CPU s per 1,000 calls | 1.0125 | 1.0196 | 0.7% | baseline |
| host-connect-64k-c8 | falcon-h2 | calls/s | 1191 | 1232 | 3.4% | baseline |
| host-connect-64k-c8 | falcon-h2 | CPU s per 1,000 calls | 0.8399 | 0.8121 | 3.4% | baseline |
| host-connect-64k-c8 | async-host | calls/s | 1233 | 1245 | 1.0% | baseline |
| host-connect-64k-c8 | async-host | CPU s per 1,000 calls | 0.8114 | 0.8026 | 1.1% | baseline |
| host-connect-64k-c64 | falcon-h2 | calls/s | 1092 | 1105 | 1.2% | baseline |
| host-connect-64k-c64 | falcon-h2 | CPU s per 1,000 calls | 0.9151 | 0.9035 | 1.3% | baseline |
| host-connect-64k-c64 | async-host | calls/s | 1097 | 1102 | 0.5% | baseline |
| host-connect-64k-c64 | async-host | CPU s per 1,000 calls | 0.9106 | 0.9057 | 0.5% | baseline |
| host-connect-1m-c1 | falcon-h2 | calls/s | 201 | 202 | 0.9% | baseline |
| host-connect-1m-c1 | falcon-h2 | CPU s per 1,000 calls | 4.4650 | 4.4312 | 0.8% | baseline |
| host-connect-1m-c1 | async-host | calls/s | 176 | 171 | 3.0% | baseline |
| host-connect-1m-c1 | async-host | CPU s per 1,000 calls | 5.1714 | 5.3393 | 3.2% | baseline |
| host-connect-1m-c8 | falcon-h2 | calls/s | 224 | 226 | 0.7% | baseline |
| host-connect-1m-c8 | falcon-h2 | CPU s per 1,000 calls | 4.4604 | 4.4320 | 0.6% | baseline |
| host-connect-1m-c8 | async-host | calls/s | 192 | 192 | 0.1% | baseline |
| host-connect-1m-c8 | async-host | CPU s per 1,000 calls | 5.2147 | 5.1247 | 1.8% | baseline |
| host-grpc-16b-c1 | falcon-h2 | calls/s | 840 | 856 | 1.9% | baseline |
| host-grpc-16b-c1 | falcon-h2 | CPU s per 1,000 calls | 1.1580 | 1.1333 | 2.2% | baseline |
| host-grpc-16b-c1 | async-host | calls/s | 857 | 862 | 0.5% | baseline |
| host-grpc-16b-c1 | async-host | CPU s per 1,000 calls | 1.1307 | 1.1246 | 0.5% | baseline |
| host-grpc-16b-c8 | falcon-h2 | calls/s | 1137 | 1155 | 1.6% | baseline |
| host-grpc-16b-c8 | falcon-h2 | CPU s per 1,000 calls | 0.8798 | 0.8660 | 1.6% | baseline |
| host-grpc-16b-c8 | async-host | calls/s | 1194 | 1194 | 0.1% | baseline |
| host-grpc-16b-c8 | async-host | CPU s per 1,000 calls | 0.8366 | 0.8369 | 0.0% | baseline |
| host-grpc-16b-c64 | falcon-h2 | calls/s | 1056 | 1066 | 0.9% | baseline |
| host-grpc-16b-c64 | falcon-h2 | CPU s per 1,000 calls | 0.9464 | 0.9376 | 0.9% | baseline |
| host-grpc-16b-c64 | async-host | calls/s | 1098 | 1065 | 3.2% | baseline |
| host-grpc-16b-c64 | async-host | CPU s per 1,000 calls | 0.9098 | 0.9358 | 2.9% | baseline |
| host-grpc-1k-c1 | falcon-h2 | calls/s | 843 | 872 | 3.5% | baseline |
| host-grpc-1k-c1 | falcon-h2 | CPU s per 1,000 calls | 1.1619 | 1.1315 | 2.7% | baseline |
| host-grpc-1k-c1 | async-host | calls/s | 866 | 853 | 1.5% | baseline |
| host-grpc-1k-c1 | async-host | CPU s per 1,000 calls | 1.1356 | 1.1386 | 0.3% | baseline |
| host-grpc-1k-c1 | falcon-h2+tls | calls/s | 784 | 773 | 1.4% | baseline |
| host-grpc-1k-c1 | falcon-h2+tls | CPU s per 1,000 calls | 1.2604 | 1.2806 | 1.6% | baseline |
| host-grpc-1k-c1 | async-host+tls | calls/s | 809 | 808 | 0.2% | baseline |
| host-grpc-1k-c1 | async-host+tls | CPU s per 1,000 calls | 1.2184 | 1.2196 | 0.1% | baseline |
| host-grpc-1k-c8 | falcon-h2 | calls/s | 1105 | 1099 | 0.6% | baseline |
| host-grpc-1k-c8 | falcon-h2 | CPU s per 1,000 calls | 0.9050 | 0.9105 | 0.6% | baseline |
| host-grpc-1k-c8 | async-host | calls/s | 1159 | 1133 | 2.3% | baseline |
| host-grpc-1k-c8 | async-host | CPU s per 1,000 calls | 0.8623 | 0.8819 | 2.3% | baseline |
| host-grpc-1k-c8 | falcon-h2+tls | calls/s | 1022 | 1024 | 0.2% | baseline |
| host-grpc-1k-c8 | falcon-h2+tls | CPU s per 1,000 calls | 0.9779 | 0.9764 | 0.1% | baseline |
| host-grpc-1k-c8 | async-host+tls | calls/s | 1068 | 1067 | 0.1% | baseline |
| host-grpc-1k-c8 | async-host+tls | CPU s per 1,000 calls | 0.9356 | 0.9374 | 0.2% | baseline |
| host-grpc-1k-c64 | falcon-h2 | calls/s | 1058 | 1053 | 0.5% | baseline |
| host-grpc-1k-c64 | falcon-h2 | CPU s per 1,000 calls | 0.9447 | 0.9503 | 0.6% | baseline |
| host-grpc-1k-c64 | async-host | calls/s | 1086 | 1074 | 1.1% | baseline |
| host-grpc-1k-c64 | async-host | CPU s per 1,000 calls | 0.9203 | 0.9292 | 1.0% | baseline |
| host-grpc-1k-c64 | falcon-h2+tls | calls/s | 991 | 986 | 0.5% | baseline |
| host-grpc-1k-c64 | falcon-h2+tls | CPU s per 1,000 calls | 1.0084 | 1.0138 | 0.5% | baseline |
| host-grpc-1k-c64 | async-host+tls | calls/s | 1006 | 1009 | 0.3% | baseline |
| host-grpc-1k-c64 | async-host+tls | CPU s per 1,000 calls | 0.9934 | 0.9906 | 0.3% | baseline |
| host-grpc-64k-c1 | falcon-h2 | calls/s | 475 | 487 | 2.4% | baseline |
| host-grpc-64k-c1 | falcon-h2 | CPU s per 1,000 calls | 2.0393 | 2.0124 | 1.3% | baseline |
| host-grpc-64k-c1 | async-host | calls/s | 483 | 488 | 1.0% | baseline |
| host-grpc-64k-c1 | async-host | CPU s per 1,000 calls | 2.0193 | 2.0021 | 0.9% | baseline |
| host-grpc-64k-c8 | falcon-h2 | calls/s | 572 | 567 | 0.9% | baseline |
| host-grpc-64k-c8 | falcon-h2 | CPU s per 1,000 calls | 1.7470 | 1.7649 | 1.0% | baseline |
| host-grpc-64k-c8 | async-host | calls/s | 596 | 592 | 0.6% | baseline |
| host-grpc-64k-c8 | async-host | CPU s per 1,000 calls | 1.6811 | 1.6909 | 0.6% | baseline |
| host-grpc-64k-c64 | falcon-h2 | calls/s | 547 | 541 | 1.1% | baseline |
| host-grpc-64k-c64 | falcon-h2 | CPU s per 1,000 calls | 1.8250 | 1.8457 | 1.1% | baseline |
| host-grpc-64k-c64 | async-host | calls/s | 530 | 543 | 2.5% | baseline |
| host-grpc-64k-c64 | async-host | CPU s per 1,000 calls | 1.8832 | 1.8387 | 2.4% | baseline |
| host-grpc-1m-c1 | falcon-h2 | calls/s | 66 | 67 | 1.2% | baseline |
| host-grpc-1m-c1 | falcon-h2 | CPU s per 1,000 calls | 14.6775 | 14.5560 | 0.8% | baseline |
| host-grpc-1m-c1 | async-host | calls/s | 67 | 66 | 0.6% | baseline |
| host-grpc-1m-c1 | async-host | CPU s per 1,000 calls | 14.5556 | 14.6285 | 0.5% | baseline |
| host-grpc-1m-c8 | falcon-h2 | calls/s | 74 | 74 | 0.0% | baseline |
| host-grpc-1m-c8 | falcon-h2 | CPU s per 1,000 calls | 13.4240 | 13.5450 | 0.9% | baseline |
| host-grpc-1m-c8 | async-host | calls/s | 76 | 77 | 0.8% | baseline |
| host-grpc-1m-c8 | async-host | CPU s per 1,000 calls | 13.1218 | 13.1292 | 0.1% | baseline |
| host-fresh-connect-1k-c1 | falcon-h2 | calls/s | 612 | 615 | 0.5% | baseline |
| host-fresh-connect-1k-c1 | falcon-h2 | CPU s per 1,000 calls | 1.6259 | 1.6200 | 0.4% | baseline |
| host-fresh-connect-1k-c1 | falcon-h2+tls | calls/s | 429 | 431 | 0.5% | baseline |
| host-fresh-connect-1k-c1 | falcon-h2+tls | CPU s per 1,000 calls | 2.2816 | 2.2705 | 0.5% | baseline |
| host-fresh-connect-1k-c1 | async-host | calls/s | 646 | 642 | 0.7% | baseline |
| host-fresh-connect-1k-c1 | async-host | CPU s per 1,000 calls | 1.5347 | 1.5480 | 0.9% | baseline |
| host-fresh-connect-1k-c1 | async-host+tls | calls/s | 432 | 436 | 0.8% | baseline |
| host-fresh-connect-1k-c1 | async-host+tls | CPU s per 1,000 calls | 2.2447 | 2.2268 | 0.8% | baseline |
| host-fresh-connect-1k-c8 | falcon-h2 | calls/s | 567 | 556 | 2.0% | baseline |
| host-fresh-connect-1k-c8 | falcon-h2 | CPU s per 1,000 calls | 1.7625 | 1.7999 | 2.1% | baseline |
| host-fresh-connect-1k-c8 | falcon-h2+tls | calls/s | 420 | 400 | 5.0% | baseline |
| host-fresh-connect-1k-c8 | falcon-h2+tls | CPU s per 1,000 calls | 2.3808 | 2.4996 | 5.0% | baseline |
| host-fresh-connect-1k-c8 | async-host | calls/s | 601 | 593 | 1.3% | baseline |
| host-fresh-connect-1k-c8 | async-host | CPU s per 1,000 calls | 1.6642 | 1.6852 | 1.3% | baseline |
| host-fresh-connect-1k-c8 | async-host+tls | calls/s | 437 | 426 | 2.6% | baseline |
| host-fresh-connect-1k-c8 | async-host+tls | CPU s per 1,000 calls | 2.2876 | 2.3469 | 2.6% | baseline |
| host-fresh-grpc-1k-c1 | falcon-h2 | calls/s | 477 | 480 | 0.7% | baseline |
| host-fresh-grpc-1k-c1 | falcon-h2 | CPU s per 1,000 calls | 2.0899 | 2.0756 | 0.7% | baseline |
| host-fresh-grpc-1k-c1 | falcon-h2+tls | calls/s | 345 | 344 | 0.3% | baseline |
| host-fresh-grpc-1k-c1 | falcon-h2+tls | CPU s per 1,000 calls | 2.8472 | 2.8558 | 0.3% | baseline |
| host-fresh-grpc-1k-c1 | async-host | calls/s | 500 | 497 | 0.8% | baseline |
| host-fresh-grpc-1k-c1 | async-host | CPU s per 1,000 calls | 1.9914 | 2.0062 | 0.7% | baseline |
| host-fresh-grpc-1k-c1 | async-host+tls | calls/s | 352 | 349 | 0.9% | baseline |
| host-fresh-grpc-1k-c1 | async-host+tls | CPU s per 1,000 calls | 2.7461 | 2.7792 | 1.2% | baseline |
| host-fresh-grpc-1k-c8 | falcon-h2 | calls/s | 453 | 471 | 4.0% | baseline |
| host-fresh-grpc-1k-c8 | falcon-h2 | CPU s per 1,000 calls | 2.2038 | 2.1239 | 3.8% | baseline |
| host-fresh-grpc-1k-c8 | falcon-h2+tls | calls/s | 349 | 347 | 0.4% | baseline, kept |
| host-fresh-grpc-1k-c8 | falcon-h2+tls | CPU s per 1,000 calls | 2.8671 | 2.8765 | 0.3% | baseline, kept |
| host-fresh-grpc-1k-c8 | async-host | calls/s | 491 | 494 | 0.6% | baseline, kept |
| host-fresh-grpc-1k-c8 | async-host | CPU s per 1,000 calls | 2.0361 | 2.0115 | 1.2% | baseline, kept |
| host-fresh-grpc-1k-c8 | async-host+tls | calls/s | 369 | 362 | 1.7% | baseline, kept |
| host-fresh-grpc-1k-c8 | async-host+tls | CPU s per 1,000 calls | 2.7106 | 2.7570 | 1.7% | baseline, kept |

### Client

| Group | Variant | Metric | Pass 1 upstream | Pass 2 upstream | Drift | Cell |
| --- | --- | --- | --- | --- | --- | --- |
| warm-connect-16b-c1 | threaded | calls/s | 1157 | 1164 | 0.6% | baseline |
| warm-connect-16b-c1 | threaded | CPU s per 1,000 calls | 0.8275 | 0.8294 | 0.2% | baseline |
| warm-connect-16b-c8 | threaded | calls/s | 1431 | 1459 | 2.0% | baseline |
| warm-connect-16b-c8 | threaded | CPU s per 1,000 calls | 0.7021 | 0.6915 | 1.5% | baseline |
| warm-connect-16b-c64 | threaded | calls/s | 1455 | 1445 | 0.7% | baseline |
| warm-connect-16b-c64 | threaded | CPU s per 1,000 calls | 0.6942 | 0.6996 | 0.8% | baseline |
| warm-connect-1k-c1 | threaded | calls/s | 1148 | 1133 | 1.4% | baseline |
| warm-connect-1k-c1 | threaded | CPU s per 1,000 calls | 0.8408 | 0.8472 | 0.8% | baseline |
| warm-connect-1k-c1 | threaded+tls | calls/s | 1061 | 1053 | 0.8% | baseline |
| warm-connect-1k-c1 | threaded+tls | CPU s per 1,000 calls | 0.9091 | 0.9128 | 0.4% | baseline |
| warm-connect-1k-c8 | threaded | calls/s | 1422 | 1421 | 0.1% | baseline |
| warm-connect-1k-c8 | threaded | CPU s per 1,000 calls | 0.7086 | 0.7091 | 0.1% | baseline |
| warm-connect-1k-c8 | threaded+tls | calls/s | 1332 | 1309 | 1.8% | baseline |
| warm-connect-1k-c8 | threaded+tls | CPU s per 1,000 calls | 0.7560 | 0.7702 | 1.9% | baseline |
| warm-connect-1k-c64 | threaded | calls/s | 1416 | 1412 | 0.3% | baseline |
| warm-connect-1k-c64 | threaded | CPU s per 1,000 calls | 0.7092 | 0.7153 | 0.9% | baseline |
| warm-connect-1k-c64 | threaded+tls | calls/s | 1316 | 1303 | 0.9% | baseline |
| warm-connect-1k-c64 | threaded+tls | CPU s per 1,000 calls | 0.7678 | 0.7724 | 0.6% | baseline |
| warm-connect-64k-c1 | threaded | calls/s | 895 | 889 | 0.7% | baseline |
| warm-connect-64k-c1 | threaded | CPU s per 1,000 calls | 1.0618 | 1.0706 | 0.8% | baseline |
| warm-connect-64k-c8 | threaded | calls/s | 1061 | 1058 | 0.3% | baseline |
| warm-connect-64k-c8 | threaded | CPU s per 1,000 calls | 0.9489 | 0.9525 | 0.4% | baseline |
| warm-connect-64k-c64 | threaded | calls/s | 1086 | 1066 | 1.8% | baseline |
| warm-connect-64k-c64 | threaded | CPU s per 1,000 calls | 0.9265 | 0.9478 | 2.3% | baseline |
| warm-connect-1m-c1 | threaded | calls/s | 175 | 174 | 0.2% | baseline |
| warm-connect-1m-c1 | threaded | CPU s per 1,000 calls | 5.1172 | 5.1935 | 1.5% | baseline |
| warm-connect-1m-c8 | threaded | calls/s | 208 | 212 | 1.6% | baseline |
| warm-connect-1m-c8 | threaded | CPU s per 1,000 calls | 4.7777 | 4.7333 | 0.9% | baseline |
| warm-grpc-16b-c1 | threaded | calls/s | 454 | 461 | 1.5% | baseline |
| warm-grpc-16b-c1 | threaded | CPU s per 1,000 calls | 2.2452 | 2.2154 | 1.3% | baseline |
| warm-grpc-16b-c8 | threaded | calls/s | 565 | 554 | 2.0% | baseline |
| warm-grpc-16b-c8 | threaded | CPU s per 1,000 calls | 1.8140 | 1.8554 | 2.3% | baseline |
| warm-grpc-16b-c64 | threaded | calls/s | 620 | 634 | 2.2% | baseline |
| warm-grpc-16b-c64 | threaded | CPU s per 1,000 calls | 1.6621 | 1.6309 | 1.9% | baseline |
| warm-grpc-1k-c1 | threaded | calls/s | 457 | 456 | 0.2% | baseline |
| warm-grpc-1k-c1 | threaded | CPU s per 1,000 calls | 2.2398 | 2.2462 | 0.3% | baseline |
| warm-grpc-1k-c1 | threaded+tls | calls/s | 425 | 428 | 0.8% | baseline |
| warm-grpc-1k-c1 | threaded+tls | CPU s per 1,000 calls | 2.3956 | 2.3763 | 0.8% | baseline |
| warm-grpc-1k-c8 | threaded | calls/s | 563 | 559 | 0.8% | baseline |
| warm-grpc-1k-c8 | threaded | CPU s per 1,000 calls | 1.8225 | 1.8315 | 0.5% | baseline |
| warm-grpc-1k-c8 | threaded+tls | calls/s | 538 | 533 | 0.9% | baseline |
| warm-grpc-1k-c8 | threaded+tls | CPU s per 1,000 calls | 1.9064 | 1.9233 | 0.9% | baseline |
| warm-grpc-1k-c64 | threaded | calls/s | 635 | 635 | 0.0% | baseline |
| warm-grpc-1k-c64 | threaded | CPU s per 1,000 calls | 1.6244 | 1.6323 | 0.5% | baseline |
| warm-grpc-1k-c64 | threaded+tls | calls/s | 603 | 607 | 0.6% | baseline |
| warm-grpc-1k-c64 | threaded+tls | CPU s per 1,000 calls | 1.7161 | 1.6971 | 1.1% | baseline |
| warm-grpc-64k-c1 | threaded | calls/s | 256 | 258 | 0.9% | baseline |
| warm-grpc-64k-c1 | threaded | CPU s per 1,000 calls | 4.0047 | 3.9655 | 1.0% | baseline |
| warm-grpc-64k-c8 | threaded | calls/s | 328 | 326 | 0.5% | baseline |
| warm-grpc-64k-c8 | threaded | CPU s per 1,000 calls | 3.1266 | 3.1345 | 0.3% | baseline |
| warm-grpc-64k-c64 | threaded | calls/s | 371 | 370 | 0.2% | baseline |
| warm-grpc-64k-c64 | threaded | CPU s per 1,000 calls | 2.7863 | 2.8255 | 1.4% | baseline |
| warm-grpc-1m-c1 | threaded | calls/s | 37 | 37 | 0.5% | baseline |
| warm-grpc-1m-c1 | threaded | CPU s per 1,000 calls | 27.4454 | 27.3207 | 0.5% | baseline |
| warm-grpc-1m-c8 | threaded | calls/s | 51 | 50 | 2.4% | baseline |
| warm-grpc-1m-c8 | threaded | CPU s per 1,000 calls | 20.1588 | 20.5472 | 1.9% | baseline |
| fresh-connect-1k-c1 | per-call | calls/s | 459 | 454 | 1.1% | baseline |
| fresh-connect-1k-c1 | per-call | CPU s per 1,000 calls | 2.1533 | 2.1752 | 1.0% | baseline |
| fresh-connect-1k-c1 | per-call+tls | calls/s | 266 | 267 | 0.5% | baseline |
| fresh-connect-1k-c1 | per-call+tls | CPU s per 1,000 calls | 3.5487 | 3.5355 | 0.4% | baseline |
| fresh-connect-1k-c8 | per-call | calls/s | 432 | 437 | 1.2% | baseline |
| fresh-connect-1k-c8 | per-call | CPU s per 1,000 calls | 2.3893 | 2.3556 | 1.4% | baseline |
| fresh-connect-1k-c8 | per-call+tls | calls/s | 268 | 269 | 0.4% | baseline |
| fresh-connect-1k-c8 | per-call+tls | CPU s per 1,000 calls | 3.8158 | 3.8148 | 0.0% | baseline |
| fresh-grpc-1k-c1 | per-call | calls/s | 284 | 279 | 1.5% | baseline |
| fresh-grpc-1k-c1 | per-call | CPU s per 1,000 calls | 3.5877 | 3.6343 | 1.3% | baseline |
| fresh-grpc-1k-c1 | per-call+tls | calls/s | 190 | 190 | 0.3% | baseline |
| fresh-grpc-1k-c1 | per-call+tls | CPU s per 1,000 calls | 5.1534 | 5.1323 | 0.4% | baseline |
| fresh-grpc-1k-c8 | per-call | calls/s | 249 | 247 | 0.8% | baseline |
| fresh-grpc-1k-c8 | per-call | CPU s per 1,000 calls | 4.2174 | 4.2180 | 0.0% | baseline |
| fresh-grpc-1k-c8 | per-call+tls | calls/s | 176 | 180 | 2.1% | baseline |
| fresh-grpc-1k-c8 | per-call+tls | CPU s per 1,000 calls | 5.8795 | 5.7613 | 2.1% | baseline |

### Memory

| Group | Variant | Metric | Pass 1 upstream | Pass 2 upstream | Drift | Cell |
| --- | --- | --- | --- | --- | --- | --- |
| fleet-idle-n100 | async-idle | RSS growth, kB | 82040 | 82032 | 0.0% | baseline |
| fleet-idle-n500 | async-idle | RSS growth, kB | 393552 | 394016 | 0.1% | baseline |
| fleet-idle-n1000 | async-idle | RSS growth, kB | 785100 | 784884 | 0.0% | baseline |
| fleet-streams-n100 | async-streams | RSS growth, kB | 9344 | 9384 | 0.4% | baseline |
| fleet-streams-n500 | async-streams | RSS growth, kB | 43484 | 43364 | 0.3% | baseline |
| fleet-streams-n1000 | async-streams | RSS growth, kB | 81432 | 81368 | 0.1% | baseline |
| push-broadcast-n100 | async-host | RSS growth, kB | 37268 | 36640 | 1.7% | baseline |
| push-broadcast-n100 | falcon-h2 | RSS growth, kB | 38132 | 37402 | 2.0% | baseline |
| push-broadcast-n500 | async-host | RSS growth, kB | 163360 | 162240 | 0.7% | baseline |
| push-broadcast-n500 | falcon-h2 | RSS growth, kB | 177172 | 179000 | 1.0% | baseline |
| push-broadcast-n1000 | async-host | RSS growth, kB | 326248 | 327544 | 0.4% | baseline |
| push-broadcast-n1000 | falcon-h2 | RSS growth, kB | 349756 | 345282 | 1.3% | baseline, kept |
| push-idle-n100 | async-host | RSS growth, kB | 35254 | 35634 | 1.1% | baseline |
| push-idle-n100 | falcon-h2 | RSS growth, kB | 36186 | 35880 | 0.9% | baseline |
| push-idle-n500 | async-host | RSS growth, kB | 154124 | 150884 | 2.1% | baseline |
| push-idle-n500 | falcon-h2 | RSS growth, kB | 160008 | 160654 | 0.4% | baseline |
| push-idle-n1000 | async-host | RSS growth, kB | 297268 | 298348 | 0.4% | baseline |
| push-idle-n1000 | falcon-h2 | RSS growth, kB | 317700 | 315580 | 0.7% | baseline |

### Soak

| Workload | Side | Metric | Pass 1 upstream | Pass 2 upstream | Drift | Cell |
| --- | --- | --- | --- | --- | --- | --- |
| async | server | glibc memory after GC, kB | 22245 | 22239 | 0.0% | baseline |
| async | server | live slots after GC, kB | 5102 | 5102 | 0.0% | baseline |
| async | server | peak RSS, kB | 74024 | 72992 | 1.4% | not judged |
| async | server | RSS after GC, kB | 73804 | 71676 | 3.0% | not judged |
| async | server | live slots after GC, count | 94794 | 94787 | 0.0% | not judged |
| falcon | server | glibc memory after GC, kB | 23858 | 23861 | 0.0% | baseline |
| falcon | server | live slots after GC, kB | 5603 | 5603 | 0.0% | baseline |
| falcon | server | peak RSS, kB | 76324 | 77028 | 0.9% | not judged |
| falcon | server | RSS after GC, kB | 76228 | 76500 | 0.4% | not judged |
| falcon | server | live slots after GC, count | 102752 | 102752 | 0.0% | not judged |

### Hardening

The probes' own verdicts (`docs/plans/hardening-probes.md`), from one pass per engine.

| Probe | Host | Configuration | upstream |
| --- | --- | --- | --- |
| rapid-reset | async | default | fail |
| ping-flood | async | default | pass |
| settings-flood | async | default | pass |
| priority-flood | async | default | pass |
| window-update-flood | async | default | pass |
| empty-data-flood | async | default | pass |
| hpack-bomb | async | default | pass |
| hpack-bomb-frame | async | default | pass |
| hpack-integer | async | default | pass |
| stalled-bodies | async | default | pass |
| idle-sockets | async | default | pass |
| rapid-reset | async | recommended-tls | fail |
| ping-flood | async | recommended-tls | pass |
| settings-flood | async | recommended-tls | pass |
| priority-flood | async | recommended-tls | pass |
| window-update-flood | async | recommended-tls | pass |
| empty-data-flood | async | recommended-tls | pass |
| hpack-bomb | async | recommended-tls | pass |
| hpack-bomb-frame | async | recommended-tls | pass |
| hpack-integer | async | recommended-tls | pass |
| stalled-bodies | async | recommended-tls | fail |
| idle-sockets | async | recommended-tls | pass |
| rapid-reset | async | recommended-mtls | fail |
| ping-flood | async | recommended-mtls | pass |
| settings-flood | async | recommended-mtls | pass |
| priority-flood | async | recommended-mtls | pass |
| window-update-flood | async | recommended-mtls | pass |
| empty-data-flood | async | recommended-mtls | pass |
| hpack-bomb | async | recommended-mtls | pass |
| hpack-bomb-frame | async | recommended-mtls | pass |
| hpack-integer | async | recommended-mtls | pass |
| stalled-bodies | async | recommended-mtls | fail |
| idle-sockets | async | recommended-mtls | pass |
| rapid-reset | falcon | default | fail |
| ping-flood | falcon | default | pass |
| settings-flood | falcon | default | pass |
| priority-flood | falcon | default | pass |
| window-update-flood | falcon | default | pass |
| empty-data-flood | falcon | default | pass |
| hpack-bomb | falcon | default | pass |
| hpack-bomb-frame | falcon | default | pass |
| hpack-integer | falcon | default | pass |
| stalled-bodies | falcon | default | pass |
| idle-sockets | falcon | default | pass |
| http1-head-flood | falcon | default | pass |
| rapid-reset | falcon | recommended-tls | fail |
| ping-flood | falcon | recommended-tls | pass |
| settings-flood | falcon | recommended-tls | pass |
| priority-flood | falcon | recommended-tls | pass |
| window-update-flood | falcon | recommended-tls | pass |
| empty-data-flood | falcon | recommended-tls | pass |
| hpack-bomb | falcon | recommended-tls | pass |
| hpack-bomb-frame | falcon | recommended-tls | pass |
| hpack-integer | falcon | recommended-tls | pass |
| stalled-bodies | falcon | recommended-tls | fail |
| idle-sockets | falcon | recommended-tls | pass |
| http1-head-flood | falcon | recommended-tls | pass |
| rapid-reset | falcon | recommended-mtls | fail |
| ping-flood | falcon | recommended-mtls | pass |
| settings-flood | falcon | recommended-mtls | pass |
| priority-flood | falcon | recommended-mtls | pass |
| window-update-flood | falcon | recommended-mtls | pass |
| empty-data-flood | falcon | recommended-mtls | pass |
| hpack-bomb | falcon | recommended-mtls | pass |
| hpack-bomb-frame | falcon | recommended-mtls | pass |
| hpack-integer | falcon | recommended-mtls | pass |
| stalled-bodies | falcon | recommended-mtls | fail |
| idle-sockets | falcon | recommended-mtls | pass |
| http1-head-flood | falcon | recommended-mtls | pass |

Sibling p99 latency in ms, before the attack and during it. It is for information and decides nothing: the limit is among the probes' conditions, and `stalled-bodies` has none. A window with fewer than 100 successful calls has their number beside it, since its p99 is little more than the slowest call. `-` means that no call succeeded.

| Probe | Host | Configuration | Process | upstream, before | upstream, attack |
| --- | --- | --- | --- | --- | --- |
| rapid-reset | async | default | attacked | 2.7 | 8.9 |
| ping-flood | async | default | attacked | 3.2 | 2.8 |
| settings-flood | async | default | attacked | 3.9 | 8.0 |
| priority-flood | async | default | attacked | 3.2 | 2.8 |
| window-update-flood | async | default | attacked | 3.1 | 3.0 |
| empty-data-flood | async | default | attacked | 3.3 | 3.7 |
| hpack-bomb | async | default | attacked | 2.8 | 5.4 |
| hpack-bomb-frame | async | default | attacked | 3.6 | 5.7 |
| hpack-integer | async | default | attacked | 3.6 | 2.9 |
| stalled-bodies | async | default | attacked | 4.0 | 13.3 (10 calls) |
| idle-sockets | async | default | attacked | 4.4 | 2.6 |
| rapid-reset | async | recommended-tls | attacked | 4.9 | 8.8 |
| rapid-reset | async | recommended-tls | other | 3.6 | 3.0 |
| ping-flood | async | recommended-tls | attacked | 3.5 | 3.6 |
| ping-flood | async | recommended-tls | other | 3.5 | 2.9 |
| settings-flood | async | recommended-tls | attacked | 7.6 | 8.2 |
| settings-flood | async | recommended-tls | other | 7.9 | 4.9 |
| priority-flood | async | recommended-tls | attacked | 4.2 | 2.6 |
| priority-flood | async | recommended-tls | other | 3.4 | 2.9 |
| window-update-flood | async | recommended-tls | attacked | 3.6 | 3.1 |
| window-update-flood | async | recommended-tls | other | 4.1 | 3.6 |
| empty-data-flood | async | recommended-tls | attacked | 3.5 | 3.2 |
| empty-data-flood | async | recommended-tls | other | 2.9 | 2.7 |
| hpack-bomb | async | recommended-tls | attacked | 3.4 | 6.6 |
| hpack-bomb | async | recommended-tls | other | 3.3 | 3.1 |
| hpack-bomb-frame | async | recommended-tls | attacked | 3.6 | 9.2 |
| hpack-bomb-frame | async | recommended-tls | other | 3.7 | 2.7 |
| hpack-integer | async | recommended-tls | attacked | 4.2 | 3.1 |
| hpack-integer | async | recommended-tls | other | 3.4 | 2.8 |
| stalled-bodies | async | recommended-tls | attacked | 4.2 | 17.4 (27 calls) |
| stalled-bodies | async | recommended-tls | other | 3.2 | 2.5 |
| idle-sockets | async | recommended-tls | attacked | 4.1 | 3.1 |
| idle-sockets | async | recommended-tls | other | 4.8 | 2.8 |
| rapid-reset | async | recommended-mtls | attacked | 4.6 | 10.3 |
| rapid-reset | async | recommended-mtls | other | 4.4 | 3.5 |
| ping-flood | async | recommended-mtls | attacked | 4.8 | 3.6 |
| ping-flood | async | recommended-mtls | other | 4.5 | 3.4 |
| settings-flood | async | recommended-mtls | attacked | 4.7 | 7.9 |
| settings-flood | async | recommended-mtls | other | 4.7 | 3.6 |
| priority-flood | async | recommended-mtls | attacked | 4.2 | 3.2 |
| priority-flood | async | recommended-mtls | other | 4.1 | 3.4 |
| window-update-flood | async | recommended-mtls | attacked | 4.6 | 3.5 |
| window-update-flood | async | recommended-mtls | other | 5.0 | 3.5 |
| empty-data-flood | async | recommended-mtls | attacked | 4.9 | 3.4 |
| empty-data-flood | async | recommended-mtls | other | 4.0 | 3.2 |
| hpack-bomb | async | recommended-mtls | attacked | 4.0 | 9.2 |
| hpack-bomb | async | recommended-mtls | other | 4.0 | 3.3 |
| hpack-bomb-frame | async | recommended-mtls | attacked | 3.8 | 8.0 |
| hpack-bomb-frame | async | recommended-mtls | other | 4.2 | 3.2 |
| hpack-integer | async | recommended-mtls | attacked | 4.1 | 3.6 |
| hpack-integer | async | recommended-mtls | other | 4.1 | 3.2 |
| stalled-bodies | async | recommended-mtls | attacked | 3.4 | 22.2 (27 calls) |
| stalled-bodies | async | recommended-mtls | other | 4.0 | 2.9 |
| idle-sockets | async | recommended-mtls | attacked | 5.3 | 3.3 |
| idle-sockets | async | recommended-mtls | other | 5.3 | 3.2 |
| rapid-reset | falcon | default | attacked | 3.0 | 9.1 |
| ping-flood | falcon | default | attacked | 4.7 | 2.8 |
| settings-flood | falcon | default | attacked | 3.5 | 8.0 |
| priority-flood | falcon | default | attacked | 3.6 | 3.0 |
| window-update-flood | falcon | default | attacked | 3.4 | 3.2 |
| empty-data-flood | falcon | default | attacked | 3.0 | 3.4 |
| hpack-bomb | falcon | default | attacked | 3.6 | 9.4 |
| hpack-bomb-frame | falcon | default | attacked | 3.9 | 6.9 |
| hpack-integer | falcon | default | attacked | 3.6 | 2.8 |
| stalled-bodies | falcon | default | attacked | 3.1 | 12.7 (10 calls) |
| idle-sockets | falcon | default | attacked | 3.3 | 2.9 |
| http1-head-flood | falcon | default | attacked | 3.0 | 10.7 |
| rapid-reset | falcon | recommended-tls | attacked | 4.0 | 9.4 |
| rapid-reset | falcon | recommended-tls | other | 3.3 | 3.2 |
| ping-flood | falcon | recommended-tls | attacked | 3.7 | 3.0 |
| ping-flood | falcon | recommended-tls | other | 3.2 | 2.6 |
| settings-flood | falcon | recommended-tls | attacked | 3.7 | 7.9 |
| settings-flood | falcon | recommended-tls | other | 3.1 | 3.1 |
| priority-flood | falcon | recommended-tls | attacked | 3.4 | 2.8 |
| priority-flood | falcon | recommended-tls | other | 3.0 | 4.5 |
| window-update-flood | falcon | recommended-tls | attacked | 3.0 | 2.7 |
| window-update-flood | falcon | recommended-tls | other | 3.7 | 3.8 |
| empty-data-flood | falcon | recommended-tls | attacked | 4.0 | 3.5 |
| empty-data-flood | falcon | recommended-tls | other | 4.0 | 3.7 |
| hpack-bomb | falcon | recommended-tls | attacked | 3.6 | 10.2 |
| hpack-bomb | falcon | recommended-tls | other | 4.5 | 3.0 |
| hpack-bomb-frame | falcon | recommended-tls | attacked | 4.2 | 10.5 |
| hpack-bomb-frame | falcon | recommended-tls | other | 3.3 | 2.4 |
| hpack-integer | falcon | recommended-tls | attacked | 4.0 | 2.9 |
| hpack-integer | falcon | recommended-tls | other | 3.7 | 2.6 |
| stalled-bodies | falcon | recommended-tls | attacked | 3.7 | 18.9 (62 calls) |
| stalled-bodies | falcon | recommended-tls | other | 3.4 | 2.4 |
| idle-sockets | falcon | recommended-tls | attacked | 3.4 | 3.0 |
| idle-sockets | falcon | recommended-tls | other | 3.6 | 2.9 |
| http1-head-flood | falcon | recommended-tls | attacked | 4.4 | 8.7 |
| http1-head-flood | falcon | recommended-tls | other | 3.5 | 2.8 |
| rapid-reset | falcon | recommended-mtls | attacked | 8.8 | 10.8 |
| rapid-reset | falcon | recommended-mtls | other | 6.8 | 3.4 |
| ping-flood | falcon | recommended-mtls | attacked | 3.8 | 3.8 |
| ping-flood | falcon | recommended-mtls | other | 4.6 | 3.3 |
| settings-flood | falcon | recommended-mtls | attacked | 4.6 | 8.2 |
| settings-flood | falcon | recommended-mtls | other | 5.0 | 3.3 |
| priority-flood | falcon | recommended-mtls | attacked | 5.2 | 3.2 |
| priority-flood | falcon | recommended-mtls | other | 4.4 | 3.6 |
| window-update-flood | falcon | recommended-mtls | attacked | 4.0 | 12.1 |
| window-update-flood | falcon | recommended-mtls | other | 4.3 | 14.2 |
| empty-data-flood | falcon | recommended-mtls | attacked | 7.7 | 3.9 |
| empty-data-flood | falcon | recommended-mtls | other | 6.4 | 3.1 |
| hpack-bomb | falcon | recommended-mtls | attacked | 4.9 | 11.3 |
| hpack-bomb | falcon | recommended-mtls | other | 4.0 | 3.7 |
| hpack-bomb-frame | falcon | recommended-mtls | attacked | 3.4 | 12.6 |
| hpack-bomb-frame | falcon | recommended-mtls | other | 4.3 | 3.8 |
| hpack-integer | falcon | recommended-mtls | attacked | 3.2 | 3.5 |
| hpack-integer | falcon | recommended-mtls | other | 4.2 | 3.4 |
| stalled-bodies | falcon | recommended-mtls | attacked | 3.7 | 29.3 (34 calls) |
| stalled-bodies | falcon | recommended-mtls | other | 3.9 | 2.9 |
| idle-sockets | falcon | recommended-mtls | attacked | 3.9 | 3.3 |
| idle-sockets | falcon | recommended-mtls | other | 4.5 | 3.5 |
| http1-head-flood | falcon | recommended-mtls | attacked | 3.8 | 8.5 |
| http1-head-flood | falcon | recommended-mtls | other | 3.7 | 3.1 |

## Ruby 4.0.9

### Server

| Group | Variant | Metric | Pass 1 upstream | Pass 2 upstream | Drift | Cell |
| --- | --- | --- | --- | --- | --- | --- |
| host-connect-16b-c1 | falcon-h2 | calls/s | 1334 | 1328 | 0.4% | baseline |
| host-connect-16b-c1 | falcon-h2 | CPU s per 1,000 calls | 0.7344 | 0.7351 | 0.1% | baseline |
| host-connect-16b-c1 | async-host | calls/s | 1364 | 1366 | 0.2% | baseline |
| host-connect-16b-c1 | async-host | CPU s per 1,000 calls | 0.7110 | 0.7139 | 0.4% | baseline |
| host-connect-16b-c8 | falcon-h2 | calls/s | 1717 | 1732 | 0.9% | baseline |
| host-connect-16b-c8 | falcon-h2 | CPU s per 1,000 calls | 0.5824 | 0.5774 | 0.9% | baseline |
| host-connect-16b-c8 | async-host | calls/s | 1796 | 1789 | 0.4% | baseline |
| host-connect-16b-c8 | async-host | CPU s per 1,000 calls | 0.5569 | 0.5588 | 0.3% | baseline |
| host-connect-16b-c64 | falcon-h2 | calls/s | 1580 | 1596 | 1.0% | baseline |
| host-connect-16b-c64 | falcon-h2 | CPU s per 1,000 calls | 0.6317 | 0.6264 | 0.9% | baseline |
| host-connect-16b-c64 | async-host | calls/s | 1621 | 1655 | 2.1% | baseline |
| host-connect-16b-c64 | async-host | CPU s per 1,000 calls | 0.6160 | 0.6042 | 1.9% | baseline |
| host-connect-1k-c1 | falcon-h2 | calls/s | 1290 | 1276 | 1.1% | baseline |
| host-connect-1k-c1 | falcon-h2 | CPU s per 1,000 calls | 0.7555 | 0.7619 | 0.9% | baseline |
| host-connect-1k-c1 | async-host | calls/s | 1304 | 1310 | 0.4% | baseline |
| host-connect-1k-c1 | async-host | CPU s per 1,000 calls | 0.7438 | 0.7388 | 0.7% | baseline |
| host-connect-1k-c1 | falcon-h2+tls | calls/s | 1158 | 1155 | 0.3% | baseline |
| host-connect-1k-c1 | falcon-h2+tls | CPU s per 1,000 calls | 0.8445 | 0.8471 | 0.3% | baseline |
| host-connect-1k-c1 | async-host+tls | calls/s | 1189 | 1190 | 0.1% | baseline |
| host-connect-1k-c1 | async-host+tls | CPU s per 1,000 calls | 0.8182 | 0.8191 | 0.1% | baseline |
| host-connect-1k-c8 | falcon-h2 | calls/s | 1688 | 1726 | 2.3% | baseline |
| host-connect-1k-c8 | falcon-h2 | CPU s per 1,000 calls | 0.5923 | 0.5795 | 2.2% | baseline |
| host-connect-1k-c8 | async-host | calls/s | 1780 | 1749 | 1.8% | baseline |
| host-connect-1k-c8 | async-host | CPU s per 1,000 calls | 0.5615 | 0.5720 | 1.9% | baseline |
| host-connect-1k-c8 | falcon-h2+tls | calls/s | 1582 | 1557 | 1.6% | baseline |
| host-connect-1k-c8 | falcon-h2+tls | CPU s per 1,000 calls | 0.6324 | 0.6425 | 1.6% | baseline |
| host-connect-1k-c8 | async-host+tls | calls/s | 1590 | 1612 | 1.3% | baseline |
| host-connect-1k-c8 | async-host+tls | CPU s per 1,000 calls | 0.6278 | 0.6192 | 1.4% | baseline |
| host-connect-1k-c64 | falcon-h2 | calls/s | 1530 | 1536 | 0.4% | baseline |
| host-connect-1k-c64 | falcon-h2 | CPU s per 1,000 calls | 0.6533 | 0.6507 | 0.4% | baseline |
| host-connect-1k-c64 | async-host | calls/s | 1560 | 1583 | 1.5% | baseline |
| host-connect-1k-c64 | async-host | CPU s per 1,000 calls | 0.6403 | 0.6312 | 1.4% | baseline |
| host-connect-1k-c64 | falcon-h2+tls | calls/s | 1431 | 1446 | 1.1% | baseline |
| host-connect-1k-c64 | falcon-h2+tls | CPU s per 1,000 calls | 0.6983 | 0.6891 | 1.3% | baseline |
| host-connect-1k-c64 | async-host+tls | calls/s | 1468 | 1449 | 1.4% | baseline |
| host-connect-1k-c64 | async-host+tls | CPU s per 1,000 calls | 0.6808 | 0.6899 | 1.3% | baseline |
| host-connect-64k-c1 | falcon-h2 | calls/s | 980 | 986 | 0.6% | baseline |
| host-connect-64k-c1 | falcon-h2 | CPU s per 1,000 calls | 0.9921 | 0.9860 | 0.6% | baseline |
| host-connect-64k-c1 | async-host | calls/s | 1008 | 1014 | 0.6% | baseline |
| host-connect-64k-c1 | async-host | CPU s per 1,000 calls | 0.9587 | 0.9558 | 0.3% | baseline |
| host-connect-64k-c8 | falcon-h2 | calls/s | 1249 | 1267 | 1.5% | baseline |
| host-connect-64k-c8 | falcon-h2 | CPU s per 1,000 calls | 0.8007 | 0.7891 | 1.5% | baseline |
| host-connect-64k-c8 | async-host | calls/s | 1324 | 1306 | 1.4% | baseline |
| host-connect-64k-c8 | async-host | CPU s per 1,000 calls | 0.7543 | 0.7662 | 1.6% | baseline |
| host-connect-64k-c64 | falcon-h2 | calls/s | 1154 | 1146 | 0.7% | baseline |
| host-connect-64k-c64 | falcon-h2 | CPU s per 1,000 calls | 0.8652 | 0.8719 | 0.8% | baseline |
| host-connect-64k-c64 | async-host | calls/s | 1130 | 1110 | 1.7% | baseline |
| host-connect-64k-c64 | async-host | CPU s per 1,000 calls | 0.8847 | 0.8993 | 1.7% | baseline |
| host-connect-1m-c1 | falcon-h2 | calls/s | 206 | 200 | 3.1% | baseline |
| host-connect-1m-c1 | falcon-h2 | CPU s per 1,000 calls | 4.3218 | 4.4710 | 3.5% | baseline |
| host-connect-1m-c1 | async-host | calls/s | 216 | 213 | 1.3% | baseline |
| host-connect-1m-c1 | async-host | CPU s per 1,000 calls | 4.0776 | 4.1669 | 2.2% | baseline |
| host-connect-1m-c8 | falcon-h2 | calls/s | 222 | 225 | 1.5% | baseline |
| host-connect-1m-c8 | falcon-h2 | CPU s per 1,000 calls | 4.5199 | 4.4348 | 1.9% | baseline |
| host-connect-1m-c8 | async-host | calls/s | 232 | 228 | 1.6% | baseline |
| host-connect-1m-c8 | async-host | CPU s per 1,000 calls | 4.3208 | 4.3931 | 1.7% | baseline |
| host-grpc-16b-c1 | falcon-h2 | calls/s | 888 | 884 | 0.4% | baseline |
| host-grpc-16b-c1 | falcon-h2 | CPU s per 1,000 calls | 1.0941 | 1.0975 | 0.3% | baseline |
| host-grpc-16b-c1 | async-host | calls/s | 919 | 909 | 1.0% | baseline |
| host-grpc-16b-c1 | async-host | CPU s per 1,000 calls | 1.0523 | 1.0627 | 1.0% | baseline |
| host-grpc-16b-c8 | falcon-h2 | calls/s | 1219 | 1222 | 0.2% | baseline |
| host-grpc-16b-c8 | falcon-h2 | CPU s per 1,000 calls | 0.8206 | 0.8187 | 0.2% | baseline |
| host-grpc-16b-c8 | async-host | calls/s | 1279 | 1271 | 0.7% | baseline |
| host-grpc-16b-c8 | async-host | CPU s per 1,000 calls | 0.7816 | 0.7837 | 0.3% | baseline |
| host-grpc-16b-c64 | falcon-h2 | calls/s | 1127 | 1122 | 0.5% | baseline |
| host-grpc-16b-c64 | falcon-h2 | CPU s per 1,000 calls | 0.8862 | 0.8905 | 0.5% | baseline |
| host-grpc-16b-c64 | async-host | calls/s | 1151 | 1147 | 0.4% | baseline |
| host-grpc-16b-c64 | async-host | CPU s per 1,000 calls | 0.8682 | 0.8713 | 0.4% | baseline |
| host-grpc-1k-c1 | falcon-h2 | calls/s | 902 | 912 | 1.1% | baseline |
| host-grpc-1k-c1 | falcon-h2 | CPU s per 1,000 calls | 1.0928 | 1.0835 | 0.9% | baseline |
| host-grpc-1k-c1 | async-host | calls/s | 919 | 920 | 0.1% | baseline |
| host-grpc-1k-c1 | async-host | CPU s per 1,000 calls | 1.0681 | 1.0657 | 0.2% | baseline |
| host-grpc-1k-c1 | falcon-h2+tls | calls/s | 846 | 851 | 0.5% | baseline |
| host-grpc-1k-c1 | falcon-h2+tls | CPU s per 1,000 calls | 1.1649 | 1.1612 | 0.3% | baseline |
| host-grpc-1k-c1 | async-host+tls | calls/s | 856 | 865 | 1.1% | baseline |
| host-grpc-1k-c1 | async-host+tls | CPU s per 1,000 calls | 1.1494 | 1.1407 | 0.8% | baseline |
| host-grpc-1k-c8 | falcon-h2 | calls/s | 1200 | 1207 | 0.6% | baseline |
| host-grpc-1k-c8 | falcon-h2 | CPU s per 1,000 calls | 0.8335 | 0.8282 | 0.6% | baseline |
| host-grpc-1k-c8 | async-host | calls/s | 1242 | 1228 | 1.2% | baseline |
| host-grpc-1k-c8 | async-host | CPU s per 1,000 calls | 0.8058 | 0.8068 | 0.1% | baseline |
| host-grpc-1k-c8 | falcon-h2+tls | calls/s | 1112 | 1137 | 2.2% | baseline |
| host-grpc-1k-c8 | falcon-h2+tls | CPU s per 1,000 calls | 0.8987 | 0.8803 | 2.1% | baseline |
| host-grpc-1k-c8 | async-host+tls | calls/s | 1155 | 1167 | 1.1% | baseline |
| host-grpc-1k-c8 | async-host+tls | CPU s per 1,000 calls | 0.8660 | 0.8568 | 1.1% | baseline |
| host-grpc-1k-c64 | falcon-h2 | calls/s | 1137 | 1124 | 1.1% | baseline |
| host-grpc-1k-c64 | falcon-h2 | CPU s per 1,000 calls | 0.8790 | 0.8890 | 1.1% | baseline |
| host-grpc-1k-c64 | async-host | calls/s | 1151 | 1156 | 0.4% | baseline |
| host-grpc-1k-c64 | async-host | CPU s per 1,000 calls | 0.8682 | 0.8644 | 0.4% | baseline |
| host-grpc-1k-c64 | falcon-h2+tls | calls/s | 1054 | 1063 | 0.9% | baseline |
| host-grpc-1k-c64 | falcon-h2+tls | CPU s per 1,000 calls | 0.9487 | 0.9398 | 0.9% | baseline |
| host-grpc-1k-c64 | async-host+tls | calls/s | 1087 | 1075 | 1.1% | baseline |
| host-grpc-1k-c64 | async-host+tls | CPU s per 1,000 calls | 0.9198 | 0.9290 | 1.0% | baseline |
| host-grpc-64k-c1 | falcon-h2 | calls/s | 508 | 506 | 0.3% | baseline |
| host-grpc-64k-c1 | falcon-h2 | CPU s per 1,000 calls | 1.9250 | 1.9240 | 0.1% | baseline |
| host-grpc-64k-c1 | async-host | calls/s | 506 | 512 | 1.1% | baseline |
| host-grpc-64k-c1 | async-host | CPU s per 1,000 calls | 1.9052 | 1.8997 | 0.3% | baseline |
| host-grpc-64k-c8 | falcon-h2 | calls/s | 596 | 617 | 3.4% | baseline |
| host-grpc-64k-c8 | falcon-h2 | CPU s per 1,000 calls | 1.6781 | 1.6222 | 3.4% | baseline |
| host-grpc-64k-c8 | async-host | calls/s | 620 | 622 | 0.4% | baseline |
| host-grpc-64k-c8 | async-host | CPU s per 1,000 calls | 1.6140 | 1.6094 | 0.3% | baseline |
| host-grpc-64k-c64 | falcon-h2 | calls/s | 599 | 605 | 1.1% | baseline |
| host-grpc-64k-c64 | falcon-h2 | CPU s per 1,000 calls | 1.6688 | 1.6516 | 1.0% | baseline |
| host-grpc-64k-c64 | async-host | calls/s | 615 | 591 | 4.1% | baseline |
| host-grpc-64k-c64 | async-host | CPU s per 1,000 calls | 1.6238 | 1.6918 | 4.2% | baseline |
| host-grpc-1m-c1 | falcon-h2 | calls/s | 68 | 68 | 1.0% | baseline |
| host-grpc-1m-c1 | falcon-h2 | CPU s per 1,000 calls | 14.2172 | 14.3584 | 1.0% | baseline |
| host-grpc-1m-c1 | async-host | calls/s | 68 | 69 | 1.2% | baseline |
| host-grpc-1m-c1 | async-host | CPU s per 1,000 calls | 14.2399 | 14.0460 | 1.4% | baseline |
| host-grpc-1m-c8 | falcon-h2 | calls/s | 81 | 80 | 1.4% | baseline |
| host-grpc-1m-c8 | falcon-h2 | CPU s per 1,000 calls | 12.3818 | 12.5292 | 1.2% | baseline |
| host-grpc-1m-c8 | async-host | calls/s | 81 | 82 | 1.1% | baseline |
| host-grpc-1m-c8 | async-host | CPU s per 1,000 calls | 12.3881 | 12.2673 | 1.0% | baseline |
| host-fresh-connect-1k-c1 | falcon-h2 | calls/s | 646 | 634 | 1.8% | baseline |
| host-fresh-connect-1k-c1 | falcon-h2 | CPU s per 1,000 calls | 1.5400 | 1.5704 | 2.0% | baseline |
| host-fresh-connect-1k-c1 | falcon-h2+tls | calls/s | 451 | 447 | 0.7% | baseline |
| host-fresh-connect-1k-c1 | falcon-h2+tls | CPU s per 1,000 calls | 2.1789 | 2.1879 | 0.4% | baseline |
| host-fresh-connect-1k-c1 | async-host | calls/s | 667 | 661 | 1.0% | baseline |
| host-fresh-connect-1k-c1 | async-host | CPU s per 1,000 calls | 1.4910 | 1.5043 | 0.9% | baseline |
| host-fresh-connect-1k-c1 | async-host+tls | calls/s | 450 | 451 | 0.2% | baseline |
| host-fresh-connect-1k-c1 | async-host+tls | CPU s per 1,000 calls | 2.1472 | 2.1511 | 0.2% | baseline |
| host-fresh-connect-1k-c8 | falcon-h2 | calls/s | 622 | 605 | 2.9% | baseline |
| host-fresh-connect-1k-c8 | falcon-h2 | CPU s per 1,000 calls | 1.6085 | 1.6547 | 2.9% | baseline |
| host-fresh-connect-1k-c8 | falcon-h2+tls | calls/s | 452 | 437 | 3.5% | baseline |
| host-fresh-connect-1k-c8 | falcon-h2+tls | CPU s per 1,000 calls | 2.2085 | 2.2903 | 3.7% | baseline |
| host-fresh-connect-1k-c8 | async-host | calls/s | 631 | 639 | 1.3% | baseline |
| host-fresh-connect-1k-c8 | async-host | CPU s per 1,000 calls | 1.5883 | 1.5682 | 1.3% | baseline |
| host-fresh-connect-1k-c8 | async-host+tls | calls/s | 459 | 468 | 2.0% | baseline |
| host-fresh-connect-1k-c8 | async-host+tls | CPU s per 1,000 calls | 2.1786 | 2.1369 | 1.9% | baseline |
| host-fresh-grpc-1k-c1 | falcon-h2 | calls/s | 525 | 524 | 0.1% | baseline |
| host-fresh-grpc-1k-c1 | falcon-h2 | CPU s per 1,000 calls | 1.9013 | 1.9042 | 0.2% | baseline |
| host-fresh-grpc-1k-c1 | falcon-h2+tls | calls/s | 378 | 375 | 0.8% | baseline |
| host-fresh-grpc-1k-c1 | falcon-h2+tls | CPU s per 1,000 calls | 2.5908 | 2.6043 | 0.5% | baseline |
| host-fresh-grpc-1k-c1 | async-host | calls/s | 543 | 546 | 0.6% | baseline |
| host-fresh-grpc-1k-c1 | async-host | CPU s per 1,000 calls | 1.8362 | 1.8263 | 0.5% | baseline |
| host-fresh-grpc-1k-c1 | async-host+tls | calls/s | 381 | 383 | 0.6% | baseline |
| host-fresh-grpc-1k-c1 | async-host+tls | CPU s per 1,000 calls | 2.5450 | 2.5231 | 0.9% | baseline |
| host-fresh-grpc-1k-c8 | falcon-h2 | calls/s | 505 | 501 | 0.8% | baseline |
| host-fresh-grpc-1k-c8 | falcon-h2 | CPU s per 1,000 calls | 1.9829 | 1.9996 | 0.8% | baseline |
| host-fresh-grpc-1k-c8 | falcon-h2+tls | calls/s | 369 | 382 | 3.5% | baseline |
| host-fresh-grpc-1k-c8 | falcon-h2+tls | CPU s per 1,000 calls | 2.7142 | 2.6214 | 3.5% | baseline |
| host-fresh-grpc-1k-c8 | async-host | calls/s | 528 | 509 | 3.7% | baseline |
| host-fresh-grpc-1k-c8 | async-host | CPU s per 1,000 calls | 1.8953 | 1.9663 | 3.7% | baseline |
| host-fresh-grpc-1k-c8 | async-host+tls | calls/s | 390 | 385 | 1.3% | baseline |
| host-fresh-grpc-1k-c8 | async-host+tls | CPU s per 1,000 calls | 2.5632 | 2.5961 | 1.3% | baseline |

### Client

| Group | Variant | Metric | Pass 1 upstream | Pass 2 upstream | Drift | Cell |
| --- | --- | --- | --- | --- | --- | --- |
| warm-connect-16b-c1 | threaded | calls/s | 1204 | 1211 | 0.6% | baseline |
| warm-connect-16b-c1 | threaded | CPU s per 1,000 calls | 0.8006 | 0.7930 | 1.0% | baseline |
| warm-connect-16b-c8 | threaded | calls/s | 1516 | 1528 | 0.8% | baseline |
| warm-connect-16b-c8 | threaded | CPU s per 1,000 calls | 0.6660 | 0.6558 | 1.6% | baseline |
| warm-connect-16b-c64 | threaded | calls/s | 1477 | 1505 | 1.9% | baseline |
| warm-connect-16b-c64 | threaded | CPU s per 1,000 calls | 0.6835 | 0.6718 | 1.7% | baseline |
| warm-connect-1k-c1 | threaded | calls/s | 1180 | 1179 | 0.1% | baseline |
| warm-connect-1k-c1 | threaded | CPU s per 1,000 calls | 0.8192 | 0.8219 | 0.3% | baseline |
| warm-connect-1k-c1 | threaded+tls | calls/s | 1099 | 1093 | 0.6% | baseline |
| warm-connect-1k-c1 | threaded+tls | CPU s per 1,000 calls | 0.8822 | 0.8849 | 0.3% | baseline |
| warm-connect-1k-c8 | threaded | calls/s | 1470 | 1466 | 0.3% | baseline |
| warm-connect-1k-c8 | threaded | CPU s per 1,000 calls | 0.6854 | 0.6872 | 0.3% | baseline |
| warm-connect-1k-c8 | threaded+tls | calls/s | 1358 | 1356 | 0.1% | baseline |
| warm-connect-1k-c8 | threaded+tls | CPU s per 1,000 calls | 0.7417 | 0.7424 | 0.1% | baseline |
| warm-connect-1k-c64 | threaded | calls/s | 1400 | 1425 | 1.8% | baseline |
| warm-connect-1k-c64 | threaded | CPU s per 1,000 calls | 0.7213 | 0.7074 | 2.0% | baseline |
| warm-connect-1k-c64 | threaded+tls | calls/s | 1279 | 1297 | 1.4% | baseline |
| warm-connect-1k-c64 | threaded+tls | CPU s per 1,000 calls | 0.7793 | 0.7800 | 0.1% | baseline |
| warm-connect-64k-c1 | threaded | calls/s | 925 | 912 | 1.3% | baseline |
| warm-connect-64k-c1 | threaded | CPU s per 1,000 calls | 1.0355 | 1.0471 | 1.1% | baseline |
| warm-connect-64k-c8 | threaded | calls/s | 1095 | 1103 | 0.7% | baseline |
| warm-connect-64k-c8 | threaded | CPU s per 1,000 calls | 0.9204 | 0.9097 | 1.2% | baseline |
| warm-connect-64k-c64 | threaded | calls/s | 1103 | 1121 | 1.6% | baseline |
| warm-connect-64k-c64 | threaded | CPU s per 1,000 calls | 0.9125 | 0.9005 | 1.3% | baseline |
| warm-connect-1m-c1 | threaded | calls/s | 208 | 205 | 1.7% | baseline |
| warm-connect-1m-c1 | threaded | CPU s per 1,000 calls | 4.2658 | 4.3150 | 1.2% | baseline |
| warm-connect-1m-c8 | threaded | calls/s | 251 | 252 | 0.5% | baseline |
| warm-connect-1m-c8 | threaded | CPU s per 1,000 calls | 3.9979 | 3.9720 | 0.7% | baseline |
| warm-grpc-16b-c1 | threaded | calls/s | 463 | 460 | 0.5% | baseline |
| warm-grpc-16b-c1 | threaded | CPU s per 1,000 calls | 2.2113 | 2.2268 | 0.7% | baseline |
| warm-grpc-16b-c8 | threaded | calls/s | 581 | 574 | 1.2% | baseline |
| warm-grpc-16b-c8 | threaded | CPU s per 1,000 calls | 1.7693 | 1.7852 | 0.9% | baseline |
| warm-grpc-16b-c64 | threaded | calls/s | 678 | 678 | 0.1% | baseline |
| warm-grpc-16b-c64 | threaded | CPU s per 1,000 calls | 1.5303 | 1.5305 | 0.0% | baseline |
| warm-grpc-1k-c1 | threaded | calls/s | 467 | 481 | 3.1% | baseline |
| warm-grpc-1k-c1 | threaded | CPU s per 1,000 calls | 2.1690 | 2.1228 | 2.2% | baseline |
| warm-grpc-1k-c1 | threaded+tls | calls/s | 441 | 451 | 2.3% | baseline |
| warm-grpc-1k-c1 | threaded+tls | CPU s per 1,000 calls | 2.2996 | 2.2595 | 1.8% | baseline |
| warm-grpc-1k-c8 | threaded | calls/s | 595 | 588 | 1.2% | baseline |
| warm-grpc-1k-c8 | threaded | CPU s per 1,000 calls | 1.7224 | 1.7410 | 1.1% | baseline |
| warm-grpc-1k-c8 | threaded+tls | calls/s | 579 | 568 | 2.0% | baseline |
| warm-grpc-1k-c8 | threaded+tls | CPU s per 1,000 calls | 1.7694 | 1.8033 | 1.9% | baseline |
| warm-grpc-1k-c64 | threaded | calls/s | 675 | 665 | 1.4% | baseline |
| warm-grpc-1k-c64 | threaded | CPU s per 1,000 calls | 1.5262 | 1.5549 | 1.9% | baseline |
| warm-grpc-1k-c64 | threaded+tls | calls/s | 652 | 641 | 1.7% | baseline |
| warm-grpc-1k-c64 | threaded+tls | CPU s per 1,000 calls | 1.5816 | 1.6172 | 2.3% | baseline |
| warm-grpc-64k-c1 | threaded | calls/s | 263 | 268 | 2.0% | baseline |
| warm-grpc-64k-c1 | threaded | CPU s per 1,000 calls | 3.8644 | 3.7983 | 1.7% | baseline |
| warm-grpc-64k-c8 | threaded | calls/s | 348 | 342 | 1.6% | baseline |
| warm-grpc-64k-c8 | threaded | CPU s per 1,000 calls | 2.9507 | 2.9725 | 0.7% | baseline |
| warm-grpc-64k-c64 | threaded | calls/s | 395 | 396 | 0.3% | baseline |
| warm-grpc-64k-c64 | threaded | CPU s per 1,000 calls | 2.6346 | 2.6161 | 0.7% | baseline |
| warm-grpc-1m-c1 | threaded | calls/s | 38 | 38 | 2.1% | baseline |
| warm-grpc-1m-c1 | threaded | CPU s per 1,000 calls | 27.0399 | 26.5447 | 1.9% | baseline |
| warm-grpc-1m-c8 | threaded | calls/s | 54 | 53 | 1.5% | baseline |
| warm-grpc-1m-c8 | threaded | CPU s per 1,000 calls | 19.1155 | 19.4022 | 1.5% | baseline |
| fresh-connect-1k-c1 | per-call | calls/s | 466 | 468 | 0.4% | baseline |
| fresh-connect-1k-c1 | per-call | CPU s per 1,000 calls | 2.0844 | 2.1107 | 1.3% | baseline |
| fresh-connect-1k-c1 | per-call+tls | calls/s | 272 | 272 | 0.1% | baseline |
| fresh-connect-1k-c1 | per-call+tls | CPU s per 1,000 calls | 3.4667 | 3.4697 | 0.1% | baseline |
| fresh-connect-1k-c8 | per-call | calls/s | 448 | 446 | 0.6% | baseline |
| fresh-connect-1k-c8 | per-call | CPU s per 1,000 calls | 2.3064 | 2.3274 | 0.9% | baseline |
| fresh-connect-1k-c8 | per-call+tls | calls/s | 280 | 281 | 0.3% | baseline |
| fresh-connect-1k-c8 | per-call+tls | CPU s per 1,000 calls | 3.6628 | 3.6625 | 0.0% | baseline |
| fresh-grpc-1k-c1 | per-call | calls/s | 285 | 286 | 0.4% | baseline |
| fresh-grpc-1k-c1 | per-call | CPU s per 1,000 calls | 3.5683 | 3.5529 | 0.4% | baseline |
| fresh-grpc-1k-c1 | per-call+tls | calls/s | 195 | 193 | 1.3% | baseline |
| fresh-grpc-1k-c1 | per-call+tls | CPU s per 1,000 calls | 5.0080 | 5.0625 | 1.1% | baseline |
| fresh-grpc-1k-c8 | per-call | calls/s | 253 | 256 | 0.9% | baseline |
| fresh-grpc-1k-c8 | per-call | CPU s per 1,000 calls | 4.1583 | 4.1251 | 0.8% | baseline |
| fresh-grpc-1k-c8 | per-call+tls | calls/s | 188 | 187 | 0.7% | baseline |
| fresh-grpc-1k-c8 | per-call+tls | CPU s per 1,000 calls | 5.5486 | 5.5837 | 0.6% | baseline |

### Memory

| Group | Variant | Metric | Pass 1 upstream | Pass 2 upstream | Drift | Cell |
| --- | --- | --- | --- | --- | --- | --- |
| fleet-idle-n100 | async-idle | RSS growth, kB | 81572 | 81396 | 0.2% | baseline |
| fleet-idle-n500 | async-idle | RSS growth, kB | 398480 | 398640 | 0.0% | baseline |
| fleet-idle-n1000 | async-idle | RSS growth, kB | 791768 | 790712 | 0.1% | baseline |
| fleet-streams-n100 | async-streams | RSS growth, kB | 9012 | 9012 | 0.0% | baseline |
| fleet-streams-n500 | async-streams | RSS growth, kB | 40916 | 40980 | 0.2% | baseline |
| fleet-streams-n1000 | async-streams | RSS growth, kB | 78220 | 78336 | 0.1% | baseline |
| push-broadcast-n100 | async-host | RSS growth, kB | 35346 | 34844 | 1.4% | baseline |
| push-broadcast-n100 | falcon-h2 | RSS growth, kB | 35848 | 35884 | 0.1% | baseline |
| push-broadcast-n500 | async-host | RSS growth, kB | 163562 | 157400 | 3.9% | baseline |
| push-broadcast-n500 | falcon-h2 | RSS growth, kB | 172948 | 172434 | 0.3% | baseline |
| push-broadcast-n1000 | async-host | RSS growth, kB | 322686 | 312776 | 3.2% | baseline |
| push-broadcast-n1000 | falcon-h2 | RSS growth, kB | 326448 | 326626 | 0.1% | baseline |
| push-idle-n100 | async-host | RSS growth, kB | 33282 | 33670 | 1.2% | baseline |
| push-idle-n100 | falcon-h2 | RSS growth, kB | 34592 | 34818 | 0.7% | baseline |
| push-idle-n500 | async-host | RSS growth, kB | 147196 | 149176 | 1.3% | baseline |
| push-idle-n500 | falcon-h2 | RSS growth, kB | 158524 | 160574 | 1.3% | baseline |
| push-idle-n1000 | async-host | RSS growth, kB | 288236 | 294448 | 2.2% | baseline |
| push-idle-n1000 | falcon-h2 | RSS growth, kB | 308946 | 306976 | 0.6% | baseline |

### Soak

| Workload | Side | Metric | Pass 1 upstream | Pass 2 upstream | Drift | Cell |
| --- | --- | --- | --- | --- | --- | --- |
| async | server | glibc memory after GC, kB | 21761 | 21752 | 0.0% | baseline |
| async | server | live slots after GC, kB | 5078 | 5078 | 0.0% | baseline |
| async | server | peak RSS, kB | 64812 | 64580 | 0.4% | not judged |
| async | server | RSS after GC, kB | 63400 | 64956 | 2.5% | not judged |
| async | server | live slots after GC, count | 93824 | 93825 | 0.0% | not judged |
| falcon | server | glibc memory after GC, kB | 23668 | 23668 | 0.0% | baseline |
| falcon | server | live slots after GC, kB | 5600 | 5600 | 0.0% | baseline |
| falcon | server | peak RSS, kB | 77272 | 76604 | 0.9% | not judged |
| falcon | server | RSS after GC, kB | 77272 | 75724 | 2.0% | not judged |
| falcon | server | live slots after GC, count | 101778 | 101776 | 0.0% | not judged |

### Hardening

The probes' own verdicts (`docs/plans/hardening-probes.md`), from one pass per engine.

| Probe | Host | Configuration | upstream |
| --- | --- | --- | --- |
| rapid-reset | async | default | fail |
| ping-flood | async | default | pass |
| settings-flood | async | default | pass |
| priority-flood | async | default | pass |
| window-update-flood | async | default | pass |
| empty-data-flood | async | default | pass |
| hpack-bomb | async | default | pass |
| hpack-bomb-frame | async | default | pass |
| hpack-integer | async | default | pass |
| stalled-bodies | async | default | pass |
| idle-sockets | async | default | pass |
| rapid-reset | async | recommended-tls | fail |
| ping-flood | async | recommended-tls | pass |
| settings-flood | async | recommended-tls | pass |
| priority-flood | async | recommended-tls | pass |
| window-update-flood | async | recommended-tls | pass |
| empty-data-flood | async | recommended-tls | pass |
| hpack-bomb | async | recommended-tls | pass |
| hpack-bomb-frame | async | recommended-tls | pass |
| hpack-integer | async | recommended-tls | pass |
| stalled-bodies | async | recommended-tls | fail |
| idle-sockets | async | recommended-tls | pass |
| rapid-reset | async | recommended-mtls | fail |
| ping-flood | async | recommended-mtls | pass |
| settings-flood | async | recommended-mtls | pass |
| priority-flood | async | recommended-mtls | pass |
| window-update-flood | async | recommended-mtls | pass |
| empty-data-flood | async | recommended-mtls | pass |
| hpack-bomb | async | recommended-mtls | pass |
| hpack-bomb-frame | async | recommended-mtls | pass |
| hpack-integer | async | recommended-mtls | pass |
| stalled-bodies | async | recommended-mtls | fail |
| idle-sockets | async | recommended-mtls | pass |
| rapid-reset | falcon | default | fail |
| ping-flood | falcon | default | pass |
| settings-flood | falcon | default | pass |
| priority-flood | falcon | default | pass |
| window-update-flood | falcon | default | pass |
| empty-data-flood | falcon | default | pass |
| hpack-bomb | falcon | default | pass |
| hpack-bomb-frame | falcon | default | pass |
| hpack-integer | falcon | default | pass |
| stalled-bodies | falcon | default | pass |
| idle-sockets | falcon | default | pass |
| http1-head-flood | falcon | default | pass |
| rapid-reset | falcon | recommended-tls | fail |
| ping-flood | falcon | recommended-tls | pass |
| settings-flood | falcon | recommended-tls | pass |
| priority-flood | falcon | recommended-tls | pass |
| window-update-flood | falcon | recommended-tls | pass |
| empty-data-flood | falcon | recommended-tls | pass |
| hpack-bomb | falcon | recommended-tls | pass |
| hpack-bomb-frame | falcon | recommended-tls | pass |
| hpack-integer | falcon | recommended-tls | pass |
| stalled-bodies | falcon | recommended-tls | fail |
| idle-sockets | falcon | recommended-tls | pass |
| http1-head-flood | falcon | recommended-tls | pass |
| rapid-reset | falcon | recommended-mtls | fail |
| ping-flood | falcon | recommended-mtls | pass |
| settings-flood | falcon | recommended-mtls | pass |
| priority-flood | falcon | recommended-mtls | pass |
| window-update-flood | falcon | recommended-mtls | pass |
| empty-data-flood | falcon | recommended-mtls | pass |
| hpack-bomb | falcon | recommended-mtls | pass |
| hpack-bomb-frame | falcon | recommended-mtls | pass |
| hpack-integer | falcon | recommended-mtls | pass |
| stalled-bodies | falcon | recommended-mtls | fail |
| idle-sockets | falcon | recommended-mtls | pass |
| http1-head-flood | falcon | recommended-mtls | pass |

Sibling p99 latency in ms, before the attack and during it. It is for information and decides nothing: the limit is among the probes' conditions, and `stalled-bodies` has none. A window with fewer than 100 successful calls has their number beside it, since its p99 is little more than the slowest call. `-` means that no call succeeded.

| Probe | Host | Configuration | Process | upstream, before | upstream, attack |
| --- | --- | --- | --- | --- | --- |
| rapid-reset | async | default | attacked | 3.6 | 8.9 |
| ping-flood | async | default | attacked | 3.0 | 2.7 |
| settings-flood | async | default | attacked | 2.7 | 7.7 |
| priority-flood | async | default | attacked | 3.5 | 2.6 |
| window-update-flood | async | default | attacked | 2.5 | 2.5 |
| empty-data-flood | async | default | attacked | 4.2 | 3.2 |
| hpack-bomb | async | default | attacked | 3.6 | 5.5 |
| hpack-bomb-frame | async | default | attacked | 2.8 | 4.1 |
| hpack-integer | async | default | attacked | 3.4 | 2.3 |
| stalled-bodies | async | default | attacked | 3.4 | 10.7 (10 calls) |
| idle-sockets | async | default | attacked | 3.1 | 2.5 |
| rapid-reset | async | recommended-tls | attacked | 3.3 | 8.8 |
| rapid-reset | async | recommended-tls | other | 3.5 | 2.6 |
| ping-flood | async | recommended-tls | attacked | 3.8 | 3.1 |
| ping-flood | async | recommended-tls | other | 3.9 | 2.8 |
| settings-flood | async | recommended-tls | attacked | 3.8 | 7.8 |
| settings-flood | async | recommended-tls | other | 3.2 | 2.5 |
| priority-flood | async | recommended-tls | attacked | 3.6 | 2.7 |
| priority-flood | async | recommended-tls | other | 4.3 | 2.9 |
| window-update-flood | async | recommended-tls | attacked | 3.6 | 2.5 |
| window-update-flood | async | recommended-tls | other | 3.7 | 3.0 |
| empty-data-flood | async | recommended-tls | attacked | 3.8 | 2.7 |
| empty-data-flood | async | recommended-tls | other | 3.9 | 2.7 |
| hpack-bomb | async | recommended-tls | attacked | 3.5 | 7.4 |
| hpack-bomb | async | recommended-tls | other | 3.4 | 2.9 |
| hpack-bomb-frame | async | recommended-tls | attacked | 3.8 | 4.5 |
| hpack-bomb-frame | async | recommended-tls | other | 3.8 | 2.6 |
| hpack-integer | async | recommended-tls | attacked | 4.4 | 2.9 |
| hpack-integer | async | recommended-tls | other | 2.4 | 3.4 |
| stalled-bodies | async | recommended-tls | attacked | 3.2 | 14.7 (28 calls) |
| stalled-bodies | async | recommended-tls | other | 3.0 | 2.2 |
| idle-sockets | async | recommended-tls | attacked | 3.5 | 2.7 |
| idle-sockets | async | recommended-tls | other | 3.8 | 2.5 |
| rapid-reset | async | recommended-mtls | attacked | 4.2 | 10.0 |
| rapid-reset | async | recommended-mtls | other | 4.0 | 2.8 |
| ping-flood | async | recommended-mtls | attacked | 5.0 | 3.4 |
| ping-flood | async | recommended-mtls | other | 4.4 | 2.8 |
| settings-flood | async | recommended-mtls | attacked | 4.6 | 7.8 |
| settings-flood | async | recommended-mtls | other | 4.3 | 3.4 |
| priority-flood | async | recommended-mtls | attacked | 4.1 | 2.8 |
| priority-flood | async | recommended-mtls | other | 3.7 | 4.4 |
| window-update-flood | async | recommended-mtls | attacked | 4.2 | 3.2 |
| window-update-flood | async | recommended-mtls | other | 4.7 | 3.9 |
| empty-data-flood | async | recommended-mtls | attacked | 4.3 | 3.5 |
| empty-data-flood | async | recommended-mtls | other | 4.0 | 3.2 |
| hpack-bomb | async | recommended-mtls | attacked | 4.3 | 8.1 |
| hpack-bomb | async | recommended-mtls | other | 4.1 | 2.9 |
| hpack-bomb-frame | async | recommended-mtls | attacked | 5.0 | 8.8 |
| hpack-bomb-frame | async | recommended-mtls | other | 4.3 | 3.4 |
| hpack-integer | async | recommended-mtls | attacked | 3.8 | 3.2 |
| hpack-integer | async | recommended-mtls | other | 4.4 | 3.5 |
| stalled-bodies | async | recommended-mtls | attacked | 4.7 | 23.6 (27 calls) |
| stalled-bodies | async | recommended-mtls | other | 3.4 | 2.7 |
| idle-sockets | async | recommended-mtls | attacked | 4.2 | 3.0 |
| idle-sockets | async | recommended-mtls | other | 4.2 | 3.0 |
| rapid-reset | falcon | default | attacked | 3.7 | 8.9 |
| ping-flood | falcon | default | attacked | 3.2 | 2.6 |
| settings-flood | falcon | default | attacked | 3.6 | 8.1 |
| priority-flood | falcon | default | attacked | 3.3 | 2.4 |
| window-update-flood | falcon | default | attacked | 3.5 | 2.5 |
| empty-data-flood | falcon | default | attacked | 3.5 | 2.9 |
| hpack-bomb | falcon | default | attacked | 3.6 | 4.3 |
| hpack-bomb-frame | falcon | default | attacked | 3.9 | 5.6 |
| hpack-integer | falcon | default | attacked | 4.3 | 2.6 |
| stalled-bodies | falcon | default | attacked | 3.1 | 12.0 (10 calls) |
| idle-sockets | falcon | default | attacked | 3.6 | 2.5 |
| http1-head-flood | falcon | default | attacked | 4.0 | 10.6 |
| rapid-reset | falcon | recommended-tls | attacked | 4.2 | 9.0 |
| rapid-reset | falcon | recommended-tls | other | 3.6 | 2.6 |
| ping-flood | falcon | recommended-tls | attacked | 3.9 | 2.9 |
| ping-flood | falcon | recommended-tls | other | 3.5 | 2.7 |
| settings-flood | falcon | recommended-tls | attacked | 4.0 | 8.0 |
| settings-flood | falcon | recommended-tls | other | 3.6 | 4.4 |
| priority-flood | falcon | recommended-tls | attacked | 3.6 | 2.8 |
| priority-flood | falcon | recommended-tls | other | 3.7 | 3.2 |
| window-update-flood | falcon | recommended-tls | attacked | 4.0 | 2.6 |
| window-update-flood | falcon | recommended-tls | other | 4.1 | 3.2 |
| empty-data-flood | falcon | recommended-tls | attacked | 3.6 | 3.0 |
| empty-data-flood | falcon | recommended-tls | other | 4.1 | 4.4 |
| hpack-bomb | falcon | recommended-tls | attacked | 3.6 | 5.2 |
| hpack-bomb | falcon | recommended-tls | other | 3.6 | 2.5 |
| hpack-bomb-frame | falcon | recommended-tls | attacked | 3.5 | 9.6 |
| hpack-bomb-frame | falcon | recommended-tls | other | 3.6 | 3.5 |
| hpack-integer | falcon | recommended-tls | attacked | 4.0 | 3.3 |
| hpack-integer | falcon | recommended-tls | other | 4.0 | 2.8 |
| stalled-bodies | falcon | recommended-tls | attacked | 4.1 | 17.4 (36 calls) |
| stalled-bodies | falcon | recommended-tls | other | 3.6 | 2.5 |
| idle-sockets | falcon | recommended-tls | attacked | 3.9 | 2.8 |
| idle-sockets | falcon | recommended-tls | other | 3.7 | 2.6 |
| http1-head-flood | falcon | recommended-tls | attacked | 4.6 | 8.8 |
| http1-head-flood | falcon | recommended-tls | other | 6.0 | 2.6 |
| rapid-reset | falcon | recommended-mtls | attacked | 4.3 | 10.3 |
| rapid-reset | falcon | recommended-mtls | other | 4.4 | 3.2 |
| ping-flood | falcon | recommended-mtls | attacked | 4.8 | 3.8 |
| ping-flood | falcon | recommended-mtls | other | 4.7 | 3.7 |
| settings-flood | falcon | recommended-mtls | attacked | 4.2 | 8.2 |
| settings-flood | falcon | recommended-mtls | other | 5.0 | 4.0 |
| priority-flood | falcon | recommended-mtls | attacked | 4.6 | 2.8 |
| priority-flood | falcon | recommended-mtls | other | 4.4 | 4.0 |
| window-update-flood | falcon | recommended-mtls | attacked | 4.1 | 3.3 |
| window-update-flood | falcon | recommended-mtls | other | 3.8 | 4.5 |
| empty-data-flood | falcon | recommended-mtls | attacked | 3.7 | 3.2 |
| empty-data-flood | falcon | recommended-mtls | other | 4.6 | 3.4 |
| hpack-bomb | falcon | recommended-mtls | attacked | 4.0 | 8.0 |
| hpack-bomb | falcon | recommended-mtls | other | 4.6 | 3.2 |
| hpack-bomb-frame | falcon | recommended-mtls | attacked | 3.8 | 4.8 |
| hpack-bomb-frame | falcon | recommended-mtls | other | 4.1 | 2.9 |
| hpack-integer | falcon | recommended-mtls | attacked | 3.8 | 3.4 |
| hpack-integer | falcon | recommended-mtls | other | 4.2 | 3.4 |
| stalled-bodies | falcon | recommended-mtls | attacked | 4.9 | 24.4 (43 calls) |
| stalled-bodies | falcon | recommended-mtls | other | 4.7 | 3.3 |
| idle-sockets | falcon | recommended-mtls | attacked | 7.1 | 3.4 |
| idle-sockets | falcon | recommended-mtls | other | 8.6 | 3.2 |
| http1-head-flood | falcon | recommended-mtls | attacked | 4.6 | 7.5 |
| http1-head-flood | falcon | recommended-mtls | other | 5.4 | 3.2 |
