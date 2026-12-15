# Benchmark summary

- Label: fleet; machine: kvm-6vcpu Ryzen 5 5600GT; machine to itself (coordinator-confirmed: no other builds, tests or benchmarks)
- Revision: d9eb1728d13ba68c40e30bb08d618be01c74e5f2
- CPU: AMD Ryzen 5 5600GT with Radeon Graphics; 6 logical CPUs, 6 physical cores; SMT 0; governor unreadable
- Kernel 6.8.0-147-generic; memory 28738036 kB; load average at start 1.96 1.54 1.8
- Ruby 3.4.12, 4.0.9; YJIT off unless a group says otherwise; pinning client 1-2, server 3-4, driver 1-2
- Warm-up 5.0 s, window 10.0 s, drain 35.0 s; rounds 3 (primary 5); seed 1
- Fleet limits: RLIMIT_NOFILE 1048576; somaxconn 4096 (Ruby's SOMAXCONN 4096); tcp_max_syn_backlog 2048; ephemeral ports 32768-60999. Fleet groups state their own warm-up and window.
- Supervisor: passed; 48 groups, 470 runs across 2 Ruby version(s)
- RSS and VmHWM are kernel-reported (proc_pid_status(5) warns they can be inaccurate). Results describe a Ruby variant paired with the fixed Go peer, on this machine only.

## Primary comparisons

This run made 10 primary comparison(s) across 2 Ruby version(s) (3.4.12: 5; 4.0.9: 5); phase 1 plans 28 and phase 2 plans 24 across both Rubies, and the fleet groups 10. Each Ruby's section lists its own; results from different Rubies never merge.

## Ruby 3.4.12

### Primary comparisons on Ruby 3.4.12

5 primary comparison(s) on this Ruby. A difference is reported only when the two variants' ranges across rounds do not overlap. Range overlap is a descriptive rule, not a significance test. No comparison claims anything below 3 rounds, and a primary comparison below 5 rounds is exploratory, with no finding.

| Group | Metric | A | B | Verdict |
| --- | --- | --- | --- | --- |
| fleet-call-n1000 | broadcast completion time | hyper-warm-t32 143.1 ms [139.8-146.3] (n=5) | hyper-per-call-t32 372.2 ms [365.4-402.1] (n=5) | ranges do not overlap: hyper-warm-t32 lower by 61.6% (medians) |
| fleet-call-n1000 | broadcast completion time | hyper-warm-t8 148.5 ms [145.6-150.8] (n=5) | hyper-warm-t64 153.0 ms [149.4-155.6] (n=5) | within the observed spread |
| fleet-silent-n1000 | broadcast completion time | hyper-warm-t8 7056.2 ms [7055.2-7058.3] (n=5) | hyper-warm-t64 1158.7 ms [1156.8-1168.0] (n=5) | ranges do not overlap: hyper-warm-t64 lower by 83.6% (medians) |
| push-broadcast-n1000 | broadcast completion time | async-host 123.8 ms [121.5-128.0] (n=5) | falcon-h2 123.6 ms [122.4-127.5] (n=5) | within the observed spread |
| push-reconnect-n1000 | time until every client is back | async-host 3236.3 ms [3109.6-3298.1] (n=5) | falcon-h2 4644.1 ms [4621.7-4690.2] (n=5) | ranges do not overlap: async-host lower by 30.3% (medians) |

### Results

Medians across rounds with [minimum-maximum]. p99 needs at least 1000 calls in a run and p99.9 at least 10000; max is each run's slowest call. CPU-contention groups show p50 only and no maximum, CPU, GC or allocation figures. Throughput and latency count the nominal window; CPU, GC and allocations per call count each side's resource interval (see Resource intervals).

#### fleet-call-n100 (passed, 3 round(s))

100 servers; warm-up 3.0 s, window 10.0 s.

| Entry | Passed | Broadcasts in window | Completion | Slowest broadcast | Last healthy server | Call p50 | Call p99 | Call max | Outcomes (healthy; faulty) | Ruby CPU (of one core) | Go peer CPU (of one core) | Ruby open files | Ruby peak sampled RSS |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| hyper-warm-t32 | 3/3 | 703 [682-703] (n=3) | 13.9 ms [13.9-14.2] (n=3) | 27.1 ms [23.4-27.5] (n=3) | 12.2 ms [12.2-12.5] (n=3) | 3.78 ms [3.77-3.82] (n=3) | 6.52 ms [6.49-7.27] (n=3) | 18.41 ms [14.73-19.29] (n=3) | completed 208800; none | 159.7% [156.8-160.0] (n=3) | 97.9% [94.7-98.9] (n=3) | 109 [109-109] (n=3) | 58208 kB [58012-58364] (n=3) |
| hyper-cold-t32 | 3/3 | 272 [269-274] (n=3) | 31.6 ms [31.6-32.2] (n=3) | 59.0 ms [56.9-66.7] (n=3) | 31.3 ms [31.2-31.9] (n=3) | 8.85 ms [8.72-8.98] (n=3) | 19.27 ms [18.61-19.40] (n=3) | 37.73 ms [34.13-46.64] (n=3) | completed 81500; none | 168.6% [165.4-169.4] (n=3) | 153.5% [150.0-154.3] (n=3) | 109 [104-109] (n=3) | 57816 kB [57764-58024] (n=3) |
| hyper-warm-t64 | 3/3 | 655 [654-667] (n=3) | 15.0 ms [14.7-15.0] (n=3) | 21.7 ms [21.2-27.7] (n=3) | 11.4 ms [11.1-11.4] (n=3) | 6.72 ms [6.55-6.72] (n=3) | 10.35 ms [10.29-10.49] (n=3) | 14.97 ms [13.92-16.38] (n=3) | completed 197600; none | 153.1% [152.9-153.7] (n=3) | 87.1% [86.4-88.9] (n=3) | 109 [109-109] (n=3) | 62712 kB [62648-62840] (n=3) |
| hyper-per-call-t64 | 3/3 | 267 [265-269] (n=3) | 37.0 ms [36.7-37.2] (n=3) | 46.3 ms [45.7-58.6] (n=3) | 35.1 ms [35.1-35.6] (n=3) | 18.35 ms [18.09-18.35] (n=3) | 27.66 ms [26.87-27.66] (n=3) | 36.86 ms [36.01-45.32] (n=3) | completed 80100; none | 179.4% [178.1-180.3] (n=3) | 148.8% [146.4-149.7] (n=3) | 54 [30-68] (n=3) | 59884 kB [59784-59984] (n=3) |
| hyper-per-call-t32 | 3/3 | 269 [264-271] (n=3) | 36.5 ms [36.4-36.9] (n=3) | 53.9 ms [48.5-102.0] (n=3) | 36.2 ms [36.0-36.4] (n=3) | 10.22 ms [10.09-10.29] (n=3) | 18.22 ms [17.69-19.53] (n=3) | 29.90 ms [28.19-72.45] (n=3) | completed 80400; none | 177.7% [175.4-180.1] (n=3) | 148.9% [145.3-153.6] (n=3) | 41 [41-41] (n=3) | 51912 kB [51888-52004] (n=3) |
| hyper-cold-t8 | 3/3 | 232 [230-240] (n=3) | 37.7 ms [36.3-38.3] (n=3) | 60.8 ms [54.6-62.6] (n=3) | 37.6 ms [36.1-38.1] (n=3) | 2.79 ms [2.67-2.79] (n=3) | 6.59 ms [6.03-6.75] (n=3) | 18.94 ms [16.95-27.57] (n=3) | completed 70200; none | 152.7% [150.2-156.7] (n=3) | 138.9% [135.7-145.7] (n=3) | 104 [102-106] (n=3) | 51528 kB [51464-51624] (n=3) |
| hyper-cold-t64 | 3/3 | 282 [280-288] (n=3) | 30.5 ms [30.0-30.8] (n=3) | 49.0 ms [48.2-52.4] (n=3) | 29.9 ms [29.4-30.1] (n=3) | 15.14 ms [14.94-15.27] (n=3) | 29.88 ms [28.44-31.06] (n=3) | 45.08 ms [41.11-45.48] (n=3) | completed 85000; none | 174.7% [173.3-176.8] (n=3) | 156.0% [155.6-158.7] (n=3) | 109 [109-109] (n=3) | 62048 kB [62012-62332] (n=3) |
| hyper-per-call-t8 | 3/3 | 243 [236-247] (n=3) | 40.2 ms [39.6-41.9] (n=3) | 58.8 ms [56.0-62.9] (n=3) | 40.0 ms [39.5-41.7] (n=3) | 3.01 ms [2.98-3.05] (n=3) | 6.39 ms [6.09-7.08] (n=3) | 18.01 ms [17.05-20.33] (n=3) | completed 72600; none | 163.2% [158.1-164.5] (n=3) | 146.7% [136.3-147.3] (n=3) | 17 [17-19] (n=3) | 47924 kB [47388-48064] (n=3) |
| hyper-warm-t8 | 3/3 | 675 [646-688] (n=3) | 14.5 ms [14.2-15.1] (n=3) | 24.1 ms [23.1-30.4] (n=3) | 14.1 ms [13.8-14.7] (n=3) | 1.07 ms [1.06-1.12] (n=3) | 2.24 ms [2.18-2.38] (n=3) | 7.95 ms [6.48-10.64] (n=3) | completed 200900; none | 158.4% [157.8-159.2] (n=3) | 102.4% [101.3-102.8] (n=3) | 109 [109-109] (n=3) | 57208 kB [57024-57264] (n=3) |

Order by round: 1: hyper-warm-t32, hyper-cold-t32, hyper-warm-t64, hyper-per-call-t64, hyper-per-call-t32, hyper-cold-t8, hyper-cold-t64, hyper-per-call-t8, hyper-warm-t8; 2: hyper-per-call-t8, hyper-warm-t64, hyper-warm-t8, hyper-cold-t32, hyper-cold-t8, hyper-per-call-t64, hyper-per-call-t32, hyper-cold-t64, hyper-warm-t32; 3: hyper-cold-t32, hyper-per-call-t32, hyper-cold-t8, hyper-cold-t64, hyper-warm-t32, hyper-per-call-t8, hyper-warm-t8, hyper-warm-t64, hyper-per-call-t64

#### fleet-call-n500 (passed, 3 round(s))

500 servers; warm-up 3.0 s, window 10.0 s.

| Entry | Passed | Broadcasts in window | Completion | Slowest broadcast | Last healthy server | Call p50 | Call p99 | Call max | Outcomes (healthy; faulty) | Ruby CPU (of one core) | Go peer CPU (of one core) | Ruby open files | Ruby peak sampled RSS |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| hyper-per-call-t8 | 3/3 | 47 [47-48] (n=3) | 208.9 ms [205.9-212.6] (n=3) | 248.5 ms [227.9-252.0] (n=3) | 208.7 ms [205.7-212.4] (n=3) | 3.11 ms [3.11-3.19] (n=3) | 7.08 ms [6.91-7.31] (n=3) | 13.80 ms [10.80-14.67] (n=3) | completed 71000; none | 158.1% [155.7-161.2] (n=3) | 138.8% [137.3-142.0] (n=3) | 17 [17-18] (n=3) | 48328 kB [47724-48328] (n=3) |
| hyper-cold-t8 | 3/3 | 48 [47-49] (n=3) | 188.7 ms [186.2-191.0] (n=3) | 231.0 ms [229.4-281.1] (n=3) | 188.6 ms [186.0-190.8] (n=3) | 2.80 ms [2.79-2.87] (n=3) | 6.68 ms [6.52-7.01] (n=3) | 14.42 ms [12.37-17.16] (n=3) | completed 72000; none | 156.8% [154.9-158.6] (n=3) | 145.2% [143.7-148.8] (n=3) | 508 [496-509] (n=3) | 83120 kB [82944-83560] (n=3) |
| hyper-warm-t32 | 3/3 | 143 [140-146] (n=3) | 68.6 ms [67.7-70.1] (n=3) | 84.8 ms [79.1-93.5] (n=3) | 67.1 ms [66.1-68.5] (n=3) | 4.18 ms [4.13-4.26] (n=3) | 6.82 ms [6.68-7.11] (n=3) | 21.80 ms [15.35-29.88] (n=3) | completed 214500; none | 165.4% [164.1-165.8] (n=3) | 108.3% [106.5-108.5] (n=3) | 509 [509-509] (n=3) | 91560 kB [91532-92048] (n=3) |
| hyper-per-call-t64 | 3/3 | 55 [54-56] (n=3) | 181.2 ms [179.0-183.1] (n=3) | 200.7 ms [199.1-205.6] (n=3) | 179.3 ms [176.9-181.7] (n=3) | 22.28 ms [22.02-22.28] (n=3) | 32.90 ms [31.98-34.34] (n=3) | 52.11 ms [51.02-53.99] (n=3) | completed 82500; none | 184.9% [179.9-185.1] (n=3) | 155.1% [152.4-156.4] (n=3) | 61 [39-71] (n=3) | 60140 kB [59996-60180] (n=3) |
| hyper-warm-t64 | 3/3 | 135 [135-139] (n=3) | 73.1 ms [71.3-73.4] (n=3) | 88.7 ms [87.7-88.8] (n=3) | 69.4 ms [67.7-69.7] (n=3) | 8.85 ms [8.65-8.85] (n=3) | 13.11 ms [12.39-13.30] (n=3) | 21.99 ms [18.07-23.38] (n=3) | completed 204500; none | 162.4% [162.3-163.2] (n=3) | 104.3% [104.2-104.8] (n=3) | 509 [509-509] (n=3) | 95208 kB [95116-95240] (n=3) |
| hyper-cold-t32 | 3/3 | 54 [53-55] (n=3) | 166.5 ms [162.1-167.2] (n=3) | 187.8 ms [187.2-223.4] (n=3) | 166.3 ms [161.8-166.8] (n=3) | 9.76 ms [9.63-9.90] (n=3) | 20.84 ms [20.71-21.23] (n=3) | 38.41 ms [31.51-39.89] (n=3) | completed 81000; none | 172.9% [170.9-173.4] (n=3) | 159.9% [157.7-160.1] (n=3) | 437 [416-482] (n=3) | 88400 kB [88056-88824] (n=3) |
| hyper-per-call-t32 | 3/3 | 55 [54-56] (n=3) | 182.6 ms [180.1-184.5] (n=3) | 205.8 ms [205.6-216.8] (n=3) | 182.4 ms [179.4-183.9] (n=3) | 11.21 ms [11.01-11.27] (n=3) | 20.19 ms [19.79-20.45] (n=3) | 37.60 ms [34.86-40.48] (n=3) | completed 82500; none | 180.9% [175.8-181.1] (n=3) | 155.4% [150.6-155.7] (n=3) | 41 [41-43] (n=3) | 53296 kB [53280-53404] (n=3) |
| hyper-cold-t64 | 3/3 | 56 [55-57] (n=3) | 159.7 ms [158.0-160.3] (n=3) | 181.5 ms [176.7-187.2] (n=3) | 158.8 ms [157.0-159.5] (n=3) | 18.87 ms [18.61-19.01] (n=3) | 36.70 ms [35.39-37.22] (n=3) | 52.84 ms [50.16-58.21] (n=3) | completed 84000; none | 177.4% [177.2-177.8] (n=3) | 163.6% [162.6-164.9] (n=3) | 483 [431-509] (n=3) | 93200 kB [92580-93672] (n=3) |
| hyper-warm-t8 | 3/3 | 134 [134-136] (n=3) | 73.3 ms [72.7-73.9] (n=3) | 92.4 ms [90.4-96.7] (n=3) | 73.0 ms [72.3-73.6] (n=3) | 1.11 ms [1.10-1.12] (n=3) | 2.31 ms [2.26-2.31] (n=3) | 8.31 ms [6.33-8.51] (n=3) | completed 202000; none | 160.6% [160.0-161.7] (n=3) | 104.8% [104.7-105.9] (n=3) | 509 [509-509] (n=3) | 90972 kB [90968-91020] (n=3) |

Order by round: 1: hyper-per-call-t8, hyper-cold-t8, hyper-warm-t32, hyper-per-call-t64, hyper-warm-t64, hyper-cold-t32, hyper-per-call-t32, hyper-cold-t64, hyper-warm-t8; 2: hyper-cold-t32, hyper-warm-t32, hyper-per-call-t64, hyper-cold-t8, hyper-cold-t64, hyper-per-call-t32, hyper-per-call-t8, hyper-warm-t8, hyper-warm-t64; 3: hyper-warm-t64, hyper-per-call-t32, hyper-per-call-t8, hyper-cold-t32, hyper-per-call-t64, hyper-cold-t64, hyper-warm-t8, hyper-cold-t8, hyper-warm-t32

#### fleet-call-n1000 (passed, 5 round(s))

1000 servers; warm-up 3.0 s, window 10.0 s.

| Entry | Passed | Broadcasts in window | Completion | Slowest broadcast | Last healthy server | Call p50 | Call p99 | Call max | Outcomes (healthy; faulty) | Ruby CPU (of one core) | Go peer CPU (of one core) | Ruby open files | Ruby peak sampled RSS |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| hyper-cold-t8 | 5/5 | 24 [24-25] (n=5) | 377.3 ms [374.5-396.8] (n=5) | 421.6 ms [401.6-447.6] (n=5) | 377.2 ms [374.3-396.6] (n=5) | 2.82 ms [2.79-2.92] (n=5) | 6.49 ms [6.32-7.14] (n=5) | 15.21 ms [10.65-20.12] (n=5) | completed 121000; none | 158.5% [155.4-161.3] (n=5) | 149.9% [143.2-152.6] (n=5) | 970 [912-987] (n=5) | 112036 kB [111380-112232] (n=5) |
| hyper-cold-t32 | 5/5 | 28 [26-28] (n=5) | 330.7 ms [322.9-342.8] (n=5) | 362.2 ms [354.6-431.9] (n=5) | 330.0 ms [322.6-342.4] (n=5) | 9.70 ms [9.63-10.09] (n=5) | 21.36 ms [20.58-23.07] (n=5) | 43.41 ms [33.43-47.82] (n=5) | completed 137000; none | 173.2% [170.2-175.9] (n=5) | 163.0% [158.3-164.9] (n=5) | 1009 [944-1009] (n=5) | 121264 kB [118912-122828] (n=5) |
| hyper-warm-t32 | 5/5 | 70 [68-71] (n=5) | 143.1 ms [139.8-146.3] (n=5) | 179.5 ms [156.9-220.2] (n=5) | 141.4 ms [138.4-144.3] (n=5) | 4.29 ms [4.23-4.42] (n=5) | 8.32 ms [8.19-8.59] (n=5) | 13.81 ms [12.10-49.27] (n=5) | completed 348000; none | 164.0% [162.2-164.9] (n=5) | 107.8% [106.2-108.4] (n=5) | 1009 [1009-1009] (n=5) | 134172 kB [134004-134288] (n=5) |
| hyper-per-call-t32 | 5/5 | 27 [25-27] (n=5) | 372.2 ms [365.4-402.1] (n=5) | 403.2 ms [384.7-432.9] (n=5) | 371.8 ms [364.9-401.9] (n=5) | 11.40 ms [11.21-12.39] (n=5) | 20.71 ms [19.79-21.76] (n=5) | 36.99 ms [30.61-45.74] (n=5) | completed 132000; none | 179.6% [174.0-181.2] (n=5) | 154.9% [151.4-155.5] (n=5) | 41 [41-45] (n=5) | 54196 kB [54016-54268] (n=5) |
| hyper-cold-t64 | 5/5 | 28 [27-28] (n=5) | 320.9 ms [319.4-322.8] (n=5) | 356.6 ms [338.5-434.9] (n=5) | 320.6 ms [318.7-322.4] (n=5) | 19.14 ms [18.74-19.14] (n=5) | 39.58 ms [38.54-40.63] (n=5) | 65.39 ms [53.10-130.46] (n=5) | completed 138000; none | 177.3% [175.5-177.9] (n=5) | 165.1% [163.4-168.0] (n=5) | 971 [963-1009] (n=5) | 126612 kB [124388-127656] (n=5) |
| hyper-warm-t8 | 5/5 | 67 [66-68] (n=5) | 148.5 ms [145.6-150.8] (n=5) | 173.7 ms [168.3-191.1] (n=5) | 147.6 ms [145.2-150.6] (n=5) | 1.14 ms [1.11-1.14] (n=5) | 2.41 ms [2.34-2.49] (n=5) | 8.08 ms [7.16-9.02] (n=5) | completed 334000; none | 159.9% [159.0-160.8] (n=5) | 105.5% [105.0-106.0] (n=5) | 1009 [1009-1009] (n=5) | 132948 kB [132264-133120] (n=5) |
| hyper-warm-t64 | 5/5 | 65 [63-67] (n=5) | 153.0 ms [149.4-155.6] (n=5) | 177.5 ms [176.6-221.4] (n=5) | 149.6 ms [145.2-152.2] (n=5) | 9.24 ms [8.98-9.37] (n=5) | 16.12 ms [15.53-17.83] (n=5) | 29.26 ms [23.45-65.86] (n=5) | completed 326000; none | 161.0% [159.5-162.0] (n=5) | 104.3% [103.2-104.8] (n=5) | 1009 [1009-1009] (n=5) | 135728 kB [135392-136208] (n=5) |
| hyper-per-call-t64 | 5/5 | 27 [27-27] (n=5) | 361.6 ms [359.2-371.3] (n=5) | 389.7 ms [379.1-411.3] (n=5) | 360.2 ms [357.2-369.0] (n=5) | 22.41 ms [22.41-23.07] (n=5) | 35.13 ms [32.77-35.39] (n=5) | 61.28 ms [48.02-68.97] (n=5) | completed 135000; none | 184.9% [179.9-185.6] (n=5) | 157.4% [153.3-157.5] (n=5) | 58 [36-73] (n=5) | 60248 kB [60160-60348] (n=5) |
| hyper-per-call-t8 | 5/5 | 24 [21-24] (n=5) | 418.0 ms [409.8-420.4] (n=5) | 449.3 ms [438.7-1016.9] (n=5) | 417.8 ms [409.6-420.3] (n=5) | 3.13 ms [3.08-3.23] (n=5) | 7.18 ms [6.78-11.86] (n=5) | 15.72 ms [12.37-140.97] (n=5) | completed 117000; none | 159.8% [143.9-161.7] (n=5) | 140.6% [128.2-144.3] (n=5) | 18 [17-19] (n=5) | 49388 kB [49212-49520] (n=5) |

Order by round: 1: hyper-cold-t8, hyper-cold-t32, hyper-warm-t32, hyper-per-call-t32, hyper-cold-t64, hyper-warm-t8, hyper-warm-t64, hyper-per-call-t64, hyper-per-call-t8; 2: hyper-cold-t64, hyper-per-call-t64, hyper-cold-t32, hyper-cold-t8, hyper-warm-t64, hyper-per-call-t32, hyper-warm-t32, hyper-per-call-t8, hyper-warm-t8; 3: hyper-per-call-t64, hyper-cold-t8, hyper-per-call-t32, hyper-cold-t32, hyper-per-call-t8, hyper-warm-t32, hyper-warm-t8, hyper-cold-t64, hyper-warm-t64; 4: hyper-warm-t64, hyper-per-call-t8, hyper-per-call-t64, hyper-cold-t64, hyper-warm-t32, hyper-cold-t8, hyper-cold-t32, hyper-warm-t8, hyper-per-call-t32; 5: hyper-per-call-t8, hyper-cold-t64, hyper-cold-t8, hyper-per-call-t64, hyper-warm-t8, hyper-cold-t32, hyper-per-call-t32, hyper-warm-t64, hyper-warm-t32

#### fleet-refused-n100 (passed, 3 round(s))

100 servers; warm-up 3.0 s, window 10.0 s; every 20th server refused, each call's deadline 1.0 s.

| Entry | Passed | Broadcasts in window | Completion | Slowest broadcast | Last healthy server | Call p50 | Call p99 | Call max | Outcomes (healthy; faulty) | Ruby CPU (of one core) | Go peer CPU (of one core) | Ruby open files | Ruby peak sampled RSS |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| hyper-warm-t32 | 3/3 | 642 [595-657] (n=3) | 15.1 ms [14.8-16.2] (n=3) | 27.8 ms [27.8-31.4] (n=3) | 13.1 ms [12.8-14.1] (n=3) | 4.08 ms [4.03-4.39] (n=3) | 7.83 ms [7.44-8.45] (n=3) | 13.34 ms [12.24-14.41] (n=3) | completed 179930; refused 9470 | 157.2% [157.2-157.3] (n=3) | 93.3% [93.2-93.5] (n=3) | 104 [104-105] (n=3) | 58268 kB [58148-58424] (n=3) |

Order by round: 1: hyper-warm-t32; 2: hyper-warm-t32; 3: hyper-warm-t32

#### fleet-refused-n500 (passed, 3 round(s))

500 servers; warm-up 3.0 s, window 10.0 s; every 20th server refused, each call's deadline 1.0 s.

| Entry | Passed | Broadcasts in window | Completion | Slowest broadcast | Last healthy server | Call p50 | Call p99 | Call max | Outcomes (healthy; faulty) | Ruby CPU (of one core) | Go peer CPU (of one core) | Ruby open files | Ruby peak sampled RSS |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| hyper-warm-t32 | 3/3 | 133 [126-135] (n=3) | 73.8 ms [73.3-78.5] (n=3) | 103.6 ms [102.2-107.5] (n=3) | 71.7 ms [71.5-76.4] (n=3) | 4.52 ms [4.46-4.75] (n=3) | 8.26 ms [7.93-8.91] (n=3) | 14.40 ms [13.98-23.83] (n=3) | completed 187150; refused 9850 | 162.9% [162.5-163.2] (n=3) | 103.1% [102.9-103.6] (n=3) | 484 [484-485] (n=3) | 90376 kB [90220-90500] (n=3) |

Order by round: 1: hyper-warm-t32; 2: hyper-warm-t32; 3: hyper-warm-t32

#### fleet-refused-n1000 (passed, 3 round(s))

1000 servers; warm-up 3.0 s, window 10.0 s; every 20th server refused, each call's deadline 1.0 s.

| Entry | Passed | Broadcasts in window | Completion | Slowest broadcast | Last healthy server | Call p50 | Call p99 | Call max | Outcomes (healthy; faulty) | Ruby CPU (of one core) | Go peer CPU (of one core) | Ruby open files | Ruby peak sampled RSS |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| hyper-warm-t32 | 3/3 | 65 [65-66] (n=3) | 153.1 ms [152.0-154.7] (n=3) | 179.3 ms [171.9-240.5] (n=3) | 151.2 ms [150.1-152.8] (n=3) | 4.55 ms [4.52-4.62] (n=3) | 9.24 ms [9.04-9.70] (n=3) | 17.10 ms [16.71-38.78] (n=3) | completed 186200; refused 9800 | 161.6% [158.9-162.1] (n=3) | 102.0% [100.0-104.5] (n=3) | 959 [959-959] (n=3) | 127744 kB [127688-127868] (n=3) |
| hyper-per-call-t32 | 3/3 | 27 [27-28] (n=3) | 367.3 ms [365.3-374.2] (n=3) | 418.3 ms [402.5-528.8] (n=3) | 366.2 ms [364.8-373.6] (n=3) | 11.67 ms [11.53-11.73] (n=3) | 21.23 ms [20.84-21.76] (n=3) | 37.49 ms [32.57-135.49] (n=3) | completed 77900; refused 4100 | 178.1% [177.7-181.6] (n=3) | 152.7% [150.9-154.3] (n=3) | 41 [41-53] (n=3) | 53412 kB [53408-53436] (n=3) |

Order by round: 1: hyper-warm-t32, hyper-per-call-t32; 2: hyper-per-call-t32, hyper-warm-t32; 3: hyper-per-call-t32, hyper-warm-t32

#### fleet-silent-n100 (passed, 3 round(s))

100 servers; warm-up 3.0 s, window 20.0 s; every 20th server silent, each call's deadline 1.0 s.

| Entry | Passed | Broadcasts in window | Completion | Slowest broadcast | Last healthy server | Call p50 | Call p99 | Call max | Outcomes (healthy; faulty) | Ruby CPU (of one core) | Go peer CPU (of one core) | Ruby open files | Ruby peak sampled RSS |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| hyper-warm-t32 | 3/3 | 20 [20-20] (n=3) | 1015.6 ms [1015.3-1016.0] (n=3) | 1024.1 ms [1021.5-1024.9] (n=3) | 15.1 ms [14.9-15.4] (n=3) | 4.23 ms [4.16-4.29] (n=3) | 9.76 ms [8.45-10.42] (n=3) | 12.23 ms [8.94-14.72] (n=3) | completed 5700; timed_out 270, connect_timed_out 30 | 2.6% [2.6-2.7] (n=3) | 1.7% [1.7-1.7] (n=3) | 109 [109-109] (n=3) | 50400 kB [49864-50472] (n=3) |

Order by round: 1: hyper-warm-t32; 2: hyper-warm-t32; 3: hyper-warm-t32

#### fleet-silent-n500 (passed, 3 round(s))

500 servers; warm-up 3.0 s, window 20.0 s; every 20th server silent, each call's deadline 1.0 s.

| Entry | Passed | Broadcasts in window | Completion | Slowest broadcast | Last healthy server | Call p50 | Call p99 | Call max | Outcomes (healthy; faulty) | Ruby CPU (of one core) | Go peer CPU (of one core) | Ruby open files | Ruby peak sampled RSS |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| hyper-warm-t32 | 3/3 | 20 [20-20] (n=3) | 1074.2 ms [1073.9-1074.9] (n=3) | 1086.9 ms [1083.7-1089.7] (n=3) | 74.2 ms [73.0-74.4] (n=3) | 2.95 ms [2.90-3.01] (n=3) | 6.46 ms [6.03-6.88] (n=3) | 8.46 ms [8.35-11.40] (n=3) | completed 28500; timed_out 1350, connect_timed_out 150 | 12.3% [12.1-12.4] (n=3) | 8.4% [8.3-8.5] (n=3) | 509 [509-509] (n=3) | 75512 kB [75512-75584] (n=3) |

Order by round: 1: hyper-warm-t32; 2: hyper-warm-t32; 3: hyper-warm-t32

#### fleet-silent-n1000 (passed, 5 round(s))

1000 servers; warm-up 3.0 s, window 20.0 s; every 20th server silent, each call's deadline 1.0 s.

| Entry | Passed | Broadcasts in window | Completion | Slowest broadcast | Last healthy server | Call p50 | Call p99 | Call max | Outcomes (healthy; faulty) | Ruby CPU (of one core) | Go peer CPU (of one core) | Ruby open files | Ruby peak sampled RSS |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| hyper-warm-t32 | 5/5 | 10 [10-10] (n=5) | 2067.9 ms [2064.8-2072.5] (n=5) | 2073.9 ms [2071.6-2092.5] (n=5) | 1067.1 ms [1063.6-1071.0] (n=5) | 1.10 ms [1.06-1.16] (n=5) | 6.13 ms [5.77-8.45] (n=5) | 9.21 ms [7.72-23.18] (n=5) | completed 47500; timed_out 2500 | 12.5% [12.4-13.3] (n=5) | 8.7% [8.7-9.2] (n=5) | 1009 [1009-1009] (n=5) | 103676 kB [102700-104212] (n=5) |
| hyper-per-call-t32 | 5/5 | 10 [10-10] (n=5) | 2185.3 ms [2182.3-2186.6] (n=5) | 2201.6 ms [2194.0-2246.4] (n=5) | 1185.5 ms [1182.7-1186.4] (n=5) | 3.36 ms [3.26-3.57] (n=5) | 15.20 ms [13.83-17.43] (n=5) | 26.80 ms [20.29-36.86] (n=5) | completed 47500; timed_out 2500 | 32.7% [32.0-33.0] (n=5) | 29.5% [28.9-29.9] (n=5) | 41 [41-41] (n=5) | 58412 kB [58060-58912] (n=5) |
| hyper-warm-t8 | 5/5 | 3 [3-3] (n=5) | 7056.2 ms [7055.2-7058.3] (n=5) | 7058.4 ms [7057.7-7062.1] (n=5) | 6055.0 ms [6053.6-6055.7] (n=5) | 0.39 ms [0.38-0.40] (n=5) | 1.61 ms [1.45-1.68] (n=5) | 2.36 ms [2.14-3.88] (n=5) | completed 14250; timed_out 750 | 4.4% [4.3-4.6] (n=5) | 3.6% [3.6-3.8] (n=5) | 1009 [1009-1009] (n=5) | 89312 kB [88956-89532] (n=5) |
| hyper-warm-t64 | 5/5 | 18 [18-18] (n=5) | 1158.7 ms [1156.8-1168.0] (n=5) | 1181.4 ms [1173.3-1199.3] (n=5) | 158.4 ms [157.5-170.4] (n=5) | 6.16 ms [5.96-6.23] (n=5) | 14.94 ms [14.16-15.79] (n=5) | 17.62 ms [15.47-29.46] (n=5) | completed 85500; timed_out 4000, connect_timed_out 500 | 23.0% [22.9-24.4] (n=5) | 15.2% [15.0-16.0] (n=5) | 1009 [1009-1009] (n=5) | 105860 kB [105708-105964] (n=5) |

Order by round: 1: hyper-warm-t32, hyper-per-call-t32, hyper-warm-t8, hyper-warm-t64; 2: hyper-warm-t64, hyper-warm-t8, hyper-per-call-t32, hyper-warm-t32; 3: hyper-per-call-t32, hyper-warm-t64, hyper-warm-t32, hyper-warm-t8; 4: hyper-warm-t8, hyper-warm-t32, hyper-warm-t64, hyper-per-call-t32; 5: hyper-warm-t8, hyper-warm-t32, hyper-warm-t64, hyper-per-call-t32

#### fleet-idle-n100 (passed, 3 round(s))

100 servers; warm-up 3.0 s, window 20.0 s.

| Entry | Passed | RSS above quiescent | Ruby CPU (of one core) | Go peer CPU (of one core) | Ruby open files | Ruby peak sampled RSS |
| --- | --- | --- | --- | --- | --- | --- |
| hyper-idle-keepalive | 3/3 | 11232 kB [11204-11284] (n=3) | 0.1% [0.1-0.1] (n=3) | 0.1% [0.1-0.1] (n=3) | 109 [109-109] (n=3) | 46532 kB [46524-46644] (n=3) |
| hyper-idle | 3/3 | 11244 kB [11240-11268] (n=3) | 0.0% [0.0-0.0] (n=3) | 0.0% [0.0-0.0] (n=3) | 109 [109-109] (n=3) | 46576 kB [46568-46608] (n=3) |

Order by round: 1: hyper-idle-keepalive, hyper-idle; 2: hyper-idle, hyper-idle-keepalive; 3: hyper-idle-keepalive, hyper-idle

#### fleet-idle-n500 (passed, 3 round(s))

500 servers; warm-up 3.0 s, window 20.0 s.

| Entry | Passed | RSS above quiescent | Ruby CPU (of one core) | Go peer CPU (of one core) | Ruby open files | Ruby peak sampled RSS |
| --- | --- | --- | --- | --- | --- | --- |
| hyper-idle | 3/3 | 29932 kB [29800-29932] (n=3) | 0.0% [0.0-0.0] (n=3) | 0.0% [0.0-0.0] (n=3) | 509 [509-509] (n=3) | 65284 kB [65088-65292] (n=3) |
| hyper-idle-keepalive | 3/3 | 29936 kB [29856-29988] (n=3) | 0.2% [0.2-0.2] (n=3) | 0.3% [0.3-0.3] (n=3) | 509 [509-509] (n=3) | 65268 kB [65180-65276] (n=3) |

Order by round: 1: hyper-idle, hyper-idle-keepalive; 2: hyper-idle-keepalive, hyper-idle; 3: hyper-idle-keepalive, hyper-idle

#### fleet-idle-n1000 (passed, 3 round(s))

1000 servers; warm-up 3.0 s, window 20.0 s.

| Entry | Passed | RSS above quiescent | Ruby CPU (of one core) | Go peer CPU (of one core) | Ruby open files | Ruby peak sampled RSS |
| --- | --- | --- | --- | --- | --- | --- |
| hyper-idle | 3/3 | 50160 kB [50108-50208] (n=3) | 0.0% [0.0-0.0] (n=3) | 0.0% [0.0-0.0] (n=3) | 1009 [1009-1009] (n=3) | 85464 kB [85456-85468] (n=3) |
| hyper-idle-keepalive | 3/3 | 50372 kB [50356-50404] (n=3) | 0.4% [0.4-0.4] (n=3) | 0.5% [0.5-0.5] (n=3) | 1009 [1009-1009] (n=3) | 85692 kB [85680-85736] (n=3) |

Order by round: 1: hyper-idle, hyper-idle-keepalive; 2: hyper-idle-keepalive, hyper-idle; 3: hyper-idle-keepalive, hyper-idle

#### push-broadcast-n100 (passed, 3 round(s))

100 clients, each holding a stream; warm-up 3.0 s, window 10.0 s.

| Entry | Passed | Broadcasts in window | Completion | Slowest broadcast | Message p50 | Message p99 | Message max | Largest lateness | Ruby CPU (of one core) | Go peer CPU (of one core) | Ruby open files | Ruby peak sampled RSS |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| falcon-h2 | 3/3 | 10 [10-10] (n=3) | 11.8 ms [10.9-12.7] (n=3) | 21.1 ms [14.7-30.1] (n=3) | 9.70 ms [8.98-10.42] (n=3) | 20.45 ms [14.35-29.36] (n=3) | 21.06 ms [14.73-30.05] (n=3) | 5.1 ms [5.1-5.2] (n=3) | 1.4% [1.3-1.6] (n=3) | 0.8% [0.8-0.8] (n=3) | 109 [109-109] (n=3) | 82780 kB [81664-84300] (n=3) |
| async-host | 3/3 | 10 [10-10] (n=3) | 11.5 ms [11.5-12.8] (n=3) | 21.5 ms [19.7-22.8] (n=3) | 9.90 ms [9.31-9.96] (n=3) | 21.10 ms [19.27-22.41] (n=3) | 21.48 ms [19.70-22.83] (n=3) | 5.1 ms [5.1-5.1] (n=3) | 1.4% [1.3-1.5] (n=3) | 0.8% [0.8-0.8] (n=3) | 109 [109-109] (n=3) | 79168 kB [78932-79520] (n=3) |

Order by round: 1: falcon-h2, async-host; 2: async-host, falcon-h2; 3: falcon-h2, async-host

#### push-broadcast-n500 (passed, 3 round(s))

500 clients, each holding a stream; warm-up 3.0 s, window 10.0 s.

| Entry | Passed | Broadcasts in window | Completion | Slowest broadcast | Message p50 | Message p99 | Message max | Largest lateness | Ruby CPU (of one core) | Go peer CPU (of one core) | Ruby open files | Ruby peak sampled RSS |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| async-host | 3/3 | 10 [10-10] (n=3) | 59.3 ms [57.3-63.8] (n=3) | 89.2 ms [87.9-89.8] (n=3) | 48.76 ms [46.66-54.53] (n=3) | 87.03 ms [71.30-87.03] (n=3) | 89.23 ms [87.90-89.80] (n=3) | 5.1 ms [5.0-5.1] (n=3) | 6.7% [6.6-7.4] (n=3) | 3.9% [3.9-3.9] (n=3) | 509 [509-509] (n=3) | 199444 kB [191064-199848] (n=3) |
| falcon-h2 | 3/3 | 10 [10-10] (n=3) | 59.1 ms [58.7-60.4] (n=3) | 90.7 ms [89.3-92.6] (n=3) | 47.71 ms [47.45-47.97] (n=3) | 88.60 ms [87.03-90.70] (n=3) | 90.68 ms [89.28-92.59] (n=3) | 5.0 ms [5.0-5.0] (n=3) | 6.7% [6.6-6.9] (n=3) | 3.9% [3.8-3.9] (n=3) | 509 [509-509] (n=3) | 215932 kB [215608-218512] (n=3) |

Order by round: 1: async-host, falcon-h2; 2: falcon-h2, async-host; 3: falcon-h2, async-host

#### push-broadcast-n1000 (passed, 5 round(s))

1000 clients, each holding a stream; warm-up 3.0 s, window 10.0 s.

| Entry | Passed | Broadcasts in window | Completion | Slowest broadcast | Message p50 | Message p99 | Message max | Largest lateness | Ruby CPU (of one core) | Go peer CPU (of one core) | Ruby open files | Ruby peak sampled RSS |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| async-host | 5/5 | 10 [10-10] (n=5) | 123.8 ms [121.5-128.0] (n=5) | 182.7 ms [169.9-250.9] (n=5) | 101.71 ms [95.94-109.05] (n=5) | 178.26 ms [124.26-233.83] (n=5) | 182.69 ms [169.93-250.92] (n=5) | 5.0 ms [4.9-5.1] (n=5) | 14.4% [13.9-15.2] (n=5) | 7.7% [7.6-7.9] (n=5) | 1009 [1009-1009] (n=5) | 351428 kB [349632-351756] (n=5) |
| falcon-h2 | 5/5 | 10 [10-10] (n=5) | 123.6 ms [122.4-127.5] (n=5) | 182.9 ms [176.9-192.8] (n=5) | 100.66 ms [99.09-101.71] (n=5) | 176.16 ms [131.07-188.74] (n=5) | 182.92 ms [176.93-192.84] (n=5) | 5.0 ms [4.7-5.2] (n=5) | 14.0% [13.7-14.1] (n=5) | 7.8% [7.7-7.9] (n=5) | 1009 [1009-1009] (n=5) | 376600 kB [375284-378320] (n=5) |

Order by round: 1: async-host, falcon-h2; 2: falcon-h2, async-host; 3: async-host, falcon-h2; 4: falcon-h2, async-host; 5: async-host, falcon-h2

#### push-one-n100 (passed, 3 round(s))

100 clients, each holding a stream; warm-up 3.0 s, window 10.0 s.

| Entry | Passed | Pushes in window | Message p50 | Message p99 | Message max | Largest lateness | Ruby CPU (of one core) | Go peer CPU (of one core) | Ruby open files | Ruby peak sampled RSS |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| async-host | 3/3 | 1000 [1000-1000] (n=3) | 0.32 ms [0.30-0.32] (n=3) | 0.96 ms [0.63-1.00] (n=3) | 2.41 ms [2.41-3.11] (n=3) | 7.0 ms [2.3-9.2] (n=3) | 4.4% [4.2-4.4] (n=3) | 1.6% [1.6-1.6] (n=3) | 109 [109-109] (n=3) | 81280 kB [80068-81580] (n=3) |
| falcon-h2 | 3/3 | 1000 [1000-1000] (n=3) | 0.29 ms [0.29-0.30] (n=3) | 0.61 ms [0.57-1.29] (n=3) | 4.80 ms [1.29-8.61] (n=3) | 1.6 ms [0.3-2.3] (n=3) | 4.0% [4.0-4.3] (n=3) | 1.6% [1.6-1.6] (n=3) | 109 [109-109] (n=3) | 86336 kB [84992-87536] (n=3) |

Order by round: 1: async-host, falcon-h2; 2: falcon-h2, async-host; 3: async-host, falcon-h2

#### push-one-n500 (passed, 3 round(s))

500 clients, each holding a stream; warm-up 3.0 s, window 10.0 s.

| Entry | Passed | Pushes in window | Message p50 | Message p99 | Message max | Largest lateness | Ruby CPU (of one core) | Go peer CPU (of one core) | Ruby open files | Ruby peak sampled RSS |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| falcon-h2 | 3/3 | 1000 [1000-1000] (n=3) | 0.31 ms [0.30-0.31] (n=3) | 0.60 ms [0.59-0.71] (n=3) | 1.24 ms [1.20-3.51] (n=3) | 2.0 ms [0.7-2.6] (n=3) | 4.3% [4.1-4.3] (n=3) | 1.7% [1.6-1.7] (n=3) | 509 [509-509] (n=3) | 203716 kB [203328-204388] (n=3) |
| async-host | 3/3 | 1000 [1000-1000] (n=3) | 0.34 ms [0.34-0.36] (n=3) | 1.03 ms [0.60-1.82] (n=3) | 6.28 ms [2.14-12.22] (n=3) | 3.0 ms [2.4-18.3] (n=3) | 4.6% [4.5-4.6] (n=3) | 1.8% [1.6-1.8] (n=3) | 509 [509-509] (n=3) | 192156 kB [191248-192448] (n=3) |

Order by round: 1: falcon-h2, async-host; 2: async-host, falcon-h2; 3: async-host, falcon-h2

#### push-one-n1000 (passed, 3 round(s))

1000 clients, each holding a stream; warm-up 3.0 s, window 10.0 s.

| Entry | Passed | Pushes in window | Message p50 | Message p99 | Message max | Largest lateness | Ruby CPU (of one core) | Go peer CPU (of one core) | Ruby open files | Ruby peak sampled RSS |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| async-host | 3/3 | 1000 [1000-1000] (n=3) | 0.30 ms [0.29-0.30] (n=3) | 0.63 ms [0.59-0.64] (n=3) | 1.65 ms [1.65-2.88] (n=3) | 1.4 ms [1.2-3.1] (n=3) | 3.9% [3.8-4.1] (n=3) | 1.5% [1.5-1.6] (n=3) | 1009 [1009-1009] (n=3) | 327816 kB [325784-328512] (n=3) |
| falcon-h2 | 3/3 | 1000 [1000-1000] (n=3) | 0.31 ms [0.31-0.34] (n=3) | 0.63 ms [0.54-0.65] (n=3) | 1.98 ms [0.67-3.26] (n=3) | 1.7 ms [1.6-2.6] (n=3) | 4.1% [4.0-4.2] (n=3) | 1.6% [1.6-1.7] (n=3) | 1009 [1009-1009] (n=3) | 347256 kB [345536-347332] (n=3) |

Order by round: 1: async-host, falcon-h2; 2: falcon-h2, async-host; 3: async-host, falcon-h2

#### push-idle-n100 (passed, 3 round(s))

100 clients, each holding a stream; warm-up 3.0 s, window 20.0 s.

| Entry | Passed | RSS above quiescent | Ruby CPU (of one core) | Go peer CPU (of one core) | Ruby open files | Ruby peak sampled RSS |
| --- | --- | --- | --- | --- | --- | --- |
| async-host | 3/3 | 34762 kB [34570-34902] (n=3) | 0.3% [0.3-0.3] (n=3) | 0.1% [0.1-0.1] (n=3) | 109 [109-109] (n=3) | 78872 kB [78668-78900] (n=3) |
| falcon-h2 | 3/3 | 36400 kB [35594-36954] (n=3) | 0.3% [0.2-0.3] (n=3) | 0.1% [0.1-0.1] (n=3) | 109 [109-109] (n=3) | 83908 kB [82252-84564] (n=3) |

Order by round: 1: async-host, falcon-h2; 2: falcon-h2, async-host; 3: falcon-h2, async-host

#### push-idle-n500 (passed, 3 round(s))

500 clients, each holding a stream; warm-up 3.0 s, window 20.0 s.

| Entry | Passed | RSS above quiescent | Ruby CPU (of one core) | Go peer CPU (of one core) | Ruby open files | Ruby peak sampled RSS |
| --- | --- | --- | --- | --- | --- | --- |
| falcon-h2 | 3/3 | 159298 kB [157446-163050] (n=3) | 1.4% [1.4-1.6] (n=3) | 0.4% [0.4-0.4] (n=3) | 509 [509-509] (n=3) | 212644 kB [210380-215640] (n=3) |
| async-host | 3/3 | 147124 kB [147016-149002] (n=3) | 1.4% [1.3-1.4] (n=3) | 0.4% [0.3-0.4] (n=3) | 509 [509-509] (n=3) | 193236 kB [192900-196572] (n=3) |

Order by round: 1: falcon-h2, async-host; 2: async-host, falcon-h2; 3: falcon-h2, async-host

#### push-idle-n1000 (passed, 3 round(s))

1000 clients, each holding a stream; warm-up 3.0 s, window 20.0 s.

| Entry | Passed | RSS above quiescent | Ruby CPU (of one core) | Go peer CPU (of one core) | Ruby open files | Ruby peak sampled RSS |
| --- | --- | --- | --- | --- | --- | --- |
| async-host | 3/3 | 291442 kB [290272-291820] (n=3) | 2.7% [2.7-3.1] (n=3) | 0.7% [0.7-0.7] (n=3) | 1009 [1009-1009] (n=3) | 347780 kB [344440-348184] (n=3) |
| falcon-h2 | 3/3 | 309904 kB [308642-315396] (n=3) | 3.2% [3.0-3.7] (n=3) | 0.8% [0.8-0.8] (n=3) | 1009 [1009-1009] (n=3) | 368244 kB [366616-375336] (n=3) |

Order by round: 1: async-host, falcon-h2; 2: falcon-h2, async-host; 3: falcon-h2, async-host

#### push-reconnect-n100 (passed, 3 round(s))

100 clients, each holding a stream; warm-up 3.0 s, window 20.0 s.

| Entry | Passed | Cycles in window | Every client back | Slowest cycle | Ruby CPU (of one core) | Go peer CPU (of one core) | Ruby open files | Ruby peak sampled RSS |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| async-host | 3/3 | 77 [76-77] (n=3) | 244.4 ms [243.7-245.0] (n=3) | 288.2 ms [282.5-298.0] (n=3) | 100.0% [99.9-100.0] (n=3) | 42.9% [42.6-43.0] (n=3) | 117 [117-117] (n=3) | 121836 kB [119400-123964] (n=3) |
| falcon-h2 | 3/3 | 71 [69-75] (n=3) | 263.8 ms [251.3-271.1] (n=3) | 313.8 ms [298.5-322.8] (n=3) | 99.9% [99.9-99.9] (n=3) | 40.8% [40.6-43.0] (n=3) | 117 [117-117] (n=3) | 128836 kB [126064-131384] (n=3) |

Order by round: 1: async-host, falcon-h2; 2: falcon-h2, async-host; 3: async-host, falcon-h2

#### push-reconnect-n500 (passed, 3 round(s))

500 clients, each holding a stream; warm-up 3.0 s, window 20.0 s.

| Entry | Passed | Cycles in window | Every client back | Slowest cycle | Ruby CPU (of one core) | Go peer CPU (of one core) | Ruby open files | Ruby peak sampled RSS |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| async-host | 3/3 | 13 [13-14] (n=3) | 1479.0 ms [1453.1-1524.5] (n=3) | 1529.8 ms [1529.2-1566.8] (n=3) | 100.0% [100.0-100.0] (n=3) | 37.8% [37.1-38.3] (n=3) | 513 [513-513] (n=3) | 306584 kB [299676-308628] (n=3) |
| falcon-h2 | 3/3 | 11 [10-11] (n=3) | 1842.9 ms [1834.7-1844.4] (n=3) | 1917.8 ms [1899.2-1959.4] (n=3) | 100.0% [100.0-100.0] (n=3) | 32.4% [31.6-32.8] (n=3) | 512 [512-513] (n=3) | 316716 kB [315896-317092] (n=3) |

Order by round: 1: async-host, falcon-h2; 2: falcon-h2, async-host; 3: async-host, falcon-h2

#### push-reconnect-n1000 (passed, 5 round(s))

1000 clients, each holding a stream; warm-up 3.0 s, window 20.0 s.

| Entry | Passed | Cycles in window | Every client back | Slowest cycle | Ruby CPU (of one core) | Go peer CPU (of one core) | Ruby open files | Ruby peak sampled RSS |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| async-host | 5/5 | 6 [6-7] (n=5) | 3236.3 ms [3109.6-3298.1] (n=5) | 3288.4 ms [3209.2-3462.2] (n=5) | 100.0% [100.0-100.0] (n=5) | 35.3% [34.0-37.6] (n=5) | 1012 [1011-1012] (n=5) | 508656 kB [497436-509788] (n=5) |
| falcon-h2 | 5/5 | 4 [4-4] (n=5) | 4644.1 ms [4621.7-4690.2] (n=5) | 4726.4 ms [4681.0-4786.4] (n=5) | 100.0% [100.0-100.1] (n=5) | 26.5% [25.9-26.9] (n=5) | 1012 [1011-1012] (n=5) | 517540 kB [502960-526760] (n=5) |

Order by round: 1: async-host, falcon-h2; 2: falcon-h2, async-host; 3: async-host, falcon-h2; 4: falcon-h2, async-host; 5: falcon-h2, async-host

### Memory per idle server on Ruby 3.4.12

| Fleet | Entry | RSS growth at 100 | RSS growth at 500 | RSS growth at 1000 | Line at 500 | Per server |
| --- | --- | --- | --- | --- | --- | --- |
| direct, idle | hyper-idle-keepalive | 11232 kB | 29936 kB | 50372 kB | 28628 kB | 43.5 kB |
| direct, idle | hyper-idle | 11244 kB | 29932 kB | 50160 kB | 28540 kB | 43.2 kB |
| held, idle | async-host | 34762 kB | 147124 kB | 291442 kB | 148842 kB | 285.2 kB |
| held, idle | falcon-h2 | 36400 kB | 159298 kB | 309904 kB | 157957 kB | 303.9 kB |

RSS growth is a run's median RSS in the window above its RSS before the fleet connected, as the median across rounds. Per server is the growth from 100 to 1000 servers divided by 900, in the whole Ruby process.

### Go references

Each reference shows what loopback, this machine and the harness allowed for one wire topology with the Go peer on both sides. It says nothing about which side set a Ruby run's pace and suppresses no comparison.

(none)

### Attribution (declared pairs only)

(none)

Host groups attribute on server CPU per 1,000 calls (CPU s/1000 calls); their other metrics are exploratory. HTTP/1.1 against HTTP/2 is a whole-pairing comparison, never attributed to a narrower component.

### Connection evidence

| Group | Entry | Evidence | Status | Connections accepted | Opened in window | Calls never on the wire |
| --- | --- | --- | --- | --- | --- | --- |
| fleet-call-n100 | hyper-warm-t32 | exactly-once | {"passed" => 3} | [100, 100, 100] | [0, 0, 0] | 0 |
| fleet-call-n100 | hyper-cold-t32 | exactly-once | {"passed" => 3} | [34800, 35400, 35100] | [26816, 27285, 27446] | 0 |
| fleet-call-n100 | hyper-warm-t64 | exactly-once | {"passed" => 3} | [100, 100, 100] | [0, 0, 0] | 0 |
| fleet-call-n100 | hyper-per-call-t64 | exactly-once | {"passed" => 3} | [34900, 34700, 34600] | [26865, 26703, 26499] | 0 |
| fleet-call-n100 | hyper-per-call-t32 | exactly-once | {"passed" => 3} | [34700, 35400, 35100] | [26367, 27142, 26900] | 0 |
| fleet-call-n100 | hyper-cold-t8 | exactly-once | {"passed" => 3} | [30000, 31000, 29800] | [23192, 24070, 23009] | 0 |
| fleet-call-n100 | hyper-cold-t64 | exactly-once | {"passed" => 3} | [37000, 36500, 36600] | [28740, 28009, 28200] | 0 |
| fleet-call-n100 | hyper-per-call-t8 | exactly-once | {"passed" => 3} | [32100, 31800, 30700] | [24722, 24301, 23627] | 0 |
| fleet-call-n100 | hyper-warm-t8 | exactly-once | {"passed" => 3} | [100, 100, 100] | [0, 0, 0] | 0 |
| fleet-call-n500 | hyper-per-call-t8 | exactly-once | {"passed" => 3} | [31500, 32000, 31000] | [23774, 24017, 23393] | 0 |
| fleet-call-n500 | hyper-cold-t8 | exactly-once | {"passed" => 3} | [30500, 31500, 31000] | [23438, 24099, 24124] | 0 |
| fleet-call-n500 | hyper-warm-t32 | exactly-once | {"passed" => 3} | [500, 500, 500] | [0, 0, 0] | 0 |
| fleet-call-n500 | hyper-per-call-t64 | exactly-once | {"passed" => 3} | [36500, 37000, 36000] | [27467, 27866, 27125] | 0 |
| fleet-call-n500 | hyper-warm-t64 | exactly-once | {"passed" => 3} | [500, 500, 500] | [0, 0, 0] | 0 |
| fleet-call-n500 | hyper-cold-t32 | exactly-once | {"passed" => 3} | [35500, 35000, 34500] | [27368, 27085, 26761] | 0 |
| fleet-call-n500 | hyper-per-call-t32 | exactly-once | {"passed" => 3} | [37000, 36500, 35500] | [27579, 27203, 26909] | 0 |
| fleet-call-n500 | hyper-cold-t64 | exactly-once | {"passed" => 3} | [37000, 36500, 36000] | [28107, 27895, 27882] | 0 |
| fleet-call-n500 | hyper-warm-t8 | exactly-once | {"passed" => 3} | [500, 500, 500] | [0, 0, 0] | 0 |
| fleet-call-n1000 | hyper-cold-t8 | exactly-once | {"passed" => 5} | [32000, 32000, 31000, 30000, 31000] | [24304, 24412, 24062, 23112, 23389] | 0 |
| fleet-call-n1000 | hyper-cold-t32 | exactly-once | {"passed" => 5} | [36000, 36000, 36000, 35000, 34000] | [27705, 27548, 27151, 26497, 26481] | 0 |
| fleet-call-n1000 | hyper-warm-t32 | exactly-once | {"passed" => 5} | [1000, 1000, 1000, 1000, 1000] | [0, 0, 0, 0, 0] | 0 |
| fleet-call-n1000 | hyper-per-call-t32 | exactly-once | {"passed" => 5} | [37000, 37000, 37000, 36000, 34000] | [27189, 27110, 26897, 26559, 24875] | 0 |
| fleet-call-n1000 | hyper-cold-t64 | exactly-once | {"passed" => 5} | [37000, 36000, 36000, 36000, 36000] | [28116, 27872, 27644, 27640, 27156] | 0 |
| fleet-call-n1000 | hyper-warm-t8 | exactly-once | {"passed" => 5} | [1000, 1000, 1000, 1000, 1000] | [0, 0, 0, 0, 0] | 0 |
| fleet-call-n1000 | hyper-warm-t64 | exactly-once | {"passed" => 5} | [1000, 1000, 1000, 1000, 1000] | [0, 0, 0, 0, 0] | 0 |
| fleet-call-n1000 | hyper-per-call-t64 | exactly-once | {"passed" => 5} | [37000, 37000, 37000, 37000, 36000] | [27606, 27686, 27413, 27485, 26788] | 0 |
| fleet-call-n1000 | hyper-per-call-t8 | exactly-once | {"passed" => 5} | [33000, 32000, 33000, 29000, 32000] | [24227, 23787, 24234, 20943, 23632] | 0 |
| fleet-refused-n100 | hyper-warm-t32 | exactly-once | {"passed" => 3} | [95, 95, 95] | [0, 0, 0] | 9470 |
| fleet-refused-n500 | hyper-warm-t32 | exactly-once | {"passed" => 3} | [475, 475, 475] | [0, 0, 0] | 9850 |
| fleet-refused-n1000 | hyper-warm-t32 | exactly-once | {"passed" => 3} | [950, 950, 950] | [0, 0, 0] | 9800 |
| fleet-refused-n1000 | hyper-per-call-t32 | exactly-once | {"passed" => 3} | [26600, 26600, 27550] | [25423, 25062, 25929] | 4100 |
| fleet-silent-n100 | hyper-warm-t32 | exactly-once | {"passed" => 3} | [95, 95, 95] | [0, 0, 0] | 300 |
| fleet-silent-n500 | hyper-warm-t32 | exactly-once | {"passed" => 3} | [475, 475, 475] | [0, 0, 0] | 1500 |
| fleet-silent-n1000 | hyper-warm-t32 | exactly-once | {"passed" => 5} | [950, 950, 950, 950, 950] | [0, 0, 0, 0, 0] | 2500 |
| fleet-silent-n1000 | hyper-per-call-t32 | exactly-once | {"passed" => 5} | [10450, 10450, 10450, 10450, 10450] | [9158, 9158, 9158, 9158, 9158] | 2500 |
| fleet-silent-n1000 | hyper-warm-t8 | exactly-once | {"passed" => 5} | [950, 950, 950, 950, 950] | [0, 0, 0, 0, 0] | 750 |
| fleet-silent-n1000 | hyper-warm-t64 | exactly-once | {"passed" => 5} | [950, 950, 950, 950, 950] | [0, 0, 0, 0, 0] | 4500 |
| fleet-idle-n100 | hyper-idle-keepalive | exactly-once | {"passed" => 3} | [100, 100, 100] | [0, 0, 0] | 0 |
| fleet-idle-n100 | hyper-idle | exactly-once | {"passed" => 3} | [100, 100, 100] | [0, 0, 0] | 0 |
| fleet-idle-n500 | hyper-idle | exactly-once | {"passed" => 3} | [500, 500, 500] | [0, 0, 0] | 0 |
| fleet-idle-n500 | hyper-idle-keepalive | exactly-once | {"passed" => 3} | [500, 500, 500] | [0, 0, 0] | 0 |
| fleet-idle-n1000 | hyper-idle | exactly-once | {"passed" => 3} | [1000, 1000, 1000] | [0, 0, 0] | 0 |
| fleet-idle-n1000 | hyper-idle-keepalive | exactly-once | {"passed" => 3} | [1000, 1000, 1000] | [0, 0, 0] | 0 |
| push-broadcast-n100 | falcon-h2 | exactly-once | {"passed" => 3} | [100, 100, 100] | [0, 0, 0] | 0 |
| push-broadcast-n100 | async-host | exactly-once | {"passed" => 3} | [100, 100, 100] | [0, 0, 0] | 0 |
| push-broadcast-n500 | async-host | exactly-once | {"passed" => 3} | [500, 500, 500] | [0, 0, 0] | 0 |
| push-broadcast-n500 | falcon-h2 | exactly-once | {"passed" => 3} | [500, 500, 500] | [0, 0, 0] | 0 |
| push-broadcast-n1000 | async-host | exactly-once | {"passed" => 5} | [1000, 1000, 1000, 1000, 1000] | [0, 0, 0, 0, 0] | 0 |
| push-broadcast-n1000 | falcon-h2 | exactly-once | {"passed" => 5} | [1000, 1000, 1000, 1000, 1000] | [0, 0, 0, 0, 0] | 0 |
| push-one-n100 | async-host | exactly-once | {"passed" => 3} | [100, 100, 100] | [0, 0, 0] | 0 |
| push-one-n100 | falcon-h2 | exactly-once | {"passed" => 3} | [100, 100, 100] | [0, 0, 0] | 0 |
| push-one-n500 | falcon-h2 | exactly-once | {"passed" => 3} | [500, 500, 500] | [0, 0, 0] | 0 |
| push-one-n500 | async-host | exactly-once | {"passed" => 3} | [500, 500, 500] | [0, 0, 0] | 0 |
| push-one-n1000 | async-host | exactly-once | {"passed" => 3} | [1000, 1000, 1000] | [0, 0, 0] | 0 |
| push-one-n1000 | falcon-h2 | exactly-once | {"passed" => 3} | [1000, 1000, 1000] | [0, 0, 0] | 0 |
| push-idle-n100 | async-host | exactly-once | {"passed" => 3} | [100, 100, 100] | [0, 0, 0] | 0 |
| push-idle-n100 | falcon-h2 | exactly-once | {"passed" => 3} | [100, 100, 100] | [0, 0, 0] | 0 |
| push-idle-n500 | falcon-h2 | exactly-once | {"passed" => 3} | [500, 500, 500] | [0, 0, 0] | 0 |
| push-idle-n500 | async-host | exactly-once | {"passed" => 3} | [500, 500, 500] | [0, 0, 0] | 0 |
| push-idle-n1000 | async-host | exactly-once | {"passed" => 3} | [1000, 1000, 1000] | [0, 0, 0] | 0 |
| push-idle-n1000 | falcon-h2 | exactly-once | {"passed" => 3} | [1000, 1000, 1000] | [0, 0, 0] | 0 |
| push-reconnect-n100 | async-host | exactly-once | {"passed" => 3} | [9000, 8900, 8900] | [7700, 7700, 7700] | 0 |
| push-reconnect-n100 | falcon-h2 | exactly-once | {"passed" => 3} | [8700, 8200, 8100] | [7500, 7100, 6900] | 0 |
| push-reconnect-n500 | async-host | exactly-once | {"passed" => 3} | [8000, 8500, 8000] | [6500, 6559, 6500] | 0 |
| push-reconnect-n500 | falcon-h2 | exactly-once | {"passed" => 3} | [7000, 7000, 6500] | [5500, 5500, 5000] | 0 |
| push-reconnect-n1000 | async-host | exactly-once | {"passed" => 5} | [8000, 9000, 8000, 8000, 8000] | [6000, 7000, 6000, 6000, 6000] | 0 |
| push-reconnect-n1000 | falcon-h2 | exactly-once | {"passed" => 5} | [6000, 6000, 6000, 6000, 6000] | [4000, 4000, 4000, 4000, 4000] | 0 |

Server-side evidence cannot detect a swap between two overlapping per-call calls, since a Ruby client cannot report its local port (contract R1).

Driver-side evidence (the Falcon and host groups) builds connections from the Go driver's dials, each per-call dial naming its call; host groups also check the host's lifetime request total against the driver's on-wire calls. It never reads the host's accepts (contract R5).

Exactly-once evidence (the fleet groups) compares both sides' records with the calls, pushes and streams the run's parameters imply, and with the connections each must use (D10).

### Resource intervals

| Group | Role | Sides | Largest start skew | Largest end skew | Widest read |
| --- | --- | --- | --- | --- | --- |
| fleet-call-n100 | client | 27 | 19.241 ms | 18.091 ms | 0.249 ms |
| fleet-call-n100 | server | 27 | 2.632 ms | 2.631 ms | 0.012 ms |
| fleet-call-n500 | client | 27 | 22.002 ms | 20.505 ms | 0.211 ms |
| fleet-call-n500 | server | 27 | 3.994 ms | 1.886 ms | 7.983 ms |
| fleet-call-n1000 | client | 45 | 21.691 ms | 20.608 ms | 0.084 ms |
| fleet-call-n1000 | server | 45 | 2.492 ms | 2.064 ms | 2.250 ms |
| fleet-refused-n100 | client | 3 | 0.386 ms | 3.259 ms | 0.153 ms |
| fleet-refused-n100 | server | 3 | 1.068 ms | 0.784 ms | 0.005 ms |
| fleet-refused-n500 | client | 3 | 0.364 ms | 4.618 ms | 0.100 ms |
| fleet-refused-n500 | server | 3 | 0.984 ms | 0.020 ms | 0.004 ms |
| fleet-refused-n1000 | client | 6 | 0.435 ms | 7.252 ms | 0.104 ms |
| fleet-refused-n1000 | server | 6 | 4.292 ms | 2.405 ms | 0.005 ms |
| fleet-silent-n100 | client | 3 | 0.355 ms | 0.121 ms | 0.184 ms |
| fleet-silent-n100 | server | 3 | 1.223 ms | 3.842 ms | 0.005 ms |
| fleet-silent-n500 | client | 3 | 0.344 ms | 0.132 ms | 0.108 ms |
| fleet-silent-n500 | server | 3 | 0.982 ms | 0.654 ms | 0.017 ms |
| fleet-silent-n1000 | client | 20 | 9.823 ms | 0.134 ms | 0.130 ms |
| fleet-silent-n1000 | server | 20 | 2.168 ms | 3.152 ms | 0.011 ms |
| fleet-idle-n100 | client | 6 | 0.192 ms | 0.140 ms | 0.135 ms |
| fleet-idle-n100 | server | 6 | 19.247 ms | 4.164 ms | 0.010 ms |
| fleet-idle-n500 | client | 6 | 0.177 ms | 0.130 ms | 0.109 ms |
| fleet-idle-n500 | server | 6 | 19.002 ms | 4.785 ms | 0.010 ms |
| fleet-idle-n1000 | client | 6 | 0.195 ms | 0.123 ms | 0.135 ms |
| fleet-idle-n1000 | server | 6 | 18.788 ms | 4.844 ms | 0.022 ms |
| push-broadcast-n100 | client | 6 | 2.284 ms | 1.875 ms | 0.008 ms |
| push-broadcast-n100 | server | 6 | 0.218 ms | 0.120 ms | 0.159 ms |
| push-broadcast-n500 | client | 6 | 1.844 ms | 1.547 ms | 0.005 ms |
| push-broadcast-n500 | server | 6 | 0.190 ms | 0.121 ms | 0.149 ms |
| push-broadcast-n1000 | client | 10 | 1.374 ms | 1.566 ms | 0.005 ms |
| push-broadcast-n1000 | server | 10 | 0.215 ms | 0.151 ms | 0.169 ms |
| push-one-n100 | client | 6 | 0.652 ms | 0.928 ms | 0.004 ms |
| push-one-n100 | server | 6 | 0.145 ms | 0.106 ms | 0.085 ms |
| push-one-n500 | client | 6 | 0.774 ms | 0.723 ms | 0.016 ms |
| push-one-n500 | server | 6 | 0.163 ms | 0.104 ms | 0.096 ms |
| push-one-n1000 | client | 6 | 0.939 ms | 0.972 ms | 0.003 ms |
| push-one-n1000 | server | 6 | 0.148 ms | 0.129 ms | 0.107 ms |
| push-idle-n100 | client | 6 | 18.968 ms | 2.153 ms | 0.005 ms |
| push-idle-n100 | server | 6 | 0.203 ms | 0.137 ms | 0.170 ms |
| push-idle-n500 | client | 6 | 18.100 ms | 4.351 ms | 0.005 ms |
| push-idle-n500 | server | 6 | 0.198 ms | 0.762 ms | 1.319 ms |
| push-idle-n1000 | client | 6 | 19.275 ms | 4.345 ms | 0.006 ms |
| push-idle-n1000 | server | 6 | 0.200 ms | 0.128 ms | 0.142 ms |
| push-reconnect-n100 | client | 6 | 0.546 ms | 0.622 ms | 0.004 ms |
| push-reconnect-n100 | server | 6 | 101.261 ms | 100.874 ms | 0.100 ms |
| push-reconnect-n500 | client | 6 | 0.477 ms | 0.679 ms | 0.003 ms |
| push-reconnect-n500 | server | 6 | 121.271 ms | 131.136 ms | 18.759 ms |
| push-reconnect-n1000 | client | 10 | 2.091 ms | 0.998 ms | 0.005 ms |
| push-reconnect-n1000 | server | 10 | 204.379 ms | 135.633 ms | 0.091 ms |

Each side reads its CPU clock, GC counters and own counters at both window marks in one bracket and places them at the bracket's midpoint; skew is that point minus the nominal boundary.

### Failures

None.

## Ruby 4.0.9

### Primary comparisons on Ruby 4.0.9

5 primary comparison(s) on this Ruby. A difference is reported only when the two variants' ranges across rounds do not overlap. Range overlap is a descriptive rule, not a significance test. No comparison claims anything below 3 rounds, and a primary comparison below 5 rounds is exploratory, with no finding.

| Group | Metric | A | B | Verdict |
| --- | --- | --- | --- | --- |
| fleet-call-n1000 | broadcast completion time | hyper-warm-t32 144.0 ms [137.6-145.7] (n=5) | hyper-per-call-t32 375.4 ms [371.0-389.5] (n=5) | ranges do not overlap: hyper-warm-t32 lower by 61.6% (medians) |
| fleet-call-n1000 | broadcast completion time | hyper-warm-t8 150.8 ms [146.6-151.8] (n=5) | hyper-warm-t64 148.0 ms [142.8-152.7] (n=5) | within the observed spread |
| fleet-silent-n1000 | broadcast completion time | hyper-warm-t8 7057.0 ms [7055.2-7057.9] (n=5) | hyper-warm-t64 1148.4 ms [1144.7-1154.6] (n=5) | ranges do not overlap: hyper-warm-t64 lower by 83.7% (medians) |
| push-broadcast-n1000 | broadcast completion time | async-host 119.8 ms [118.5-124.6] (n=5) | falcon-h2 122.5 ms [120.7-124.9] (n=5) | within the observed spread |
| push-reconnect-n1000 | time until every client is back | async-host 3078.6 ms [2954.9-3139.4] (n=5) | falcon-h2 4474.3 ms [4267.8-4674.1] (n=5) | ranges do not overlap: async-host lower by 31.2% (medians) |

### Results

Medians across rounds with [minimum-maximum]. p99 needs at least 1000 calls in a run and p99.9 at least 10000; max is each run's slowest call. CPU-contention groups show p50 only and no maximum, CPU, GC or allocation figures. Throughput and latency count the nominal window; CPU, GC and allocations per call count each side's resource interval (see Resource intervals).

#### fleet-call-n100 (passed, 3 round(s))

100 servers; warm-up 3.0 s, window 10.0 s.

| Entry | Passed | Broadcasts in window | Completion | Slowest broadcast | Last healthy server | Call p50 | Call p99 | Call max | Outcomes (healthy; faulty) | Ruby CPU (of one core) | Go peer CPU (of one core) | Ruby open files | Ruby peak sampled RSS |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| hyper-warm-t32 | 3/3 | 692 [689-715] (n=3) | 14.1 ms [13.6-14.2] (n=3) | 27.1 ms [20.8-27.8] (n=3) | 12.4 ms [12.0-12.5] (n=3) | 3.82 ms [3.72-3.85] (n=3) | 6.29 ms [6.29-6.75] (n=3) | 12.89 ms [10.90-20.00] (n=3) | completed 209600; none | 160.9% [160.5-162.2] (n=3) | 100.5% [99.9-101.7] (n=3) | 109 [109-109] (n=3) | 60016 kB [59812-60084] (n=3) |
| hyper-cold-t32 | 3/3 | 269 [267-272] (n=3) | 32.4 ms [32.1-32.4] (n=3) | 55.9 ms [50.1-57.7] (n=3) | 32.0 ms [31.7-32.1] (n=3) | 9.04 ms [8.91-9.11] (n=3) | 19.01 ms [18.35-19.27] (n=3) | 36.81 ms [29.77-43.05] (n=3) | completed 80800; none | 170.2% [169.8-171.1] (n=3) | 156.6% [155.5-157.9] (n=3) | 104 [88-109] (n=3) | 59812 kB [59508-60532] (n=3) |
| hyper-warm-t64 | 3/3 | 657 [652-667] (n=3) | 14.9 ms [14.8-15.0] (n=3) | 21.2 ms [21.2-33.3] (n=3) | 11.3 ms [11.2-11.4] (n=3) | 6.62 ms [6.55-6.68] (n=3) | 10.29 ms [9.96-10.42] (n=3) | 14.43 ms [14.10-25.75] (n=3) | completed 197600; none | 154.5% [154.1-155.2] (n=3) | 90.2% [89.2-90.3] (n=3) | 109 [109-109] (n=3) | 62036 kB [62000-62132] (n=3) |
| hyper-per-call-t64 | 3/3 | 265 [263-267] (n=3) | 37.2 ms [37.1-37.5] (n=3) | 62.1 ms [50.8-66.7] (n=3) | 35.4 ms [35.4-35.8] (n=3) | 18.35 ms [18.22-18.61] (n=3) | 27.79 ms [27.66-28.44] (n=3) | 44.70 ms [34.96-56.16] (n=3) | completed 79500; none | 180.2% [179.3-180.4] (n=3) | 152.0% [152.0-153.2] (n=3) | 53 [37-70] (n=3) | 60496 kB [60388-60556] (n=3) |
| hyper-per-call-t32 | 3/3 | 264 [264-268] (n=3) | 37.3 ms [36.7-37.4] (n=3) | 57.5 ms [53.0-71.2] (n=3) | 36.9 ms [36.1-36.9] (n=3) | 10.42 ms [10.22-10.49] (n=3) | 18.48 ms [17.96-19.01] (n=3) | 36.83 ms [31.47-43.00] (n=3) | completed 79600; none | 180.1% [179.0-180.3] (n=3) | 153.2% [153.0-153.8] (n=3) | 41 [38-41] (n=3) | 54280 kB [54224-54280] (n=3) |
| hyper-cold-t8 | 3/3 | 239 [237-241] (n=3) | 37.5 ms [37.2-37.5] (n=3) | 58.9 ms [48.0-60.1] (n=3) | 37.3 ms [37.0-37.4] (n=3) | 2.74 ms [2.74-2.77] (n=3) | 6.19 ms [6.13-6.29] (n=3) | 15.41 ms [11.53-19.67] (n=3) | completed 71700; none | 157.7% [155.2-158.2] (n=3) | 149.2% [146.7-149.5] (n=3) | 103 [101-109] (n=3) | 55772 kB [55484-55844] (n=3) |
| hyper-cold-t64 | 3/3 | 280 [272-282] (n=3) | 30.9 ms [30.6-31.5] (n=3) | 47.6 ms [42.7-66.6] (n=3) | 30.2 ms [30.0-30.7] (n=3) | 15.27 ms [15.20-15.66] (n=3) | 31.20 ms [28.44-32.51] (n=3) | 46.00 ms [35.94-47.57] (n=3) | completed 83400; none | 175.3% [173.2-176.5] (n=3) | 158.4% [155.5-160.5] (n=3) | 109 [109-109] (n=3) | 63124 kB [62676-63192] (n=3) |
| hyper-per-call-t8 | 3/3 | 241 [226-244] (n=3) | 40.8 ms [40.6-43.0] (n=3) | 65.9 ms [62.0-131.8] (n=3) | 40.6 ms [40.4-42.8] (n=3) | 3.05 ms [3.01-3.16] (n=3) | 6.32 ms [6.23-7.47] (n=3) | 20.59 ms [15.67-67.55] (n=3) | completed 71100; none | 162.8% [155.0-164.0] (n=3) | 149.0% [136.2-150.1] (n=3) | 17 [17-18] (n=3) | 48884 kB [48880-48944] (n=3) |
| hyper-warm-t8 | 3/3 | 674 [669-682] (n=3) | 14.4 ms [14.3-14.7] (n=3) | 26.1 ms [24.1-27.2] (n=3) | 14.1 ms [14.0-14.3] (n=3) | 1.08 ms [1.06-1.09] (n=3) | 2.18 ms [2.15-2.18] (n=3) | 6.53 ms [6.19-7.42] (n=3) | completed 202500; none | 160.4% [160.1-160.6] (n=3) | 105.1% [104.5-105.8] (n=3) | 109 [109-109] (n=3) | 58176 kB [57836-58404] (n=3) |

Order by round: 1: hyper-warm-t32, hyper-cold-t32, hyper-warm-t64, hyper-per-call-t64, hyper-per-call-t32, hyper-cold-t8, hyper-cold-t64, hyper-per-call-t8, hyper-warm-t8; 2: hyper-per-call-t8, hyper-warm-t64, hyper-warm-t8, hyper-cold-t32, hyper-cold-t8, hyper-per-call-t64, hyper-per-call-t32, hyper-cold-t64, hyper-warm-t32; 3: hyper-cold-t32, hyper-per-call-t32, hyper-cold-t8, hyper-cold-t64, hyper-warm-t32, hyper-per-call-t8, hyper-warm-t8, hyper-warm-t64, hyper-per-call-t64

#### fleet-call-n500 (passed, 3 round(s))

500 servers; warm-up 3.0 s, window 10.0 s.

| Entry | Passed | Broadcasts in window | Completion | Slowest broadcast | Last healthy server | Call p50 | Call p99 | Call max | Outcomes (healthy; faulty) | Ruby CPU (of one core) | Go peer CPU (of one core) | Ruby open files | Ruby peak sampled RSS |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| hyper-per-call-t8 | 3/3 | 46 [45-47] (n=3) | 214.4 ms [211.2-219.9] (n=3) | 253.1 ms [234.5-278.8] (n=3) | 214.3 ms [211.1-219.7] (n=3) | 3.19 ms [3.18-3.28] (n=3) | 7.14 ms [6.98-7.67] (n=3) | 18.06 ms [14.82-18.50] (n=3) | completed 69000; none | 160.4% [156.3-161.4] (n=3) | 144.9% [138.0-145.2] (n=3) | 18 [18-19] (n=3) | 48580 kB [48528-48800] (n=3) |
| hyper-cold-t8 | 3/3 | 46 [45-47] (n=3) | 195.8 ms [191.6-203.4] (n=3) | 281.9 ms [255.2-307.6] (n=3) | 195.7 ms [191.2-203.3] (n=3) | 2.93 ms [2.85-2.98] (n=3) | 7.31 ms [7.24-7.54] (n=3) | 51.60 ms [28.79-70.76] (n=3) | completed 69000; none | 154.9% [152.6-155.4] (n=3) | 147.1% [143.8-148.3] (n=3) | 461 [442-506] (n=3) | 82320 kB [82080-83944] (n=3) |
| hyper-warm-t32 | 3/3 | 141 [139-143] (n=3) | 70.8 ms [69.7-71.3] (n=3) | 89.6 ms [87.4-92.5] (n=3) | 69.1 ms [68.1-69.4] (n=3) | 4.29 ms [4.23-4.36] (n=3) | 6.88 ms [6.78-7.01] (n=3) | 13.97 ms [12.31-19.05] (n=3) | completed 211500; none | 166.9% [166.5-167.5] (n=3) | 110.8% [110.4-111.2] (n=3) | 509 [509-509] (n=3) | 93036 kB [92832-93420] (n=3) |
| hyper-per-call-t64 | 3/3 | 54 [53-54] (n=3) | 186.9 ms [182.7-188.6] (n=3) | 210.0 ms [197.9-212.0] (n=3) | 185.5 ms [180.7-187.2] (n=3) | 22.94 ms [22.54-23.07] (n=3) | 34.34 ms [34.08-34.60] (n=3) | 52.17 ms [47.12-56.28] (n=3) | completed 80500; none | 185.6% [184.9-185.9] (n=3) | 158.3% [158.2-159.6] (n=3) | 42 [32-52] (n=3) | 61044 kB [60436-61164] (n=3) |
| hyper-warm-t64 | 3/3 | 128 [123-135] (n=3) | 75.6 ms [72.7-79.6] (n=3) | 188.4 ms [103.5-197.3] (n=3) | 72.0 ms [68.7-75.4] (n=3) | 9.18 ms [8.78-9.44] (n=3) | 14.94 ms [13.70-17.83] (n=3) | 106.39 ms [53.77-152.63] (n=3) | completed 193000; none | 160.8% [159.5-163.5] (n=3) | 104.1% [100.0-105.8] (n=3) | 509 [509-509] (n=3) | 95268 kB [94924-96056] (n=3) |
| hyper-cold-t32 | 3/3 | 53 [51-54] (n=3) | 169.5 ms [167.0-172.7] (n=3) | 203.7 ms [197.5-225.8] (n=3) | 169.2 ms [166.7-172.6] (n=3) | 9.96 ms [9.83-10.16] (n=3) | 22.28 ms [21.76-22.28] (n=3) | 46.37 ms [44.08-48.58] (n=3) | completed 79000; none | 172.4% [171.8-173.0] (n=3) | 163.5% [161.6-164.3] (n=3) | 509 [436-509] (n=3) | 89600 kB [88396-89980] (n=3) |
| hyper-per-call-t32 | 3/3 | 53 [52-53] (n=3) | 185.1 ms [184.9-189.7] (n=3) | 235.6 ms [222.3-240.0] (n=3) | 184.7 ms [184.3-189.3] (n=3) | 11.40 ms [11.34-11.53] (n=3) | 20.97 ms [20.84-22.02] (n=3) | 48.37 ms [33.85-57.58] (n=3) | completed 79000; none | 180.9% [179.6-181.2] (n=3) | 156.3% [156.0-157.0] (n=3) | 42 [36-43] (n=3) | 54296 kB [54252-54316] (n=3) |
| hyper-cold-t64 | 3/3 | 54 [54-54] (n=3) | 165.3 ms [163.8-165.6] (n=3) | 192.6 ms [192.5-218.1] (n=3) | 164.5 ms [163.2-165.1] (n=3) | 19.53 ms [19.27-19.66] (n=3) | 39.32 ms [38.27-40.37] (n=3) | 66.90 ms [50.91-69.09] (n=3) | completed 81000; none | 178.0% [177.4-178.0] (n=3) | 167.5% [166.8-169.2] (n=3) | 478 [468-509] (n=3) | 93764 kB [93744-94108] (n=3) |
| hyper-warm-t8 | 3/3 | 131 [130-133] (n=3) | 74.3 ms [74.2-74.8] (n=3) | 172.8 ms [95.8-175.5] (n=3) | 74.0 ms [73.9-74.5] (n=3) | 1.14 ms [1.13-1.15] (n=3) | 2.41 ms [2.29-2.42] (n=3) | 44.41 ms [8.18-45.50] (n=3) | completed 197000; none | 160.8% [158.9-162.7] (n=3) | 107.3% [104.4-107.8] (n=3) | 509 [509-509] (n=3) | 91032 kB [90512-91140] (n=3) |

Order by round: 1: hyper-per-call-t8, hyper-cold-t8, hyper-warm-t32, hyper-per-call-t64, hyper-warm-t64, hyper-cold-t32, hyper-per-call-t32, hyper-cold-t64, hyper-warm-t8; 2: hyper-cold-t32, hyper-warm-t32, hyper-per-call-t64, hyper-cold-t8, hyper-cold-t64, hyper-per-call-t32, hyper-per-call-t8, hyper-warm-t8, hyper-warm-t64; 3: hyper-warm-t64, hyper-per-call-t32, hyper-per-call-t8, hyper-cold-t32, hyper-per-call-t64, hyper-cold-t64, hyper-warm-t8, hyper-cold-t8, hyper-warm-t32

#### fleet-call-n1000 (passed, 5 round(s))

1000 servers; warm-up 3.0 s, window 10.0 s.

| Entry | Passed | Broadcasts in window | Completion | Slowest broadcast | Last healthy server | Call p50 | Call p99 | Call max | Outcomes (healthy; faulty) | Ruby CPU (of one core) | Go peer CPU (of one core) | Ruby open files | Ruby peak sampled RSS |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| hyper-cold-t8 | 5/5 | 24 [24-25] (n=5) | 384.7 ms [376.2-387.0] (n=5) | 417.6 ms [402.9-503.1] (n=5) | 384.5 ms [376.0-386.9] (n=5) | 2.85 ms [2.80-2.85] (n=5) | 6.55 ms [6.52-6.75] (n=5) | 16.65 ms [11.63-80.74] (n=5) | completed 121000; none | 159.2% [156.0-160.4] (n=5) | 152.3% [150.9-154.9] (n=5) | 979 [942-996] (n=5) | 117608 kB [117336-120236] (n=5) |
| hyper-cold-t32 | 5/5 | 27 [26-28] (n=5) | 334.6 ms [323.3-343.2] (n=5) | 361.6 ms [359.3-396.7] (n=5) | 334.3 ms [322.9-342.6] (n=5) | 9.90 ms [9.57-10.09] (n=5) | 21.23 ms [20.58-22.54] (n=5) | 33.41 ms [28.56-50.18] (n=5) | completed 135000; none | 174.4% [173.7-174.6] (n=5) | 166.2% [164.7-167.9] (n=5) | 956 [932-993] (n=5) | 125652 kB [125408-127432] (n=5) |
| hyper-warm-t32 | 5/5 | 68 [68-72] (n=5) | 144.0 ms [137.6-145.7] (n=5) | 174.6 ms [158.5-280.7] (n=5) | 142.0 ms [135.9-143.9] (n=5) | 4.39 ms [4.19-4.42] (n=5) | 7.93 ms [7.34-9.04] (n=5) | 17.98 ms [14.47-39.05] (n=5) | completed 345000; none | 165.8% [163.1-167.4] (n=5) | 109.7% [108.6-111.8] (n=5) | 1009 [1009-1009] (n=5) | 134632 kB [134028-135184] (n=5) |
| hyper-per-call-t32 | 5/5 | 26 [26-26] (n=5) | 375.4 ms [371.0-389.5] (n=5) | 405.5 ms [390.2-479.7] (n=5) | 374.9 ms [370.7-389.3] (n=5) | 11.53 ms [11.40-11.86] (n=5) | 21.10 ms [20.19-23.33] (n=5) | 37.69 ms [32.06-50.50] (n=5) | completed 130000; none | 180.4% [177.7-181.7] (n=5) | 158.1% [156.1-158.6] (n=5) | 41 [41-41] (n=5) | 54836 kB [54264-55260] (n=5) |
| hyper-cold-t64 | 5/5 | 27 [27-28] (n=5) | 331.7 ms [317.3-334.5] (n=5) | 354.0 ms [345.0-441.1] (n=5) | 331.5 ms [316.8-333.5] (n=5) | 19.66 ms [18.87-19.66] (n=5) | 40.63 ms [38.54-42.47] (n=5) | 55.85 ms [50.33-125.97] (n=5) | completed 137000; none | 176.5% [174.3-179.2] (n=5) | 168.5% [166.2-170.9] (n=5) | 995 [883-1009] (n=5) | 131908 kB [129388-132416] (n=5) |
| hyper-warm-t8 | 5/5 | 66 [61-68] (n=5) | 150.8 ms [146.6-151.8] (n=5) | 194.5 ms [172.2-310.2] (n=5) | 150.5 ms [146.3-151.4] (n=5) | 1.13 ms [1.11-1.16] (n=5) | 2.62 ms [2.38-3.49] (n=5) | 13.32 ms [7.70-98.25] (n=5) | completed 326000; none | 159.4% [149.6-162.8] (n=5) | 105.9% [100.5-109.1] (n=5) | 1009 [1009-1009] (n=5) | 131972 kB [131260-132592] (n=5) |
| hyper-warm-t64 | 5/5 | 67 [65-69] (n=5) | 148.0 ms [142.8-152.7] (n=5) | 173.1 ms [166.7-217.9] (n=5) | 144.1 ms [139.7-148.6] (n=5) | 9.11 ms [8.78-9.31] (n=5) | 15.40 ms [13.63-17.30] (n=5) | 29.46 ms [20.99-43.18] (n=5) | completed 335000; none | 164.0% [160.3-165.1] (n=5) | 108.8% [103.1-109.7] (n=5) | 1009 [1009-1009] (n=5) | 137032 kB [136280-137536] (n=5) |
| hyper-per-call-t64 | 5/5 | 27 [25-27] (n=5) | 366.6 ms [365.8-370.3] (n=5) | 412.6 ms [386.2-591.8] (n=5) | 365.1 ms [364.1-368.4] (n=5) | 22.94 ms [22.68-23.33] (n=5) | 37.22 ms [34.60-43.52] (n=5) | 62.28 ms [51.93-120.98] (n=5) | completed 133000; none | 184.7% [180.2-185.9] (n=5) | 158.8% [155.4-160.3] (n=5) | 66 [48-74] (n=5) | 61656 kB [61108-61892] (n=5) |
| hyper-per-call-t8 | 5/5 | 23 [22-24] (n=5) | 430.5 ms [422.6-432.5] (n=5) | 507.5 ms [454.7-653.8] (n=5) | 430.3 ms [422.5-432.3] (n=5) | 3.24 ms [3.16-3.26] (n=5) | 7.57 ms [7.18-7.73] (n=5) | 36.85 ms [17.64-93.47] (n=5) | completed 114000; none | 158.2% [155.7-159.6] (n=5) | 143.9% [140.3-145.0] (n=5) | 17 [17-18] (n=5) | 48916 kB [48500-49588] (n=5) |

Order by round: 1: hyper-cold-t8, hyper-cold-t32, hyper-warm-t32, hyper-per-call-t32, hyper-cold-t64, hyper-warm-t8, hyper-warm-t64, hyper-per-call-t64, hyper-per-call-t8; 2: hyper-cold-t64, hyper-per-call-t64, hyper-cold-t32, hyper-cold-t8, hyper-warm-t64, hyper-per-call-t32, hyper-warm-t32, hyper-per-call-t8, hyper-warm-t8; 3: hyper-per-call-t64, hyper-cold-t8, hyper-per-call-t32, hyper-cold-t32, hyper-per-call-t8, hyper-warm-t32, hyper-warm-t8, hyper-cold-t64, hyper-warm-t64; 4: hyper-warm-t64, hyper-per-call-t8, hyper-per-call-t64, hyper-cold-t64, hyper-warm-t32, hyper-cold-t8, hyper-cold-t32, hyper-warm-t8, hyper-per-call-t32; 5: hyper-per-call-t8, hyper-cold-t64, hyper-cold-t8, hyper-per-call-t64, hyper-warm-t8, hyper-cold-t32, hyper-per-call-t32, hyper-warm-t64, hyper-warm-t32

#### fleet-refused-n100 (passed, 3 round(s))

100 servers; warm-up 3.0 s, window 10.0 s; every 20th server refused, each call's deadline 1.0 s.

| Entry | Passed | Broadcasts in window | Completion | Slowest broadcast | Last healthy server | Call p50 | Call p99 | Call max | Outcomes (healthy; faulty) | Ruby CPU (of one core) | Go peer CPU (of one core) | Ruby open files | Ruby peak sampled RSS |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| hyper-warm-t32 | 3/3 | 669 [667-677] (n=3) | 14.5 ms [14.4-14.5] (n=3) | 29.6 ms [27.9-97.6] (n=3) | 12.5 ms [12.5-12.6] (n=3) | 3.92 ms [3.90-3.96] (n=3) | 7.08 ms [6.75-7.44] (n=3) | 16.07 ms [14.14-80.76] (n=3) | completed 191235; refused 10065 | 159.1% [158.1-159.6] (n=3) | 95.5% [95.4-96.4] (n=3) | 105 [104-105] (n=3) | 60140 kB [59872-60172] (n=3) |

Order by round: 1: hyper-warm-t32; 2: hyper-warm-t32; 3: hyper-warm-t32

#### fleet-refused-n500 (passed, 3 round(s))

500 servers; warm-up 3.0 s, window 10.0 s; every 20th server refused, each call's deadline 1.0 s.

| Entry | Passed | Broadcasts in window | Completion | Slowest broadcast | Last healthy server | Call p50 | Call p99 | Call max | Outcomes (healthy; faulty) | Ruby CPU (of one core) | Go peer CPU (of one core) | Ruby open files | Ruby peak sampled RSS |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| hyper-warm-t32 | 3/3 | 139 [137-140] (n=3) | 71.3 ms [70.7-73.0] (n=3) | 87.9 ms [85.5-89.9] (n=3) | 69.1 ms [68.9-71.0] (n=3) | 4.33 ms [4.33-4.42] (n=3) | 7.41 ms [7.31-7.67] (n=3) | 21.96 ms [18.02-22.55] (n=3) | completed 197600; refused 10400 | 164.7% [164.0-165.3] (n=3) | 105.3% [105.1-105.7] (n=3) | 484 [484-485] (n=3) | 91388 kB [90972-91724] (n=3) |

Order by round: 1: hyper-warm-t32; 2: hyper-warm-t32; 3: hyper-warm-t32

#### fleet-refused-n1000 (passed, 3 round(s))

1000 servers; warm-up 3.0 s, window 10.0 s; every 20th server refused, each call's deadline 1.0 s.

| Entry | Passed | Broadcasts in window | Completion | Slowest broadcast | Last healthy server | Call p50 | Call p99 | Call max | Outcomes (healthy; faulty) | Ruby CPU (of one core) | Go peer CPU (of one core) | Ruby open files | Ruby peak sampled RSS |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| hyper-warm-t32 | 3/3 | 70 [67-71] (n=3) | 144.7 ms [142.0-148.5] (n=3) | 179.5 ms [166.5-184.5] (n=3) | 142.9 ms [139.9-146.8] (n=3) | 4.33 ms [4.26-4.46] (n=3) | 8.59 ms [8.16-9.11] (n=3) | 25.80 ms [13.22-28.30] (n=3) | completed 197600; refused 10400 | 164.7% [163.1-165.0] (n=3) | 107.8% [105.8-108.6] (n=3) | 959 [959-959] (n=3) | 129348 kB [128456-129432] (n=3) |
| hyper-per-call-t32 | 3/3 | 27 [27-28] (n=3) | 368.3 ms [365.1-370.7] (n=3) | 453.0 ms [402.5-455.8] (n=3) | 368.2 ms [365.0-370.3] (n=3) | 11.67 ms [11.53-11.80] (n=3) | 21.50 ms [20.84-22.02] (n=3) | 38.07 ms [29.20-133.02] (n=3) | completed 77900; refused 4100 | 178.0% [173.8-179.1] (n=3) | 154.5% [150.4-154.9] (n=3) | 41 [39-41] (n=3) | 53928 kB [53900-54660] (n=3) |

Order by round: 1: hyper-warm-t32, hyper-per-call-t32; 2: hyper-per-call-t32, hyper-warm-t32; 3: hyper-per-call-t32, hyper-warm-t32

#### fleet-silent-n100 (passed, 3 round(s))

100 servers; warm-up 3.0 s, window 20.0 s; every 20th server silent, each call's deadline 1.0 s.

| Entry | Passed | Broadcasts in window | Completion | Slowest broadcast | Last healthy server | Call p50 | Call p99 | Call max | Outcomes (healthy; faulty) | Ruby CPU (of one core) | Go peer CPU (of one core) | Ruby open files | Ruby peak sampled RSS |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| hyper-warm-t32 | 3/3 | 20 [20-20] (n=3) | 1014.6 ms [1014.5-1015.0] (n=3) | 1018.1 ms [1017.0-1020.5] (n=3) | 13.9 ms [13.6-14.5] (n=3) | 4.00 ms [3.98-4.11] (n=3) | 6.59 ms [5.83-7.18] (n=3) | 8.11 ms [7.16-9.81] (n=3) | completed 5700; timed_out 270, connect_timed_out 30 | 2.5% [2.5-2.6] (n=3) | 1.7% [1.7-1.7] (n=3) | 109 [109-109] (n=3) | 52420 kB [52396-52580] (n=3) |

Order by round: 1: hyper-warm-t32; 2: hyper-warm-t32; 3: hyper-warm-t32

#### fleet-silent-n500 (passed, 3 round(s))

500 servers; warm-up 3.0 s, window 20.0 s; every 20th server silent, each call's deadline 1.0 s.

| Entry | Passed | Broadcasts in window | Completion | Slowest broadcast | Last healthy server | Call p50 | Call p99 | Call max | Outcomes (healthy; faulty) | Ruby CPU (of one core) | Go peer CPU (of one core) | Ruby open files | Ruby peak sampled RSS |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| hyper-warm-t32 | 3/3 | 20 [20-20] (n=3) | 1071.3 ms [1071.2-1072.1] (n=3) | 1082.2 ms [1082.0-1083.1] (n=3) | 70.6 ms [70.6-71.4] (n=3) | 2.77 ms [2.74-2.79] (n=3) | 6.42 ms [5.90-6.52] (n=3) | 8.97 ms [8.11-9.27] (n=3) | completed 28500; timed_out 1350, connect_timed_out 150 | 11.9% [11.9-11.9] (n=3) | 8.2% [8.2-8.4] (n=3) | 509 [509-509] (n=3) | 77964 kB [77924-77980] (n=3) |

Order by round: 1: hyper-warm-t32; 2: hyper-warm-t32; 3: hyper-warm-t32

#### fleet-silent-n1000 (passed, 5 round(s))

1000 servers; warm-up 3.0 s, window 20.0 s; every 20th server silent, each call's deadline 1.0 s.

| Entry | Passed | Broadcasts in window | Completion | Slowest broadcast | Last healthy server | Call p50 | Call p99 | Call max | Outcomes (healthy; faulty) | Ruby CPU (of one core) | Go peer CPU (of one core) | Ruby open files | Ruby peak sampled RSS |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| hyper-warm-t32 | 5/5 | 10 [10-10] (n=5) | 2064.7 ms [2063.0-2066.4] (n=5) | 2071.2 ms [2068.2-2071.8] (n=5) | 1063.9 ms [1062.3-1065.0] (n=5) | 1.06 ms [1.00-1.11] (n=5) | 5.57 ms [5.31-6.03] (n=5) | 8.55 ms [7.43-9.70] (n=5) | completed 47500; timed_out 2500 | 12.2% [12.0-12.3] (n=5) | 8.8% [8.5-8.9] (n=5) | 1009 [1009-1009] (n=5) | 105300 kB [104908-105984] (n=5) |
| hyper-per-call-t32 | 5/5 | 10 [10-10] (n=5) | 2184.4 ms [2181.5-2184.5] (n=5) | 2192.9 ms [2190.1-2194.4] (n=5) | 1183.5 ms [1181.8-1184.2] (n=5) | 3.34 ms [3.23-3.41] (n=5) | 14.68 ms [13.57-15.79] (n=5) | 20.91 ms [19.67-26.74] (n=5) | completed 47500; timed_out 2500 | 32.4% [32.0-32.6] (n=5) | 29.6% [29.3-30.0] (n=5) | 41 [41-41] (n=5) | 59904 kB [59348-60796] (n=5) |
| hyper-warm-t8 | 5/5 | 3 [3-3] (n=5) | 7057.0 ms [7055.2-7057.9] (n=5) | 7057.9 ms [7055.4-7059.6] (n=5) | 6055.6 ms [6054.1-6056.2] (n=5) | 0.39 ms [0.37-0.40] (n=5) | 1.48 ms [1.45-1.84] (n=5) | 3.29 ms [2.79-4.50] (n=5) | completed 14250; timed_out 750 | 4.3% [4.2-4.4] (n=5) | 3.6% [3.5-3.7] (n=5) | 1009 [1009-1009] (n=5) | 90000 kB [89740-90264] (n=5) |
| hyper-warm-t64 | 5/5 | 18 [18-18] (n=5) | 1148.4 ms [1144.7-1154.6] (n=5) | 1168.4 ms [1158.7-1187.7] (n=5) | 148.9 ms [145.3-153.9] (n=5) | 5.80 ms [5.64-5.90] (n=5) | 12.78 ms [12.58-13.83] (n=5) | 17.22 ms [15.22-18.74] (n=5) | completed 85500; timed_out 4000, connect_timed_out 500 | 21.9% [21.7-22.5] (n=5) | 15.0% [14.8-15.3] (n=5) | 1009 [1009-1009] (n=5) | 107992 kB [107260-108120] (n=5) |

Order by round: 1: hyper-warm-t32, hyper-per-call-t32, hyper-warm-t8, hyper-warm-t64; 2: hyper-warm-t64, hyper-warm-t8, hyper-per-call-t32, hyper-warm-t32; 3: hyper-per-call-t32, hyper-warm-t64, hyper-warm-t32, hyper-warm-t8; 4: hyper-warm-t8, hyper-warm-t32, hyper-warm-t64, hyper-per-call-t32; 5: hyper-warm-t8, hyper-warm-t32, hyper-warm-t64, hyper-per-call-t32

#### fleet-idle-n100 (passed, 3 round(s))

100 servers; warm-up 3.0 s, window 20.0 s.

| Entry | Passed | RSS above quiescent | Ruby CPU (of one core) | Go peer CPU (of one core) | Ruby open files | Ruby peak sampled RSS |
| --- | --- | --- | --- | --- | --- | --- |
| hyper-idle-keepalive | 3/3 | 10776 kB [10776-10816] (n=3) | 0.1% [0.1-0.1] (n=3) | 0.1% [0.1-0.1] (n=3) | 109 [109-109] (n=3) | 46736 kB [46632-46800] (n=3) |
| hyper-idle | 3/3 | 10828 kB [10756-10832] (n=3) | 0.0% [0.0-0.0] (n=3) | 0.0% [0.0-0.0] (n=3) | 109 [109-109] (n=3) | 46728 kB [46616-46804] (n=3) |

Order by round: 1: hyper-idle-keepalive, hyper-idle; 2: hyper-idle, hyper-idle-keepalive; 3: hyper-idle-keepalive, hyper-idle

#### fleet-idle-n500 (passed, 3 round(s))

500 servers; warm-up 3.0 s, window 20.0 s.

| Entry | Passed | RSS above quiescent | Ruby CPU (of one core) | Go peer CPU (of one core) | Ruby open files | Ruby peak sampled RSS |
| --- | --- | --- | --- | --- | --- | --- |
| hyper-idle | 3/3 | 30044 kB [29964-30204] (n=3) | 0.0% [0.0-0.0] (n=3) | 0.0% [0.0-0.0] (n=3) | 509 [509-509] (n=3) | 65964 kB [65908-66180] (n=3) |
| hyper-idle-keepalive | 3/3 | 30324 kB [30212-30336] (n=3) | 0.2% [0.2-0.2] (n=3) | 0.3% [0.3-0.3] (n=3) | 509 [509-509] (n=3) | 66156 kB [66020-66220] (n=3) |

Order by round: 1: hyper-idle, hyper-idle-keepalive; 2: hyper-idle-keepalive, hyper-idle; 3: hyper-idle-keepalive, hyper-idle

#### fleet-idle-n1000 (passed, 3 round(s))

1000 servers; warm-up 3.0 s, window 20.0 s.

| Entry | Passed | RSS above quiescent | Ruby CPU (of one core) | Go peer CPU (of one core) | Ruby open files | Ruby peak sampled RSS |
| --- | --- | --- | --- | --- | --- | --- |
| hyper-idle | 3/3 | 50016 kB [49852-50020] (n=3) | 0.0% [0.0-0.0] (n=3) | 0.0% [0.0-0.0] (n=3) | 1009 [1009-1009] (n=3) | 85864 kB [85860-85996] (n=3) |
| hyper-idle-keepalive | 3/3 | 50232 kB [50208-50312] (n=3) | 0.4% [0.4-0.4] (n=3) | 0.5% [0.5-0.5] (n=3) | 1009 [1009-1009] (n=3) | 86176 kB [86116-86300] (n=3) |

Order by round: 1: hyper-idle, hyper-idle-keepalive; 2: hyper-idle-keepalive, hyper-idle; 3: hyper-idle-keepalive, hyper-idle

#### push-broadcast-n100 (passed, 3 round(s))

100 clients, each holding a stream; warm-up 3.0 s, window 10.0 s.

| Entry | Passed | Broadcasts in window | Completion | Slowest broadcast | Message p50 | Message p99 | Message max | Largest lateness | Ruby CPU (of one core) | Go peer CPU (of one core) | Ruby open files | Ruby peak sampled RSS |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| falcon-h2 | 3/3 | 10 [10-10] (n=3) | 11.5 ms [11.2-11.6] (n=3) | 19.8 ms [13.3-20.0] (n=3) | 9.57 ms [9.24-9.57] (n=3) | 19.40 ms [12.85-19.53] (n=3) | 19.79 ms [13.30-19.96] (n=3) | 5.1 ms [5.1-5.2] (n=3) | 1.4% [1.3-1.4] (n=3) | 0.8% [0.8-0.8] (n=3) | 109 [109-109] (n=3) | 81572 kB [81356-85076] (n=3) |
| async-host | 3/3 | 10 [10-10] (n=3) | 11.4 ms [10.7-11.7] (n=3) | 17.5 ms [15.7-21.3] (n=3) | 9.63 ms [9.24-9.70] (n=3) | 17.17 ms [15.47-20.71] (n=3) | 17.48 ms [15.72-21.28] (n=3) | 5.2 ms [5.2-5.2] (n=3) | 1.3% [1.3-1.4] (n=3) | 0.8% [0.8-0.8] (n=3) | 109 [109-109] (n=3) | 78752 kB [78720-79460] (n=3) |

Order by round: 1: falcon-h2, async-host; 2: async-host, falcon-h2; 3: falcon-h2, async-host

#### push-broadcast-n500 (passed, 3 round(s))

500 clients, each holding a stream; warm-up 3.0 s, window 10.0 s.

| Entry | Passed | Broadcasts in window | Completion | Slowest broadcast | Message p50 | Message p99 | Message max | Largest lateness | Ruby CPU (of one core) | Go peer CPU (of one core) | Ruby open files | Ruby peak sampled RSS |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| async-host | 3/3 | 10 [10-10] (n=3) | 59.0 ms [58.0-60.1] (n=3) | 100.8 ms [65.1-118.3] (n=3) | 49.28 ms [47.19-50.07] (n=3) | 98.57 ms [62.91-116.39] (n=3) | 100.80 ms [65.11-118.31] (n=3) | 5.0 ms [5.0-5.1] (n=3) | 7.1% [6.8-7.2] (n=3) | 4.0% [3.8-4.0] (n=3) | 509 [509-509] (n=3) | 194684 kB [192588-195732] (n=3) |
| falcon-h2 | 3/3 | 10 [10-10] (n=3) | 58.8 ms [58.0-59.7] (n=3) | 87.3 ms [62.7-94.9] (n=3) | 47.45 ms [46.14-49.02] (n=3) | 84.93 ms [61.08-92.80] (n=3) | 87.31 ms [62.66-94.89] (n=3) | 5.1 ms [5.1-5.1] (n=3) | 6.6% [6.6-6.8] (n=3) | 3.8% [3.8-3.9] (n=3) | 509 [509-509] (n=3) | 217640 kB [216416-219324] (n=3) |

Order by round: 1: async-host, falcon-h2; 2: falcon-h2, async-host; 3: falcon-h2, async-host

#### push-broadcast-n1000 (passed, 5 round(s))

1000 clients, each holding a stream; warm-up 3.0 s, window 10.0 s.

| Entry | Passed | Broadcasts in window | Completion | Slowest broadcast | Message p50 | Message p99 | Message max | Largest lateness | Ruby CPU (of one core) | Go peer CPU (of one core) | Ruby open files | Ruby peak sampled RSS |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| async-host | 5/5 | 10 [10-10] (n=5) | 119.8 ms [118.5-124.6] (n=5) | 173.0 ms [163.8-206.0] (n=5) | 100.66 ms [98.57-104.33] (n=5) | 165.68 ms [161.48-170.92] (n=5) | 173.03 ms [163.78-206.03] (n=5) | 4.9 ms [4.8-5.0] (n=5) | 13.9% [13.4-14.2] (n=5) | 7.7% [7.7-7.8] (n=5) | 1009 [1009-1009] (n=5) | 344340 kB [339140-356608] (n=5) |
| falcon-h2 | 5/5 | 10 [10-10] (n=5) | 122.5 ms [120.7-124.9] (n=5) | 197.3 ms [169.2-252.2] (n=5) | 100.14 ms [99.61-105.91] (n=5) | 183.50 ms [166.72-242.22] (n=5) | 197.30 ms [169.20-252.21] (n=5) | 5.0 ms [4.9-5.1] (n=5) | 14.3% [14.1-14.5] (n=5) | 8.0% [7.7-8.2] (n=5) | 1009 [1009-1009] (n=5) | 375244 kB [355232-376120] (n=5) |

Order by round: 1: async-host, falcon-h2; 2: falcon-h2, async-host; 3: async-host, falcon-h2; 4: falcon-h2, async-host; 5: async-host, falcon-h2

#### push-one-n100 (passed, 3 round(s))

100 clients, each holding a stream; warm-up 3.0 s, window 10.0 s.

| Entry | Passed | Pushes in window | Message p50 | Message p99 | Message max | Largest lateness | Ruby CPU (of one core) | Go peer CPU (of one core) | Ruby open files | Ruby peak sampled RSS |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| async-host | 3/3 | 1000 [1000-1000] (n=3) | 0.33 ms [0.31-0.33] (n=3) | 0.69 ms [0.66-1.09] (n=3) | 6.44 ms [4.78-7.55] (n=3) | 2.4 ms [0.7-2.5] (n=3) | 4.5% [4.2-4.5] (n=3) | 1.6% [1.6-1.7] (n=3) | 109 [109-109] (n=3) | 80920 kB [79404-80952] (n=3) |
| falcon-h2 | 3/3 | 1000 [1000-1000] (n=3) | 0.31 ms [0.29-0.33] (n=3) | 0.70 ms [0.57-0.98] (n=3) | 8.49 ms [3.52-8.79] (n=3) | 9.0 ms [2.4-24.1] (n=3) | 4.2% [4.2-4.5] (n=3) | 1.6% [1.6-1.6] (n=3) | 109 [109-109] (n=3) | 84756 kB [84404-86776] (n=3) |

Order by round: 1: async-host, falcon-h2; 2: falcon-h2, async-host; 3: async-host, falcon-h2

#### push-one-n500 (passed, 3 round(s))

500 clients, each holding a stream; warm-up 3.0 s, window 10.0 s.

| Entry | Passed | Pushes in window | Message p50 | Message p99 | Message max | Largest lateness | Ruby CPU (of one core) | Go peer CPU (of one core) | Ruby open files | Ruby peak sampled RSS |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| falcon-h2 | 3/3 | 1000 [1000-1000] (n=3) | 0.32 ms [0.30-0.33] (n=3) | 0.63 ms [0.62-0.65] (n=3) | 2.22 ms [2.11-2.73] (n=3) | 2.3 ms [1.6-2.7] (n=3) | 4.3% [4.1-4.5] (n=3) | 1.7% [1.6-1.7] (n=3) | 509 [509-509] (n=3) | 201740 kB [201696-206636] (n=3) |
| async-host | 3/3 | 1000 [1000-1000] (n=3) | 0.31 ms [0.30-0.31] (n=3) | 0.72 ms [0.62-0.72] (n=3) | 29.01 ms [0.69-31.48] (n=3) | 18.8 ms [1.3-21.0] (n=3) | 4.4% [4.2-4.5] (n=3) | 1.6% [1.6-1.7] (n=3) | 509 [509-509] (n=3) | 191656 kB [191452-191656] (n=3) |

Order by round: 1: falcon-h2, async-host; 2: async-host, falcon-h2; 3: async-host, falcon-h2

#### push-one-n1000 (passed, 3 round(s))

1000 clients, each holding a stream; warm-up 3.0 s, window 10.0 s.

| Entry | Passed | Pushes in window | Message p50 | Message p99 | Message max | Largest lateness | Ruby CPU (of one core) | Go peer CPU (of one core) | Ruby open files | Ruby peak sampled RSS |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| async-host | 3/3 | 1000 [1000-1000] (n=3) | 0.33 ms [0.30-0.34] (n=3) | 0.74 ms [0.70-1.41] (n=3) | 2.88 ms [1.96-7.99] (n=3) | 3.0 ms [0.4-51.3] (n=3) | 4.3% [4.0-4.8] (n=3) | 1.6% [1.6-1.7] (n=3) | 1009 [1009-1009] (n=3) | 323896 kB [323604-324520] (n=3) |
| falcon-h2 | 3/3 | 1000 [1000-1000] (n=3) | 0.31 ms [0.31-0.34] (n=3) | 0.66 ms [0.66-0.68] (n=3) | 2.28 ms [1.95-2.51] (n=3) | 1.7 ms [1.0-1.9] (n=3) | 4.1% [4.0-4.4] (n=3) | 1.6% [1.6-1.7] (n=3) | 1009 [1009-1009] (n=3) | 342996 kB [342588-345824] (n=3) |

Order by round: 1: async-host, falcon-h2; 2: falcon-h2, async-host; 3: async-host, falcon-h2

#### push-idle-n100 (passed, 3 round(s))

100 clients, each holding a stream; warm-up 3.0 s, window 20.0 s.

| Entry | Passed | RSS above quiescent | Ruby CPU (of one core) | Go peer CPU (of one core) | Ruby open files | Ruby peak sampled RSS |
| --- | --- | --- | --- | --- | --- | --- |
| async-host | 3/3 | 32904 kB [32812-33168] (n=3) | 0.3% [0.3-0.3] (n=3) | 0.1% [0.1-0.1] (n=3) | 109 [109-109] (n=3) | 78668 kB [78576-78916] (n=3) |
| falcon-h2 | 3/3 | 33970 kB [33538-34194] (n=3) | 0.3% [0.2-0.3] (n=3) | 0.1% [0.1-0.1] (n=3) | 109 [109-109] (n=3) | 82400 kB [82340-82560] (n=3) |

Order by round: 1: async-host, falcon-h2; 2: falcon-h2, async-host; 3: falcon-h2, async-host

#### push-idle-n500 (passed, 3 round(s))

500 clients, each holding a stream; warm-up 3.0 s, window 20.0 s.

| Entry | Passed | RSS above quiescent | Ruby CPU (of one core) | Go peer CPU (of one core) | Ruby open files | Ruby peak sampled RSS |
| --- | --- | --- | --- | --- | --- | --- |
| falcon-h2 | 3/3 | 155616 kB [155158-155778] (n=3) | 1.7% [1.6-1.7] (n=3) | 0.4% [0.4-0.4] (n=3) | 509 [509-509] (n=3) | 206076 kB [204168-206256] (n=3) |
| async-host | 3/3 | 145036 kB [144800-145388] (n=3) | 1.5% [1.1-1.5] (n=3) | 0.3% [0.3-0.4] (n=3) | 509 [509-509] (n=3) | 195336 kB [192276-198212] (n=3) |

Order by round: 1: falcon-h2, async-host; 2: async-host, falcon-h2; 3: falcon-h2, async-host

#### push-idle-n1000 (passed, 3 round(s))

1000 clients, each holding a stream; warm-up 3.0 s, window 20.0 s.

| Entry | Passed | RSS above quiescent | Ruby CPU (of one core) | Go peer CPU (of one core) | Ruby open files | Ruby peak sampled RSS |
| --- | --- | --- | --- | --- | --- | --- |
| async-host | 3/3 | 284402 kB [281470-285440] (n=3) | 2.7% [2.6-2.8] (n=3) | 0.7% [0.7-0.7] (n=3) | 1009 [1009-1009] (n=3) | 345340 kB [342524-346532] (n=3) |
| falcon-h2 | 3/3 | 302072 kB [300336-306420] (n=3) | 3.0% [3.0-3.3] (n=3) | 0.8% [0.8-0.8] (n=3) | 1009 [1009-1009] (n=3) | 364388 kB [362444-368636] (n=3) |

Order by round: 1: async-host, falcon-h2; 2: falcon-h2, async-host; 3: falcon-h2, async-host

#### push-reconnect-n100 (passed, 3 round(s))

100 clients, each holding a stream; warm-up 3.0 s, window 20.0 s.

| Entry | Passed | Cycles in window | Every client back | Slowest cycle | Ruby CPU (of one core) | Go peer CPU (of one core) | Ruby open files | Ruby peak sampled RSS |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| async-host | 3/3 | 80 [75-82] (n=3) | 233.5 ms [230.4-254.4] (n=3) | 293.9 ms [275.2-296.2] (n=3) | 100.0% [100.0-100.0] (n=3) | 44.5% [42.0-46.2] (n=3) | 117 [116-117] (n=3) | 112868 kB [107856-114088] (n=3) |
| falcon-h2 | 3/3 | 76 [66-76] (n=3) | 247.9 ms [247.5-284.2] (n=3) | 288.6 ms [281.5-315.7] (n=3) | 100.0% [99.8-100.0] (n=3) | 43.1% [38.7-43.7] (n=3) | 117 [117-117] (n=3) | 113148 kB [111408-116120] (n=3) |

Order by round: 1: async-host, falcon-h2; 2: falcon-h2, async-host; 3: async-host, falcon-h2

#### push-reconnect-n500 (passed, 3 round(s))

500 clients, each holding a stream; warm-up 3.0 s, window 20.0 s.

| Entry | Passed | Cycles in window | Every client back | Slowest cycle | Ruby CPU (of one core) | Go peer CPU (of one core) | Ruby open files | Ruby peak sampled RSS |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| async-host | 3/3 | 13 [13-13] (n=3) | 1393.7 ms [1392.2-1416.7] (n=3) | 1458.0 ms [1421.0-1474.6] (n=3) | 100.0% [100.0-100.0] (n=3) | 39.3% [38.9-39.4] (n=3) | 512 [511-513] (n=3) | 279208 kB [273760-284328] (n=3) |
| falcon-h2 | 3/3 | 11 [11-12] (n=3) | 1733.2 ms [1698.4-1827.3] (n=3) | 1805.2 ms [1750.6-1856.4] (n=3) | 100.0% [100.0-100.0] (n=3) | 33.6% [32.7-34.9] (n=3) | 513 [512-513] (n=3) | 284304 kB [279708-296628] (n=3) |

Order by round: 1: async-host, falcon-h2; 2: falcon-h2, async-host; 3: async-host, falcon-h2

#### push-reconnect-n1000 (passed, 5 round(s))

1000 clients, each holding a stream; warm-up 3.0 s, window 20.0 s.

| Entry | Passed | Cycles in window | Every client back | Slowest cycle | Ruby CPU (of one core) | Go peer CPU (of one core) | Ruby open files | Ruby peak sampled RSS |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| async-host | 5/5 | 7 [6-7] (n=5) | 3078.6 ms [2954.9-3139.4] (n=5) | 3262.6 ms [3159.2-3580.0] (n=5) | 100.0% [99.9-100.0] (n=5) | 37.0% [35.1-38.2] (n=5) | 1011 [1010-1012] (n=5) | 453008 kB [442636-475172] (n=5) |
| falcon-h2 | 5/5 | 5 [4-5] (n=5) | 4474.3 ms [4267.8-4674.1] (n=5) | 4588.9 ms [4407.5-4821.9] (n=5) | 100.0% [100.0-100.0] (n=5) | 28.6% [26.3-29.4] (n=5) | 1012 [1010-1012] (n=5) | 477812 kB [466956-484140] (n=5) |

Order by round: 1: async-host, falcon-h2; 2: falcon-h2, async-host; 3: async-host, falcon-h2; 4: falcon-h2, async-host; 5: falcon-h2, async-host

### Memory per idle server on Ruby 4.0.9

| Fleet | Entry | RSS growth at 100 | RSS growth at 500 | RSS growth at 1000 | Line at 500 | Per server |
| --- | --- | --- | --- | --- | --- | --- |
| direct, idle | hyper-idle-keepalive | 10776 kB | 30324 kB | 50232 kB | 28312 kB | 43.8 kB |
| direct, idle | hyper-idle | 10828 kB | 30044 kB | 50016 kB | 28245 kB | 43.5 kB |
| held, idle | async-host | 32904 kB | 145036 kB | 284402 kB | 144681 kB | 279.4 kB |
| held, idle | falcon-h2 | 33970 kB | 155616 kB | 302072 kB | 153126 kB | 297.9 kB |

RSS growth is a run's median RSS in the window above its RSS before the fleet connected, as the median across rounds. Per server is the growth from 100 to 1000 servers divided by 900, in the whole Ruby process.

### Go references

Each reference shows what loopback, this machine and the harness allowed for one wire topology with the Go peer on both sides. It says nothing about which side set a Ruby run's pace and suppresses no comparison.

(none)

### Attribution (declared pairs only)

(none)

Host groups attribute on server CPU per 1,000 calls (CPU s/1000 calls); their other metrics are exploratory. HTTP/1.1 against HTTP/2 is a whole-pairing comparison, never attributed to a narrower component.

### Connection evidence

| Group | Entry | Evidence | Status | Connections accepted | Opened in window | Calls never on the wire |
| --- | --- | --- | --- | --- | --- | --- |
| fleet-call-n100 | hyper-warm-t32 | exactly-once | {"passed" => 3} | [100, 100, 100] | [0, 0, 0] | 0 |
| fleet-call-n100 | hyper-cold-t32 | exactly-once | {"passed" => 3} | [34900, 34600, 34900] | [26968, 26698, 27196] | 0 |
| fleet-call-n100 | hyper-warm-t64 | exactly-once | {"passed" => 3} | [100, 100, 100] | [0, 0, 0] | 0 |
| fleet-call-n100 | hyper-per-call-t64 | exactly-once | {"passed" => 3} | [34300, 34600, 34500] | [26482, 26620, 26291] | 0 |
| fleet-call-n100 | hyper-per-call-t32 | exactly-once | {"passed" => 3} | [35000, 34500, 34400] | [26802, 26420, 26386] | 0 |
| fleet-call-n100 | hyper-cold-t8 | exactly-once | {"passed" => 3} | [31100, 30800, 30500] | [24037, 23936, 23603] | 0 |
| fleet-call-n100 | hyper-cold-t64 | exactly-once | {"passed" => 3} | [36300, 35300, 36500] | [28027, 27209, 28224] | 0 |
| fleet-call-n100 | hyper-per-call-t8 | exactly-once | {"passed" => 3} | [31500, 31300, 29600] | [24341, 24050, 22631] | 0 |
| fleet-call-n100 | hyper-warm-t8 | exactly-once | {"passed" => 3} | [100, 100, 100] | [0, 0, 0] | 0 |
| fleet-call-n500 | hyper-per-call-t8 | exactly-once | {"passed" => 3} | [31500, 31000, 30000] | [23651, 23290, 22409] | 0 |
| fleet-call-n500 | hyper-cold-t8 | exactly-once | {"passed" => 3} | [30500, 30000, 29000] | [23389, 22927, 22243] | 0 |
| fleet-call-n500 | hyper-warm-t32 | exactly-once | {"passed" => 3} | [500, 500, 500] | [0, 0, 0] | 0 |
| fleet-call-n500 | hyper-per-call-t64 | exactly-once | {"passed" => 3} | [36000, 35000, 35500] | [27101, 26524, 26613] | 0 |
| fleet-call-n500 | hyper-warm-t64 | exactly-once | {"passed" => 3} | [500, 500, 500] | [0, 0, 0] | 0 |
| fleet-call-n500 | hyper-cold-t32 | exactly-once | {"passed" => 3} | [35000, 33500, 34000] | [26709, 25894, 26410] | 0 |
| fleet-call-n500 | hyper-per-call-t32 | exactly-once | {"passed" => 3} | [35500, 35500, 34500] | [26670, 26663, 26073] | 0 |
| fleet-call-n500 | hyper-cold-t64 | exactly-once | {"passed" => 3} | [35500, 35000, 35000] | [27323, 26728, 26992] | 0 |
| fleet-call-n500 | hyper-warm-t8 | exactly-once | {"passed" => 3} | [500, 500, 500] | [0, 0, 0] | 0 |
| fleet-call-n1000 | hyper-cold-t8 | exactly-once | {"passed" => 5} | [31000, 31000, 31000, 31000, 32000] | [23790, 23641, 23553, 23693, 24137] | 0 |
| fleet-call-n1000 | hyper-cold-t32 | exactly-once | {"passed" => 5} | [34000, 35000, 35000, 35000, 36000] | [26186, 27020, 26844, 27116, 27667] | 0 |
| fleet-call-n1000 | hyper-warm-t32 | exactly-once | {"passed" => 5} | [1000, 1000, 1000, 1000, 1000] | [0, 0, 0, 0, 0] | 0 |
| fleet-call-n1000 | hyper-per-call-t32 | exactly-once | {"passed" => 5} | [35000, 36000, 36000, 36000, 36000] | [25848, 26515, 26521, 26614, 26492] | 0 |
| fleet-call-n1000 | hyper-cold-t64 | exactly-once | {"passed" => 5} | [35000, 35000, 35000, 37000, 36000] | [26944, 26527, 26823, 28027, 27134] | 0 |
| fleet-call-n1000 | hyper-warm-t8 | exactly-once | {"passed" => 5} | [1000, 1000, 1000, 1000, 1000] | [0, 0, 0, 0, 0] | 0 |
| fleet-call-n1000 | hyper-warm-t64 | exactly-once | {"passed" => 5} | [1000, 1000, 1000, 1000, 1000] | [0, 0, 0, 0, 0] | 0 |
| fleet-call-n1000 | hyper-per-call-t64 | exactly-once | {"passed" => 5} | [37000, 37000, 35000, 36000, 37000] | [27045, 27105, 25764, 26866, 27138] | 0 |
| fleet-call-n1000 | hyper-per-call-t8 | exactly-once | {"passed" => 5} | [32000, 31000, 32000, 31000, 31000] | [22956, 22725, 23642, 22927, 22879] | 0 |
| fleet-refused-n100 | hyper-warm-t32 | exactly-once | {"passed" => 3} | [95, 95, 95] | [0, 0, 0] | 10065 |
| fleet-refused-n500 | hyper-warm-t32 | exactly-once | {"passed" => 3} | [475, 475, 475] | [0, 0, 0] | 10400 |
| fleet-refused-n1000 | hyper-warm-t32 | exactly-once | {"passed" => 3} | [950, 950, 950] | [0, 0, 0] | 10400 |
| fleet-refused-n1000 | hyper-per-call-t32 | exactly-once | {"passed" => 3} | [26600, 27550, 26600] | [25269, 25961, 25352] | 4100 |
| fleet-silent-n100 | hyper-warm-t32 | exactly-once | {"passed" => 3} | [95, 95, 95] | [0, 0, 0] | 300 |
| fleet-silent-n500 | hyper-warm-t32 | exactly-once | {"passed" => 3} | [475, 475, 475] | [0, 0, 0] | 1500 |
| fleet-silent-n1000 | hyper-warm-t32 | exactly-once | {"passed" => 5} | [950, 950, 950, 950, 950] | [0, 0, 0, 0, 0] | 2500 |
| fleet-silent-n1000 | hyper-per-call-t32 | exactly-once | {"passed" => 5} | [10450, 10450, 10450, 10450, 10450] | [9158, 9158, 9158, 9158, 9158] | 2500 |
| fleet-silent-n1000 | hyper-warm-t8 | exactly-once | {"passed" => 5} | [950, 950, 950, 950, 950] | [0, 0, 0, 0, 0] | 750 |
| fleet-silent-n1000 | hyper-warm-t64 | exactly-once | {"passed" => 5} | [950, 950, 950, 950, 950] | [0, 0, 0, 0, 0] | 4500 |
| fleet-idle-n100 | hyper-idle-keepalive | exactly-once | {"passed" => 3} | [100, 100, 100] | [0, 0, 0] | 0 |
| fleet-idle-n100 | hyper-idle | exactly-once | {"passed" => 3} | [100, 100, 100] | [0, 0, 0] | 0 |
| fleet-idle-n500 | hyper-idle | exactly-once | {"passed" => 3} | [500, 500, 500] | [0, 0, 0] | 0 |
| fleet-idle-n500 | hyper-idle-keepalive | exactly-once | {"passed" => 3} | [500, 500, 500] | [0, 0, 0] | 0 |
| fleet-idle-n1000 | hyper-idle | exactly-once | {"passed" => 3} | [1000, 1000, 1000] | [0, 0, 0] | 0 |
| fleet-idle-n1000 | hyper-idle-keepalive | exactly-once | {"passed" => 3} | [1000, 1000, 1000] | [0, 0, 0] | 0 |
| push-broadcast-n100 | falcon-h2 | exactly-once | {"passed" => 3} | [100, 100, 100] | [0, 0, 0] | 0 |
| push-broadcast-n100 | async-host | exactly-once | {"passed" => 3} | [100, 100, 100] | [0, 0, 0] | 0 |
| push-broadcast-n500 | async-host | exactly-once | {"passed" => 3} | [500, 500, 500] | [0, 0, 0] | 0 |
| push-broadcast-n500 | falcon-h2 | exactly-once | {"passed" => 3} | [500, 500, 500] | [0, 0, 0] | 0 |
| push-broadcast-n1000 | async-host | exactly-once | {"passed" => 5} | [1000, 1000, 1000, 1000, 1000] | [0, 0, 0, 0, 0] | 0 |
| push-broadcast-n1000 | falcon-h2 | exactly-once | {"passed" => 5} | [1000, 1000, 1000, 1000, 1000] | [0, 0, 0, 0, 0] | 0 |
| push-one-n100 | async-host | exactly-once | {"passed" => 3} | [100, 100, 100] | [0, 0, 0] | 0 |
| push-one-n100 | falcon-h2 | exactly-once | {"passed" => 3} | [100, 100, 100] | [0, 0, 0] | 0 |
| push-one-n500 | falcon-h2 | exactly-once | {"passed" => 3} | [500, 500, 500] | [0, 0, 0] | 0 |
| push-one-n500 | async-host | exactly-once | {"passed" => 3} | [500, 500, 500] | [0, 0, 0] | 0 |
| push-one-n1000 | async-host | exactly-once | {"passed" => 3} | [1000, 1000, 1000] | [0, 0, 0] | 0 |
| push-one-n1000 | falcon-h2 | exactly-once | {"passed" => 3} | [1000, 1000, 1000] | [0, 0, 0] | 0 |
| push-idle-n100 | async-host | exactly-once | {"passed" => 3} | [100, 100, 100] | [0, 0, 0] | 0 |
| push-idle-n100 | falcon-h2 | exactly-once | {"passed" => 3} | [100, 100, 100] | [0, 0, 0] | 0 |
| push-idle-n500 | falcon-h2 | exactly-once | {"passed" => 3} | [500, 500, 500] | [0, 0, 0] | 0 |
| push-idle-n500 | async-host | exactly-once | {"passed" => 3} | [500, 500, 500] | [0, 0, 0] | 0 |
| push-idle-n1000 | async-host | exactly-once | {"passed" => 3} | [1000, 1000, 1000] | [0, 0, 0] | 0 |
| push-idle-n1000 | falcon-h2 | exactly-once | {"passed" => 3} | [1000, 1000, 1000] | [0, 0, 0] | 0 |
| push-reconnect-n100 | async-host | exactly-once | {"passed" => 3} | [9200, 9500, 8800] | [8000, 8200, 7500] | 0 |
| push-reconnect-n100 | falcon-h2 | exactly-once | {"passed" => 3} | [7900, 8900, 8900] | [6600, 7600, 7600] | 0 |
| push-reconnect-n500 | async-host | exactly-once | {"passed" => 3} | [8500, 8500, 8500] | [7000, 6500, 6500] | 0 |
| push-reconnect-n500 | falcon-h2 | exactly-once | {"passed" => 3} | [7000, 7000, 7500] | [5500, 5500, 6000] | 0 |
| push-reconnect-n1000 | async-host | exactly-once | {"passed" => 5} | [9000, 9000, 9000, 9000, 9000] | [7000, 6805, 6000, 7000, 7000] | 0 |
| push-reconnect-n1000 | falcon-h2 | exactly-once | {"passed" => 5} | [7000, 7000, 6000, 6000, 7000] | [5000, 5000, 4000, 4000, 5000] | 0 |

Server-side evidence cannot detect a swap between two overlapping per-call calls, since a Ruby client cannot report its local port (contract R1).

Driver-side evidence (the Falcon and host groups) builds connections from the Go driver's dials, each per-call dial naming its call; host groups also check the host's lifetime request total against the driver's on-wire calls. It never reads the host's accepts (contract R5).

Exactly-once evidence (the fleet groups) compares both sides' records with the calls, pushes and streams the run's parameters imply, and with the connections each must use (D10).

### Resource intervals

| Group | Role | Sides | Largest start skew | Largest end skew | Widest read |
| --- | --- | --- | --- | --- | --- |
| fleet-call-n100 | client | 27 | 14.731 ms | 17.724 ms | 0.087 ms |
| fleet-call-n100 | server | 27 | 0.608 ms | 0.696 ms | 0.005 ms |
| fleet-call-n500 | client | 27 | 20.481 ms | 20.382 ms | 0.140 ms |
| fleet-call-n500 | server | 27 | 2.010 ms | 1.948 ms | 1.235 ms |
| fleet-call-n1000 | client | 45 | 19.806 ms | 20.083 ms | 0.112 ms |
| fleet-call-n1000 | server | 45 | 2.619 ms | 2.074 ms | 0.014 ms |
| fleet-refused-n100 | client | 3 | 0.311 ms | 3.976 ms | 0.093 ms |
| fleet-refused-n100 | server | 3 | 1.044 ms | 0.236 ms | 0.005 ms |
| fleet-refused-n500 | client | 3 | 6.083 ms | 4.569 ms | 0.091 ms |
| fleet-refused-n500 | server | 3 | 1.991 ms | 0.984 ms | 0.004 ms |
| fleet-refused-n1000 | client | 6 | 15.779 ms | 9.249 ms | 0.103 ms |
| fleet-refused-n1000 | server | 6 | 0.966 ms | 0.222 ms | 0.006 ms |
| fleet-silent-n100 | client | 3 | 0.291 ms | 0.149 ms | 0.088 ms |
| fleet-silent-n100 | server | 3 | 0.830 ms | 3.530 ms | 0.012 ms |
| fleet-silent-n500 | client | 3 | 0.390 ms | 0.139 ms | 0.112 ms |
| fleet-silent-n500 | server | 3 | 1.250 ms | 1.020 ms | 0.004 ms |
| fleet-silent-n1000 | client | 20 | 11.413 ms | 0.155 ms | 0.124 ms |
| fleet-silent-n1000 | server | 20 | 2.207 ms | 3.121 ms | 0.015 ms |
| fleet-idle-n100 | client | 6 | 0.456 ms | 0.147 ms | 0.120 ms |
| fleet-idle-n100 | server | 6 | 16.396 ms | 4.591 ms | 0.008 ms |
| fleet-idle-n500 | client | 6 | 0.534 ms | 0.134 ms | 0.104 ms |
| fleet-idle-n500 | server | 6 | 19.370 ms | 4.407 ms | 0.010 ms |
| fleet-idle-n1000 | client | 6 | 0.181 ms | 0.135 ms | 0.115 ms |
| fleet-idle-n1000 | server | 6 | 19.624 ms | 3.747 ms | 0.005 ms |
| push-broadcast-n100 | client | 6 | 1.507 ms | 1.665 ms | 0.005 ms |
| push-broadcast-n100 | server | 6 | 0.211 ms | 0.127 ms | 0.123 ms |
| push-broadcast-n500 | client | 6 | 1.449 ms | 2.163 ms | 0.006 ms |
| push-broadcast-n500 | server | 6 | 1.069 ms | 0.137 ms | 1.865 ms |
| push-broadcast-n1000 | client | 10 | 2.674 ms | 1.462 ms | 0.005 ms |
| push-broadcast-n1000 | server | 10 | 0.250 ms | 0.136 ms | 0.169 ms |
| push-one-n100 | client | 6 | 0.666 ms | 0.696 ms | 0.003 ms |
| push-one-n100 | server | 6 | 0.165 ms | 0.158 ms | 0.105 ms |
| push-one-n500 | client | 6 | 0.642 ms | 0.909 ms | 0.003 ms |
| push-one-n500 | server | 6 | 0.152 ms | 0.099 ms | 0.086 ms |
| push-one-n1000 | client | 6 | 0.713 ms | 1.010 ms | 0.004 ms |
| push-one-n1000 | server | 6 | 0.162 ms | 0.103 ms | 0.106 ms |
| push-idle-n100 | client | 6 | 19.136 ms | 4.575 ms | 0.018 ms |
| push-idle-n100 | server | 6 | 0.708 ms | 0.168 ms | 1.176 ms |
| push-idle-n500 | client | 6 | 18.859 ms | 4.862 ms | 0.005 ms |
| push-idle-n500 | server | 6 | 0.200 ms | 0.138 ms | 0.144 ms |
| push-idle-n1000 | client | 6 | 18.919 ms | 4.434 ms | 0.009 ms |
| push-idle-n1000 | server | 6 | 0.251 ms | 0.173 ms | 0.182 ms |
| push-reconnect-n100 | client | 6 | 1.062 ms | 0.408 ms | 0.003 ms |
| push-reconnect-n100 | server | 6 | 105.241 ms | 101.927 ms | 0.093 ms |
| push-reconnect-n500 | client | 6 | 1.595 ms | 0.760 ms | 3.142 ms |
| push-reconnect-n500 | server | 6 | 131.085 ms | 111.842 ms | 0.085 ms |
| push-reconnect-n1000 | client | 10 | 0.654 ms | 0.764 ms | 0.004 ms |
| push-reconnect-n1000 | server | 10 | 151.296 ms | 103.284 ms | 0.082 ms |

Each side reads its CPU clock, GC counters and own counters at both window marks in one bracket and places them at the bracket's midpoint; skew is that point minus the nominal boundary.

### Failures

None.

## Elapsed time

| Ruby | Group | Elapsed | Median per run |
| --- | --- | --- | --- |
| 3.4.12 | fleet-call-n100 | 407.1 s | 15.0 s |
| 3.4.12 | fleet-call-n500 | 413.5 s | 15.3 s |
| 3.4.12 | fleet-call-n1000 | 702.0 s | 15.6 s |
| 3.4.12 | fleet-refused-n100 | 45.3 s | 15.1 s |
| 3.4.12 | fleet-refused-n500 | 46.3 s | 15.4 s |
| 3.4.12 | fleet-refused-n1000 | 93.8 s | 15.7 s |
| 3.4.12 | fleet-silent-n100 | 74.4 s | 24.8 s |
| 3.4.12 | fleet-silent-n500 | 75.6 s | 25.2 s |
| 3.4.12 | fleet-silent-n1000 | 527.1 s | 26.3 s |
| 3.4.12 | fleet-idle-n100 | 147.5 s | 24.6 s |
| 3.4.12 | fleet-idle-n500 | 149.0 s | 24.8 s |
| 3.4.12 | fleet-idle-n1000 | 150.9 s | 25.1 s |
| 3.4.12 | push-broadcast-n100 | 89.4 s | 14.9 s |
| 3.4.12 | push-broadcast-n500 | 98.2 s | 16.4 s |
| 3.4.12 | push-broadcast-n1000 | 186.0 s | 18.5 s |
| 3.4.12 | push-one-n100 | 89.6 s | 14.9 s |
| 3.4.12 | push-one-n500 | 98.4 s | 16.4 s |
| 3.4.12 | push-one-n1000 | 112.4 s | 18.7 s |
| 3.4.12 | push-idle-n100 | 149.6 s | 24.9 s |
| 3.4.12 | push-idle-n500 | 158.3 s | 26.4 s |
| 3.4.12 | push-idle-n1000 | 171.7 s | 28.6 s |
| 3.4.12 | push-reconnect-n100 | 150.5 s | 25.1 s |
| 3.4.12 | push-reconnect-n500 | 164.4 s | 27.3 s |
| 3.4.12 | push-reconnect-n1000 | 297.8 s | 30.0 s |
| 4.0.9 | fleet-call-n100 | 407.3 s | 15.0 s |
| 4.0.9 | fleet-call-n500 | 413.4 s | 15.2 s |
| 4.0.9 | fleet-call-n1000 | 702.4 s | 15.6 s |
| 4.0.9 | fleet-refused-n100 | 45.4 s | 15.1 s |
| 4.0.9 | fleet-refused-n500 | 46.3 s | 15.4 s |
| 4.0.9 | fleet-refused-n1000 | 93.8 s | 15.6 s |
| 4.0.9 | fleet-silent-n100 | 74.4 s | 24.8 s |
| 4.0.9 | fleet-silent-n500 | 75.5 s | 25.2 s |
| 4.0.9 | fleet-silent-n1000 | 526.2 s | 26.2 s |
| 4.0.9 | fleet-idle-n100 | 147.5 s | 24.6 s |
| 4.0.9 | fleet-idle-n500 | 148.9 s | 24.8 s |
| 4.0.9 | fleet-idle-n1000 | 150.8 s | 25.1 s |
| 4.0.9 | push-broadcast-n100 | 89.3 s | 14.9 s |
| 4.0.9 | push-broadcast-n500 | 97.6 s | 16.3 s |
| 4.0.9 | push-broadcast-n1000 | 185.3 s | 18.5 s |
| 4.0.9 | push-one-n100 | 89.3 s | 14.9 s |
| 4.0.9 | push-one-n500 | 98.1 s | 16.4 s |
| 4.0.9 | push-one-n1000 | 111.1 s | 18.5 s |
| 4.0.9 | push-idle-n100 | 149.4 s | 24.9 s |
| 4.0.9 | push-idle-n500 | 157.6 s | 26.3 s |
| 4.0.9 | push-idle-n1000 | 171.0 s | 28.5 s |
| 4.0.9 | push-reconnect-n100 | 150.5 s | 25.1 s |
| 4.0.9 | push-reconnect-n500 | 162.0 s | 26.7 s |
| 4.0.9 | push-reconnect-n1000 | 309.6 s | 30.6 s |

Ruby 3.4.12 elapsed: 4598.6 s (passed)
Ruby 4.0.9 elapsed: 4603.0 s (passed)
Supervisor elapsed: 9201.5 s
