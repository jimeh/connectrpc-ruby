# Benchmark summary

- Label: phase1; machine: kvm-6vcpu Ryzen 5 5600GT; machine to itself (coordinator-confirmed: no other builds, tests or benchmarks)
- Revision: e25d7fb7800b3b69c7ce7d78436d7fb24ed53c60
- CPU: AMD Ryzen 5 5600GT with Radeon Graphics; 6 logical CPUs, 6 physical cores; SMT 0; governor unreadable
- Kernel 6.8.0-147-generic; memory 28738036 kB; load average at start 3.53 3.25 2.96
- Ruby 3.4.12, 4.0.9; YJIT off unless a group says otherwise; pinning client 1-2, server 3-4, driver 1-2
- Warm-up 5.0 s, window 10.0 s, drain 35.0 s; rounds 3 (primary 5); seed 1
- Supervisor: passed; 88 groups, 1272 runs across 2 Ruby version(s)
- RSS and VmHWM are kernel-reported (proc_pid_status(5) warns they can be inaccurate). Results describe a Ruby variant paired with the fixed Go peer, on this machine only.

## Primary comparisons

This run made 28 primary comparison(s) across 2 Ruby version(s) (3.4.12: 14; 4.0.9: 14); phase 1 plans 28 across both Rubies. Each Ruby's section lists its own; results from different Rubies never merge.

## Ruby 3.4.12

### Primary comparisons on Ruby 3.4.12

14 primary comparison(s) on this Ruby. A difference is reported only when the two variants' ranges across rounds do not overlap. Range overlap is a descriptive rule, not a significance test. No comparison claims anything below 3 rounds, and a primary comparison below 5 rounds is exploratory, with no finding.

| Group | Metric | A | B | Verdict |
| --- | --- | --- | --- | --- |
| warm-connect-1k-c1 | throughput | hyper-pooled 2973 calls/s [2958-3013] (n=5) | threaded 1186 calls/s [1066-1199] (n=5) | ranges do not overlap: hyper-pooled higher by 150.6% (medians) |
| warm-connect-1k-c1 | throughput | hyper-pooled+tls 2850 calls/s [2738-2898] (n=5) | threaded+tls 1115 calls/s [1104-1116] (n=5) | ranges do not overlap: hyper-pooled+tls higher by 155.7% (medians) |
| warm-connect-1k-c8 | throughput | hyper-pooled 7069 calls/s [6562-7219] (n=5) | threaded 1415 calls/s [1166-1470] (n=5) | ranges do not overlap: hyper-pooled higher by 399.6% (medians) |
| warm-connect-1k-c8 | throughput | hyper-pooled+tls 7041 calls/s [6516-7121] (n=5) | threaded+tls 1342 calls/s [1280-1383] (n=5) | ranges do not overlap: hyper-pooled+tls higher by 424.6% (medians) |
| warm-connect-1k-c64 | throughput | hyper-pooled 7246 calls/s [7149-7327] (n=5) | threaded 1387 calls/s [1372-1412] (n=5) | ranges do not overlap: hyper-pooled higher by 422.4% (medians) |
| warm-connect-1k-c64 | throughput | hyper-pooled+tls 7259 calls/s [6842-7318] (n=5) | threaded+tls 1303 calls/s [1283-1312] (n=5) | ranges do not overlap: hyper-pooled+tls higher by 456.9% (medians) |
| warm-grpc-1k-c1 | throughput | hyper-pooled 2495 calls/s [2482-2526] (n=5) | threaded 479 calls/s [475-482] (n=5) | ranges do not overlap: hyper-pooled higher by 421.2% (medians) |
| warm-grpc-1k-c1 | throughput | hyper-pooled+tls 2424 calls/s [2348-2448] (n=5) | threaded+tls 452 calls/s [441-459] (n=5) | ranges do not overlap: hyper-pooled+tls higher by 436.7% (medians) |
| warm-grpc-1k-c8 | throughput | hyper-pooled 3526 calls/s [3470-3550] (n=5) | threaded 604 calls/s [591-615] (n=5) | ranges do not overlap: hyper-pooled higher by 483.4% (medians) |
| warm-grpc-1k-c8 | throughput | hyper-pooled+tls 3552 calls/s [3435-3607] (n=5) | threaded+tls 581 calls/s [567-593] (n=5) | ranges do not overlap: hyper-pooled+tls higher by 511.7% (medians) |
| warm-grpc-1k-c64 | throughput | hyper-pooled 3419 calls/s [3286-3456] (n=5) | threaded 660 calls/s [646-684] (n=5) | ranges do not overlap: hyper-pooled higher by 418.1% (medians) |
| warm-grpc-1k-c64 | throughput | hyper-pooled+tls 3460 calls/s [3419-3517] (n=5) | threaded+tls 633 calls/s [632-655] (n=5) | ranges do not overlap: hyper-pooled+tls higher by 446.7% (medians) |
| falcon-h1-16b-c1 | server CPU per 1,000 calls | falcon-native 0.4177 CPU s/1000 calls [0.4158-0.4224] (n=5) | falcon-native-no-watcher 0.3935 CPU s/1000 calls [0.3873-0.4003] (n=5) | ranges do not overlap: falcon-native higher by 6.1% (medians) |
| falcon-h1-16b-c8 | server CPU per 1,000 calls | falcon-native 0.3304 CPU s/1000 calls [0.3266-0.3375] (n=5) | falcon-native-no-watcher 0.3129 CPU s/1000 calls [0.3097-0.3180] (n=5) | ranges do not overlap: falcon-native higher by 5.6% (medians) |

### Results

Medians across rounds with [minimum-maximum]. p99 needs at least 1000 calls in a run and p99.9 at least 10000; max is each run's slowest call. CPU-contention groups show p50 only and no maximum, CPU, GC or allocation figures. Throughput and latency count the nominal window; CPU, GC and allocations per call count each side's resource interval (see Resource intervals).

#### warm-connect-16b-c1 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | CPU per 1,000 calls | Allocations per call | Peak sampled RSS | VmHWM | Checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| threaded | 3/3 | 11794 [10714-12029] (n=3) | 1179/s [1071-1203] (n=3) | 786.4 us [778.2-798.7] (n=3) | 991.2 us [958.5-1130.5] (n=3) | 1687.6 us [1638.4-3211.3] (n=3) | 3751.9 us [3080.2-5996.5] (n=3) | 8336.2 us [5325.7-15841.8] (n=3) | 0.8103 s [0.7975-0.8330] (n=3) | 574.2 [574.1-574.2] (n=3) | 47216 kB [47160-47348] (n=3) | 47524 kB [47384-47656] (n=3) (window) | 115 ns [113-128] (n=3) per call |
| hyper-pooled | 3/3 | 30885 [29830-31013] (n=3) | 3088/s [2983-3101] (n=3) | 307.2 us [305.2-311.3] (n=3) | 364.5 us [360.4-370.7] (n=3) | 729.1 us [659.5-880.6] (n=3) | 1490.9 us [1335.3-2555.9] (n=3) | 5899.2 us [5505.6-29969.1] (n=3) | 0.2531 s [0.2527-0.2569] (n=3) | 151.0 [151.0-151.0] (n=3) | 40272 kB [40272-40276] (n=3) | 40456 kB [40452-40456] (n=3) (window) | 114 ns [113-114] (n=3) per call |

Note: hyper's native (Rust) memory appears only in RSS; GC and allocation counters do not see it.
Note: closed-loop throughput counts calls completed inside the window.

Order by round: 1: threaded, hyper-pooled, go:h2-plain-pooled; 2: hyper-pooled, go:h2-plain-pooled, threaded; 3: go:h2-plain-pooled, threaded, hyper-pooled

#### warm-connect-16b-c8 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | CPU per 1,000 calls | Allocations per call | Peak sampled RSS | VmHWM | Checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| threaded | 3/3 | 14668 [14662-14702] (n=3) | 1467/s [1466-1470] (n=3) | 5275.6 us [5242.9-5275.6] (n=3) | 6324.2 us [6291.5-6422.5] (n=3) | 8912.9 us [8585.2-8978.4] (n=3) | 11993.1 us [11010.0-12058.6] (n=3) | 17330.4 us [13411.8-17521.2] (n=3) | 0.6847 s [0.6842-0.6855] (n=3) | 562.7 [562.6-563.1] (n=3) | 48212 kB [48100-48264] (n=3) | 48484 kB [48412-48516] (n=3) (window) | 113 ns [113-116] (n=3) per call |
| hyper-pooled | 3/3 | 74096 [67745-77060] (n=3) | 7410/s [6774-7706] (n=3) | 1015.8 us [978.9-1065.0] (n=3) | 1441.8 us [1384.4-1646.6] (n=3) | 2015.2 us [1908.7-2998.3] (n=3) | 3620.9 us [3178.5-5374.0] (n=3) | 7022.7 us [6827.0-30570.6] (n=3) | 0.2084 s [0.2012-0.2105] (n=3) | 151.0 [151.0-151.0] (n=3) | 45284 kB [44828-45368] (n=3) | 45532 kB [45144-45712] (n=3) (window) | 116 ns [114-121] (n=3) per call |

Note: hyper's native (Rust) memory appears only in RSS; GC and allocation counters do not see it.
Note: closed-loop throughput counts calls completed inside the window.

Order by round: 1: threaded, hyper-pooled, go:h2-plain-pooled; 2: hyper-pooled, go:h2-plain-pooled, threaded; 3: go:h2-plain-pooled, threaded, hyper-pooled

#### warm-connect-16b-c64 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | CPU per 1,000 calls | Allocations per call | Peak sampled RSS | VmHWM | Checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| threaded | 3/3 | 13541 [12721-14212] (n=3) | 1354/s [1272-1421] (n=3) | 46661.6 us [44040.2-48496.6] (n=3) | 52166.7 us [49283.1-57147.4] (n=3) | 60817.4 us [60555.3-88080.4] (n=3) | 88080.4 us [81788.9-110100.5] (n=3) | 93428.1 us [92940.6-120699.4] (n=3) | 0.7318 s [0.6992-0.7552] (n=3) | 565.5 [565.4-566.6] (n=3) | 56200 kB [55992-57688] (n=3) | 56160 kB [55904-57584] (n=3) (window) | 127 ns [114-136] (n=3) per call |
| hyper-pooled | 3/3 | 75676 [74514-76059] (n=3) | 7568/s [7451-7606] (n=3) | 8126.5 us [8093.7-8257.5] (n=3) | 9895.9 us [9895.9-10092.5] (n=3) | 13172.7 us [12386.3-14352.4] (n=3) | 22675.5 us [14417.9-24510.5] (n=3) | 28693.3 us [17196.1-30231.5] (n=3) | 0.2035 s [0.2031-0.2043] (n=3) | 151.0 [151.0-151.0] (n=3) | 53144 kB [52752-53216] (n=3) | 53124 kB [52748-53264] (n=3) (window) | 114 ns [114-116] (n=3) per call |

Note: hyper's native (Rust) memory appears only in RSS; GC and allocation counters do not see it.
Note: closed-loop throughput counts calls completed inside the window.

Order by round: 1: go:h2-plain-pooled, threaded, hyper-pooled; 2: hyper-pooled, go:h2-plain-pooled, threaded; 3: threaded, hyper-pooled, go:h2-plain-pooled

#### warm-connect-1k-c1 (passed, 5 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | CPU per 1,000 calls | Allocations per call | Peak sampled RSS | VmHWM | Checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| hyper-pooled+tls | 5/5 | 28504 [27384-28981] (n=5) | 2850/s [2738-2898] (n=5) | 329.7 us [325.6-333.8] (n=5) | 393.2 us [387.1-421.9] (n=5) | 823.3 us [749.6-1007.6] (n=5) | 1769.5 us [1392.6-2687.0] (n=5) | 5222.8 us [4245.3-21887.0] (n=5) | 0.2754 s [0.2707-0.2794] (n=5) | 151.0 [151.0-151.0] (n=5) | 42964 kB [42784-43000] (n=5) | 43144 kB [42900-43184] (n=5) (window) | 129 ns [123-151] (n=5) per call |
| threaded | 5/5 | 11864 [10656-11991] (n=5) | 1186/s [1066-1199] (n=5) | 782.3 us [778.2-798.7] (n=5) | 978.9 us [974.8-1081.3] (n=5) | 1654.8 us [1638.4-2801.7] (n=5) | 3178.5 us [3096.6-19267.6] (n=5) | 5996.9 us [5498.4-46588.7] (n=5) | 0.8093 s [0.8013-0.8336] (n=5) | 576.6 [576.5-576.6] (n=5) | 48464 kB [48008-48832] (n=5) | 48636 kB [48188-48944] (n=5) (window) | 127 ns [123-153] (n=5) per call |
| hyper-pooled | 5/5 | 29728 [29576-30131] (n=5) | 2973/s [2958-3013] (n=5) | 317.4 us [313.3-319.5] (n=5) | 376.8 us [370.7-380.9] (n=5) | 761.9 us [696.3-819.2] (n=5) | 1613.8 us [1261.6-2211.8] (n=5) | 5630.8 us [4850.0-40669.3] (n=5) | 0.2578 s [0.2566-0.2605] (n=5) | 151.0 [151.0-151.0] (n=5) | 40960 kB [40696-41120] (n=5) | 41076 kB [40812-41236] (n=5) (window) | 127 ns [125-141] (n=5) per call |
| threaded+tls | 5/5 | 11147 [11039-11159] (n=5) | 1115/s [1104-1116] (n=5) | 843.8 us [831.5-847.9] (n=5) | 1040.4 us [1036.3-1048.6] (n=5) | 1720.3 us [1671.2-1744.9] (n=5) | 3489.8 us [3145.7-3702.8] (n=5) | 6307.7 us [5366.2-7060.4] (n=5) | 0.8639 s [0.8564-0.8697] (n=5) | 593.4 [593.4-593.5] (n=5) | 48740 kB [48540-49444] (n=5) | 48848 kB [48528-49552] (n=5) (window) | 126 ns [123-144] (n=5) per call |

Note: hyper's native (Rust) memory appears only in RSS; GC and allocation counters do not see it.
Note: closed-loop throughput counts calls completed inside the window.

Order by round: 1: hyper-pooled+tls, threaded, hyper-pooled, go:h2-tls-pooled, go:h2-plain-pooled, threaded+tls; 2: go:h2-plain-pooled, threaded+tls, hyper-pooled+tls, threaded, go:h2-tls-pooled, hyper-pooled; 3: hyper-pooled, go:h2-tls-pooled, threaded+tls, go:h2-plain-pooled, hyper-pooled+tls, threaded; 4: go:h2-tls-pooled, hyper-pooled, go:h2-plain-pooled, threaded+tls, threaded, hyper-pooled+tls; 5: threaded, hyper-pooled+tls, go:h2-tls-pooled, hyper-pooled, threaded+tls, go:h2-plain-pooled

#### warm-connect-1k-c8 (passed, 5 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | CPU per 1,000 calls | Allocations per call | Peak sampled RSS | VmHWM | Checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| hyper-pooled | 5/5 | 70687 [65622-72194] (n=5) | 7069/s [6562-7219] (n=5) | 1065.0 us [1040.4-1097.7] (n=5) | 1499.1 us [1474.6-1687.6] (n=5) | 2146.3 us [2113.5-2932.7] (n=5) | 3801.1 us [3538.9-5341.2] (n=5) | 8968.0 us [5870.8-26118.3] (n=5) | 0.2174 s [0.2145-0.2209] (n=5) | 151.0 [151.0-151.0] (n=5) | 45352 kB [44676-45572] (n=5) | 45560 kB [44908-46480] (n=5) (window) | 125 ns [123-139] (n=5) per call |
| hyper-pooled+tls | 5/5 | 70408 [65158-71213] (n=5) | 7041/s [6516-7121] (n=5) | 1065.0 us [1056.8-1097.7] (n=5) | 1523.7 us [1507.3-1687.6] (n=5) | 2228.2 us [2113.5-3293.2] (n=5) | 4063.2 us [3686.4-9764.9] (n=5) | 9757.3 us [6116.2-21340.7] (n=5) | 0.2220 s [0.2213-0.2239] (n=5) | 151.0 [151.0-151.0] (n=5) | 47232 kB [47052-47516] (n=5) | 48136 kB [47200-48520] (n=5) (window) | 124 ns [122-129] (n=5) per call |
| threaded | 5/5 | 14150 [11662-14699] (n=5) | 1415/s [1166-1470] (n=5) | 5439.5 us [5275.6-6291.5] (n=5) | 6488.1 us [6258.7-9240.6] (n=5) | 9109.5 us [8454.1-15663.1] (n=5) | 18612.2 us [10551.3-26738.7] (n=5) | 28082.4 us [13429.1-53560.2] (n=5) | 0.7054 s [0.6852-0.7889] (n=5) | 565.4 [564.3-565.5] (n=5) | 48128 kB [47764-48468] (n=5) | 48272 kB [47780-48512] (n=5) (window) | 125 ns [124-137] (n=5) per call |
| threaded+tls | 5/5 | 13421 [12795-13833] (n=5) | 1342/s [1280-1383] (n=5) | 5767.2 us [5570.6-5996.5] (n=5) | 6848.5 us [6651.9-7405.6] (n=5) | 9306.1 us [8519.7-11730.9] (n=5) | 12714.0 us [11075.6-22806.5] (n=5) | 19041.9 us [15207.8-35845.8] (n=5) | 0.7499 s [0.7264-0.7765] (n=5) | 575.9 [575.5-576.1] (n=5) | 50176 kB [49776-53568] (n=5) | 50276 kB [49840-53680] (n=5) (window) | 125 ns [123-132] (n=5) per call |

Note: hyper's native (Rust) memory appears only in RSS; GC and allocation counters do not see it.
Note: closed-loop throughput counts calls completed inside the window.

Order by round: 1: go:h2-tls-pooled, go:h2-plain-pooled, hyper-pooled, hyper-pooled+tls, threaded, threaded+tls; 2: threaded+tls, hyper-pooled+tls, go:h2-plain-pooled, hyper-pooled, go:h2-tls-pooled, threaded; 3: hyper-pooled+tls, go:h2-tls-pooled, threaded, threaded+tls, go:h2-plain-pooled, hyper-pooled; 4: go:h2-plain-pooled, threaded, threaded+tls, go:h2-tls-pooled, hyper-pooled, hyper-pooled+tls; 5: threaded, hyper-pooled, hyper-pooled+tls, go:h2-plain-pooled, threaded+tls, go:h2-tls-pooled

#### warm-connect-1k-c64 (passed, 5 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | CPU per 1,000 calls | Allocations per call | Peak sampled RSS | VmHWM | Checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| threaded | 5/5 | 13871 [13715-14118] (n=5) | 1387/s [1372-1412] (n=5) | 45875.2 us [45088.8-45875.2] (n=5) | 49283.1 us [49020.9-52690.9] (n=5) | 58196.0 us [52166.7-65798.1] (n=5) | 78643.2 us [54001.7-94896.1] (n=5) | 88263.5 us [86875.1-99465.3] (n=5) | 0.7266 s [0.7164-0.7281] (n=5) | 570.7 [568.6-571.9] (n=5) | 59220 kB [58456-61052] (n=5) | 59104 kB [58280-60900] (n=5) (window) | 125 ns [125-131] (n=5) per call |
| hyper-pooled+tls | 5/5 | 72589 [68423-73180] (n=5) | 7259/s [6842-7318] (n=5) | 8585.2 us [8519.7-8781.8] (n=5) | 10223.6 us [10027.0-11665.4] (n=5) | 12845.1 us [12779.5-17301.5] (n=5) | 14680.1 us [14352.4-28966.9] (n=5) | 23893.5 us [16813.0-60892.4] (n=5) | 0.2192 s [0.2180-0.2263] (n=5) | 151.0 [151.0-151.0] (n=5) | 56620 kB [55568-57820] (n=5) | 57224 kB [55428-57612] (n=5) (window) | 125 ns [122-164] (n=5) per call |
| threaded+tls | 5/5 | 13034 [12828-13119] (n=5) | 1303/s [1283-1312] (n=5) | 49020.9 us [48234.5-49283.1] (n=5) | 52953.1 us [52690.9-53215.2] (n=5) | 58196.0 us [56885.2-62914.6] (n=5) | 86507.5 us [60293.1-99614.7] (n=5) | 95393.2 us [90763.3-104414.5] (n=5) | 0.7753 s [0.7644-0.7788] (n=5) | 581.0 [578.7-581.4] (n=5) | 62684 kB [61684-63640] (n=5) | 62780 kB [61536-63680] (n=5) (window) | 131 ns [123-132] (n=5) per call |
| hyper-pooled | 5/5 | 72465 [71489-73273] (n=5) | 7246/s [7149-7327] (n=5) | 8585.2 us [8454.1-8716.3] (n=5) | 10223.6 us [10092.5-10354.7] (n=5) | 12648.4 us [12189.7-12976.1] (n=5) | 15269.9 us [13500.4-19267.6] (n=5) | 17486.9 us [16885.2-27289.7] (n=5) | 0.2139 s [0.2109-0.2160] (n=5) | 151.0 [151.0-151.0] (n=5) | 54488 kB [54340-55024] (n=5) | 54800 kB [54792-55048] (n=5) (window) | 138 ns [122-148] (n=5) per call |

Note: hyper's native (Rust) memory appears only in RSS; GC and allocation counters do not see it.
Note: closed-loop throughput counts calls completed inside the window.

Order by round: 1: threaded, hyper-pooled+tls, threaded+tls, go:h2-plain-pooled, hyper-pooled, go:h2-tls-pooled; 2: hyper-pooled, threaded+tls, go:h2-tls-pooled, hyper-pooled+tls, go:h2-plain-pooled, threaded; 3: hyper-pooled+tls, threaded, hyper-pooled, go:h2-tls-pooled, threaded+tls, go:h2-plain-pooled; 4: go:h2-plain-pooled, go:h2-tls-pooled, threaded, threaded+tls, hyper-pooled+tls, hyper-pooled; 5: go:h2-tls-pooled, go:h2-plain-pooled, hyper-pooled+tls, hyper-pooled, threaded, threaded+tls

#### warm-connect-64k-c1 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | CPU per 1,000 calls | Allocations per call | Peak sampled RSS | VmHWM | Checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| hyper-pooled | 3/3 | 20098 [20035-20175] (n=3) | 2010/s [2004-2018] (n=3) | 464.9 us [460.8-466.9] (n=3) | 589.8 us [585.7-598.0] (n=3) | 1114.1 us [1073.2-1138.7] (n=3) | 2244.6 us [1867.8-2572.3] (n=3) | 3952.1 us [3641.0-9146.6] (n=3) | 0.4280 s [0.4278-0.4330] (n=3) | 142.1 [142.0-142.1] (n=3) | 92884 kB [91968-93800] (n=3) | 92704 kB [92108-93468] (n=3) (window) | 1070 ns [1065-1080] (n=3) per call |
| threaded | 3/3 | 9475 [9429-9567] (n=3) | 948/s [943-957] (n=3) | 983.0 us [970.8-987.1] (n=3) | 1261.6 us [1245.2-1261.6] (n=3) | 2007.0 us [1949.7-2031.6] (n=3) | - | 6220.1 us [5401.5-6880.3] (n=3) | 1.0043 s [0.9960-1.0074] (n=3) | 630.8 [630.6-630.8] (n=3) | 102552 kB [101612-105372] (n=3) | 102384 kB [101632-105956] (n=3) (window) | 1074 ns [1063-1090] (n=3) per call |

Note: hyper's native (Rust) memory appears only in RSS; GC and allocation counters do not see it.
Note: closed-loop throughput counts calls completed inside the window.

Order by round: 1: hyper-pooled, threaded, go:h2-plain-pooled; 2: go:h2-plain-pooled, hyper-pooled, threaded; 3: threaded, go:h2-plain-pooled, hyper-pooled

#### warm-connect-64k-c8 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | CPU per 1,000 calls | Allocations per call | Peak sampled RSS | VmHWM | Checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| hyper-pooled | 3/3 | 46748 [46688-46844] (n=3) | 4675/s [4669-4684] (n=3) | 1605.6 us [1597.4-1613.8] (n=3) | 2326.5 us [2293.8-2342.9] (n=3) | 3276.8 us [3260.4-3457.0] (n=3) | 5111.8 us [4423.7-5406.7] (n=3) | 9174.2 us [6522.2-9623.3] (n=3) | 0.3456 s [0.3427-0.3466] (n=3) | 142.0 [142.0-142.0] (n=3) | 106744 kB [105852-107316] (n=3) | 107248 kB [106948-107684] (n=3) (window) | 1074 ns [1061-1125] (n=3) per call |
| threaded | 3/3 | 10984 [10905-11035] (n=3) | 1098/s [1090-1104] (n=3) | 7077.9 us [7012.4-7110.7] (n=3) | 8355.8 us [8290.3-8454.1] (n=3) | 11337.7 us [10616.8-11468.8] (n=3) | 13369.3 us [13238.3-13893.6] (n=3) | 15998.4 us [15192.7-16403.5] (n=3) | 0.9161 s [0.9099-0.9218] (n=3) | 629.0 [628.9-629.0] (n=3) | 121596 kB [120644-122544] (n=3) | 122396 kB [120992-122528] (n=3) (window) | 1076 ns [1072-1080] (n=3) per call |

Note: hyper's native (Rust) memory appears only in RSS; GC and allocation counters do not see it.
Note: closed-loop throughput counts calls completed inside the window.

Order by round: 1: go:h2-plain-pooled, hyper-pooled, threaded; 2: hyper-pooled, threaded, go:h2-plain-pooled; 3: threaded, go:h2-plain-pooled, hyper-pooled

#### warm-connect-64k-c64 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | CPU per 1,000 calls | Allocations per call | Peak sampled RSS | VmHWM | Checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| threaded | 3/3 | 10853 [10724-11201] (n=3) | 1085/s [1072-1120] (n=3) | 58458.1 us [56885.2-59244.5] (n=3) | 62128.1 us [60031.0-63176.7] (n=3) | 69206.0 us [66584.6-74448.9] (n=3) | 104333.3 us [102236.2-109051.9] (n=3) | 108719.6 us [104481.0-131586.9] (n=3) | 0.9208 s [0.9007-0.9365] (n=3) | 635.1 [633.9-635.3] (n=3) | 180496 kB [179672-180528] (n=3) | 181292 kB [180688-181508] (n=3) (window) | 1064 ns [1060-1073] (n=3) per call |
| hyper-pooled | 3/3 | 44274 [44005-44298] (n=3) | 4427/s [4400-4430] (n=3) | 14286.8 us [14286.8-14352.4] (n=3) | 15925.2 us [15794.2-15990.8] (n=3) | 19660.8 us [19398.7-21102.6] (n=3) | 29098.0 us [25559.0-29491.2] (n=3) | 32123.2 us [31855.4-32403.9] (n=3) | 0.3671 s [0.3666-0.3694] (n=3) | 141.9 [141.9-142.0] (n=3) | 161572 kB [161308-162844] (n=3) | 162672 kB [161532-163428] (n=3) (window) | 1057 ns [1055-1077] (n=3) per call |

Note: hyper's native (Rust) memory appears only in RSS; GC and allocation counters do not see it.
Note: closed-loop throughput counts calls completed inside the window.

Order by round: 1: threaded, go:h2-plain-pooled, hyper-pooled; 2: hyper-pooled, threaded, go:h2-plain-pooled; 3: go:h2-plain-pooled, hyper-pooled, threaded

#### warm-connect-1m-c1 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | CPU per 1,000 calls | Allocations per call | Peak sampled RSS | VmHWM | Checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| threaded | 3/3 | 1855 [1807-1907] (n=3) | 186/s [181-191] (n=3) | 4685.8 us [4620.3-4718.6] (n=3) | 8224.8 us [7733.2-8912.9] (n=3) | 11272.2 us [11010.0-11796.5] (n=3) | - | 14035.2 us [13395.7-15385.8] (n=3) | 4.8244 s [4.7195-4.9857] (n=3) | 1505.8 [1505.4-1506.1] (n=3) | 159628 kB [153368-162788] (n=3) | 160460 kB [153280-164328] (n=3) (window) | 17731 ns [17522-17872] (n=3) per call |
| hyper-pooled | 3/3 | 3340 [3328-3407] (n=3) | 334/s [333-341] (n=3) | 2883.6 us [2785.3-2883.6] (n=3) | 3588.1 us [3506.2-3604.5] (n=3) | 4489.2 us [4423.7-4554.8] (n=3) | - | 11629.3 us [6844.8-15638.6] (n=3) | 2.4843 s [2.4178-2.5080] (n=3) | 142.3 [142.3-142.3] (n=3) | 124056 kB [109812-125068] (n=3) | 124120 kB [109876-125128] (n=3) (window) | 17645 ns [17443-17953] (n=3) per call |

Note: hyper's native (Rust) memory appears only in RSS; GC and allocation counters do not see it.
Note: closed-loop throughput counts calls completed inside the window.

Order by round: 1: go:h2-plain-pooled, threaded, hyper-pooled; 2: hyper-pooled, go:h2-plain-pooled, threaded; 3: threaded, hyper-pooled, go:h2-plain-pooled

#### warm-connect-1m-c8 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | CPU per 1,000 calls | Allocations per call | Peak sampled RSS | VmHWM | Checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| threaded | 3/3 | 2189 [2171-2225] (n=3) | 219/s [217-222] (n=3) | 35389.4 us [35127.3-35913.7] (n=3) | 53739.5 us [52953.1-54788.1] (n=3) | 63438.8 us [60293.1-63963.1] (n=3) | - | 71303.2 us [64364.9-81976.1] (n=3) | 4.5695 s [4.5002-4.6135] (n=3) | 1490.6 [1488.4-1491.1] (n=3) | 283128 kB [282948-294744] (n=3) | 291076 kB [284184-294936] (n=3) (window) | 17796 ns [17773-18490] (n=3) per call |
| hyper-pooled | 3/3 | 5471 [5242-5543] (n=3) | 547/s [524-554] (n=3) | 13959.2 us [13828.1-14745.6] (n=3) | 18743.3 us [18087.9-19005.4] (n=3) | 23986.2 us [23986.2-26476.5] (n=3) | - | 38216.4 us [36712.3-49992.5] (n=3) | 2.9974 s [2.9770-3.1533] (n=3) | 142.2 [142.2-142.3] (n=3) | 214608 kB [207820-214736] (n=3) | 217748 kB [208928-221664] (n=3) (window) | 17794 ns [17732-19021] (n=3) per call |

Note: hyper's native (Rust) memory appears only in RSS; GC and allocation counters do not see it.
Note: closed-loop throughput counts calls completed inside the window.

Order by round: 1: go:h2-plain-pooled, threaded, hyper-pooled; 2: hyper-pooled, go:h2-plain-pooled, threaded; 3: threaded, hyper-pooled, go:h2-plain-pooled

#### warm-grpc-16b-c1 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | CPU per 1,000 calls | Allocations per call | Peak sampled RSS | VmHWM | Checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| threaded | 3/3 | 4824 [4821-4910] (n=3) | 482/s [482-491] (n=3) | 1966.1 us [1949.7-1974.3] (n=3) | 2424.8 us [2392.1-2441.2] (n=3) | 3227.6 us [3129.3-3244.0] (n=3) | - | 7540.7 us [7384.5-8770.9] (n=3) | 2.1188 s [2.0890-2.1194] (n=3) | 1317.7 [1317.3-1317.7] (n=3) | 47052 kB [46980-47128] (n=3) | 47176 kB [47108-47272] (n=3) (window) | 115 ns [113-118] (n=3) per call |
| hyper-pooled | 3/3 | 25611 [25318-26200] (n=3) | 2561/s [2532-2620] (n=3) | 364.5 us [358.4-368.6] (n=3) | 458.8 us [446.5-460.8] (n=3) | 1081.3 us [1024.0-1105.9] (n=3) | 1728.5 us [1564.7-2490.4] (n=3) | 5993.9 us [5467.6-6067.7] (n=3) | 0.4051 s [0.3959-0.4055] (n=3) | 207.0 [207.0-207.0] (n=3) | 40944 kB [40892-41004] (n=3) | 41100 kB [41060-41112] (n=3) (window) | 141 ns [114-151] (n=3) per call |

Note: hyper's native (Rust) memory appears only in RSS; GC and allocation counters do not see it.
Note: closed-loop throughput counts calls completed inside the window.

Order by round: 1: threaded, hyper-pooled, go:h2-plain-pooled; 2: go:h2-plain-pooled, threaded, hyper-pooled; 3: hyper-pooled, go:h2-plain-pooled, threaded

#### warm-grpc-16b-c8 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | CPU per 1,000 calls | Allocations per call | Peak sampled RSS | VmHWM | Checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| hyper-pooled | 3/3 | 35569 [35319-35682] (n=3) | 3557/s [3532-3568] (n=3) | 2195.5 us [2195.5-2211.8] (n=3) | 2981.9 us [2965.5-2998.3] (n=3) | 3866.6 us [3850.2-3997.7] (n=3) | 5210.1 us [4849.7-7503.9] (n=3) | 8317.3 us [8203.3-11159.6] (n=3) | 0.4085 s [0.4082-0.4089] (n=3) | 207.0 [207.0-207.0] (n=3) | 43160 kB [42868-43200] (n=3) | 45312 kB [45096-45320] (n=3) (window) | 115 ns [114-117] (n=3) per call |
| threaded | 3/3 | 5983 [5949-6066] (n=3) | 598/s [595-607] (n=3) | 13238.3 us [13041.7-13303.8] (n=3) | 15007.7 us [14745.6-15007.7] (n=3) | 17563.6 us [17170.4-18874.4] (n=3) | - | 24681.0 us [22394.6-26181.4] (n=3) | 1.7134 s [1.6894-1.7161] (n=3) | 1223.6 [1223.2-1223.8] (n=3) | 47664 kB [47624-47732] (n=3) | 47904 kB [47796-47908] (n=3) (window) | 114 ns [114-134] (n=3) per call |

Note: hyper's native (Rust) memory appears only in RSS; GC and allocation counters do not see it.
Note: closed-loop throughput counts calls completed inside the window.

Order by round: 1: hyper-pooled, threaded, go:h2-plain-pooled; 2: threaded, go:h2-plain-pooled, hyper-pooled; 3: go:h2-plain-pooled, hyper-pooled, threaded

#### warm-grpc-16b-c64 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | CPU per 1,000 calls | Allocations per call | Peak sampled RSS | VmHWM | Checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| threaded | 3/3 | 6826 [6732-6836] (n=3) | 683/s [673-684] (n=3) | 92799.0 us [92799.0-93847.6] (n=3) | 103809.0 us [101711.9-103809.0] (n=3) | 117440.5 us [113246.2-123207.7] (n=3) | - | 136463.2 us [122385.3-138924.5] (n=3) | 1.5133 s [1.4993-1.5364] (n=3) | 1191.7 [1189.4-1197.1] (n=3) | 57996 kB [57812-58024] (n=3) | 58184 kB [57844-58224] (n=3) (window) | 117 ns [114-119] (n=3) per call |
| hyper-pooled | 3/3 | 35223 [34998-35312] (n=3) | 3522/s [3500-3531] (n=3) | 17956.9 us [17825.8-18087.9] (n=3) | 20709.4 us [20447.2-20840.4] (n=3) | 24248.3 us [23724.0-25690.1] (n=3) | 27263.0 us [26083.3-36175.9] (n=3) | 35662.4 us [27775.4-43979.0] (n=3) | 0.4191 s [0.4186-0.4261] (n=3) | 206.9 [206.8-206.9] (n=3) | 53076 kB [53072-53376] (n=3) | 54032 kB [53896-54272] (n=3) (window) | 114 ns [113-117] (n=3) per call |

Note: hyper's native (Rust) memory appears only in RSS; GC and allocation counters do not see it.
Note: closed-loop throughput counts calls completed inside the window.

Order by round: 1: go:h2-plain-pooled, threaded, hyper-pooled; 2: threaded, hyper-pooled, go:h2-plain-pooled; 3: hyper-pooled, go:h2-plain-pooled, threaded

#### warm-grpc-1k-c1 (passed, 5 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | CPU per 1,000 calls | Allocations per call | Peak sampled RSS | VmHWM | Checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| threaded | 5/5 | 4786 [4752-4825] (n=5) | 479/s [475-482] (n=5) | 1998.8 us [1982.5-2015.2] (n=5) | 2441.2 us [2424.8-2457.6] (n=5) | 3293.2 us [3260.4-3391.5] (n=5) | - | 7247.3 us [5716.1-12695.2] (n=5) | 2.1360 s [2.1197-2.1510] (n=5) | 1317.3 [1317.2-1317.6] (n=5) | 48792 kB [48584-50504] (n=5) | 49024 kB [48664-50672] (n=5) (window) | 125 ns [124-129] (n=5) per call |
| hyper-pooled | 5/5 | 24947 [24820-25261] (n=5) | 2495/s [2482-2526] (n=5) | 378.9 us [372.7-378.9] (n=5) | 469.0 us [460.8-471.0] (n=5) | 1105.9 us [1065.0-1122.3] (n=5) | 1876.0 us [1622.0-1941.5] (n=5) | 5367.8 us [4753.1-6005.8] (n=5) | 0.4182 s [0.4116-0.4188] (n=5) | 207.0 [207.0-207.0] (n=5) | 41508 kB [41460-41688] (n=5) | 41668 kB [41616-41848] (n=5) (window) | 127 ns [125-206] (n=5) per call |
| threaded+tls | 5/5 | 4517 [4413-4593] (n=5) | 452/s [441-459] (n=5) | 2113.5 us [2072.6-2179.1] (n=5) | 2588.7 us [2572.3-2670.6] (n=5) | 3506.2 us [3276.8-3702.8] (n=5) | - | 8238.1 us [6154.9-9314.2] (n=5) | 2.2530 s [2.2230-2.3184] (n=5) | 1346.9 [1346.7-1347.3] (n=5) | 49528 kB [48796-50216] (n=5) | 49804 kB [49108-50488] (n=5) (window) | 124 ns [124-126] (n=5) per call |
| hyper-pooled+tls | 5/5 | 24244 [23477-24483] (n=5) | 2424/s [2348-2448] (n=5) | 387.1 us [383.0-389.1] (n=5) | 481.3 us [473.1-499.7] (n=5) | 1138.7 us [1097.7-1212.4] (n=5) | 1884.2 us [1581.1-2965.5] (n=5) | 5845.4 us [4549.3-28402.5] (n=5) | 0.4276 s [0.4230-0.4309] (n=5) | 207.0 [207.0-207.0] (n=5) | 43704 kB [43552-43796] (n=5) | 43844 kB [43708-43888] (n=5) (window) | 124 ns [123-154] (n=5) per call |

Note: hyper's native (Rust) memory appears only in RSS; GC and allocation counters do not see it.
Note: closed-loop throughput counts calls completed inside the window.

Order by round: 1: threaded, hyper-pooled, threaded+tls, hyper-pooled+tls, go:h2-tls-pooled, go:h2-plain-pooled; 2: go:h2-tls-pooled, hyper-pooled+tls, hyper-pooled, threaded+tls, go:h2-plain-pooled, threaded; 3: go:h2-plain-pooled, threaded+tls, hyper-pooled+tls, hyper-pooled, threaded, go:h2-tls-pooled; 4: hyper-pooled+tls, threaded, go:h2-plain-pooled, go:h2-tls-pooled, threaded+tls, hyper-pooled; 5: hyper-pooled, go:h2-plain-pooled, go:h2-tls-pooled, threaded, hyper-pooled+tls, threaded+tls

#### warm-grpc-1k-c8 (passed, 5 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | CPU per 1,000 calls | Allocations per call | Peak sampled RSS | VmHWM | Checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| hyper-pooled | 5/5 | 35257 [34696-35497] (n=5) | 3526/s [3470-3550] (n=5) | 2211.8 us [2211.8-2244.6] (n=5) | 2998.3 us [2981.9-3080.2] (n=5) | 3932.2 us [3883.0-4030.5] (n=5) | 5505.0 us [5079.0-5636.1] (n=5) | 8671.6 us [7299.6-12315.5] (n=5) | 0.4103 s [0.4076-0.4174] (n=5) | 207.0 [207.0-207.0] (n=5) | 43748 kB [43456-43820] (n=5) | 45696 kB [43876-45972] (n=5) (window) | 125 ns [122-143] (n=5) per call |
| hyper-pooled+tls | 5/5 | 35519 [34351-36066] (n=5) | 3552/s [3435-3607] (n=5) | 2195.5 us [2179.1-2277.4] (n=5) | 3031.0 us [2981.9-3129.3] (n=5) | 4063.2 us [3833.9-4128.8] (n=5) | 5832.7 us [4816.9-6193.2] (n=5) | 9635.0 us [6746.2-11045.7] (n=5) | 0.4129 s [0.4079-0.4272] (n=5) | 207.0 [207.0-207.0] (n=5) | 45812 kB [45660-45968] (n=5) | 47932 kB [45796-48164] (n=5) (window) | 125 ns [122-128] (n=5) per call |
| threaded+tls | 5/5 | 5807 [5666-5933] (n=5) | 581/s [567-593] (n=5) | 13434.9 us [13238.3-13893.6] (n=5) | 15138.8 us [14942.2-15663.1] (n=5) | 18087.9 us [17563.6-19267.6] (n=5) | - | 24953.0 us [20140.0-143137.7] (n=5) | 1.7368 s [1.7165-1.7979] (n=5) | 1239.3 [1238.7-1239.5] (n=5) | 54204 kB [50396-55376] (n=5) | 54428 kB [50276-55468] (n=5) (window) | 125 ns [123-138] (n=5) per call |
| threaded | 5/5 | 6043 [5907-6148] (n=5) | 604/s [591-615] (n=5) | 13107.2 us [12845.1-13369.3] (n=5) | 14745.6 us [14549.0-15204.4] (n=5) | 17563.6 us [17039.4-18219.0] (n=5) | - | 23928.0 us [20747.8-65510.7] (n=5) | 1.6953 s [1.6635-1.7343] (n=5) | 1223.5 [1223.1-1223.7] (n=5) | 53744 kB [49916-54412] (n=5) | 53916 kB [50056-54656] (n=5) (window) | 126 ns [124-131] (n=5) per call |

Note: hyper's native (Rust) memory appears only in RSS; GC and allocation counters do not see it.
Note: closed-loop throughput counts calls completed inside the window.

Order by round: 1: hyper-pooled, hyper-pooled+tls, threaded+tls, threaded, go:h2-tls-pooled, go:h2-plain-pooled; 2: go:h2-plain-pooled, hyper-pooled, go:h2-tls-pooled, hyper-pooled+tls, threaded, threaded+tls; 3: hyper-pooled+tls, threaded, go:h2-plain-pooled, go:h2-tls-pooled, threaded+tls, hyper-pooled; 4: threaded+tls, go:h2-plain-pooled, threaded, hyper-pooled, hyper-pooled+tls, go:h2-tls-pooled; 5: threaded, go:h2-tls-pooled, hyper-pooled, threaded+tls, go:h2-plain-pooled, hyper-pooled+tls

#### warm-grpc-1k-c64 (passed, 5 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | CPU per 1,000 calls | Allocations per call | Peak sampled RSS | VmHWM | Checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| threaded | 5/5 | 6598 [6457-6838] (n=5) | 660/s [646-684] (n=5) | 95944.7 us [92274.7-97517.6] (n=5) | 104857.6 us [102236.2-109576.2] (n=5) | 115867.6 us [112197.6-150994.9] (n=5) | - | 124394.5 us [122503.7-236052.0] (n=5) | 1.5588 s [1.5085-1.5850] (n=5) | 1193.2 [1189.9-1194.7] (n=5) | 60924 kB [60328-61660] (n=5) | 61124 kB [60696-61916] (n=5) (window) | 125 ns [122-126] (n=5) per call |
| hyper-pooled+tls | 5/5 | 34595 [34190-35167] (n=5) | 3460/s [3419-3517] (n=5) | 18350.1 us [18087.9-18481.2] (n=5) | 21233.7 us [20709.4-21495.8] (n=5) | 24510.5 us [24117.2-25296.9] (n=5) | 32505.9 us [26345.5-48496.6] (n=5) | 37425.3 us [28418.9-59127.4] (n=5) | 0.4390 s [0.4314-0.4441] (n=5) | 206.8 [206.8-206.9] (n=5) | 56476 kB [56224-56848] (n=5) | 56324 kB [56080-57736] (n=5) (window) | 126 ns [122-133] (n=5) per call |
| hyper-pooled | 5/5 | 34186 [32857-34561] (n=5) | 3419/s [3286-3456] (n=5) | 18612.2 us [18219.0-19136.5] (n=5) | 21364.7 us [21364.7-22544.4] (n=5) | 25690.1 us [24248.3-26476.5] (n=5) | 29229.1 us [26738.7-39583.7] (n=5) | 37556.0 us [31065.4-45011.0] (n=5) | 0.4354 s [0.4265-0.4516] (n=5) | 206.9 [206.8-206.9] (n=5) | 54388 kB [54160-54604] (n=5) | 54284 kB [54020-54412] (n=5) (window) | 141 ns [122-147] (n=5) per call |
| threaded+tls | 5/5 | 6328 [6317-6547] (n=5) | 633/s [632-655] (n=5) | 100139.0 us [96993.3-101187.6] (n=5) | 110100.5 us [106954.8-111673.3] (n=5) | 122159.1 us [116916.2-126353.4] (n=5) | - | 133985.8 us [121974.7-135349.2] (n=5) | 1.6268 s [1.5709-1.6358] (n=5) | 1197.7 [1194.6-1201.6] (n=5) | 64052 kB [63084-64300] (n=5) | 64484 kB [63516-64708] (n=5) (window) | 125 ns [125-129] (n=5) per call |

Note: hyper's native (Rust) memory appears only in RSS; GC and allocation counters do not see it.
Note: closed-loop throughput counts calls completed inside the window.

Order by round: 1: threaded, hyper-pooled+tls, hyper-pooled, go:h2-tls-pooled, threaded+tls, go:h2-plain-pooled; 2: go:h2-tls-pooled, threaded, go:h2-plain-pooled, hyper-pooled+tls, hyper-pooled, threaded+tls; 3: threaded+tls, go:h2-plain-pooled, hyper-pooled+tls, hyper-pooled, go:h2-tls-pooled, threaded; 4: hyper-pooled, threaded+tls, threaded, go:h2-plain-pooled, hyper-pooled+tls, go:h2-tls-pooled; 5: go:h2-plain-pooled, hyper-pooled, go:h2-tls-pooled, threaded+tls, threaded, hyper-pooled+tls

#### warm-grpc-64k-c1 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | CPU per 1,000 calls | Allocations per call | Peak sampled RSS | VmHWM | Checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| hyper-pooled | 3/3 | 13233 [13058-13291] (n=3) | 1323/s [1306-1329] (n=3) | 708.6 us [708.6-725.0] (n=3) | 888.8 us [880.6-905.2] (n=3) | 1703.9 us [1703.9-1720.3] (n=3) | 3178.5 us [3080.2-3326.0] (n=3) | 5516.4 us [4433.0-5838.5] (n=3) | 0.8309 s [0.8237-0.8364] (n=3) | 230.1 [230.1-230.1] (n=3) | 87176 kB [87000-87300] (n=3) | 87288 kB [87112-87352] (n=3) (window) | 1080 ns [1058-1081] (n=3) per call |
| threaded | 3/3 | 2731 [2673-2782] (n=3) | 273/s [267-278] (n=3) | 3489.8 us [3457.0-3620.9] (n=3) | 4292.6 us [4161.5-4358.1] (n=3) | 5898.2 us [5734.4-5996.5] (n=3) | - | 10679.0 us [9853.7-11888.1] (n=3) | 3.7383 s [3.6683-3.8259] (n=3) | 2037.8 [2037.2-2037.9] (n=3) | 62684 kB [61380-62732] (n=3) | 62500 kB [61732-62992] (n=3) (window) | 1064 ns [1063-1071] (n=3) per call |

Note: hyper's native (Rust) memory appears only in RSS; GC and allocation counters do not see it.
Note: closed-loop throughput counts calls completed inside the window.

Order by round: 1: hyper-pooled, threaded, go:h2-plain-pooled; 2: threaded, go:h2-plain-pooled, hyper-pooled; 3: go:h2-plain-pooled, hyper-pooled, threaded

#### warm-grpc-64k-c8 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | CPU per 1,000 calls | Allocations per call | Peak sampled RSS | VmHWM | Checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| hyper-pooled | 3/3 | 18780 [18662-19160] (n=3) | 1878/s [1866-1916] (n=3) | 4177.9 us [4112.4-4177.9] (n=3) | 5570.6 us [5537.8-5603.3] (n=3) | 7241.7 us [7012.4-7569.4] (n=3) | 9830.4 us [9044.0-10813.4] (n=3) | 11496.0 us [11210.0-14535.2] (n=3) | 0.8046 s [0.7753-0.8048] (n=3) | 230.5 [230.2-231.0] (n=3) | 95892 kB [95876-96364] (n=3) | 96936 kB [96116-96952] (n=3) (window) | 1059 ns [1056-1066] (n=3) per call |
| threaded | 3/3 | 3465 [3448-3498] (n=3) | 346/s [345-350] (n=3) | 22806.5 us [22675.5-22937.6] (n=3) | 25296.9 us [25165.8-25821.2] (n=3) | 29098.0 us [28966.9-29491.2] (n=3) | - | 43075.1 us [32503.3-62270.8] (n=3) | 2.9446 s [2.9165-2.9719] (n=3) | 1839.4 [1837.3-1840.4] (n=3) | 84664 kB [84000-85020] (n=3) | 84796 kB [84172-85012] (n=3) (window) | 1068 ns [1066-1074] (n=3) per call |

Note: hyper's native (Rust) memory appears only in RSS; GC and allocation counters do not see it.
Note: closed-loop throughput counts calls completed inside the window.

Order by round: 1: hyper-pooled, threaded, go:h2-plain-pooled; 2: go:h2-plain-pooled, hyper-pooled, threaded; 3: threaded, go:h2-plain-pooled, hyper-pooled

#### warm-grpc-64k-c64 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | CPU per 1,000 calls | Allocations per call | Peak sampled RSS | VmHWM | Checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| hyper-pooled | 3/3 | 17110 [16423-17456] (n=3) | 1711/s [1642-1746] (n=3) | 36962.3 us [36175.9-38535.2] (n=3) | 44826.6 us [43253.8-46399.5] (n=3) | 52690.9 us [50331.6-56098.8] (n=3) | 60817.4 us [56361.0-66584.6] (n=3) | 70245.4 us [60478.3-75231.0] (n=3) | 0.9136 s [0.8993-0.9566] (n=3) | 231.8 [231.7-232.5] (n=3) | 177720 kB [175908-178292] (n=3) | 178232 kB [175892-178328] (n=3) (window) | 1063 ns [1059-1068] (n=3) per call |
| threaded | 3/3 | 3775 [3769-3811] (n=3) | 378/s [377-381] (n=3) | 168820.7 us [165675.0-169869.3] (n=3) | 183500.8 us [182452.2-184549.4] (n=3) | 193986.6 us [192938.0-197132.3] (n=3) | - | 204939.6 us [203120.4-209578.4] (n=3) | 2.7257 s [2.7020-2.7269] (n=3) | 1778.3 [1777.0-1781.6] (n=3) | 141644 kB [138364-142912] (n=3) | 142016 kB [138496-143152] (n=3) (window) | 1067 ns [1065-1129] (n=3) per call |

Note: hyper's native (Rust) memory appears only in RSS; GC and allocation counters do not see it.
Note: closed-loop throughput counts calls completed inside the window.

Order by round: 1: hyper-pooled, threaded, go:h2-plain-pooled; 2: go:h2-plain-pooled, hyper-pooled, threaded; 3: threaded, go:h2-plain-pooled, hyper-pooled

#### warm-grpc-1m-c1 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | CPU per 1,000 calls | Allocations per call | Peak sampled RSS | VmHWM | Checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| threaded | 3/3 | 382 [366-388] (n=3) | 38/s [37-39] (n=3) | 25821.2 us [25165.8-26345.5] (n=3) | 29360.1 us [28966.9-31326.2] (n=3) | - | - | 37872.4 us [37168.2-59267.1] (n=3) | 26.5379 s [26.1264-27.1252] (n=3) | 12627.7 [12619.2-12651.3] (n=3) | 96612 kB [95948-96868] (n=3) | 96676 kB [95716-96936] (n=3) (window) | 17770 ns [17645-18531] (n=3) per call |
| hyper-pooled | 3/3 | 2217 [2194-2228] (n=3) | 222/s [219-223] (n=3) | 4390.9 us [4358.1-4423.7] (n=3) | 5275.6 us [5210.1-5374.0] (n=3) | 6619.1 us [6324.2-6651.9] (n=3) | - | 9575.7 us [9424.1-10694.0] (n=3) | 5.5938 s [5.5765-5.6615] (n=3) | 590.5 [590.4-590.5] (n=3) | 105896 kB [105876-118872] (n=3) | 105952 kB [105948-118880] (n=3) (window) | 17692 ns [17518-18960] (n=3) per call |

Note: hyper's native (Rust) memory appears only in RSS; GC and allocation counters do not see it.
Note: closed-loop throughput counts calls completed inside the window.

Order by round: 1: go:h2-plain-pooled, threaded, hyper-pooled; 2: hyper-pooled, go:h2-plain-pooled, threaded; 3: threaded, hyper-pooled, go:h2-plain-pooled

#### warm-grpc-1m-c8 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | CPU per 1,000 calls | Allocations per call | Peak sampled RSS | VmHWM | Checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| hyper-pooled | 3/3 | 2734 [2714-2752] (n=3) | 273/s [271-275] (n=3) | 29229.1 us [29098.0-29491.2] (n=3) | 35651.6 us [35127.3-35913.7] (n=3) | 42729.5 us [41156.6-43253.8] (n=3) | - | 51853.1 us [50821.8-58009.8] (n=3) | 5.4939 s [5.4165-5.5016] (n=3) | 590.4 [590.4-591.2] (n=3) | 264360 kB [261956-271540] (n=3) | 265376 kB [262076-271916] (n=3) (window) | 17831 ns [17485-18069] (n=3) per call |
| threaded | 3/3 | 521 [512-528] (n=3) | 52/s [51-53] (n=3) | 153092.1 us [149946.4-156237.8] (n=3) | 162529.3 us [161480.7-168820.7] (n=3) | - | - | 189467.2 us [183074.5-225795.7] (n=3) | 19.6620 s [19.4332-20.0471] (n=3) | 10874.0 [10868.5-10901.7] (n=3) | 271796 kB [240720-273500] (n=3) | 271796 kB [240720-274652] (n=3) (window) | 17880 ns [17749-19017] (n=3) per call |

Note: hyper's native (Rust) memory appears only in RSS; GC and allocation counters do not see it.
Note: closed-loop throughput counts calls completed inside the window.

Order by round: 1: hyper-pooled, threaded, go:h2-plain-pooled; 2: go:h2-plain-pooled, hyper-pooled, threaded; 3: threaded, go:h2-plain-pooled, hyper-pooled

#### contention-connect-16b-c1-tsdefault (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | Checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| hyper-pooled | 3/3 | 25 [25-25] (n=3) | 2/s [2-2] (n=3) | 404750.3 us [404750.3-404750.3] (n=3) | - | - | - | - | 114 ns [113-127] (n=3) per call |
| threaded | 3/3 | 8 [8-8] (n=3) | 1/s [1-1] (n=3) | 1216348.2 us [1215364.2-1216348.2] (n=3) | - | - | - | - | 120 ns [115-125] (n=3) per call |

Note: hyper's native (Rust) memory appears only in RSS; GC and allocation counters do not see it.
Note: closed-loop throughput counts calls completed inside the window.

Order by round: 1: hyper-pooled, threaded; 2: threaded, hyper-pooled; 3: hyper-pooled, threaded

#### contention-connect-16b-c1-ts10 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | Checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| hyper-pooled | 3/3 | 248 [247-248] (n=3) | 25/s [25-25] (n=3) | 40370.2 us [40370.2-40370.2] (n=3) | - | - | - | - | 114 ns [113-127] (n=3) per call |
| threaded | 3/3 | 83 [82-83] (n=3) | 8/s [8-8] (n=3) | 121110.5 us [121110.5-121110.5] (n=3) | - | - | - | - | 113 ns [113-113] (n=3) per call |

Note: hyper's native (Rust) memory appears only in RSS; GC and allocation counters do not see it.
Note: closed-loop throughput counts calls completed inside the window.

Order by round: 1: hyper-pooled, threaded; 2: threaded, hyper-pooled; 3: hyper-pooled, threaded

#### contention-connect-16b-c8-tsdefault (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | Checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| threaded | 3/3 | 98 [96-103] (n=3) | 10/s [10-10] (n=3) | 809500.7 us [809500.7-809500.7] (n=3) | - | - | - | - | 114 ns [113-119] (n=3) per call |
| hyper-pooled | 3/3 | 200 [200-200] (n=3) | 20/s [20-20] (n=3) | 404750.3 us [404750.3-404750.3] (n=3) | - | - | - | - | 113 ns [113-115] (n=3) per call |

Note: hyper's native (Rust) memory appears only in RSS; GC and allocation counters do not see it.
Note: closed-loop throughput counts calls completed inside the window.

Order by round: 1: threaded, hyper-pooled; 2: hyper-pooled, threaded; 3: threaded, hyper-pooled

#### contention-connect-16b-c8-ts10 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | Checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| threaded | 3/3 | 992 [984-992] (n=3) | 99/s [98-99] (n=3) | 80740.4 us [80740.4-80740.4] (n=3) | - | - | - | - | 115 ns [113-148] (n=3) per call |
| hyper-pooled | 3/3 | 1977 [1976-1984] (n=3) | 198/s [198-198] (n=3) | 40370.2 us [40370.2-40370.2] (n=3) | - | - | - | - | 115 ns [113-120] (n=3) per call |

Note: hyper's native (Rust) memory appears only in RSS; GC and allocation counters do not see it.
Note: closed-loop throughput counts calls completed inside the window.

Order by round: 1: threaded, hyper-pooled; 2: hyper-pooled, threaded; 3: threaded, hyper-pooled

#### yjit-connect-1k-c1 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | CPU per 1,000 calls | Allocations per call | Peak sampled RSS | VmHWM | Checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| hyper-pooled | 3/3 | 33803 [33754-34235] (n=3) | 3380/s [3375-3424] (n=3) | 278.5 us [274.4-280.6] (n=3) | 337.9 us [333.8-337.9] (n=3) | 688.1 us [663.6-700.4] (n=3) | 1368.1 us [1278.0-1695.7] (n=3) | 3800.5 us [3119.9-5974.1] (n=3) | 0.2197 s [0.2163-0.2198] (n=3) | 151.0 [151.0-151.0] (n=3) | 42880 kB [42864-43024] (n=3) | 43056 kB [43016-43216] (n=3) (window) | 641 ns [634-658] (n=3) per call |
| threaded | 3/3 | 17415 [17157-17518] (n=3) | 1742/s [1716-1752] (n=3) | 528.4 us [528.4-532.5] (n=3) | 700.4 us [696.3-704.5] (n=3) | 1351.7 us [1327.1-1359.9] (n=3) | 2654.2 us [2342.9-3014.7] (n=3) | 4644.4 us [4217.3-35987.9] (n=3) | 0.5239 s [0.5230-0.5274] (n=3) | 577.6 [577.6-577.6] (n=3) | 56200 kB [56184-56620] (n=3) | 56328 kB [56260-56656] (n=3) (window) | 670 ns [631-677] (n=3) per call |

Note: hyper's native (Rust) memory appears only in RSS; GC and allocation counters do not see it.
Note: closed-loop throughput counts calls completed inside the window.

Order by round: 1: hyper-pooled, threaded; 2: threaded, hyper-pooled; 3: threaded, hyper-pooled

#### yjit-connect-1k-c8 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | CPU per 1,000 calls | Allocations per call | Peak sampled RSS | VmHWM | Checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| threaded | 3/3 | 22415 [22403-22725] (n=3) | 2242/s [2240-2272] (n=3) | 3358.7 us [3309.6-3358.7] (n=3) | 4390.9 us [4292.6-4423.7] (n=3) | 6357.0 us [6324.2-6357.0] (n=3) | 7733.2 us [7503.9-7962.6] (n=3) | 11161.5 us [10174.9-14431.3] (n=3) | 0.4508 s [0.4436-0.4509] (n=3) | 568.1 [568.0-568.2] (n=3) | 57096 kB [56436-57140] (n=3) | 57236 kB [56652-57384] (n=3) (window) | 633 ns [628-639] (n=3) per call |
| hyper-pooled | 3/3 | 97485 [97143-99671] (n=3) | 9748/s [9714-9967] (n=3) | 757.8 us [741.4-761.9] (n=3) | 1163.3 us [1146.9-1171.5] (n=3) | 1769.5 us [1720.3-1785.9] (n=3) | 3129.3 us [3113.0-3620.9] (n=3) | 7565.8 us [6258.5-15888.6] (n=3) | 0.1666 s [0.1638-0.1670] (n=3) | 151.0 [151.0-151.0] (n=3) | 49656 kB [49600-49732] (n=3) | 50072 kB [50020-50080] (n=3) (window) | 662 ns [623-927] (n=3) per call |

Note: hyper's native (Rust) memory appears only in RSS; GC and allocation counters do not see it.
Note: closed-loop throughput counts calls completed inside the window.

Order by round: 1: threaded, hyper-pooled; 2: hyper-pooled, threaded; 3: hyper-pooled, threaded

#### yjit-grpc-1k-c1 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | CPU per 1,000 calls | Allocations per call | Peak sampled RSS | VmHWM | Checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| hyper-pooled | 3/3 | 33148 [31487-33222] (n=3) | 3315/s [3149-3322] (n=3) | 274.4 us [272.4-297.0] (n=3) | 356.4 us [356.4-376.8] (n=3) | 1007.6 us [970.8-1015.8] (n=3) | 1572.9 us [1548.3-1671.2] (n=3) | 3644.2 us [3266.3-5032.8] (n=3) | 0.3056 s [0.3048-0.3204] (n=3) | 207.0 [207.0-207.0] (n=3) | 44804 kB [44600-44856] (n=3) | 44932 kB [44784-44988] (n=3) (window) | 624 ns [622-630] (n=3) per call |
| threaded | 3/3 | 7475 [7322-7544] (n=3) | 748/s [732-754] (n=3) | 1237.0 us [1228.8-1278.0] (n=3) | 1564.7 us [1548.3-1622.0] (n=3) | 2277.4 us [2261.0-2310.1] (n=3) | - | 5772.3 us [5763.9-7424.8] (n=3) | 1.3425 s [1.3326-1.3843] (n=3) | 1316.7 [1316.5-1317.0] (n=3) | 59184 kB [58836-60692] (n=3) | 59196 kB [58928-60532] (n=3) (window) | 648 ns [616-704] (n=3) per call |

Note: hyper's native (Rust) memory appears only in RSS; GC and allocation counters do not see it.
Note: closed-loop throughput counts calls completed inside the window.

Order by round: 1: hyper-pooled, threaded; 2: threaded, hyper-pooled; 3: threaded, hyper-pooled

#### yjit-grpc-1k-c8 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | CPU per 1,000 calls | Allocations per call | Peak sampled RSS | VmHWM | Checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| hyper-pooled | 3/3 | 48853 [48753-50141] (n=3) | 4885/s [4875-5014] (n=3) | 1572.9 us [1540.1-1572.9] (n=3) | 2310.1 us [2244.6-2310.1] (n=3) | 3194.9 us [3080.2-3244.0] (n=3) | 4587.5 us [4177.9-5472.3] (n=3) | 6650.5 us [5663.3-9952.9] (n=3) | 0.3159 s [0.3089-0.3160] (n=3) | 207.0 [207.0-207.0] (n=3) | 49456 kB [49412-49520] (n=3) | 49656 kB [49628-49688] (n=3) (window) | 656 ns [653-711] (n=3) per call |
| threaded | 3/3 | 8428 [8229-8471] (n=3) | 843/s [823-847] (n=3) | 9437.2 us [9306.1-9568.3] (n=3) | 10813.4 us [10813.4-11206.7] (n=3) | 13238.3 us [13107.2-15663.1] (n=3) | - | 16736.4 us [16525.5-24455.3] (n=3) | 1.2277 s [1.2199-1.2571] (n=3) | 1227.9 [1227.8-1228.5] (n=3) | 64928 kB [59280-71156] (n=3) | 64988 kB [59552-72612] (n=3) (window) | 693 ns [656-716] (n=3) per call |

Note: hyper's native (Rust) memory appears only in RSS; GC and allocation counters do not see it.
Note: closed-loop throughput counts calls completed inside the window.

Order by round: 1: hyper-pooled, threaded; 2: threaded, hyper-pooled; 3: threaded, hyper-pooled

#### falcon-h1-16b-c1 (passed, 5 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | CPU per 1,000 calls | Allocations per call | Peak sampled RSS | VmHWM | Watcher starts / requests (resource interval; lifetime) |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| falcon-native-no-watcher | 5/5 | 23409 [22954-23656] (n=5) | 2341/s [2295-2366] (n=5) | 395.3 us [389.1-399.4] (n=5) | 507.9 us [501.8-524.3] (n=5) | 1114.1 us [1073.2-1138.7] (n=5) | 1507.3 us [1433.6-2654.2] (n=5) | 3771.4 us [3398.1-20029.9] (n=5) | 0.3935 s [0.3873-0.4003] (n=5) | 555.1 [555.1-555.1] (n=5) | 48068 kB [47992-48464] (n=5) | 48076 kB [47880-48620] (n=5) (window) | 0/23610; 0/35552, 0/23656; 0/35441, 0/22963; 0/34621, 0/23409; 0/34825, 0/22954; 0/34517 |
| falcon-native | 5/5 | 21864 [21721-22108] (n=5) | 2186/s [2172-2211] (n=5) | 423.9 us [419.8-426.0] (n=5) | 544.8 us [532.5-544.8] (n=5) | 1163.3 us [1122.3-1179.6] (n=5) | 1433.6 us [1351.7-1597.4] (n=5) | 3363.9 us [2620.1-3705.0] (n=5) | 0.4177 s [0.4158-0.4224] (n=5) | 567.1 [567.1-567.1] (n=5) | 49064 kB [48676-49268] (n=5) | 49088 kB [48956-49264] (n=5) (window) | 22108/22108; 32941/32941, 21863/21863; 32733/32733, 21920/21920; 32828/32828, 21842/21842; 32726/32726, 21719/21719; 32335/32335 |


Order by round: 1: falcon-native-no-watcher, falcon-native, go:h1-plain-pooled; 2: falcon-native, go:h1-plain-pooled, falcon-native-no-watcher; 3: go:h1-plain-pooled, falcon-native-no-watcher, falcon-native; 4: falcon-native, falcon-native-no-watcher, go:h1-plain-pooled; 5: falcon-native-no-watcher, go:h1-plain-pooled, falcon-native

#### falcon-h1-16b-c8 (passed, 5 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | CPU per 1,000 calls | Allocations per call | Peak sampled RSS | VmHWM | Watcher starts / requests (resource interval; lifetime) |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| falcon-native-no-watcher | 5/5 | 31943 [31443-32264] (n=5) | 3194/s [3144-3226] (n=5) | 2129.9 us [2113.5-2162.7] (n=5) | 3670.0 us [3620.9-3702.8] (n=5) | 4554.8 us [4522.0-4751.4] (n=5) | 5472.3 us [5406.7-5963.8] (n=5) | 11109.9 us [7422.5-13662.5] (n=5) | 0.3129 s [0.3097-0.3180] (n=5) | 543.4 [543.4-543.5] (n=5) | 51860 kB [51620-51992] (n=5) | 51880 kB [51620-52048] (n=5) (window) | 0/31968; 0/48049, 0/31123; 0/47108, 0/32090; 0/47840, 0/31619; 0/47894, 0/31520; 0/47612 |
| falcon-native | 5/5 | 30223 [29604-30542] (n=5) | 3022/s [2960-3054] (n=5) | 2523.1 us [2490.4-2572.3] (n=5) | 3260.4 us [3227.6-3309.6] (n=5) | 3850.2 us [3817.5-4046.8] (n=5) | 5046.3 us [4882.4-6914.0] (n=5) | 8523.3 us [6508.9-10345.6] (n=5) | 0.3304 s [0.3266-0.3375] (n=5) | 548.7 [548.4-548.8] (n=5) | 51396 kB [50772-55432] (n=5) | 51572 kB [50912-55508] (n=5) (window) | 29945/29947; 45221/45221, 30226/30226; 45129/45129, 29840/29842; 45152/45152, 29933/29935; 45342/45342, 29327/29328; 44592/44592 |


Order by round: 1: falcon-native-no-watcher, falcon-native, go:h1-plain-pooled; 2: falcon-native, go:h1-plain-pooled, falcon-native-no-watcher; 3: go:h1-plain-pooled, falcon-native-no-watcher, falcon-native; 4: falcon-native-no-watcher, falcon-native, go:h1-plain-pooled; 5: falcon-native, go:h1-plain-pooled, falcon-native-no-watcher

#### first-call-connect (passed, 3 round(s))

| Entry | Passed runs | First calls | Minimum | Median | Maximum | Requires (outside, median) |
| --- | --- | --- | --- | --- | --- | --- |
| per-call+tls | 3/3 | 60 | 18.3 ms | 18.9 ms | 23.0 ms | 145.9 ms |
| threaded | 3/3 | 60 | 3.3 ms | 3.5 ms | 6.2 ms | 144.6 ms |
| hyper-per-call | 3/3 | 60 | 1.5 ms | 1.7 ms | 2.6 ms | 58.8 ms |
| hyper-per-call+tls | 3/3 | 60 | 31.9 ms | 32.6 ms | 37.8 ms | 59.1 ms |
| net-http | 3/3 | 60 | 1.5 ms | 1.6 ms | 4.7 ms | 75.8 ms |
| per-call | 3/3 | 60 | 16.5 ms | 17.0 ms | 19.6 ms | 145.6 ms |
| hyper-pooled | 3/3 | 60 | 1.5 ms | 1.7 ms | 2.2 ms | 59.0 ms |
| threaded+tls | 3/3 | 60 | 17.4 ms | 18.0 ms | 19.7 ms | 144.8 ms |
| hyper-pooled+tls | 3/3 | 60 | 32.1 ms | 32.8 ms | 61.1 ms | 59.2 ms |
| net-http+tls | 3/3 | 60 | 15.4 ms | 15.8 ms | 17.5 ms | 76.1 ms |

Each first call is timed from just before the transport and client are built until the call returns, after the libraries were required and the payload generated (bench/lib/first_call.rb). It is reported as a whole, never attributed to a part.

Order by round: 1: per-call+tls, threaded, hyper-per-call, hyper-per-call+tls, net-http, per-call, hyper-pooled, threaded+tls, hyper-pooled+tls, net-http+tls; 2: hyper-pooled+tls, hyper-pooled, net-http+tls, threaded, hyper-per-call+tls, net-http, per-call, per-call+tls, hyper-per-call, threaded+tls; 3: threaded+tls, hyper-per-call+tls, hyper-pooled+tls, net-http, per-call, hyper-pooled, threaded, net-http+tls, per-call+tls, hyper-per-call

#### first-call-grpc (passed, 3 round(s))

| Entry | Passed runs | First calls | Minimum | Median | Maximum | Requires (outside, median) |
| --- | --- | --- | --- | --- | --- | --- |
| threaded+tls | 3/3 | 60 | 18.8 ms | 19.6 ms | 21.3 ms | 144.6 ms |
| per-call | 3/3 | 60 | 17.9 ms | 18.5 ms | 20.4 ms | 144.6 ms |
| hyper-pooled+tls | 3/3 | 60 | 32.2 ms | 32.8 ms | 38.1 ms | 58.7 ms |
| per-call+tls | 3/3 | 60 | 19.7 ms | 20.4 ms | 25.2 ms | 144.4 ms |
| hyper-pooled | 3/3 | 60 | 1.7 ms | 1.9 ms | 6.2 ms | 58.9 ms |
| hyper-per-call+tls | 3/3 | 60 | 32.4 ms | 32.8 ms | 36.0 ms | 58.7 ms |
| hyper-per-call | 3/3 | 60 | 1.7 ms | 1.8 ms | 4.3 ms | 59.0 ms |
| threaded | 3/3 | 60 | 4.7 ms | 5.1 ms | 37.3 ms | 144.8 ms |

Each first call is timed from just before the transport and client are built until the call returns, after the libraries were required and the payload generated (bench/lib/first_call.rb). It is reported as a whole, never attributed to a part.

Order by round: 1: threaded+tls, per-call, hyper-pooled+tls, per-call+tls, hyper-pooled, hyper-per-call+tls, hyper-per-call, threaded; 2: hyper-per-call+tls, hyper-pooled, per-call, threaded, hyper-per-call, per-call+tls, hyper-pooled+tls, threaded+tls; 3: hyper-pooled+tls, threaded+tls, threaded, hyper-pooled, hyper-per-call+tls, per-call, per-call+tls, hyper-per-call

#### fresh-connect-1k-c1 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | CPU per 1,000 calls | Allocations per call | Peak sampled RSS | VmHWM | Checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| hyper-per-call+tls | 3/3 | 8864 [8857-9015] (n=3) | 886/s [886-902] (n=3) | 1089.5 us [1056.8-1089.5] (n=3) | 1253.4 us [1237.0-1253.4] (n=3) | 1867.8 us [1843.2-1884.2] (n=3) | - | 7205.1 us [5100.8-9631.8] (n=3) | 0.8122 s [0.7865-0.8143] (n=3) | 151.1 [151.1-151.1] (n=3) | 42052 kB [41932-42092] (n=3) | 42088 kB [42028-42192] (n=3) (window) | 131 ns [125-141] (n=3) per call |
| net-http | 3/3 | 17056 [16873-17276] (n=3) | 1706/s [1687-1728] (n=3) | 548.9 us [536.6-553.0] (n=3) | 667.6 us [663.6-675.8] (n=3) | 1278.0 us [1278.0-1294.3] (n=3) | 2375.7 us [1900.5-2670.6] (n=3) | 5393.7 us [4127.8-8571.8] (n=3) | 0.5412 s [0.5298-0.5454] (n=3) | 510.1 [510.1-510.1] (n=3) | 41308 kB [41284-41508] (n=3) | 41388 kB [41348-41576] (n=3) (window) | 130 ns [127-140] (n=3) per call |
| hyper-pooled+tls | 3/3 | 28732 [28610-28892] (n=3) | 2873/s [2861-2889] (n=3) | 329.7 us [323.6-329.7] (n=3) | 393.2 us [391.2-393.2] (n=3) | 811.0 us [729.1-815.1] (n=3) | 1646.6 us [1318.9-1769.5] (n=3) | 3675.9 us [3578.1-5079.0] (n=3) | 0.2741 s [0.2717-0.2754] (n=3) | 151.0 [151.0-151.0] (n=3) | 42852 kB [42808-43008] (n=3) | 42984 kB [42964-43184] (n=3) (window) | 124 ns [123-125] (n=3) per call |
| hyper-per-call | 3/3 | 19574 [19568-19597] (n=3) | 1957/s [1957-1960] (n=3) | 483.3 us [477.2-483.3] (n=3) | 581.6 us [581.6-585.7] (n=3) | 1097.7 us [1073.2-1130.5] (n=3) | 1769.5 us [1712.1-2523.1] (n=3) | 4433.6 us [3907.2-7948.0] (n=3) | 0.4833 s [0.4820-0.4837] (n=3) | 151.0 [151.0-151.1] (n=3) | 40748 kB [40592-40748] (n=3) | 40880 kB [40748-40884] (n=3) (window) | 123 ns [122-185] (n=3) per call |
| per-call+tls | 3/3 | 2880 [2877-2926] (n=3) | 288/s [288-293] (n=3) | 3293.2 us [3260.4-3358.7] (n=3) | 4112.4 us [4046.8-4145.2] (n=3) | 5275.6 us [5242.9-6225.9] (n=3) | - | 9028.9 us [8599.0-10302.3] (n=3) | 3.2819 s [3.2166-3.2827] (n=3) | 1560.1 [1560.0-1560.2] (n=3) | 56088 kB [54032-57772] (n=3) | 56216 kB [54120-57560] (n=3) (window) | 126 ns [125-157] (n=3) per call |
| per-call | 3/3 | 4900 [4866-4931] (n=3) | 490/s [487-493] (n=3) | 1933.3 us [1925.1-1949.7] (n=3) | 2392.1 us [2359.3-2457.6] (n=3) | 3244.0 us [3194.9-3342.3] (n=3) | - | 6808.4 us [6354.7-7131.5] (n=3) | 2.0116 s [1.9989-2.0270] (n=3) | 1490.8 [1490.7-1490.8] (n=3) | 51092 kB [49868-51148] (n=3) | 51380 kB [50396-51476] (n=3) (window) | 126 ns [126-132] (n=3) per call |
| hyper-pooled | 3/3 | 30071 [29789-30374] (n=3) | 3007/s [2979-3037] (n=3) | 313.3 us [309.2-313.3] (n=3) | 376.8 us [372.7-380.9] (n=3) | 753.7 us [745.5-843.8] (n=3) | 1663.0 us [1630.2-2441.2] (n=3) | 3515.6 us [3411.2-5169.0] (n=3) | 0.2557 s [0.2531-0.2560] (n=3) | 151.0 [151.0-151.0] (n=3) | 40928 kB [40900-40936] (n=3) | 41048 kB [41048-41076] (n=3) (window) | 124 ns [123-146] (n=3) per call |
| net-http+tls | 3/3 | 5770 [5732-5828] (n=3) | 577/s [573-583] (n=3) | 1646.6 us [1638.4-1646.6] (n=3) | 2015.2 us [1998.8-2048.0] (n=3) | 2867.2 us [2867.2-2981.9] (n=3) | - | 6107.9 us [5119.6-7588.1] (n=3) | 1.5081 s [1.4923-1.5099] (n=3) | 567.1 [567.1-567.1] (n=3) | 45612 kB [45588-45688] (n=3) | 45652 kB [45608-45716] (n=3) (window) | 126 ns [124-149] (n=3) per call |

Note: hyper's native (Rust) memory appears only in RSS; GC and allocation counters do not see it.
Note: closed-loop throughput counts calls completed inside the window.

Order by round: 1: hyper-per-call+tls, net-http, hyper-pooled+tls, go:h2-tls-pooled, go:h2-plain-per-call, hyper-per-call, go:h2-tls-per-call, per-call+tls, go:h2-plain-pooled, per-call, hyper-pooled, go:h1-tls-per-call, net-http+tls, go:h1-plain-per-call; 2: go:h2-plain-per-call, go:h1-tls-per-call, per-call, per-call+tls, net-http, hyper-pooled, go:h2-plain-pooled, go:h2-tls-per-call, hyper-per-call, go:h1-plain-per-call, net-http+tls, hyper-pooled+tls, go:h2-tls-pooled, hyper-per-call+tls; 3: go:h1-plain-per-call, go:h2-plain-per-call, go:h1-tls-per-call, net-http+tls, hyper-per-call+tls, go:h2-plain-pooled, per-call+tls, go:h2-tls-pooled, go:h2-tls-per-call, hyper-pooled+tls, hyper-per-call, net-http, hyper-pooled, per-call

#### fresh-connect-1k-c8 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | CPU per 1,000 calls | Allocations per call | Peak sampled RSS | VmHWM | Checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| hyper-per-call | 3/3 | 44614 [44546-46417] (n=3) | 4461/s [4455-4642] (n=3) | 1720.3 us [1671.2-1728.5] (n=3) | 2342.9 us [2261.0-2359.3] (n=3) | 3227.6 us [3063.8-3342.3] (n=3) | 4620.3 us [4423.7-5505.0] (n=3) | 7506.9 us [6717.7-26267.4] (n=3) | 0.3731 s [0.3597-0.3744] (n=3) | 151.0 [151.0-151.0] (n=3) | 45592 kB [45556-45700] (n=3) | 45656 kB [45532-45748] (n=3) (window) | 124 ns [122-124] (n=3) per call |
| hyper-per-call+tls | 3/3 | 25778 [23868-25873] (n=3) | 2578/s [2387-2587] (n=3) | 2965.5 us [2949.1-3096.6] (n=3) | 4177.9 us [4096.0-4554.8] (n=3) | 6062.1 us [6029.3-7864.3] (n=3) | 11272.2 us [8355.8-20185.1] (n=3) | 48168.9 us [14242.2-102089.2] (n=3) | 0.6480 s [0.6415-0.6719] (n=3) | 151.0 [151.0-151.1] (n=3) | 45312 kB [45248-45348] (n=3) | 45308 kB [45192-45408] (n=3) (window) | 123 ns [122-127] (n=3) per call |
| net-http | 3/3 | 18864 [18465-18878] (n=3) | 1886/s [1846-1888] (n=3) | 4112.4 us [4112.4-4227.1] (n=3) | 4849.7 us [4849.7-4980.7] (n=3) | 6193.2 us [5799.9-6291.5] (n=3) | 8978.4 us [8159.2-9306.1] (n=3) | 14454.5 us [10413.0-17859.4] (n=3) | 0.5705 s [0.5691-0.5818] (n=3) | 510.0 [510.0-510.1] (n=3) | 44452 kB [44008-44548] (n=3) | 44540 kB [44268-44632] (n=3) (window) | 133 ns [126-136] (n=3) per call |
| per-call | 3/3 | 4635 [4617-4719] (n=3) | 464/s [462-472] (n=3) | 17039.4 us [16252.9-17039.4] (n=3) | 19398.7 us [19398.7-19398.7] (n=3) | 23461.9 us [23068.7-27787.3] (n=3) | - | 34642.3 us [31157.9-40739.4] (n=3) | 2.2263 s [2.1885-2.2333] (n=3) | 1491.8 [1491.5-1492.4] (n=3) | 59772 kB [59540-60776] (n=3) | 60148 kB [59708-60900] (n=3) (window) | 124 ns [124-124] (n=3) per call |
| per-call+tls | 3/3 | 2848 [2846-2873] (n=3) | 285/s [285-287] (n=3) | 27787.3 us [27525.1-27787.3] (n=3) | 31457.3 us [31457.3-31981.6] (n=3) | 36438.0 us [36175.9-38273.0] (n=3) | - | 48169.1 us [41300.9-51588.6] (n=3) | 3.5867 s [3.5593-3.5919] (n=3) | 1560.2 [1560.1-1560.9] (n=3) | 64548 kB [63564-65556] (n=3) | 64732 kB [63752-65728] (n=3) (window) | 127 ns [127-129] (n=3) per call |
| net-http+tls | 3/3 | 6383 [6325-6526] (n=3) | 638/s [632-653] (n=3) | 12451.8 us [12124.2-12451.8] (n=3) | 13828.1 us [13500.4-13893.6] (n=3) | 15925.2 us [15925.2-17301.5] (n=3) | - | 35640.0 us [33864.1-36607.2] (n=3) | 1.5871 s [1.5569-1.5944] (n=3) | 567.1 [566.8-567.1] (n=3) | 48156 kB [48148-48344] (n=3) | 48200 kB [48168-48392] (n=3) (window) | 126 ns [126-129] (n=3) per call |
| hyper-pooled+tls | 3/3 | 71552 [70938-73126] (n=3) | 7155/s [7094-7313] (n=3) | 1056.8 us [1028.1-1056.8] (n=3) | 1490.9 us [1441.8-1515.5] (n=3) | 2097.2 us [2080.8-2211.8] (n=3) | 3801.1 us [3326.0-4259.8] (n=3) | 7243.0 us [6442.0-16800.2] (n=3) | 0.2210 s [0.2144-0.2227] (n=3) | 151.0 [151.0-151.0] (n=3) | 46928 kB [46692-47392] (n=3) | 48136 kB [48136-48600] (n=3) (window) | 125 ns [123-133] (n=3) per call |
| hyper-pooled | 3/3 | 70272 [70084-74230] (n=3) | 7027/s [7008-7423] (n=3) | 1065.0 us [1019.9-1065.0] (n=3) | 1507.3 us [1384.4-1523.7] (n=3) | 2179.1 us [1990.7-2228.2] (n=3) | 4096.0 us [3457.0-4325.4] (n=3) | 8556.5 us [6416.7-48439.4] (n=3) | 0.2177 s [0.2097-0.2183] (n=3) | 151.0 [151.0-151.0] (n=3) | 45288 kB [44852-45596] (n=3) | 45956 kB [45188-45984] (n=3) (window) | 124 ns [123-126] (n=3) per call |

Note: hyper's native (Rust) memory appears only in RSS; GC and allocation counters do not see it.
Note: closed-loop throughput counts calls completed inside the window.

Order by round: 1: hyper-per-call, go:h2-tls-pooled, go:h2-plain-pooled, hyper-per-call+tls, go:h1-tls-per-call, go:h1-plain-per-call, net-http, go:h2-tls-per-call, per-call, per-call+tls, net-http+tls, hyper-pooled+tls, go:h2-plain-per-call, hyper-pooled; 2: net-http+tls, go:h2-plain-per-call, per-call+tls, hyper-pooled, hyper-per-call+tls, go:h2-tls-per-call, hyper-per-call, go:h2-plain-pooled, hyper-pooled+tls, per-call, go:h2-tls-pooled, go:h1-tls-per-call, go:h1-plain-per-call, net-http; 3: go:h1-plain-per-call, go:h2-plain-pooled, go:h1-tls-per-call, net-http+tls, hyper-per-call, per-call, go:h2-plain-per-call, hyper-pooled+tls, hyper-pooled, hyper-per-call+tls, go:h2-tls-per-call, net-http, per-call+tls, go:h2-tls-pooled

#### fresh-grpc-1k-c1 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | CPU per 1,000 calls | Allocations per call | Peak sampled RSS | VmHWM | Checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| hyper-per-call | 3/3 | 16492 [16414-16966] (n=3) | 1649/s [1641-1697] (n=3) | 569.3 us [553.0-573.4] (n=3) | 716.8 us [696.3-720.9] (n=3) | 1376.3 us [1368.1-1384.4] (n=3) | 2572.3 us [2539.5-2768.9] (n=3) | 5804.2 us [4454.2-6018.8] (n=3) | 0.7011 s [0.6820-0.7060] (n=3) | 207.1 [207.1-207.1] (n=3) | 41472 kB [41448-41572] (n=3) | 41556 kB [41536-41676] (n=3) (window) | 126 ns [123-126] (n=3) per call |
| hyper-pooled+tls | 3/3 | 23912 [23889-25453] (n=3) | 2391/s [2389-2545] (n=3) | 389.1 us [360.4-391.2] (n=3) | 497.7 us [456.7-505.9] (n=3) | 1114.1 us [1097.7-1163.3] (n=3) | 1916.9 us [1835.0-2195.5] (n=3) | 5235.9 us [5046.5-5814.4] (n=3) | 0.4344 s [0.4060-0.4356] (n=3) | 207.0 [207.0-207.0] (n=3) | 43676 kB [43504-43848] (n=3) | 43780 kB [43600-44016] (n=3) (window) | 125 ns [123-149] (n=3) per call |
| per-call | 3/3 | 2972 [2920-3023] (n=3) | 297/s [292-302] (n=3) | 3276.8 us [3227.6-3326.0] (n=3) | 3932.2 us [3850.2-4030.5] (n=3) | 5144.6 us [4849.7-5537.8] (n=3) | - | 11488.1 us [9298.0-11640.6] (n=3) | 3.4261 s [3.3733-3.4817] (n=3) | 2195.8 [2195.4-2195.9] (n=3) | 50532 kB [50064-50912] (n=3) | 50704 kB [50164-51012] (n=3) (window) | 127 ns [124-128] (n=3) per call |
| hyper-per-call+tls | 3/3 | 8213 [8162-8232] (n=3) | 821/s [816-823] (n=3) | 1179.6 us [1171.5-1179.6] (n=3) | 1392.6 us [1384.4-1400.8] (n=3) | 2211.8 us [2162.7-2228.2] (n=3) | - | 7095.5 us [6065.5-7267.3] (n=3) | 1.0454 s [1.0386-1.0513] (n=3) | 207.1 [207.1-207.1] (n=3) | 43008 kB [42976-43064] (n=3) | 43104 kB [43012-43104] (n=3) (window) | 137 ns [123-151] (n=3) per call |
| per-call+tls | 3/3 | 2023 [2020-2024] (n=3) | 202/s [202-202] (n=3) | 4816.9 us [4816.9-4849.7] (n=3) | 5668.9 us [5636.1-5734.4] (n=3) | 7176.2 us [7143.4-7569.4] (n=3) | - | 11715.6 us [11213.0-13623.9] (n=3) | 4.8269 s [4.8098-4.8321] (n=3) | 2281.8 [2280.9-2282.0] (n=3) | 53932 kB [50444-55248] (n=3) | 54408 kB [50580-55016] (n=3) (window) | 129 ns [125-129] (n=3) per call |
| hyper-pooled | 3/3 | 24914 [24835-25186] (n=3) | 2491/s [2484-2519] (n=3) | 376.8 us [372.7-378.9] (n=3) | 473.1 us [464.9-477.2] (n=3) | 1089.5 us [1081.3-1114.1] (n=3) | 1785.9 us [1605.6-2129.9] (n=3) | 4908.5 us [4382.2-5238.0] (n=3) | 0.4173 s [0.4134-0.4186] (n=3) | 207.0 [207.0-207.0] (n=3) | 41540 kB [41536-41584] (n=3) | 41704 kB [41700-41740] (n=3) (window) | 126 ns [125-147] (n=3) per call |

Note: hyper's native (Rust) memory appears only in RSS; GC and allocation counters do not see it.
Note: closed-loop throughput counts calls completed inside the window.

Order by round: 1: hyper-per-call, hyper-pooled+tls, go:h2-tls-pooled, per-call, go:h2-plain-per-call, hyper-per-call+tls, go:h2-plain-pooled, go:h2-tls-per-call, per-call+tls, hyper-pooled; 2: go:h2-tls-pooled, per-call+tls, per-call, go:h2-tls-per-call, hyper-pooled, hyper-pooled+tls, hyper-per-call, go:h2-plain-pooled, go:h2-plain-per-call, hyper-per-call+tls; 3: hyper-pooled+tls, go:h2-tls-pooled, per-call+tls, go:h2-plain-per-call, go:h2-tls-per-call, hyper-per-call, hyper-per-call+tls, hyper-pooled, per-call, go:h2-plain-pooled

#### fresh-grpc-1k-c8 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | CPU per 1,000 calls | Allocations per call | Peak sampled RSS | VmHWM | Checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| per-call+tls | 3/3 | 1910 [1881-1973] (n=3) | 191/s [188-197] (n=3) | 41418.8 us [40370.2-41943.0] (n=3) | 45613.1 us [44040.2-46137.3] (n=3) | 53215.2 us [49545.2-56885.2] (n=3) | - | 65026.4 us [58260.2-79061.8] (n=3) | 5.4387 s [5.2945-5.5275] (n=3) | 2282.7 [2282.1-2284.9] (n=3) | 60196 kB [58928-60552] (n=3) | 60228 kB [59096-60584] (n=3) (window) | 127 ns [124-130] (n=3) per call |
| hyper-pooled | 3/3 | 34238 [34110-34289] (n=3) | 3424/s [3411-3429] (n=3) | 2277.4 us [2277.4-2293.8] (n=3) | 3129.3 us [3113.0-3129.3] (n=3) | 4128.8 us [4063.2-4259.8] (n=3) | 5832.7 us [5275.6-6783.0] (n=3) | 10032.4 us [8995.6-11720.6] (n=3) | 0.4228 s [0.4207-0.4235] (n=3) | 207.0 [207.0-207.0] (n=3) | 43540 kB [43512-43704] (n=3) | 43668 kB [43612-43844] (n=3) (window) | 124 ns [123-127] (n=3) per call |
| per-call | 3/3 | 2667 [2648-2698] (n=3) | 267/s [265-270] (n=3) | 29622.3 us [29491.2-29884.4] (n=3) | 32768.0 us [32112.6-33161.2] (n=3) | 40370.2 us [37224.4-40894.5] (n=3) | - | 43753.7 us [43633.2-44791.2] (n=3) | 3.9366 s [3.9132-3.9708] (n=3) | 2195.3 [2195.0-2195.6] (n=3) | 54136 kB [53568-55520] (n=3) | 54244 kB [53664-55740] (n=3) (window) | 126 ns [125-138] (n=3) per call |
| hyper-per-call | 3/3 | 25975 [25842-26041] (n=3) | 2598/s [2584-2604] (n=3) | 3014.7 us [3014.7-3047.4] (n=3) | 4112.4 us [4096.0-4112.4] (n=3) | 5406.7 us [5341.2-5472.3] (n=3) | 7372.8 us [7143.4-7700.5] (n=3) | 9155.2 us [9069.2-11427.0] (n=3) | 0.6141 s [0.6104-0.6170] (n=3) | 207.0 [207.0-207.0] (n=3) | 44120 kB [44084-44360] (n=3) | 44092 kB [44048-44292] (n=3) (window) | 126 ns [126-132] (n=3) per call |
| hyper-pooled+tls | 3/3 | 34477 [34456-34999] (n=3) | 3448/s [3446-3500] (n=3) | 2261.0 us [2228.2-2261.0] (n=3) | 3129.3 us [3096.6-3129.3] (n=3) | 4194.3 us [4096.0-4194.3] (n=3) | 5767.2 us [5439.5-6291.5] (n=3) | 9338.4 us [8454.5-9470.5] (n=3) | 0.4249 s [0.4213-0.4258] (n=3) | 207.0 [207.0-207.0] (n=3) | 45808 kB [45688-45860] (n=3) | 46012 kB [45760-48008] (n=3) (window) | 126 ns [126-138] (n=3) per call |
| hyper-per-call+tls | 3/3 | 19379 [18997-19571] (n=3) | 1938/s [1900-1957] (n=3) | 4030.5 us [3981.3-4079.6] (n=3) | 5439.5 us [5406.7-5603.3] (n=3) | 7176.2 us [7077.9-7667.7] (n=3) | 9764.9 us [8781.8-10879.0] (n=3) | 17288.4 us [12726.1-19556.0] (n=3) | 0.8755 s [0.8742-0.8891] (n=3) | 207.1 [207.0-207.1] (n=3) | 46376 kB [46220-46584] (n=3) | 46212 kB [46128-46656] (n=3) (window) | 129 ns [129-132] (n=3) per call |

Note: hyper's native (Rust) memory appears only in RSS; GC and allocation counters do not see it.
Note: closed-loop throughput counts calls completed inside the window.

Order by round: 1: per-call+tls, hyper-pooled, per-call, hyper-per-call, go:h2-plain-pooled, hyper-pooled+tls, go:h2-tls-pooled, hyper-per-call+tls, go:h2-plain-per-call, go:h2-tls-per-call; 2: hyper-per-call+tls, go:h2-tls-per-call, go:h2-plain-per-call, per-call+tls, hyper-pooled+tls, go:h2-tls-pooled, hyper-per-call, hyper-pooled, go:h2-plain-pooled, per-call; 3: hyper-pooled+tls, hyper-per-call, hyper-per-call+tls, go:h2-plain-pooled, go:h2-tls-per-call, per-call, go:h2-plain-per-call, go:h2-tls-pooled, hyper-pooled, per-call+tls

#### open-connect-1k-r25 (passed, 3 round(s))

Calibrated from warm-connect-1k-c64 (passed): slowest plaintext throughput 1371.5 calls/s; call deadline 1.0 s.

| Entry | Round | Status | Offered | Achieved | Cohort | Outcomes | Backlog at window end | Late starts (median, max delay) | p50 | p90 | p99 | p99.9 | max |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| hyper-pooled | 1 | passed | 342.9/s | 342.8/s | 3429 | completed 3429 | 0 queued, 1 in flight | 11 (1777.7 us, 2640.3 us) | 565.2 us | 655.4 us | 1744.9 us | - | 5475.0 us |
| hyper-pooled | 2 | passed | 342.9/s | 342.8/s | 3429 | completed 3429 | 0 queued, 1 in flight | 12 (1671.2 us, 3269.3 us) | 569.3 us | 671.7 us | 1630.2 us | - | 5560.7 us |
| hyper-pooled | 3 | passed | 342.9/s | 342.8/s | 3429 | completed 3429 | 0 queued, 1 in flight | 10 (1818.6 us, 2691.7 us) | 569.3 us | 659.5 us | 1482.8 us | - | 5978.6 us |
| threaded | 1 | passed | 342.9/s | 342.9/s | 3429 | completed 3429 | 0 queued, 1 in flight | 8 (1712.1 us, 2599.7 us) | 1138.7 us | 1417.2 us | 2457.6 us | - | 6644.0 us |
| threaded | 2 | passed | 342.9/s | 342.8/s | 3429 | completed 3429 | 0 queued, 1 in flight | 8 (1564.7 us, 2933.4 us) | 1146.9 us | 1425.4 us | 2408.4 us | - | 7097.9 us |
| threaded | 3 | passed | 342.9/s | 342.9/s | 3429 | completed 3429 | 0 queued, 1 in flight | 8 (1548.3 us, 2932.3 us) | 1155.1 us | 1433.6 us | 2555.9 us | - | 6655.0 us |

Latency is time to success from each call's intended start. A rank that unsuccessful calls reach shows "no success by the deadline". Achieved counts calls completed inside the window. The backlog counts arrivals due by the window's end that were still waiting for a worker (queued) or running (in flight) at that moment. A late start began more than 1 ms after its intended start.

Order by round: 1: hyper-pooled, threaded; 2: threaded, hyper-pooled; 3: hyper-pooled, threaded

#### open-connect-1k-r50 (passed, 3 round(s))

| Entry | Round | Status | Offered | Achieved | Cohort | Outcomes | Backlog at window end | Late starts (median, max delay) | p50 | p90 | p99 | p99.9 | max |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| threaded | 1 | passed | 685.8/s | 685.7/s | 6858 | completed 6858 | 0 queued, 1 in flight | 43 (1663.0 us, 4019.5 us) | 942.1 us | 1261.6 us | 3047.4 us | - | 10189.7 us |
| threaded | 2 | passed | 685.8/s | 685.7/s | 6858 | completed 6858 | 0 queued, 1 in flight | 57 (1425.4 us, 2781.6 us) | 942.1 us | 1269.8 us | 3244.0 us | - | 7631.8 us |
| threaded | 3 | passed | 685.8/s | 685.7/s | 6858 | completed 6858 | 0 queued, 1 in flight | 56 (1589.2 us, 5892.1 us) | 942.1 us | 1269.8 us | 3145.7 us | - | 8800.5 us |
| hyper-pooled | 1 | passed | 685.8/s | 685.7/s | 6858 | completed 6858 | 0 queued, 1 in flight | 27 (1663.0 us, 3154.6 us) | 477.2 us | 577.5 us | 1679.4 us | - | 4993.9 us |
| hyper-pooled | 2 | passed | 685.8/s | 685.7/s | 6858 | completed 6858 | 0 queued, 1 in flight | 22 (1572.9 us, 3235.0 us) | 473.1 us | 565.2 us | 1409.0 us | - | 5323.9 us |
| hyper-pooled | 3 | passed | 685.8/s | 685.7/s | 6858 | completed 6858 | 0 queued, 1 in flight | 28 (1523.7 us, 2943.5 us) | 477.2 us | 598.0 us | 1589.2 us | - | 6469.5 us |

Latency is time to success from each call's intended start. A rank that unsuccessful calls reach shows "no success by the deadline". Achieved counts calls completed inside the window. The backlog counts arrivals due by the window's end that were still waiting for a worker (queued) or running (in flight) at that moment. A late start began more than 1 ms after its intended start.

Order by round: 1: threaded, hyper-pooled; 2: hyper-pooled, threaded; 3: threaded, hyper-pooled

#### open-connect-1k-r75 (passed, 3 round(s))

| Entry | Round | Status | Offered | Achieved | Cohort | Outcomes | Backlog at window end | Late starts (median, max delay) | p50 | p90 | p99 | p99.9 | max |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| threaded | 1 | passed | 1028.6/s | 1028.8/s | 10286 | completed 10286 | 0 queued, 1 in flight | 313 (1359.9 us, 5651.6 us) | 1032.2 us | 2310.1 us | 4948.0 us | 14614.5 us | 23138.3 us |
| threaded | 2 | passed | 1028.6/s | 1028.7/s | 10286 | completed 10286 | 0 queued, 1 in flight | 412 (1318.9 us, 4845.2 us) | 1073.2 us | 2474.0 us | 4685.8 us | 7602.2 us | 9577.6 us |
| threaded | 3 | passed | 1028.6/s | 1028.8/s | 10286 | completed 10286 | 0 queued, 1 in flight | 745 (1638.4 us, 9391.7 us) | 1163.3 us | 2768.9 us | 9699.3 us | 16777.2 us | 19162.4 us |
| hyper-pooled | 1 | passed | 1028.6/s | 1028.6/s | 10286 | completed 10286 | 0 queued, 1 in flight | 35 (1622.0 us, 3842.1 us) | 450.6 us | 536.6 us | 1278.0 us | 3522.6 us | 5552.0 us |
| hyper-pooled | 2 | passed | 1028.6/s | 1028.6/s | 10286 | completed 10286 | 0 queued, 1 in flight | 17 (1490.9 us, 3175.6 us) | 452.6 us | 536.6 us | 1335.3 us | 2850.8 us | 6083.8 us |
| hyper-pooled | 3 | passed | 1028.6/s | 1028.6/s | 10286 | completed 10286 | 0 queued, 1 in flight | 23 (1458.2 us, 2602.1 us) | 450.6 us | 536.6 us | 1302.5 us | 2392.1 us | 4856.4 us |

Latency is time to success from each call's intended start. A rank that unsuccessful calls reach shows "no success by the deadline". Achieved counts calls completed inside the window. The backlog counts arrivals due by the window's end that were still waiting for a worker (queued) or running (in flight) at that moment. A late start began more than 1 ms after its intended start.

Order by round: 1: threaded, hyper-pooled; 2: hyper-pooled, threaded; 3: threaded, hyper-pooled

#### open-grpc-1k-r25 (passed, 3 round(s))

Calibrated from warm-grpc-1k-c64 (passed): slowest plaintext throughput 656.0 calls/s; call deadline 1.228 s.

| Entry | Round | Status | Offered | Achieved | Cohort | Outcomes | Backlog at window end | Late starts (median, max delay) | p50 | p90 | p99 | p99.9 | max |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| hyper-pooled | 1 | passed | 164.0/s | 164.0/s | 1640 | completed 1640 | 0 queued, 0 in flight | 17 (4096.0 us, 17713.1 us) | 700.4 us | 913.4 us | 3424.3 us | - | 48961.9 us |
| hyper-pooled | 2 | passed | 164.0/s | 164.0/s | 1640 | completed 1640 | 0 queued, 0 in flight | 6 (1679.4 us, 2905.3 us) | 692.2 us | 876.5 us | 2244.6 us | - | 5468.6 us |
| hyper-pooled | 3 | passed | 164.0/s | 164.0/s | 1640 | completed 1640 | 0 queued, 0 in flight | 5 (1384.4 us, 2421.5 us) | 696.3 us | 884.7 us | 2261.0 us | - | 5542.3 us |
| threaded | 1 | passed | 164.0/s | 163.9/s | 1640 | completed 1640 | 0 queued, 1 in flight | 5 (2310.1 us, 2941.1 us) | 2572.3 us | 3113.0 us | 5013.5 us | - | 11961.4 us |
| threaded | 2 | passed | 164.0/s | 163.9/s | 1640 | completed 1640 | 0 queued, 1 in flight | 7 (2342.9 us, 3024.2 us) | 2572.3 us | 3145.7 us | 4554.8 us | - | 8813.5 us |
| threaded | 3 | passed | 164.0/s | 163.9/s | 1640 | completed 1640 | 0 queued, 1 in flight | 5 (1327.1 us, 2213.1 us) | 2506.8 us | 3031.0 us | 4489.2 us | - | 9485.2 us |

Latency is time to success from each call's intended start. A rank that unsuccessful calls reach shows "no success by the deadline". Achieved counts calls completed inside the window. The backlog counts arrivals due by the window's end that were still waiting for a worker (queued) or running (in flight) at that moment. A late start began more than 1 ms after its intended start.

Order by round: 1: hyper-pooled, threaded; 2: threaded, hyper-pooled; 3: hyper-pooled, threaded

#### open-grpc-1k-r50 (passed, 3 round(s))

| Entry | Round | Status | Offered | Achieved | Cohort | Outcomes | Backlog at window end | Late starts (median, max delay) | p50 | p90 | p99 | p99.9 | max |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| threaded | 1 | passed | 328.0/s | 327.9/s | 3280 | completed 3280 | 0 queued, 1 in flight | 18 (1318.9 us, 2871.5 us) | 2326.5 us | 2916.4 us | 8519.7 us | - | 15712.2 us |
| threaded | 2 | passed | 328.0/s | 327.9/s | 3280 | completed 3280 | 0 queued, 1 in flight | 23 (1417.2 us, 3046.7 us) | 2277.4 us | 2998.3 us | 9437.2 us | - | 14542.8 us |
| threaded | 3 | passed | 328.0/s | 327.9/s | 3280 | completed 3280 | 0 queued, 1 in flight | 67 (1540.1 us, 14850.1 us) | 2375.7 us | 3997.7 us | 25690.1 us | - | 63965.9 us |
| hyper-pooled | 1 | passed | 328.0/s | 327.9/s | 3280 | completed 3280 | 0 queued, 1 in flight | 12 (1237.0 us, 2023.4 us) | 659.5 us | 790.5 us | 2228.2 us | - | 6191.1 us |
| hyper-pooled | 2 | passed | 328.0/s | 327.9/s | 3280 | completed 3280 | 0 queued, 1 in flight | 9 (1785.9 us, 2033.8 us) | 651.3 us | 786.4 us | 2195.5 us | - | 6044.8 us |
| hyper-pooled | 3 | passed | 328.0/s | 327.9/s | 3280 | completed 3280 | 0 queued, 1 in flight | 57 (2768.9 us, 43498.1 us) | 688.1 us | 1065.0 us | 8847.4 us | - | 76614.7 us |

Latency is time to success from each call's intended start. A rank that unsuccessful calls reach shows "no success by the deadline". Achieved counts calls completed inside the window. The backlog counts arrivals due by the window's end that were still waiting for a worker (queued) or running (in flight) at that moment. A late start began more than 1 ms after its intended start.

Order by round: 1: threaded, hyper-pooled; 2: hyper-pooled, threaded; 3: threaded, hyper-pooled

#### open-grpc-1k-r75 (passed, 3 round(s))

| Entry | Round | Status | Offered | Achieved | Cohort | Outcomes | Backlog at window end | Late starts (median, max delay) | p50 | p90 | p99 | p99.9 | max |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| hyper-pooled | 1 | passed | 492.0/s | 491.9/s | 4920 | completed 4920 | 0 queued, 1 in flight | 11 (1744.9 us, 3600.0 us) | 593.9 us | 737.3 us | 2113.5 us | - | 6614.1 us |
| hyper-pooled | 2 | passed | 492.0/s | 491.9/s | 4920 | completed 4920 | 0 queued, 1 in flight | 13 (1703.9 us, 2424.8 us) | 589.8 us | 725.0 us | 1712.1 us | - | 6763.9 us |
| hyper-pooled | 3 | passed | 492.0/s | 491.9/s | 4920 | completed 4920 | 0 queued, 1 in flight | 12 (1777.7 us, 3212.1 us) | 593.9 us | 733.2 us | 2039.8 us | - | 9310.4 us |
| threaded | 1 | passed | 492.0/s | 491.3/s | 4920 | completed 4920 | 1 queued, 9 in flight | 1527 (1343.5 us, 15211.2 us) | 10289.2 us | 17563.6 us | 63963.1 us | - | 87780.2 us |
| threaded | 2 | passed | 492.0/s | 492.0/s | 4920 | completed 4920 | 0 queued, 4 in flight | 1658 (1302.5 us, 7045.4 us) | 10879.0 us | 17039.4 us | 29229.1 us | - | 37833.2 us |
| threaded | 3 | passed | 492.0/s | 491.9/s | 4920 | completed 4920 | 0 queued, 6 in flight | 1305 (1318.9 us, 11099.4 us) | 9830.4 us | 15925.2 us | 47710.2 us | - | 66156.4 us |

Latency is time to success from each call's intended start. A rank that unsuccessful calls reach shows "no success by the deadline". Achieved counts calls completed inside the window. The backlog counts arrivals due by the window's end that were still waiting for a worker (queued) or running (in flight) at that moment. A late start began more than 1 ms after its intended start.

Order by round: 1: hyper-pooled, threaded; 2: threaded, hyper-pooled; 3: threaded, hyper-pooled

### Go references

Each reference shows what loopback, this machine and the harness allowed for one wire topology with the Go peer on both sides. It says nothing about which side set a Ruby run's pace and suppresses no comparison.

| Group | Reference | Passed | Throughput | p50 | p99 | max |
| --- | --- | --- | --- | --- | --- | --- |
| warm-connect-16b-c1 | go:h2-plain-pooled | 3 | 5152/s [5152-5165] (n=3) | 186.4 us [186.4-187.4] (n=3) | 305.2 us [305.2-315.4] (n=3) | 3469.4 us [3302.5-5929.3] (n=3) |
| warm-connect-16b-c8 | go:h2-plain-pooled | 3 | 16465/s [16459-16581] (n=3) | 450.6 us [446.5-452.6] (n=3) | 1155.1 us [1155.1-1155.1] (n=3) | 8683.7 us [8363.3-9113.3] (n=3) |
| warm-connect-16b-c64 | go:h2-plain-pooled | 3 | 21480/s [19240-21846] (n=3) | 2834.4 us [2785.3-2965.5] (n=3) | 7176.2 us [6979.6-9830.4] (n=3) | 17918.8 us [16307.8-36244.7] (n=3) |
| warm-connect-1k-c1 | go:h2-plain-pooled | 5 | 4928/s [4899-4946] (n=5) | 197.6 us [195.6-198.7] (n=5) | 327.7 us [325.6-337.9] (n=5) | 3252.1 us [3215.7-5011.2] (n=5) |
| warm-connect-1k-c1 | go:h2-tls-pooled | 5 | 4755/s [4701-4777] (n=5) | 202.8 us [201.7-204.8] (n=5) | 342.0 us [337.9-362.5] (n=5) | 3200.7 us [3004.1-5361.8] (n=5) |
| warm-connect-1k-c8 | go:h2-plain-pooled | 5 | 14753/s [14579-14833] (n=5) | 499.7 us [497.7-503.8] (n=5) | 1318.9 us [1310.7-1409.0] (n=5) | 7494.8 us [6768.4-9753.1] (n=5) |
| warm-connect-1k-c8 | go:h2-tls-pooled | 5 | 14518/s [13438-14907] (n=5) | 507.9 us [497.7-514.0] (n=5) | 1474.6 us [1294.3-2474.0] (n=5) | 11070.4 us [6684.2-36821.8] (n=5) |
| warm-connect-1k-c64 | go:h2-plain-pooled | 5 | 18577/s [18102-18633] (n=5) | 3309.6 us [3309.6-3391.5] (n=5) | 7733.2 us [7602.2-7995.4] (n=5) | 15316.1 us [14984.2-18894.5] (n=5) |
| warm-connect-1k-c64 | go:h2-tls-pooled | 5 | 21187/s [21042-21214] (n=5) | 2916.4 us [2916.4-2932.7] (n=5) | 7012.4 us [6881.3-7176.2] (n=5) | 13902.0 us [12840.1-15251.9] (n=5) |
| warm-connect-64k-c1 | go:h2-plain-pooled | 3 | 3284/s [3254-3288] (n=3) | 286.7 us [286.7-288.8] (n=3) | 598.0 us [581.6-602.1] (n=3) | 6004.3 us [3808.5-18187.0] (n=3) |
| warm-connect-64k-c8 | go:h2-plain-pooled | 3 | 7853/s [7840-7906] (n=3) | 938.0 us [933.9-942.1] (n=3) | 2342.9 us [2310.1-2392.1] (n=3) | 7860.9 us [6869.5-9005.0] (n=3) |
| warm-connect-64k-c64 | go:h2-plain-pooled | 3 | 8866/s [8733-8873] (n=3) | 6619.1 us [6619.1-6651.9] (n=3) | 19136.5 us [19005.4-19267.6] (n=3) | 40143.5 us [34052.0-46199.4] (n=3) |
| warm-connect-1m-c1 | go:h2-plain-pooled | 3 | 573/s [570-586] (n=3) | 1646.6 us [1605.6-1646.6] (n=3) | 3751.9 us [3702.8-3817.5] (n=3) | 7054.8 us [6601.8-7163.8] (n=3) |
| warm-connect-1m-c8 | go:h2-plain-pooled | 3 | 821/s [808-825] (n=3) | 9175.0 us [9044.0-9175.0] (n=3) | 23461.9 us [22675.5-24117.2] (n=3) | 38579.5 us [36499.9-42079.8] (n=3) |
| warm-grpc-16b-c1 | go:h2-plain-pooled | 3 | 6003/s [5690-6018] (n=3) | 160.8 us [159.7-165.9] (n=3) | 268.3 us [264.2-331.8] (n=3) | 3397.8 us [3215.5-10825.5] (n=3) |
| warm-grpc-16b-c8 | go:h2-plain-pooled | 3 | 19275/s [19224-19381] (n=3) | 380.9 us [380.9-383.0] (n=3) | 1269.8 us [1245.2-1400.8] (n=3) | 9350.3 us [8504.0-11016.9] (n=3) |
| warm-grpc-16b-c64 | go:h2-plain-pooled | 3 | 25906/s [25540-25948] (n=3) | 2293.8 us [2261.0-2310.1] (n=3) | 7012.4 us [6946.8-7077.9] (n=3) | 13957.8 us [13791.3-16886.0] (n=3) |
| warm-grpc-1k-c1 | go:h2-plain-pooled | 5 | 5777/s [5698-5789] (n=5) | 165.9 us [164.9-167.9] (n=5) | 282.6 us [276.5-297.0] (n=5) | 3302.8 us [2897.9-21167.1] (n=5) |
| warm-grpc-1k-c1 | go:h2-tls-pooled | 5 | 5575/s [5491-5678] (n=5) | 172.0 us [169.0-174.1] (n=5) | 294.9 us [286.7-319.5] (n=5) | 3354.7 us [3227.0-4891.2] (n=5) |
| warm-grpc-1k-c8 | go:h2-plain-pooled | 5 | 16968/s [16825-17542] (n=5) | 434.2 us [428.0-438.3] (n=5) | 1458.2 us [1392.6-1466.4] (n=5) | 7971.6 us [7502.4-9832.2] (n=5) |
| warm-grpc-1k-c8 | go:h2-tls-pooled | 5 | 16989/s [16856-17199] (n=5) | 432.1 us [428.0-438.3] (n=5) | 1335.3 us [1294.3-1425.4] (n=5) | 9085.8 us [8294.1-14142.0] (n=5) |
| warm-grpc-1k-c64 | go:h2-plain-pooled | 5 | 21802/s [21463-21987] (n=5) | 2801.7 us [2785.3-2867.2] (n=5) | 7503.9 us [7405.6-7569.4] (n=5) | 14561.9 us [14030.0-15302.8] (n=5) |
| warm-grpc-1k-c64 | go:h2-tls-pooled | 5 | 21581/s [21179-21891] (n=5) | 2850.8 us [2801.7-2916.4] (n=5) | 7536.6 us [7372.8-7634.9] (n=5) | 13528.3 us [13272.7-14637.9] (n=5) |
| warm-grpc-64k-c1 | go:h2-plain-pooled | 3 | 2748/s [2718-2771] (n=3) | 346.1 us [346.1-350.2] (n=3) | 630.8 us [606.2-643.1] (n=3) | 5658.1 us [4173.4-7038.6] (n=3) |
| warm-grpc-64k-c8 | go:h2-plain-pooled | 3 | 5606/s [5582-5652] (n=3) | 1318.9 us [1318.9-1335.3] (n=3) | 3866.6 us [3801.1-4046.8] (n=3) | 8737.5 us [7786.8-33131.8] (n=3) |
| warm-grpc-64k-c64 | go:h2-plain-pooled | 3 | 5967/s [5963-5991] (n=3) | 10682.4 us [10551.3-10813.4] (n=3) | 19660.8 us [19398.7-21364.7] (n=3) | 30658.5 us [29208.0-39719.3] (n=3) |
| warm-grpc-1m-c1 | go:h2-plain-pooled | 3 | 440/s [438-441] (n=3) | 2195.5 us [2195.5-2211.8] (n=3) | 3620.9 us [3620.9-3702.8] (n=3) | 7101.5 us [5619.1-8965.5] (n=3) |
| warm-grpc-1m-c8 | go:h2-plain-pooled | 3 | 661/s [652-662] (n=3) | 11206.7 us [11075.6-11665.4] (n=3) | 30539.8 us [24772.6-31588.4] (n=3) | 48906.5 us [39914.3-51269.9] (n=3) |
| yjit-connect-1k-c1 | go:h2-plain-pooled (from warm-connect-1k-c1) | 5 | 4928/s [4899-4946] (n=5) | 197.6 us [195.6-198.7] (n=5) | 327.7 us [325.6-337.9] (n=5) | 3252.1 us [3215.7-5011.2] (n=5) |
| yjit-connect-1k-c8 | go:h2-plain-pooled (from warm-connect-1k-c8) | 5 | 14753/s [14579-14833] (n=5) | 499.7 us [497.7-503.8] (n=5) | 1318.9 us [1310.7-1409.0] (n=5) | 7494.8 us [6768.4-9753.1] (n=5) |
| yjit-grpc-1k-c1 | go:h2-plain-pooled (from warm-grpc-1k-c1) | 5 | 5777/s [5698-5789] (n=5) | 165.9 us [164.9-167.9] (n=5) | 282.6 us [276.5-297.0] (n=5) | 3302.8 us [2897.9-21167.1] (n=5) |
| yjit-grpc-1k-c8 | go:h2-plain-pooled (from warm-grpc-1k-c8) | 5 | 16968/s [16825-17542] (n=5) | 434.2 us [428.0-438.3] (n=5) | 1458.2 us [1392.6-1466.4] (n=5) | 7971.6 us [7502.4-9832.2] (n=5) |
| falcon-h1-16b-c1 | go:h1-plain-pooled | 5 | 7197/s [6714-7312] (n=5) | 132.1 us [130.6-137.2] (n=5) | 209.9 us [203.8-284.7] (n=5) | 4570.9 us [3744.2-22546.6] (n=5) |
| falcon-h1-16b-c8 | go:h1-plain-pooled | 5 | 26552/s [26234-26873] (n=5) | 226.3 us [224.3-228.4] (n=5) | 2490.4 us [2392.1-2572.3] (n=5) | 11526.0 us [10007.4-21798.2] (n=5) |
| fresh-connect-1k-c1 | go:h2-plain-per-call | 3 | 2541/s [2422-2575] (n=3) | 348.2 us [342.0-352.3] (n=3) | 671.7 us [643.1-909.3] (n=3) | 4706.4 us [3870.5-25932.3] (n=3) |
| fresh-connect-1k-c1 | go:h2-tls-per-call | 3 | 884/s [878-886] (n=3) | 1065.0 us [1056.8-1065.0] (n=3) | 1531.9 us [1515.5-1548.3] (n=3) | 4491.8 us [4359.0-5158.4] (n=3) |
| fresh-connect-1k-c1 | go:h1-plain-per-call | 3 | 3686/s [3674-3712] (n=3) | 238.6 us [236.5-238.6] (n=3) | 405.5 us [393.2-413.7] (n=3) | 3749.1 us [3461.2-5465.1] (n=3) |
| fresh-connect-1k-c1 | go:h1-tls-per-call | 3 | 987/s [982-989] (n=3) | 950.3 us [946.2-954.4] (n=3) | 1376.3 us [1368.1-1384.4] (n=3) | 4833.3 us [4418.6-5414.8] (n=3) |
| fresh-connect-1k-c1 | go:h2-plain-pooled | 3 | 4929/s [4906-4964] (n=3) | 197.6 us [195.6-197.6] (n=3) | 331.8 us [327.7-337.9] (n=3) | 3302.5 us [3141.5-3440.5] (n=3) |
| fresh-connect-1k-c1 | go:h2-tls-pooled | 3 | 4757/s [4740-4763] (n=3) | 202.8 us [201.7-202.8] (n=3) | 335.9 us [331.8-368.6] (n=3) | 3479.0 us [3303.2-3774.6] (n=3) |
| fresh-connect-1k-c8 | go:h2-plain-per-call | 3 | 7806/s [7589-7852] (n=3) | 839.7 us [831.5-860.2] (n=3) | 4063.2 us [4063.2-4128.8] (n=3) | 7948.0 us [7680.9-11817.0] (n=3) |
| fresh-connect-1k-c8 | go:h2-tls-per-call | 3 | 2771/s [2756-2785] (n=3) | 2654.2 us [2654.2-2687.0] (n=3) | 6783.0 us [6783.0-6946.8] (n=3) | 13180.6 us [13052.6-14055.6] (n=3) |
| fresh-connect-1k-c8 | go:h1-plain-per-call | 3 | 11873/s [11682-11889] (n=3) | 581.6 us [581.6-593.9] (n=3) | 2424.8 us [2359.3-2474.0] (n=3) | 7625.5 us [7298.5-17911.8] (n=3) |
| fresh-connect-1k-c8 | go:h1-tls-per-call | 3 | 3188/s [3166-3203] (n=3) | 2359.3 us [2342.9-2375.7] (n=3) | 5603.3 us [5472.3-6094.8] (n=3) | 12320.3 us [11959.3-12421.8] (n=3) |
| fresh-connect-1k-c8 | go:h2-plain-pooled | 3 | 14725/s [14310-14802] (n=3) | 501.8 us [499.7-510.0] (n=3) | 1327.1 us [1294.3-1400.8] (n=3) | 6694.2 us [6656.7-21038.2] (n=3) |
| fresh-connect-1k-c8 | go:h2-tls-pooled | 3 | 14707/s [12521-14995] (n=3) | 497.7 us [491.5-528.4] (n=3) | 1368.1 us [1310.7-2981.9] (n=3) | 11475.5 us [7907.0-27695.2] (n=3) |
| fresh-grpc-1k-c1 | go:h2-plain-per-call | 3 | 2810/s [2778-2834] (n=3) | 305.2 us [303.1-309.2] (n=3) | 688.1 us [684.0-700.4] (n=3) | 3529.2 us [3136.9-4006.1] (n=3) |
| fresh-grpc-1k-c1 | go:h2-tls-per-call | 3 | 884/s [869-884] (n=3) | 1056.8 us [1048.6-1065.0] (n=3) | 1605.6 us [1589.2-1654.8] (n=3) | 6603.9 us [4798.2-7752.7] (n=3) |
| fresh-grpc-1k-c1 | go:h2-plain-pooled | 3 | 5782/s [5740-5810] (n=3) | 166.9 us [165.9-166.9] (n=3) | 282.6 us [278.5-286.7] (n=3) | 3049.4 us [2969.9-3292.3] (n=3) |
| fresh-grpc-1k-c1 | go:h2-tls-pooled | 3 | 5603/s [5569-5627] (n=3) | 172.0 us [171.0-173.1] (n=3) | 286.7 us [286.7-288.8] (n=3) | 3113.2 us [3066.2-3260.2] (n=3) |
| fresh-grpc-1k-c8 | go:h2-plain-per-call | 3 | 7906/s [7746-8079] (n=3) | 843.8 us [835.6-856.1] (n=3) | 3981.3 us [3850.2-4014.1] (n=3) | 8054.3 us [7824.5-9082.4] (n=3) |
| fresh-grpc-1k-c8 | go:h2-tls-per-call | 3 | 2781/s [2742-2835] (n=3) | 2687.0 us [2654.2-2703.4] (n=3) | 6520.8 us [6160.4-6881.3] (n=3) | 12273.6 us [11732.1-13632.9] (n=3) |
| fresh-grpc-1k-c8 | go:h2-plain-pooled | 3 | 16846/s [16578-17107] (n=3) | 438.3 us [432.1-442.4] (n=3) | 1466.4 us [1400.8-1556.5] (n=3) | 7739.9 us [7601.8-9474.1] (n=3) |
| fresh-grpc-1k-c8 | go:h2-tls-pooled | 3 | 16559/s [16475-16890] (n=3) | 440.3 us [432.1-444.4] (n=3) | 1458.2 us [1392.6-1466.4] (n=3) | 7966.9 us [7815.1-10322.1] (n=3) |

### Attribution (declared pairs only)

| Group | Pair | A | B | Result |
| --- | --- | --- | --- | --- |
| warm-connect-1k-c1 | TLS | hyper-pooled 2973/s [2958-3013] (n=5) | hyper-pooled+tls 2850/s [2738-2898] (n=5) | TLS difference: ranges do not overlap: hyper-pooled higher by 4.3% (medians) |
| warm-connect-1k-c1 | TLS | threaded 1186/s [1066-1199] (n=5) | threaded+tls 1115/s [1104-1116] (n=5) | within the observed spread |
| warm-connect-1k-c8 | TLS | hyper-pooled 7069/s [6562-7219] (n=5) | hyper-pooled+tls 7041/s [6516-7121] (n=5) | within the observed spread |
| warm-connect-1k-c8 | TLS | threaded 1415/s [1166-1470] (n=5) | threaded+tls 1342/s [1280-1383] (n=5) | within the observed spread |
| warm-connect-1k-c64 | TLS | hyper-pooled 7246/s [7149-7327] (n=5) | hyper-pooled+tls 7259/s [6842-7318] (n=5) | within the observed spread |
| warm-connect-1k-c64 | TLS | threaded 1387/s [1372-1412] (n=5) | threaded+tls 1303/s [1283-1312] (n=5) | TLS difference: ranges do not overlap: threaded higher by 6.4% (medians) |
| warm-grpc-1k-c1 | TLS | threaded 479/s [475-482] (n=5) | threaded+tls 452/s [441-459] (n=5) | TLS difference: ranges do not overlap: threaded higher by 6.0% (medians) |
| warm-grpc-1k-c1 | TLS | hyper-pooled 2495/s [2482-2526] (n=5) | hyper-pooled+tls 2424/s [2348-2448] (n=5) | TLS difference: ranges do not overlap: hyper-pooled higher by 2.9% (medians) |
| warm-grpc-1k-c8 | TLS | hyper-pooled 3526/s [3470-3550] (n=5) | hyper-pooled+tls 3552/s [3435-3607] (n=5) | within the observed spread |
| warm-grpc-1k-c8 | TLS | threaded 604/s [591-615] (n=5) | threaded+tls 581/s [567-593] (n=5) | within the observed spread |
| warm-grpc-1k-c64 | TLS | hyper-pooled 3419/s [3286-3456] (n=5) | hyper-pooled+tls 3460/s [3419-3517] (n=5) | within the observed spread |
| warm-grpc-1k-c64 | TLS | threaded 660/s [646-684] (n=5) | threaded+tls 633/s [632-655] (n=5) | within the observed spread |
| fresh-connect-1k-c1 | TLS | hyper-per-call 1957/s [1957-1960] (n=3) | hyper-per-call+tls 886/s [886-902] (n=3) | TLS difference: ranges do not overlap: hyper-per-call higher by 120.8% (medians) |
| fresh-connect-1k-c1 | TLS | hyper-pooled 3007/s [2979-3037] (n=3) | hyper-pooled+tls 2873/s [2861-2889] (n=3) | TLS difference: ranges do not overlap: hyper-pooled higher by 4.7% (medians) |
| fresh-connect-1k-c1 | TLS | per-call 490/s [487-493] (n=3) | per-call+tls 288/s [288-293] (n=3) | TLS difference: ranges do not overlap: per-call higher by 70.1% (medians) |
| fresh-connect-1k-c1 | TLS | net-http 1706/s [1687-1728] (n=3) | net-http+tls 577/s [573-583] (n=3) | TLS difference: ranges do not overlap: net-http higher by 195.6% (medians) |
| fresh-connect-1k-c1 | connection mode | hyper-pooled 3007/s [2979-3037] (n=3) | hyper-per-call 1957/s [1957-1960] (n=3) | connection mode difference: ranges do not overlap: hyper-pooled higher by 53.6% (medians) |
| fresh-connect-1k-c1 | connection mode | hyper-pooled+tls 2873/s [2861-2889] (n=3) | hyper-per-call+tls 886/s [886-902] (n=3) | connection mode difference: ranges do not overlap: hyper-pooled+tls higher by 224.1% (medians) |
| fresh-connect-1k-c8 | TLS | hyper-per-call 4461/s [4455-4642] (n=3) | hyper-per-call+tls 2578/s [2387-2587] (n=3) | TLS difference: ranges do not overlap: hyper-per-call higher by 73.1% (medians) |
| fresh-connect-1k-c8 | TLS | per-call 464/s [462-472] (n=3) | per-call+tls 285/s [285-287] (n=3) | TLS difference: ranges do not overlap: per-call higher by 62.7% (medians) |
| fresh-connect-1k-c8 | TLS | net-http 1886/s [1846-1888] (n=3) | net-http+tls 638/s [632-653] (n=3) | TLS difference: ranges do not overlap: net-http higher by 195.5% (medians) |
| fresh-connect-1k-c8 | TLS | hyper-pooled 7027/s [7008-7423] (n=3) | hyper-pooled+tls 7155/s [7094-7313] (n=3) | within the observed spread |
| fresh-connect-1k-c8 | connection mode | hyper-pooled 7027/s [7008-7423] (n=3) | hyper-per-call 4461/s [4455-4642] (n=3) | connection mode difference: ranges do not overlap: hyper-pooled higher by 57.5% (medians) |
| fresh-connect-1k-c8 | connection mode | hyper-pooled+tls 7155/s [7094-7313] (n=3) | hyper-per-call+tls 2578/s [2387-2587] (n=3) | connection mode difference: ranges do not overlap: hyper-pooled+tls higher by 177.6% (medians) |
| fresh-grpc-1k-c1 | TLS | hyper-pooled 2491/s [2484-2519] (n=3) | hyper-pooled+tls 2391/s [2389-2545] (n=3) | within the observed spread |
| fresh-grpc-1k-c1 | TLS | hyper-per-call 1649/s [1641-1697] (n=3) | hyper-per-call+tls 821/s [816-823] (n=3) | TLS difference: ranges do not overlap: hyper-per-call higher by 100.8% (medians) |
| fresh-grpc-1k-c1 | TLS | per-call 297/s [292-302] (n=3) | per-call+tls 202/s [202-202] (n=3) | TLS difference: ranges do not overlap: per-call higher by 46.9% (medians) |
| fresh-grpc-1k-c1 | connection mode | hyper-pooled 2491/s [2484-2519] (n=3) | hyper-per-call 1649/s [1641-1697] (n=3) | connection mode difference: ranges do not overlap: hyper-pooled higher by 51.1% (medians) |
| fresh-grpc-1k-c1 | connection mode | hyper-pooled+tls 2391/s [2389-2545] (n=3) | hyper-per-call+tls 821/s [816-823] (n=3) | connection mode difference: ranges do not overlap: hyper-pooled+tls higher by 191.1% (medians) |
| fresh-grpc-1k-c8 | TLS | per-call 267/s [265-270] (n=3) | per-call+tls 191/s [188-197] (n=3) | TLS difference: ranges do not overlap: per-call higher by 39.6% (medians) |
| fresh-grpc-1k-c8 | TLS | hyper-pooled 3424/s [3411-3429] (n=3) | hyper-pooled+tls 3448/s [3446-3500] (n=3) | TLS difference: ranges do not overlap: hyper-pooled+tls higher by 0.7% (medians) |
| fresh-grpc-1k-c8 | TLS | hyper-per-call 2598/s [2584-2604] (n=3) | hyper-per-call+tls 1938/s [1900-1957] (n=3) | TLS difference: ranges do not overlap: hyper-per-call higher by 34.0% (medians) |
| fresh-grpc-1k-c8 | connection mode | hyper-pooled 3424/s [3411-3429] (n=3) | hyper-per-call 2598/s [2584-2604] (n=3) | connection mode difference: ranges do not overlap: hyper-pooled higher by 31.8% (medians) |
| fresh-grpc-1k-c8 | connection mode | hyper-pooled+tls 3448/s [3446-3500] (n=3) | hyper-per-call+tls 1938/s [1900-1957] (n=3) | connection mode difference: ranges do not overlap: hyper-pooled+tls higher by 77.9% (medians) |

### Connection evidence

| Group | Entry | Evidence | Status | Connections accepted | Opened in window | Calls never on the wire |
| --- | --- | --- | --- | --- | --- | --- |
| warm-connect-16b-c1 | threaded | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-connect-16b-c1 | hyper-pooled | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-connect-16b-c1 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-connect-16b-c8 | threaded | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-connect-16b-c8 | hyper-pooled | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-connect-16b-c8 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-connect-16b-c64 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-connect-16b-c64 | threaded | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-connect-16b-c64 | hyper-pooled | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-connect-1k-c1 | hyper-pooled+tls | server-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-connect-1k-c1 | threaded | server-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-connect-1k-c1 | hyper-pooled | server-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-connect-1k-c1 | go:h2-tls-pooled | port-paired | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-connect-1k-c1 | go:h2-plain-pooled | port-paired | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-connect-1k-c1 | threaded+tls | server-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-connect-1k-c8 | go:h2-tls-pooled | port-paired | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-connect-1k-c8 | go:h2-plain-pooled | port-paired | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-connect-1k-c8 | hyper-pooled | server-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-connect-1k-c8 | hyper-pooled+tls | server-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-connect-1k-c8 | threaded | server-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-connect-1k-c8 | threaded+tls | server-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-connect-1k-c64 | threaded | server-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-connect-1k-c64 | hyper-pooled+tls | server-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-connect-1k-c64 | threaded+tls | server-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-connect-1k-c64 | go:h2-plain-pooled | port-paired | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-connect-1k-c64 | hyper-pooled | server-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-connect-1k-c64 | go:h2-tls-pooled | port-paired | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-connect-64k-c1 | hyper-pooled | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-connect-64k-c1 | threaded | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-connect-64k-c1 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-connect-64k-c8 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-connect-64k-c8 | hyper-pooled | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-connect-64k-c8 | threaded | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-connect-64k-c64 | threaded | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-connect-64k-c64 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-connect-64k-c64 | hyper-pooled | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-connect-1m-c1 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-connect-1m-c1 | threaded | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-connect-1m-c1 | hyper-pooled | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-connect-1m-c8 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-connect-1m-c8 | threaded | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-connect-1m-c8 | hyper-pooled | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-grpc-16b-c1 | threaded | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-grpc-16b-c1 | hyper-pooled | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-grpc-16b-c1 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-grpc-16b-c8 | hyper-pooled | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-grpc-16b-c8 | threaded | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-grpc-16b-c8 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-grpc-16b-c64 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-grpc-16b-c64 | threaded | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-grpc-16b-c64 | hyper-pooled | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-grpc-1k-c1 | threaded | server-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-grpc-1k-c1 | hyper-pooled | server-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-grpc-1k-c1 | threaded+tls | server-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-grpc-1k-c1 | hyper-pooled+tls | server-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-grpc-1k-c1 | go:h2-tls-pooled | port-paired | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-grpc-1k-c1 | go:h2-plain-pooled | port-paired | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-grpc-1k-c8 | hyper-pooled | server-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-grpc-1k-c8 | hyper-pooled+tls | server-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-grpc-1k-c8 | threaded+tls | server-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-grpc-1k-c8 | threaded | server-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-grpc-1k-c8 | go:h2-tls-pooled | port-paired | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-grpc-1k-c8 | go:h2-plain-pooled | port-paired | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-grpc-1k-c64 | threaded | server-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-grpc-1k-c64 | hyper-pooled+tls | server-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-grpc-1k-c64 | hyper-pooled | server-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-grpc-1k-c64 | go:h2-tls-pooled | port-paired | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-grpc-1k-c64 | threaded+tls | server-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-grpc-1k-c64 | go:h2-plain-pooled | port-paired | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-grpc-64k-c1 | hyper-pooled | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-grpc-64k-c1 | threaded | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-grpc-64k-c1 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-grpc-64k-c8 | hyper-pooled | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-grpc-64k-c8 | threaded | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-grpc-64k-c8 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-grpc-64k-c64 | hyper-pooled | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-grpc-64k-c64 | threaded | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-grpc-64k-c64 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-grpc-1m-c1 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-grpc-1m-c1 | threaded | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-grpc-1m-c1 | hyper-pooled | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-grpc-1m-c8 | hyper-pooled | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-grpc-1m-c8 | threaded | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-grpc-1m-c8 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| contention-connect-16b-c1-tsdefault | hyper-pooled | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| contention-connect-16b-c1-tsdefault | threaded | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| contention-connect-16b-c1-ts10 | hyper-pooled | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| contention-connect-16b-c1-ts10 | threaded | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| contention-connect-16b-c8-tsdefault | threaded | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| contention-connect-16b-c8-tsdefault | hyper-pooled | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| contention-connect-16b-c8-ts10 | threaded | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| contention-connect-16b-c8-ts10 | hyper-pooled | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| yjit-connect-1k-c1 | hyper-pooled | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| yjit-connect-1k-c1 | threaded | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| yjit-connect-1k-c8 | threaded | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| yjit-connect-1k-c8 | hyper-pooled | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| yjit-grpc-1k-c1 | hyper-pooled | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| yjit-grpc-1k-c1 | threaded | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| yjit-grpc-1k-c8 | hyper-pooled | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| yjit-grpc-1k-c8 | threaded | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| falcon-h1-16b-c1 | falcon-native-no-watcher | driver-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| falcon-h1-16b-c1 | falcon-native | driver-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| falcon-h1-16b-c1 | go:h1-plain-pooled | port-paired | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| falcon-h1-16b-c8 | falcon-native-no-watcher | driver-side | {"passed" => 5} | [9, 8, 9, 9, 9] | [0, 0, 0, 0, 0] | 0 |
| falcon-h1-16b-c8 | falcon-native | driver-side | {"passed" => 5} | [8, 8, 8, 8, 9] | [0, 0, 0, 0, 0] | 0 |
| falcon-h1-16b-c8 | go:h1-plain-pooled | port-paired | {"passed" => 5} | [11, 10, 8, 8, 9] | [0, 0, 0, 0, 0] | 0 |
| first-call-connect | per-call+tls | server-side | {"passed" => 3} | [20, 20, 20] | [0, 0, 0] | 0 |
| first-call-connect | threaded | server-side | {"passed" => 3} | [20, 20, 20] | [0, 0, 0] | 0 |
| first-call-connect | hyper-per-call | server-side | {"passed" => 3} | [20, 20, 20] | [0, 0, 0] | 0 |
| first-call-connect | hyper-per-call+tls | server-side | {"passed" => 3} | [20, 20, 20] | [0, 0, 0] | 0 |
| first-call-connect | net-http | server-side | {"passed" => 3} | [20, 20, 20] | [0, 0, 0] | 0 |
| first-call-connect | per-call | server-side | {"passed" => 3} | [20, 20, 20] | [0, 0, 0] | 0 |
| first-call-connect | hyper-pooled | server-side | {"passed" => 3} | [20, 20, 20] | [0, 0, 0] | 0 |
| first-call-connect | threaded+tls | server-side | {"passed" => 3} | [20, 20, 20] | [0, 0, 0] | 0 |
| first-call-connect | hyper-pooled+tls | server-side | {"passed" => 3} | [20, 20, 20] | [0, 0, 0] | 0 |
| first-call-connect | net-http+tls | server-side | {"passed" => 3} | [20, 20, 20] | [0, 0, 0] | 0 |
| first-call-grpc | threaded+tls | server-side | {"passed" => 3} | [20, 20, 20] | [0, 0, 0] | 0 |
| first-call-grpc | per-call | server-side | {"passed" => 3} | [20, 20, 20] | [0, 0, 0] | 0 |
| first-call-grpc | hyper-pooled+tls | server-side | {"passed" => 3} | [20, 20, 20] | [0, 0, 0] | 0 |
| first-call-grpc | per-call+tls | server-side | {"passed" => 3} | [20, 20, 20] | [0, 0, 0] | 0 |
| first-call-grpc | hyper-pooled | server-side | {"passed" => 3} | [20, 20, 20] | [0, 0, 0] | 0 |
| first-call-grpc | hyper-per-call+tls | server-side | {"passed" => 3} | [20, 20, 20] | [0, 0, 0] | 0 |
| first-call-grpc | hyper-per-call | server-side | {"passed" => 3} | [20, 20, 20] | [0, 0, 0] | 0 |
| first-call-grpc | threaded | server-side | {"passed" => 3} | [20, 20, 20] | [0, 0, 0] | 0 |
| fresh-connect-1k-c1 | hyper-per-call+tls | server-side | {"passed" => 3} | [13514, 13217, 13298] | [9015, 8857, 8864] | 0 |
| fresh-connect-1k-c1 | net-http | server-side | {"passed" => 3} | [25839, 25252, 25559] | [17277, 16872, 17057] | 0 |
| fresh-connect-1k-c1 | hyper-pooled+tls | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| fresh-connect-1k-c1 | go:h2-tls-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| fresh-connect-1k-c1 | go:h2-plain-per-call | port-paired | {"passed" => 3} | [34492, 38226, 38799] | [24215, 25411, 25752] | 0 |
| fresh-connect-1k-c1 | hyper-per-call | server-side | {"passed" => 3} | [28823, 29345, 29252] | [19598, 19567, 19574] | 0 |
| fresh-connect-1k-c1 | go:h2-tls-per-call | port-paired | {"passed" => 3} | [13246, 13153, 13176] | [8865, 8785, 8842] | 0 |
| fresh-connect-1k-c1 | per-call+tls | server-side | {"passed" => 3} | [4335, 4286, 4394] | [2880, 2877, 2926] | 0 |
| fresh-connect-1k-c1 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| fresh-connect-1k-c1 | per-call | server-side | {"passed" => 3} | [7311, 7228, 7378] | [4900, 4866, 4931] | 0 |
| fresh-connect-1k-c1 | hyper-pooled | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| fresh-connect-1k-c1 | go:h1-tls-per-call | port-paired | {"passed" => 3} | [14817, 14749, 14737] | [9889, 9866, 9825] | 0 |
| fresh-connect-1k-c1 | net-http+tls | server-side | {"passed" => 3} | [8561, 8657, 8731] | [5731, 5770, 5828] | 0 |
| fresh-connect-1k-c1 | go:h1-plain-per-call | port-paired | {"passed" => 3} | [55227, 54783, 55567] | [36862, 36736, 37122] | 0 |
| fresh-connect-1k-c8 | hyper-per-call | server-side | {"passed" => 3} | [67248, 67150, 69705] | [44615, 44546, 46415] | 0 |
| fresh-connect-1k-c8 | go:h2-tls-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| fresh-connect-1k-c8 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| fresh-connect-1k-c8 | hyper-per-call+tls | server-side | {"passed" => 3} | [35984, 38566, 38745] | [23868, 25778, 25875] | 0 |
| fresh-connect-1k-c8 | go:h1-tls-per-call | port-paired | {"passed" => 3} | [46890, 47602, 47481] | [31656, 32034, 31880] | 0 |
| fresh-connect-1k-c8 | go:h1-plain-per-call | port-paired | {"passed" => 3} | [174238, 176820, 176142] | [116821, 118727, 118888] | 0 |
| fresh-connect-1k-c8 | net-http | server-side | {"passed" => 3} | [27713, 28174, 28211] | [18465, 18877, 18864] | 0 |
| fresh-connect-1k-c8 | go:h2-tls-per-call | port-paired | {"passed" => 3} | [40954, 41281, 41240] | [27558, 27846, 27712] | 0 |
| fresh-connect-1k-c8 | per-call | server-side | {"passed" => 3} | [6930, 6895, 7140] | [4635, 4616, 4724] | 0 |
| fresh-connect-1k-c8 | per-call+tls | server-side | {"passed" => 3} | [4284, 4262, 4316] | [2848, 2849, 2874] | 0 |
| fresh-connect-1k-c8 | net-http+tls | server-side | {"passed" => 3} | [9466, 9559, 9759] | [6325, 6383, 6526] | 0 |
| fresh-connect-1k-c8 | hyper-pooled+tls | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| fresh-connect-1k-c8 | go:h2-plain-per-call | port-paired | {"passed" => 3} | [112313, 115278, 116047] | [75885, 78058, 78517] | 0 |
| fresh-connect-1k-c8 | hyper-pooled | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| fresh-grpc-1k-c1 | hyper-per-call | server-side | {"passed" => 3} | [24664, 25693, 24581] | [16492, 16967, 16414] | 0 |
| fresh-grpc-1k-c1 | hyper-pooled+tls | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| fresh-grpc-1k-c1 | go:h2-tls-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| fresh-grpc-1k-c1 | per-call | server-side | {"passed" => 3} | [4397, 4517, 4473] | [2920, 3024, 2972] | 0 |
| fresh-grpc-1k-c1 | go:h2-plain-per-call | port-paired | {"passed" => 3} | [41777, 42685, 42203] | [27782, 28342, 28104] | 0 |
| fresh-grpc-1k-c1 | hyper-per-call+tls | server-side | {"passed" => 3} | [12300, 12296, 12268] | [8213, 8162, 8232] | 0 |
| fresh-grpc-1k-c1 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| fresh-grpc-1k-c1 | go:h2-tls-per-call | port-paired | {"passed" => 3} | [13264, 13302, 13131] | [8840, 8842, 8693] | 0 |
| fresh-grpc-1k-c1 | per-call+tls | server-side | {"passed" => 3} | [3032, 3034, 3005] | [2023, 2020, 2024] | 0 |
| fresh-grpc-1k-c1 | hyper-pooled | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| fresh-grpc-1k-c8 | per-call+tls | server-side | {"passed" => 3} | [2866, 2968, 2808] | [1909, 1973, 1881] | 0 |
| fresh-grpc-1k-c8 | hyper-pooled | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| fresh-grpc-1k-c8 | per-call | server-side | {"passed" => 3} | [3906, 4033, 4050] | [2647, 2667, 2698] | 0 |
| fresh-grpc-1k-c8 | hyper-per-call | server-side | {"passed" => 3} | [38972, 39039, 38948] | [25976, 26041, 25842] | 0 |
| fresh-grpc-1k-c8 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| fresh-grpc-1k-c8 | hyper-pooled+tls | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| fresh-grpc-1k-c8 | go:h2-tls-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| fresh-grpc-1k-c8 | hyper-per-call+tls | server-side | {"passed" => 3} | [29259, 28527, 28956] | [19572, 18998, 19380] | 0 |
| fresh-grpc-1k-c8 | go:h2-plain-per-call | port-paired | {"passed" => 3} | [119760, 115113, 117637] | [80791, 77463, 79053] | 0 |
| fresh-grpc-1k-c8 | go:h2-tls-per-call | port-paired | {"passed" => 3} | [41391, 40640, 41974] | [27810, 27414, 28348] | 0 |
| open-connect-1k-r25 | hyper-pooled | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| open-connect-1k-r25 | threaded | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| open-connect-1k-r50 | threaded | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| open-connect-1k-r50 | hyper-pooled | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| open-connect-1k-r75 | threaded | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| open-connect-1k-r75 | hyper-pooled | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| open-grpc-1k-r25 | hyper-pooled | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| open-grpc-1k-r25 | threaded | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| open-grpc-1k-r50 | threaded | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| open-grpc-1k-r50 | hyper-pooled | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| open-grpc-1k-r75 | hyper-pooled | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| open-grpc-1k-r75 | threaded | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |

Server-side evidence cannot detect a swap between two overlapping per-call calls, since a Ruby client cannot report its local port (contract R1).

### Resource intervals

| Group | Role | Sides | Largest start skew | Largest end skew | Widest read |
| --- | --- | --- | --- | --- | --- |
| warm-connect-16b-c1 | client | 9 | 0.274 ms | 0.311 ms | 0.023 ms |
| warm-connect-16b-c1 | server | 9 | 0.664 ms | 1.300 ms | 0.008 ms |
| warm-connect-16b-c8 | client | 9 | 3.608 ms | 2.650 ms | 0.025 ms |
| warm-connect-16b-c8 | server | 9 | 0.878 ms | 0.982 ms | 0.005 ms |
| warm-connect-16b-c64 | client | 9 | 30.602 ms | 23.214 ms | 0.030 ms |
| warm-connect-16b-c64 | server | 9 | 1.446 ms | 0.359 ms | 0.012 ms |
| warm-connect-1k-c1 | client | 30 | 0.505 ms | 0.358 ms | 0.030 ms |
| warm-connect-1k-c1 | server | 30 | 1.022 ms | 1.063 ms | 0.009 ms |
| warm-connect-1k-c8 | client | 30 | 5.918 ms | 2.929 ms | 0.030 ms |
| warm-connect-1k-c8 | server | 30 | 1.498 ms | 2.625 ms | 0.006 ms |
| warm-connect-1k-c64 | client | 30 | 39.402 ms | 33.673 ms | 0.052 ms |
| warm-connect-1k-c64 | server | 30 | 1.064 ms | 1.935 ms | 2.066 ms |
| warm-connect-64k-c1 | client | 9 | 0.442 ms | 0.332 ms | 0.024 ms |
| warm-connect-64k-c1 | server | 9 | 0.433 ms | 0.759 ms | 0.007 ms |
| warm-connect-64k-c8 | client | 9 | 7.047 ms | 2.186 ms | 0.043 ms |
| warm-connect-64k-c8 | server | 9 | 0.490 ms | 0.341 ms | 0.004 ms |
| warm-connect-64k-c64 | client | 9 | 43.847 ms | 24.654 ms | 0.036 ms |
| warm-connect-64k-c64 | server | 9 | 2.067 ms | 0.335 ms | 0.012 ms |
| warm-connect-1m-c1 | client | 9 | 1.119 ms | 5.372 ms | 0.033 ms |
| warm-connect-1m-c1 | server | 9 | 0.541 ms | 1.019 ms | 0.004 ms |
| warm-connect-1m-c8 | client | 9 | 22.976 ms | 5.282 ms | 0.034 ms |
| warm-connect-1m-c8 | server | 9 | 1.030 ms | 0.134 ms | 0.006 ms |
| warm-grpc-16b-c1 | client | 9 | 0.310 ms | 0.237 ms | 0.021 ms |
| warm-grpc-16b-c1 | server | 9 | 1.018 ms | 1.057 ms | 0.003 ms |
| warm-grpc-16b-c8 | client | 9 | 1.740 ms | 0.724 ms | 1.280 ms |
| warm-grpc-16b-c8 | server | 9 | 0.793 ms | 0.546 ms | 0.004 ms |
| warm-grpc-16b-c64 | client | 9 | 7.462 ms | 11.020 ms | 0.028 ms |
| warm-grpc-16b-c64 | server | 9 | 0.875 ms | 0.880 ms | 0.011 ms |
| warm-grpc-1k-c1 | client | 30 | 0.423 ms | 0.461 ms | 0.029 ms |
| warm-grpc-1k-c1 | server | 30 | 1.003 ms | 1.007 ms | 0.008 ms |
| warm-grpc-1k-c8 | client | 30 | 1.784 ms | 1.708 ms | 0.039 ms |
| warm-grpc-1k-c8 | server | 30 | 0.786 ms | 0.810 ms | 0.004 ms |
| warm-grpc-1k-c64 | client | 30 | 14.668 ms | 16.270 ms | 2.014 ms |
| warm-grpc-1k-c64 | server | 30 | 0.873 ms | 1.289 ms | 0.016 ms |
| warm-grpc-64k-c1 | client | 9 | 0.828 ms | 0.292 ms | 0.028 ms |
| warm-grpc-64k-c1 | server | 9 | 0.501 ms | 0.564 ms | 0.003 ms |
| warm-grpc-64k-c8 | client | 9 | 1.450 ms | 1.463 ms | 0.035 ms |
| warm-grpc-64k-c8 | server | 9 | 0.755 ms | 0.500 ms | 0.010 ms |
| warm-grpc-64k-c64 | client | 9 | 10.122 ms | 23.179 ms | 0.034 ms |
| warm-grpc-64k-c64 | server | 9 | 0.909 ms | 0.094 ms | 0.004 ms |
| warm-grpc-1m-c1 | client | 9 | 1.197 ms | 0.259 ms | 0.027 ms |
| warm-grpc-1m-c1 | server | 9 | 0.282 ms | 0.688 ms | 0.010 ms |
| warm-grpc-1m-c8 | client | 9 | 1.134 ms | 4.568 ms | 0.030 ms |
| warm-grpc-1m-c8 | server | 9 | 0.612 ms | 0.679 ms | 0.004 ms |
| contention-connect-16b-c1-tsdefault | client | 6 | 364.054 ms | 473.306 ms | 0.039 ms |
| contention-connect-16b-c1-tsdefault | server | 6 | 1.282 ms | 2.194 ms | 0.005 ms |
| contention-connect-16b-c1-ts10 | client | 6 | 40.215 ms | 114.597 ms | 0.035 ms |
| contention-connect-16b-c1-ts10 | server | 6 | 1.044 ms | 1.055 ms | 0.005 ms |
| contention-connect-16b-c8-tsdefault | client | 6 | 386.411 ms | 878.822 ms | 0.041 ms |
| contention-connect-16b-c8-tsdefault | server | 6 | 2.383 ms | 2.397 ms | 0.007 ms |
| contention-connect-16b-c8-ts10 | client | 6 | 38.070 ms | 121.600 ms | 0.034 ms |
| contention-connect-16b-c8-ts10 | server | 6 | 1.009 ms | 0.959 ms | 0.005 ms |
| yjit-connect-1k-c1 | client | 6 | 0.407 ms | 0.242 ms | 0.033 ms |
| yjit-connect-1k-c1 | server | 6 | 1.098 ms | 0.906 ms | 0.003 ms |
| yjit-connect-1k-c8 | client | 6 | 3.791 ms | 2.783 ms | 0.039 ms |
| yjit-connect-1k-c8 | server | 6 | 0.161 ms | 0.235 ms | 0.003 ms |
| yjit-grpc-1k-c1 | client | 6 | 0.402 ms | 0.262 ms | 0.028 ms |
| yjit-grpc-1k-c1 | server | 6 | 0.845 ms | 0.145 ms | 0.003 ms |
| yjit-grpc-1k-c8 | client | 6 | 1.127 ms | 1.080 ms | 0.048 ms |
| yjit-grpc-1k-c8 | server | 6 | 0.198 ms | 0.401 ms | 0.004 ms |
| falcon-h1-16b-c1 | client | 15 | 0.412 ms | 1.187 ms | 0.013 ms |
| falcon-h1-16b-c1 | server | 15 | 1.104 ms | 1.038 ms | 0.077 ms |
| falcon-h1-16b-c8 | client | 15 | 2.187 ms | 0.678 ms | 0.167 ms |
| falcon-h1-16b-c8 | server | 15 | 103.009 ms | 1.848 ms | 0.085 ms |
| fresh-connect-1k-c1 | client | 42 | 0.930 ms | 1.436 ms | 0.030 ms |
| fresh-connect-1k-c1 | server | 42 | 0.846 ms | 1.030 ms | 0.014 ms |
| fresh-connect-1k-c8 | client | 42 | 4.982 ms | 3.315 ms | 0.192 ms |
| fresh-connect-1k-c8 | server | 42 | 1.264 ms | 0.448 ms | 0.023 ms |
| fresh-grpc-1k-c1 | client | 30 | 1.636 ms | 0.489 ms | 0.028 ms |
| fresh-grpc-1k-c1 | server | 30 | 0.679 ms | 1.047 ms | 0.003 ms |
| fresh-grpc-1k-c8 | client | 30 | 3.167 ms | 2.177 ms | 2.629 ms |
| fresh-grpc-1k-c8 | server | 30 | 0.438 ms | 0.664 ms | 0.881 ms |
| open-connect-1k-r25 | client | 6 | 0.220 ms | 5.477 ms | 0.045 ms |
| open-connect-1k-r25 | server | 6 | 1.019 ms | 0.985 ms | 0.003 ms |
| open-connect-1k-r50 | client | 6 | 0.128 ms | 5.898 ms | 0.056 ms |
| open-connect-1k-r50 | server | 6 | 0.743 ms | 0.397 ms | 0.003 ms |
| open-connect-1k-r75 | client | 6 | 0.371 ms | 5.856 ms | 0.050 ms |
| open-connect-1k-r75 | server | 6 | 0.671 ms | 0.512 ms | 0.002 ms |
| open-grpc-1k-r25 | client | 6 | 1.965 ms | 0.209 ms | 0.052 ms |
| open-grpc-1k-r25 | server | 6 | 0.704 ms | 1.021 ms | 0.003 ms |
| open-grpc-1k-r50 | client | 6 | 0.340 ms | 2.614 ms | 0.050 ms |
| open-grpc-1k-r50 | server | 6 | 0.791 ms | 0.808 ms | 0.003 ms |
| open-grpc-1k-r75 | client | 6 | 0.489 ms | 8.037 ms | 0.037 ms |
| open-grpc-1k-r75 | server | 6 | 0.362 ms | 0.685 ms | 0.003 ms |

Each side reads its CPU clock, GC counters and own counters at both window marks in one bracket and places them at the bracket's midpoint; skew is that point minus the nominal boundary.

### Failures

None.

## Ruby 4.0.9

### Primary comparisons on Ruby 4.0.9

14 primary comparison(s) on this Ruby. A difference is reported only when the two variants' ranges across rounds do not overlap. Range overlap is a descriptive rule, not a significance test. No comparison claims anything below 3 rounds, and a primary comparison below 5 rounds is exploratory, with no finding.

| Group | Metric | A | B | Verdict |
| --- | --- | --- | --- | --- |
| warm-connect-1k-c1 | throughput | hyper-pooled 3070 calls/s [3067-3117] (n=5) | threaded 1215 calls/s [1202-1220] (n=5) | ranges do not overlap: hyper-pooled higher by 152.7% (medians) |
| warm-connect-1k-c1 | throughput | hyper-pooled+tls 2894 calls/s [2814-2946] (n=5) | threaded+tls 1136 calls/s [1127-1153] (n=5) | ranges do not overlap: hyper-pooled+tls higher by 154.8% (medians) |
| warm-connect-1k-c8 | throughput | hyper-pooled 7595 calls/s [7514-7674] (n=5) | threaded 1479 calls/s [1462-1502] (n=5) | ranges do not overlap: hyper-pooled higher by 413.4% (medians) |
| warm-connect-1k-c8 | throughput | hyper-pooled+tls 7587 calls/s [7545-7678] (n=5) | threaded+tls 1378 calls/s [1352-1398] (n=5) | ranges do not overlap: hyper-pooled+tls higher by 450.4% (medians) |
| warm-connect-1k-c64 | throughput | hyper-pooled 7734 calls/s [7673-7811] (n=5) | threaded 1452 calls/s [1432-1457] (n=5) | ranges do not overlap: hyper-pooled higher by 432.7% (medians) |
| warm-connect-1k-c64 | throughput | hyper-pooled+tls 7673 calls/s [7629-7834] (n=5) | threaded+tls 1355 calls/s [1349-1362] (n=5) | ranges do not overlap: hyper-pooled+tls higher by 466.4% (medians) |
| warm-grpc-1k-c1 | throughput | hyper-pooled 2660 calls/s [2578-2750] (n=5) | threaded 489 calls/s [460-505] (n=5) | ranges do not overlap: hyper-pooled higher by 443.8% (medians) |
| warm-grpc-1k-c1 | throughput | hyper-pooled+tls 2562 calls/s [2491-2650] (n=5) | threaded+tls 461 calls/s [442-483] (n=5) | ranges do not overlap: hyper-pooled+tls higher by 455.6% (medians) |
| warm-grpc-1k-c8 | throughput | hyper-pooled 3839 calls/s [3734-3998] (n=5) | threaded 615 calls/s [606-620] (n=5) | ranges do not overlap: hyper-pooled higher by 524.4% (medians) |
| warm-grpc-1k-c8 | throughput | hyper-pooled+tls 3834 calls/s [3764-3902] (n=5) | threaded+tls 589 calls/s [578-594] (n=5) | ranges do not overlap: hyper-pooled+tls higher by 551.2% (medians) |
| warm-grpc-1k-c64 | throughput | hyper-pooled 3732 calls/s [3656-3787] (n=5) | threaded 707 calls/s [694-720] (n=5) | ranges do not overlap: hyper-pooled higher by 427.9% (medians) |
| warm-grpc-1k-c64 | throughput | hyper-pooled+tls 3762 calls/s [3738-3808] (n=5) | threaded+tls 672 calls/s [668-688] (n=5) | ranges do not overlap: hyper-pooled+tls higher by 459.6% (medians) |
| falcon-h1-16b-c1 | server CPU per 1,000 calls | falcon-native 0.3935 CPU s/1000 calls [0.3903-0.4041] (n=5) | falcon-native-no-watcher 0.3708 CPU s/1000 calls [0.3569-0.3767] (n=5) | ranges do not overlap: falcon-native higher by 6.1% (medians) |
| falcon-h1-16b-c8 | server CPU per 1,000 calls | falcon-native 0.3075 CPU s/1000 calls [0.2984-0.3153] (n=5) | falcon-native-no-watcher 0.2883 CPU s/1000 calls [0.2857-0.2917] (n=5) | ranges do not overlap: falcon-native higher by 6.6% (medians) |

### Results

Medians across rounds with [minimum-maximum]. p99 needs at least 1000 calls in a run and p99.9 at least 10000; max is each run's slowest call. CPU-contention groups show p50 only and no maximum, CPU, GC or allocation figures. Throughput and latency count the nominal window; CPU, GC and allocations per call count each side's resource interval (see Resource intervals).

#### warm-connect-16b-c1 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | CPU per 1,000 calls | Allocations per call | Peak sampled RSS | VmHWM | Checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| threaded | 3/3 | 12097 [11735-12254] (n=3) | 1210/s [1174-1225] (n=3) | 782.3 us [774.1-806.9] (n=3) | 946.2 us [929.8-974.8] (n=3) | 1392.6 us [1335.3-1507.3] (n=3) | 3260.4 us [3211.3-3375.1] (n=3) | 5204.7 us [4813.0-6756.2] (n=3) | 0.7933 s [0.7832-0.8155] (n=3) | 576.1 [576.1-576.2] (n=3) | 49200 kB [48972-49208] (n=3) | 49444 kB [49132-49452] (n=3) (window) | 133 ns [119-134] (n=3) per call |
| hyper-pooled | 3/3 | 31539 [31328-31701] (n=3) | 3154/s [3133-3170] (n=3) | 301.1 us [301.1-305.2] (n=3) | 358.4 us [354.3-358.4] (n=3) | 643.1 us [643.1-647.2] (n=3) | 1196.0 us [1187.8-1343.5] (n=3) | 3601.9 us [3172.3-5376.5] (n=3) | 0.2462 s [0.2457-0.2482] (n=3) | 152.0 [152.0-152.0] (n=3) | 41048 kB [41044-41120] (n=3) | 41236 kB [41232-41304] (n=3) (window) | 125 ns [111-128] (n=3) per call |

Note: hyper's native (Rust) memory appears only in RSS; GC and allocation counters do not see it.
Note: closed-loop throughput counts calls completed inside the window.

Order by round: 1: threaded, hyper-pooled, go:h2-plain-pooled; 2: hyper-pooled, go:h2-plain-pooled, threaded; 3: go:h2-plain-pooled, threaded, hyper-pooled

#### warm-connect-16b-c8 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | CPU per 1,000 calls | Allocations per call | Peak sampled RSS | VmHWM | Checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| threaded | 3/3 | 15161 [15112-15445] (n=3) | 1516/s [1511-1544] (n=3) | 5144.6 us [5046.3-5177.3] (n=3) | 5996.5 us [5865.5-6029.3] (n=3) | 8290.3 us [8126.5-8454.1] (n=3) | 10616.8 us [10354.7-10682.4] (n=3) | 15380.0 us [14225.8-16662.9] (n=3) | 0.6639 s [0.6531-0.6657] (n=3) | 564.9 [564.9-565.0] (n=3) | 49652 kB [49632-49776] (n=3) | 49948 kB [49908-50088] (n=3) (window) | 142 ns [126-168] (n=3) per call |
| hyper-pooled | 3/3 | 79776 [79330-80455] (n=3) | 7978/s [7933-8046] (n=3) | 950.3 us [950.3-962.6] (n=3) | 1302.5 us [1294.3-1310.7] (n=3) | 1744.9 us [1736.7-1802.2] (n=3) | 3211.3 us [2900.0-3784.7] (n=3) | 5523.3 us [5124.1-9790.4] (n=3) | 0.1957 s [0.1953-0.1975] (n=3) | 152.0 [152.0-152.0] (n=3) | 46700 kB [46508-46764] (n=3) | 46984 kB [46796-47052] (n=3) (window) | 116 ns [113-120] (n=3) per call |

Note: hyper's native (Rust) memory appears only in RSS; GC and allocation counters do not see it.
Note: closed-loop throughput counts calls completed inside the window.

Order by round: 1: threaded, hyper-pooled, go:h2-plain-pooled; 2: hyper-pooled, go:h2-plain-pooled, threaded; 3: go:h2-plain-pooled, threaded, hyper-pooled

#### warm-connect-16b-c64 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | CPU per 1,000 calls | Allocations per call | Peak sampled RSS | VmHWM | Checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| threaded | 3/3 | 14695 [14633-15029] (n=3) | 1470/s [1463-1503] (n=3) | 43253.8 us [41943.0-43515.9] (n=3) | 46923.8 us [45875.2-46923.8] (n=3) | 54526.0 us [53477.4-57147.4] (n=3) | 73924.6 us [59506.7-77070.3] (n=3) | 83899.5 us [80693.7-88620.6] (n=3) | 0.6872 s [0.6716-0.6902] (n=3) | 569.6 [569.3-570.5] (n=3) | 55108 kB [54904-58036] (n=3) | 55036 kB [55032-57980] (n=3) (window) | 121 ns [119-133] (n=3) per call |
| hyper-pooled | 3/3 | 82477 [82121-83165] (n=3) | 8248/s [8212-8316] (n=3) | 7569.4 us [7471.1-7569.4] (n=3) | 9044.0 us [8912.9-9044.0] (n=3) | 11206.7 us [11206.7-11534.3] (n=3) | 14876.7 us [12255.2-15007.7] (n=3) | 17543.0 us [16316.5-20460.3] (n=3) | 0.1922 s [0.1909-0.1928] (n=3) | 152.0 [152.0-152.0] (n=3) | 54188 kB [54072-54252] (n=3) | 54272 kB [54268-54412] (n=3) (window) | 118 ns [116-122] (n=3) per call |

Note: hyper's native (Rust) memory appears only in RSS; GC and allocation counters do not see it.
Note: closed-loop throughput counts calls completed inside the window.

Order by round: 1: go:h2-plain-pooled, threaded, hyper-pooled; 2: hyper-pooled, go:h2-plain-pooled, threaded; 3: threaded, hyper-pooled, go:h2-plain-pooled

#### warm-connect-1k-c1 (passed, 5 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | CPU per 1,000 calls | Allocations per call | Peak sampled RSS | VmHWM | Checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| hyper-pooled+tls | 5/5 | 28945 [28137-29459] (n=5) | 2894/s [2814-2946] (n=5) | 327.7 us [323.6-327.7] (n=5) | 385.0 us [376.8-389.1] (n=5) | 798.7 us [757.8-876.5] (n=5) | 1671.2 us [1269.8-3309.6] (n=5) | 5912.1 us [3914.4-35026.5] (n=5) | 0.2677 s [0.2654-0.2689] (n=5) | 152.0 [152.0-152.0] (n=5) | 45068 kB [45020-45256] (n=5) | 45184 kB [45128-45368] (n=5) (window) | 139 ns [124-141] (n=5) per call |
| threaded | 5/5 | 12150 [12024-12202] (n=5) | 1215/s [1202-1220] (n=5) | 778.2 us [774.1-786.4] (n=5) | 946.2 us [938.0-950.3] (n=5) | 1376.3 us [1351.7-1450.0] (n=5) | 3113.0 us [2736.1-3391.5] (n=5) | 4938.2 us [4771.5-7707.0] (n=5) | 0.7909 s [0.7907-0.7995] (n=5) | 578.6 [578.5-578.6] (n=5) | 50940 kB [50788-53148] (n=5) | 51108 kB [50520-53160] (n=5) (window) | 128 ns [124-152] (n=5) per call |
| hyper-pooled | 5/5 | 30702 [30667-31173] (n=5) | 3070/s [3067-3117] (n=5) | 309.2 us [305.2-309.2] (n=5) | 364.5 us [360.4-366.6] (n=5) | 733.2 us [725.0-766.0] (n=5) | 1318.9 us [1163.3-1744.9] (n=5) | 4624.9 us [4331.2-4811.4] (n=5) | 0.2479 s [0.2460-0.2495] (n=5) | 152.0 [152.0-152.0] (n=5) | 43140 kB [43036-43308] (n=5) | 43264 kB [43160-43424] (n=5) (window) | 141 ns [134-143] (n=5) per call |
| threaded+tls | 5/5 | 11359 [11269-11528] (n=5) | 1136/s [1127-1153] (n=5) | 831.5 us [811.0-847.9] (n=5) | 1007.6 us [999.4-1011.7] (n=5) | 1458.2 us [1417.2-1499.1] (n=5) | 3113.0 us [2981.9-3424.3] (n=5) | 5344.3 us [4013.4-6443.1] (n=5) | 0.8467 s [0.8318-0.8566] (n=5) | 595.4 [595.4-595.4] (n=5) | 51116 kB [50760-51468] (n=5) | 51292 kB [50936-51752] (n=5) (window) | 130 ns [127-156] (n=5) per call |

Note: hyper's native (Rust) memory appears only in RSS; GC and allocation counters do not see it.
Note: closed-loop throughput counts calls completed inside the window.

Order by round: 1: hyper-pooled+tls, threaded, hyper-pooled, go:h2-tls-pooled, go:h2-plain-pooled, threaded+tls; 2: go:h2-plain-pooled, threaded+tls, hyper-pooled+tls, threaded, go:h2-tls-pooled, hyper-pooled; 3: hyper-pooled, go:h2-tls-pooled, threaded+tls, go:h2-plain-pooled, hyper-pooled+tls, threaded; 4: go:h2-tls-pooled, hyper-pooled, go:h2-plain-pooled, threaded+tls, threaded, hyper-pooled+tls; 5: threaded, hyper-pooled+tls, go:h2-tls-pooled, hyper-pooled, threaded+tls, go:h2-plain-pooled

#### warm-connect-1k-c8 (passed, 5 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | CPU per 1,000 calls | Allocations per call | Peak sampled RSS | VmHWM | Checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| hyper-pooled | 5/5 | 75953 [75140-76736] (n=5) | 7595/s [7514-7674] (n=5) | 991.2 us [974.8-1003.5] (n=5) | 1400.8 us [1359.9-1417.2] (n=5) | 1941.5 us [1859.6-2064.4] (n=5) | 3375.1 us [3063.8-4456.4] (n=5) | 6464.5 us [6043.9-12150.8] (n=5) | 0.2066 s [0.2042-0.2082] (n=5) | 152.0 [152.0-152.0] (n=5) | 48132 kB [47508-48416] (n=5) | 48500 kB [47780-48668] (n=5) (window) | 128 ns [121-155] (n=5) per call |
| hyper-pooled+tls | 5/5 | 75868 [75446-76784] (n=5) | 7587/s [7545-7678] (n=5) | 995.3 us [983.0-999.4] (n=5) | 1392.6 us [1376.3-1417.2] (n=5) | 1933.3 us [1900.5-1941.5] (n=5) | 3670.0 us [3227.6-3915.8] (n=5) | 8114.3 us [7139.6-11263.3] (n=5) | 0.2114 s [0.2088-0.2126] (n=5) | 152.0 [152.0-152.0] (n=5) | 49880 kB [49556-50120] (n=5) | 50304 kB [50180-50376] (n=5) (window) | 133 ns [126-139] (n=5) per call |
| threaded | 5/5 | 14793 [14624-15025] (n=5) | 1479/s [1462-1502] (n=5) | 5275.6 us [5177.3-5341.2] (n=5) | 6160.4 us [6029.3-6258.7] (n=5) | 8585.2 us [8224.8-8716.3] (n=5) | 10747.9 us [10223.6-11010.0] (n=5) | 13842.0 us [13085.0-17000.5] (n=5) | 0.6799 s [0.6681-0.6881] (n=5) | 567.5 [567.4-567.7] (n=5) | 50652 kB [50236-50800] (n=5) | 50792 kB [50360-50992] (n=5) (window) | 130 ns [125-156] (n=5) per call |
| threaded+tls | 5/5 | 13783 [13522-13981] (n=5) | 1378/s [1352-1398] (n=5) | 5668.9 us [5603.3-5799.9] (n=5) | 6586.4 us [6422.5-6717.4] (n=5) | 8585.2 us [8355.8-9371.6] (n=5) | 10944.5 us [10551.3-13631.5] (n=5) | 14553.1 us [12316.0-23128.1] (n=5) | 0.7305 s [0.7184-0.7450] (n=5) | 577.9 [577.6-578.0] (n=5) | 51872 kB [51652-52492] (n=5) | 52120 kB [51768-52620] (n=5) (window) | 129 ns [123-143] (n=5) per call |

Note: hyper's native (Rust) memory appears only in RSS; GC and allocation counters do not see it.
Note: closed-loop throughput counts calls completed inside the window.

Order by round: 1: go:h2-tls-pooled, go:h2-plain-pooled, hyper-pooled, hyper-pooled+tls, threaded, threaded+tls; 2: threaded+tls, hyper-pooled+tls, go:h2-plain-pooled, hyper-pooled, go:h2-tls-pooled, threaded; 3: hyper-pooled+tls, go:h2-tls-pooled, threaded, threaded+tls, go:h2-plain-pooled, hyper-pooled; 4: go:h2-plain-pooled, threaded, threaded+tls, go:h2-tls-pooled, hyper-pooled, hyper-pooled+tls; 5: threaded, hyper-pooled, hyper-pooled+tls, go:h2-plain-pooled, threaded+tls, go:h2-tls-pooled

#### warm-connect-1k-c64 (passed, 5 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | CPU per 1,000 calls | Allocations per call | Peak sampled RSS | VmHWM | Checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| threaded | 5/5 | 14518 [14315-14568] (n=5) | 1452/s [1432-1457] (n=5) | 43778.0 us [43515.9-44040.2] (n=5) | 47448.1 us [46923.8-48758.8] (n=5) | 53215.2 us [50855.9-56361.0] (n=5) | 76546.0 us [58196.0-79167.5] (n=5) | 83641.6 us [82221.5-95085.6] (n=5) | 0.6959 s [0.6876-0.7018] (n=5) | 571.2 [570.1-571.8] (n=5) | 57440 kB [56992-61424] (n=5) | 57372 kB [56960-61440] (n=5) (window) | 140 ns [121-148] (n=5) per call |
| hyper-pooled+tls | 5/5 | 76726 [76290-78338] (n=5) | 7673/s [7629-7834] (n=5) | 8159.2 us [7929.9-8192.0] (n=5) | 9633.8 us [9568.3-9764.9] (n=5) | 12124.2 us [11599.9-12451.8] (n=5) | 14811.1 us [12714.0-16646.1] (n=5) | 19722.1 us [14391.5-23272.6] (n=5) | 0.2109 s [0.2067-0.2118] (n=5) | 152.0 [152.0-152.0] (n=5) | 58100 kB [57976-58644] (n=5) | 58108 kB [57860-58632] (n=5) (window) | 129 ns [121-140] (n=5) per call |
| threaded+tls | 5/5 | 13546 [13490-13617] (n=5) | 1355/s [1349-1362] (n=5) | 46923.8 us [46661.6-47185.9] (n=5) | 50855.9 us [50855.9-51380.2] (n=5) | 56623.1 us [56361.0-60293.1] (n=5) | 78643.2 us [58720.3-81788.9] (n=5) | 92460.7 us [90735.1-103071.2] (n=5) | 0.7451 s [0.7413-0.7515] (n=5) | 583.7 [581.8-584.3] (n=5) | 60772 kB [60156-63832] (n=5) | 60924 kB [60552-64004] (n=5) (window) | 156 ns [133-185] (n=5) per call |
| hyper-pooled | 5/5 | 77342 [76727-78112] (n=5) | 7734/s [7673-7811] (n=5) | 8093.7 us [7962.6-8192.0] (n=5) | 9633.8 us [9502.7-9699.3] (n=5) | 11993.1 us [11665.4-12124.2] (n=5) | 13697.0 us [13631.5-14024.7] (n=5) | 18372.3 us [15293.3-19026.6] (n=5) | 0.2040 s [0.2025-0.2051] (n=5) | 152.0 [152.0-152.0] (n=5) | 55856 kB [55460-56584] (n=5) | 55940 kB [55432-56580] (n=5) (window) | 127 ns [123-137] (n=5) per call |

Note: hyper's native (Rust) memory appears only in RSS; GC and allocation counters do not see it.
Note: closed-loop throughput counts calls completed inside the window.

Order by round: 1: threaded, hyper-pooled+tls, threaded+tls, go:h2-plain-pooled, hyper-pooled, go:h2-tls-pooled; 2: hyper-pooled, threaded+tls, go:h2-tls-pooled, hyper-pooled+tls, go:h2-plain-pooled, threaded; 3: hyper-pooled+tls, threaded, hyper-pooled, go:h2-tls-pooled, threaded+tls, go:h2-plain-pooled; 4: go:h2-plain-pooled, go:h2-tls-pooled, threaded, threaded+tls, hyper-pooled+tls, hyper-pooled; 5: go:h2-tls-pooled, go:h2-plain-pooled, hyper-pooled+tls, hyper-pooled, threaded, threaded+tls

#### warm-connect-64k-c1 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | CPU per 1,000 calls | Allocations per call | Peak sampled RSS | VmHWM | Checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| hyper-pooled | 3/3 | 20009 [19976-20042] (n=3) | 2001/s [1998-2004] (n=3) | 469.0 us [466.9-471.0] (n=3) | 589.8 us [589.8-593.9] (n=3) | 1019.9 us [995.3-1032.2] (n=3) | 1859.6 us [1826.8-2359.3] (n=3) | 4790.9 us [4233.1-5870.2] (n=3) | 0.4338 s [0.4283-0.4343] (n=3) | 143.1 [143.1-143.1] (n=3) | 106144 kB [94660-106272] (n=3) | 109092 kB [108600-113224] (n=3) (window) | 1058 ns [1056-1063] (n=3) per call |
| threaded | 3/3 | 9481 [9479-9502] (n=3) | 948/s [948-950] (n=3) | 995.3 us [991.2-995.3] (n=3) | 1237.0 us [1237.0-1245.2] (n=3) | 1769.5 us [1753.1-1777.7] (n=3) | - | 6499.5 us [5960.3-11033.7] (n=3) | 1.0082 s [1.0013-1.0099] (n=3) | 632.7 [632.5-632.8] (n=3) | 109260 kB [107540-109504] (n=3) | 109572 kB [107668-109688] (n=3) (window) | 1063 ns [1055-1185] (n=3) per call |

Note: hyper's native (Rust) memory appears only in RSS; GC and allocation counters do not see it.
Note: closed-loop throughput counts calls completed inside the window.

Order by round: 1: hyper-pooled, threaded, go:h2-plain-pooled; 2: go:h2-plain-pooled, hyper-pooled, threaded; 3: threaded, go:h2-plain-pooled, hyper-pooled

#### warm-connect-64k-c8 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | CPU per 1,000 calls | Allocations per call | Peak sampled RSS | VmHWM | Checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| hyper-pooled | 3/3 | 47633 [45655-47853] (n=3) | 4763/s [4566-4785] (n=3) | 1589.2 us [1572.9-1630.2] (n=3) | 2228.2 us [2228.2-2342.9] (n=3) | 3162.1 us [3162.1-3538.9] (n=3) | 5144.6 us [4816.9-5210.1] (n=3) | 10378.2 us [6938.7-12031.2] (n=3) | 0.3412 s [0.3380-0.3543] (n=3) | 143.0 [143.0-143.0] (n=3) | 117688 kB [117628-118912] (n=3) | 120752 kB [120520-132920] (n=3) (window) | 1062 ns [1055-1072] (n=3) per call |
| threaded | 3/3 | 11001 [10996-11123] (n=3) | 1100/s [1100-1112] (n=3) | 7045.1 us [7012.4-7077.9] (n=3) | 8159.2 us [8159.2-8323.1] (n=3) | 11730.9 us [11337.7-11927.6] (n=3) | 16580.6 us [13238.3-29098.0] (n=3) | 23239.6 us [16653.0-70334.1] (n=3) | 0.9074 s [0.9035-0.9118] (n=3) | 631.0 [630.9-631.1] (n=3) | 115732 kB [113032-116176] (n=3) | 116280 kB [113372-117520] (n=3) (window) | 1054 ns [1049-1099] (n=3) per call |

Note: hyper's native (Rust) memory appears only in RSS; GC and allocation counters do not see it.
Note: closed-loop throughput counts calls completed inside the window.

Order by round: 1: go:h2-plain-pooled, hyper-pooled, threaded; 2: hyper-pooled, threaded, go:h2-plain-pooled; 3: threaded, go:h2-plain-pooled, hyper-pooled

#### warm-connect-64k-c64 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | CPU per 1,000 calls | Allocations per call | Peak sampled RSS | VmHWM | Checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| threaded | 3/3 | 11114 [10872-11333] (n=3) | 1111/s [1087-1133] (n=3) | 57409.5 us [55574.5-57933.8] (n=3) | 60817.4 us [60555.3-63438.8] (n=3) | 74973.2 us [63438.8-75497.5] (n=3) | 98566.1 us [80216.1-99090.4] (n=3) | 111036.6 us [107618.9-112442.0] (n=3) | 0.9065 s [0.8848-0.9263] (n=3) | 636.5 [635.1-638.3] (n=3) | 189832 kB [144592-192752] (n=3) | 189564 kB [145388-197340] (n=3) (window) | 1056 ns [1054-1072] (n=3) per call |
| hyper-pooled | 3/3 | 45299 [44609-45372] (n=3) | 4530/s [4461-4537] (n=3) | 13893.6 us [13828.1-14024.7] (n=3) | 15728.6 us [15663.1-16056.3] (n=3) | 22151.2 us [18743.3-22151.2] (n=3) | 29622.3 us [26869.8-34340.9] (n=3) | 39940.1 us [32158.9-40036.2] (n=3) | 0.3630 s [0.3604-0.3655] (n=3) | 143.0 [143.0-143.0] (n=3) | 175316 kB [172848-177464] (n=3) | 177644 kB [176412-187964] (n=3) (window) | 1054 ns [1052-1059] (n=3) per call |

Note: hyper's native (Rust) memory appears only in RSS; GC and allocation counters do not see it.
Note: closed-loop throughput counts calls completed inside the window.

Order by round: 1: threaded, go:h2-plain-pooled, hyper-pooled; 2: hyper-pooled, threaded, go:h2-plain-pooled; 3: go:h2-plain-pooled, hyper-pooled, threaded

#### warm-connect-1m-c1 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | CPU per 1,000 calls | Allocations per call | Peak sampled RSS | VmHWM | Checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| threaded | 3/3 | 2178 [2162-2187] (n=3) | 218/s [216-219] (n=3) | 4390.9 us [4358.1-4390.9] (n=3) | 5242.9 us [5210.1-5374.0] (n=3) | 7962.6 us [7831.6-8912.9] (n=3) | - | 18132.0 us [17624.2-19846.2] (n=3) | 4.0572 s [4.0545-4.1032] (n=3) | 1506.0 [1505.6-1506.3] (n=3) | 214064 kB [211812-228216] (n=3) | 232084 kB [231328-233508] (n=3) (window) | 18335 ns [17814-19654] (n=3) per call |
| hyper-pooled | 3/3 | 3327 [3301-3383] (n=3) | 333/s [330-338] (n=3) | 2900.0 us [2867.2-2916.4] (n=3) | 3571.7 us [3489.8-3571.7] (n=3) | 4390.9 us [4227.1-4522.0] (n=3) | - | 7864.6 us [7036.2-8076.1] (n=3) | 2.4898 s [2.4768-2.4931] (n=3) | 143.3 [143.3-143.3] (n=3) | 94776 kB [93740-107048] (n=3) | 94776 kB [93736-107048] (n=3) (window) | 17666 ns [17621-18305] (n=3) per call |

Note: hyper's native (Rust) memory appears only in RSS; GC and allocation counters do not see it.
Note: closed-loop throughput counts calls completed inside the window.

Order by round: 1: go:h2-plain-pooled, threaded, hyper-pooled; 2: hyper-pooled, go:h2-plain-pooled, threaded; 3: threaded, hyper-pooled, go:h2-plain-pooled

#### warm-connect-1m-c8 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | CPU per 1,000 calls | Allocations per call | Peak sampled RSS | VmHWM | Checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| threaded | 3/3 | 2526 [2488-2537] (n=3) | 253/s [249-254] (n=3) | 28442.6 us [27787.3-28704.8] (n=3) | 45613.1 us [45350.9-46137.3] (n=3) | 58720.3 us [57671.7-59506.7] (n=3) | - | 67879.0 us [67674.7-71730.0] (n=3) | 3.9703 s [3.9496-4.0140] (n=3) | 1493.5 [1493.4-1495.9] (n=3) | 410596 kB [378420-414388] (n=3) | 410660 kB [384448-416244] (n=3) (window) | 17705 ns [17578-19375] (n=3) per call |
| hyper-pooled | 3/3 | 5609 [5093-5613] (n=3) | 561/s [509-561] (n=3) | 13697.0 us [13631.5-15466.5] (n=3) | 18350.1 us [18087.9-19005.4] (n=3) | 23986.2 us [23068.7-24510.5] (n=3) | - | 34081.5 us [29359.1-40363.7] (n=3) | 2.9485 s [2.8672-3.1461] (n=3) | 143.2 [143.2-143.3] (n=3) | 244948 kB [239076-246588] (n=3) | 246936 kB [239076-246980] (n=3) (window) | 18130 ns [18091-18634] (n=3) per call |

Note: hyper's native (Rust) memory appears only in RSS; GC and allocation counters do not see it.
Note: closed-loop throughput counts calls completed inside the window.

Order by round: 1: go:h2-plain-pooled, threaded, hyper-pooled; 2: hyper-pooled, go:h2-plain-pooled, threaded; 3: threaded, hyper-pooled, go:h2-plain-pooled

#### warm-grpc-16b-c1 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | CPU per 1,000 calls | Allocations per call | Peak sampled RSS | VmHWM | Checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| threaded | 3/3 | 4900 [4898-4910] (n=3) | 490/s [490-491] (n=3) | 1966.1 us [1949.7-1974.3] (n=3) | 2359.3 us [2342.9-2359.3] (n=3) | 2949.1 us [2916.4-3014.7] (n=3) | - | 7782.1 us [7406.1-8334.6] (n=3) | 2.0906 s [2.0883-2.0914] (n=3) | 1318.5 [1318.4-1318.8] (n=3) | 48424 kB [48216-48504] (n=3) | 48556 kB [48340-48628] (n=3) (window) | 117 ns [110-126] (n=3) per call |
| hyper-pooled | 3/3 | 26706 [26688-27338] (n=3) | 2671/s [2669-2734] (n=3) | 354.3 us [346.1-356.4] (n=3) | 432.1 us [419.8-434.2] (n=3) | 905.2 us [839.7-974.8] (n=3) | 1818.6 us [1564.7-2056.2] (n=3) | 3983.9 us [3474.2-4824.5] (n=3) | 0.3859 s [0.3768-0.3869] (n=3) | 202.0 [202.0-202.0] (n=3) | 42432 kB [42388-43868] (n=3) | 42528 kB [42488-43972] (n=3) (window) | 121 ns [117-133] (n=3) per call |

Note: hyper's native (Rust) memory appears only in RSS; GC and allocation counters do not see it.
Note: closed-loop throughput counts calls completed inside the window.

Order by round: 1: threaded, hyper-pooled, go:h2-plain-pooled; 2: go:h2-plain-pooled, threaded, hyper-pooled; 3: hyper-pooled, go:h2-plain-pooled, threaded

#### warm-grpc-16b-c8 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | CPU per 1,000 calls | Allocations per call | Peak sampled RSS | VmHWM | Checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| hyper-pooled | 3/3 | 39853 [38875-41026] (n=3) | 3985/s [3888-4103] (n=3) | 1949.7 us [1884.2-2007.0] (n=3) | 2785.3 us [2719.7-2818.0] (n=3) | 3735.6 us [3719.2-3833.9] (n=3) | 5341.2 us [5079.0-5865.5] (n=3) | 8974.6 us [7744.2-13157.7] (n=3) | 0.3761 s [0.3672-0.3806] (n=3) | 202.0 [202.0-202.0] (n=3) | 48512 kB [48248-48564] (n=3) | 48668 kB [48416-48672] (n=3) (window) | 140 ns [117-158] (n=3) per call |
| threaded | 3/3 | 6222 [6164-6239] (n=3) | 622/s [616-624] (n=3) | 12779.5 us [12648.4-12845.1] (n=3) | 14221.3 us [14155.8-14417.9] (n=3) | 16384.0 us [16252.9-17039.4] (n=3) | - | 23826.9 us [21263.9-27479.1] (n=3) | 1.6507 s [1.6442-1.6661] (n=3) | 1225.8 [1225.3-1226.4] (n=3) | 48952 kB [48812-49032] (n=3) | 49124 kB [49052-49252] (n=3) (window) | 122 ns [113-139] (n=3) per call |

Note: hyper's native (Rust) memory appears only in RSS; GC and allocation counters do not see it.
Note: closed-loop throughput counts calls completed inside the window.

Order by round: 1: hyper-pooled, threaded, go:h2-plain-pooled; 2: threaded, go:h2-plain-pooled, hyper-pooled; 3: go:h2-plain-pooled, hyper-pooled, threaded

#### warm-grpc-16b-c64 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | CPU per 1,000 calls | Allocations per call | Peak sampled RSS | VmHWM | Checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| threaded | 3/3 | 7068 [6926-7285] (n=3) | 707/s [693-728] (n=3) | 90177.5 us [87556.1-91226.1] (n=3) | 98041.9 us [96469.0-101187.6] (n=3) | 110624.8 us [104333.3-112721.9] (n=3) | - | 118170.9 us [113475.9-128293.7] (n=3) | 1.4661 s [1.4205-1.4949] (n=3) | 1193.0 [1190.7-1193.5] (n=3) | 58336 kB [57620-58564] (n=3) | 58556 kB [57812-58780] (n=3) (window) | 120 ns [115-135] (n=3) per call |
| hyper-pooled | 3/3 | 38098 [38022-38279] (n=3) | 3810/s [3802-3828] (n=3) | 17301.5 us [17301.5-17432.6] (n=3) | 20578.3 us [20316.2-20840.4] (n=3) | 23986.2 us [23724.0-24772.6] (n=3) | 26345.5 us [25559.0-27656.2] (n=3) | 27642.6 us [27444.4-30893.6] (n=3) | 0.3973 s [0.3950-0.3989] (n=3) | 202.0 [202.0-202.1] (n=3) | 54132 kB [53920-54280] (n=3) | 54136 kB [53892-54284] (n=3) (window) | 118 ns [115-137] (n=3) per call |

Note: hyper's native (Rust) memory appears only in RSS; GC and allocation counters do not see it.
Note: closed-loop throughput counts calls completed inside the window.

Order by round: 1: go:h2-plain-pooled, threaded, hyper-pooled; 2: threaded, hyper-pooled, go:h2-plain-pooled; 3: hyper-pooled, go:h2-plain-pooled, threaded

#### warm-grpc-1k-c1 (passed, 5 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | CPU per 1,000 calls | Allocations per call | Peak sampled RSS | VmHWM | Checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| threaded | 5/5 | 4891 [4599-5052] (n=5) | 489/s [460-505] (n=5) | 1966.1 us [1884.2-2039.8] (n=5) | 2375.7 us [2310.1-2555.9] (n=5) | 3113.0 us [2932.7-4128.8] (n=5) | - | 6899.1 us [6164.4-61719.7] (n=5) | 2.0886 s [2.0170-2.1578] (n=5) | 1318.3 [1318.2-1318.5] (n=5) | 50088 kB [49980-50952] (n=5) | 50288 kB [50156-51312] (n=5) (window) | 136 ns [129-151] (n=5) per call |
| hyper-pooled | 5/5 | 26596 [25778-27495] (n=5) | 2660/s [2578-2750] (n=5) | 356.4 us [337.9-366.6] (n=5) | 428.0 us [417.8-442.4] (n=5) | 1024.0 us [1007.6-1089.5] (n=5) | 1736.7 us [1523.7-1982.5] (n=5) | 4521.8 us [4284.8-5536.5] (n=5) | 0.3913 s [0.3789-0.4026] (n=5) | 202.0 [202.0-202.0] (n=5) | 44280 kB [43980-45116] (n=5) | 44380 kB [44088-45212] (n=5) (window) | 132 ns [128-155] (n=5) per call |
| threaded+tls | 5/5 | 4610 [4415-4830] (n=5) | 461/s [442-483] (n=5) | 2089.0 us [1974.3-2113.5] (n=5) | 2506.8 us [2375.7-2588.7] (n=5) | 3407.9 us [3145.7-4882.4] (n=5) | - | 8738.7 us [6796.2-38887.5] (n=5) | 2.2166 s [2.1038-2.2501] (n=5) | 1347.7 [1347.3-1348.0] (n=5) | 50864 kB [50496-51964] (n=5) | 50960 kB [50644-52220] (n=5) (window) | 144 ns [125-145] (n=5) per call |
| hyper-pooled+tls | 5/5 | 25615 [24907-26496] (n=5) | 2562/s [2491-2650] (n=5) | 368.6 us [348.2-378.9] (n=5) | 444.4 us [434.2-460.8] (n=5) | 1036.3 us [1024.0-1155.1] (n=5) | 1867.8 us [1843.2-2179.1] (n=5) | 5193.5 us [4539.4-6262.4] (n=5) | 0.4036 s [0.3890-0.4128] (n=5) | 202.0 [202.0-202.0] (n=5) | 46464 kB [45928-47372] (n=5) | 46564 kB [46024-47468] (n=5) (window) | 131 ns [120-160] (n=5) per call |

Note: hyper's native (Rust) memory appears only in RSS; GC and allocation counters do not see it.
Note: closed-loop throughput counts calls completed inside the window.

Order by round: 1: threaded, hyper-pooled, threaded+tls, hyper-pooled+tls, go:h2-tls-pooled, go:h2-plain-pooled; 2: go:h2-tls-pooled, hyper-pooled+tls, hyper-pooled, threaded+tls, go:h2-plain-pooled, threaded; 3: go:h2-plain-pooled, threaded+tls, hyper-pooled+tls, hyper-pooled, threaded, go:h2-tls-pooled; 4: hyper-pooled+tls, threaded, go:h2-plain-pooled, go:h2-tls-pooled, threaded+tls, hyper-pooled; 5: hyper-pooled, go:h2-plain-pooled, go:h2-tls-pooled, threaded, hyper-pooled+tls, threaded+tls

#### warm-grpc-1k-c8 (passed, 5 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | CPU per 1,000 calls | Allocations per call | Peak sampled RSS | VmHWM | Checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| hyper-pooled | 5/5 | 38387 [37342-39976] (n=5) | 3839/s [3734-3998] (n=5) | 2023.4 us [1916.9-2072.6] (n=5) | 2867.2 us [2818.0-2965.5] (n=5) | 4046.8 us [3915.8-4145.2] (n=5) | 5505.0 us [5308.4-6488.1] (n=5) | 9869.9 us [8598.1-11366.7] (n=5) | 0.3842 s [0.3759-0.3949] (n=5) | 202.0 [202.0-202.0] (n=5) | 50060 kB [48656-50316] (n=5) | 50180 kB [50152-50440] (n=5) (window) | 130 ns [125-176] (n=5) per call |
| hyper-pooled+tls | 5/5 | 38342 [37640-39023] (n=5) | 3834/s [3764-3902] (n=5) | 2023.4 us [1982.5-2072.6] (n=5) | 2883.6 us [2867.2-2932.7] (n=5) | 3964.9 us [3948.5-4046.8] (n=5) | 5406.7 us [5079.0-6258.7] (n=5) | 8701.6 us [6808.1-9567.6] (n=5) | 0.3945 s [0.3890-0.3989] (n=5) | 202.0 [202.0-202.0] (n=5) | 52056 kB [51776-52160] (n=5) | 52160 kB [51952-52292] (n=5) (window) | 131 ns [123-156] (n=5) per call |
| threaded+tls | 5/5 | 5888 [5776-5943] (n=5) | 589/s [578-594] (n=5) | 13434.9 us [13369.3-13697.0] (n=5) | 15138.8 us [14942.2-15401.0] (n=5) | 17694.7 us [16908.3-18481.2] (n=5) | - | 22954.4 us [22704.9-26595.4] (n=5) | 1.7417 s [1.7265-1.7768] (n=5) | 1242.2 [1239.3-1242.8] (n=5) | 53496 kB [52452-57396] (n=5) | 53652 kB [52684-57720] (n=5) (window) | 135 ns [129-144] (n=5) per call |
| threaded | 5/5 | 6148 [6057-6198] (n=5) | 615/s [606-620] (n=5) | 12845.1 us [12779.5-12976.1] (n=5) | 14483.5 us [14221.3-14614.5] (n=5) | 17301.5 us [16318.5-19005.4] (n=5) | - | 25850.7 us [22206.8-96877.8] (n=5) | 1.6643 s [1.6558-1.6836] (n=5) | 1225.6 [1225.3-1226.6] (n=5) | 51952 kB [51228-52524] (n=5) | 52192 kB [51388-52332] (n=5) (window) | 135 ns [118-150] (n=5) per call |

Note: hyper's native (Rust) memory appears only in RSS; GC and allocation counters do not see it.
Note: closed-loop throughput counts calls completed inside the window.

Order by round: 1: hyper-pooled, hyper-pooled+tls, threaded+tls, threaded, go:h2-tls-pooled, go:h2-plain-pooled; 2: go:h2-plain-pooled, hyper-pooled, go:h2-tls-pooled, hyper-pooled+tls, threaded, threaded+tls; 3: hyper-pooled+tls, threaded, go:h2-plain-pooled, go:h2-tls-pooled, threaded+tls, hyper-pooled; 4: threaded+tls, go:h2-plain-pooled, threaded, hyper-pooled, hyper-pooled+tls, go:h2-tls-pooled; 5: threaded, go:h2-tls-pooled, hyper-pooled, threaded+tls, go:h2-plain-pooled, hyper-pooled+tls

#### warm-grpc-1k-c64 (passed, 5 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | CPU per 1,000 calls | Allocations per call | Peak sampled RSS | VmHWM | Checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| threaded | 5/5 | 7069 [6937-7202] (n=5) | 707/s [694-720] (n=5) | 89653.2 us [87556.1-91226.1] (n=5) | 97517.6 us [97517.6-100663.3] (n=5) | 109576.2 us [108003.3-110624.8] (n=5) | - | 121743.9 us [116600.2-130782.6] (n=5) | 1.4563 s [1.4345-1.4940] (n=5) | 1191.9 [1190.2-1196.3] (n=5) | 62444 kB [61908-64384] (n=5) | 62708 kB [62120-64508] (n=5) (window) | 139 ns [127-144] (n=5) per call |
| hyper-pooled+tls | 5/5 | 37622 [37384-38076] (n=5) | 3762/s [3738-3808] (n=5) | 17432.6 us [17170.4-17563.6] (n=5) | 20709.4 us [20447.2-20971.5] (n=5) | 24510.5 us [24248.3-25165.8] (n=5) | 29884.4 us [27000.8-35127.3] (n=5) | 32847.7 us [29341.9-41800.6] (n=5) | 0.4097 s [0.4073-0.4126] (n=5) | 202.0 [202.0-202.1] (n=5) | 58380 kB [57440-58508] (n=5) | 58284 kB [58120-58500] (n=5) (window) | 129 ns [122-153] (n=5) per call |
| hyper-pooled | 5/5 | 37317 [36561-37873] (n=5) | 3732/s [3656-3787] (n=5) | 17694.7 us [17301.5-17956.9] (n=5) | 20840.4 us [20840.4-21626.9] (n=5) | 24903.7 us [23593.0-25296.9] (n=5) | 28311.6 us [25690.1-31981.6] (n=5) | 30865.2 us [29969.9-36755.2] (n=5) | 0.4065 s [0.4008-0.4123] (n=5) | 202.0 [202.0-202.1] (n=5) | 55880 kB [55048-56520] (n=5) | 56352 kB [56196-56572] (n=5) (window) | 140 ns [119-144] (n=5) per call |
| threaded+tls | 5/5 | 6723 [6682-6875] (n=5) | 672/s [668-688] (n=5) | 93847.6 us [92799.0-94896.1] (n=5) | 103284.7 us [101187.6-105381.9] (n=5) | 117964.8 us [110100.5-120586.2] (n=5) | - | 122371.1 us [121288.0-135525.7] (n=5) | 1.5322 s [1.5039-1.5447] (n=5) | 1200.5 [1197.1-1201.9] (n=5) | 65788 kB [64960-67872] (n=5) | 65956 kB [65168-68276] (n=5) (window) | 141 ns [127-152] (n=5) per call |

Note: hyper's native (Rust) memory appears only in RSS; GC and allocation counters do not see it.
Note: closed-loop throughput counts calls completed inside the window.

Order by round: 1: threaded, hyper-pooled+tls, hyper-pooled, go:h2-tls-pooled, threaded+tls, go:h2-plain-pooled; 2: go:h2-tls-pooled, threaded, go:h2-plain-pooled, hyper-pooled+tls, hyper-pooled, threaded+tls; 3: threaded+tls, go:h2-plain-pooled, hyper-pooled+tls, hyper-pooled, go:h2-tls-pooled, threaded; 4: hyper-pooled, threaded+tls, threaded, go:h2-plain-pooled, hyper-pooled+tls, go:h2-tls-pooled; 5: go:h2-plain-pooled, hyper-pooled, go:h2-tls-pooled, threaded+tls, threaded, hyper-pooled+tls

#### warm-grpc-64k-c1 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | CPU per 1,000 calls | Allocations per call | Peak sampled RSS | VmHWM | Checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| hyper-pooled | 3/3 | 13399 [13366-13687] (n=3) | 1340/s [1337-1369] (n=3) | 704.5 us [692.2-708.6] (n=3) | 880.6 us [864.3-888.8] (n=3) | 1441.8 us [1409.0-1474.6] (n=3) | 2621.4 us [2424.8-2818.0] (n=3) | 5100.5 us [4885.5-5984.9] (n=3) | 0.8198 s [0.8048-0.8208] (n=3) | 225.1 [225.1-225.1] (n=3) | 96416 kB [91400-106380] (n=3) | 99592 kB [99112-111016] (n=3) (window) | 1055 ns [1053-1061] (n=3) per call |
| threaded | 3/3 | 2772 [2736-2788] (n=3) | 277/s [274-279] (n=3) | 3457.0 us [3457.0-3506.2] (n=3) | 4128.8 us [4079.6-4259.8] (n=3) | 5505.0 us [5374.0-6127.6] (n=3) | - | 18783.5 us [12715.7-66392.9] (n=3) | 3.6556 s [3.6547-3.7134] (n=3) | 2046.4 [2046.4-2046.8] (n=3) | 64500 kB [64424-66400] (n=3) | 64524 kB [64428-66240] (n=3) (window) | 1059 ns [1050-1199] (n=3) per call |

Note: hyper's native (Rust) memory appears only in RSS; GC and allocation counters do not see it.
Note: closed-loop throughput counts calls completed inside the window.

Order by round: 1: hyper-pooled, threaded, go:h2-plain-pooled; 2: threaded, go:h2-plain-pooled, hyper-pooled; 3: go:h2-plain-pooled, hyper-pooled, threaded

#### warm-grpc-64k-c8 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | CPU per 1,000 calls | Allocations per call | Peak sampled RSS | VmHWM | Checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| hyper-pooled | 3/3 | 20330 [19569-20501] (n=3) | 2033/s [1957-2050] (n=3) | 3850.2 us [3833.9-3997.7] (n=3) | 5374.0 us [5308.4-5603.3] (n=3) | 7274.5 us [6815.7-7340.0] (n=3) | 10223.6 us [9437.2-10813.4] (n=3) | 15941.7 us [14660.8-17813.2] (n=3) | 0.7368 s [0.7294-0.7818] (n=3) | 225.3 [225.1-226.1] (n=3) | 108180 kB [103796-108904] (n=3) | 108736 kB [108688-116584] (n=3) (window) | 1058 ns [1057-1063] (n=3) per call |
| threaded | 3/3 | 3522 [3483-3532] (n=3) | 352/s [348-353] (n=3) | 22544.4 us [22413.3-22675.5] (n=3) | 25165.8 us [25034.8-25296.9] (n=3) | 28442.6 us [27918.3-31719.4] (n=3) | - | 33346.4 us [33033.2-40033.4] (n=3) | 2.9227 s [2.9030-2.9399] (n=3) | 1848.7 [1847.0-1851.0] (n=3) | 77192 kB [76624-77220] (n=3) | 77004 kB [76772-77144] (n=3) (window) | 1055 ns [1047-1071] (n=3) per call |

Note: hyper's native (Rust) memory appears only in RSS; GC and allocation counters do not see it.
Note: closed-loop throughput counts calls completed inside the window.

Order by round: 1: hyper-pooled, threaded, go:h2-plain-pooled; 2: go:h2-plain-pooled, hyper-pooled, threaded; 3: threaded, go:h2-plain-pooled, hyper-pooled

#### warm-grpc-64k-c64 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | CPU per 1,000 calls | Allocations per call | Peak sampled RSS | VmHWM | Checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| hyper-pooled | 3/3 | 16908 [16628-17717] (n=3) | 1691/s [1663-1772] (n=3) | 38010.9 us [36700.2-38535.2] (n=3) | 45875.2 us [44040.2-46399.5] (n=3) | 52690.9 us [50331.6-57671.7] (n=3) | 60031.0 us [56623.1-75497.5] (n=3) | 67572.7 us [66332.9-83749.7] (n=3) | 0.9492 s [0.9023-0.9573] (n=3) | 229.9 [229.1-230.0] (n=3) | 171544 kB [170368-173200] (n=3) | 172936 kB [170948-173300] (n=3) (window) | 1056 ns [1052-1057] (n=3) per call |
| threaded | 3/3 | 4145 [4026-4216] (n=3) | 414/s [403-422] (n=3) | 153092.1 us [152043.5-158335.0] (n=3) | 165675.0 us [163577.9-171966.5] (n=3) | 181403.6 us [180355.1-182452.2] (n=3) | - | 190564.0 us [189239.6-191310.6] (n=3) | 2.4966 s [2.4588-2.5698] (n=3) | 1787.2 [1772.9-1787.6] (n=3) | 133596 kB [132660-134716] (n=3) | 134560 kB [132492-135188] (n=3) (window) | 1060 ns [1057-1071] (n=3) per call |

Note: hyper's native (Rust) memory appears only in RSS; GC and allocation counters do not see it.
Note: closed-loop throughput counts calls completed inside the window.

Order by round: 1: hyper-pooled, threaded, go:h2-plain-pooled; 2: go:h2-plain-pooled, hyper-pooled, threaded; 3: threaded, go:h2-plain-pooled, hyper-pooled

#### warm-grpc-1m-c1 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | CPU per 1,000 calls | Allocations per call | Peak sampled RSS | VmHWM | Checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| threaded | 3/3 | 388 [378-399] (n=3) | 39/s [38-40] (n=3) | 25165.8 us [24510.5-25165.8] (n=3) | 29622.3 us [28049.4-30146.6] (n=3) | - | - | 33560.1 us [33426.4-78693.9] (n=3) | 26.1074 s [25.4617-26.2115] (n=3) | 12767.2 [12746.5-12776.0] (n=3) | 104332 kB [104220-105804] (n=3) | 104336 kB [104220-105804] (n=3) (window) | 17684 ns [17605-17821] (n=3) per call |
| hyper-pooled | 3/3 | 2222 [2196-2245] (n=3) | 222/s [220-224] (n=3) | 4390.9 us [4325.4-4390.9] (n=3) | 5177.3 us [5144.6-5308.4] (n=3) | 6586.4 us [6324.2-7110.7] (n=3) | - | 11980.4 us [10523.2-13291.9] (n=3) | 5.5488 s [5.4813-5.6826] (n=3) | 585.5 [585.3-587.8] (n=3) | 118220 kB [108096-122420] (n=3) | 121032 kB [118252-122488] (n=3) (window) | 17765 ns [17663-17913] (n=3) per call |

Note: hyper's native (Rust) memory appears only in RSS; GC and allocation counters do not see it.
Note: closed-loop throughput counts calls completed inside the window.

Order by round: 1: go:h2-plain-pooled, threaded, hyper-pooled; 2: hyper-pooled, go:h2-plain-pooled, threaded; 3: threaded, hyper-pooled, go:h2-plain-pooled

#### warm-grpc-1m-c8 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | CPU per 1,000 calls | Allocations per call | Peak sampled RSS | VmHWM | Checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| hyper-pooled | 3/3 | 2924 [2918-3091] (n=3) | 292/s [292-309] (n=3) | 27131.9 us [25559.0-27394.0] (n=3) | 34078.7 us [32899.1-34603.0] (n=3) | 41156.6 us [40108.0-41943.0] (n=3) | - | 50550.1 us [47671.3-64772.0] (n=3) | 5.1681 s [4.9991-5.2135] (n=3) | 585.8 [585.7-586.0] (n=3) | 261124 kB [257512-263084] (n=3) | 260932 kB [259560-262904] (n=3) (window) | 17676 ns [17655-17892] (n=3) per call |
| threaded | 3/3 | 541 [529-544] (n=3) | 54/s [53-54] (n=3) | 147849.2 us [145752.1-148897.8] (n=3) | 159383.6 us [157286.4-162529.3] (n=3) | - | - | 187299.6 us [171326.0-208451.2] (n=3) | 18.9914 s [18.9414-19.4447] (n=3) | 11048.1 [10954.9-11104.6] (n=3) | 284528 kB [279820-295244] (n=3) | 294984 kB [279624-306076] (n=3) (window) | 17813 ns [17585-17893] (n=3) per call |

Note: hyper's native (Rust) memory appears only in RSS; GC and allocation counters do not see it.
Note: closed-loop throughput counts calls completed inside the window.

Order by round: 1: hyper-pooled, threaded, go:h2-plain-pooled; 2: go:h2-plain-pooled, hyper-pooled, threaded; 3: threaded, go:h2-plain-pooled, hyper-pooled

#### contention-connect-16b-c1-tsdefault (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | Checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| hyper-pooled | 3/3 | 25 [25-25] (n=3) | 2/s [2-2] (n=3) | 404750.3 us [404750.3-404750.3] (n=3) | - | - | - | - | 126 ns [122-126] (n=3) per call |
| threaded | 3/3 | 8 [8-9] (n=3) | 1/s [1-1] (n=3) | 1214299.5 us [1212553.0-1216348.2] (n=3) | - | - | - | - | 126 ns [120-135] (n=3) per call |

Note: hyper's native (Rust) memory appears only in RSS; GC and allocation counters do not see it.
Note: closed-loop throughput counts calls completed inside the window.

Order by round: 1: hyper-pooled, threaded; 2: threaded, hyper-pooled; 3: hyper-pooled, threaded

#### contention-connect-16b-c1-ts10 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | Checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| hyper-pooled | 3/3 | 248 [247-248] (n=3) | 25/s [25-25] (n=3) | 40370.2 us [40370.2-40370.2] (n=3) | - | - | - | - | 119 ns [117-136] (n=3) per call |
| threaded | 3/3 | 83 [83-83] (n=3) | 8/s [8-8] (n=3) | 121110.5 us [121110.5-121110.5] (n=3) | - | - | - | - | 139 ns [117-145] (n=3) per call |

Note: hyper's native (Rust) memory appears only in RSS; GC and allocation counters do not see it.
Note: closed-loop throughput counts calls completed inside the window.

Order by round: 1: hyper-pooled, threaded; 2: threaded, hyper-pooled; 3: hyper-pooled, threaded

#### contention-connect-16b-c8-tsdefault (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | Checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| threaded | 3/3 | 104 [103-104] (n=3) | 10/s [10-10] (n=3) | 809500.7 us [809500.7-809500.7] (n=3) | - | - | - | - | 125 ns [124-132] (n=3) per call |
| hyper-pooled | 3/3 | 200 [200-200] (n=3) | 20/s [20-20] (n=3) | 404750.3 us [404750.3-404750.3] (n=3) | - | - | - | - | 123 ns [115-141] (n=3) per call |

Note: hyper's native (Rust) memory appears only in RSS; GC and allocation counters do not see it.
Note: closed-loop throughput counts calls completed inside the window.

Order by round: 1: threaded, hyper-pooled; 2: hyper-pooled, threaded; 3: threaded, hyper-pooled

#### contention-connect-16b-c8-ts10 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | Checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| threaded | 3/3 | 989 [984-992] (n=3) | 99/s [98-99] (n=3) | 80740.4 us [80740.4-80740.4] (n=3) | - | - | - | - | 116 ns [113-142] (n=3) per call |
| hyper-pooled | 3/3 | 1984 [1980-1984] (n=3) | 198/s [198-198] (n=3) | 40370.2 us [40370.2-40370.2] (n=3) | - | - | - | - | 129 ns [109-137] (n=3) per call |

Note: hyper's native (Rust) memory appears only in RSS; GC and allocation counters do not see it.
Note: closed-loop throughput counts calls completed inside the window.

Order by round: 1: threaded, hyper-pooled; 2: hyper-pooled, threaded; 3: threaded, hyper-pooled

#### yjit-connect-1k-c1 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | CPU per 1,000 calls | Allocations per call | Peak sampled RSS | VmHWM | Checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| hyper-pooled | 3/3 | 35268 [35023-35482] (n=3) | 3527/s [3502-3548] (n=3) | 268.3 us [268.3-268.3] (n=3) | 323.6 us [319.5-323.6] (n=3) | 692.2 us [651.3-696.3] (n=3) | 1441.8 us [1024.0-1687.6] (n=3) | 4175.1 us [3362.2-4300.8] (n=3) | 0.2068 s [0.2067-0.2083] (n=3) | 152.0 [152.0-152.0] (n=3) | 45176 kB [45136-45316] (n=3) | 45304 kB [45276-45464] (n=3) (window) | 870 ns [824-908] (n=3) per call |
| threaded | 3/3 | 18636 [18547-18725] (n=3) | 1864/s [1855-1872] (n=3) | 499.7 us [495.6-499.7] (n=3) | 647.2 us [647.2-647.2] (n=3) | 1105.9 us [1097.7-1114.1] (n=3) | 2392.1 us [1982.5-2801.7] (n=3) | 4305.7 us [3957.3-5411.0] (n=3) | 0.4909 s [0.4878-0.4922] (n=3) | 579.6 [579.6-579.6] (n=3) | 56764 kB [56588-57724] (n=3) | 57184 kB [56668-57868] (n=3) (window) | 830 ns [824-903] (n=3) per call |

Note: hyper's native (Rust) memory appears only in RSS; GC and allocation counters do not see it.
Note: closed-loop throughput counts calls completed inside the window.

Order by round: 1: hyper-pooled, threaded; 2: threaded, hyper-pooled; 3: threaded, hyper-pooled

#### yjit-connect-1k-c8 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | CPU per 1,000 calls | Allocations per call | Peak sampled RSS | VmHWM | Checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| threaded | 3/3 | 24098 [24091-24167] (n=3) | 2410/s [2409-2417] (n=3) | 3162.1 us [3145.7-3162.1] (n=3) | 4030.5 us [4014.1-4030.5] (n=3) | 5963.8 us [5963.8-5996.5] (n=3) | 7405.6 us [7012.4-7536.6] (n=3) | 10444.5 us [9450.8-17602.1] (n=3) | 0.4189 s [0.4184-0.4200] (n=3) | 569.9 [569.9-570.0] (n=3) | 59296 kB [58548-59768] (n=3) | 59464 kB [59000-59928] (n=3) (window) | 839 ns [824-846] (n=3) per call |
| hyper-pooled | 3/3 | 107961 [107292-114209] (n=3) | 10796/s [10729-11421] (n=3) | 679.9 us [643.1-692.2] (n=3) | 1056.8 us [995.3-1065.0] (n=3) | 1572.9 us [1556.5-1572.9] (n=3) | 2867.2 us [2637.8-3326.0] (n=3) | 6927.6 us [6672.3-7596.7] (n=3) | 0.1534 s [0.1460-0.1545] (n=3) | 152.0 [152.0-152.0] (n=3) | 52572 kB [52532-52836] (n=3) | 52992 kB [52972-53324] (n=3) (window) | 846 ns [842-869] (n=3) per call |

Note: hyper's native (Rust) memory appears only in RSS; GC and allocation counters do not see it.
Note: closed-loop throughput counts calls completed inside the window.

Order by round: 1: threaded, hyper-pooled; 2: hyper-pooled, threaded; 3: hyper-pooled, threaded

#### yjit-grpc-1k-c1 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | CPU per 1,000 calls | Allocations per call | Peak sampled RSS | VmHWM | Checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| hyper-pooled | 3/3 | 33943 [33031-34003] (n=3) | 3394/s [3303-3400] (n=3) | 272.4 us [272.4-278.5] (n=3) | 342.0 us [337.9-350.2] (n=3) | 987.1 us [839.7-1028.1] (n=3) | 1785.9 us [1548.3-2179.1] (n=3) | 6383.9 us [4013.7-13253.8] (n=3) | 0.2971 s [0.2968-0.3015] (n=3) | 202.0 [202.0-202.0] (n=3) | 48612 kB [48596-48612] (n=3) | 48736 kB [48720-48748] (n=3) (window) | 836 ns [829-854] (n=3) per call |
| threaded | 3/3 | 7553 [7520-7714] (n=3) | 755/s [752-771] (n=3) | 1245.2 us [1220.6-1261.6] (n=3) | 1589.2 us [1548.3-1622.0] (n=3) | 2113.5 us [2056.2-2277.4] (n=3) | - | 7199.9 us [7103.0-7223.8] (n=3) | 1.3370 s [1.3120-1.3378] (n=3) | 1317.9 [1317.8-1318.3] (n=3) | 58980 kB [58972-59132] (n=3) | 59016 kB [59016-59024] (n=3) (window) | 834 ns [830-942] (n=3) per call |

Note: hyper's native (Rust) memory appears only in RSS; GC and allocation counters do not see it.
Note: closed-loop throughput counts calls completed inside the window.

Order by round: 1: hyper-pooled, threaded; 2: threaded, hyper-pooled; 3: threaded, hyper-pooled

#### yjit-grpc-1k-c8 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | CPU per 1,000 calls | Allocations per call | Peak sampled RSS | VmHWM | Checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| hyper-pooled | 3/3 | 57445 [56242-59841] (n=3) | 5744/s [5624-5984] (n=3) | 1302.5 us [1245.2-1327.1] (n=3) | 2007.0 us [1941.5-2023.4] (n=3) | 3014.7 us [2883.6-3342.3] (n=3) | 4522.0 us [4292.6-10944.5] (n=3) | 9168.2 us [7272.5-96514.8] (n=3) | 0.2746 s [0.2687-0.2782] (n=3) | 202.0 [202.0-202.0] (n=3) | 53976 kB [53760-54236] (n=3) | 54152 kB [53916-54468] (n=3) (window) | 824 ns [816-837] (n=3) per call |
| threaded | 3/3 | 9377 [9273-9447] (n=3) | 938/s [927-945] (n=3) | 8388.6 us [8355.8-8519.7] (n=3) | 9699.3 us [9699.3-9895.9] (n=3) | 11730.9 us [11403.3-11993.1] (n=3) | - | 19318.5 us [16249.0-21903.3] (n=3) | 1.1086 s [1.1037-1.1230] (n=3) | 1227.9 [1227.9-1228.0] (n=3) | 61708 kB [61616-62224] (n=3) | 62252 kB [62188-62772] (n=3) (window) | 864 ns [832-886] (n=3) per call |

Note: hyper's native (Rust) memory appears only in RSS; GC and allocation counters do not see it.
Note: closed-loop throughput counts calls completed inside the window.

Order by round: 1: hyper-pooled, threaded; 2: threaded, hyper-pooled; 3: threaded, hyper-pooled

#### falcon-h1-16b-c1 (passed, 5 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | CPU per 1,000 calls | Allocations per call | Peak sampled RSS | VmHWM | Watcher starts / requests (resource interval; lifetime) |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| falcon-native-no-watcher | 5/5 | 24718 [24324-25590] (n=5) | 2472/s [2432-2559] (n=5) | 378.9 us [366.6-383.0] (n=5) | 460.8 us [444.4-471.0] (n=5) | 905.2 us [892.9-950.3] (n=5) | 1171.5 us [1138.7-1253.4] (n=5) | 3690.4 us [3229.6-5358.9] (n=5) | 0.3708 s [0.3569-0.3767] (n=5) | 556.1 [556.1-556.1] (n=5) | 50572 kB [50404-51536] (n=5) | 50560 kB [50328-51556] (n=5) (window) | 0/25218; 0/37781, 0/24630; 0/36893, 0/25590; 0/38216, 0/24717; 0/36938, 0/24324; 0/36440 |
| falcon-native | 5/5 | 23111 [22651-23359] (n=5) | 2311/s [2265-2336] (n=5) | 403.5 us [401.4-413.7] (n=5) | 491.5 us [485.4-503.8] (n=5) | 991.2 us [966.7-1007.6] (n=5) | 1253.4 us [1212.4-1417.2] (n=5) | 3286.1 us [2603.2-4694.3] (n=5) | 0.3935 s [0.3903-0.4041] (n=5) | 568.1 [568.1-568.1] (n=5) | 52432 kB [52388-52696] (n=5) | 52612 kB [52336-52748] (n=5) (window) | 23250/23250; 34735/34735, 23111/23111; 34595/34595, 23031/23031; 34452/34452, 23359/23359; 34705/34705, 22651/22651; 33815/33815 |


Order by round: 1: falcon-native-no-watcher, falcon-native, go:h1-plain-pooled; 2: falcon-native, go:h1-plain-pooled, falcon-native-no-watcher; 3: go:h1-plain-pooled, falcon-native-no-watcher, falcon-native; 4: falcon-native, falcon-native-no-watcher, go:h1-plain-pooled; 5: falcon-native-no-watcher, go:h1-plain-pooled, falcon-native

#### falcon-h1-16b-c8 (passed, 5 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | CPU per 1,000 calls | Allocations per call | Peak sampled RSS | VmHWM | Watcher starts / requests (resource interval; lifetime) |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| falcon-native-no-watcher | 5/5 | 34604 [34263-34965] (n=5) | 3460/s [3426-3496] (n=5) | 1998.8 us [1974.3-2015.2] (n=5) | 3375.1 us [3342.3-3424.3] (n=5) | 4161.5 us [4096.0-4227.1] (n=5) | 5111.8 us [5111.8-5406.7] (n=5) | 6822.1 us [6696.6-7561.5] (n=5) | 0.2883 s [0.2857-0.2917] (n=5) | 544.5 [544.4-544.5] (n=5) | 56172 kB [55204-56376] (n=5) | 56172 kB [55216-56400] (n=5) (window) | 0/34209; 0/51732, 0/34286; 0/51631, 0/34320; 0/51477, 0/34611; 0/52100, 0/33913; 0/51267 |
| falcon-native | 5/5 | 32505 [31712-33263] (n=5) | 3250/s [3171-3326] (n=5) | 2375.7 us [2310.1-2424.8] (n=5) | 2883.6 us [2736.1-2965.5] (n=5) | 3489.8 us [3391.5-3588.1] (n=5) | 4259.8 us [4161.5-8159.2] (n=5) | 5937.3 us [5231.0-19396.7] (n=5) | 0.3075 s [0.2984-0.3153] (n=5) | 549.7 [549.4-549.7] (n=5) | 56572 kB [55696-56808] (n=5) | 56580 kB [55752-56900] (n=5) (window) | 31383/31384; 47615/47615, 31659/31661; 47969/47969, 32170/32171; 48818/48818, 32934/32937; 49883/49883, 32244/32244; 48381/48381 |


Order by round: 1: falcon-native-no-watcher, falcon-native, go:h1-plain-pooled; 2: falcon-native, go:h1-plain-pooled, falcon-native-no-watcher; 3: go:h1-plain-pooled, falcon-native-no-watcher, falcon-native; 4: falcon-native-no-watcher, falcon-native, go:h1-plain-pooled; 5: falcon-native, go:h1-plain-pooled, falcon-native-no-watcher

#### first-call-connect (passed, 3 round(s))

| Entry | Passed runs | First calls | Minimum | Median | Maximum | Requires (outside, median) |
| --- | --- | --- | --- | --- | --- | --- |
| per-call+tls | 3/3 | 60 | 18.3 ms | 18.8 ms | 22.5 ms | 147.2 ms |
| threaded | 3/3 | 60 | 3.3 ms | 3.6 ms | 4.8 ms | 147.2 ms |
| hyper-per-call | 3/3 | 60 | 1.4 ms | 1.6 ms | 2.3 ms | 62.0 ms |
| hyper-per-call+tls | 3/3 | 60 | 32.4 ms | 32.8 ms | 35.5 ms | 62.8 ms |
| net-http | 3/3 | 60 | 1.2 ms | 1.3 ms | 2.3 ms | 76.5 ms |
| per-call | 3/3 | 60 | 16.5 ms | 17.0 ms | 18.1 ms | 147.1 ms |
| hyper-pooled | 3/3 | 60 | 1.5 ms | 1.7 ms | 3.6 ms | 62.2 ms |
| threaded+tls | 3/3 | 60 | 17.5 ms | 18.0 ms | 20.6 ms | 147.7 ms |
| hyper-pooled+tls | 3/3 | 60 | 32.1 ms | 33.0 ms | 36.2 ms | 62.2 ms |
| net-http+tls | 3/3 | 60 | 15.2 ms | 15.5 ms | 17.3 ms | 76.3 ms |

Each first call is timed from just before the transport and client are built until the call returns, after the libraries were required and the payload generated (bench/lib/first_call.rb). It is reported as a whole, never attributed to a part.

Order by round: 1: per-call+tls, threaded, hyper-per-call, hyper-per-call+tls, net-http, per-call, hyper-pooled, threaded+tls, hyper-pooled+tls, net-http+tls; 2: hyper-pooled+tls, hyper-pooled, net-http+tls, threaded, hyper-per-call+tls, net-http, per-call, per-call+tls, hyper-per-call, threaded+tls; 3: threaded+tls, hyper-per-call+tls, hyper-pooled+tls, net-http, per-call, hyper-pooled, threaded, net-http+tls, per-call+tls, hyper-per-call

#### first-call-grpc (passed, 3 round(s))

| Entry | Passed runs | First calls | Minimum | Median | Maximum | Requires (outside, median) |
| --- | --- | --- | --- | --- | --- | --- |
| threaded+tls | 3/3 | 60 | 18.8 ms | 19.8 ms | 24.1 ms | 148.0 ms |
| per-call | 3/3 | 60 | 18.0 ms | 18.7 ms | 23.3 ms | 147.7 ms |
| hyper-pooled+tls | 3/3 | 60 | 32.4 ms | 33.3 ms | 61.9 ms | 63.0 ms |
| per-call+tls | 3/3 | 60 | 19.5 ms | 20.5 ms | 24.3 ms | 148.0 ms |
| hyper-pooled | 3/3 | 60 | 1.6 ms | 1.8 ms | 4.8 ms | 62.4 ms |
| hyper-per-call+tls | 3/3 | 60 | 32.4 ms | 33.0 ms | 36.1 ms | 62.9 ms |
| hyper-per-call | 3/3 | 60 | 1.6 ms | 1.8 ms | 6.9 ms | 62.7 ms |
| threaded | 3/3 | 60 | 4.6 ms | 5.1 ms | 7.6 ms | 148.2 ms |

Each first call is timed from just before the transport and client are built until the call returns, after the libraries were required and the payload generated (bench/lib/first_call.rb). It is reported as a whole, never attributed to a part.

Order by round: 1: threaded+tls, per-call, hyper-pooled+tls, per-call+tls, hyper-pooled, hyper-per-call+tls, hyper-per-call, threaded; 2: hyper-per-call+tls, hyper-pooled, per-call, threaded, hyper-per-call, per-call+tls, hyper-pooled+tls, threaded+tls; 3: hyper-pooled+tls, threaded+tls, threaded, hyper-pooled, hyper-per-call+tls, per-call, per-call+tls, hyper-per-call

#### fresh-connect-1k-c1 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | CPU per 1,000 calls | Allocations per call | Peak sampled RSS | VmHWM | Checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| hyper-per-call+tls | 3/3 | 8925 [8861-8944] (n=3) | 892/s [886-894] (n=3) | 1089.5 us [1081.3-1089.5] (n=3) | 1237.0 us [1228.8-1261.6] (n=3) | 1753.1 us [1736.7-1777.7] (n=3) | - | 5423.9 us [4754.4-6050.3] (n=3) | 0.8049 s [0.8011-0.8095] (n=3) | 152.1 [152.1-152.1] (n=3) | 44268 kB [44268-44360] (n=3) | 44300 kB [44252-44400] (n=3) (window) | 146 ns [133-197] (n=3) per call |
| net-http | 3/3 | 18670 [18046-18800] (n=3) | 1867/s [1805-1880] (n=3) | 501.8 us [501.8-507.9] (n=3) | 602.1 us [602.1-610.3] (n=3) | 1081.3 us [1073.2-1196.0] (n=3) | 2007.0 us [1843.2-6094.8] (n=3) | 6505.1 us [3257.4-15781.4] (n=3) | 0.5129 s [0.5119-0.5183] (n=3) | 479.1 [479.1-479.1] (n=3) | 45380 kB [45372-46188] (n=3) | 46448 kB [46272-46456] (n=3) (window) | 130 ns [121-135] (n=3) per call |
| hyper-pooled+tls | 3/3 | 29273 [28991-29327] (n=3) | 2927/s [2899-2933] (n=3) | 323.6 us [323.6-325.6] (n=3) | 383.0 us [383.0-383.0] (n=3) | 745.5 us [733.2-798.7] (n=3) | 1450.0 us [1253.4-2506.8] (n=3) | 6457.1 us [4593.0-6577.2] (n=3) | 0.2673 s [0.2662-0.2677] (n=3) | 152.0 [152.0-152.0] (n=3) | 45076 kB [44988-45124] (n=3) | 45200 kB [45104-45244] (n=3) (window) | 135 ns [124-147] (n=3) per call |
| hyper-per-call | 3/3 | 19906 [19794-20057] (n=3) | 1991/s [1979-2006] (n=3) | 475.1 us [471.0-479.2] (n=3) | 569.3 us [565.2-573.4] (n=3) | 1028.1 us [1003.5-1036.3] (n=3) | 1876.0 us [1744.9-1884.2] (n=3) | 4551.8 us [3495.4-4610.6] (n=3) | 0.4770 s [0.4728-0.4770] (n=3) | 152.1 [152.1-152.1] (n=3) | 43008 kB [42984-43228] (n=3) | 43088 kB [43072-43312] (n=3) (window) | 147 ns [134-161] (n=3) per call |
| per-call+tls | 3/3 | 2912 [2911-2938] (n=3) | 291/s [291-294] (n=3) | 3309.6 us [3309.6-3342.3] (n=3) | 3981.3 us [3915.8-3981.3] (n=3) | 5111.8 us [4849.7-5341.2] (n=3) | - | 8793.6 us [7991.2-9176.5] (n=3) | 3.2416 s [3.2163-3.2447] (n=3) | 1568.1 [1567.9-1568.1] (n=3) | 57668 kB [57324-60152] (n=3) | 58068 kB [57596-60412] (n=3) (window) | 134 ns [127-155] (n=3) per call |
| per-call | 3/3 | 4905 [4865-4988] (n=3) | 490/s [486-499] (n=3) | 1966.1 us [1925.1-1974.3] (n=3) | 2375.7 us [2310.1-2408.4] (n=3) | 3080.2 us [2965.5-3211.3] (n=3) | - | 6741.6 us [5454.4-7096.7] (n=3) | 2.0162 s [1.9822-2.0325] (n=3) | 1496.8 [1496.6-1496.9] (n=3) | 53264 kB [52888-54500] (n=3) | 53516 kB [52964-54724] (n=3) (window) | 146 ns [139-148] (n=3) per call |
| hyper-pooled | 3/3 | 30900 [30569-30964] (n=3) | 3090/s [3057-3096] (n=3) | 307.2 us [307.2-313.3] (n=3) | 364.5 us [362.5-364.5] (n=3) | 720.9 us [704.5-720.9] (n=3) | 1441.8 us [1441.8-1540.1] (n=3) | 4321.4 us [3576.3-4517.3] (n=3) | 0.2474 s [0.2463-0.2503] (n=3) | 152.0 [152.0-152.0] (n=3) | 43260 kB [43056-43304] (n=3) | 43376 kB [43180-43424] (n=3) (window) | 137 ns [134-142] (n=3) per call |
| net-http+tls | 3/3 | 5990 [5983-5992] (n=3) | 599/s [598-599] (n=3) | 1581.1 us [1581.1-1589.2] (n=3) | 1966.1 us [1949.7-1974.3] (n=3) | 2719.7 us [2703.4-2785.3] (n=3) | - | 6970.6 us [5722.0-7174.3] (n=3) | 1.4782 s [1.4741-1.4847] (n=3) | 535.1 [535.1-535.1] (n=3) | 52284 kB [51732-52488] (n=3) | 52328 kB [51768-52528] (n=3) (window) | 135 ns [127-142] (n=3) per call |

Note: hyper's native (Rust) memory appears only in RSS; GC and allocation counters do not see it.
Note: closed-loop throughput counts calls completed inside the window.

Order by round: 1: hyper-per-call+tls, net-http, hyper-pooled+tls, go:h2-tls-pooled, go:h2-plain-per-call, hyper-per-call, go:h2-tls-per-call, per-call+tls, go:h2-plain-pooled, per-call, hyper-pooled, go:h1-tls-per-call, net-http+tls, go:h1-plain-per-call; 2: go:h2-plain-per-call, go:h1-tls-per-call, per-call, per-call+tls, net-http, hyper-pooled, go:h2-plain-pooled, go:h2-tls-per-call, hyper-per-call, go:h1-plain-per-call, net-http+tls, hyper-pooled+tls, go:h2-tls-pooled, hyper-per-call+tls; 3: go:h1-plain-per-call, go:h2-plain-per-call, go:h1-tls-per-call, net-http+tls, hyper-per-call+tls, go:h2-plain-pooled, per-call+tls, go:h2-tls-pooled, go:h2-tls-per-call, hyper-pooled+tls, hyper-per-call, net-http, hyper-pooled, per-call

#### fresh-connect-1k-c8 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | CPU per 1,000 calls | Allocations per call | Peak sampled RSS | VmHWM | Checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| hyper-per-call | 3/3 | 46222 [46005-46669] (n=3) | 4622/s [4600-4667] (n=3) | 1646.6 us [1646.6-1663.0] (n=3) | 2261.0 us [2261.0-2277.4] (n=3) | 3178.5 us [3145.7-3227.6] (n=3) | 4751.4 us [4653.1-6258.7] (n=3) | 8316.3 us [7884.3-78436.6] (n=3) | 0.3590 s [0.3586-0.3617] (n=3) | 152.0 [152.0-152.0] (n=3) | 48488 kB [48456-49220] (n=3) | 48644 kB [48516-49328] (n=3) (window) | 128 ns [125-164] (n=3) per call |
| hyper-per-call+tls | 3/3 | 25038 [23288-25655] (n=3) | 2504/s [2329-2566] (n=3) | 3014.7 us [2981.9-3276.8] (n=3) | 4390.9 us [4194.3-4718.6] (n=3) | 6717.4 us [6062.1-6848.5] (n=3) | 8847.4 us [8126.5-9109.5] (n=3) | 12747.7 us [11828.6-14296.3] (n=3) | 0.6491 s [0.6417-0.7085] (n=3) | 152.1 [152.0-152.1] (n=3) | 48056 kB [47808-48112] (n=3) | 48156 kB [47748-48216] (n=3) (window) | 148 ns [128-148] (n=3) per call |
| net-http | 3/3 | 20809 [19537-20848] (n=3) | 2081/s [1954-2085] (n=3) | 3784.7 us [3784.7-4079.6] (n=3) | 4358.1 us [4358.1-4685.8] (n=3) | 5242.9 us [5242.9-5767.2] (n=3) | 7438.3 us [6914.0-7766.0] (n=3) | 13091.1 us [9976.4-15964.8] (n=3) | 0.5285 s [0.5278-0.5617] (n=3) | 479.0 [479.0-479.1] (n=3) | 47040 kB [46688-48132] (n=3) | 47112 kB [46808-48228] (n=3) (window) | 124 ns [123-152] (n=3) per call |
| per-call | 3/3 | 4768 [4730-4826] (n=3) | 477/s [473-483] (n=3) | 16646.1 us [16449.5-16711.7] (n=3) | 18874.4 us [18612.2-19136.5] (n=3) | 22806.5 us [22020.1-23855.1] (n=3) | - | 35550.8 us [28961.1-37709.8] (n=3) | 2.1786 s [2.1586-2.1930] (n=3) | 1497.4 [1496.9-1497.7] (n=3) | 56620 kB [56316-61948] (n=3) | 56748 kB [56272-61940] (n=3) (window) | 130 ns [127-133] (n=3) per call |
| per-call+tls | 3/3 | 2993 [2947-2999] (n=3) | 299/s [295-300] (n=3) | 26476.5 us [26214.4-26738.7] (n=3) | 30146.6 us [29884.4-30801.9] (n=3) | 36438.0 us [35651.6-38535.2] (n=3) | - | 43764.0 us [43335.1-50193.1] (n=3) | 3.4440 s [3.4368-3.4875] (n=3) | 1568.6 [1568.3-1568.8] (n=3) | 59384 kB [59384-59436] (n=3) | 59612 kB [59492-59652] (n=3) (window) | 133 ns [127-144] (n=3) per call |
| net-http+tls | 3/3 | 6693 [6666-6719] (n=3) | 669/s [667-672] (n=3) | 11730.9 us [11665.4-11796.5] (n=3) | 13828.1 us [13631.5-13893.6] (n=3) | 17039.4 us [17039.4-17301.5] (n=3) | - | 25706.5 us [21430.3-27079.8] (n=3) | 1.5264 s [1.5206-1.5342] (n=3) | 534.9 [534.6-535.2] (n=3) | 54696 kB [54436-55304] (n=3) | 54820 kB [54456-55240] (n=3) (window) | 126 ns [124-140] (n=3) per call |
| hyper-pooled+tls | 3/3 | 75942 [74524-76472] (n=3) | 7594/s [7452-7647] (n=3) | 991.2 us [991.2-1011.7] (n=3) | 1384.4 us [1376.3-1417.2] (n=3) | 1966.1 us [1867.8-1998.8] (n=3) | 3670.0 us [3670.0-3850.2] (n=3) | 7161.0 us [6996.2-7506.0] (n=3) | 0.2104 s [0.2097-0.2139] (n=3) | 152.0 [152.0-152.0] (n=3) | 49668 kB [49520-50184] (n=3) | 50424 kB [50304-50528] (n=3) (window) | 139 ns [122-145] (n=3) per call |
| hyper-pooled | 3/3 | 76093 [75838-76718] (n=3) | 7609/s [7584-7672] (n=3) | 987.1 us [983.0-991.2] (n=3) | 1392.6 us [1368.1-1400.8] (n=3) | 1957.9 us [1892.4-1966.1] (n=3) | 3751.9 us [3489.8-3833.9] (n=3) | 7494.1 us [6265.5-8078.2] (n=3) | 0.2058 s [0.2044-0.2066] (n=3) | 152.0 [152.0-152.0] (n=3) | 48008 kB [47916-48484] (n=3) | 48412 kB [48264-48480] (n=3) (window) | 142 ns [137-213] (n=3) per call |

Note: hyper's native (Rust) memory appears only in RSS; GC and allocation counters do not see it.
Note: closed-loop throughput counts calls completed inside the window.

Order by round: 1: hyper-per-call, go:h2-tls-pooled, go:h2-plain-pooled, hyper-per-call+tls, go:h1-tls-per-call, go:h1-plain-per-call, net-http, go:h2-tls-per-call, per-call, per-call+tls, net-http+tls, hyper-pooled+tls, go:h2-plain-per-call, hyper-pooled; 2: net-http+tls, go:h2-plain-per-call, per-call+tls, hyper-pooled, hyper-per-call+tls, go:h2-tls-per-call, hyper-per-call, go:h2-plain-pooled, hyper-pooled+tls, per-call, go:h2-tls-pooled, go:h1-tls-per-call, go:h1-plain-per-call, net-http; 3: go:h1-plain-per-call, go:h2-plain-pooled, go:h1-tls-per-call, net-http+tls, hyper-per-call, per-call, go:h2-plain-per-call, hyper-pooled+tls, hyper-pooled, hyper-per-call+tls, go:h2-tls-per-call, net-http, per-call+tls, go:h2-tls-pooled

#### fresh-grpc-1k-c1 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | CPU per 1,000 calls | Allocations per call | Peak sampled RSS | VmHWM | Checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| hyper-per-call | 3/3 | 17193 [17111-17228] (n=3) | 1719/s [1711-1723] (n=3) | 548.9 us [548.9-553.0] (n=3) | 671.7 us [667.6-679.9] (n=3) | 1310.7 us [1294.3-1376.3] (n=3) | 2539.5 us [2490.4-2605.1] (n=3) | 5277.9 us [5028.9-5718.7] (n=3) | 0.6754 s [0.6732-0.6788] (n=3) | 202.1 [202.1-202.1] (n=3) | 43840 kB [43792-44220] (n=3) | 43916 kB [43860-44292] (n=3) (window) | 125 ns [120-132] (n=3) per call |
| hyper-pooled+tls | 3/3 | 25143 [24412-25710] (n=3) | 2514/s [2441-2571] (n=3) | 376.8 us [366.6-376.8] (n=3) | 454.7 us [444.4-460.8] (n=3) | 1044.5 us [1019.9-1114.1] (n=3) | 2162.7 us [1867.8-3358.7] (n=3) | 5724.8 us [5105.0-37446.0] (n=3) | 0.4095 s [0.4026-0.4126] (n=3) | 202.0 [202.0-202.0] (n=3) | 45980 kB [45972-46012] (n=3) | 46060 kB [46052-46108] (n=3) (window) | 124 ns [123-125] (n=3) per call |
| per-call | 3/3 | 3053 [2992-3080] (n=3) | 305/s [299-308] (n=3) | 3162.1 us [3162.1-3260.4] (n=3) | 3751.9 us [3735.6-3833.9] (n=3) | 5079.0 us [4751.4-5308.4] (n=3) | - | 9326.7 us [8168.0-10798.5] (n=3) | 3.3322 s [3.3047-3.3944] (n=3) | 2205.4 [2205.2-2205.4] (n=3) | 52396 kB [51500-53552] (n=3) | 52376 kB [51532-53612] (n=3) (window) | 135 ns [134-193] (n=3) per call |
| hyper-per-call+tls | 3/3 | 8526 [8478-8608] (n=3) | 853/s [848-861] (n=3) | 1122.3 us [1122.3-1130.5] (n=3) | 1318.9 us [1302.5-1327.1] (n=3) | 2129.9 us [2007.0-2162.7] (n=3) | - | 6675.6 us [6406.6-6939.1] (n=3) | 0.9994 s [0.9969-1.0086] (n=3) | 202.1 [202.1-202.1] (n=3) | 45320 kB [45304-46604] (n=3) | 45360 kB [45344-46644] (n=3) (window) | 127 ns [123-130] (n=3) per call |
| per-call+tls | 3/3 | 2047 [2046-2092] (n=3) | 205/s [205-209] (n=3) | 4784.1 us [4685.8-4784.1] (n=3) | 5537.8 us [5406.7-5570.6] (n=3) | 7110.7 us [6979.6-7143.4] (n=3) | - | 10549.2 us [9594.7-11705.9] (n=3) | 4.7712 s [4.6675-4.7820] (n=3) | 2293.5 [2293.1-2293.9] (n=3) | 54948 kB [53292-55748] (n=3) | 55096 kB [53344-55860] (n=3) (window) | 125 ns [125-136] (n=3) per call |
| hyper-pooled | 3/3 | 26078 [25934-26119] (n=3) | 2608/s [2593-2612] (n=3) | 362.5 us [360.4-362.5] (n=3) | 440.3 us [440.3-440.3] (n=3) | 1036.3 us [1007.6-1073.2] (n=3) | 1990.7 us [1818.6-2490.4] (n=3) | 5116.1 us [4779.5-5968.6] (n=3) | 0.3978 s [0.3972-0.3978] (n=3) | 202.0 [202.0-202.0] (n=3) | 45080 kB [44040-45388] (n=3) | 45184 kB [44132-45492] (n=3) (window) | 133 ns [132-142] (n=3) per call |

Note: hyper's native (Rust) memory appears only in RSS; GC and allocation counters do not see it.
Note: closed-loop throughput counts calls completed inside the window.

Order by round: 1: hyper-per-call, hyper-pooled+tls, go:h2-tls-pooled, per-call, go:h2-plain-per-call, hyper-per-call+tls, go:h2-plain-pooled, go:h2-tls-per-call, per-call+tls, hyper-pooled; 2: go:h2-tls-pooled, per-call+tls, per-call, go:h2-tls-per-call, hyper-pooled, hyper-pooled+tls, hyper-per-call, go:h2-plain-pooled, go:h2-plain-per-call, hyper-per-call+tls; 3: hyper-pooled+tls, go:h2-tls-pooled, per-call+tls, go:h2-plain-per-call, go:h2-tls-per-call, hyper-per-call, hyper-per-call+tls, hyper-pooled, per-call, go:h2-plain-pooled

#### fresh-grpc-1k-c8 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | CPU per 1,000 calls | Allocations per call | Peak sampled RSS | VmHWM | Checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| per-call+tls | 3/3 | 2035 [2018-2040] (n=3) | 204/s [202-204] (n=3) | 39059.5 us [38797.3-39321.6] (n=3) | 42729.5 us [42729.5-42991.6] (n=3) | 50331.6 us [49545.2-52428.8] (n=3) | - | 61218.4 us [59306.9-63004.8] (n=3) | 5.1374 s [5.1242-5.1711] (n=3) | 2293.8 [2293.4-2298.2] (n=3) | 60356 kB [59516-62292] (n=3) | 60396 kB [59480-62876] (n=3) (window) | 142 ns [125-166] (n=3) per call |
| hyper-pooled | 3/3 | 37617 [37612-38543] (n=3) | 3762/s [3761-3854] (n=3) | 2064.4 us [2015.2-2072.6] (n=3) | 2916.4 us [2867.2-2932.7] (n=3) | 3964.9 us [3899.4-3997.7] (n=3) | 5308.4 us [5111.8-5472.3] (n=3) | 10002.0 us [9508.3-11638.0] (n=3) | 0.3928 s [0.3871-0.3939] (n=3) | 202.0 [202.0-202.0] (n=3) | 50024 kB [48960-50100] (n=3) | 50108 kB [49868-50204] (n=3) (window) | 130 ns [129-135] (n=3) per call |
| per-call | 3/3 | 2762 [2704-2763] (n=3) | 276/s [270-276] (n=3) | 28704.8 us [28704.8-29229.1] (n=3) | 31719.4 us [31457.3-32374.8] (n=3) | 38273.0 us [36700.2-40108.0] (n=3) | - | 46079.6 us [41293.1-46640.5] (n=3) | 3.8356 s [3.8125-3.8953] (n=3) | 2206.4 [2204.8-2207.0] (n=3) | 55280 kB [55172-55304] (n=3) | 55332 kB [55296-55560] (n=3) (window) | 134 ns [129-139] (n=3) per call |
| hyper-per-call | 3/3 | 27090 [26570-27807] (n=3) | 2709/s [2657-2781] (n=3) | 2850.8 us [2818.0-2867.2] (n=3) | 4030.5 us [3899.4-4046.8] (n=3) | 5341.2 us [5144.6-6193.2] (n=3) | 7340.0 us [6422.5-23986.2] (n=3) | 12603.9 us [8292.7-55811.0] (n=3) | 0.5889 s [0.5843-0.5973] (n=3) | 202.0 [202.0-202.0] (n=3) | 48112 kB [48072-48152] (n=3) | 48080 kB [48040-48228] (n=3) (window) | 130 ns [125-158] (n=3) per call |
| hyper-pooled+tls | 3/3 | 37536 [37486-38998] (n=3) | 3754/s [3749-3900] (n=3) | 2048.0 us [1966.1-2072.6] (n=3) | 2932.7 us [2883.6-2949.1] (n=3) | 4063.2 us [4030.5-4079.6] (n=3) | 5374.0 us [5242.9-6881.3] (n=3) | 8340.7 us [8003.1-72212.8] (n=3) | 0.3987 s [0.3913-0.4006] (n=3) | 202.0 [202.0-202.0] (n=3) | 52108 kB [51044-52204] (n=3) | 52204 kB [51960-52340] (n=3) (window) | 132 ns [132-185] (n=3) per call |
| hyper-per-call+tls | 3/3 | 20028 [20025-20262] (n=3) | 2003/s [2002-2026] (n=3) | 3850.2 us [3817.5-3850.2] (n=3) | 5308.4 us [5242.9-5308.4] (n=3) | 7241.7 us [7176.2-7503.9] (n=3) | 9699.3 us [9502.7-11468.8] (n=3) | 15159.1 us [14402.7-16305.5] (n=3) | 0.8545 s [0.8471-0.8562] (n=3) | 202.1 [202.1-202.1] (n=3) | 50328 kB [50132-50388] (n=3) | 50364 kB [50148-50424] (n=3) (window) | 128 ns [120-133] (n=3) per call |

Note: hyper's native (Rust) memory appears only in RSS; GC and allocation counters do not see it.
Note: closed-loop throughput counts calls completed inside the window.

Order by round: 1: per-call+tls, hyper-pooled, per-call, hyper-per-call, go:h2-plain-pooled, hyper-pooled+tls, go:h2-tls-pooled, hyper-per-call+tls, go:h2-plain-per-call, go:h2-tls-per-call; 2: hyper-per-call+tls, go:h2-tls-per-call, go:h2-plain-per-call, per-call+tls, hyper-pooled+tls, go:h2-tls-pooled, hyper-per-call, hyper-pooled, go:h2-plain-pooled, per-call; 3: hyper-pooled+tls, hyper-per-call, hyper-per-call+tls, go:h2-plain-pooled, go:h2-tls-per-call, per-call, go:h2-plain-per-call, go:h2-tls-pooled, hyper-pooled, per-call+tls

#### open-connect-1k-r25 (passed, 3 round(s))

Calibrated from warm-connect-1k-c64 (passed): slowest plaintext throughput 1431.5 calls/s; call deadline 1.0 s.

| Entry | Round | Status | Offered | Achieved | Cohort | Outcomes | Backlog at window end | Late starts (median, max delay) | p50 | p90 | p99 | p99.9 | max |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| hyper-pooled | 1 | passed | 357.9/s | 357.8/s | 3579 | completed 3579 | 0 queued, 1 in flight | 8 (1572.9 us, 3578.1 us) | 581.6 us | 696.3 us | 1474.6 us | - | 5320.4 us |
| hyper-pooled | 2 | passed | 357.9/s | 357.8/s | 3579 | completed 3579 | 0 queued, 1 in flight | 17 (1900.5 us, 3198.6 us) | 565.2 us | 663.6 us | 1941.5 us | - | 5856.8 us |
| hyper-pooled | 3 | passed | 357.9/s | 357.8/s | 3579 | completed 3579 | 0 queued, 1 in flight | 9 (1613.8 us, 2424.7 us) | 561.2 us | 647.2 us | 1466.4 us | - | 5833.3 us |
| threaded | 1 | passed | 357.9/s | 357.9/s | 3579 | completed 3579 | 0 queued, 1 in flight | 7 (1589.2 us, 5643.4 us) | 1138.7 us | 1368.1 us | 2293.8 us | - | 8742.4 us |
| threaded | 2 | passed | 357.9/s | 357.9/s | 3579 | completed 3579 | 0 queued, 1 in flight | 10 (1343.5 us, 3565.0 us) | 1122.3 us | 1351.7 us | 2244.6 us | - | 7287.7 us |
| threaded | 3 | passed | 357.9/s | 357.9/s | 3579 | completed 3579 | 0 queued, 1 in flight | 16 (1785.9 us, 2856.3 us) | 1130.5 us | 1359.9 us | 2293.8 us | - | 5417.1 us |

Latency is time to success from each call's intended start. A rank that unsuccessful calls reach shows "no success by the deadline". Achieved counts calls completed inside the window. The backlog counts arrivals due by the window's end that were still waiting for a worker (queued) or running (in flight) at that moment. A late start began more than 1 ms after its intended start.

Order by round: 1: hyper-pooled, threaded; 2: threaded, hyper-pooled; 3: hyper-pooled, threaded

#### open-connect-1k-r50 (passed, 3 round(s))

| Entry | Round | Status | Offered | Achieved | Cohort | Outcomes | Backlog at window end | Late starts (median, max delay) | p50 | p90 | p99 | p99.9 | max |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| threaded | 1 | passed | 715.8/s | 715.7/s | 7158 | completed 7158 | 0 queued, 1 in flight | 199 (3096.6 us, 55465.2 us) | 933.9 us | 1318.9 us | 35389.4 us | - | 85381.3 us |
| threaded | 2 | passed | 715.8/s | 715.7/s | 7158 | completed 7158 | 0 queued, 1 in flight | 155 (2801.7 us, 19092.8 us) | 938.0 us | 1286.1 us | 11534.3 us | - | 64667.3 us |
| threaded | 3 | passed | 715.8/s | 715.7/s | 7158 | completed 7158 | 0 queued, 1 in flight | 174 (7864.3 us, 48973.1 us) | 938.0 us | 1278.0 us | 44040.2 us | - | 116763.0 us |
| hyper-pooled | 1 | passed | 715.8/s | 722.0/s | 7158 | completed 7158 | 0 queued, 1 in flight | 152 (6881.3 us, 30161.1 us) | 471.0 us | 593.9 us | 20971.5 us | - | 54536.3 us |
| hyper-pooled | 2 | passed | 715.8/s | 715.7/s | 7158 | completed 7158 | 0 queued, 1 in flight | 18 (1302.5 us, 2639.9 us) | 460.8 us | 548.9 us | 1335.3 us | - | 5396.4 us |
| hyper-pooled | 3 | passed | 715.8/s | 715.7/s | 7158 | completed 7158 | 0 queued, 1 in flight | 19 (1548.3 us, 2444.6 us) | 462.8 us | 540.7 us | 1310.7 us | - | 6014.2 us |

Latency is time to success from each call's intended start. A rank that unsuccessful calls reach shows "no success by the deadline". Achieved counts calls completed inside the window. The backlog counts arrivals due by the window's end that were still waiting for a worker (queued) or running (in flight) at that moment. A late start began more than 1 ms after its intended start.

Order by round: 1: threaded, hyper-pooled; 2: hyper-pooled, threaded; 3: threaded, hyper-pooled

#### open-connect-1k-r75 (passed, 3 round(s))

| Entry | Round | Status | Offered | Achieved | Cohort | Outcomes | Backlog at window end | Late starts (median, max delay) | p50 | p90 | p99 | p99.9 | max |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| threaded | 1 | passed | 1073.6/s | 1073.6/s | 10736 | completed 10736 | 0 queued, 1 in flight | 407 (1245.2 us, 3651.3 us) | 1187.8 us | 2506.8 us | 3866.6 us | 6586.4 us | 8706.7 us |
| threaded | 2 | passed | 1073.6/s | 1073.6/s | 10736 | completed 10736 | 1 queued, 2 in flight | 258 (1237.0 us, 3434.2 us) | 1187.8 us | 2375.7 us | 3932.2 us | 6914.0 us | 10302.6 us |
| threaded | 3 | passed | 1073.6/s | 1073.8/s | 10736 | completed 10736 | 0 queued, 1 in flight | 738 (1638.4 us, 11558.1 us) | 1278.0 us | 2703.4 us | 9764.9 us | 21233.7 us | 22894.5 us |
| hyper-pooled | 1 | passed | 1073.6/s | 1073.6/s | 10736 | completed 10736 | 0 queued, 1 in flight | 17 (1490.9 us, 2725.4 us) | 442.4 us | 520.2 us | 1327.1 us | 3162.1 us | 6108.4 us |
| hyper-pooled | 2 | passed | 1073.6/s | 1073.6/s | 10736 | completed 10736 | 0 queued, 1 in flight | 50 (1761.3 us, 3199.2 us) | 446.5 us | 528.4 us | 1605.6 us | 4227.1 us | 6191.5 us |
| hyper-pooled | 3 | passed | 1073.6/s | 1073.6/s | 10736 | completed 10736 | 0 queued, 1 in flight | 26 (1572.9 us, 3684.5 us) | 444.4 us | 516.1 us | 1310.7 us | 3538.9 us | 7418.3 us |

Latency is time to success from each call's intended start. A rank that unsuccessful calls reach shows "no success by the deadline". Achieved counts calls completed inside the window. The backlog counts arrivals due by the window's end that were still waiting for a worker (queued) or running (in flight) at that moment. A late start began more than 1 ms after its intended start.

Order by round: 1: threaded, hyper-pooled; 2: hyper-pooled, threaded; 3: threaded, hyper-pooled

#### open-grpc-1k-r25 (passed, 3 round(s))

Calibrated from warm-grpc-1k-c64 (passed): slowest plaintext throughput 693.7 calls/s; call deadline 1.204 s.

| Entry | Round | Status | Offered | Achieved | Cohort | Outcomes | Backlog at window end | Late starts (median, max delay) | p50 | p90 | p99 | p99.9 | max |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| hyper-pooled | 1 | passed | 173.4/s | 173.3/s | 1734 | completed 1734 | 0 queued, 1 in flight | 7 (1359.9 us, 2506.9 us) | 679.9 us | 847.9 us | 1900.5 us | - | 5346.6 us |
| hyper-pooled | 2 | passed | 173.4/s | 173.4/s | 1734 | completed 1734 | 0 queued, 1 in flight | 12 (1269.8 us, 2299.9 us) | 684.0 us | 876.5 us | 2023.4 us | - | 5677.5 us |
| hyper-pooled | 3 | passed | 173.4/s | 173.3/s | 1734 | completed 1734 | 0 queued, 1 in flight | 6 (1695.7 us, 2992.4 us) | 679.9 us | 843.8 us | 1916.9 us | - | 5233.4 us |
| threaded | 1 | passed | 173.4/s | 173.4/s | 1734 | completed 1734 | 0 queued, 1 in flight | 5 (1482.8 us, 2854.2 us) | 2506.8 us | 3047.4 us | 4079.6 us | - | 8487.1 us |
| threaded | 2 | passed | 173.4/s | 173.4/s | 1734 | completed 1734 | 0 queued, 1 in flight | 2 (1097.7 us, 1744.9 us) | 2539.5 us | 3080.2 us | 4620.3 us | - | 10178.0 us |
| threaded | 3 | passed | 173.4/s | 173.4/s | 1734 | completed 1734 | 0 queued, 1 in flight | 6 (1589.2 us, 2201.1 us) | 2457.6 us | 2981.9 us | 4194.3 us | - | 8401.4 us |

Latency is time to success from each call's intended start. A rank that unsuccessful calls reach shows "no success by the deadline". Achieved counts calls completed inside the window. The backlog counts arrivals due by the window's end that were still waiting for a worker (queued) or running (in flight) at that moment. A late start began more than 1 ms after its intended start.

Order by round: 1: hyper-pooled, threaded; 2: threaded, hyper-pooled; 3: hyper-pooled, threaded

#### open-grpc-1k-r50 (passed, 3 round(s))

| Entry | Round | Status | Offered | Achieved | Cohort | Outcomes | Backlog at window end | Late starts (median, max delay) | p50 | p90 | p99 | p99.9 | max |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| threaded | 1 | passed | 346.8/s | 346.7/s | 3468 | completed 3468 | 0 queued, 2 in flight | 19 (1343.5 us, 3947.8 us) | 2211.8 us | 2867.2 us | 7372.8 us | - | 15468.6 us |
| threaded | 2 | passed | 346.8/s | 346.8/s | 3468 | completed 3468 | 0 queued, 1 in flight | 8 (1425.4 us, 3418.8 us) | 2228.2 us | 2867.2 us | 6783.0 us | - | 15223.2 us |
| threaded | 3 | passed | 346.8/s | 346.8/s | 3468 | completed 3468 | 0 queued, 1 in flight | 25 (1556.5 us, 3160.5 us) | 2261.0 us | 2867.2 us | 10027.0 us | - | 20102.6 us |
| hyper-pooled | 1 | passed | 346.8/s | 346.7/s | 3468 | completed 3468 | 0 queued, 1 in flight | 15 (1523.7 us, 3194.0 us) | 634.9 us | 790.5 us | 2064.4 us | - | 5846.9 us |
| hyper-pooled | 2 | passed | 346.8/s | 346.8/s | 3468 | completed 3468 | 0 queued, 1 in flight | 10 (1507.3 us, 2404.1 us) | 630.8 us | 741.4 us | 1728.5 us | - | 5271.4 us |
| hyper-pooled | 3 | passed | 346.8/s | 346.8/s | 3468 | completed 3468 | 0 queued, 1 in flight | 5 (1065.0 us, 2625.0 us) | 626.7 us | 733.2 us | 1679.4 us | - | 5698.9 us |

Latency is time to success from each call's intended start. A rank that unsuccessful calls reach shows "no success by the deadline". Achieved counts calls completed inside the window. The backlog counts arrivals due by the window's end that were still waiting for a worker (queued) or running (in flight) at that moment. A late start began more than 1 ms after its intended start.

Order by round: 1: threaded, hyper-pooled; 2: hyper-pooled, threaded; 3: threaded, hyper-pooled

#### open-grpc-1k-r75 (passed, 3 round(s))

| Entry | Round | Status | Offered | Achieved | Cohort | Outcomes | Backlog at window end | Late starts (median, max delay) | p50 | p90 | p99 | p99.9 | max |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| hyper-pooled | 1 | passed | 520.3/s | 520.2/s | 5203 | completed 5203 | 0 queued, 1 in flight | 19 (1638.4 us, 2968.1 us) | 565.2 us | 688.1 us | 1761.3 us | - | 5594.3 us |
| hyper-pooled | 2 | passed | 520.3/s | 520.2/s | 5203 | completed 5203 | 0 queued, 1 in flight | 8 (1351.7 us, 2285.6 us) | 569.3 us | 692.2 us | 1712.1 us | - | 5207.9 us |
| hyper-pooled | 3 | passed | 520.3/s | 520.2/s | 5203 | completed 5203 | 0 queued, 1 in flight | 12 (1663.0 us, 2417.0 us) | 569.3 us | 688.1 us | 1663.0 us | - | 7815.1 us |
| threaded | 1 | passed | 520.3/s | 519.7/s | 5203 | completed 5203 | 1 queued, 10 in flight | 1618 (1261.6 us, 9360.1 us) | 10551.3 us | 16580.6 us | 56623.1 us | - | 83438.4 us |
| threaded | 2 | passed | 520.3/s | 520.8/s | 5203 | completed 5203 | 1 queued, 3 in flight | 1726 (1302.5 us, 13132.4 us) | 10813.4 us | 18087.9 us | 74973.2 us | - | 97436.5 us |
| threaded | 3 | passed | 520.3/s | 520.2/s | 5203 | completed 5203 | 1 queued, 4 in flight | 1665 (1253.4 us, 6462.4 us) | 10616.8 us | 16449.5 us | 24903.7 us | - | 35749.3 us |

Latency is time to success from each call's intended start. A rank that unsuccessful calls reach shows "no success by the deadline". Achieved counts calls completed inside the window. The backlog counts arrivals due by the window's end that were still waiting for a worker (queued) or running (in flight) at that moment. A late start began more than 1 ms after its intended start.

Order by round: 1: hyper-pooled, threaded; 2: threaded, hyper-pooled; 3: threaded, hyper-pooled

### Go references

Each reference shows what loopback, this machine and the harness allowed for one wire topology with the Go peer on both sides. It says nothing about which side set a Ruby run's pace and suppresses no comparison.

| Group | Reference | Passed | Throughput | p50 | p99 | max |
| --- | --- | --- | --- | --- | --- | --- |
| warm-connect-16b-c1 | go:h2-plain-pooled | 3 | 5086/s [5079-5152] (n=3) | 186.4 us [186.4-188.4] (n=3) | 313.3 us [305.2-317.4] (n=3) | 4953.3 us [3220.1-25947.2] (n=3) |
| warm-connect-16b-c8 | go:h2-plain-pooled | 3 | 16260/s [16253-16454] (n=3) | 452.6 us [450.6-454.7] (n=3) | 1179.6 us [1171.5-1228.8] (n=3) | 7968.0 us [7547.2-8111.8] (n=3) |
| warm-connect-16b-c64 | go:h2-plain-pooled | 3 | 22027/s [21842-22140] (n=3) | 2768.9 us [2752.5-2785.3] (n=3) | 7012.4 us [7012.4-7077.9] (n=3) | 13590.6 us [13100.4-15289.5] (n=3) |
| warm-connect-1k-c1 | go:h2-plain-pooled | 5 | 4928/s [4900-4951] (n=5) | 196.6 us [196.6-198.7] (n=5) | 329.7 us [317.4-335.9] (n=5) | 3278.5 us [3156.1-5211.5] (n=5) |
| warm-connect-1k-c1 | go:h2-tls-pooled | 5 | 4753/s [4740-4766] (n=5) | 202.8 us [201.7-202.8] (n=5) | 340.0 us [337.9-344.1] (n=5) | 3342.1 us [3130.2-5695.9] (n=5) |
| warm-connect-1k-c8 | go:h2-plain-pooled | 5 | 14842/s [14620-14951] (n=5) | 495.6 us [493.6-503.8] (n=5) | 1302.5 us [1269.8-1327.1] (n=5) | 8281.6 us [6866.3-9696.3] (n=5) |
| warm-connect-1k-c8 | go:h2-tls-pooled | 5 | 14780/s [14522-14941] (n=5) | 497.7 us [495.6-503.8] (n=5) | 1359.9 us [1286.1-1400.8] (n=5) | 8626.7 us [7105.6-15809.0] (n=5) |
| warm-connect-1k-c64 | go:h2-plain-pooled | 5 | 18547/s [18506-18579] (n=5) | 3309.6 us [3293.2-3326.0] (n=5) | 7733.2 us [7634.9-7929.9] (n=5) | 15404.8 us [14265.0-71549.9] (n=5) |
| warm-connect-1k-c64 | go:h2-tls-pooled | 5 | 21222/s [21128-21305] (n=5) | 2900.0 us [2883.6-2916.4] (n=5) | 7045.1 us [6979.6-7176.2] (n=5) | 14921.1 us [13233.0-16489.8] (n=5) |
| warm-connect-64k-c1 | go:h2-plain-pooled | 3 | 3236/s [3193-3262] (n=3) | 290.8 us [288.8-292.9] (n=3) | 598.0 us [598.0-610.3] (n=3) | 5462.0 us [3405.6-6512.4] (n=3) |
| warm-connect-64k-c8 | go:h2-plain-pooled | 3 | 7717/s [7715-7750] (n=3) | 954.4 us [950.3-958.5] (n=3) | 2457.6 us [2359.3-2490.4] (n=3) | 7621.7 us [6800.8-7709.3] (n=3) |
| warm-connect-64k-c64 | go:h2-plain-pooled | 3 | 8721/s [8695-8854] (n=3) | 6717.4 us [6619.1-6717.4] (n=3) | 19529.7 us [19005.4-19529.7] (n=3) | 43272.4 us [39205.9-45322.8] (n=3) |
| warm-connect-1m-c1 | go:h2-plain-pooled | 3 | 565/s [562-567] (n=3) | 1663.0 us [1663.0-1679.4] (n=3) | 3784.7 us [3670.0-3833.9] (n=3) | 8024.2 us [5530.7-9052.7] (n=3) |
| warm-connect-1m-c8 | go:h2-plain-pooled | 3 | 815/s [808-829] (n=3) | 9175.0 us [8978.4-9306.1] (n=3) | 23330.8 us [22937.6-23593.0] (n=3) | 37375.3 us [33026.9-42070.0] (n=3) |
| warm-grpc-16b-c1 | go:h2-plain-pooled | 3 | 5945/s [5928-5992] (n=3) | 161.8 us [159.7-162.8] (n=3) | 270.3 us [270.3-278.5] (n=3) | 3350.2 us [3271.8-4340.8] (n=3) |
| warm-grpc-16b-c8 | go:h2-plain-pooled | 3 | 19560/s [19338-19650] (n=3) | 376.8 us [376.8-383.0] (n=3) | 1286.1 us [1237.0-1327.1] (n=3) | 9961.7 us [9256.2-12138.2] (n=3) |
| warm-grpc-16b-c64 | go:h2-plain-pooled | 3 | 25874/s [25860-25934] (n=3) | 2277.4 us [2277.4-2293.8] (n=3) | 7045.1 us [7012.4-7077.9] (n=3) | 15618.5 us [15302.8-16944.5] (n=3) |
| warm-grpc-1k-c1 | go:h2-plain-pooled | 5 | 5809/s [5782-6086] (n=5) | 165.9 us [157.7-166.9] (n=5) | 276.5 us [264.2-286.7] (n=5) | 3308.5 us [2936.8-3491.9] (n=5) |
| warm-grpc-1k-c1 | go:h2-tls-pooled | 5 | 5619/s [5508-5925] (n=5) | 171.0 us [161.8-172.0] (n=5) | 290.8 us [268.3-337.9] (n=5) | 3335.4 us [2709.4-3642.5] (n=5) |
| warm-grpc-1k-c8 | go:h2-plain-pooled | 5 | 16848/s [16597-17042] (n=5) | 436.2 us [434.2-440.3] (n=5) | 1466.4 us [1400.8-1654.8] (n=5) | 8677.8 us [7444.7-8910.1] (n=5) |
| warm-grpc-1k-c8 | go:h2-tls-pooled | 5 | 16777/s [16440-16938] (n=5) | 438.3 us [432.1-444.4] (n=5) | 1392.6 us [1343.5-1515.5] (n=5) | 8221.4 us [8010.2-9915.5] (n=5) |
| warm-grpc-1k-c64 | go:h2-plain-pooled | 5 | 21798/s [21440-21950] (n=5) | 2801.7 us [2768.9-2867.2] (n=5) | 7569.4 us [7438.3-7602.2] (n=5) | 14237.6 us [13569.5-20760.4] (n=5) |
| warm-grpc-1k-c64 | go:h2-tls-pooled | 5 | 21519/s [20949-21545] (n=5) | 2867.2 us [2850.8-2932.7] (n=5) | 7536.6 us [7536.6-7667.7] (n=5) | 14600.9 us [12951.5-17270.1] (n=5) |
| warm-grpc-64k-c1 | go:h2-plain-pooled | 3 | 2796/s [2767-2800] (n=3) | 342.0 us [342.0-346.1] (n=3) | 602.1 us [598.0-614.4] (n=3) | 3439.3 us [3303.9-3722.3] (n=3) |
| warm-grpc-64k-c8 | go:h2-plain-pooled | 3 | 5669/s [5598-5698] (n=3) | 1318.9 us [1310.7-1335.3] (n=3) | 3653.6 us [3620.9-3686.4] (n=3) | 9810.3 us [7975.6-10435.1] (n=3) |
| warm-grpc-64k-c64 | go:h2-plain-pooled | 3 | 5997/s [5971-6026] (n=3) | 10682.4 us [10616.8-10682.4] (n=3) | 20316.2 us [19922.9-20316.2] (n=3) | 36045.7 us [35058.6-37040.4] (n=3) |
| warm-grpc-1m-c1 | go:h2-plain-pooled | 3 | 445/s [436-452] (n=3) | 2179.1 us [2129.9-2211.8] (n=3) | 3571.7 us [3506.2-3588.1] (n=3) | 6218.8 us [5459.9-6591.2] (n=3) |
| warm-grpc-1m-c8 | go:h2-plain-pooled | 3 | 671/s [658-672] (n=3) | 11468.8 us [11141.1-11468.8] (n=3) | 24117.2 us [23986.2-28704.8] (n=3) | 35310.4 us [31113.8-47423.1] (n=3) |
| yjit-connect-1k-c1 | go:h2-plain-pooled (from warm-connect-1k-c1) | 5 | 4928/s [4900-4951] (n=5) | 196.6 us [196.6-198.7] (n=5) | 329.7 us [317.4-335.9] (n=5) | 3278.5 us [3156.1-5211.5] (n=5) |
| yjit-connect-1k-c8 | go:h2-plain-pooled (from warm-connect-1k-c8) | 5 | 14842/s [14620-14951] (n=5) | 495.6 us [493.6-503.8] (n=5) | 1302.5 us [1269.8-1327.1] (n=5) | 8281.6 us [6866.3-9696.3] (n=5) |
| yjit-grpc-1k-c1 | go:h2-plain-pooled (from warm-grpc-1k-c1) | 5 | 5809/s [5782-6086] (n=5) | 165.9 us [157.7-166.9] (n=5) | 276.5 us [264.2-286.7] (n=5) | 3308.5 us [2936.8-3491.9] (n=5) |
| yjit-grpc-1k-c8 | go:h2-plain-pooled (from warm-grpc-1k-c8) | 5 | 16848/s [16597-17042] (n=5) | 436.2 us [434.2-440.3] (n=5) | 1466.4 us [1400.8-1654.8] (n=5) | 8677.8 us [7444.7-8910.1] (n=5) |
| falcon-h1-16b-c1 | go:h1-plain-pooled | 5 | 7349/s [7096-7404] (n=5) | 130.0 us [129.0-132.1] (n=5) | 200.7 us [198.7-218.1] (n=5) | 4246.4 us [3223.4-19192.7] (n=5) |
| falcon-h1-16b-c8 | go:h1-plain-pooled | 5 | 26332/s [25962-26750] (n=5) | 231.4 us [227.3-233.5] (n=5) | 2375.7 us [2342.9-2457.6] (n=5) | 12321.0 us [11206.7-17252.0] (n=5) |
| fresh-connect-1k-c1 | go:h2-plain-per-call | 3 | 2578/s [2544-2582] (n=3) | 344.1 us [344.1-348.2] (n=3) | 651.3 us [647.2-659.5] (n=3) | 5486.3 us [4082.3-5609.0] (n=3) |
| fresh-connect-1k-c1 | go:h2-tls-per-call | 3 | 875/s [871-888] (n=3) | 1065.0 us [1056.8-1081.3] (n=3) | 1564.7 us [1523.7-1572.9] (n=3) | 5587.0 us [4799.0-5701.3] (n=3) |
| fresh-connect-1k-c1 | go:h1-plain-per-call | 3 | 3712/s [3678-3734] (n=3) | 236.5 us [236.5-238.6] (n=3) | 397.3 us [380.9-403.5] (n=3) | 3982.3 us [3444.7-4452.6] (n=3) |
| fresh-connect-1k-c1 | go:h1-tls-per-call | 3 | 989/s [965-992] (n=3) | 946.2 us [942.1-962.6] (n=3) | 1351.7 us [1351.7-1400.8] (n=3) | 7980.1 us [4460.4-37815.6] (n=3) |
| fresh-connect-1k-c1 | go:h2-plain-pooled | 3 | 4930/s [4919-4963] (n=3) | 196.6 us [196.6-197.6] (n=3) | 323.6 us [317.4-325.6] (n=3) | 3719.5 us [3221.2-3739.3] (n=3) |
| fresh-connect-1k-c1 | go:h2-tls-pooled | 3 | 4731/s [4692-4814] (n=3) | 202.8 us [199.7-205.8] (n=3) | 342.0 us [327.7-342.0] (n=3) | 3264.6 us [3144.6-5751.8] (n=3) |
| fresh-connect-1k-c8 | go:h2-plain-per-call | 3 | 7719/s [7694-7857] (n=3) | 843.8 us [831.5-847.9] (n=3) | 4063.2 us [4030.5-4145.2] (n=3) | 10971.7 us [9990.5-20297.4] (n=3) |
| fresh-connect-1k-c8 | go:h2-tls-per-call | 3 | 2723/s [2698-2763] (n=3) | 2703.4 us [2670.6-2719.7] (n=3) | 7209.0 us [6848.5-7241.7] (n=3) | 15996.9 us [14026.5-17366.6] (n=3) |
| fresh-connect-1k-c8 | go:h1-plain-per-call | 3 | 11287/s [10340-11474] (n=3) | 598.0 us [593.9-663.6] (n=3) | 2965.5 us [2785.3-3227.6] (n=3) | 12448.2 us [7618.5-20598.7] (n=3) |
| fresh-connect-1k-c8 | go:h1-tls-per-call | 3 | 3109/s [2893-3179] (n=3) | 2375.7 us [2375.7-2588.7] (n=3) | 6258.7 us [5832.7-6324.2] (n=3) | 12781.4 us [12756.2-15191.8] (n=3) |
| fresh-connect-1k-c8 | go:h2-plain-pooled | 3 | 14751/s [14694-14772] (n=3) | 501.8 us [497.7-501.8] (n=3) | 1318.9 us [1302.5-1335.3] (n=3) | 7879.2 us [7790.5-11902.2] (n=3) |
| fresh-connect-1k-c8 | go:h2-tls-pooled | 3 | 14886/s [14873-15018] (n=3) | 495.6 us [491.5-495.6] (n=3) | 1318.9 us [1310.7-1327.1] (n=3) | 8355.3 us [8230.5-11850.8] (n=3) |
| fresh-grpc-1k-c1 | go:h2-plain-per-call | 3 | 2818/s [2786-2829] (n=3) | 305.2 us [305.2-307.2] (n=3) | 688.1 us [667.6-704.5] (n=3) | 5241.3 us [3900.8-5526.5] (n=3) |
| fresh-grpc-1k-c1 | go:h2-tls-per-call | 3 | 896/s [886-903] (n=3) | 1040.4 us [1032.2-1040.4] (n=3) | 1515.5 us [1515.5-1548.3] (n=3) | 5763.1 us [5329.2-34507.9] (n=3) |
| fresh-grpc-1k-c1 | go:h2-plain-pooled | 3 | 5769/s [5718-5772] (n=3) | 167.9 us [166.9-167.9] (n=3) | 280.6 us [278.5-284.7] (n=3) | 4191.0 us [3227.5-5142.2] (n=3) |
| fresh-grpc-1k-c1 | go:h2-tls-pooled | 3 | 5618/s [5598-5654] (n=3) | 170.0 us [169.0-172.0] (n=3) | 286.7 us [280.6-297.0] (n=3) | 3689.2 us [3258.3-32057.0] (n=3) |
| fresh-grpc-1k-c8 | go:h2-plain-per-call | 3 | 7860/s [7773-7875] (n=3) | 847.9 us [847.9-856.1] (n=3) | 3981.3 us [3981.3-3981.3] (n=3) | 9968.3 us [8571.5-10069.5] (n=3) |
| fresh-grpc-1k-c8 | go:h2-tls-per-call | 3 | 2808/s [2748-2836] (n=3) | 2670.6 us [2654.2-2703.4] (n=3) | 6455.3 us [6029.3-6553.6] (n=3) | 14371.6 us [12371.6-15152.5] (n=3) |
| fresh-grpc-1k-c8 | go:h2-plain-pooled | 3 | 16946/s [16894-16963] (n=3) | 438.3 us [436.2-438.3] (n=3) | 1417.2 us [1400.8-1425.4] (n=3) | 7963.2 us [7046.7-8527.4] (n=3) |
| fresh-grpc-1k-c8 | go:h2-tls-pooled | 3 | 16876/s [16780-16967] (n=3) | 434.2 us [432.1-438.3] (n=3) | 1425.4 us [1392.6-1548.3] (n=3) | 8262.5 us [7869.7-8649.8] (n=3) |

### Attribution (declared pairs only)

| Group | Pair | A | B | Result |
| --- | --- | --- | --- | --- |
| warm-connect-1k-c1 | TLS | hyper-pooled 3070/s [3067-3117] (n=5) | hyper-pooled+tls 2894/s [2814-2946] (n=5) | TLS difference: ranges do not overlap: hyper-pooled higher by 6.1% (medians) |
| warm-connect-1k-c1 | TLS | threaded 1215/s [1202-1220] (n=5) | threaded+tls 1136/s [1127-1153] (n=5) | TLS difference: ranges do not overlap: threaded higher by 7.0% (medians) |
| warm-connect-1k-c8 | TLS | hyper-pooled 7595/s [7514-7674] (n=5) | hyper-pooled+tls 7587/s [7545-7678] (n=5) | within the observed spread |
| warm-connect-1k-c8 | TLS | threaded 1479/s [1462-1502] (n=5) | threaded+tls 1378/s [1352-1398] (n=5) | TLS difference: ranges do not overlap: threaded higher by 7.3% (medians) |
| warm-connect-1k-c64 | TLS | hyper-pooled 7734/s [7673-7811] (n=5) | hyper-pooled+tls 7673/s [7629-7834] (n=5) | within the observed spread |
| warm-connect-1k-c64 | TLS | threaded 1452/s [1432-1457] (n=5) | threaded+tls 1355/s [1349-1362] (n=5) | TLS difference: ranges do not overlap: threaded higher by 7.2% (medians) |
| warm-grpc-1k-c1 | TLS | threaded 489/s [460-505] (n=5) | threaded+tls 461/s [442-483] (n=5) | within the observed spread |
| warm-grpc-1k-c1 | TLS | hyper-pooled 2660/s [2578-2750] (n=5) | hyper-pooled+tls 2562/s [2491-2650] (n=5) | within the observed spread |
| warm-grpc-1k-c8 | TLS | hyper-pooled 3839/s [3734-3998] (n=5) | hyper-pooled+tls 3834/s [3764-3902] (n=5) | within the observed spread |
| warm-grpc-1k-c8 | TLS | threaded 615/s [606-620] (n=5) | threaded+tls 589/s [578-594] (n=5) | TLS difference: ranges do not overlap: threaded higher by 4.4% (medians) |
| warm-grpc-1k-c64 | TLS | hyper-pooled 3732/s [3656-3787] (n=5) | hyper-pooled+tls 3762/s [3738-3808] (n=5) | within the observed spread |
| warm-grpc-1k-c64 | TLS | threaded 707/s [694-720] (n=5) | threaded+tls 672/s [668-688] (n=5) | TLS difference: ranges do not overlap: threaded higher by 5.1% (medians) |
| fresh-connect-1k-c1 | TLS | hyper-per-call 1991/s [1979-2006] (n=3) | hyper-per-call+tls 892/s [886-894] (n=3) | TLS difference: ranges do not overlap: hyper-per-call higher by 123.0% (medians) |
| fresh-connect-1k-c1 | TLS | hyper-pooled 3090/s [3057-3096] (n=3) | hyper-pooled+tls 2927/s [2899-2933] (n=3) | TLS difference: ranges do not overlap: hyper-pooled higher by 5.6% (medians) |
| fresh-connect-1k-c1 | TLS | per-call 490/s [486-499] (n=3) | per-call+tls 291/s [291-294] (n=3) | TLS difference: ranges do not overlap: per-call higher by 68.4% (medians) |
| fresh-connect-1k-c1 | TLS | net-http 1867/s [1805-1880] (n=3) | net-http+tls 599/s [598-599] (n=3) | TLS difference: ranges do not overlap: net-http higher by 211.7% (medians) |
| fresh-connect-1k-c1 | connection mode | hyper-pooled 3090/s [3057-3096] (n=3) | hyper-per-call 1991/s [1979-2006] (n=3) | connection mode difference: ranges do not overlap: hyper-pooled higher by 55.2% (medians) |
| fresh-connect-1k-c1 | connection mode | hyper-pooled+tls 2927/s [2899-2933] (n=3) | hyper-per-call+tls 892/s [886-894] (n=3) | connection mode difference: ranges do not overlap: hyper-pooled+tls higher by 228.0% (medians) |
| fresh-connect-1k-c8 | TLS | hyper-per-call 4622/s [4600-4667] (n=3) | hyper-per-call+tls 2504/s [2329-2566] (n=3) | TLS difference: ranges do not overlap: hyper-per-call higher by 84.6% (medians) |
| fresh-connect-1k-c8 | TLS | per-call 477/s [473-483] (n=3) | per-call+tls 299/s [295-300] (n=3) | TLS difference: ranges do not overlap: per-call higher by 59.3% (medians) |
| fresh-connect-1k-c8 | TLS | net-http 2081/s [1954-2085] (n=3) | net-http+tls 669/s [667-672] (n=3) | TLS difference: ranges do not overlap: net-http higher by 210.9% (medians) |
| fresh-connect-1k-c8 | TLS | hyper-pooled 7609/s [7584-7672] (n=3) | hyper-pooled+tls 7594/s [7452-7647] (n=3) | within the observed spread |
| fresh-connect-1k-c8 | connection mode | hyper-pooled 7609/s [7584-7672] (n=3) | hyper-per-call 4622/s [4600-4667] (n=3) | connection mode difference: ranges do not overlap: hyper-pooled higher by 64.6% (medians) |
| fresh-connect-1k-c8 | connection mode | hyper-pooled+tls 7594/s [7452-7647] (n=3) | hyper-per-call+tls 2504/s [2329-2566] (n=3) | connection mode difference: ranges do not overlap: hyper-pooled+tls higher by 203.3% (medians) |
| fresh-grpc-1k-c1 | TLS | hyper-pooled 2608/s [2593-2612] (n=3) | hyper-pooled+tls 2514/s [2441-2571] (n=3) | TLS difference: ranges do not overlap: hyper-pooled higher by 3.7% (medians) |
| fresh-grpc-1k-c1 | TLS | hyper-per-call 1719/s [1711-1723] (n=3) | hyper-per-call+tls 853/s [848-861] (n=3) | TLS difference: ranges do not overlap: hyper-per-call higher by 101.7% (medians) |
| fresh-grpc-1k-c1 | TLS | per-call 305/s [299-308] (n=3) | per-call+tls 205/s [205-209] (n=3) | TLS difference: ranges do not overlap: per-call higher by 49.1% (medians) |
| fresh-grpc-1k-c1 | connection mode | hyper-pooled 2608/s [2593-2612] (n=3) | hyper-per-call 1719/s [1711-1723] (n=3) | connection mode difference: ranges do not overlap: hyper-pooled higher by 51.7% (medians) |
| fresh-grpc-1k-c1 | connection mode | hyper-pooled+tls 2514/s [2441-2571] (n=3) | hyper-per-call+tls 853/s [848-861] (n=3) | connection mode difference: ranges do not overlap: hyper-pooled+tls higher by 194.9% (medians) |
| fresh-grpc-1k-c8 | TLS | per-call 276/s [270-276] (n=3) | per-call+tls 204/s [202-204] (n=3) | TLS difference: ranges do not overlap: per-call higher by 35.7% (medians) |
| fresh-grpc-1k-c8 | TLS | hyper-pooled 3762/s [3761-3854] (n=3) | hyper-pooled+tls 3754/s [3749-3900] (n=3) | within the observed spread |
| fresh-grpc-1k-c8 | TLS | hyper-per-call 2709/s [2657-2781] (n=3) | hyper-per-call+tls 2003/s [2002-2026] (n=3) | TLS difference: ranges do not overlap: hyper-per-call higher by 35.3% (medians) |
| fresh-grpc-1k-c8 | connection mode | hyper-pooled 3762/s [3761-3854] (n=3) | hyper-per-call 2709/s [2657-2781] (n=3) | connection mode difference: ranges do not overlap: hyper-pooled higher by 38.9% (medians) |
| fresh-grpc-1k-c8 | connection mode | hyper-pooled+tls 3754/s [3749-3900] (n=3) | hyper-per-call+tls 2003/s [2002-2026] (n=3) | connection mode difference: ranges do not overlap: hyper-pooled+tls higher by 87.4% (medians) |

### Connection evidence

| Group | Entry | Evidence | Status | Connections accepted | Opened in window | Calls never on the wire |
| --- | --- | --- | --- | --- | --- | --- |
| warm-connect-16b-c1 | threaded | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-connect-16b-c1 | hyper-pooled | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-connect-16b-c1 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-connect-16b-c8 | threaded | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-connect-16b-c8 | hyper-pooled | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-connect-16b-c8 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-connect-16b-c64 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-connect-16b-c64 | threaded | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-connect-16b-c64 | hyper-pooled | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-connect-1k-c1 | hyper-pooled+tls | server-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-connect-1k-c1 | threaded | server-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-connect-1k-c1 | hyper-pooled | server-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-connect-1k-c1 | go:h2-tls-pooled | port-paired | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-connect-1k-c1 | go:h2-plain-pooled | port-paired | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-connect-1k-c1 | threaded+tls | server-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-connect-1k-c8 | go:h2-tls-pooled | port-paired | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-connect-1k-c8 | go:h2-plain-pooled | port-paired | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-connect-1k-c8 | hyper-pooled | server-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-connect-1k-c8 | hyper-pooled+tls | server-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-connect-1k-c8 | threaded | server-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-connect-1k-c8 | threaded+tls | server-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-connect-1k-c64 | threaded | server-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-connect-1k-c64 | hyper-pooled+tls | server-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-connect-1k-c64 | threaded+tls | server-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-connect-1k-c64 | go:h2-plain-pooled | port-paired | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-connect-1k-c64 | hyper-pooled | server-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-connect-1k-c64 | go:h2-tls-pooled | port-paired | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-connect-64k-c1 | hyper-pooled | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-connect-64k-c1 | threaded | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-connect-64k-c1 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-connect-64k-c8 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-connect-64k-c8 | hyper-pooled | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-connect-64k-c8 | threaded | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-connect-64k-c64 | threaded | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-connect-64k-c64 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-connect-64k-c64 | hyper-pooled | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-connect-1m-c1 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-connect-1m-c1 | threaded | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-connect-1m-c1 | hyper-pooled | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-connect-1m-c8 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-connect-1m-c8 | threaded | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-connect-1m-c8 | hyper-pooled | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-grpc-16b-c1 | threaded | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-grpc-16b-c1 | hyper-pooled | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-grpc-16b-c1 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-grpc-16b-c8 | hyper-pooled | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-grpc-16b-c8 | threaded | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-grpc-16b-c8 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-grpc-16b-c64 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-grpc-16b-c64 | threaded | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-grpc-16b-c64 | hyper-pooled | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-grpc-1k-c1 | threaded | server-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-grpc-1k-c1 | hyper-pooled | server-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-grpc-1k-c1 | threaded+tls | server-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-grpc-1k-c1 | hyper-pooled+tls | server-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-grpc-1k-c1 | go:h2-tls-pooled | port-paired | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-grpc-1k-c1 | go:h2-plain-pooled | port-paired | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-grpc-1k-c8 | hyper-pooled | server-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-grpc-1k-c8 | hyper-pooled+tls | server-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-grpc-1k-c8 | threaded+tls | server-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-grpc-1k-c8 | threaded | server-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-grpc-1k-c8 | go:h2-tls-pooled | port-paired | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-grpc-1k-c8 | go:h2-plain-pooled | port-paired | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-grpc-1k-c64 | threaded | server-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-grpc-1k-c64 | hyper-pooled+tls | server-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-grpc-1k-c64 | hyper-pooled | server-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-grpc-1k-c64 | go:h2-tls-pooled | port-paired | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-grpc-1k-c64 | threaded+tls | server-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-grpc-1k-c64 | go:h2-plain-pooled | port-paired | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| warm-grpc-64k-c1 | hyper-pooled | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-grpc-64k-c1 | threaded | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-grpc-64k-c1 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-grpc-64k-c8 | hyper-pooled | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-grpc-64k-c8 | threaded | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-grpc-64k-c8 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-grpc-64k-c64 | hyper-pooled | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-grpc-64k-c64 | threaded | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-grpc-64k-c64 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-grpc-1m-c1 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-grpc-1m-c1 | threaded | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-grpc-1m-c1 | hyper-pooled | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-grpc-1m-c8 | hyper-pooled | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-grpc-1m-c8 | threaded | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| warm-grpc-1m-c8 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| contention-connect-16b-c1-tsdefault | hyper-pooled | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| contention-connect-16b-c1-tsdefault | threaded | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| contention-connect-16b-c1-ts10 | hyper-pooled | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| contention-connect-16b-c1-ts10 | threaded | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| contention-connect-16b-c8-tsdefault | threaded | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| contention-connect-16b-c8-tsdefault | hyper-pooled | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| contention-connect-16b-c8-ts10 | threaded | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| contention-connect-16b-c8-ts10 | hyper-pooled | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| yjit-connect-1k-c1 | hyper-pooled | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| yjit-connect-1k-c1 | threaded | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| yjit-connect-1k-c8 | threaded | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| yjit-connect-1k-c8 | hyper-pooled | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| yjit-grpc-1k-c1 | hyper-pooled | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| yjit-grpc-1k-c1 | threaded | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| yjit-grpc-1k-c8 | hyper-pooled | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| yjit-grpc-1k-c8 | threaded | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| falcon-h1-16b-c1 | falcon-native-no-watcher | driver-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| falcon-h1-16b-c1 | falcon-native | driver-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| falcon-h1-16b-c1 | go:h1-plain-pooled | port-paired | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| falcon-h1-16b-c8 | falcon-native-no-watcher | driver-side | {"passed" => 5} | [9, 9, 9, 8, 8] | [0, 0, 0, 0, 0] | 0 |
| falcon-h1-16b-c8 | falcon-native | driver-side | {"passed" => 5} | [8, 9, 8, 8, 8] | [0, 0, 0, 0, 0] | 0 |
| falcon-h1-16b-c8 | go:h1-plain-pooled | port-paired | {"passed" => 5} | [9, 8, 9, 9, 9] | [0, 0, 0, 0, 0] | 0 |
| first-call-connect | per-call+tls | server-side | {"passed" => 3} | [20, 20, 20] | [0, 0, 0] | 0 |
| first-call-connect | threaded | server-side | {"passed" => 3} | [20, 20, 20] | [0, 0, 0] | 0 |
| first-call-connect | hyper-per-call | server-side | {"passed" => 3} | [20, 20, 20] | [0, 0, 0] | 0 |
| first-call-connect | hyper-per-call+tls | server-side | {"passed" => 3} | [20, 20, 20] | [0, 0, 0] | 0 |
| first-call-connect | net-http | server-side | {"passed" => 3} | [20, 20, 20] | [0, 0, 0] | 0 |
| first-call-connect | per-call | server-side | {"passed" => 3} | [20, 20, 20] | [0, 0, 0] | 0 |
| first-call-connect | hyper-pooled | server-side | {"passed" => 3} | [20, 20, 20] | [0, 0, 0] | 0 |
| first-call-connect | threaded+tls | server-side | {"passed" => 3} | [20, 20, 20] | [0, 0, 0] | 0 |
| first-call-connect | hyper-pooled+tls | server-side | {"passed" => 3} | [20, 20, 20] | [0, 0, 0] | 0 |
| first-call-connect | net-http+tls | server-side | {"passed" => 3} | [20, 20, 20] | [0, 0, 0] | 0 |
| first-call-grpc | threaded+tls | server-side | {"passed" => 3} | [20, 20, 20] | [0, 0, 0] | 0 |
| first-call-grpc | per-call | server-side | {"passed" => 3} | [20, 20, 20] | [0, 0, 0] | 0 |
| first-call-grpc | hyper-pooled+tls | server-side | {"passed" => 3} | [20, 20, 20] | [0, 0, 0] | 0 |
| first-call-grpc | per-call+tls | server-side | {"passed" => 3} | [20, 20, 20] | [0, 0, 0] | 0 |
| first-call-grpc | hyper-pooled | server-side | {"passed" => 3} | [20, 20, 20] | [0, 0, 0] | 0 |
| first-call-grpc | hyper-per-call+tls | server-side | {"passed" => 3} | [20, 20, 20] | [0, 0, 0] | 0 |
| first-call-grpc | hyper-per-call | server-side | {"passed" => 3} | [20, 20, 20] | [0, 0, 0] | 0 |
| first-call-grpc | threaded | server-side | {"passed" => 3} | [20, 20, 20] | [0, 0, 0] | 0 |
| fresh-connect-1k-c1 | hyper-per-call+tls | server-side | {"passed" => 3} | [13284, 13284, 13304] | [8944, 8861, 8925] | 0 |
| fresh-connect-1k-c1 | net-http | server-side | {"passed" => 3} | [27874, 28220, 27361] | [18670, 18799, 18047] | 0 |
| fresh-connect-1k-c1 | hyper-pooled+tls | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| fresh-connect-1k-c1 | go:h2-tls-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| fresh-connect-1k-c1 | go:h2-plain-per-call | port-paired | {"passed" => 3} | [38645, 38780, 38292] | [25821, 25779, 25438] | 0 |
| fresh-connect-1k-c1 | hyper-per-call | server-side | {"passed" => 3} | [30066, 29808, 29643] | [20057, 19905, 19794] | 0 |
| fresh-connect-1k-c1 | go:h2-tls-per-call | port-paired | {"passed" => 3} | [13116, 13230, 13062] | [8752, 8878, 8714] | 0 |
| fresh-connect-1k-c1 | per-call+tls | server-side | {"passed" => 3} | [4398, 4356, 4356] | [2938, 2911, 2913] | 0 |
| fresh-connect-1k-c1 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| fresh-connect-1k-c1 | per-call | server-side | {"passed" => 3} | [7338, 7295, 7478] | [4905, 4866, 4989] | 0 |
| fresh-connect-1k-c1 | hyper-pooled | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| fresh-connect-1k-c1 | go:h1-tls-per-call | port-paired | {"passed" => 3} | [14854, 14833, 14521] | [9916, 9890, 9654] | 0 |
| fresh-connect-1k-c1 | net-http+tls | server-side | {"passed" => 3} | [8992, 8975, 8951] | [5992, 5983, 5990] | 0 |
| fresh-connect-1k-c1 | go:h1-plain-per-call | port-paired | {"passed" => 3} | [55578, 55800, 55238] | [37125, 37342, 36775] | 0 |
| fresh-connect-1k-c8 | hyper-per-call | server-side | {"passed" => 3} | [69413, 69148, 69946] | [46005, 46222, 46669] | 0 |
| fresh-connect-1k-c8 | go:h2-tls-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| fresh-connect-1k-c8 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| fresh-connect-1k-c8 | hyper-per-call+tls | server-side | {"passed" => 3} | [35743, 38364, 37456] | [23288, 25657, 25037] | 0 |
| fresh-connect-1k-c8 | go:h1-tls-per-call | port-paired | {"passed" => 3} | [43116, 46305, 46960] | [28928, 31092, 31791] | 0 |
| fresh-connect-1k-c8 | go:h1-plain-per-call | port-paired | {"passed" => 3} | [156197, 167021, 167956] | [103399, 112875, 114735] | 0 |
| fresh-connect-1k-c8 | net-http | server-side | {"passed" => 3} | [28805, 31093, 31064] | [19536, 20848, 20808] | 0 |
| fresh-connect-1k-c8 | go:h2-tls-per-call | port-paired | {"passed" => 3} | [40893, 40592, 40077] | [27630, 27231, 26985] | 0 |
| fresh-connect-1k-c8 | per-call | server-side | {"passed" => 3} | [7065, 7176, 7037] | [4767, 4825, 4730] | 0 |
| fresh-connect-1k-c8 | per-call+tls | server-side | {"passed" => 3} | [4421, 4483, 4491] | [2947, 2994, 2996] | 0 |
| fresh-connect-1k-c8 | net-http+tls | server-side | {"passed" => 3} | [10032, 9962, 10029] | [6693, 6665, 6718] | 0 |
| fresh-connect-1k-c8 | hyper-pooled+tls | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| fresh-connect-1k-c8 | go:h2-plain-per-call | port-paired | {"passed" => 3} | [114672, 114578, 115909] | [77194, 76937, 78570] | 0 |
| fresh-connect-1k-c8 | hyper-pooled | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| fresh-grpc-1k-c1 | hyper-per-call | server-side | {"passed" => 3} | [25661, 25712, 25806] | [17111, 17193, 17227] | 0 |
| fresh-grpc-1k-c1 | hyper-pooled+tls | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| fresh-grpc-1k-c1 | go:h2-tls-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| fresh-grpc-1k-c1 | per-call | server-side | {"passed" => 3} | [4593, 4482, 4551] | [3080, 2991, 3053] | 0 |
| fresh-grpc-1k-c1 | go:h2-plain-per-call | port-paired | {"passed" => 3} | [42224, 42398, 41961] | [28177, 28287, 27865] | 0 |
| fresh-grpc-1k-c1 | hyper-per-call+tls | server-side | {"passed" => 3} | [12714, 12749, 12686] | [8478, 8526, 8608] | 0 |
| fresh-grpc-1k-c1 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| fresh-grpc-1k-c1 | go:h2-tls-per-call | port-paired | {"passed" => 3} | [13291, 13454, 13507] | [8863, 8959, 9032] | 0 |
| fresh-grpc-1k-c1 | per-call+tls | server-side | {"passed" => 3} | [3084, 3050, 3122] | [2047, 2046, 2092] | 0 |
| fresh-grpc-1k-c1 | hyper-pooled | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| fresh-grpc-1k-c8 | per-call+tls | server-side | {"passed" => 3} | [3063, 3008, 3046] | [2040, 2018, 2036] | 0 |
| fresh-grpc-1k-c8 | hyper-pooled | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| fresh-grpc-1k-c8 | per-call | server-side | {"passed" => 3} | [4086, 4137, 4146] | [2704, 2762, 2763] | 0 |
| fresh-grpc-1k-c8 | hyper-per-call | server-side | {"passed" => 3} | [40474, 40752, 41788] | [26570, 27091, 27807] | 0 |
| fresh-grpc-1k-c8 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| fresh-grpc-1k-c8 | hyper-pooled+tls | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| fresh-grpc-1k-c8 | go:h2-tls-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| fresh-grpc-1k-c8 | hyper-per-call+tls | server-side | {"passed" => 3} | [30478, 29915, 29997] | [20263, 20025, 20028] | 0 |
| fresh-grpc-1k-c8 | go:h2-plain-per-call | port-paired | {"passed" => 3} | [117853, 116918, 115278] | [78746, 78604, 77726] | 0 |
| fresh-grpc-1k-c8 | go:h2-tls-per-call | port-paired | {"passed" => 3} | [41794, 42215, 40982] | [28083, 28361, 27480] | 0 |
| open-connect-1k-r25 | hyper-pooled | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| open-connect-1k-r25 | threaded | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| open-connect-1k-r50 | threaded | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| open-connect-1k-r50 | hyper-pooled | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| open-connect-1k-r75 | threaded | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| open-connect-1k-r75 | hyper-pooled | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| open-grpc-1k-r25 | hyper-pooled | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| open-grpc-1k-r25 | threaded | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| open-grpc-1k-r50 | threaded | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| open-grpc-1k-r50 | hyper-pooled | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| open-grpc-1k-r75 | hyper-pooled | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| open-grpc-1k-r75 | threaded | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |

Server-side evidence cannot detect a swap between two overlapping per-call calls, since a Ruby client cannot report its local port (contract R1).

### Resource intervals

| Group | Role | Sides | Largest start skew | Largest end skew | Widest read |
| --- | --- | --- | --- | --- | --- |
| warm-connect-16b-c1 | client | 9 | 0.331 ms | 0.292 ms | 0.024 ms |
| warm-connect-16b-c1 | server | 9 | 0.188 ms | 0.149 ms | 0.003 ms |
| warm-connect-16b-c8 | client | 9 | 4.003 ms | 3.412 ms | 0.084 ms |
| warm-connect-16b-c8 | server | 9 | 2.370 ms | 0.304 ms | 0.005 ms |
| warm-connect-16b-c64 | client | 9 | 31.940 ms | 31.753 ms | 0.033 ms |
| warm-connect-16b-c64 | server | 9 | 2.191 ms | 0.978 ms | 1.947 ms |
| warm-connect-1k-c1 | client | 30 | 0.387 ms | 0.408 ms | 0.142 ms |
| warm-connect-1k-c1 | server | 30 | 0.650 ms | 1.041 ms | 0.007 ms |
| warm-connect-1k-c8 | client | 30 | 4.573 ms | 3.495 ms | 0.030 ms |
| warm-connect-1k-c8 | server | 30 | 0.649 ms | 4.686 ms | 0.225 ms |
| warm-connect-1k-c64 | client | 30 | 34.731 ms | 35.930 ms | 0.033 ms |
| warm-connect-1k-c64 | server | 30 | 0.924 ms | 1.726 ms | 0.018 ms |
| warm-connect-64k-c1 | client | 9 | 0.313 ms | 0.364 ms | 0.021 ms |
| warm-connect-64k-c1 | server | 9 | 0.174 ms | 0.914 ms | 0.004 ms |
| warm-connect-64k-c8 | client | 9 | 4.345 ms | 5.259 ms | 0.022 ms |
| warm-connect-64k-c8 | server | 9 | 0.288 ms | 0.821 ms | 0.288 ms |
| warm-connect-64k-c64 | client | 9 | 49.317 ms | 25.216 ms | 0.040 ms |
| warm-connect-64k-c64 | server | 9 | 0.812 ms | 1.177 ms | 0.025 ms |
| warm-connect-1m-c1 | client | 9 | 1.348 ms | 0.666 ms | 0.028 ms |
| warm-connect-1m-c1 | server | 9 | 0.735 ms | 0.865 ms | 0.013 ms |
| warm-connect-1m-c8 | client | 9 | 25.154 ms | 17.145 ms | 0.306 ms |
| warm-connect-1m-c8 | server | 9 | 0.915 ms | 0.543 ms | 0.006 ms |
| warm-grpc-16b-c1 | client | 9 | 0.341 ms | 0.220 ms | 0.020 ms |
| warm-grpc-16b-c1 | server | 9 | 0.471 ms | 1.051 ms | 0.004 ms |
| warm-grpc-16b-c8 | client | 9 | 2.181 ms | 1.920 ms | 0.022 ms |
| warm-grpc-16b-c8 | server | 9 | 0.790 ms | 0.835 ms | 0.003 ms |
| warm-grpc-16b-c64 | client | 9 | 7.141 ms | 5.802 ms | 0.062 ms |
| warm-grpc-16b-c64 | server | 9 | 0.969 ms | 0.352 ms | 0.003 ms |
| warm-grpc-1k-c1 | client | 30 | 0.396 ms | 0.857 ms | 0.025 ms |
| warm-grpc-1k-c1 | server | 30 | 1.057 ms | 1.065 ms | 0.015 ms |
| warm-grpc-1k-c8 | client | 30 | 1.817 ms | 1.869 ms | 1.588 ms |
| warm-grpc-1k-c8 | server | 30 | 1.009 ms | 0.743 ms | 0.008 ms |
| warm-grpc-1k-c64 | client | 30 | 9.336 ms | 11.803 ms | 1.750 ms |
| warm-grpc-1k-c64 | server | 30 | 1.034 ms | 1.248 ms | 0.369 ms |
| warm-grpc-64k-c1 | client | 9 | 0.198 ms | 1.363 ms | 0.042 ms |
| warm-grpc-64k-c1 | server | 9 | 0.964 ms | 0.150 ms | 0.005 ms |
| warm-grpc-64k-c8 | client | 9 | 1.344 ms | 1.314 ms | 0.024 ms |
| warm-grpc-64k-c8 | server | 9 | 0.431 ms | 0.745 ms | 0.005 ms |
| warm-grpc-64k-c64 | client | 9 | 5.138 ms | 6.067 ms | 0.025 ms |
| warm-grpc-64k-c64 | server | 9 | 1.000 ms | 0.514 ms | 0.015 ms |
| warm-grpc-1m-c1 | client | 9 | 1.325 ms | 0.403 ms | 0.030 ms |
| warm-grpc-1m-c1 | server | 9 | 0.665 ms | 0.804 ms | 0.003 ms |
| warm-grpc-1m-c8 | client | 9 | 4.798 ms | 2.563 ms | 0.030 ms |
| warm-grpc-1m-c8 | server | 9 | 0.622 ms | 1.658 ms | 2.403 ms |
| contention-connect-16b-c1-tsdefault | client | 6 | 376.836 ms | 462.137 ms | 0.101 ms |
| contention-connect-16b-c1-tsdefault | server | 6 | 0.671 ms | 1.663 ms | 0.004 ms |
| contention-connect-16b-c1-ts10 | client | 6 | 39.969 ms | 38.717 ms | 0.038 ms |
| contention-connect-16b-c1-ts10 | server | 6 | 1.050 ms | 1.102 ms | 0.004 ms |
| contention-connect-16b-c8-tsdefault | client | 6 | 398.912 ms | 457.135 ms | 0.110 ms |
| contention-connect-16b-c8-tsdefault | server | 6 | 3.108 ms | 2.016 ms | 0.005 ms |
| contention-connect-16b-c8-ts10 | client | 6 | 37.350 ms | 121.839 ms | 0.040 ms |
| contention-connect-16b-c8-ts10 | server | 6 | 1.039 ms | 1.077 ms | 0.004 ms |
| yjit-connect-1k-c1 | client | 6 | 0.376 ms | 0.215 ms | 0.025 ms |
| yjit-connect-1k-c1 | server | 6 | 0.368 ms | 0.159 ms | 0.015 ms |
| yjit-connect-1k-c8 | client | 6 | 2.778 ms | 2.049 ms | 0.034 ms |
| yjit-connect-1k-c8 | server | 6 | 0.646 ms | 0.680 ms | 0.003 ms |
| yjit-grpc-1k-c1 | client | 6 | 0.549 ms | 0.156 ms | 0.025 ms |
| yjit-grpc-1k-c1 | server | 6 | 0.522 ms | 1.026 ms | 0.007 ms |
| yjit-grpc-1k-c8 | client | 6 | 1.706 ms | 0.693 ms | 0.034 ms |
| yjit-grpc-1k-c8 | server | 6 | 0.894 ms | 0.281 ms | 0.003 ms |
| falcon-h1-16b-c1 | client | 15 | 0.367 ms | 2.989 ms | 0.010 ms |
| falcon-h1-16b-c1 | server | 15 | 0.703 ms | 1.039 ms | 0.092 ms |
| falcon-h1-16b-c8 | client | 15 | 1.036 ms | 0.600 ms | 0.003 ms |
| falcon-h1-16b-c8 | server | 15 | 102.699 ms | 1.948 ms | 0.083 ms |
| fresh-connect-1k-c1 | client | 42 | 3.568 ms | 0.767 ms | 0.053 ms |
| fresh-connect-1k-c1 | server | 42 | 1.658 ms | 1.007 ms | 0.013 ms |
| fresh-connect-1k-c8 | client | 42 | 4.806 ms | 7.277 ms | 0.523 ms |
| fresh-connect-1k-c8 | server | 42 | 1.287 ms | 1.026 ms | 0.015 ms |
| fresh-grpc-1k-c1 | client | 30 | 1.106 ms | 1.096 ms | 0.038 ms |
| fresh-grpc-1k-c1 | server | 30 | 0.869 ms | 2.311 ms | 0.003 ms |
| fresh-grpc-1k-c8 | client | 30 | 4.931 ms | 3.256 ms | 0.063 ms |
| fresh-grpc-1k-c8 | server | 30 | 0.615 ms | 0.922 ms | 0.022 ms |
| open-connect-1k-r25 | client | 6 | 0.211 ms | 5.358 ms | 0.046 ms |
| open-connect-1k-r25 | server | 6 | 0.990 ms | 1.045 ms | 0.003 ms |
| open-connect-1k-r50 | client | 6 | 17.909 ms | 8.322 ms | 0.050 ms |
| open-connect-1k-r50 | server | 6 | 6.186 ms | 0.329 ms | 0.004 ms |
| open-connect-1k-r75 | client | 6 | 0.681 ms | 5.805 ms | 0.066 ms |
| open-connect-1k-r75 | server | 6 | 0.338 ms | 0.565 ms | 0.003 ms |
| open-grpc-1k-r25 | client | 6 | 0.281 ms | 5.577 ms | 0.040 ms |
| open-grpc-1k-r25 | server | 6 | 0.956 ms | 0.923 ms | 0.003 ms |
| open-grpc-1k-r50 | client | 6 | 0.236 ms | 7.850 ms | 0.045 ms |
| open-grpc-1k-r50 | server | 6 | 1.039 ms | 0.664 ms | 0.011 ms |
| open-grpc-1k-r75 | client | 6 | 0.797 ms | 7.144 ms | 0.047 ms |
| open-grpc-1k-r75 | server | 6 | 0.786 ms | 0.854 ms | 0.003 ms |

Each side reads its CPU clock, GC counters and own counters at both window marks in one bracket and places them at the bracket's midpoint; skew is that point minus the nominal boundary.

### Failures

None.

## Elapsed time

| Ruby | Group | Elapsed | Median per run |
| --- | --- | --- | --- |
| 3.4.12 | warm-connect-16b-c1 | 149.4 s | 16.6 s |
| 3.4.12 | warm-connect-16b-c8 | 153.2 s | 17.1 s |
| 3.4.12 | warm-connect-16b-c64 | 155.1 s | 17.2 s |
| 3.4.12 | warm-connect-1k-c1 | 497.5 s | 16.7 s |
| 3.4.12 | warm-connect-1k-c8 | 509.6 s | 17.1 s |
| 3.4.12 | warm-connect-1k-c64 | 515.3 s | 17.1 s |
| 3.4.12 | warm-connect-64k-c1 | 148.7 s | 16.6 s |
| 3.4.12 | warm-connect-64k-c8 | 150.4 s | 16.6 s |
| 3.4.12 | warm-connect-64k-c64 | 150.8 s | 16.7 s |
| 3.4.12 | warm-connect-1m-c1 | 148.1 s | 16.6 s |
| 3.4.12 | warm-connect-1m-c8 | 148.2 s | 16.6 s |
| 3.4.12 | warm-grpc-16b-c1 | 149.2 s | 16.6 s |
| 3.4.12 | warm-grpc-16b-c8 | 152.7 s | 16.8 s |
| 3.4.12 | warm-grpc-16b-c64 | 154.6 s | 16.8 s |
| 3.4.12 | warm-grpc-1k-c1 | 497.3 s | 16.6 s |
| 3.4.12 | warm-grpc-1k-c8 | 507.0 s | 16.8 s |
| 3.4.12 | warm-grpc-1k-c64 | 511.9 s | 16.8 s |
| 3.4.12 | warm-grpc-64k-c1 | 148.2 s | 16.6 s |
| 3.4.12 | warm-grpc-64k-c8 | 149.1 s | 16.6 s |
| 3.4.12 | warm-grpc-64k-c64 | 149.3 s | 16.6 s |
| 3.4.12 | warm-grpc-1m-c1 | 148.0 s | 16.6 s |
| 3.4.12 | warm-grpc-1m-c8 | 148.1 s | 16.6 s |
| 3.4.12 | contention-connect-16b-c1-tsdefault | 101.2 s | 16.9 s |
| 3.4.12 | contention-connect-16b-c1-ts10 | 99.2 s | 16.5 s |
| 3.4.12 | contention-connect-16b-c8-tsdefault | 102.4 s | 16.9 s |
| 3.4.12 | contention-connect-16b-c8-ts10 | 99.2 s | 16.5 s |
| 3.4.12 | yjit-connect-1k-c1 | 100.5 s | 16.8 s |
| 3.4.12 | yjit-connect-1k-c8 | 102.6 s | 17.1 s |
| 3.4.12 | yjit-grpc-1k-c1 | 100.1 s | 16.7 s |
| 3.4.12 | yjit-grpc-1k-c8 | 100.8 s | 16.8 s |
| 3.4.12 | falcon-h1-16b-c1 | 250.1 s | 16.7 s |
| 3.4.12 | falcon-h1-16b-c8 | 258.8 s | 16.8 s |
| 3.4.12 | first-call-connect | 243.4 s | 7.9 s |
| 3.4.12 | first-call-grpc | 201.7 s | 8.5 s |
| 3.4.12 | fresh-connect-1k-c1 | 693.3 s | 16.6 s |
| 3.4.12 | fresh-connect-1k-c8 | 709.7 s | 16.9 s |
| 3.4.12 | fresh-grpc-1k-c1 | 495.8 s | 16.6 s |
| 3.4.12 | fresh-grpc-1k-c8 | 505.2 s | 16.7 s |
| 3.4.12 | open-connect-1k-r25 | 99.2 s | 16.5 s |
| 3.4.12 | open-connect-1k-r50 | 99.4 s | 16.6 s |
| 3.4.12 | open-connect-1k-r75 | 99.5 s | 16.6 s |
| 3.4.12 | open-grpc-1k-r25 | 99.0 s | 16.5 s |
| 3.4.12 | open-grpc-1k-r50 | 99.1 s | 16.5 s |
| 3.4.12 | open-grpc-1k-r75 | 99.2 s | 16.5 s |
| 4.0.9 | warm-connect-16b-c1 | 149.2 s | 16.6 s |
| 4.0.9 | warm-connect-16b-c8 | 153.3 s | 17.1 s |
| 4.0.9 | warm-connect-16b-c64 | 155.4 s | 17.2 s |
| 4.0.9 | warm-connect-1k-c1 | 497.1 s | 16.6 s |
| 4.0.9 | warm-connect-1k-c8 | 509.6 s | 17.1 s |
| 4.0.9 | warm-connect-1k-c64 | 514.9 s | 17.2 s |
| 4.0.9 | warm-connect-64k-c1 | 148.6 s | 16.6 s |
| 4.0.9 | warm-connect-64k-c8 | 150.4 s | 16.6 s |
| 4.0.9 | warm-connect-64k-c64 | 150.7 s | 16.7 s |
| 4.0.9 | warm-connect-1m-c1 | 148.0 s | 16.6 s |
| 4.0.9 | warm-connect-1m-c8 | 148.0 s | 16.6 s |
| 4.0.9 | warm-grpc-16b-c1 | 149.1 s | 16.6 s |
| 4.0.9 | warm-grpc-16b-c8 | 152.8 s | 16.8 s |
| 4.0.9 | warm-grpc-16b-c64 | 154.6 s | 16.8 s |
| 4.0.9 | warm-grpc-1k-c1 | 496.6 s | 16.6 s |
| 4.0.9 | warm-grpc-1k-c8 | 506.6 s | 16.8 s |
| 4.0.9 | warm-grpc-1k-c64 | 511.9 s | 16.8 s |
| 4.0.9 | warm-grpc-64k-c1 | 148.1 s | 16.5 s |
| 4.0.9 | warm-grpc-64k-c8 | 149.0 s | 16.6 s |
| 4.0.9 | warm-grpc-64k-c64 | 149.1 s | 16.6 s |
| 4.0.9 | warm-grpc-1m-c1 | 147.9 s | 16.5 s |
| 4.0.9 | warm-grpc-1m-c8 | 148.1 s | 16.6 s |
| 4.0.9 | contention-connect-16b-c1-tsdefault | 102.2 s | 16.9 s |
| 4.0.9 | contention-connect-16b-c1-ts10 | 99.1 s | 16.5 s |
| 4.0.9 | contention-connect-16b-c8-tsdefault | 102.9 s | 17.2 s |
| 4.0.9 | contention-connect-16b-c8-ts10 | 99.2 s | 16.5 s |
| 4.0.9 | yjit-connect-1k-c1 | 100.8 s | 16.8 s |
| 4.0.9 | yjit-connect-1k-c8 | 103.1 s | 17.1 s |
| 4.0.9 | yjit-grpc-1k-c1 | 100.3 s | 16.7 s |
| 4.0.9 | yjit-grpc-1k-c8 | 101.1 s | 16.8 s |
| 4.0.9 | falcon-h1-16b-c1 | 250.1 s | 16.7 s |
| 4.0.9 | falcon-h1-16b-c8 | 258.8 s | 16.8 s |
| 4.0.9 | first-call-connect | 236.9 s | 7.7 s |
| 4.0.9 | first-call-grpc | 199.5 s | 8.5 s |
| 4.0.9 | fresh-connect-1k-c1 | 693.2 s | 16.5 s |
| 4.0.9 | fresh-connect-1k-c8 | 709.7 s | 16.9 s |
| 4.0.9 | fresh-grpc-1k-c1 | 495.5 s | 16.6 s |
| 4.0.9 | fresh-grpc-1k-c8 | 505.4 s | 16.8 s |
| 4.0.9 | open-connect-1k-r25 | 99.1 s | 16.5 s |
| 4.0.9 | open-connect-1k-r50 | 99.3 s | 16.6 s |
| 4.0.9 | open-connect-1k-r75 | 99.5 s | 16.6 s |
| 4.0.9 | open-grpc-1k-r25 | 99.0 s | 16.5 s |
| 4.0.9 | open-grpc-1k-r50 | 99.1 s | 16.5 s |
| 4.0.9 | open-grpc-1k-r75 | 99.2 s | 16.5 s |

Ruby 3.4.12 elapsed: 10201.1 s (passed)
Ruby 4.0.9 elapsed: 10191.8 s (passed)
Supervisor elapsed: 20392.9 s
