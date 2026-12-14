# Benchmark summary

- Label: phase2; machine: kvm-6vcpu Ryzen 5 5600GT; machine to itself (coordinator-confirmed: no other builds, tests or benchmarks)
- Revision: 9553c5bb08cb68653c030ef41810031188350b08
- CPU: AMD Ryzen 5 5600GT with Radeon Graphics; 6 logical CPUs, 6 physical cores; SMT 0; governor unreadable
- Kernel 6.8.0-147-generic; memory 28738036 kB; load average at start 1.16 1.18 1.28
- Ruby 3.4.12, 4.0.9; YJIT off unless a group says otherwise; pinning client 1-2, server 3-4, driver 1-2
- Warm-up 5.0 s, window 10.0 s, drain 35.0 s; rounds 3 (primary 5); seed 1
- Supervisor: passed; 60 groups, 1188 runs across 2 Ruby version(s)
- RSS and VmHWM are kernel-reported (proc_pid_status(5) warns they can be inaccurate). Results describe a Ruby variant paired with the fixed Go peer, on this machine only.

## Primary comparisons

This run made 24 primary comparison(s) across 2 Ruby version(s) (3.4.12: 12; 4.0.9: 12); phase 1 plans 28 and phase 2 plans 24 across both Rubies. Each Ruby's section lists its own; results from different Rubies never merge.

## Ruby 3.4.12

### Primary comparisons on Ruby 3.4.12

12 primary comparison(s) on this Ruby. A difference is reported only when the two variants' ranges across rounds do not overlap. Range overlap is a descriptive rule, not a significance test. No comparison claims anything below 3 rounds, and a primary comparison below 5 rounds is exploratory, with no finding.

| Group | Metric | A | B | Verdict |
| --- | --- | --- | --- | --- |
| host-connect-1k-c1 | server CPU per 1,000 calls | falcon-h1 0.4391 CPU s/1000 calls [0.4359-0.4454] (n=5) | falcon-h1-rack 0.5276 CPU s/1000 calls [0.5251-0.5393] (n=5) | ranges do not overlap: falcon-h1-rack higher by 20.2% (medians) |
| host-connect-1k-c1 | server CPU per 1,000 calls | falcon-h1+tls 0.4799 CPU s/1000 calls [0.4682-0.4846] (n=5) | falcon-h1-rack+tls 0.5659 CPU s/1000 calls [0.5564-0.5678] (n=5) | ranges do not overlap: falcon-h1-rack+tls higher by 17.9% (medians) |
| host-connect-1k-c1 | server CPU per 1,000 calls | falcon-h1 0.4391 CPU s/1000 calls [0.4359-0.4454] (n=5) | falcon-h2 0.7079 CPU s/1000 calls [0.7017-0.7366] (n=5) | ranges do not overlap: falcon-h2 higher by 61.2% (medians) |
| host-connect-1k-c1 | server CPU per 1,000 calls | falcon-h1+tls 0.4799 CPU s/1000 calls [0.4682-0.4846] (n=5) | falcon-h2+tls 0.7797 CPU s/1000 calls [0.7706-0.7930] (n=5) | ranges do not overlap: falcon-h2+tls higher by 62.5% (medians) |
| host-connect-1k-c8 | server CPU per 1,000 calls | falcon-h1 0.3532 CPU s/1000 calls [0.3449-0.3552] (n=5) | falcon-h1-rack 0.4251 CPU s/1000 calls [0.4144-0.4333] (n=5) | ranges do not overlap: falcon-h1-rack higher by 20.4% (medians) |
| host-connect-1k-c8 | server CPU per 1,000 calls | falcon-h1+tls 0.3832 CPU s/1000 calls [0.3806-0.3935] (n=5) | falcon-h1-rack+tls 0.4657 CPU s/1000 calls [0.4587-0.5014] (n=5) | ranges do not overlap: falcon-h1-rack+tls higher by 21.5% (medians) |
| host-connect-1k-c8 | server CPU per 1,000 calls | falcon-h1 0.3532 CPU s/1000 calls [0.3449-0.3552] (n=5) | falcon-h2 0.5669 CPU s/1000 calls [0.5444-0.5823] (n=5) | ranges do not overlap: falcon-h2 higher by 60.5% (medians) |
| host-connect-1k-c8 | server CPU per 1,000 calls | falcon-h1+tls 0.3832 CPU s/1000 calls [0.3806-0.3935] (n=5) | falcon-h2+tls 0.6158 CPU s/1000 calls [0.6055-0.6451] (n=5) | ranges do not overlap: falcon-h2+tls higher by 60.7% (medians) |
| host-connect-1k-c64 | server CPU per 1,000 calls | falcon-h1 0.3555 CPU s/1000 calls [0.3521-0.3679] (n=5) | falcon-h1-rack 0.4826 CPU s/1000 calls [0.4558-0.5803] (n=5) | ranges do not overlap: falcon-h1-rack higher by 35.8% (medians) |
| host-connect-1k-c64 | server CPU per 1,000 calls | falcon-h1+tls 0.3906 CPU s/1000 calls [0.3838-0.4068] (n=5) | falcon-h1-rack+tls 0.4953 CPU s/1000 calls [0.4835-0.5337] (n=5) | ranges do not overlap: falcon-h1-rack+tls higher by 26.8% (medians) |
| host-connect-1k-c64 | server CPU per 1,000 calls | falcon-h1 0.3555 CPU s/1000 calls [0.3521-0.3679] (n=5) | falcon-h2 0.6142 CPU s/1000 calls [0.6025-0.6231] (n=5) | ranges do not overlap: falcon-h2 higher by 72.8% (medians) |
| host-connect-1k-c64 | server CPU per 1,000 calls | falcon-h1+tls 0.3906 CPU s/1000 calls [0.3838-0.4068] (n=5) | falcon-h2+tls 0.6552 CPU s/1000 calls [0.6526-0.6687] (n=5) | ranges do not overlap: falcon-h2+tls higher by 67.7% (medians) |

### Results

Medians across rounds with [minimum-maximum]. p99 needs at least 1000 calls in a run and p99.9 at least 10000; max is each run's slowest call. CPU-contention groups show p50 only and no maximum, CPU, GC or allocation figures. Throughput and latency count the nominal window; CPU, GC and allocations per call count each side's resource interval (see Resource intervals).

#### host-connect-16b-c1 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | Host CPU per 1,000 calls | Driver CPU per 1,000 calls | Host allocations per call | Host peak sampled RSS | Host VmHWM | Host checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| falcon-h1 | 3/3 | 21573 [21297-21598] (n=3) | 2157/s [2130-2160] (n=3) | 428.0 us [428.0-430.1] (n=3) | 561.2 us [557.1-565.2] (n=3) | 1155.1 us [1146.9-1179.6] (n=3) | 1556.5 us [1507.3-1581.1] (n=3) | 4905.8 us [3570.0-12631.9] (n=3) | 0.4223 s [0.4212-0.4268] (n=3) | 0.1228 s [0.1220-0.1242] (n=3) | 570.1 [570.1-570.1] (n=3) | 49728 kB [49460-50284] (n=3) | 49800 kB [49528-50380] (n=3) (window) | 959 ns [952-963] (n=3) per call |
| falcon-h1-rack | 3/3 | 18782 [18627-19226] (n=3) | 1878/s [1863-1923] (n=3) | 489.5 us [481.3-497.7] (n=3) | 639.0 us [630.8-643.1] (n=3) | 1302.5 us [1261.6-1318.9] (n=3) | 1679.4 us [1597.4-2211.8] (n=3) | 3509.2 us [3480.0-14089.0] (n=3) | 0.5153 s [0.5057-0.5238] (n=3) | 0.1239 s [0.1234-0.1264] (n=3) | 647.9 [647.8-647.9] (n=3) | 50624 kB [50572-50776] (n=3) | 50668 kB [50660-50904] (n=3) (window) | 998 ns [951-1173] (n=3) per call |
| async-host | 3/3 | 14069 [14022-14084] (n=3) | 1407/s [1402-1408] (n=3) | 663.6 us [659.5-667.6] (n=3) | 827.4 us [823.3-831.5] (n=3) | 1482.8 us [1466.4-1515.5] (n=3) | 2424.8 us [2261.0-2654.2] (n=3) | 6852.6 us [4437.7-35843.1] (n=3) | 0.6769 s [0.6750-0.6793] (n=3) | 0.2510 s [0.2501-0.2537] (n=3) | 662.9 [662.8-662.9] (n=3) | 46256 kB [46140-46296] (n=3) | 46472 kB [46256-46476] (n=3) (window) | 1018 ns [961-1053] (n=3) per call |
| falcon-h2 | 3/3 | 13933 [13748-13951] (n=3) | 1393/s [1375-1395] (n=3) | 667.6 us [667.6-684.0] (n=3) | 843.8 us [843.8-852.0] (n=3) | 1499.1 us [1490.9-1499.1] (n=3) | 2457.6 us [1826.8-2867.2] (n=3) | 3684.2 us [3564.8-4303.2] (n=3) | 0.6870 s [0.6857-0.6988] (n=3) | 0.2548 s [0.2523-0.2584] (n=3) | 677.8 [677.8-677.8] (n=3) | 49328 kB [49204-49352] (n=3) | 49328 kB [49280-49580] (n=3) (window) | 960 ns [951-976] (n=3) per call |

Note: throughput and latency are the Go driver's; a host request counts as served at handler completion with the response message built, before the host encodes and writes it.

Concurrency observed (maximum per-second sample):

| Entry | Round | Host handlers in flight | Driver outstanding calls | Driver open connections |
| --- | --- | --- | --- | --- |
| falcon-h1 | 1 | 0 | 1 | 1 |
| falcon-h1 | 2 | 0 | 1 | 1 |
| falcon-h1 | 3 | 0 | 1 | 1 |
| falcon-h1-rack | 1 | 0 | 1 | 1 |
| falcon-h1-rack | 2 | 0 | 1 | 1 |
| falcon-h1-rack | 3 | 0 | 1 | 1 |
| async-host | 1 | 0 | 1 | 1 |
| async-host | 2 | 0 | 1 | 1 |
| async-host | 3 | 0 | 1 | 1 |
| falcon-h2 | 1 | 0 | 1 | 1 |
| falcon-h2 | 2 | 0 | 1 | 1 |
| falcon-h2 | 3 | 0 | 1 | 1 |

Order by round: 1: falcon-h1, falcon-h1-rack, async-host, falcon-h2, go:h1-plain-pooled, go:h2-plain-pooled; 2: go:h2-plain-pooled, async-host, falcon-h2, falcon-h1-rack, falcon-h1, go:h1-plain-pooled; 3: falcon-h1-rack, go:h1-plain-pooled, falcon-h1, go:h2-plain-pooled, falcon-h2, async-host

#### host-connect-16b-c8 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | Host CPU per 1,000 calls | Driver CPU per 1,000 calls | Host allocations per call | Host peak sampled RSS | Host VmHWM | Host checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| falcon-h1 | 3/3 | 28919 [28878-29477] (n=3) | 2892/s [2888-2948] (n=3) | 2605.1 us [2572.3-2621.4] (n=3) | 3358.7 us [3326.0-3407.9] (n=3) | 4325.4 us [4227.1-4358.1] (n=3) | 6357.0 us [6062.1-12386.3] (n=3) | 11227.0 us [8806.1-48076.4] (n=3) | 0.3424 s [0.3386-0.3461] (n=3) | 0.0864 s [0.0859-0.0868] (n=3) | 551.8 [551.7-551.8] (n=3) | 51900 kB [51696-52748] (n=3) | 52112 kB [51736-52872] (n=3) (window) | 970 ns [959-982] (n=3) per call |
| falcon-h2 | 3/3 | 18062 [17768-18703] (n=3) | 1806/s [1777-1870] (n=3) | 4227.1 us [4161.5-4292.6] (n=3) | 5079.0 us [4915.2-5177.3] (n=3) | 7012.4 us [5603.3-7372.8] (n=3) | 11665.4 us [6258.7-20185.1] (n=3) | 14916.5 us [7106.9-31087.9] (n=3) | 0.5467 s [0.5349-0.5622] (n=3) | 0.1694 s [0.1670-0.1711] (n=3) | 651.3 [651.2-651.3] (n=3) | 50480 kB [50228-58668] (n=3) | 50648 kB [50244-58876] (n=3) (window) | 954 ns [951-963] (n=3) per call |
| async-host | 3/3 | 18660 [18606-18903] (n=3) | 1866/s [1861-1890] (n=3) | 4128.8 us [4096.0-4145.2] (n=3) | 4948.0 us [4882.4-4980.7] (n=3) | 5996.5 us [5767.2-6488.1] (n=3) | 7831.6 us [7503.9-10551.3] (n=3) | 11340.0 us [8475.3-13626.0] (n=3) | 0.5359 s [0.5284-0.5373] (n=3) | 0.1698 s [0.1696-0.1719] (n=3) | 638.3 [638.2-638.3] (n=3) | 47280 kB [47140-54628] (n=3) | 47520 kB [47372-54948] (n=3) (window) | 964 ns [962-1019] (n=3) per call |
| falcon-h1-rack | 3/3 | 23281 [23259-23808] (n=3) | 2328/s [2326-2381] (n=3) | 3260.4 us [3211.3-3276.8] (n=3) | 4079.6 us [4063.2-4128.8] (n=3) | 5472.3 us [5242.9-6193.2] (n=3) | 12582.9 us [10813.4-21233.7] (n=3) | 15568.2 us [14520.3-50489.7] (n=3) | 0.4242 s [0.4197-0.4279] (n=3) | 0.0874 s [0.0835-0.0884] (n=3) | 622.5 [622.5-622.6] (n=3) | 55956 kB [50832-60204] (n=3) | 61880 kB [50736-62564] (n=3) (window) | 975 ns [955-1189] (n=3) per call |

Note: throughput and latency are the Go driver's; a host request counts as served at handler completion with the response message built, before the host encodes and writes it.

Concurrency observed (maximum per-second sample):

| Entry | Round | Host handlers in flight | Driver outstanding calls | Driver open connections |
| --- | --- | --- | --- | --- |
| falcon-h1 | 1 | 1 | 8 | 8 |
| falcon-h1 | 2 | 0 | 8 | 8 |
| falcon-h1 | 3 | 0 | 8 | 8 |
| falcon-h2 | 1 | 0 | 8 | 1 |
| falcon-h2 | 2 | 1 | 8 | 1 |
| falcon-h2 | 3 | 0 | 8 | 1 |
| async-host | 1 | 0 | 8 | 1 |
| async-host | 2 | 0 | 8 | 1 |
| async-host | 3 | 0 | 8 | 1 |
| falcon-h1-rack | 1 | 0 | 8 | 8 |
| falcon-h1-rack | 2 | 0 | 8 | 8 |
| falcon-h1-rack | 3 | 0 | 8 | 8 |

Order by round: 1: go:h2-plain-pooled, go:h1-plain-pooled, falcon-h1, falcon-h2, async-host, falcon-h1-rack; 2: falcon-h1-rack, async-host, falcon-h2, falcon-h1, go:h1-plain-pooled, go:h2-plain-pooled; 3: async-host, falcon-h1, falcon-h1-rack, go:h2-plain-pooled, falcon-h2, go:h1-plain-pooled

#### host-connect-16b-c64 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | Host CPU per 1,000 calls | Driver CPU per 1,000 calls | Host allocations per call | Host peak sampled RSS | Host VmHWM | Host checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| async-host | 3/3 | 16852 [16767-17099] (n=3) | 1685/s [1677-1710] (n=3) | 37486.6 us [37224.4-37748.7] (n=3) | 40632.3 us [39845.9-41156.6] (n=3) | 44302.3 us [43778.0-47448.1] (n=3) | 49283.1 us [48758.8-53215.2] (n=3) | 50108.5 us [49841.6-63225.9] (n=3) | 0.5920 s [0.5847-0.5962] (n=3) | 0.1759 s [0.1729-0.1762] (n=3) | 638.7 [638.6-638.7] (n=3) | 46908 kB [46880-47376] (n=3) | 47488 kB [47192-47748] (n=3) (window) | 956 ns [952-1015] (n=3) per call |
| falcon-h1-rack | 3/3 | 19936 [19482-21995] (n=3) | 1994/s [1948-2200] (n=3) | 31719.4 us [28704.8-32112.6] (n=3) | 35389.4 us [32374.8-36175.9] (n=3) | 46399.5 us [35913.7-50593.8] (n=3) | 54788.1 us [39059.5-68681.7] (n=3) | 55697.2 us [39461.2-68706.1] (n=3) | 0.5021 s [0.4549-0.5142] (n=3) | 0.1096 s [0.0892-0.1119] (n=3) | 621.3 [620.7-621.5] (n=3) | 78676 kB [69224-84864] (n=3) | 79408 kB [69540-84764] (n=3) (window) | 976 ns [974-1122] (n=3) per call |
| falcon-h2 | 3/3 | 16616 [16590-16681] (n=3) | 1662/s [1659-1668] (n=3) | 38273.0 us [38010.9-38273.0] (n=3) | 40894.5 us [40894.5-41156.6] (n=3) | 46923.8 us [46399.5-46923.8] (n=3) | 52166.7 us [50331.6-54263.8] (n=3) | 52609.7 us [51859.0-56245.5] (n=3) | 0.6018 s [0.5978-0.6025] (n=3) | 0.1745 s [0.1742-0.1753] (n=3) | 651.7 [651.7-651.7] (n=3) | 50228 kB [50132-52500] (n=3) | 50412 kB [50248-52672] (n=3) (window) | 979 ns [953-1037] (n=3) per call |
| falcon-h1 | 3/3 | 29152 [29124-29716] (n=3) | 2915/s [2912-2972] (n=3) | 21758.0 us [21626.9-21889.0] (n=3) | 24248.3 us [23461.9-24379.4] (n=3) | 27525.1 us [27263.0-30146.6] (n=3) | 34865.2 us [34340.9-58982.4] (n=3) | 40110.8 us [36255.4-67797.8] (n=3) | 0.3412 s [0.3364-0.3431] (n=3) | 0.0708 s [0.0687-0.0711] (n=3) | 550.1 [550.1-550.4] (n=3) | 66800 kB [65452-67700] (n=3) | 67124 kB [65732-68028] (n=3) (window) | 1041 ns [974-1087] (n=3) per call |

Note: throughput and latency are the Go driver's; a host request counts as served at handler completion with the response message built, before the host encodes and writes it.

Concurrency observed (maximum per-second sample):

| Entry | Round | Host handlers in flight | Driver outstanding calls | Driver open connections |
| --- | --- | --- | --- | --- |
| async-host | 1 | 0 | 64 | 1 |
| async-host | 2 | 0 | 64 | 1 |
| async-host | 3 | 0 | 64 | 1 |
| falcon-h1-rack | 1 | 0 | 64 | 64 |
| falcon-h1-rack | 2 | 0 | 64 | 64 |
| falcon-h1-rack | 3 | 1 | 64 | 64 |
| falcon-h2 | 1 | 0 | 64 | 1 |
| falcon-h2 | 2 | 0 | 64 | 1 |
| falcon-h2 | 3 | 0 | 64 | 1 |
| falcon-h1 | 1 | 0 | 64 | 64 |
| falcon-h1 | 2 | 1 | 64 | 64 |
| falcon-h1 | 3 | 0 | 64 | 64 |

Order by round: 1: async-host, falcon-h1-rack, falcon-h2, go:h1-plain-pooled, go:h2-plain-pooled, falcon-h1; 2: falcon-h2, go:h1-plain-pooled, go:h2-plain-pooled, falcon-h1, async-host, falcon-h1-rack; 3: go:h1-plain-pooled, go:h2-plain-pooled, falcon-h1, async-host, falcon-h1-rack, falcon-h2

#### host-connect-1k-c1 (passed, 5 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | Host CPU per 1,000 calls | Driver CPU per 1,000 calls | Host allocations per call | Host peak sampled RSS | Host VmHWM | Host checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| falcon-h1 | 5/5 | 20794 [20512-20951] (n=5) | 2079/s [2051-2095] (n=5) | 444.4 us [440.3-450.6] (n=5) | 581.6 us [577.5-589.8] (n=5) | 1212.4 us [1204.2-1253.4] (n=5) | 1531.9 us [1474.6-1581.1] (n=5) | 3391.9 us [2904.5-3539.1] (n=5) | 0.4391 s [0.4359-0.4454] (n=5) | 0.1270 s [0.1258-0.1291] (n=5) | 571.1 [571.1-571.1] (n=5) | 52480 kB [52268-52832] (n=5) | 52720 kB [52328-53064] (n=5) (window) | 989 ns [986-1206] (n=5) per call |
| falcon-h2 | 5/5 | 13464 [12987-13602] (n=5) | 1346/s [1299-1360] (n=5) | 692.2 us [688.1-716.8] (n=5) | 876.5 us [864.3-909.3] (n=5) | 1564.7 us [1507.3-1589.2] (n=5) | 2162.7 us [1900.5-2277.4] (n=5) | 4611.2 us [4105.7-6035.4] (n=5) | 0.7079 s [0.7017-0.7366] (n=5) | 0.2637 s [0.2595-0.2729] (n=5) | 680.4 [680.4-680.5] (n=5) | 50392 kB [49744-51556] (n=5) | 50448 kB [49840-51360] (n=5) (window) | 1153 ns [982-1211] (n=5) per call |
| async-host | 5/5 | 13693 [13520-13878] (n=5) | 1369/s [1352-1388] (n=5) | 684.0 us [675.8-692.2] (n=5) | 847.9 us [839.7-868.4] (n=5) | 1515.5 us [1490.9-1556.5] (n=5) | 2072.6 us [1859.6-2195.5] (n=5) | 4400.2 us [3465.8-6786.1] (n=5) | 0.6970 s [0.6849-0.7047] (n=5) | 0.2612 s [0.2594-0.2647] (n=5) | 665.4 [665.4-665.5] (n=5) | 47128 kB [46504-47336] (n=5) | 46816 kB [46600-47076] (n=5) (window) | 1028 ns [980-1958] (n=5) per call |
| falcon-h1-rack+tls | 5/5 | 17321 [17192-17587] (n=5) | 1732/s [1719-1759] (n=5) | 536.6 us [528.4-540.7] (n=5) | 692.2 us [684.0-696.3] (n=5) | 1376.3 us [1359.9-1425.4] (n=5) | 1785.9 us [1720.3-2375.7] (n=5) | 3654.2 us [2846.8-6260.9] (n=5) | 0.5659 s [0.5564-0.5678] (n=5) | 0.1342 s [0.1315-0.1367] (n=5) | 646.9 [646.8-647.0] (n=5) | 51916 kB [51812-52744] (n=5) | 52432 kB [52072-53388] (n=5) (window) | 1103 ns [1024-1708] (n=5) per call |
| falcon-h1+tls | 5/5 | 19331 [18940-19683] (n=5) | 1933/s [1894-1968] (n=5) | 479.2 us [469.0-485.4] (n=5) | 618.5 us [610.3-622.6] (n=5) | 1278.0 us [1253.4-1302.5] (n=5) | 1597.4 us [1540.1-2998.3] (n=5) | 3914.1 us [3002.6-24633.8] (n=5) | 0.4799 s [0.4682-0.4846] (n=5) | 0.1326 s [0.1317-0.1338] (n=5) | 576.0 [576.0-576.0] (n=5) | 53284 kB [52868-53820] (n=5) | 53376 kB [52996-53928] (n=5) (window) | 1137 ns [1043-1216] (n=5) per call |
| falcon-h1-rack | 5/5 | 18423 [18054-18554] (n=5) | 1842/s [1805-1855] (n=5) | 499.7 us [497.7-510.0] (n=5) | 655.4 us [651.3-675.8] (n=5) | 1335.3 us [1318.9-1368.1] (n=5) | 1810.4 us [1736.7-2310.1] (n=5) | 3559.9 us [3192.5-6515.0] (n=5) | 0.5276 s [0.5251-0.5393] (n=5) | 0.1289 s [0.1271-0.1301] (n=5) | 648.8 [648.7-648.9] (n=5) | 51900 kB [51624-52700] (n=5) | 52108 kB [51808-52968] (n=5) (window) | 1163 ns [996-1205] (n=5) per call |
| async-host+tls | 5/5 | 12459 [12227-12661] (n=5) | 1246/s [1223-1266] (n=5) | 753.7 us [741.4-770.0] (n=5) | 925.7 us [913.4-946.2] (n=5) | 1613.8 us [1581.1-1630.2] (n=5) | 2195.5 us [1941.5-2621.4] (n=5) | 6817.8 us [3702.9-8965.7] (n=5) | 0.7682 s [0.7569-0.7867] (n=5) | 0.2791 s [0.2772-0.2829] (n=5) | 682.7 [682.7-682.8] (n=5) | 48220 kB [47556-48508] (n=5) | 48264 kB [47644-48444] (n=5) (window) | 1195 ns [993-1694] (n=5) per call |
| falcon-h2+tls | 5/5 | 12391 [12175-12472] (n=5) | 1239/s [1218-1247] (n=5) | 757.8 us [749.6-770.0] (n=5) | 950.3 us [942.1-962.6] (n=5) | 1564.7 us [1548.3-1572.9] (n=5) | 2392.1 us [1867.8-2457.6] (n=5) | 3648.9 us [3402.2-9718.0] (n=5) | 0.7797 s [0.7706-0.7930] (n=5) | 0.2777 s [0.2767-0.2819] (n=5) | 697.7 [697.7-697.7] (n=5) | 51544 kB [51040-51820] (n=5) | 51308 kB [51100-51848] (n=5) (window) | 1129 ns [982-1168] (n=5) per call |

Note: throughput and latency are the Go driver's; a host request counts as served at handler completion with the response message built, before the host encodes and writes it.

Concurrency observed (maximum per-second sample):

| Entry | Round | Host handlers in flight | Driver outstanding calls | Driver open connections |
| --- | --- | --- | --- | --- |
| falcon-h1 | 1 | 0 | 1 | 1 |
| falcon-h1 | 2 | 0 | 1 | 1 |
| falcon-h1 | 3 | 0 | 1 | 1 |
| falcon-h1 | 4 | 0 | 1 | 1 |
| falcon-h1 | 5 | 0 | 1 | 1 |
| falcon-h2 | 1 | 0 | 1 | 1 |
| falcon-h2 | 2 | 0 | 1 | 1 |
| falcon-h2 | 3 | 0 | 1 | 1 |
| falcon-h2 | 4 | 0 | 1 | 1 |
| falcon-h2 | 5 | 0 | 1 | 1 |
| async-host | 1 | 0 | 1 | 1 |
| async-host | 2 | 0 | 1 | 1 |
| async-host | 3 | 0 | 1 | 1 |
| async-host | 4 | 0 | 1 | 1 |
| async-host | 5 | 0 | 1 | 1 |
| falcon-h1-rack+tls | 1 | 0 | 1 | 1 |
| falcon-h1-rack+tls | 2 | 0 | 1 | 1 |
| falcon-h1-rack+tls | 3 | 0 | 1 | 1 |
| falcon-h1-rack+tls | 4 | 0 | 1 | 1 |
| falcon-h1-rack+tls | 5 | 0 | 1 | 1 |
| falcon-h1+tls | 1 | 0 | 1 | 1 |
| falcon-h1+tls | 2 | 0 | 1 | 1 |
| falcon-h1+tls | 3 | 0 | 1 | 1 |
| falcon-h1+tls | 4 | 0 | 1 | 1 |
| falcon-h1+tls | 5 | 0 | 1 | 1 |
| falcon-h1-rack | 1 | 0 | 1 | 1 |
| falcon-h1-rack | 2 | 0 | 1 | 1 |
| falcon-h1-rack | 3 | 0 | 1 | 1 |
| falcon-h1-rack | 4 | 0 | 1 | 1 |
| falcon-h1-rack | 5 | 0 | 1 | 1 |
| async-host+tls | 1 | 0 | 1 | 1 |
| async-host+tls | 2 | 0 | 1 | 1 |
| async-host+tls | 3 | 0 | 1 | 1 |
| async-host+tls | 4 | 0 | 1 | 1 |
| async-host+tls | 5 | 0 | 1 | 1 |
| falcon-h2+tls | 1 | 0 | 1 | 1 |
| falcon-h2+tls | 2 | 0 | 1 | 1 |
| falcon-h2+tls | 3 | 0 | 1 | 1 |
| falcon-h2+tls | 4 | 0 | 1 | 1 |
| falcon-h2+tls | 5 | 0 | 1 | 1 |

Order by round: 1: go:h1-tls-pooled, falcon-h1, falcon-h2, go:h2-plain-pooled, async-host, falcon-h1-rack+tls, falcon-h1+tls, go:h2-tls-pooled, go:h1-plain-pooled, falcon-h1-rack, async-host+tls, falcon-h2+tls; 2: falcon-h1, go:h1-tls-pooled, go:h2-plain-pooled, falcon-h2, falcon-h1+tls, falcon-h1-rack, async-host, go:h1-plain-pooled, go:h2-tls-pooled, falcon-h1-rack+tls, falcon-h2+tls, async-host+tls; 3: falcon-h1+tls, async-host, go:h2-tls-pooled, go:h1-plain-pooled, go:h1-tls-pooled, falcon-h2+tls, falcon-h1, go:h2-plain-pooled, falcon-h2, async-host+tls, falcon-h1-rack+tls, falcon-h1-rack; 4: falcon-h2, go:h2-plain-pooled, falcon-h1-rack+tls, falcon-h1-rack, go:h1-plain-pooled, go:h1-tls-pooled, go:h2-tls-pooled, falcon-h2+tls, async-host+tls, falcon-h1, async-host, falcon-h1+tls; 5: go:h2-tls-pooled, go:h1-plain-pooled, falcon-h2+tls, async-host+tls, falcon-h2, falcon-h1+tls, go:h2-plain-pooled, falcon-h1-rack, falcon-h1-rack+tls, async-host, go:h1-tls-pooled, falcon-h1

#### host-connect-1k-c8 (passed, 5 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | Host CPU per 1,000 calls | Driver CPU per 1,000 calls | Host allocations per call | Host peak sampled RSS | Host VmHWM | Host checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| falcon-h2+tls | 5/5 | 16236 [15512-16515] (n=5) | 1624/s [1551-1652] (n=5) | 4784.1 us [4718.6-4849.7] (n=5) | 5603.3 us [5505.0-5832.7] (n=5) | 6619.1 us [6225.9-14090.2] (n=5) | 7897.1 us [7667.7-17432.6] (n=5) | 9985.7 us [8919.4-19740.2] (n=5) | 0.6158 s [0.6055-0.6451] (n=5) | 0.1833 s [0.1814-0.1869] (n=5) | 664.1 [664.0-664.1] (n=5) | 52092 kB [51760-110660] (n=5) | 51864 kB [51672-111872] (n=5) (window) | 1132 ns [983-1155] (n=5) per call |
| async-host | 5/5 | 18373 [18152-18427] (n=5) | 1837/s [1815-1843] (n=5) | 4227.1 us [4177.9-4259.8] (n=5) | 5046.3 us [4980.7-5079.0] (n=5) | 5898.2 us [5701.6-6225.9] (n=5) | 7766.0 us [6848.5-17432.6] (n=5) | 12964.9 us [8100.9-46632.8] (n=5) | 0.5440 s [0.5426-0.5482] (n=5) | 0.1764 s [0.1745-0.1810] (n=5) | 641.2 [641.1-641.2] (n=5) | 47068 kB [46688-52316] (n=5) | 47136 kB [46840-52316] (n=5) (window) | 1003 ns [982-1266] (n=5) per call |
| falcon-h1-rack+tls | 5/5 | 21478 [19979-21809] (n=5) | 2148/s [1998-2181] (n=5) | 3555.3 us [3538.9-3653.6] (n=5) | 4390.9 us [4325.4-4587.5] (n=5) | 5439.5 us [5111.8-12451.8] (n=5) | 7536.6 us [6357.0-19398.7] (n=5) | 11510.2 us [6864.4-43518.4] (n=5) | 0.4657 s [0.4587-0.5014] (n=5) | 0.0975 s [0.0957-0.0999] (n=5) | 630.1 [630.0-630.1] (n=5) | 72296 kB [54900-107720] (n=5) | 72684 kB [54924-108160] (n=5) (window) | 1120 ns [993-1250] (n=5) per call |
| falcon-h1-rack | 5/5 | 23471 [23072-24112] (n=5) | 2347/s [2307-2411] (n=5) | 3260.4 us [3211.3-3309.6] (n=5) | 4046.8 us [3883.0-4096.0] (n=5) | 5308.4 us [4685.8-6455.3] (n=5) | 10747.9 us [6258.7-12255.2] (n=5) | 14211.2 us [7216.6-22777.9] (n=5) | 0.4251 s [0.4144-0.4333] (n=5) | 0.0885 s [0.0868-0.0902] (n=5) | 623.5 [623.4-623.6] (n=5) | 57936 kB [51264-74412] (n=5) | 58312 kB [51192-74924] (n=5) (window) | 991 ns [975-1202] (n=5) per call |
| falcon-h1+tls | 5/5 | 26048 [25353-26269] (n=5) | 2605/s [2535-2627] (n=5) | 2932.7 us [2900.0-2998.3] (n=5) | 3751.9 us [3702.8-3883.0] (n=5) | 4522.0 us [4423.7-4948.0] (n=5) | 5701.6 us [5472.3-6586.4] (n=5) | 7848.8 us [6287.5-10384.7] (n=5) | 0.3832 s [0.3806-0.3935] (n=5) | 0.0968 s [0.0959-0.0975] (n=5) | 563.0 [563.0-563.1] (n=5) | 53580 kB [53240-54016] (n=5) | 54032 kB [53616-54120] (n=5) (window) | 1114 ns [982-1159] (n=5) per call |
| falcon-h1 | 5/5 | 28270 [28121-28933] (n=5) | 2827/s [2812-2893] (n=5) | 2703.4 us [2637.8-2703.4] (n=5) | 3457.0 us [3375.1-3506.2] (n=5) | 4177.9 us [4030.5-4259.8] (n=5) | 5472.3 us [5210.1-5865.5] (n=5) | 8555.9 us [6180.9-8709.1] (n=5) | 0.3532 s [0.3449-0.3552] (n=5) | 0.0892 s [0.0876-0.0897] (n=5) | 552.7 [552.7-552.8] (n=5) | 55068 kB [54292-55948] (n=5) | 55304 kB [54140-56144] (n=5) (window) | 1005 ns [975-1015] (n=5) per call |
| async-host+tls | 5/5 | 16872 [16562-17044] (n=5) | 1687/s [1656-1704] (n=5) | 4587.5 us [4554.8-4653.1] (n=5) | 5472.3 us [5341.2-5505.0] (n=5) | 6291.5 us [6291.5-6553.6] (n=5) | 8781.8 us [7340.0-18219.0] (n=5) | 12934.0 us [9194.7-61256.4] (n=5) | 0.5925 s [0.5863-0.5980] (n=5) | 0.1828 s [0.1821-0.1841] (n=5) | 651.0 [651.0-651.1] (n=5) | 49672 kB [49288-52648] (n=5) | 49876 kB [48984-53996] (n=5) (window) | 1069 ns [1029-1174] (n=5) per call |
| falcon-h2 | 5/5 | 17639 [17160-18374] (n=5) | 1764/s [1716-1837] (n=5) | 4390.9 us [4227.1-4423.7] (n=5) | 5275.6 us [5013.5-5275.6] (n=5) | 6127.6 us [5865.5-8847.4] (n=5) | 7897.1 us [6520.8-11927.6] (n=5) | 10831.0 us [7118.2-14844.3] (n=5) | 0.5669 s [0.5444-0.5823] (n=5) | 0.1778 s [0.1769-0.1788] (n=5) | 654.1 [654.0-654.1] (n=5) | 50136 kB [49748-70412] (n=5) | 50124 kB [49860-71112] (n=5) (window) | 1004 ns [979-1190] (n=5) per call |

Note: throughput and latency are the Go driver's; a host request counts as served at handler completion with the response message built, before the host encodes and writes it.

Concurrency observed (maximum per-second sample):

| Entry | Round | Host handlers in flight | Driver outstanding calls | Driver open connections |
| --- | --- | --- | --- | --- |
| falcon-h2+tls | 1 | 0 | 8 | 1 |
| falcon-h2+tls | 2 | 0 | 8 | 1 |
| falcon-h2+tls | 3 | 0 | 8 | 1 |
| falcon-h2+tls | 4 | 1 | 8 | 1 |
| falcon-h2+tls | 5 | 0 | 8 | 1 |
| async-host | 1 | 0 | 8 | 1 |
| async-host | 2 | 0 | 8 | 1 |
| async-host | 3 | 0 | 8 | 1 |
| async-host | 4 | 0 | 8 | 1 |
| async-host | 5 | 0 | 8 | 1 |
| falcon-h1-rack+tls | 1 | 0 | 8 | 8 |
| falcon-h1-rack+tls | 2 | 0 | 8 | 8 |
| falcon-h1-rack+tls | 3 | 0 | 8 | 8 |
| falcon-h1-rack+tls | 4 | 0 | 8 | 8 |
| falcon-h1-rack+tls | 5 | 0 | 8 | 8 |
| falcon-h1-rack | 1 | 0 | 8 | 8 |
| falcon-h1-rack | 2 | 0 | 8 | 8 |
| falcon-h1-rack | 3 | 0 | 8 | 8 |
| falcon-h1-rack | 4 | 0 | 8 | 8 |
| falcon-h1-rack | 5 | 0 | 8 | 8 |
| falcon-h1+tls | 1 | 0 | 8 | 8 |
| falcon-h1+tls | 2 | 0 | 8 | 8 |
| falcon-h1+tls | 3 | 0 | 8 | 8 |
| falcon-h1+tls | 4 | 0 | 8 | 8 |
| falcon-h1+tls | 5 | 0 | 8 | 8 |
| falcon-h1 | 1 | 1 | 8 | 8 |
| falcon-h1 | 2 | 0 | 8 | 8 |
| falcon-h1 | 3 | 0 | 8 | 8 |
| falcon-h1 | 4 | 0 | 8 | 8 |
| falcon-h1 | 5 | 0 | 8 | 8 |
| async-host+tls | 1 | 0 | 8 | 1 |
| async-host+tls | 2 | 0 | 8 | 1 |
| async-host+tls | 3 | 0 | 8 | 1 |
| async-host+tls | 4 | 0 | 8 | 1 |
| async-host+tls | 5 | 0 | 8 | 1 |
| falcon-h2 | 1 | 0 | 8 | 1 |
| falcon-h2 | 2 | 0 | 8 | 1 |
| falcon-h2 | 3 | 0 | 8 | 1 |
| falcon-h2 | 4 | 0 | 8 | 1 |
| falcon-h2 | 5 | 0 | 8 | 1 |

Order by round: 1: go:h2-plain-pooled, falcon-h2+tls, async-host, falcon-h1-rack+tls, go:h2-tls-pooled, falcon-h1-rack, falcon-h1+tls, falcon-h1, async-host+tls, go:h1-plain-pooled, go:h1-tls-pooled, falcon-h2; 2: falcon-h1-rack+tls, async-host, go:h2-plain-pooled, go:h1-tls-pooled, go:h1-plain-pooled, falcon-h1, falcon-h2+tls, async-host+tls, go:h2-tls-pooled, falcon-h1+tls, falcon-h2, falcon-h1-rack; 3: falcon-h1+tls, go:h2-tls-pooled, go:h1-plain-pooled, falcon-h2+tls, falcon-h1-rack, falcon-h1-rack+tls, async-host+tls, go:h1-tls-pooled, falcon-h2, falcon-h1, async-host, go:h2-plain-pooled; 4: go:h1-tls-pooled, go:h2-plain-pooled, falcon-h1-rack+tls, falcon-h2, falcon-h1+tls, async-host+tls, async-host, go:h2-tls-pooled, go:h1-plain-pooled, falcon-h2+tls, falcon-h1-rack, falcon-h1; 5: falcon-h2+tls, go:h1-plain-pooled, falcon-h1+tls, async-host, falcon-h1, go:h1-tls-pooled, go:h2-tls-pooled, falcon-h2, falcon-h1-rack, async-host+tls, go:h2-plain-pooled, falcon-h1-rack+tls

#### host-connect-1k-c64 (passed, 5 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | Host CPU per 1,000 calls | Driver CPU per 1,000 calls | Host allocations per call | Host peak sampled RSS | Host VmHWM | Host checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| async-host+tls | 5/5 | 15161 [15027-15561] (n=5) | 1516/s [1503-1556] (n=5) | 41943.0 us [40894.5-41943.0] (n=5) | 44826.6 us [43253.8-45613.1] (n=5) | 48758.8 us [46923.8-50331.6] (n=5) | 54788.1 us [51118.1-57409.5] (n=5) | 55583.3 us [51562.3-57723.7] (n=5) | 0.6591 s [0.6426-0.6649] (n=5) | 0.1898 s [0.1874-0.1915] (n=5) | 651.3 [651.2-651.3] (n=5) | 49876 kB [49588-56208] (n=5) | 49944 kB [49588-56288] (n=5) (window) | 1163 ns [1038-1191] (n=5) per call |
| falcon-h1 | 5/5 | 28171 [27210-28426] (n=5) | 2817/s [2721-2843] (n=5) | 22806.5 us [22544.4-23199.7] (n=5) | 25165.8 us [24510.5-26345.5] (n=5) | 28704.8 us [28442.6-37224.4] (n=5) | 40108.0 us [38010.9-42729.5] (n=5) | 41556.5 us [38914.6-43504.6] (n=5) | 0.3555 s [0.3521-0.3679] (n=5) | 0.0738 s [0.0734-0.0755] (n=5) | 551.2 [550.7-551.3] (n=5) | 79708 kB [76600-89584] (n=5) | 80228 kB [76828-91432] (n=5) (window) | 986 ns [981-1180] (n=5) per call |
| falcon-h1-rack+tls | 5/5 | 20105 [18752-20672] (n=5) | 2010/s [1875-2067] (n=5) | 31064.1 us [30933.0-33816.6] (n=5) | 35389.4 us [33816.6-36962.3] (n=5) | 46661.6 us [40894.5-48234.5] (n=5) | 51904.5 us [48234.5-69206.0] (n=5) | 55135.0 us [49830.3-74672.9] (n=5) | 0.4953 s [0.4835-0.5337] (n=5) | 0.0896 s [0.0860-0.1037] (n=5) | 629.2 [628.3-629.8] (n=5) | 72124 kB [69916-95452] (n=5) | 72752 kB [70432-95560] (n=5) (window) | 1058 ns [980-1239] (n=5) per call |
| falcon-h1-rack | 5/5 | 20759 [17272-21910] (n=5) | 2076/s [1727-2191] (n=5) | 30408.7 us [29360.1-33292.3] (n=5) | 34603.0 us [32374.8-50331.6] (n=5) | 37748.7 us [35913.7-83886.1] (n=5) | 47710.2 us [40108.0-96469.0] (n=5) | 52147.7 us [43169.2-100787.9] (n=5) | 0.4826 s [0.4558-0.5803] (n=5) | 0.1078 s [0.0807-0.1240] (n=5) | 622.2 [620.5-622.6] (n=5) | 70700 kB [63616-240960] (n=5) | 71132 kB [63688-246544] (n=5) (window) | 1023 ns [986-1244] (n=5) per call |
| falcon-h2+tls | 5/5 | 15260 [14939-15317] (n=5) | 1526/s [1494-1532] (n=5) | 41680.9 us [41418.8-42467.3] (n=5) | 44564.5 us [44040.2-45088.8] (n=5) | 49807.4 us [47972.4-51642.4] (n=5) | 57147.4 us [52953.1-61866.0] (n=5) | 57390.5 us [53501.8-62331.8] (n=5) | 0.6552 s [0.6526-0.6687] (n=5) | 0.1863 s [0.1836-0.1888] (n=5) | 664.2 [664.1-664.4] (n=5) | 53296 kB [52056-57064] (n=5) | 53296 kB [52204-58068] (n=5) (window) | 1107 ns [1034-1250] (n=5) per call |
| falcon-h2 | 5/5 | 16277 [16044-16590] (n=5) | 1628/s [1604-1659] (n=5) | 39059.5 us [38273.0-39321.6] (n=5) | 41943.0 us [40894.5-42729.5] (n=5) | 46137.3 us [43778.0-62652.4] (n=5) | 51118.1 us [44826.6-80216.1] (n=5) | 51525.9 us [45428.6-81901.6] (n=5) | 0.6142 s [0.6025-0.6231] (n=5) | 0.1835 s [0.1804-0.1857] (n=5) | 654.5 [654.4-654.5] (n=5) | 49660 kB [49560-50212] (n=5) | 49660 kB [49604-50216] (n=5) (window) | 994 ns [979-1186] (n=5) per call |
| async-host | 5/5 | 16741 [16342-17118] (n=5) | 1674/s [1634-1712] (n=5) | 37748.7 us [37224.4-39059.5] (n=5) | 40632.3 us [39583.7-41418.8] (n=5) | 43515.9 us [42467.3-45088.8] (n=5) | 47710.2 us [44826.6-55836.7] (n=5) | 48250.4 us [45513.8-58356.6] (n=5) | 0.5962 s [0.5839-0.6118] (n=5) | 0.1815 s [0.1794-0.1828] (n=5) | 641.5 [641.5-641.5] (n=5) | 46692 kB [46324-46728] (n=5) | 46700 kB [46472-46860] (n=5) (window) | 1001 ns [980-1058] (n=5) per call |
| falcon-h1+tls | 5/5 | 25618 [24605-26069] (n=5) | 2562/s [2460-2607] (n=5) | 24641.5 us [24248.3-25559.0] (n=5) | 27263.0 us [26476.5-28835.8] (n=5) | 34603.0 us [31326.2-39845.9] (n=5) | 41156.6 us [36962.3-42991.6] (n=5) | 41936.2 us [38954.6-46580.3] (n=5) | 0.3906 s [0.3838-0.4068] (n=5) | 0.0832 s [0.0831-0.0840] (n=5) | 562.1 [561.8-562.3] (n=5) | 66020 kB [62716-70648] (n=5) | 66468 kB [63036-74268] (n=5) (window) | 1158 ns [1026-1251] (n=5) per call |

Note: throughput and latency are the Go driver's; a host request counts as served at handler completion with the response message built, before the host encodes and writes it.

Concurrency observed (maximum per-second sample):

| Entry | Round | Host handlers in flight | Driver outstanding calls | Driver open connections |
| --- | --- | --- | --- | --- |
| async-host+tls | 1 | 0 | 64 | 1 |
| async-host+tls | 2 | 0 | 64 | 1 |
| async-host+tls | 3 | 0 | 64 | 1 |
| async-host+tls | 4 | 1 | 64 | 1 |
| async-host+tls | 5 | 0 | 64 | 1 |
| falcon-h1 | 1 | 0 | 64 | 64 |
| falcon-h1 | 2 | 0 | 64 | 64 |
| falcon-h1 | 3 | 0 | 64 | 64 |
| falcon-h1 | 4 | 0 | 64 | 64 |
| falcon-h1 | 5 | 0 | 64 | 64 |
| falcon-h1-rack+tls | 1 | 0 | 64 | 64 |
| falcon-h1-rack+tls | 2 | 1 | 64 | 64 |
| falcon-h1-rack+tls | 3 | 0 | 64 | 64 |
| falcon-h1-rack+tls | 4 | 0 | 64 | 64 |
| falcon-h1-rack+tls | 5 | 0 | 64 | 64 |
| falcon-h1-rack | 1 | 0 | 64 | 64 |
| falcon-h1-rack | 2 | 0 | 64 | 64 |
| falcon-h1-rack | 3 | 0 | 64 | 64 |
| falcon-h1-rack | 4 | 0 | 64 | 64 |
| falcon-h1-rack | 5 | 0 | 64 | 64 |
| falcon-h2+tls | 1 | 0 | 64 | 1 |
| falcon-h2+tls | 2 | 0 | 64 | 1 |
| falcon-h2+tls | 3 | 0 | 64 | 1 |
| falcon-h2+tls | 4 | 0 | 64 | 1 |
| falcon-h2+tls | 5 | 0 | 64 | 1 |
| falcon-h2 | 1 | 1 | 64 | 1 |
| falcon-h2 | 2 | 0 | 64 | 1 |
| falcon-h2 | 3 | 0 | 64 | 1 |
| falcon-h2 | 4 | 0 | 64 | 1 |
| falcon-h2 | 5 | 0 | 64 | 1 |
| async-host | 1 | 0 | 64 | 1 |
| async-host | 2 | 1 | 64 | 1 |
| async-host | 3 | 0 | 64 | 1 |
| async-host | 4 | 0 | 64 | 1 |
| async-host | 5 | 0 | 64 | 1 |
| falcon-h1+tls | 1 | 0 | 64 | 64 |
| falcon-h1+tls | 2 | 1 | 64 | 64 |
| falcon-h1+tls | 3 | 0 | 64 | 64 |
| falcon-h1+tls | 4 | 0 | 64 | 64 |
| falcon-h1+tls | 5 | 0 | 64 | 64 |

Order by round: 1: async-host+tls, falcon-h1, falcon-h1-rack+tls, go:h2-tls-pooled, go:h1-tls-pooled, go:h1-plain-pooled, falcon-h1-rack, falcon-h2+tls, falcon-h2, go:h2-plain-pooled, async-host, falcon-h1+tls; 2: go:h2-plain-pooled, async-host+tls, falcon-h1, go:h1-tls-pooled, falcon-h1-rack+tls, falcon-h1-rack, falcon-h2, go:h1-plain-pooled, falcon-h1+tls, go:h2-tls-pooled, falcon-h2+tls, async-host; 3: go:h1-plain-pooled, falcon-h2+tls, async-host, falcon-h2, falcon-h1+tls, go:h2-plain-pooled, go:h2-tls-pooled, async-host+tls, go:h1-tls-pooled, falcon-h1-rack, falcon-h1, falcon-h1-rack+tls; 4: go:h2-tls-pooled, go:h2-plain-pooled, async-host+tls, falcon-h1-rack+tls, falcon-h1, falcon-h2, falcon-h1+tls, falcon-h1-rack, async-host, go:h1-tls-pooled, go:h1-plain-pooled, falcon-h2+tls; 5: falcon-h2+tls, async-host, falcon-h1+tls, falcon-h1-rack, falcon-h2, async-host+tls, go:h2-plain-pooled, falcon-h1, go:h2-tls-pooled, go:h1-plain-pooled, falcon-h1-rack+tls, go:h1-tls-pooled

#### host-connect-64k-c1 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | Host CPU per 1,000 calls | Driver CPU per 1,000 calls | Host allocations per call | Host peak sampled RSS | Host VmHWM | Host checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| falcon-h1 | 3/3 | 15844 [15480-15969] (n=3) | 1584/s [1548-1597] (n=3) | 581.6 us [577.5-593.9] (n=3) | 761.9 us [753.7-782.3] (n=3) | 1499.1 us [1450.0-1507.3] (n=3) | 2244.6 us [2007.0-2326.5] (n=3) | 5539.7 us [4519.3-5745.6] (n=3) | 0.5657 s [0.5605-0.5778] (n=3) | 0.2098 s [0.2093-0.2182] (n=3) | 585.9 [585.9-585.9] (n=3) | 96408 kB [93664-96644] (n=3) | 97240 kB [93808-97600] (n=3) (window) | 2162 ns [2028-2178] (n=3) per call |
| falcon-h2 | 3/3 | 10580 [10467-10584] (n=3) | 1058/s [1047-1058] (n=3) | 880.6 us [872.4-892.9] (n=3) | 1122.3 us [1122.3-1138.7] (n=3) | 1835.0 us [1818.6-1867.8] (n=3) | 2457.6 us [2375.7-3571.7] (n=3) | 5210.8 us [3692.2-8394.5] (n=3) | 0.9069 s [0.9013-0.9162] (n=3) | 0.3662 s [0.3660-0.3736] (n=3) | 745.3 [745.3-745.3] (n=3) | 90224 kB [90000-90632] (n=3) | 90192 kB [89968-90932] (n=3) (window) | 2180 ns [2017-2195] (n=3) per call |
| falcon-h1-rack | 3/3 | 14112 [13862-14165] (n=3) | 1411/s [1386-1416] (n=3) | 651.3 us [651.3-663.6] (n=3) | 856.1 us [847.9-876.5] (n=3) | 1581.1 us [1531.9-1589.2] (n=3) | 2097.2 us [1949.7-2539.5] (n=3) | 3896.2 us [3630.0-4370.8] (n=3) | 0.6719 s [0.6684-0.6808] (n=3) | 0.2159 s [0.2131-0.2237] (n=3) | 658.8 [658.8-658.8] (n=3) | 90848 kB [90656-91604] (n=3) | 91248 kB [90788-91380] (n=3) (window) | 2012 ns [2003-2087] (n=3) per call |
| async-host | 3/3 | 10669 [10521-10768] (n=3) | 1067/s [1052-1077] (n=3) | 868.4 us [864.3-872.4] (n=3) | 1097.7 us [1097.7-1114.1] (n=3) | 1843.2 us [1826.8-1892.4] (n=3) | 3637.2 us [2998.3-3653.6] (n=3) | 23977.8 us [6024.3-61945.6] (n=3) | 0.8904 s [0.8863-0.9002] (n=3) | 0.3689 s [0.3672-0.3702] (n=3) | 730.3 [730.3-730.3] (n=3) | 88152 kB [88028-89064] (n=3) | 88832 kB [87856-88924] (n=3) (window) | 2020 ns [2019-2021] (n=3) per call |

Note: throughput and latency are the Go driver's; a host request counts as served at handler completion with the response message built, before the host encodes and writes it.

Concurrency observed (maximum per-second sample):

| Entry | Round | Host handlers in flight | Driver outstanding calls | Driver open connections |
| --- | --- | --- | --- | --- |
| falcon-h1 | 1 | 0 | 1 | 1 |
| falcon-h1 | 2 | 0 | 1 | 1 |
| falcon-h1 | 3 | 0 | 1 | 1 |
| falcon-h2 | 1 | 0 | 1 | 1 |
| falcon-h2 | 2 | 0 | 1 | 1 |
| falcon-h2 | 3 | 0 | 1 | 1 |
| falcon-h1-rack | 1 | 0 | 1 | 1 |
| falcon-h1-rack | 2 | 0 | 1 | 1 |
| falcon-h1-rack | 3 | 0 | 1 | 1 |
| async-host | 1 | 0 | 1 | 1 |
| async-host | 2 | 0 | 1 | 1 |
| async-host | 3 | 0 | 1 | 1 |

Order by round: 1: go:h1-plain-pooled, falcon-h1, falcon-h2, falcon-h1-rack, go:h2-plain-pooled, async-host; 2: go:h2-plain-pooled, go:h1-plain-pooled, async-host, falcon-h2, falcon-h1, falcon-h1-rack; 3: falcon-h1-rack, async-host, go:h1-plain-pooled, falcon-h1, falcon-h2, go:h2-plain-pooled

#### host-connect-64k-c8 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | Host CPU per 1,000 calls | Driver CPU per 1,000 calls | Host allocations per call | Host peak sampled RSS | Host VmHWM | Host checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| falcon-h1 | 3/3 | 20458 [20218-21012] (n=3) | 2046/s [2022-2101] (n=3) | 3735.6 us [3653.6-3768.3] (n=3) | 4816.9 us [4620.3-4849.7] (n=3) | 5832.7 us [5537.8-6193.2] (n=3) | 7241.7 us [6815.7-9830.4] (n=3) | 10068.0 us [9229.8-11647.5] (n=3) | 0.4880 s [0.4756-0.4944] (n=3) | 0.1797 s [0.1752-0.1804] (n=3) | 568.0 [568.0-568.1] (n=3) | 100788 kB [100560-100888] (n=3) | 101968 kB [101072-134480] (n=3) (window) | 2038 ns [2026-2165] (n=3) per call |
| falcon-h2 | 3/3 | 12790 [12747-12979] (n=3) | 1279/s [1275-1298] (n=3) | 6029.3 us [6029.3-6127.6] (n=3) | 7045.1 us [6914.0-7077.9] (n=3) | 8323.1 us [7929.9-8912.9] (n=3) | 11862.0 us [10223.6-28442.6] (n=3) | 15905.0 us [15482.7-53596.0] (n=3) | 0.7749 s [0.7707-0.7849] (n=3) | 0.2870 s [0.2805-0.2932] (n=3) | 719.9 [719.9-719.9] (n=3) | 93152 kB [90932-93704] (n=3) | 93412 kB [90804-95152] (n=3) (window) | 2227 ns [2101-2336] (n=3) per call |
| falcon-h1-rack | 3/3 | 16880 [16719-16891] (n=3) | 1688/s [1672-1689] (n=3) | 4522.0 us [4489.2-4522.0] (n=3) | 5603.3 us [5537.8-5668.9] (n=3) | 9306.1 us [7831.6-11468.8] (n=3) | 16384.0 us [12582.9-27525.1] (n=3) | 18346.9 us [18315.6-29571.9] (n=3) | 0.5919 s [0.5878-0.5982] (n=3) | 0.1856 s [0.1763-0.1884] (n=3) | 633.7 [633.5-633.7] (n=3) | 199748 kB [151148-253520] (n=3) | 201856 kB [150892-253856] (n=3) (window) | 2018 ns [1984-2082] (n=3) per call |
| async-host | 3/3 | 13158 [12847-13667] (n=3) | 1316/s [1285-1367] (n=3) | 5931.0 us [5701.6-5963.8] (n=3) | 6815.7 us [6651.9-7209.0] (n=3) | 8912.9 us [7897.1-9306.1] (n=3) | 13041.7 us [11075.6-23724.0] (n=3) | 14952.4 us [13603.6-67738.2] (n=3) | 0.7600 s [0.7306-0.7706] (n=3) | 0.2873 s [0.2716-0.2905] (n=3) | 706.9 [697.7-707.0] (n=3) | 110512 kB [100320-134820] (n=3) | 110332 kB [100596-134908] (n=3) (window) | 2030 ns [1987-2372] (n=3) per call |

Note: throughput and latency are the Go driver's; a host request counts as served at handler completion with the response message built, before the host encodes and writes it.

Concurrency observed (maximum per-second sample):

| Entry | Round | Host handlers in flight | Driver outstanding calls | Driver open connections |
| --- | --- | --- | --- | --- |
| falcon-h1 | 1 | 0 | 8 | 8 |
| falcon-h1 | 2 | 0 | 8 | 8 |
| falcon-h1 | 3 | 1 | 8 | 8 |
| falcon-h2 | 1 | 0 | 8 | 1 |
| falcon-h2 | 2 | 0 | 8 | 1 |
| falcon-h2 | 3 | 0 | 8 | 1 |
| falcon-h1-rack | 1 | 0 | 8 | 8 |
| falcon-h1-rack | 2 | 1 | 8 | 8 |
| falcon-h1-rack | 3 | 0 | 8 | 8 |
| async-host | 1 | 0 | 8 | 1 |
| async-host | 2 | 0 | 8 | 1 |
| async-host | 3 | 0 | 8 | 1 |

Order by round: 1: falcon-h1, go:h2-plain-pooled, falcon-h2, falcon-h1-rack, async-host, go:h1-plain-pooled; 2: go:h2-plain-pooled, falcon-h2, falcon-h1-rack, async-host, go:h1-plain-pooled, falcon-h1; 3: falcon-h1-rack, async-host, go:h1-plain-pooled, falcon-h1, go:h2-plain-pooled, falcon-h2

#### host-connect-64k-c64 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | Host CPU per 1,000 calls | Driver CPU per 1,000 calls | Host allocations per call | Host peak sampled RSS | Host VmHWM | Host checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| async-host | 3/3 | 12158 [11909-12200] (n=3) | 1216/s [1191-1220] (n=3) | 52428.8 us [52166.7-52428.8] (n=3) | 55574.5 us [55050.2-57671.7] (n=3) | 60031.0 us [58720.3-79167.5] (n=3) | 65196.5 us [60817.4-121634.8] (n=3) | 65196.5 us [61277.6-130203.8] (n=3) | 0.8217 s [0.8187-0.8320] (n=3) | 0.2735 s [0.2715-0.2750] (n=3) | 697.6 [697.5-697.6] (n=3) | 96448 kB [96288-96908] (n=3) | 97104 kB [96372-97340] (n=3) (window) | 1993 ns [1992-2120] (n=3) per call |
| falcon-h1-rack | 3/3 | 15552 [14656-15988] (n=3) | 1555/s [1466-1599] (n=3) | 40632.3 us [39583.7-42991.6] (n=3) | 44826.6 us [43515.9-46661.6] (n=3) | 55574.5 us [49283.1-65798.1] (n=3) | 61866.0 us [55050.2-80740.4] (n=3) | 69508.1 us [59526.4-95786.9] (n=3) | 0.6442 s [0.6256-0.6834] (n=3) | 0.1903 s [0.1660-0.1998] (n=3) | 632.1 [631.5-632.1] (n=3) | 186816 kB [184356-255148] (n=3) | 189264 kB [187384-255884] (n=3) (window) | 2051 ns [2034-2257] (n=3) per call |
| falcon-h1 | 3/3 | 19300 [18676-19355] (n=3) | 1930/s [1868-1936] (n=3) | 33030.1 us [32899.1-33816.6] (n=3) | 35651.6 us [35389.4-37224.4] (n=3) | 40108.0 us [39059.5-49020.9] (n=3) | 51380.2 us [41943.0-80216.1] (n=3) | 59775.9 us [44675.1-104916.9] (n=3) | 0.5184 s [0.5169-0.5348] (n=3) | 0.1548 s [0.1547-0.1557] (n=3) | 566.0 [565.9-566.4] (n=3) | 157124 kB [142552-168032] (n=3) | 157288 kB [145380-168652] (n=3) (window) | 2046 ns [2023-2135] (n=3) per call |
| falcon-h2 | 3/3 | 11775 [11550-11930] (n=3) | 1178/s [1155-1193] (n=3) | 53739.5 us [53215.2-54788.1] (n=3) | 57933.8 us [56623.1-58982.4] (n=3) | 63963.1 us [62652.4-65011.7] (n=3) | 66584.6 us [66060.3-68157.4] (n=3) | 68319.5 us [66767.0-69910.2] (n=3) | 0.8484 s [0.8373-0.8648] (n=3) | 0.2780 s [0.2752-0.2889] (n=3) | 710.6 [710.6-719.7] (n=3) | 96276 kB [96264-97116] (n=3) | 96472 kB [96340-97300] (n=3) (window) | 2018 ns [1998-2025] (n=3) per call |

Note: throughput and latency are the Go driver's; a host request counts as served at handler completion with the response message built, before the host encodes and writes it.

Concurrency observed (maximum per-second sample):

| Entry | Round | Host handlers in flight | Driver outstanding calls | Driver open connections |
| --- | --- | --- | --- | --- |
| async-host | 1 | 1 | 64 | 1 |
| async-host | 2 | 0 | 64 | 1 |
| async-host | 3 | 0 | 64 | 1 |
| falcon-h1-rack | 1 | 1 | 64 | 64 |
| falcon-h1-rack | 2 | 0 | 64 | 64 |
| falcon-h1-rack | 3 | 0 | 64 | 64 |
| falcon-h1 | 1 | 0 | 64 | 64 |
| falcon-h1 | 2 | 1 | 64 | 64 |
| falcon-h1 | 3 | 0 | 64 | 64 |
| falcon-h2 | 1 | 0 | 64 | 1 |
| falcon-h2 | 2 | 1 | 64 | 1 |
| falcon-h2 | 3 | 0 | 64 | 1 |

Order by round: 1: go:h2-plain-pooled, async-host, go:h1-plain-pooled, falcon-h1-rack, falcon-h1, falcon-h2; 2: falcon-h2, falcon-h1-rack, async-host, go:h1-plain-pooled, go:h2-plain-pooled, falcon-h1; 3: go:h1-plain-pooled, falcon-h1, falcon-h2, go:h2-plain-pooled, falcon-h1-rack, async-host

#### host-connect-1m-c1 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | Host CPU per 1,000 calls | Driver CPU per 1,000 calls | Host allocations per call | Host peak sampled RSS | Host VmHWM | Host checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| falcon-h1-rack | 3/3 | 2986 [2951-3092] (n=3) | 299/s [295-309] (n=3) | 3260.4 us [3145.7-3260.4] (n=3) | 3948.5 us [3817.5-3948.5] (n=3) | 4784.1 us [4620.3-4948.0] (n=3) | - | 11466.4 us [9361.4-153419.2] (n=3) | 3.0175 s [2.9305-3.0323] (n=3) | 1.4978 s [1.4898-1.5704] (n=3) | 802.6 [802.6-802.6] (n=3) | 128688 kB [114124-129208] (n=3) | 128416 kB [113868-128940] (n=3) (window) | 20939 ns [20262-22491] (n=3) per call |
| falcon-h1 | 3/3 | 3148 [3098-3193] (n=3) | 315/s [310-319] (n=3) | 3063.8 us [2965.5-3080.2] (n=3) | 3833.9 us [3801.1-3932.2] (n=3) | 4685.8 us [4653.1-4948.0] (n=3) | - | 13494.9 us [11124.9-15144.5] (n=3) | 2.7289 s [2.7147-2.7523] (n=3) | 1.5361 s [1.4925-1.5456] (n=3) | 802.7 [802.5-803.1] (n=3) | 128680 kB [126528-128704] (n=3) | 128412 kB [126260-128480] (n=3) (window) | 20375 ns [19632-21086] (n=3) per call |
| falcon-h2 | 3/3 | 2157 [2103-2164] (n=3) | 216/s [210-216] (n=3) | 4489.2 us [4456.4-4587.5] (n=3) | 5341.2 us [5308.4-5472.3] (n=3) | 7045.1 us [6684.7-7536.6] (n=3) | - | 18960.0 us [17208.4-19195.3] (n=3) | 4.0837 s [4.0800-4.1912] (n=3) | 2.1832 s [2.1626-2.2230] (n=3) | 1649.1 [1649.0-1649.2] (n=3) | 206240 kB [203948-206308] (n=3) | 223264 kB [221024-223912] (n=3) (window) | 20225 ns [19538-20333] (n=3) per call |
| async-host | 3/3 | 1858 [1849-1883] (n=3) | 186/s [185-188] (n=3) | 4685.8 us [4620.3-4718.6] (n=3) | 7929.9 us [7831.6-7929.9] (n=3) | 12517.4 us [12386.3-12517.4] (n=3) | - | 15784.2 us [15317.0-18076.1] (n=3) | 4.8435 s [4.7782-4.8786] (n=3) | 2.1799 s [2.1425-2.1818] (n=3) | 1631.1 [1631.1-1631.3] (n=3) | 153236 kB [151108-153988] (n=3) | 153300 kB [151176-153988] (n=3) (window) | 19745 ns [19632-20041] (n=3) per call |

Note: throughput and latency are the Go driver's; a host request counts as served at handler completion with the response message built, before the host encodes and writes it.

Concurrency observed (maximum per-second sample):

| Entry | Round | Host handlers in flight | Driver outstanding calls | Driver open connections |
| --- | --- | --- | --- | --- |
| falcon-h1-rack | 1 | 0 | 1 | 1 |
| falcon-h1-rack | 2 | 0 | 1 | 1 |
| falcon-h1-rack | 3 | 0 | 1 | 1 |
| falcon-h1 | 1 | 0 | 1 | 1 |
| falcon-h1 | 2 | 0 | 1 | 1 |
| falcon-h1 | 3 | 0 | 1 | 1 |
| falcon-h2 | 1 | 0 | 1 | 1 |
| falcon-h2 | 2 | 0 | 1 | 1 |
| falcon-h2 | 3 | 0 | 1 | 1 |
| async-host | 1 | 0 | 1 | 1 |
| async-host | 2 | 0 | 1 | 1 |
| async-host | 3 | 0 | 1 | 1 |

Order by round: 1: falcon-h1-rack, go:h2-plain-pooled, falcon-h1, go:h1-plain-pooled, falcon-h2, async-host; 2: go:h1-plain-pooled, async-host, go:h2-plain-pooled, falcon-h2, falcon-h1-rack, falcon-h1; 3: go:h2-plain-pooled, go:h1-plain-pooled, falcon-h1-rack, async-host, falcon-h1, falcon-h2

#### host-connect-1m-c8 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | Host CPU per 1,000 calls | Driver CPU per 1,000 calls | Host allocations per call | Host peak sampled RSS | Host VmHWM | Host checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| falcon-h2 | 3/3 | 2433 [2394-2458] (n=3) | 243/s [239-246] (n=3) | 33030.1 us [32768.0-33816.6] (n=3) | 39059.5 us [39059.5-39583.7] (n=3) | 48758.8 us [46923.8-48758.8] (n=3) | - | 60158.4 us [56338.4-61778.1] (n=3) | 4.1053 s [4.0661-4.1786] (n=3) | 2.0730 s [2.0102-2.0930] (n=3) | 1606.1 [1602.7-1607.5] (n=3) | 218780 kB [215700-228900] (n=3) | 228748 kB [218592-236252] (n=3) (window) | 19652 ns [19607-19992] (n=3) per call |
| falcon-h1 | 3/3 | 3380 [3370-3433] (n=3) | 338/s [337-343] (n=3) | 22544.4 us [22282.2-22806.5] (n=3) | 27394.0 us [27000.8-29360.1] (n=3) | 38535.2 us [37224.4-38797.3] (n=3) | - | 57767.0 us [43224.2-64397.1] (n=3) | 2.9614 s [2.9157-2.9678] (n=3) | 1.2718 s [1.2646-1.2775] (n=3) | 785.8 [785.6-786.3] (n=3) | 338480 kB [330768-575640] (n=3) | 347808 kB [346380-580468] (n=3) (window) | 21385 ns [20225-25480] (n=3) per call |
| falcon-h1-rack | 3/3 | 2867 [2809-2903] (n=3) | 287/s [281-290] (n=3) | 26083.3 us [25952.3-27000.8] (n=3) | 35913.7 us [35913.7-36700.2] (n=3) | 39845.9 us [39321.6-43515.9] (n=3) | - | 46616.3 us [43744.9-52088.1] (n=3) | 3.4889 s [3.4533-3.5597] (n=3) | 1.3423 s [1.3283-1.3683] (n=3) | 790.3 [789.7-791.6] (n=3) | 233820 kB [222068-236952] (n=3) | 236952 kB [233820-236956] (n=3) (window) | 19946 ns [19573-19987] (n=3) per call |
| async-host | 3/3 | 2039 [2038-2039] (n=3) | 204/s [204-204] (n=3) | 40108.0 us [39583.7-40108.0] (n=3) | 48234.5 us [48234.5-48758.8] (n=3) | 54526.0 us [53739.5-56098.8] (n=3) | - | 68991.4 us [61137.8-77697.2] (n=3) | 4.9051 s [4.8975-4.9103] (n=3) | 2.0842 s [2.0704-2.0980] (n=3) | 1591.7 [1590.3-1592.0] (n=3) | 178700 kB [174716-183844] (n=3) | 182620 kB [178616-183912] (n=3) (window) | 20501 ns [19482-21184] (n=3) per call |

Note: throughput and latency are the Go driver's; a host request counts as served at handler completion with the response message built, before the host encodes and writes it.

Concurrency observed (maximum per-second sample):

| Entry | Round | Host handlers in flight | Driver outstanding calls | Driver open connections |
| --- | --- | --- | --- | --- |
| falcon-h2 | 1 | 1 | 8 | 1 |
| falcon-h2 | 2 | 0 | 8 | 1 |
| falcon-h2 | 3 | 0 | 8 | 1 |
| falcon-h1 | 1 | 1 | 8 | 8 |
| falcon-h1 | 2 | 0 | 8 | 8 |
| falcon-h1 | 3 | 1 | 8 | 8 |
| falcon-h1-rack | 1 | 1 | 8 | 8 |
| falcon-h1-rack | 2 | 0 | 8 | 8 |
| falcon-h1-rack | 3 | 0 | 8 | 8 |
| async-host | 1 | 0 | 8 | 1 |
| async-host | 2 | 0 | 8 | 1 |
| async-host | 3 | 0 | 8 | 1 |

Order by round: 1: falcon-h2, falcon-h1, go:h2-plain-pooled, falcon-h1-rack, async-host, go:h1-plain-pooled; 2: go:h1-plain-pooled, falcon-h1-rack, falcon-h2, go:h2-plain-pooled, falcon-h1, async-host; 3: go:h2-plain-pooled, async-host, falcon-h1-rack, falcon-h1, go:h1-plain-pooled, falcon-h2

#### host-grpc-16b-c1 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | Host CPU per 1,000 calls | Driver CPU per 1,000 calls | Host allocations per call | Host peak sampled RSS | Host VmHWM | Host checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| falcon-h2 | 3/3 | 9340 [9073-9391] (n=3) | 934/s [907-939] (n=3) | 999.4 us [995.3-1024.0] (n=3) | 1228.8 us [1228.8-1294.3] (n=3) | 1826.8 us [1818.6-1892.4] (n=3) | - | 4454.0 us [3748.9-4561.1] (n=3) | 1.0342 s [1.0267-1.0637] (n=3) | 0.3253 s [0.3224-0.3341] (n=3) | 966.6 [966.5-966.6] (n=3) | 49184 kB [48940-49316] (n=3) | 49288 kB [49048-49548] (n=3) (window) | 1129 ns [1063-1164] (n=3) per call |
| async-host | 3/3 | 9607 [9407-9620] (n=3) | 961/s [941-962] (n=3) | 974.8 us [970.8-995.3] (n=3) | 1196.0 us [1196.0-1220.6] (n=3) | 1843.2 us [1826.8-1859.6] (n=3) | - | 3601.5 us [2941.3-5571.1] (n=3) | 0.9992 s [0.9968-1.0228] (n=3) | 0.3254 s [0.3223-0.3276] (n=3) | 950.6 [950.6-950.7] (n=3) | 45604 kB [45560-45844] (n=3) | 45664 kB [45644-45948] (n=3) (window) | 976 ns [963-1013] (n=3) per call |

Note: throughput and latency are the Go driver's; a host request counts as served at handler completion with the response message built, before the host encodes and writes it.

Concurrency observed (maximum per-second sample):

| Entry | Round | Host handlers in flight | Driver outstanding calls | Driver open connections |
| --- | --- | --- | --- | --- |
| falcon-h2 | 1 | 0 | 1 | 1 |
| falcon-h2 | 2 | 0 | 1 | 1 |
| falcon-h2 | 3 | 0 | 1 | 1 |
| async-host | 1 | 0 | 1 | 1 |
| async-host | 2 | 0 | 1 | 1 |
| async-host | 3 | 0 | 1 | 1 |

Order by round: 1: go:h2-plain-pooled, falcon-h2, async-host; 2: async-host, go:h2-plain-pooled, falcon-h2; 3: falcon-h2, async-host, go:h2-plain-pooled

#### host-grpc-16b-c8 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | Host CPU per 1,000 calls | Driver CPU per 1,000 calls | Host allocations per call | Host peak sampled RSS | Host VmHWM | Host checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| falcon-h2 | 3/3 | 12476 [12288-12657] (n=3) | 1248/s [1229-1266] (n=3) | 6324.2 us [6193.2-6389.8] (n=3) | 7176.2 us [7110.7-7340.0] (n=3) | 8323.1 us [8126.5-8650.8] (n=3) | 13500.4 us [13041.7-14221.3] (n=3) | 16595.8 us [15423.2-17394.3] (n=3) | 0.8017 s [0.7904-0.8125] (n=3) | 0.2260 s [0.2258-0.2261] (n=3) | 932.9 [932.8-933.0] (n=3) | 49836 kB [49656-50120] (n=3) | 49944 kB [49660-50272] (n=3) (window) | 965 ns [958-1335] (n=3) per call |
| async-host | 3/3 | 12794 [12754-12903] (n=3) | 1279/s [1275-1290] (n=3) | 6094.8 us [6029.3-6094.8] (n=3) | 7110.7 us [7012.4-7176.2] (n=3) | 8028.2 us [8028.2-8519.7] (n=3) | 9830.4 us [9502.7-11010.0] (n=3) | 16481.0 us [14663.4-17796.9] (n=3) | 0.7817 s [0.7755-0.7845] (n=3) | 0.2252 s [0.2234-0.2269] (n=3) | 920.6 [920.5-920.7] (n=3) | 46956 kB [46660-47128] (n=3) | 47036 kB [46744-47220] (n=3) (window) | 979 ns [967-1080] (n=3) per call |

Note: throughput and latency are the Go driver's; a host request counts as served at handler completion with the response message built, before the host encodes and writes it.

Concurrency observed (maximum per-second sample):

| Entry | Round | Host handlers in flight | Driver outstanding calls | Driver open connections |
| --- | --- | --- | --- | --- |
| falcon-h2 | 1 | 0 | 8 | 1 |
| falcon-h2 | 2 | 0 | 8 | 1 |
| falcon-h2 | 3 | 0 | 8 | 1 |
| async-host | 1 | 0 | 8 | 1 |
| async-host | 2 | 0 | 8 | 1 |
| async-host | 3 | 0 | 8 | 1 |

Order by round: 1: go:h2-plain-pooled, falcon-h2, async-host; 2: async-host, go:h2-plain-pooled, falcon-h2; 3: falcon-h2, async-host, go:h2-plain-pooled

#### host-grpc-16b-c64 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | Host CPU per 1,000 calls | Driver CPU per 1,000 calls | Host allocations per call | Host peak sampled RSS | Host VmHWM | Host checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| falcon-h2 | 3/3 | 11530 [10300-11725] (n=3) | 1153/s [1030-1172] (n=3) | 55050.2 us [54263.8-64749.6] (n=3) | 58196.0 us [56885.2-69206.0] (n=3) | 63963.1 us [61341.7-73400.3] (n=3) | 66060.3 us [64225.3-75970.4] (n=3) | 66709.3 us [64471.8-75970.4] (n=3) | 0.8666 s [0.8525-0.9695] (n=3) | 0.2008 s [0.1997-0.2046] (n=3) | 933.8 [933.7-933.8] (n=3) | 52992 kB [52144-53308] (n=3) | 53352 kB [52332-53736] (n=3) (window) | 972 ns [960-1075] (n=3) per call |
| async-host | 3/3 | 10800 [10711-12142] (n=3) | 1080/s [1071-1214] (n=3) | 57933.8 us [52428.8-58196.0] (n=3) | 66060.3 us [54526.0-67633.2] (n=3) | 72351.7 us [58982.4-72351.7] (n=3) | 74973.2 us [66322.4-77594.6] (n=3) | 76549.1 us [66590.8-78784.4] (n=3) | 0.9241 s [0.8230-0.9325] (n=3) | 0.2024 s [0.1989-0.2069] (n=3) | 921.7 [921.7-921.8] (n=3) | 46496 kB [46328-49720] (n=3) | 46592 kB [46392-49868] (n=3) (window) | 984 ns [949-1004] (n=3) per call |

Note: throughput and latency are the Go driver's; a host request counts as served at handler completion with the response message built, before the host encodes and writes it.

Concurrency observed (maximum per-second sample):

| Entry | Round | Host handlers in flight | Driver outstanding calls | Driver open connections |
| --- | --- | --- | --- | --- |
| falcon-h2 | 1 | 1 | 64 | 1 |
| falcon-h2 | 2 | 0 | 64 | 1 |
| falcon-h2 | 3 | 0 | 64 | 1 |
| async-host | 1 | 1 | 64 | 1 |
| async-host | 2 | 0 | 64 | 1 |
| async-host | 3 | 0 | 64 | 1 |

Order by round: 1: go:h2-plain-pooled, falcon-h2, async-host; 2: falcon-h2, async-host, go:h2-plain-pooled; 3: async-host, go:h2-plain-pooled, falcon-h2

#### host-grpc-1k-c1 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | Host CPU per 1,000 calls | Driver CPU per 1,000 calls | Host allocations per call | Host peak sampled RSS | Host VmHWM | Host checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| falcon-h2+tls | 3/3 | 8860 [8701-9028] (n=3) | 886/s [870-903] (n=3) | 1056.8 us [1044.5-1073.2] (n=3) | 1294.3 us [1269.8-1335.3] (n=3) | 1916.9 us [1826.8-1925.1] (n=3) | - | 4201.8 us [3413.7-4687.6] (n=3) | 1.1060 s [1.0897-1.1285] (n=3) | 0.3341 s [0.3282-0.3421] (n=3) | 986.5 [986.5-986.6] (n=3) | 51756 kB [51400-52160] (n=3) | 51484 kB [51176-52336] (n=3) (window) | 1102 ns [1076-1947] (n=3) per call |
| async-host+tls | 3/3 | 9140 [9060-9140] (n=3) | 914/s [906-914] (n=3) | 1036.3 us [1028.1-1040.4] (n=3) | 1253.4 us [1237.0-1261.6] (n=3) | 1925.1 us [1900.5-1949.7] (n=3) | - | 3746.9 us [3362.7-4062.4] (n=3) | 1.0724 s [1.0686-1.0796] (n=3) | 0.3338 s [0.3322-0.3347] (n=3) | 970.5 [970.5-970.6] (n=3) | 48416 kB [48240-48832] (n=3) | 48484 kB [48404-48588] (n=3) (window) | 1095 ns [1081-1134] (n=3) per call |
| falcon-h2 | 3/3 | 9432 [9266-9806] (n=3) | 943/s [927-981] (n=3) | 987.1 us [954.4-1003.5] (n=3) | 1228.8 us [1171.5-1261.6] (n=3) | 1826.8 us [1744.9-1867.8] (n=3) | - | 5817.3 us [4024.8-6131.6] (n=3) | 1.0371 s [0.9930-1.0541] (n=3) | 0.3266 s [0.3214-0.3327] (n=3) | 968.0 [967.9-968.0] (n=3) | 50124 kB [49636-50356] (n=3) | 50068 kB [49424-50636] (n=3) (window) | 996 ns [983-1133] (n=3) per call |
| async-host | 3/3 | 9767 [9587-9892] (n=3) | 977/s [959-989] (n=3) | 958.5 us [950.3-974.8] (n=3) | 1171.5 us [1163.3-1204.2] (n=3) | 1826.8 us [1826.8-1835.0] (n=3) | - | 3901.8 us [3590.9-6372.1] (n=3) | 0.9959 s [0.9834-1.0191] (n=3) | 0.3167 s [0.3163-0.3244] (n=3) | 952.0 [951.9-952.0] (n=3) | 46580 kB [46540-47580] (n=3) | 46552 kB [46392-47448] (n=3) (window) | 1002 ns [1000-1167] (n=3) per call |

Note: throughput and latency are the Go driver's; a host request counts as served at handler completion with the response message built, before the host encodes and writes it.

Concurrency observed (maximum per-second sample):

| Entry | Round | Host handlers in flight | Driver outstanding calls | Driver open connections |
| --- | --- | --- | --- | --- |
| falcon-h2+tls | 1 | 0 | 1 | 1 |
| falcon-h2+tls | 2 | 0 | 1 | 1 |
| falcon-h2+tls | 3 | 0 | 1 | 1 |
| async-host+tls | 1 | 0 | 1 | 1 |
| async-host+tls | 2 | 0 | 1 | 1 |
| async-host+tls | 3 | 0 | 1 | 1 |
| falcon-h2 | 1 | 0 | 1 | 1 |
| falcon-h2 | 2 | 0 | 1 | 1 |
| falcon-h2 | 3 | 0 | 1 | 1 |
| async-host | 1 | 0 | 1 | 1 |
| async-host | 2 | 0 | 1 | 1 |
| async-host | 3 | 0 | 1 | 1 |

Order by round: 1: falcon-h2+tls, go:h2-plain-pooled, async-host+tls, falcon-h2, go:h2-tls-pooled, async-host; 2: async-host, async-host+tls, go:h2-plain-pooled, go:h2-tls-pooled, falcon-h2, falcon-h2+tls; 3: falcon-h2, falcon-h2+tls, async-host, go:h2-plain-pooled, async-host+tls, go:h2-tls-pooled

#### host-grpc-1k-c8 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | Host CPU per 1,000 calls | Driver CPU per 1,000 calls | Host allocations per call | Host peak sampled RSS | Host VmHWM | Host checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| falcon-h2 | 3/3 | 12559 [12043-12564] (n=3) | 1256/s [1204-1256] (n=3) | 6291.5 us [6258.7-6520.8] (n=3) | 7143.4 us [7110.7-7503.9] (n=3) | 8159.2 us [8159.2-8716.3] (n=3) | 15138.8 us [14090.2-15794.2] (n=3) | 17563.7 us [17432.0-18309.0] (n=3) | 0.7960 s [0.7957-0.8306] (n=3) | 0.2308 s [0.2293-0.2330] (n=3) | 934.8 [934.8-934.9] (n=3) | 50224 kB [50208-50692] (n=3) | 50404 kB [50368-50488] (n=3) (window) | 1287 ns [1018-1441] (n=3) per call |
| async-host | 3/3 | 12394 [12345-12447] (n=3) | 1239/s [1234-1245] (n=3) | 6291.5 us [6291.5-6324.2] (n=3) | 7307.3 us [7274.5-7372.8] (n=3) | 8355.8 us [8355.8-8978.4] (n=3) | 10158.1 us [9895.9-11534.3] (n=3) | 17772.2 us [16106.3-18224.3] (n=3) | 0.8071 s [0.8042-0.8098] (n=3) | 0.2285 s [0.2281-0.2333] (n=3) | 922.5 [922.5-922.7] (n=3) | 46948 kB [46552-47004] (n=3) | 46960 kB [46324-47056] (n=3) (window) | 1015 ns [982-1023] (n=3) per call |
| falcon-h2+tls | 3/3 | 11221 [11136-11302] (n=3) | 1122/s [1114-1130] (n=3) | 6946.8 us [6946.8-7045.1] (n=3) | 7995.4 us [7897.1-8060.9] (n=3) | 9437.2 us [9109.5-10485.8] (n=3) | 17563.6 us [17039.4-17694.7] (n=3) | 20008.4 us [19730.0-20089.1] (n=3) | 0.8909 s [0.8849-0.8982] (n=3) | 0.2440 s [0.2370-0.2449] (n=3) | 944.3 [944.3-944.4] (n=3) | 52604 kB [52168-52612] (n=3) | 52604 kB [52236-52916] (n=3) (window) | 1156 ns [1056-1160] (n=3) per call |
| async-host+tls | 3/3 | 11682 [11320-11703] (n=3) | 1168/s [1132-1170] (n=3) | 6717.4 us [6651.9-6848.5] (n=3) | 7700.5 us [7667.7-7929.9] (n=3) | 9109.5 us [8847.4-10027.0] (n=3) | 14942.2 us [11534.3-25034.8] (n=3) | 17450.0 us [15044.9-36029.9] (n=3) | 0.8559 s [0.8550-0.8794] (n=3) | 0.2423 s [0.2391-0.2443] (n=3) | 932.0 [931.9-932.2] (n=3) | 49652 kB [49568-50080] (n=3) | 49696 kB [49372-50148] (n=3) (window) | 1196 ns [1060-1268] (n=3) per call |

Note: throughput and latency are the Go driver's; a host request counts as served at handler completion with the response message built, before the host encodes and writes it.

Concurrency observed (maximum per-second sample):

| Entry | Round | Host handlers in flight | Driver outstanding calls | Driver open connections |
| --- | --- | --- | --- | --- |
| falcon-h2 | 1 | 0 | 8 | 1 |
| falcon-h2 | 2 | 0 | 8 | 1 |
| falcon-h2 | 3 | 0 | 8 | 1 |
| async-host | 1 | 0 | 8 | 1 |
| async-host | 2 | 0 | 8 | 1 |
| async-host | 3 | 0 | 8 | 1 |
| falcon-h2+tls | 1 | 0 | 8 | 1 |
| falcon-h2+tls | 2 | 0 | 8 | 1 |
| falcon-h2+tls | 3 | 0 | 8 | 1 |
| async-host+tls | 1 | 0 | 8 | 1 |
| async-host+tls | 2 | 0 | 8 | 1 |
| async-host+tls | 3 | 0 | 8 | 1 |

Order by round: 1: falcon-h2, async-host, go:h2-plain-pooled, go:h2-tls-pooled, falcon-h2+tls, async-host+tls; 2: async-host, go:h2-tls-pooled, falcon-h2, falcon-h2+tls, async-host+tls, go:h2-plain-pooled; 3: falcon-h2+tls, async-host+tls, go:h2-tls-pooled, go:h2-plain-pooled, falcon-h2, async-host

#### host-grpc-1k-c64 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | Host CPU per 1,000 calls | Driver CPU per 1,000 calls | Host allocations per call | Host peak sampled RSS | Host VmHWM | Host checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| falcon-h2+tls | 3/3 | 10841 [10648-10943] (n=3) | 1084/s [1065-1094] (n=3) | 58458.1 us [58196.0-59768.8] (n=3) | 61341.7 us [60555.3-62390.3] (n=3) | 68681.7 us [64225.3-71827.5] (n=3) | 77514.3 us [68617.0-77594.6] (n=3) | 77514.3 us [68617.0-77815.5] (n=3) | 0.9208 s [0.9130-0.9385] (n=3) | 0.2130 s [0.2122-0.2201] (n=3) | 946.5 [946.5-946.5] (n=3) | 58656 kB [57372-60396] (n=3) | 58532 kB [57116-60620] (n=3) (window) | 1128 ns [1067-1166] (n=3) per call |
| falcon-h2 | 3/3 | 10977 [10078-11611] (n=3) | 1098/s [1008-1161] (n=3) | 56098.8 us [54526.0-66584.6] (n=3) | 67633.2 us [57671.7-69730.3] (n=3) | 71827.5 us [66322.4-74973.2] (n=3) | 78643.2 us [75497.5-81788.9] (n=3) | 78655.2 us [76521.1-82614.6] (n=3) | 0.9093 s [0.8609-0.9905] (n=3) | 0.2065 s [0.2042-0.2108] (n=3) | 935.8 [935.6-935.8] (n=3) | 53596 kB [50228-53900] (n=3) | 53616 kB [53564-54316] (n=3) (window) | 1003 ns [979-1004] (n=3) per call |
| async-host+tls | 3/3 | 10281 [9903-11153] (n=3) | 1028/s [990-1115] (n=3) | 59244.5 us [57147.4-67633.2] (n=3) | 70254.6 us [59768.8-70778.9] (n=3) | 73924.6 us [64487.4-75497.5] (n=3) | 74370.0 us [71669.6-77070.3] (n=2) | 78074.0 us [71669.6-81320.8] (n=3) | 0.9723 s [0.8955-1.0085] (n=3) | 0.2164 s [0.2152-0.2166] (n=3) | 934.6 [934.6-934.6] (n=3) | 49768 kB [49632-54428] (n=3) | 49900 kB [49836-54428] (n=3) (window) | 1157 ns [1071-1158] (n=3) per call |
| async-host | 3/3 | 10756 [10548-10960] (n=3) | 1076/s [1055-1096] (n=3) | 58196.0 us [55312.4-59244.5] (n=3) | 67108.9 us [66322.4-67633.2] (n=3) | 72876.0 us [70778.9-72876.0] (n=3) | 74973.2 us [72876.0-76363.8] (n=3) | 75817.8 us [73085.3-76363.8] (n=3) | 0.9289 s [0.9110-0.9463] (n=3) | 0.2097 s [0.2079-0.2103] (n=3) | 923.8 [923.7-923.9] (n=3) | 47240 kB [46872-50780] (n=3) | 47244 kB [46688-51020] (n=3) (window) | 989 ns [979-1172] (n=3) per call |

Note: throughput and latency are the Go driver's; a host request counts as served at handler completion with the response message built, before the host encodes and writes it.

Concurrency observed (maximum per-second sample):

| Entry | Round | Host handlers in flight | Driver outstanding calls | Driver open connections |
| --- | --- | --- | --- | --- |
| falcon-h2+tls | 1 | 0 | 64 | 1 |
| falcon-h2+tls | 2 | 0 | 64 | 1 |
| falcon-h2+tls | 3 | 0 | 64 | 1 |
| falcon-h2 | 1 | 0 | 64 | 1 |
| falcon-h2 | 2 | 0 | 64 | 1 |
| falcon-h2 | 3 | 0 | 64 | 1 |
| async-host+tls | 1 | 0 | 64 | 1 |
| async-host+tls | 2 | 0 | 64 | 1 |
| async-host+tls | 3 | 1 | 64 | 1 |
| async-host | 1 | 0 | 64 | 1 |
| async-host | 2 | 0 | 64 | 1 |
| async-host | 3 | 0 | 64 | 1 |

Order by round: 1: falcon-h2+tls, falcon-h2, go:h2-plain-pooled, async-host+tls, async-host, go:h2-tls-pooled; 2: async-host+tls, go:h2-plain-pooled, falcon-h2+tls, async-host, go:h2-tls-pooled, falcon-h2; 3: go:h2-tls-pooled, async-host+tls, async-host, falcon-h2, go:h2-plain-pooled, falcon-h2+tls

#### host-grpc-64k-c1 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | Host CPU per 1,000 calls | Driver CPU per 1,000 calls | Host allocations per call | Host peak sampled RSS | Host VmHWM | Host checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| async-host | 3/3 | 5276 [5221-5392] (n=3) | 528/s [522-539] (n=3) | 1769.5 us [1744.9-1785.9] (n=3) | 2244.6 us [2146.3-2277.4] (n=3) | 3096.6 us [2965.5-3194.9] (n=3) | - | 5430.2 us [4621.9-32620.0] (n=3) | 1.8292 s [1.7929-1.8344] (n=3) | 0.6569 s [0.6486-0.6579] (n=3) | 1354.9 [1354.8-1354.9] (n=3) | 70320 kB [70096-70364] (n=3) | 70220 kB [70212-70372] (n=3) (window) | 2036 ns [2000-2048] (n=3) per call |
| falcon-h2 | 3/3 | 5212 [5193-5237] (n=3) | 521/s [519-524] (n=3) | 1794.0 us [1785.9-1818.6] (n=3) | 2261.0 us [2261.0-2277.4] (n=3) | 3162.1 us [3047.4-3162.1] (n=3) | - | 6002.4 us [5348.7-6307.9] (n=3) | 1.8568 s [1.8482-1.8674] (n=3) | 0.6541 s [0.6536-0.6550] (n=3) | 1371.0 [1370.9-1371.1] (n=3) | 75008 kB [74172-75964] (n=3) | 74784 kB [74180-75712] (n=3) (window) | 2262 ns [2001-2421] (n=3) per call |

Note: throughput and latency are the Go driver's; a host request counts as served at handler completion with the response message built, before the host encodes and writes it.

Concurrency observed (maximum per-second sample):

| Entry | Round | Host handlers in flight | Driver outstanding calls | Driver open connections |
| --- | --- | --- | --- | --- |
| async-host | 1 | 0 | 1 | 1 |
| async-host | 2 | 0 | 1 | 1 |
| async-host | 3 | 0 | 1 | 1 |
| falcon-h2 | 1 | 0 | 1 | 1 |
| falcon-h2 | 2 | 0 | 1 | 1 |
| falcon-h2 | 3 | 0 | 1 | 1 |

Order by round: 1: async-host, go:h2-plain-pooled, falcon-h2; 2: go:h2-plain-pooled, falcon-h2, async-host; 3: falcon-h2, async-host, go:h2-plain-pooled

#### host-grpc-64k-c8 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | Host CPU per 1,000 calls | Driver CPU per 1,000 calls | Host allocations per call | Host peak sampled RSS | Host VmHWM | Host checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| falcon-h2 | 3/3 | 6492 [6461-6562] (n=3) | 649/s [646-656] (n=3) | 12255.2 us [12058.6-12320.8] (n=3) | 13107.2 us [13107.2-13238.3] (n=3) | 15597.6 us [15073.3-15728.6] (n=3) | - | 26176.4 us [25694.3-26856.2] (n=3) | 1.5411 s [1.5257-1.5479] (n=3) | 0.5217 s [0.5208-0.5371] (n=3) | 1328.0 [1327.4-1328.7] (n=3) | 73996 kB [73604-74828] (n=3) | 74448 kB [73952-74836] (n=3) (window) | 1996 ns [1970-2703] (n=3) per call |
| async-host | 3/3 | 6447 [6438-6620] (n=3) | 645/s [644-662] (n=3) | 12255.2 us [11862.0-12255.2] (n=3) | 13434.9 us [12976.1-13434.9] (n=3) | 15728.6 us [15532.0-18350.1] (n=3) | - | 23766.5 us [23745.0-26038.2] (n=3) | 1.5514 s [1.5107-1.5548] (n=3) | 0.5449 s [0.5282-0.5602] (n=3) | 1328.0 [1314.5-1332.4] (n=3) | 81144 kB [69768-88288] (n=3) | 81384 kB [69928-88000] (n=3) (window) | 2042 ns [1995-2081] (n=3) per call |

Note: throughput and latency are the Go driver's; a host request counts as served at handler completion with the response message built, before the host encodes and writes it.

Concurrency observed (maximum per-second sample):

| Entry | Round | Host handlers in flight | Driver outstanding calls | Driver open connections |
| --- | --- | --- | --- | --- |
| falcon-h2 | 1 | 0 | 8 | 1 |
| falcon-h2 | 2 | 0 | 8 | 1 |
| falcon-h2 | 3 | 0 | 8 | 1 |
| async-host | 1 | 1 | 8 | 1 |
| async-host | 2 | 0 | 8 | 1 |
| async-host | 3 | 0 | 8 | 1 |

Order by round: 1: falcon-h2, async-host, go:h2-plain-pooled; 2: go:h2-plain-pooled, falcon-h2, async-host; 3: async-host, go:h2-plain-pooled, falcon-h2

#### host-grpc-64k-c64 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | Host CPU per 1,000 calls | Driver CPU per 1,000 calls | Host allocations per call | Host peak sampled RSS | Host VmHWM | Host checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| falcon-h2 | 3/3 | 5835 [5728-6081] (n=3) | 584/s [573-608] (n=3) | 108003.3 us [103809.0-110100.5] (n=3) | 119537.7 us [114819.1-122683.4] (n=3) | 126353.4 us [121634.8-132644.9] (n=3) | - | 131032.2 us [124071.4-138991.9] (n=3) | 1.7147 s [1.6436-1.7450] (n=3) | 0.3876 s [0.3812-0.3993] (n=3) | 1334.3 [1334.1-1334.4] (n=3) | 92648 kB [92596-93244] (n=3) | 93068 kB [92404-93084] (n=3) (window) | 2021 ns [1995-2055] (n=3) per call |
| async-host | 3/3 | 5900 [5870-6011] (n=3) | 590/s [587-601] (n=3) | 106430.5 us [104333.3-106954.8] (n=3) | 117964.8 us [116916.2-119013.4] (n=3) | 126353.4 us [125304.8-126353.4] (n=3) | - | 134428.9 us [131622.5-139749.1] (n=3) | 1.6940 s [1.6621-1.7027] (n=3) | 0.3907 s [0.3810-0.3919] (n=3) | 1322.3 [1322.2-1322.5] (n=3) | 88220 kB [88216-97356] (n=3) | 91236 kB [88028-97120] (n=3) (window) | 2021 ns [1996-2137] (n=3) per call |

Note: throughput and latency are the Go driver's; a host request counts as served at handler completion with the response message built, before the host encodes and writes it.

Concurrency observed (maximum per-second sample):

| Entry | Round | Host handlers in flight | Driver outstanding calls | Driver open connections |
| --- | --- | --- | --- | --- |
| falcon-h2 | 1 | 0 | 64 | 1 |
| falcon-h2 | 2 | 0 | 64 | 1 |
| falcon-h2 | 3 | 0 | 64 | 1 |
| async-host | 1 | 1 | 64 | 1 |
| async-host | 2 | 0 | 64 | 1 |
| async-host | 3 | 0 | 64 | 1 |

Order by round: 1: falcon-h2, async-host, go:h2-plain-pooled; 2: async-host, go:h2-plain-pooled, falcon-h2; 3: go:h2-plain-pooled, falcon-h2, async-host

#### host-grpc-1m-c1 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | Host CPU per 1,000 calls | Driver CPU per 1,000 calls | Host allocations per call | Host peak sampled RSS | Host VmHWM | Host checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| async-host | 3/3 | 711 [703-721] (n=3) | 71/s [70-72] (n=3) | 13893.6 us [13697.0-13959.2] (n=3) | 15401.0 us [15204.4-16056.3] (n=3) | - | - | 21637.9 us [21280.3-62048.3] (n=3) | 13.6103 s [13.4251-13.6641] (n=3) | 5.5101 s [5.4684-5.5697] (n=3) | 7446.2 [7445.0-7447.9] (n=3) | 135816 kB [135060-139536] (n=3) | 135524 kB [135128-139288] (n=3) (window) | 20923 ns [20254-21400] (n=3) per call |
| falcon-h2 | 3/3 | 719 [697-730] (n=3) | 72/s [70-73] (n=3) | 13828.1 us [13631.5-14155.8] (n=3) | 15007.7 us [14942.2-15728.6] (n=3) | - | - | 19782.5 us [17909.6-21040.9] (n=3) | 13.5133 s [13.3067-13.9038] (n=3) | 5.4519 s [5.4000-5.5230] (n=3) | 7464.0 [7463.6-7464.3] (n=3) | 111628 kB [111264-112524] (n=3) | 111628 kB [111488-112592] (n=3) (window) | 19918 ns [19557-20870] (n=3) per call |

Note: throughput and latency are the Go driver's; a host request counts as served at handler completion with the response message built, before the host encodes and writes it.

Concurrency observed (maximum per-second sample):

| Entry | Round | Host handlers in flight | Driver outstanding calls | Driver open connections |
| --- | --- | --- | --- | --- |
| async-host | 1 | 0 | 1 | 1 |
| async-host | 2 | 0 | 1 | 1 |
| async-host | 3 | 0 | 1 | 1 |
| falcon-h2 | 1 | 0 | 1 | 1 |
| falcon-h2 | 2 | 0 | 1 | 1 |
| falcon-h2 | 3 | 0 | 1 | 1 |

Order by round: 1: async-host, falcon-h2, go:h2-plain-pooled; 2: go:h2-plain-pooled, async-host, falcon-h2; 3: falcon-h2, go:h2-plain-pooled, async-host

#### host-grpc-1m-c8 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | Host CPU per 1,000 calls | Driver CPU per 1,000 calls | Host allocations per call | Host peak sampled RSS | Host VmHWM | Host checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| async-host | 3/3 | 816 [801-824] (n=3) | 82/s [80-82] (n=3) | 96993.3 us [95420.4-98566.1] (n=3) | 104857.6 us [103809.0-105381.9] (n=3) | - | - | 119777.7 us [118899.0-125056.4] (n=3) | 12.3492 s [12.0825-12.4238] (n=3) | 4.9107 s [4.8685-5.0266] (n=3) | 7379.4 [7364.2-7411.0] (n=3) | 197840 kB [179872-208820] (n=3) | 197840 kB [192896-208824] (n=3) (window) | 19632 ns [19577-20887] (n=3) per call |
| falcon-h2 | 3/3 | 784 [728-786] (n=3) | 78/s [73-79] (n=3) | 100663.3 us [100139.0-110100.5] (n=3) | 110624.8 us [110100.5-119537.7] (n=3) | - | - | 126314.3 us [118581.4-130276.9] (n=3) | 12.8319 s [12.6482-13.7167] (n=3) | 5.0465 s [4.9231-5.0868] (n=3) | 7407.4 [7386.2-7415.9] (n=3) | 188460 kB [180632-196780] (n=3) | 188528 kB [184620-196848] (n=3) (window) | 21312 ns [19894-21371] (n=3) per call |

Note: throughput and latency are the Go driver's; a host request counts as served at handler completion with the response message built, before the host encodes and writes it.

Concurrency observed (maximum per-second sample):

| Entry | Round | Host handlers in flight | Driver outstanding calls | Driver open connections |
| --- | --- | --- | --- | --- |
| async-host | 1 | 0 | 8 | 1 |
| async-host | 2 | 1 | 8 | 1 |
| async-host | 3 | 1 | 8 | 1 |
| falcon-h2 | 1 | 0 | 8 | 1 |
| falcon-h2 | 2 | 0 | 8 | 1 |
| falcon-h2 | 3 | 0 | 8 | 1 |

Order by round: 1: async-host, falcon-h2, go:h2-plain-pooled; 2: go:h2-plain-pooled, async-host, falcon-h2; 3: falcon-h2, go:h2-plain-pooled, async-host

#### host-fresh-connect-1k-c1 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | Host CPU per 1,000 calls | Driver CPU per 1,000 calls | Host allocations per call | Host peak sampled RSS | Host VmHWM | Host checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| falcon-h2 | 3/3 | 6384 [6262-6420] (n=3) | 638/s [626-642] (n=3) | 1425.4 us [1409.0-1450.0] (n=3) | 1859.6 us [1851.4-1957.9] (n=3) | 2523.1 us [2474.0-2621.4] (n=3) | - | 5270.2 us [4225.8-5801.8] (n=3) | 1.5558 s [1.5470-1.5843] (n=3) | 0.5723 s [0.5700-0.5892] (n=3) | 1620.0 [1620.0-1620.0] (n=3) | 49864 kB [49676-50020] (n=3) | 49884 kB [49736-50108] (n=3) (window) | 1010 ns [983-1182] (n=3) per call |
| async-host+tls | 3/3 | 4440 [4298-4482] (n=3) | 444/s [430-448] (n=3) | 2089.0 us [2072.6-2162.7] (n=3) | 2687.0 us [2588.7-2801.7] (n=3) | 3719.2 us [3522.6-3784.7] (n=3) | - | 8054.2 us [6945.4-10342.1] (n=3) | 2.1590 s [2.1462-2.2104] (n=3) | 1.1450 s [1.1407-1.2102] (n=3) | 1601.5 [1601.5-1601.5] (n=3) | 49244 kB [48996-49756] (n=3) | 49344 kB [48984-49820] (n=3) (window) | 1118 ns [1056-1219] (n=3) per call |
| falcon-h1-rack+tls | 3/3 | 6118 [6003-6200] (n=3) | 612/s [600-620] (n=3) | 1507.3 us [1490.9-1531.9] (n=3) | 1900.5 us [1859.6-1982.5] (n=3) | 2703.4 us [2572.3-2883.6] (n=3) | - | 5324.6 us [4806.9-8704.7] (n=3) | 1.4367 s [1.4243-1.4536] (n=3) | 0.8666 s [0.8479-0.8677] (n=3) | 937.0 [936.4-937.7] (n=3) | 53512 kB [53468-53616] (n=3) | 53636 kB [53604-53680] (n=3) (window) | 1052 ns [986-1168] (n=3) per call |
| falcon-h2+tls | 3/3 | 4400 [4302-4422] (n=3) | 440/s [430-442] (n=3) | 2113.5 us [2113.5-2162.7] (n=3) | 2785.3 us [2752.5-2818.0] (n=3) | 3538.9 us [3457.0-3670.0] (n=3) | - | 6711.0 us [5967.3-6749.0] (n=3) | 2.2110 s [2.1951-2.2596] (n=3) | 1.1598 s [1.1494-1.1846] (n=3) | 1644.3 [1644.3-1644.4] (n=3) | 51480 kB [51360-51600] (n=3) | 51496 kB [51428-51744] (n=3) (window) | 1145 ns [1050-1177] (n=3) per call |
| async-host | 3/3 | 6673 [6551-6708] (n=3) | 667/s [655-671] (n=3) | 1351.7 us [1351.7-1384.4] (n=3) | 1728.5 us [1712.1-1818.6] (n=3) | 2490.4 us [2441.2-2588.7] (n=3) | - | 5230.7 us [4139.1-5699.5] (n=3) | 1.4806 s [1.4762-1.5119] (n=3) | 0.5655 s [0.5610-0.5850] (n=3) | 1574.3 [1574.2-1574.3] (n=3) | 47116 kB [46816-47168] (n=3) | 47212 kB [46864-47316] (n=3) (window) | 1048 ns [1035-1059] (n=3) per call |
| falcon-h1+tls | 3/3 | 6453 [6423-6494] (n=3) | 645/s [642-649] (n=3) | 1409.0 us [1392.6-1441.8] (n=3) | 1777.7 us [1753.1-1802.2] (n=3) | 2523.1 us [2523.1-2572.3] (n=3) | - | 7179.3 us [5671.9-63587.4] (n=3) | 1.3391 s [1.3200-1.3579] (n=3) | 0.8549 s [0.8460-0.8689] (n=3) | 868.1 [868.0-868.1] (n=3) | 53948 kB [53528-54416] (n=3) | 54172 kB [53592-54684] (n=3) (window) | 1212 ns [1079-1903] (n=3) per call |
| falcon-h1 | 3/3 | 12667 [12367-12727] (n=3) | 1267/s [1237-1273] (n=3) | 696.3 us [692.2-704.5] (n=3) | 942.1 us [938.0-978.9] (n=3) | 1605.6 us [1605.6-1630.2] (n=3) | 2228.2 us [2129.9-3080.2] (n=3) | 4201.5 us [4154.3-6683.6] (n=3) | 0.7645 s [0.7613-0.7811] (n=3) | 0.2837 s [0.2784-0.2947] (n=3) | 863.4 [863.4-863.5] (n=3) | 51236 kB [51000-51716] (n=3) | 51356 kB [51124-51864] (n=3) (window) | 995 ns [995-1024] (n=3) per call |
| falcon-h1-rack | 3/3 | 11857 [11386-11977] (n=3) | 1186/s [1139-1198] (n=3) | 749.6 us [741.4-774.1] (n=3) | 991.2 us [991.2-1065.0] (n=3) | 1679.4 us [1646.6-1769.5] (n=3) | 2359.3 us [2162.7-2392.1] (n=3) | 3632.2 us [3535.9-4398.1] (n=3) | 0.8378 s [0.8280-0.8719] (n=3) | 0.2818 s [0.2805-0.2925] (n=3) | 942.3 [941.8-942.3] (n=3) | 50988 kB [50636-51128] (n=3) | 51248 kB [50908-51352] (n=3) (window) | 1197 ns [998-1221] (n=3) per call |

Note: throughput and latency are the Go driver's; a host request counts as served at handler completion with the response message built, before the host encodes and writes it.

Concurrency observed (maximum per-second sample):

| Entry | Round | Host handlers in flight | Driver outstanding calls | Driver open connections |
| --- | --- | --- | --- | --- |
| falcon-h2 | 1 | 0 | 1 | 1 |
| falcon-h2 | 2 | 0 | 1 | 1 |
| falcon-h2 | 3 | 0 | 1 | 1 |
| async-host+tls | 1 | 0 | 1 | 1 |
| async-host+tls | 2 | 0 | 1 | 1 |
| async-host+tls | 3 | 0 | 1 | 1 |
| falcon-h1-rack+tls | 1 | 0 | 1 | 1 |
| falcon-h1-rack+tls | 2 | 0 | 1 | 1 |
| falcon-h1-rack+tls | 3 | 0 | 1 | 1 |
| falcon-h2+tls | 1 | 0 | 1 | 1 |
| falcon-h2+tls | 2 | 0 | 1 | 1 |
| falcon-h2+tls | 3 | 0 | 1 | 1 |
| async-host | 1 | 0 | 1 | 1 |
| async-host | 2 | 0 | 1 | 1 |
| async-host | 3 | 0 | 1 | 1 |
| falcon-h1+tls | 1 | 0 | 1 | 1 |
| falcon-h1+tls | 2 | 0 | 1 | 1 |
| falcon-h1+tls | 3 | 0 | 1 | 1 |
| falcon-h1 | 1 | 0 | 1 | 1 |
| falcon-h1 | 2 | 0 | 1 | 1 |
| falcon-h1 | 3 | 0 | 1 | 1 |
| falcon-h1-rack | 1 | 0 | 1 | 1 |
| falcon-h1-rack | 2 | 0 | 1 | 1 |
| falcon-h1-rack | 3 | 0 | 1 | 1 |

Order by round: 1: falcon-h2, async-host+tls, go:h1-tls-per-call, falcon-h1-rack+tls, go:h2-tls-per-call, go:h2-plain-per-call, falcon-h2+tls, go:h1-plain-per-call, async-host, falcon-h1+tls, falcon-h1, falcon-h1-rack; 2: falcon-h1+tls, go:h1-plain-per-call, falcon-h2+tls, go:h2-tls-per-call, async-host, go:h1-tls-per-call, falcon-h1-rack, falcon-h2, falcon-h1, async-host+tls, falcon-h1-rack+tls, go:h2-plain-per-call; 3: async-host+tls, falcon-h2, falcon-h1-rack, async-host, falcon-h1, falcon-h2+tls, go:h2-plain-per-call, falcon-h1+tls, falcon-h1-rack+tls, go:h1-plain-per-call, go:h2-tls-per-call, go:h1-tls-per-call

#### host-fresh-connect-1k-c8 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | Host CPU per 1,000 calls | Driver CPU per 1,000 calls | Host allocations per call | Host peak sampled RSS | Host VmHWM | Host checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| falcon-h1+tls | 3/3 | 8405 [8203-8456] (n=3) | 840/s [820-846] (n=3) | 9240.6 us [9175.0-9437.2] (n=3) | 10682.4 us [10551.3-10879.0] (n=3) | 13631.5 us [12910.6-14876.7] (n=3) | - | 21973.9 us [20771.1-24541.1] (n=3) | 1.1895 s [1.1824-1.2186] (n=3) | 0.7878 s [0.7853-0.7983] (n=3) | 849.2 [849.1-849.2] (n=3) | 56756 kB [56516-58756] (n=3) | 56848 kB [56600-58808] (n=3) (window) | 1070 ns [1006-1091] (n=3) per call |
| falcon-h2+tls | 3/3 | 4492 [4464-4591] (n=3) | 449/s [446-459] (n=3) | 17301.5 us [17039.4-17432.6] (n=3) | 19529.7 us [18743.3-19791.9] (n=3) | 30670.8 us [30408.7-30801.9] (n=3) | - | 35108.2 us [34842.6-35973.1] (n=3) | 2.2260 s [2.1792-2.2399] (n=3) | 1.0583 s [1.0387-1.0626] (n=3) | 1651.2 [1650.4-1651.2] (n=3) | 54952 kB [54528-55264] (n=3) | 55084 kB [54612-55408] (n=3) (window) | 1139 ns [993-1202] (n=3) per call |
| async-host+tls | 3/3 | 4670 [4626-4754] (n=3) | 467/s [463-475] (n=3) | 16646.1 us [16515.1-16908.3] (n=3) | 18874.4 us [18350.1-19136.5] (n=3) | 27394.0 us [27131.9-28442.6] (n=3) | - | 30633.8 us [30336.4-33255.7] (n=3) | 2.1398 s [2.1030-2.1617] (n=3) | 1.0465 s [1.0358-1.0571] (n=3) | 1609.0 [1608.6-1609.1] (n=3) | 52748 kB [52600-53516] (n=3) | 52824 kB [52680-53776] (n=3) (window) | 1041 ns [1022-1161] (n=3) per call |
| falcon-h1 | 3/3 | 13620 [13607-13710] (n=3) | 1362/s [1361-1371] (n=3) | 5636.1 us [5603.3-5668.9] (n=3) | 6815.7 us [6750.2-6848.5] (n=3) | 8388.6 us [7831.6-8454.1] (n=3) | 15401.0 us [15335.4-17432.6] (n=3) | 17366.5 us [16790.1-19570.7] (n=3) | 0.7342 s [0.7289-0.7349] (n=3) | 0.2684 s [0.2666-0.2722] (n=3) | 835.1 [835.1-835.1] (n=3) | 57156 kB [54668-57552] (n=3) | 57432 kB [54712-57704] (n=3) (window) | 1002 ns [996-1182] (n=3) per call |
| falcon-h1-rack | 3/3 | 10923 [10527-11214] (n=3) | 1092/s [1053-1121] (n=3) | 6520.8 us [6488.1-6914.0] (n=3) | 8716.3 us [8650.8-9437.2] (n=3) | 18481.2 us [16318.5-19136.5] (n=3) | 23199.7 us [21102.6-24772.6] (n=3) | 25269.2 us [23271.8-28880.1] (n=3) | 0.9149 s [0.8913-0.9500] (n=3) | 0.2785 s [0.2774-0.2795] (n=3) | 910.1 [910.1-910.1] (n=3) | 97852 kB [88996-98024] (n=3) | 98060 kB [89276-98396] (n=3) (window) | 1017 ns [990-1023] (n=3) per call |
| async-host | 3/3 | 6636 [6418-6745] (n=3) | 664/s [642-674] (n=3) | 11796.5 us [11665.4-11927.6] (n=3) | 13041.7 us [12910.6-14024.7] (n=3) | 22806.5 us [22413.3-23724.0] (n=3) | - | 25264.1 us [24237.5-51826.5] (n=3) | 1.5068 s [1.4829-1.5528] (n=3) | 0.5299 s [0.5253-0.5346] (n=3) | 1575.8 [1575.8-1576.0] (n=3) | 51964 kB [51600-52632] (n=3) | 52108 kB [51744-52900] (n=3) (window) | 1054 ns [1027-1092] (n=3) per call |
| falcon-h2 | 3/3 | 6158 [6158-6210] (n=3) | 616/s [616-621] (n=3) | 12714.0 us [12582.9-12714.0] (n=3) | 14090.2 us [14024.7-14090.2] (n=3) | 24510.5 us [24379.4-24903.7] (n=3) | - | 28570.9 us [27856.0-30324.7] (n=3) | 1.6198 s [1.6100-1.6236] (n=3) | 0.5383 s [0.5367-0.5423] (n=3) | 1618.8 [1618.6-1618.9] (n=3) | 54064 kB [53940-54580] (n=3) | 54256 kB [54168-54956] (n=3) (window) | 1063 ns [991-1128] (n=3) per call |
| falcon-h1-rack+tls | 3/3 | 6837 [6813-6977] (n=3) | 684/s [681-698] (n=3) | 10747.9 us [10682.4-10879.0] (n=3) | 14680.1 us [14549.0-15204.4] (n=3) | 23986.2 us [21626.9-25296.9] (n=3) | - | 31133.6 us [29845.5-34195.2] (n=3) | 1.4623 s [1.4325-1.4684] (n=3) | 0.8049 s [0.7903-0.8079] (n=3) | 921.2 [921.2-921.3] (n=3) | 121304 kB [114068-142776] (n=3) | 121628 kB [114572-144544] (n=3) (window) | 1085 ns [1053-1130] (n=3) per call |

Note: throughput and latency are the Go driver's; a host request counts as served at handler completion with the response message built, before the host encodes and writes it.

Concurrency observed (maximum per-second sample):

| Entry | Round | Host handlers in flight | Driver outstanding calls | Driver open connections |
| --- | --- | --- | --- | --- |
| falcon-h1+tls | 1 | 0 | 8 | 8 |
| falcon-h1+tls | 2 | 0 | 8 | 8 |
| falcon-h1+tls | 3 | 0 | 8 | 8 |
| falcon-h2+tls | 1 | 0 | 8 | 8 |
| falcon-h2+tls | 2 | 0 | 8 | 8 |
| falcon-h2+tls | 3 | 0 | 8 | 8 |
| async-host+tls | 1 | 0 | 8 | 8 |
| async-host+tls | 2 | 0 | 8 | 8 |
| async-host+tls | 3 | 0 | 8 | 8 |
| falcon-h1 | 1 | 0 | 8 | 8 |
| falcon-h1 | 2 | 0 | 8 | 8 |
| falcon-h1 | 3 | 0 | 8 | 8 |
| falcon-h1-rack | 1 | 0 | 8 | 8 |
| falcon-h1-rack | 2 | 0 | 8 | 8 |
| falcon-h1-rack | 3 | 0 | 8 | 8 |
| async-host | 1 | 0 | 8 | 8 |
| async-host | 2 | 0 | 8 | 8 |
| async-host | 3 | 0 | 8 | 8 |
| falcon-h2 | 1 | 0 | 8 | 8 |
| falcon-h2 | 2 | 0 | 8 | 8 |
| falcon-h2 | 3 | 0 | 8 | 8 |
| falcon-h1-rack+tls | 1 | 0 | 8 | 8 |
| falcon-h1-rack+tls | 2 | 0 | 8 | 8 |
| falcon-h1-rack+tls | 3 | 0 | 8 | 8 |

Order by round: 1: falcon-h1+tls, go:h2-tls-per-call, falcon-h2+tls, async-host+tls, go:h2-plain-per-call, falcon-h1, go:h1-plain-per-call, falcon-h1-rack, go:h1-tls-per-call, async-host, falcon-h2, falcon-h1-rack+tls; 2: falcon-h1-rack, go:h1-plain-per-call, async-host+tls, falcon-h1-rack+tls, go:h1-tls-per-call, go:h2-plain-per-call, async-host, falcon-h2, falcon-h1, go:h2-tls-per-call, falcon-h1+tls, falcon-h2+tls; 3: go:h2-plain-per-call, falcon-h1-rack+tls, go:h2-tls-per-call, go:h1-plain-per-call, falcon-h2, falcon-h1-rack, falcon-h2+tls, go:h1-tls-per-call, falcon-h1+tls, async-host+tls, falcon-h1, async-host

#### host-fresh-grpc-1k-c1 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | Host CPU per 1,000 calls | Driver CPU per 1,000 calls | Host allocations per call | Host peak sampled RSS | Host VmHWM | Host checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| falcon-h2+tls | 3/3 | 3756 [3704-3865] (n=3) | 376/s [370-386] (n=3) | 2490.4 us [2441.2-2539.5] (n=3) | 3194.9 us [3063.8-3244.0] (n=3) | 3981.3 us [3735.6-4063.2] (n=3) | - | 8373.8 us [7236.5-8984.8] (n=3) | 2.6001 s [2.5085-2.6309] (n=3) | 1.2217 s [1.2186-1.2381] (n=3) | 1946.4 [1946.4-1946.5] (n=3) | 51024 kB [50936-51172] (n=3) | 51112 kB [51080-51232] (n=3) (window) | 1155 ns [1124-1168] (n=3) per call |
| falcon-h2 | 3/3 | 5236 [5209-5401] (n=3) | 524/s [521-540] (n=3) | 1769.5 us [1712.1-1777.7] (n=3) | 2342.9 us [2228.2-2359.3] (n=3) | 2900.0 us [2801.7-2900.0] (n=3) | - | 4859.4 us [4835.7-5829.3] (n=3) | 1.9014 s [1.8427-1.9090] (n=3) | 0.6434 s [0.6423-0.6484] (n=3) | 1921.1 [1920.9-1921.1] (n=3) | 49560 kB [49224-49956] (n=3) | 49752 kB [49392-50012] (n=3) (window) | 994 ns [986-995] (n=3) per call |
| async-host+tls | 3/3 | 3781 [3747-3782] (n=3) | 378/s [375-378] (n=3) | 2490.4 us [2474.0-2490.4] (n=3) | 3178.5 us [3162.1-3227.6] (n=3) | 4128.8 us [4030.5-4227.1] (n=3) | - | 8501.3 us [7189.5-10327.5] (n=3) | 2.5462 s [2.5338-2.5643] (n=3) | 1.2297 s [1.2264-1.2471] (n=3) | 1902.8 [1902.8-1902.9] (n=3) | 48704 kB [48668-48948] (n=3) | 48852 kB [48824-49112] (n=3) (window) | 1191 ns [1142-1199] (n=3) per call |
| async-host | 3/3 | 5602 [5443-5605] (n=3) | 560/s [544-560] (n=3) | 1638.4 us [1638.4-1703.9] (n=3) | 2015.2 us [1998.8-2129.9] (n=3) | 2703.4 us [2670.6-2834.4] (n=3) | - | 5093.6 us [4275.9-5134.2] (n=3) | 1.7753 s [1.7746-1.8278] (n=3) | 0.6362 s [0.6346-0.6363] (n=3) | 1874.3 [1874.2-1874.5] (n=3) | 46680 kB [46404-46756] (n=3) | 46832 kB [46480-46884] (n=3) (window) | 985 ns [982-1042] (n=3) per call |

Note: throughput and latency are the Go driver's; a host request counts as served at handler completion with the response message built, before the host encodes and writes it.

Concurrency observed (maximum per-second sample):

| Entry | Round | Host handlers in flight | Driver outstanding calls | Driver open connections |
| --- | --- | --- | --- | --- |
| falcon-h2+tls | 1 | 0 | 1 | 1 |
| falcon-h2+tls | 2 | 0 | 1 | 1 |
| falcon-h2+tls | 3 | 0 | 1 | 1 |
| falcon-h2 | 1 | 0 | 1 | 1 |
| falcon-h2 | 2 | 0 | 1 | 1 |
| falcon-h2 | 3 | 0 | 1 | 1 |
| async-host+tls | 1 | 0 | 1 | 1 |
| async-host+tls | 2 | 0 | 1 | 1 |
| async-host+tls | 3 | 0 | 1 | 1 |
| async-host | 1 | 0 | 1 | 1 |
| async-host | 2 | 0 | 1 | 1 |
| async-host | 3 | 0 | 1 | 1 |

Order by round: 1: go:h2-plain-per-call, falcon-h2+tls, falcon-h2, go:h2-tls-per-call, async-host+tls, async-host; 2: falcon-h2+tls, async-host, go:h2-tls-per-call, async-host+tls, falcon-h2, go:h2-plain-per-call; 3: falcon-h2, go:h2-tls-per-call, falcon-h2+tls, async-host, go:h2-plain-per-call, async-host+tls

#### host-fresh-grpc-1k-c8 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | Host CPU per 1,000 calls | Driver CPU per 1,000 calls | Host allocations per call | Host peak sampled RSS | Host VmHWM | Host checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| falcon-h2+tls | 3/3 | 3648 [3574-3775] (n=3) | 365/s [357-378] (n=3) | 21102.6 us [20185.1-21495.8] (n=3) | 24379.4 us [23593.0-24772.6] (n=3) | 35127.3 us [34340.9-36438.0] (n=3) | - | 42589.3 us [38437.8-42696.0] (n=3) | 2.7394 s [2.6492-2.7975] (n=3) | 1.1497 s [1.1059-1.1709] (n=3) | 1949.0 [1949.0-1950.3] (n=3) | 55992 kB [55940-56152] (n=3) | 56064 kB [56052-56208] (n=3) (window) | 1101 ns [1057-1114] (n=3) per call |
| async-host | 3/3 | 5211 [5185-5401] (n=3) | 521/s [518-540] (n=3) | 15007.7 us [14417.9-15007.7] (n=3) | 17039.4 us [16056.3-17170.4] (n=3) | 23593.0 us [22544.4-25559.0] (n=3) | - | 30982.1 us [29846.5-34243.7] (n=3) | 1.9190 s [1.8507-1.9278] (n=3) | 0.6094 s [0.6015-0.6166] (n=3) | 1876.1 [1875.5-1876.3] (n=3) | 58196 kB [57664-58260] (n=3) | 58312 kB [58100-58340] (n=3) (window) | 1039 ns [1019-1225] (n=3) per call |
| falcon-h2 | 3/3 | 4819 [4748-4833] (n=3) | 482/s [475-483] (n=3) | 16056.3 us [16056.3-16252.9] (n=3) | 18087.9 us [17956.9-18350.1] (n=3) | 29360.1 us [29098.0-29491.2] (n=3) | - | 34420.6 us [34407.6-34976.9] (n=3) | 2.0721 s [2.0679-2.1058] (n=3) | 0.6204 s [0.6164-0.6296] (n=3) | 1915.7 [1915.7-1916.8] (n=3) | 53920 kB [53576-53936] (n=3) | 54028 kB [53696-54264] (n=3) (window) | 1040 ns [988-1713] (n=3) per call |
| async-host+tls | 3/3 | 4034 [3949-4120] (n=3) | 403/s [395-412] (n=3) | 19529.7 us [19136.5-19922.9] (n=3) | 21758.0 us [20971.5-22151.2] (n=3) | 25821.2 us [24903.7-30277.6] (n=3) | - | 35607.1 us [32643.8-39926.4] (n=3) | 2.4775 s [2.4267-2.5305] (n=3) | 1.1300 s [1.1248-1.1402] (n=3) | 1909.9 [1909.8-1910.0] (n=3) | 58380 kB [58264-58748] (n=3) | 58552 kB [58448-58832] (n=3) (window) | 1043 ns [1004-1056] (n=3) per call |

Note: throughput and latency are the Go driver's; a host request counts as served at handler completion with the response message built, before the host encodes and writes it.

Concurrency observed (maximum per-second sample):

| Entry | Round | Host handlers in flight | Driver outstanding calls | Driver open connections |
| --- | --- | --- | --- | --- |
| falcon-h2+tls | 1 | 0 | 8 | 8 |
| falcon-h2+tls | 2 | 0 | 8 | 8 |
| falcon-h2+tls | 3 | 0 | 8 | 8 |
| async-host | 1 | 0 | 8 | 8 |
| async-host | 2 | 0 | 8 | 8 |
| async-host | 3 | 0 | 8 | 8 |
| falcon-h2 | 1 | 0 | 8 | 8 |
| falcon-h2 | 2 | 0 | 8 | 8 |
| falcon-h2 | 3 | 0 | 8 | 8 |
| async-host+tls | 1 | 0 | 8 | 8 |
| async-host+tls | 2 | 0 | 8 | 8 |
| async-host+tls | 3 | 0 | 8 | 8 |

Order by round: 1: go:h2-tls-per-call, falcon-h2+tls, async-host, falcon-h2, go:h2-plain-per-call, async-host+tls; 2: async-host, falcon-h2, async-host+tls, go:h2-plain-per-call, go:h2-tls-per-call, falcon-h2+tls; 3: falcon-h2, async-host, go:h2-plain-per-call, async-host+tls, falcon-h2+tls, go:h2-tls-per-call

#### host-yjit-connect-1k-c1 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | Host CPU per 1,000 calls | Driver CPU per 1,000 calls | Host allocations per call | Host peak sampled RSS | Host VmHWM | Host checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| falcon-h1 | 3/3 | 30344 [29691-30449] (n=3) | 3034/s [2969-3045] (n=3) | 294.9 us [294.9-303.1] (n=3) | 407.6 us [405.5-413.7] (n=3) | 1044.5 us [1028.1-1065.0] (n=3) | 1359.9 us [1327.1-1474.6] (n=3) | 3367.5 us [3317.3-4771.1] (n=3) | 0.2747 s [0.2737-0.2811] (n=3) | 0.1200 s [0.1193-0.1218] (n=3) | 571.1 [571.1-571.1] (n=3) | 57052 kB [56608-57664] (n=3) | 57200 kB [56588-57852] (n=3) (window) | 1574 ns [1458-1637] (n=3) per call |
| falcon-h1-rack | 3/3 | 26291 [26255-26520] (n=3) | 2629/s [2626-2652] (n=3) | 337.9 us [335.9-342.0] (n=3) | 479.2 us [477.2-481.3] (n=3) | 1105.9 us [1089.5-1114.1] (n=3) | 1482.8 us [1359.9-1605.6] (n=3) | 3545.1 us [3465.1-3801.2] (n=3) | 0.3372 s [0.3362-0.3396] (n=3) | 0.1220 s [0.1207-0.1224] (n=3) | 649.1 [649.1-649.1] (n=3) | 57016 kB [56968-57148] (n=3) | 57132 kB [56936-57576] (n=3) (window) | 1507 ns [1414-1551] (n=3) per call |
| async-host | 3/3 | 21923 [21791-22101] (n=3) | 2192/s [2179-2210] (n=3) | 413.7 us [413.7-413.7] (n=3) | 561.2 us [557.1-569.3] (n=3) | 1171.5 us [1171.5-1187.8] (n=3) | 1556.5 us [1458.2-1597.4] (n=3) | 3587.0 us [3437.0-20180.2] (n=3) | 0.4057 s [0.4043-0.4078] (n=3) | 0.2225 s [0.2206-0.2231] (n=3) | 666.5 [666.5-666.5] (n=3) | 53456 kB [53380-53716] (n=3) | 53608 kB [53180-53780] (n=3) (window) | 1551 ns [1407-1596] (n=3) per call |
| falcon-h2 | 3/3 | 21219 [21085-21433] (n=3) | 2122/s [2108-2143] (n=3) | 423.9 us [423.9-428.0] (n=3) | 577.5 us [573.4-581.6] (n=3) | 1196.0 us [1196.0-1212.4] (n=3) | 1630.2 us [1433.6-1663.0] (n=3) | 3962.0 us [3287.6-4005.1] (n=3) | 0.4237 s [0.4188-0.4260] (n=3) | 0.2242 s [0.2232-0.2256] (n=3) | 681.5 [681.5-681.5] (n=3) | 56084 kB [55860-56876] (n=3) | 56148 kB [55940-56852] (n=3) (window) | 1423 ns [1413-1434] (n=3) per call |

Note: throughput and latency are the Go driver's; a host request counts as served at handler completion with the response message built, before the host encodes and writes it.

Concurrency observed (maximum per-second sample):

| Entry | Round | Host handlers in flight | Driver outstanding calls | Driver open connections |
| --- | --- | --- | --- | --- |
| falcon-h1 | 1 | 0 | 1 | 1 |
| falcon-h1 | 2 | 0 | 1 | 1 |
| falcon-h1 | 3 | 0 | 1 | 1 |
| falcon-h1-rack | 1 | 0 | 1 | 1 |
| falcon-h1-rack | 2 | 0 | 1 | 1 |
| falcon-h1-rack | 3 | 0 | 1 | 1 |
| async-host | 1 | 0 | 1 | 1 |
| async-host | 2 | 0 | 1 | 1 |
| async-host | 3 | 0 | 1 | 1 |
| falcon-h2 | 1 | 0 | 1 | 1 |
| falcon-h2 | 2 | 0 | 1 | 1 |
| falcon-h2 | 3 | 0 | 1 | 1 |

Order by round: 1: falcon-h1, falcon-h1-rack, async-host, falcon-h2; 2: falcon-h2, async-host, falcon-h1-rack, falcon-h1; 3: falcon-h1-rack, falcon-h2, falcon-h1, async-host

#### host-yjit-connect-1k-c8 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | Host CPU per 1,000 calls | Driver CPU per 1,000 calls | Host allocations per call | Host peak sampled RSS | Host VmHWM | Host checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| falcon-h1-rack | 3/3 | 35604 [35160-37319] (n=3) | 3560/s [3516-3732] (n=3) | 2064.4 us [2056.2-2097.2] (n=3) | 2801.7 us [2523.1-2965.5] (n=3) | 4718.6 us [3637.2-5046.3] (n=3) | 9764.9 us [9109.5-10879.0] (n=3) | 14154.2 us [13590.1-14769.7] (n=3) | 0.2806 s [0.2676-0.2835] (n=3) | 0.0828 s [0.0826-0.0846] (n=3) | 623.7 [623.6-623.7] (n=3) | 71668 kB [69484-73736] (n=3) | 72112 kB [70788-75824] (n=3) (window) | 1446 ns [1403-1447] (n=3) per call |
| falcon-h2 | 3/3 | 31761 [31222-32121] (n=3) | 3176/s [3122-3212] (n=3) | 2408.4 us [2375.7-2424.8] (n=3) | 3129.3 us [3014.7-3244.0] (n=3) | 3915.8 us [3751.9-3948.5] (n=3) | 5210.1 us [4653.1-5406.7] (n=3) | 10632.7 us [7102.2-11486.5] (n=3) | 0.3147 s [0.3111-0.3200] (n=3) | 0.1503 s [0.1482-0.1509] (n=3) | 655.2 [655.1-655.2] (n=3) | 60876 kB [60696-65536] (n=3) | 60984 kB [60784-65428] (n=3) (window) | 1620 ns [1408-1728] (n=3) per call |
| async-host | 3/3 | 32576 [32209-33053] (n=3) | 3258/s [3221-3305] (n=3) | 2342.9 us [2293.8-2375.7] (n=3) | 3162.1 us [3129.3-3211.3] (n=3) | 3850.2 us [3768.3-3981.3] (n=3) | 4849.7 us [4587.5-5210.1] (n=3) | 8572.4 us [5720.8-9186.5] (n=3) | 0.3069 s [0.3026-0.3103] (n=3) | 0.1534 s [0.1489-0.1546] (n=3) | 642.1 [642.1-642.2] (n=3) | 60264 kB [57976-63308] (n=3) | 60352 kB [57996-63440] (n=3) (window) | 1515 ns [1424-1634] (n=3) per call |
| falcon-h1 | 3/3 | 45005 [44586-45612] (n=3) | 4500/s [4459-4561] (n=3) | 1671.2 us [1630.2-1687.6] (n=3) | 2359.3 us [2342.9-2375.7] (n=3) | 3162.1 us [3096.6-3194.9] (n=3) | 4489.2 us [3932.2-4620.3] (n=3) | 8492.2 us [6117.2-10540.6] (n=3) | 0.2215 s [0.2190-0.2241] (n=3) | 0.0811 s [0.0799-0.0812] (n=3) | 553.8 [553.7-553.8] (n=3) | 68448 kB [64124-68588] (n=3) | 68388 kB [64232-68892] (n=3) (window) | 1436 ns [1399-1691] (n=3) per call |

Note: throughput and latency are the Go driver's; a host request counts as served at handler completion with the response message built, before the host encodes and writes it.

Concurrency observed (maximum per-second sample):

| Entry | Round | Host handlers in flight | Driver outstanding calls | Driver open connections |
| --- | --- | --- | --- | --- |
| falcon-h1-rack | 1 | 0 | 8 | 8 |
| falcon-h1-rack | 2 | 0 | 8 | 8 |
| falcon-h1-rack | 3 | 0 | 8 | 8 |
| falcon-h2 | 1 | 0 | 8 | 1 |
| falcon-h2 | 2 | 0 | 8 | 1 |
| falcon-h2 | 3 | 0 | 8 | 1 |
| async-host | 1 | 1 | 8 | 1 |
| async-host | 2 | 0 | 8 | 1 |
| async-host | 3 | 0 | 8 | 1 |
| falcon-h1 | 1 | 0 | 8 | 8 |
| falcon-h1 | 2 | 1 | 8 | 8 |
| falcon-h1 | 3 | 0 | 8 | 8 |

Order by round: 1: falcon-h1-rack, falcon-h2, async-host, falcon-h1; 2: async-host, falcon-h1, falcon-h2, falcon-h1-rack; 3: falcon-h1, async-host, falcon-h1-rack, falcon-h2

#### host-yjit-grpc-1k-c1 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | Host CPU per 1,000 calls | Driver CPU per 1,000 calls | Host allocations per call | Host peak sampled RSS | Host VmHWM | Host checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| async-host | 3/3 | 15060 [14775-15066] (n=3) | 1506/s [1478-1507] (n=3) | 606.2 us [606.2-614.4] (n=3) | 819.2 us [806.9-831.5] (n=3) | 1499.1 us [1441.8-1523.7] (n=3) | 2015.2 us [1974.3-2228.2] (n=3) | 3668.3 us [3310.0-5520.7] (n=3) | 0.6191 s [0.6176-0.6301] (n=3) | 0.2895 s [0.2890-0.2936] (n=3) | 952.9 [952.9-952.9] (n=3) | 55704 kB [55448-56152] (n=3) | 55732 kB [55552-56088] (n=3) (window) | 1513 ns [1457-1583] (n=3) per call |
| falcon-h2 | 3/3 | 14743 [14694-14858] (n=3) | 1474/s [1469-1486] (n=3) | 614.4 us [606.2-618.5] (n=3) | 835.6 us [831.5-843.8] (n=3) | 1548.3 us [1531.9-1572.9] (n=3) | 2113.5 us [1900.5-2474.0] (n=3) | 5847.8 us [3871.1-5994.8] (n=3) | 0.6360 s [0.6286-0.6376] (n=3) | 0.2912 s [0.2907-0.2917] (n=3) | 968.9 [968.9-968.9] (n=3) | 63400 kB [62760-64156] (n=3) | 63124 kB [62900-64316] (n=3) (window) | 1550 ns [1431-1653] (n=3) per call |

Note: throughput and latency are the Go driver's; a host request counts as served at handler completion with the response message built, before the host encodes and writes it.

Concurrency observed (maximum per-second sample):

| Entry | Round | Host handlers in flight | Driver outstanding calls | Driver open connections |
| --- | --- | --- | --- | --- |
| async-host | 1 | 0 | 1 | 1 |
| async-host | 2 | 0 | 1 | 1 |
| async-host | 3 | 0 | 1 | 1 |
| falcon-h2 | 1 | 0 | 1 | 1 |
| falcon-h2 | 2 | 0 | 1 | 1 |
| falcon-h2 | 3 | 0 | 1 | 1 |

Order by round: 1: async-host, falcon-h2; 2: falcon-h2, async-host; 3: falcon-h2, async-host

#### host-yjit-grpc-1k-c8 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | Host CPU per 1,000 calls | Driver CPU per 1,000 calls | Host allocations per call | Host peak sampled RSS | Host VmHWM | Host checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| async-host | 3/3 | 20748 [20485-21256] (n=3) | 2075/s [2048-2126] (n=3) | 3719.2 us [3653.6-3751.9] (n=3) | 4653.1 us [4587.5-4685.8] (n=3) | 5439.5 us [5275.6-5668.9] (n=3) | 8650.8 us [6225.9-14352.4] (n=3) | 16239.9 us [7640.4-17594.1] (n=3) | 0.4813 s [0.4703-0.4882] (n=3) | 0.1967 s [0.1939-0.1978] (n=3) | 923.3 [923.3-923.3] (n=3) | 57864 kB [55444-57976] (n=3) | 57952 kB [55444-58056] (n=3) (window) | 1605 ns [1388-1634] (n=3) per call |
| falcon-h2 | 3/3 | 20083 [20035-20508] (n=3) | 2008/s [2004-2051] (n=3) | 3850.2 us [3784.7-3866.6] (n=3) | 4849.7 us [4718.6-4882.4] (n=3) | 5734.4 us [5636.1-5898.2] (n=3) | 7405.6 us [6553.6-9830.4] (n=3) | 11728.0 us [7797.9-13976.4] (n=3) | 0.4980 s [0.4871-0.4980] (n=3) | 0.1974 s [0.1963-0.1996] (n=3) | 935.6 [935.6-935.6] (n=3) | 61812 kB [61712-62648] (n=3) | 61752 kB [61608-62676] (n=3) (window) | 1439 ns [1379-1564] (n=3) per call |

Note: throughput and latency are the Go driver's; a host request counts as served at handler completion with the response message built, before the host encodes and writes it.

Concurrency observed (maximum per-second sample):

| Entry | Round | Host handlers in flight | Driver outstanding calls | Driver open connections |
| --- | --- | --- | --- | --- |
| async-host | 1 | 0 | 8 | 1 |
| async-host | 2 | 0 | 8 | 1 |
| async-host | 3 | 0 | 8 | 1 |
| falcon-h2 | 1 | 1 | 8 | 1 |
| falcon-h2 | 2 | 0 | 8 | 1 |
| falcon-h2 | 3 | 0 | 8 | 1 |

Order by round: 1: async-host, falcon-h2; 2: falcon-h2, async-host; 3: falcon-h2, async-host

### Go references

Each reference shows what loopback, this machine and the harness allowed for one wire topology with the Go peer on both sides. It says nothing about which side set a Ruby run's pace and suppresses no comparison.

| Group | Reference | Passed | Throughput | p50 | p99 | max |
| --- | --- | --- | --- | --- | --- | --- |
| host-connect-16b-c1 | go:h1-plain-pooled | 3 | 7252/s [7173-7373] (n=3) | 130.6 us [129.5-133.1] (n=3) | 214.0 us [205.8-219.1] (n=3) | 3148.8 us [2964.8-3170.1] (n=3) |
| host-connect-16b-c1 | go:h2-plain-pooled | 3 | 5103/s [5036-5116] (n=3) | 188.4 us [186.4-189.4] (n=3) | 325.6 us [319.5-327.7] (n=3) | 4460.2 us [4160.9-5663.0] (n=3) |
| host-connect-16b-c8 | go:h1-plain-pooled | 3 | 25811/s [25511-25861] (n=3) | 232.4 us [231.4-233.5] (n=3) | 2490.4 us [2424.8-2654.2] (n=3) | 14503.0 us [11896.9-19407.7] (n=3) |
| host-connect-16b-c8 | go:h2-plain-pooled | 3 | 15994/s [15907-16100] (n=3) | 460.8 us [458.8-460.8] (n=3) | 1204.2 us [1171.5-1278.0] (n=3) | 9742.7 us [7449.2-55974.6] (n=3) |
| host-connect-16b-c64 | go:h1-plain-pooled | 3 | 37771/s [37245-38821] (n=3) | 1376.3 us [1351.7-1384.4] (n=3) | 6651.9 us [6455.3-6946.8] (n=3) | 23518.6 us [22472.0-25488.3] (n=3) |
| host-connect-16b-c64 | go:h2-plain-pooled | 3 | 21509/s [21220-21733] (n=3) | 2834.4 us [2818.0-2834.4] (n=3) | 7012.4 us [7012.4-7405.6] (n=3) | 14407.1 us [13826.7-100492.8] (n=3) |
| host-connect-1k-c1 | go:h1-plain-pooled | 5 | 7051/s [6996-7128] (n=5) | 136.2 us [134.1-137.2] (n=5) | 221.2 us [218.1-223.2] (n=5) | 4596.0 us [3246.9-6686.7] (n=5) |
| host-connect-1k-c1 | go:h2-plain-pooled | 5 | 4805/s [4723-4951] (n=5) | 201.7 us [195.6-203.8] (n=5) | 344.1 us [335.9-358.4] (n=5) | 3493.1 us [3053.2-4748.8] (n=5) |
| host-connect-1k-c1 | go:h1-tls-pooled | 5 | 6561/s [6536-6706] (n=5) | 146.4 us [142.3-147.5] (n=5) | 236.5 us [228.4-245.8] (n=5) | 3939.4 us [3012.1-5795.6] (n=5) |
| host-connect-1k-c1 | go:h2-tls-pooled | 5 | 4627/s [4550-4712] (n=5) | 207.9 us [204.8-210.9] (n=5) | 354.3 us [344.1-378.9] (n=5) | 4016.2 us [3115.7-5528.9] (n=5) |
| host-connect-1k-c8 | go:h1-plain-pooled | 5 | 24662/s [24521-25046] (n=5) | 244.7 us [240.6-246.8] (n=5) | 2523.1 us [2474.0-2555.9] (n=5) | 11732.4 us [11087.7-20884.8] (n=5) |
| host-connect-1k-c8 | go:h2-plain-pooled | 5 | 14153/s [13997-14195] (n=5) | 518.1 us [518.1-520.2] (n=5) | 1384.4 us [1351.7-1482.8] (n=5) | 7196.8 us [6810.1-11346.4] (n=5) |
| host-connect-1k-c8 | go:h1-tls-pooled | 5 | 22816/s [22759-22987] (n=5) | 260.1 us [258.0-260.1] (n=5) | 2981.9 us [2801.7-3063.8] (n=5) | 11904.1 us [10700.7-16580.2] (n=5) |
| host-connect-1k-c8 | go:h2-tls-pooled | 5 | 14293/s [14082-14343] (n=5) | 514.0 us [512.0-518.1] (n=5) | 1376.3 us [1368.1-1417.2] (n=5) | 7834.4 us [6851.1-26279.5] (n=5) |
| host-connect-1k-c64 | go:h1-plain-pooled | 5 | 36342/s [35472-36598] (n=5) | 1441.8 us [1417.2-1458.2] (n=5) | 6881.3 us [6848.5-7209.0] (n=5) | 19938.8 us [19830.2-23241.7] (n=5) |
| host-connect-1k-c64 | go:h2-plain-pooled | 5 | 17876/s [17707-17893] (n=5) | 3457.0 us [3407.9-3457.0] (n=5) | 8028.2 us [8028.2-8323.1] (n=5) | 14016.3 us [13269.1-21891.1] (n=5) |
| host-connect-1k-c64 | go:h1-tls-pooled | 5 | 32927/s [32492-34318] (n=5) | 1597.4 us [1548.3-1613.8] (n=5) | 7274.5 us [7045.1-7471.1] (n=5) | 18268.6 us [16764.3-30756.7] (n=5) |
| host-connect-1k-c64 | go:h2-tls-pooled | 5 | 20468/s [20202-20617] (n=5) | 3014.7 us [2981.9-3047.4] (n=5) | 7143.4 us [7143.4-7340.0] (n=5) | 14405.0 us [13178.3-15244.2] (n=5) |
| host-connect-64k-c1 | go:h1-plain-pooled | 3 | 4747/s [4566-4850] (n=3) | 194.6 us [190.5-199.7] (n=3) | 430.1 us [407.6-473.1] (n=3) | 6037.2 us [4990.4-6582.7] (n=3) |
| host-connect-64k-c1 | go:h2-plain-pooled | 3 | 3146/s [3059-3245] (n=3) | 301.1 us [290.8-301.1] (n=3) | 614.4 us [598.0-684.0] (n=3) | 4207.6 us [3380.2-24851.2] (n=3) |
| host-connect-64k-c8 | go:h1-plain-pooled | 3 | 13597/s [13436-13746] (n=3) | 458.8 us [452.6-462.8] (n=3) | 2867.2 us [2555.9-2965.5] (n=3) | 15751.6 us [8525.2-19504.3] (n=3) |
| host-connect-64k-c8 | go:h2-plain-pooled | 3 | 7456/s [7447-7645] (n=3) | 962.6 us [958.5-991.2] (n=3) | 2523.1 us [2474.0-2539.5] (n=3) | 13240.2 us [7396.5-262367.9] (n=3) |
| host-connect-64k-c64 | go:h1-plain-pooled | 3 | 14915/s [14762-14977] (n=3) | 3833.9 us [3817.5-3866.6] (n=3) | 12648.4 us [12582.9-12910.6] (n=3) | 30093.7 us [27955.5-35477.9] (n=3) |
| host-connect-64k-c64 | go:h2-plain-pooled | 3 | 8180/s [8061-8270] (n=3) | 7176.2 us [7110.7-7209.0] (n=3) | 20840.4 us [19791.9-21233.7] (n=3) | 47030.0 us [40770.9-50001.4] (n=3) |
| host-connect-1m-c1 | go:h1-plain-pooled | 3 | 754/s [739-758] (n=3) | 1237.0 us [1212.4-1269.8] (n=3) | 2703.4 us [2687.0-2752.5] (n=3) | 6681.2 us [6635.9-9963.7] (n=3) |
| host-connect-1m-c1 | go:h2-plain-pooled | 3 | 544/s [544-546] (n=3) | 1736.7 us [1728.5-1744.9] (n=3) | 3637.2 us [3588.1-3817.5] (n=3) | 7311.9 us [6932.6-7773.1] (n=3) |
| host-connect-1m-c8 | go:h1-plain-pooled | 3 | 1454/s [1447-1467] (n=3) | 5079.0 us [5013.5-5111.8] (n=3) | 13566.0 us [13434.9-13631.5] (n=3) | 26032.3 us [24813.7-28372.7] (n=3) |
| host-connect-1m-c8 | go:h2-plain-pooled | 3 | 794/s [790-811] (n=3) | 9371.6 us [9240.6-9437.2] (n=3) | 23593.0 us [22675.5-24510.5] (n=3) | 40547.8 us [31034.2-125679.4] (n=3) |
| host-grpc-16b-c1 | go:h2-plain-pooled | 3 | 5984/s [5929-6094] (n=3) | 160.8 us [157.7-162.8] (n=3) | 272.4 us [260.1-272.4] (n=3) | 3453.8 us [3015.7-5493.0] (n=3) |
| host-grpc-16b-c8 | go:h2-plain-pooled | 3 | 19560/s [19427-19621] (n=3) | 376.8 us [376.8-376.8] (n=3) | 1237.0 us [1228.8-1286.1] (n=3) | 9728.2 us [9132.3-13285.9] (n=3) |
| host-grpc-16b-c64 | go:h2-plain-pooled | 3 | 25655/s [25496-25701] (n=3) | 2310.1 us [2293.8-2326.5] (n=3) | 7110.7 us [6979.6-7110.7] (n=3) | 16328.8 us [13393.9-23491.2] (n=3) |
| host-grpc-1k-c1 | go:h2-plain-pooled | 3 | 5815/s [5811-5880] (n=3) | 164.9 us [163.8-165.9] (n=3) | 274.4 us [274.4-278.5] (n=3) | 3827.7 us [3539.2-4963.5] (n=3) |
| host-grpc-1k-c1 | go:h2-tls-pooled | 3 | 5682/s [5582-5731] (n=3) | 169.0 us [165.9-171.0] (n=3) | 286.7 us [280.6-305.2] (n=3) | 3604.9 us [3291.5-15015.8] (n=3) |
| host-grpc-1k-c8 | go:h2-plain-pooled | 3 | 16763/s [16742-16863] (n=3) | 438.3 us [438.3-438.3] (n=3) | 1450.0 us [1433.6-1466.4] (n=3) | 8402.2 us [8213.0-11150.9] (n=3) |
| host-grpc-1k-c8 | go:h2-tls-pooled | 3 | 16998/s [16994-16998] (n=3) | 432.1 us [430.1-432.1] (n=3) | 1409.0 us [1302.5-1458.2] (n=3) | 7912.9 us [6886.6-8938.8] (n=3) |
| host-grpc-1k-c64 | go:h2-plain-pooled | 3 | 21656/s [21480-21697] (n=3) | 2818.0 us [2801.7-2834.4] (n=3) | 7569.4 us [7536.6-7602.2] (n=3) | 14695.7 us [12984.2-14699.9] (n=3) |
| host-grpc-1k-c64 | go:h2-tls-pooled | 3 | 21577/s [21485-21636] (n=3) | 2867.2 us [2850.8-2867.2] (n=3) | 7536.6 us [7471.1-7569.4] (n=3) | 13805.2 us [12559.6-14463.2] (n=3) |
| host-grpc-64k-c1 | go:h2-plain-pooled | 3 | 2795/s [2738-2803] (n=3) | 342.0 us [342.0-346.1] (n=3) | 602.1 us [585.7-626.7] (n=3) | 3853.3 us [3759.7-40305.6] (n=3) |
| host-grpc-64k-c8 | go:h2-plain-pooled | 3 | 5631/s [5588-5671] (n=3) | 1327.1 us [1310.7-1335.3] (n=3) | 3784.7 us [3637.2-3866.6] (n=3) | 10466.9 us [8068.8-11764.4] (n=3) |
| host-grpc-64k-c64 | go:h2-plain-pooled | 3 | 5706/s [5652-5774] (n=3) | 11141.1 us [11075.6-11206.7] (n=3) | 22020.1 us [20971.5-23724.0] (n=3) | 43028.6 us [39154.6-43953.3] (n=3) |
| host-grpc-1m-c1 | go:h2-plain-pooled | 3 | 430/s [429-442] (n=3) | 2261.0 us [2195.5-2261.0] (n=3) | 3670.0 us [3637.2-3686.4] (n=3) | 7695.2 us [5031.8-8514.6] (n=3) |
| host-grpc-1m-c8 | go:h2-plain-pooled | 3 | 636/s [631-652] (n=3) | 11927.6 us [11927.6-11993.1] (n=3) | 26476.5 us [25034.8-28442.6] (n=3) | 37480.2 us [33949.1-45774.2] (n=3) |
| host-fresh-connect-1k-c1 | go:h1-plain-per-call | 3 | 3591/s [3536-3617] (n=3) | 244.7 us [242.7-248.8] (n=3) | 417.8 us [407.6-426.0] (n=3) | 4389.5 us [3602.6-4425.0] (n=3) |
| host-fresh-connect-1k-c1 | go:h1-tls-per-call | 3 | 974/s [953-976] (n=3) | 962.6 us [962.6-987.1] (n=3) | 1392.6 us [1376.3-1433.6] (n=3) | 5682.6 us [4602.7-5998.7] (n=3) |
| host-fresh-connect-1k-c1 | go:h2-plain-per-call | 3 | 2517/s [2409-2547] (n=3) | 352.3 us [348.2-362.5] (n=3) | 663.6 us [659.5-720.9] (n=3) | 4148.1 us [3631.4-28903.2] (n=3) |
| host-fresh-connect-1k-c1 | go:h2-tls-per-call | 3 | 865/s [855-867] (n=3) | 1081.3 us [1081.3-1089.5] (n=3) | 1605.6 us [1581.1-1630.2] (n=3) | 5345.0 us [5282.4-9493.1] (n=3) |
| host-fresh-connect-1k-c8 | go:h1-plain-per-call | 3 | 11381/s [11129-11640] (n=3) | 602.1 us [593.9-610.3] (n=3) | 2768.9 us [2375.7-3227.6] (n=3) | 8165.1 us [6626.1-8368.7] (n=3) |
| host-fresh-connect-1k-c8 | go:h1-tls-per-call | 3 | 3078/s [3071-3107] (n=3) | 2408.4 us [2408.4-2408.4] (n=3) | 6094.8 us [5799.9-6193.2] (n=3) | 14126.6 us [13260.9-15939.6] (n=3) |
| host-fresh-connect-1k-c8 | go:h2-plain-per-call | 3 | 7494/s [7383-7571] (n=3) | 868.4 us [868.4-880.6] (n=3) | 4177.9 us [4112.4-4227.1] (n=3) | 15452.9 us [10795.8-22190.2] (n=3) |
| host-fresh-connect-1k-c8 | go:h2-tls-per-call | 3 | 2732/s [2627-2746] (n=3) | 2703.4 us [2703.4-2768.9] (n=3) | 7012.4 us [6979.6-7274.5] (n=3) | 16753.8 us [14580.1-22791.9] (n=3) |
| host-fresh-grpc-1k-c1 | go:h2-plain-per-call | 3 | 2802/s [2783-2812] (n=3) | 307.2 us [305.2-309.2] (n=3) | 688.1 us [684.0-696.3] (n=3) | 3872.4 us [3334.6-4437.1] (n=3) |
| host-fresh-grpc-1k-c1 | go:h2-tls-per-call | 3 | 885/s [884-892] (n=3) | 1048.6 us [1044.5-1056.8] (n=3) | 1556.5 us [1515.5-1589.2] (n=3) | 5566.6 us [5409.6-6478.6] (n=3) |
| host-fresh-grpc-1k-c8 | go:h2-plain-per-call | 3 | 7670/s [7658-7703] (n=3) | 868.4 us [864.3-868.4] (n=3) | 4014.1 us [3997.7-4063.2] (n=3) | 10015.0 us [7945.0-23650.5] (n=3) |
| host-fresh-grpc-1k-c8 | go:h2-tls-per-call | 3 | 2786/s [2750-2792] (n=3) | 2703.4 us [2687.0-2703.4] (n=3) | 6455.3 us [6258.7-6783.0] (n=3) | 13490.0 us [12308.9-16749.9] (n=3) |
| host-yjit-connect-1k-c1 | go:h1-plain-pooled (from host-connect-1k-c1) | 5 | 7051/s [6996-7128] (n=5) | 136.2 us [134.1-137.2] (n=5) | 221.2 us [218.1-223.2] (n=5) | 4596.0 us [3246.9-6686.7] (n=5) |
| host-yjit-connect-1k-c1 | go:h2-plain-pooled (from host-connect-1k-c1) | 5 | 4805/s [4723-4951] (n=5) | 201.7 us [195.6-203.8] (n=5) | 344.1 us [335.9-358.4] (n=5) | 3493.1 us [3053.2-4748.8] (n=5) |
| host-yjit-connect-1k-c8 | go:h1-plain-pooled (from host-connect-1k-c8) | 5 | 24662/s [24521-25046] (n=5) | 244.7 us [240.6-246.8] (n=5) | 2523.1 us [2474.0-2555.9] (n=5) | 11732.4 us [11087.7-20884.8] (n=5) |
| host-yjit-connect-1k-c8 | go:h2-plain-pooled (from host-connect-1k-c8) | 5 | 14153/s [13997-14195] (n=5) | 518.1 us [518.1-520.2] (n=5) | 1384.4 us [1351.7-1482.8] (n=5) | 7196.8 us [6810.1-11346.4] (n=5) |
| host-yjit-grpc-1k-c1 | go:h2-plain-pooled (from host-grpc-1k-c1) | 3 | 5815/s [5811-5880] (n=3) | 164.9 us [163.8-165.9] (n=3) | 274.4 us [274.4-278.5] (n=3) | 3827.7 us [3539.2-4963.5] (n=3) |
| host-yjit-grpc-1k-c8 | go:h2-plain-pooled (from host-grpc-1k-c8) | 3 | 16763/s [16742-16863] (n=3) | 438.3 us [438.3-438.3] (n=3) | 1450.0 us [1433.6-1466.4] (n=3) | 8402.2 us [8213.0-11150.9] (n=3) |

### Attribution (declared pairs only)

| Group | Pair | A | B | Result |
| --- | --- | --- | --- | --- |
| host-connect-16b-c1 | execution path | falcon-h1 0.4223 CPU s/1000 calls [0.4212-0.4268] (n=3) | falcon-h1-rack 0.5153 CPU s/1000 calls [0.5057-0.5238] (n=3) | execution path difference: ranges do not overlap: falcon-h1-rack higher by 22.0% (medians) |
| host-connect-16b-c8 | execution path | falcon-h1 0.3424 CPU s/1000 calls [0.3386-0.3461] (n=3) | falcon-h1-rack 0.4242 CPU s/1000 calls [0.4197-0.4279] (n=3) | execution path difference: ranges do not overlap: falcon-h1-rack higher by 23.9% (medians) |
| host-connect-16b-c64 | execution path | falcon-h1 0.3412 CPU s/1000 calls [0.3364-0.3431] (n=3) | falcon-h1-rack 0.5021 CPU s/1000 calls [0.4549-0.5142] (n=3) | execution path difference: ranges do not overlap: falcon-h1-rack higher by 47.1% (medians) |
| host-connect-1k-c1 | TLS | falcon-h1-rack 0.5276 CPU s/1000 calls [0.5251-0.5393] (n=5) | falcon-h1-rack+tls 0.5659 CPU s/1000 calls [0.5564-0.5678] (n=5) | TLS difference: ranges do not overlap: falcon-h1-rack+tls higher by 7.3% (medians) |
| host-connect-1k-c1 | TLS | falcon-h1 0.4391 CPU s/1000 calls [0.4359-0.4454] (n=5) | falcon-h1+tls 0.4799 CPU s/1000 calls [0.4682-0.4846] (n=5) | TLS difference: ranges do not overlap: falcon-h1+tls higher by 9.3% (medians) |
| host-connect-1k-c1 | TLS | async-host 0.6970 CPU s/1000 calls [0.6849-0.7047] (n=5) | async-host+tls 0.7682 CPU s/1000 calls [0.7569-0.7867] (n=5) | TLS difference: ranges do not overlap: async-host+tls higher by 10.2% (medians) |
| host-connect-1k-c1 | TLS | falcon-h2 0.7079 CPU s/1000 calls [0.7017-0.7366] (n=5) | falcon-h2+tls 0.7797 CPU s/1000 calls [0.7706-0.7930] (n=5) | TLS difference: ranges do not overlap: falcon-h2+tls higher by 10.1% (medians) |
| host-connect-1k-c1 | execution path | falcon-h1 0.4391 CPU s/1000 calls [0.4359-0.4454] (n=5) | falcon-h1-rack 0.5276 CPU s/1000 calls [0.5251-0.5393] (n=5) | execution path difference: ranges do not overlap: falcon-h1-rack higher by 20.2% (medians) |
| host-connect-1k-c1 | execution path | falcon-h1+tls 0.4799 CPU s/1000 calls [0.4682-0.4846] (n=5) | falcon-h1-rack+tls 0.5659 CPU s/1000 calls [0.5564-0.5678] (n=5) | execution path difference: ranges do not overlap: falcon-h1-rack+tls higher by 17.9% (medians) |
| host-connect-1k-c8 | TLS | falcon-h2 0.5669 CPU s/1000 calls [0.5444-0.5823] (n=5) | falcon-h2+tls 0.6158 CPU s/1000 calls [0.6055-0.6451] (n=5) | TLS difference: ranges do not overlap: falcon-h2+tls higher by 8.6% (medians) |
| host-connect-1k-c8 | TLS | falcon-h1-rack 0.4251 CPU s/1000 calls [0.4144-0.4333] (n=5) | falcon-h1-rack+tls 0.4657 CPU s/1000 calls [0.4587-0.5014] (n=5) | TLS difference: ranges do not overlap: falcon-h1-rack+tls higher by 9.5% (medians) |
| host-connect-1k-c8 | TLS | falcon-h1 0.3532 CPU s/1000 calls [0.3449-0.3552] (n=5) | falcon-h1+tls 0.3832 CPU s/1000 calls [0.3806-0.3935] (n=5) | TLS difference: ranges do not overlap: falcon-h1+tls higher by 8.5% (medians) |
| host-connect-1k-c8 | TLS | async-host 0.5440 CPU s/1000 calls [0.5426-0.5482] (n=5) | async-host+tls 0.5925 CPU s/1000 calls [0.5863-0.5980] (n=5) | TLS difference: ranges do not overlap: async-host+tls higher by 8.9% (medians) |
| host-connect-1k-c8 | execution path | falcon-h1 0.3532 CPU s/1000 calls [0.3449-0.3552] (n=5) | falcon-h1-rack 0.4251 CPU s/1000 calls [0.4144-0.4333] (n=5) | execution path difference: ranges do not overlap: falcon-h1-rack higher by 20.4% (medians) |
| host-connect-1k-c8 | execution path | falcon-h1+tls 0.3832 CPU s/1000 calls [0.3806-0.3935] (n=5) | falcon-h1-rack+tls 0.4657 CPU s/1000 calls [0.4587-0.5014] (n=5) | execution path difference: ranges do not overlap: falcon-h1-rack+tls higher by 21.5% (medians) |
| host-connect-1k-c64 | TLS | async-host 0.5962 CPU s/1000 calls [0.5839-0.6118] (n=5) | async-host+tls 0.6591 CPU s/1000 calls [0.6426-0.6649] (n=5) | TLS difference: ranges do not overlap: async-host+tls higher by 10.5% (medians) |
| host-connect-1k-c64 | TLS | falcon-h1-rack 0.4826 CPU s/1000 calls [0.4558-0.5803] (n=5) | falcon-h1-rack+tls 0.4953 CPU s/1000 calls [0.4835-0.5337] (n=5) | within the observed spread |
| host-connect-1k-c64 | TLS | falcon-h2 0.6142 CPU s/1000 calls [0.6025-0.6231] (n=5) | falcon-h2+tls 0.6552 CPU s/1000 calls [0.6526-0.6687] (n=5) | TLS difference: ranges do not overlap: falcon-h2+tls higher by 6.7% (medians) |
| host-connect-1k-c64 | TLS | falcon-h1 0.3555 CPU s/1000 calls [0.3521-0.3679] (n=5) | falcon-h1+tls 0.3906 CPU s/1000 calls [0.3838-0.4068] (n=5) | TLS difference: ranges do not overlap: falcon-h1+tls higher by 9.9% (medians) |
| host-connect-1k-c64 | execution path | falcon-h1 0.3555 CPU s/1000 calls [0.3521-0.3679] (n=5) | falcon-h1-rack 0.4826 CPU s/1000 calls [0.4558-0.5803] (n=5) | execution path difference: ranges do not overlap: falcon-h1-rack higher by 35.8% (medians) |
| host-connect-1k-c64 | execution path | falcon-h1+tls 0.3906 CPU s/1000 calls [0.3838-0.4068] (n=5) | falcon-h1-rack+tls 0.4953 CPU s/1000 calls [0.4835-0.5337] (n=5) | execution path difference: ranges do not overlap: falcon-h1-rack+tls higher by 26.8% (medians) |
| host-connect-64k-c1 | execution path | falcon-h1 0.5657 CPU s/1000 calls [0.5605-0.5778] (n=3) | falcon-h1-rack 0.6719 CPU s/1000 calls [0.6684-0.6808] (n=3) | execution path difference: ranges do not overlap: falcon-h1-rack higher by 18.8% (medians) |
| host-connect-64k-c8 | execution path | falcon-h1 0.4880 CPU s/1000 calls [0.4756-0.4944] (n=3) | falcon-h1-rack 0.5919 CPU s/1000 calls [0.5878-0.5982] (n=3) | execution path difference: ranges do not overlap: falcon-h1-rack higher by 21.3% (medians) |
| host-connect-64k-c64 | execution path | falcon-h1 0.5184 CPU s/1000 calls [0.5169-0.5348] (n=3) | falcon-h1-rack 0.6442 CPU s/1000 calls [0.6256-0.6834] (n=3) | execution path difference: ranges do not overlap: falcon-h1-rack higher by 24.3% (medians) |
| host-connect-1m-c1 | execution path | falcon-h1 2.7289 CPU s/1000 calls [2.7147-2.7523] (n=3) | falcon-h1-rack 3.0175 CPU s/1000 calls [2.9305-3.0323] (n=3) | execution path difference: ranges do not overlap: falcon-h1-rack higher by 10.6% (medians) |
| host-connect-1m-c8 | execution path | falcon-h1 2.9614 CPU s/1000 calls [2.9157-2.9678] (n=3) | falcon-h1-rack 3.4889 CPU s/1000 calls [3.4533-3.5597] (n=3) | execution path difference: ranges do not overlap: falcon-h1-rack higher by 17.8% (medians) |
| host-grpc-1k-c1 | TLS | falcon-h2 1.0371 CPU s/1000 calls [0.9930-1.0541] (n=3) | falcon-h2+tls 1.1060 CPU s/1000 calls [1.0897-1.1285] (n=3) | TLS difference: ranges do not overlap: falcon-h2+tls higher by 6.6% (medians) |
| host-grpc-1k-c1 | TLS | async-host 0.9959 CPU s/1000 calls [0.9834-1.0191] (n=3) | async-host+tls 1.0724 CPU s/1000 calls [1.0686-1.0796] (n=3) | TLS difference: ranges do not overlap: async-host+tls higher by 7.7% (medians) |
| host-grpc-1k-c8 | TLS | falcon-h2 0.7960 CPU s/1000 calls [0.7957-0.8306] (n=3) | falcon-h2+tls 0.8909 CPU s/1000 calls [0.8849-0.8982] (n=3) | TLS difference: ranges do not overlap: falcon-h2+tls higher by 11.9% (medians) |
| host-grpc-1k-c8 | TLS | async-host 0.8071 CPU s/1000 calls [0.8042-0.8098] (n=3) | async-host+tls 0.8559 CPU s/1000 calls [0.8550-0.8794] (n=3) | TLS difference: ranges do not overlap: async-host+tls higher by 6.0% (medians) |
| host-grpc-1k-c64 | TLS | falcon-h2 0.9093 CPU s/1000 calls [0.8609-0.9905] (n=3) | falcon-h2+tls 0.9208 CPU s/1000 calls [0.9130-0.9385] (n=3) | within the observed spread |
| host-grpc-1k-c64 | TLS | async-host 0.9289 CPU s/1000 calls [0.9110-0.9463] (n=3) | async-host+tls 0.9723 CPU s/1000 calls [0.8955-1.0085] (n=3) | within the observed spread |
| host-fresh-connect-1k-c1 | TLS | async-host 1.4806 CPU s/1000 calls [1.4762-1.5119] (n=3) | async-host+tls 2.1590 CPU s/1000 calls [2.1462-2.2104] (n=3) | TLS difference: ranges do not overlap: async-host+tls higher by 45.8% (medians) |
| host-fresh-connect-1k-c1 | TLS | falcon-h1-rack 0.8378 CPU s/1000 calls [0.8280-0.8719] (n=3) | falcon-h1-rack+tls 1.4367 CPU s/1000 calls [1.4243-1.4536] (n=3) | TLS difference: ranges do not overlap: falcon-h1-rack+tls higher by 71.5% (medians) |
| host-fresh-connect-1k-c1 | TLS | falcon-h2 1.5558 CPU s/1000 calls [1.5470-1.5843] (n=3) | falcon-h2+tls 2.2110 CPU s/1000 calls [2.1951-2.2596] (n=3) | TLS difference: ranges do not overlap: falcon-h2+tls higher by 42.1% (medians) |
| host-fresh-connect-1k-c1 | TLS | falcon-h1 0.7645 CPU s/1000 calls [0.7613-0.7811] (n=3) | falcon-h1+tls 1.3391 CPU s/1000 calls [1.3200-1.3579] (n=3) | TLS difference: ranges do not overlap: falcon-h1+tls higher by 75.2% (medians) |
| host-fresh-connect-1k-c1 | execution path | falcon-h1 0.7645 CPU s/1000 calls [0.7613-0.7811] (n=3) | falcon-h1-rack 0.8378 CPU s/1000 calls [0.8280-0.8719] (n=3) | execution path difference: ranges do not overlap: falcon-h1-rack higher by 9.6% (medians) |
| host-fresh-connect-1k-c1 | execution path | falcon-h1+tls 1.3391 CPU s/1000 calls [1.3200-1.3579] (n=3) | falcon-h1-rack+tls 1.4367 CPU s/1000 calls [1.4243-1.4536] (n=3) | execution path difference: ranges do not overlap: falcon-h1-rack+tls higher by 7.3% (medians) |
| host-fresh-connect-1k-c8 | TLS | falcon-h1 0.7342 CPU s/1000 calls [0.7289-0.7349] (n=3) | falcon-h1+tls 1.1895 CPU s/1000 calls [1.1824-1.2186] (n=3) | TLS difference: ranges do not overlap: falcon-h1+tls higher by 62.0% (medians) |
| host-fresh-connect-1k-c8 | TLS | falcon-h2 1.6198 CPU s/1000 calls [1.6100-1.6236] (n=3) | falcon-h2+tls 2.2260 CPU s/1000 calls [2.1792-2.2399] (n=3) | TLS difference: ranges do not overlap: falcon-h2+tls higher by 37.4% (medians) |
| host-fresh-connect-1k-c8 | TLS | async-host 1.5068 CPU s/1000 calls [1.4829-1.5528] (n=3) | async-host+tls 2.1398 CPU s/1000 calls [2.1030-2.1617] (n=3) | TLS difference: ranges do not overlap: async-host+tls higher by 42.0% (medians) |
| host-fresh-connect-1k-c8 | TLS | falcon-h1-rack 0.9149 CPU s/1000 calls [0.8913-0.9500] (n=3) | falcon-h1-rack+tls 1.4623 CPU s/1000 calls [1.4325-1.4684] (n=3) | TLS difference: ranges do not overlap: falcon-h1-rack+tls higher by 59.8% (medians) |
| host-fresh-connect-1k-c8 | execution path | falcon-h1 0.7342 CPU s/1000 calls [0.7289-0.7349] (n=3) | falcon-h1-rack 0.9149 CPU s/1000 calls [0.8913-0.9500] (n=3) | execution path difference: ranges do not overlap: falcon-h1-rack higher by 24.6% (medians) |
| host-fresh-connect-1k-c8 | execution path | falcon-h1+tls 1.1895 CPU s/1000 calls [1.1824-1.2186] (n=3) | falcon-h1-rack+tls 1.4623 CPU s/1000 calls [1.4325-1.4684] (n=3) | execution path difference: ranges do not overlap: falcon-h1-rack+tls higher by 22.9% (medians) |
| host-fresh-grpc-1k-c1 | TLS | falcon-h2 1.9014 CPU s/1000 calls [1.8427-1.9090] (n=3) | falcon-h2+tls 2.6001 CPU s/1000 calls [2.5085-2.6309] (n=3) | TLS difference: ranges do not overlap: falcon-h2+tls higher by 36.7% (medians) |
| host-fresh-grpc-1k-c1 | TLS | async-host 1.7753 CPU s/1000 calls [1.7746-1.8278] (n=3) | async-host+tls 2.5462 CPU s/1000 calls [2.5338-2.5643] (n=3) | TLS difference: ranges do not overlap: async-host+tls higher by 43.4% (medians) |
| host-fresh-grpc-1k-c8 | TLS | falcon-h2 2.0721 CPU s/1000 calls [2.0679-2.1058] (n=3) | falcon-h2+tls 2.7394 CPU s/1000 calls [2.6492-2.7975] (n=3) | TLS difference: ranges do not overlap: falcon-h2+tls higher by 32.2% (medians) |
| host-fresh-grpc-1k-c8 | TLS | async-host 1.9190 CPU s/1000 calls [1.8507-1.9278] (n=3) | async-host+tls 2.4775 CPU s/1000 calls [2.4267-2.5305] (n=3) | TLS difference: ranges do not overlap: async-host+tls higher by 29.1% (medians) |
| host-yjit-connect-1k-c1 | execution path | falcon-h1 0.2747 CPU s/1000 calls [0.2737-0.2811] (n=3) | falcon-h1-rack 0.3372 CPU s/1000 calls [0.3362-0.3396] (n=3) | execution path difference: ranges do not overlap: falcon-h1-rack higher by 22.7% (medians) |
| host-yjit-connect-1k-c8 | execution path | falcon-h1 0.2215 CPU s/1000 calls [0.2190-0.2241] (n=3) | falcon-h1-rack 0.2806 CPU s/1000 calls [0.2676-0.2835] (n=3) | execution path difference: ranges do not overlap: falcon-h1-rack higher by 26.7% (medians) |

Host groups attribute on server CPU per 1,000 calls (CPU s/1000 calls); their other metrics are exploratory. HTTP/1.1 against HTTP/2 is a whole-pairing comparison, never attributed to a narrower component.

### Connection evidence

| Group | Entry | Evidence | Status | Connections accepted | Opened in window | Calls never on the wire |
| --- | --- | --- | --- | --- | --- | --- |
| host-connect-16b-c1 | falcon-h1 | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-connect-16b-c1 | falcon-h1-rack | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-connect-16b-c1 | async-host | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-connect-16b-c1 | falcon-h2 | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-connect-16b-c1 | go:h1-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-connect-16b-c1 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-connect-16b-c8 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-connect-16b-c8 | go:h1-plain-pooled | port-paired | {"passed" => 3} | [8, 8, 8] | [0, 0, 0] | 0 |
| host-connect-16b-c8 | falcon-h1 | driver-side | {"passed" => 3} | [8, 8, 8] | [0, 0, 0] | 0 |
| host-connect-16b-c8 | falcon-h2 | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-connect-16b-c8 | async-host | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-connect-16b-c8 | falcon-h1-rack | driver-side | {"passed" => 3} | [8, 8, 8] | [0, 0, 0] | 0 |
| host-connect-16b-c64 | async-host | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-connect-16b-c64 | falcon-h1-rack | driver-side | {"passed" => 3} | [64, 64, 64] | [0, 0, 0] | 0 |
| host-connect-16b-c64 | falcon-h2 | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-connect-16b-c64 | go:h1-plain-pooled | port-paired | {"passed" => 3} | [64, 64, 64] | [0, 0, 0] | 0 |
| host-connect-16b-c64 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-connect-16b-c64 | falcon-h1 | driver-side | {"passed" => 3} | [64, 64, 64] | [0, 0, 0] | 0 |
| host-connect-1k-c1 | go:h1-tls-pooled | port-paired | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| host-connect-1k-c1 | falcon-h1 | driver-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| host-connect-1k-c1 | falcon-h2 | driver-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| host-connect-1k-c1 | go:h2-plain-pooled | port-paired | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| host-connect-1k-c1 | async-host | driver-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| host-connect-1k-c1 | falcon-h1-rack+tls | driver-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| host-connect-1k-c1 | falcon-h1+tls | driver-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| host-connect-1k-c1 | go:h2-tls-pooled | port-paired | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| host-connect-1k-c1 | go:h1-plain-pooled | port-paired | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| host-connect-1k-c1 | falcon-h1-rack | driver-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| host-connect-1k-c1 | async-host+tls | driver-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| host-connect-1k-c1 | falcon-h2+tls | driver-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| host-connect-1k-c8 | go:h2-plain-pooled | port-paired | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| host-connect-1k-c8 | falcon-h2+tls | driver-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| host-connect-1k-c8 | async-host | driver-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| host-connect-1k-c8 | falcon-h1-rack+tls | driver-side | {"passed" => 5} | [8, 8, 8, 8, 8] | [0, 0, 0, 0, 0] | 0 |
| host-connect-1k-c8 | go:h2-tls-pooled | port-paired | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| host-connect-1k-c8 | falcon-h1-rack | driver-side | {"passed" => 5} | [8, 8, 8, 8, 8] | [0, 0, 0, 0, 0] | 0 |
| host-connect-1k-c8 | falcon-h1+tls | driver-side | {"passed" => 5} | [8, 8, 8, 8, 8] | [0, 0, 0, 0, 0] | 0 |
| host-connect-1k-c8 | falcon-h1 | driver-side | {"passed" => 5} | [8, 8, 8, 8, 8] | [0, 0, 0, 0, 0] | 0 |
| host-connect-1k-c8 | async-host+tls | driver-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| host-connect-1k-c8 | go:h1-plain-pooled | port-paired | {"passed" => 5} | [8, 8, 8, 8, 8] | [0, 0, 0, 0, 0] | 0 |
| host-connect-1k-c8 | go:h1-tls-pooled | port-paired | {"passed" => 5} | [8, 8, 8, 8, 8] | [0, 0, 0, 0, 0] | 0 |
| host-connect-1k-c8 | falcon-h2 | driver-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| host-connect-1k-c64 | async-host+tls | driver-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| host-connect-1k-c64 | falcon-h1 | driver-side | {"passed" => 5} | [64, 64, 64, 64, 64] | [0, 0, 0, 0, 0] | 0 |
| host-connect-1k-c64 | falcon-h1-rack+tls | driver-side | {"passed" => 5} | [64, 64, 64, 64, 64] | [0, 0, 0, 0, 0] | 0 |
| host-connect-1k-c64 | go:h2-tls-pooled | port-paired | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| host-connect-1k-c64 | go:h1-tls-pooled | port-paired | {"passed" => 5} | [64, 64, 64, 64, 64] | [0, 0, 0, 0, 0] | 0 |
| host-connect-1k-c64 | go:h1-plain-pooled | port-paired | {"passed" => 5} | [64, 64, 64, 64, 64] | [0, 0, 0, 0, 0] | 0 |
| host-connect-1k-c64 | falcon-h1-rack | driver-side | {"passed" => 5} | [64, 64, 64, 64, 64] | [0, 0, 0, 0, 0] | 0 |
| host-connect-1k-c64 | falcon-h2+tls | driver-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| host-connect-1k-c64 | falcon-h2 | driver-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| host-connect-1k-c64 | go:h2-plain-pooled | port-paired | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| host-connect-1k-c64 | async-host | driver-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| host-connect-1k-c64 | falcon-h1+tls | driver-side | {"passed" => 5} | [64, 64, 64, 64, 64] | [0, 0, 0, 0, 0] | 0 |
| host-connect-64k-c1 | go:h1-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-connect-64k-c1 | falcon-h1 | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-connect-64k-c1 | falcon-h2 | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-connect-64k-c1 | falcon-h1-rack | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-connect-64k-c1 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-connect-64k-c1 | async-host | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-connect-64k-c8 | falcon-h1 | driver-side | {"passed" => 3} | [8, 8, 8] | [0, 0, 0] | 0 |
| host-connect-64k-c8 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-connect-64k-c8 | falcon-h2 | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-connect-64k-c8 | falcon-h1-rack | driver-side | {"passed" => 3} | [8, 8, 8] | [0, 0, 0] | 0 |
| host-connect-64k-c8 | async-host | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-connect-64k-c8 | go:h1-plain-pooled | port-paired | {"passed" => 3} | [8, 8, 8] | [0, 0, 0] | 0 |
| host-connect-64k-c64 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-connect-64k-c64 | async-host | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-connect-64k-c64 | go:h1-plain-pooled | port-paired | {"passed" => 3} | [64, 64, 64] | [0, 0, 0] | 0 |
| host-connect-64k-c64 | falcon-h1-rack | driver-side | {"passed" => 3} | [64, 64, 64] | [0, 0, 0] | 0 |
| host-connect-64k-c64 | falcon-h1 | driver-side | {"passed" => 3} | [64, 64, 64] | [0, 0, 0] | 0 |
| host-connect-64k-c64 | falcon-h2 | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-connect-1m-c1 | falcon-h1-rack | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-connect-1m-c1 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-connect-1m-c1 | falcon-h1 | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-connect-1m-c1 | go:h1-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-connect-1m-c1 | falcon-h2 | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-connect-1m-c1 | async-host | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-connect-1m-c8 | falcon-h2 | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-connect-1m-c8 | falcon-h1 | driver-side | {"passed" => 3} | [8, 8, 8] | [0, 0, 0] | 0 |
| host-connect-1m-c8 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-connect-1m-c8 | falcon-h1-rack | driver-side | {"passed" => 3} | [8, 8, 8] | [0, 0, 0] | 0 |
| host-connect-1m-c8 | async-host | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-connect-1m-c8 | go:h1-plain-pooled | port-paired | {"passed" => 3} | [8, 8, 8] | [0, 0, 0] | 0 |
| host-grpc-16b-c1 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-16b-c1 | falcon-h2 | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-16b-c1 | async-host | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-16b-c8 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-16b-c8 | falcon-h2 | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-16b-c8 | async-host | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-16b-c64 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-16b-c64 | falcon-h2 | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-16b-c64 | async-host | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-1k-c1 | falcon-h2+tls | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-1k-c1 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-1k-c1 | async-host+tls | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-1k-c1 | falcon-h2 | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-1k-c1 | go:h2-tls-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-1k-c1 | async-host | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-1k-c8 | falcon-h2 | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-1k-c8 | async-host | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-1k-c8 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-1k-c8 | go:h2-tls-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-1k-c8 | falcon-h2+tls | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-1k-c8 | async-host+tls | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-1k-c64 | falcon-h2+tls | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-1k-c64 | falcon-h2 | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-1k-c64 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-1k-c64 | async-host+tls | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-1k-c64 | async-host | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-1k-c64 | go:h2-tls-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-64k-c1 | async-host | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-64k-c1 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-64k-c1 | falcon-h2 | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-64k-c8 | falcon-h2 | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-64k-c8 | async-host | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-64k-c8 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-64k-c64 | falcon-h2 | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-64k-c64 | async-host | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-64k-c64 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-1m-c1 | async-host | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-1m-c1 | falcon-h2 | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-1m-c1 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-1m-c8 | async-host | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-1m-c8 | falcon-h2 | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-1m-c8 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-fresh-connect-1k-c1 | falcon-h2 | driver-side | {"passed" => 3} | [9399, 9585, 9549] | [6262, 6420, 6384] | 0 |
| host-fresh-connect-1k-c1 | async-host+tls | driver-side | {"passed" => 3} | [6461, 6704, 6687] | [4298, 4482, 4440] | 0 |
| host-fresh-connect-1k-c1 | go:h1-tls-per-call | port-paired | {"passed" => 3} | [14121, 14532, 14624] | [9534, 9743, 9758] | 0 |
| host-fresh-connect-1k-c1 | falcon-h1-rack+tls | driver-side | {"passed" => 3} | [9173, 9280, 8953] | [6118, 6200, 6003] | 0 |
| host-fresh-connect-1k-c1 | go:h2-tls-per-call | port-paired | {"passed" => 3} | [12769, 12959, 13000] | [8551, 8667, 8651] | 0 |
| host-fresh-connect-1k-c1 | go:h2-plain-per-call | port-paired | {"passed" => 3} | [36230, 37792, 38120] | [24089, 25172, 25470] | 0 |
| host-fresh-connect-1k-c1 | falcon-h2+tls | driver-side | {"passed" => 3} | [6464, 6654, 6608] | [4302, 4422, 4400] | 0 |
| host-fresh-connect-1k-c1 | go:h1-plain-per-call | port-paired | {"passed" => 3} | [52861, 53791, 53896] | [35355, 36174, 35908] | 0 |
| host-fresh-connect-1k-c1 | async-host | driver-side | {"passed" => 3} | [9716, 10001, 10012] | [6551, 6673, 6707] | 0 |
| host-fresh-connect-1k-c1 | falcon-h1+tls | driver-side | {"passed" => 3} | [9545, 9716, 9770] | [6423, 6494, 6454] | 0 |
| host-fresh-connect-1k-c1 | falcon-h1 | driver-side | {"passed" => 3} | [18484, 18869, 18889] | [12368, 12727, 12667] | 0 |
| host-fresh-connect-1k-c1 | falcon-h1-rack | driver-side | {"passed" => 3} | [17133, 17598, 17864] | [11385, 11857, 11978] | 0 |
| host-fresh-connect-1k-c8 | falcon-h1+tls | driver-side | {"passed" => 3} | [12671, 12564, 12323] | [8456, 8405, 8203] | 0 |
| host-fresh-connect-1k-c8 | go:h2-tls-per-call | port-paired | {"passed" => 3} | [38640, 40830, 40140] | [26267, 27456, 27313] | 0 |
| host-fresh-connect-1k-c8 | falcon-h2+tls | driver-side | {"passed" => 3} | [6757, 6861, 6668] | [4492, 4591, 4463] | 0 |
| host-fresh-connect-1k-c8 | async-host+tls | driver-side | {"passed" => 3} | [6977, 7145, 7067] | [4626, 4754, 4670] | 0 |
| host-fresh-connect-1k-c8 | go:h2-plain-per-call | port-paired | {"passed" => 3} | [108716, 111174, 112525] | [73834, 74933, 75713] | 0 |
| host-fresh-connect-1k-c8 | falcon-h1 | driver-side | {"passed" => 3} | [20316, 20349, 20270] | [13620, 13607, 13711] | 0 |
| host-fresh-connect-1k-c8 | go:h1-plain-per-call | port-paired | {"passed" => 3} | [166360, 171145, 169937] | [111287, 116399, 113813] | 0 |
| host-fresh-connect-1k-c8 | falcon-h1-rack | driver-side | {"passed" => 3} | [16535, 16717, 15812] | [10923, 11214, 10526] | 0 |
| host-fresh-connect-1k-c8 | go:h1-tls-per-call | port-paired | {"passed" => 3} | [45501, 45653, 45928] | [30706, 30783, 31073] | 0 |
| host-fresh-connect-1k-c8 | async-host | driver-side | {"passed" => 3} | [9908, 10065, 9683] | [6636, 6745, 6419] | 0 |
| host-fresh-connect-1k-c8 | falcon-h2 | driver-side | {"passed" => 3} | [9198, 9256, 9355] | [6158, 6158, 6210] | 0 |
| host-fresh-connect-1k-c8 | falcon-h1-rack+tls | driver-side | {"passed" => 3} | [10269, 10461, 10287] | [6814, 6977, 6836] | 0 |
| host-fresh-grpc-1k-c1 | go:h2-plain-per-call | port-paired | {"passed" => 3} | [41990, 41923, 41726] | [28117, 27828, 28023] | 0 |
| host-fresh-grpc-1k-c1 | falcon-h2+tls | driver-side | {"passed" => 3} | [5583, 5788, 5589] | [3704, 3865, 3756] | 0 |
| host-fresh-grpc-1k-c1 | falcon-h2 | driver-side | {"passed" => 3} | [7815, 7829, 8098] | [5209, 5236, 5400] | 0 |
| host-fresh-grpc-1k-c1 | go:h2-tls-per-call | port-paired | {"passed" => 3} | [13111, 13323, 13253] | [8840, 8924, 8849] | 0 |
| host-fresh-grpc-1k-c1 | async-host+tls | driver-side | {"passed" => 3} | [5640, 5674, 5690] | [3747, 3781, 3782] | 0 |
| host-fresh-grpc-1k-c1 | async-host | driver-side | {"passed" => 3} | [8340, 8328, 8102] | [5601, 5605, 5443] | 0 |
| host-fresh-grpc-1k-c8 | go:h2-tls-per-call | port-paired | {"passed" => 3} | [41056, 41232, 40772] | [27917, 27858, 27501] | 0 |
| host-fresh-grpc-1k-c8 | falcon-h2+tls | driver-side | {"passed" => 3} | [5472, 5353, 5652] | [3648, 3574, 3774] | 0 |
| host-fresh-grpc-1k-c8 | async-host | driver-side | {"passed" => 3} | [8080, 7808, 7827] | [5401, 5211, 5185] | 0 |
| host-fresh-grpc-1k-c8 | falcon-h2 | driver-side | {"passed" => 3} | [7264, 7195, 7101] | [4833, 4819, 4748] | 0 |
| host-fresh-grpc-1k-c8 | go:h2-plain-per-call | port-paired | {"passed" => 3} | [115758, 113629, 114339] | [77031, 76701, 76581] | 0 |
| host-fresh-grpc-1k-c8 | async-host+tls | driver-side | {"passed" => 3} | [5912, 6136, 5984] | [3949, 4120, 4034] | 0 |
| host-yjit-connect-1k-c1 | falcon-h1 | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-yjit-connect-1k-c1 | falcon-h1-rack | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-yjit-connect-1k-c1 | async-host | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-yjit-connect-1k-c1 | falcon-h2 | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-yjit-connect-1k-c8 | falcon-h1-rack | driver-side | {"passed" => 3} | [8, 8, 8] | [0, 0, 0] | 0 |
| host-yjit-connect-1k-c8 | falcon-h2 | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-yjit-connect-1k-c8 | async-host | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-yjit-connect-1k-c8 | falcon-h1 | driver-side | {"passed" => 3} | [8, 8, 8] | [0, 0, 0] | 0 |
| host-yjit-grpc-1k-c1 | async-host | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-yjit-grpc-1k-c1 | falcon-h2 | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-yjit-grpc-1k-c8 | async-host | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-yjit-grpc-1k-c8 | falcon-h2 | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |

Server-side evidence cannot detect a swap between two overlapping per-call calls, since a Ruby client cannot report its local port (contract R1).

Driver-side evidence (the Falcon and host groups) builds connections from the Go driver's dials, each per-call dial naming its call; host groups also check the host's lifetime request total against the driver's on-wire calls. It never reads the host's accepts (contract R5).

### Resource intervals

| Group | Role | Sides | Largest start skew | Largest end skew | Widest read |
| --- | --- | --- | --- | --- | --- |
| host-connect-16b-c1 | client | 18 | 0.380 ms | 1.438 ms | 0.012 ms |
| host-connect-16b-c1 | server | 18 | 2.807 ms | 0.941 ms | 0.079 ms |
| host-connect-16b-c8 | client | 18 | 1.105 ms | 0.760 ms | 0.013 ms |
| host-connect-16b-c8 | server | 18 | 102.933 ms | 2.115 ms | 1.508 ms |
| host-connect-16b-c64 | client | 18 | 1.031 ms | 0.841 ms | 0.013 ms |
| host-connect-16b-c64 | server | 18 | 103.983 ms | 25.212 ms | 0.049 ms |
| host-connect-1k-c1 | client | 60 | 0.616 ms | 1.190 ms | 0.015 ms |
| host-connect-1k-c1 | server | 60 | 2.548 ms | 2.408 ms | 0.048 ms |
| host-connect-1k-c8 | client | 60 | 1.726 ms | 1.072 ms | 0.119 ms |
| host-connect-1k-c8 | server | 60 | 106.593 ms | 4.689 ms | 0.073 ms |
| host-connect-1k-c64 | client | 60 | 1.171 ms | 1.054 ms | 0.527 ms |
| host-connect-1k-c64 | server | 60 | 110.985 ms | 32.863 ms | 5.200 ms |
| host-connect-64k-c1 | client | 18 | 0.630 ms | 0.432 ms | 0.012 ms |
| host-connect-64k-c1 | server | 18 | 0.985 ms | 1.073 ms | 0.054 ms |
| host-connect-64k-c8 | client | 18 | 0.888 ms | 0.943 ms | 0.004 ms |
| host-connect-64k-c8 | server | 18 | 103.721 ms | 4.006 ms | 0.053 ms |
| host-connect-64k-c64 | client | 18 | 0.992 ms | 0.778 ms | 0.013 ms |
| host-connect-64k-c64 | server | 18 | 103.691 ms | 36.326 ms | 0.049 ms |
| host-connect-1m-c1 | client | 18 | 0.842 ms | 1.403 ms | 0.011 ms |
| host-connect-1m-c1 | server | 18 | 4.764 ms | 4.242 ms | 0.065 ms |
| host-connect-1m-c8 | client | 18 | 1.677 ms | 1.322 ms | 1.405 ms |
| host-connect-1m-c8 | server | 18 | 102.228 ms | 24.347 ms | 0.064 ms |
| host-grpc-16b-c1 | client | 9 | 0.241 ms | 0.284 ms | 0.004 ms |
| host-grpc-16b-c1 | server | 9 | 0.821 ms | 1.008 ms | 0.050 ms |
| host-grpc-16b-c8 | client | 9 | 0.515 ms | 0.425 ms | 0.018 ms |
| host-grpc-16b-c8 | server | 9 | 103.665 ms | 3.860 ms | 0.038 ms |
| host-grpc-16b-c64 | client | 9 | 0.609 ms | 0.434 ms | 0.003 ms |
| host-grpc-16b-c64 | server | 9 | 102.912 ms | 41.224 ms | 0.044 ms |
| host-grpc-1k-c1 | client | 18 | 0.505 ms | 0.334 ms | 0.003 ms |
| host-grpc-1k-c1 | server | 18 | 7.103 ms | 0.991 ms | 0.057 ms |
| host-grpc-1k-c8 | client | 18 | 1.833 ms | 2.825 ms | 0.049 ms |
| host-grpc-1k-c8 | server | 18 | 110.922 ms | 4.768 ms | 0.054 ms |
| host-grpc-1k-c64 | client | 18 | 0.887 ms | 0.969 ms | 1.932 ms |
| host-grpc-1k-c64 | server | 18 | 110.853 ms | 48.918 ms | 0.042 ms |
| host-grpc-64k-c1 | client | 9 | 0.470 ms | 0.582 ms | 0.003 ms |
| host-grpc-64k-c1 | server | 9 | 1.772 ms | 2.057 ms | 0.047 ms |
| host-grpc-64k-c8 | client | 9 | 1.454 ms | 0.382 ms | 0.010 ms |
| host-grpc-64k-c8 | server | 9 | 103.222 ms | 7.619 ms | 0.042 ms |
| host-grpc-64k-c64 | client | 9 | 1.302 ms | 1.552 ms | 0.005 ms |
| host-grpc-64k-c64 | server | 9 | 101.104 ms | 72.063 ms | 0.062 ms |
| host-grpc-1m-c1 | client | 9 | 0.560 ms | 0.679 ms | 0.003 ms |
| host-grpc-1m-c1 | server | 9 | 15.893 ms | 13.449 ms | 0.064 ms |
| host-grpc-1m-c8 | client | 9 | 1.895 ms | 0.186 ms | 0.018 ms |
| host-grpc-1m-c8 | server | 9 | 103.240 ms | 75.973 ms | 0.054 ms |
| host-fresh-connect-1k-c1 | client | 36 | 0.747 ms | 1.429 ms | 0.004 ms |
| host-fresh-connect-1k-c1 | server | 36 | 3.560 ms | 1.286 ms | 0.046 ms |
| host-fresh-connect-1k-c8 | client | 36 | 1.356 ms | 0.998 ms | 2.257 ms |
| host-fresh-connect-1k-c8 | server | 36 | 4.221 ms | 7.518 ms | 0.053 ms |
| host-fresh-grpc-1k-c1 | client | 18 | 0.824 ms | 0.538 ms | 0.003 ms |
| host-fresh-grpc-1k-c1 | server | 18 | 3.217 ms | 1.891 ms | 0.048 ms |
| host-fresh-grpc-1k-c8 | client | 18 | 0.738 ms | 0.824 ms | 0.003 ms |
| host-fresh-grpc-1k-c8 | server | 18 | 3.992 ms | 5.978 ms | 0.057 ms |
| host-yjit-connect-1k-c1 | client | 12 | 0.585 ms | 1.154 ms | 0.003 ms |
| host-yjit-connect-1k-c1 | server | 12 | 2.896 ms | 0.663 ms | 0.045 ms |
| host-yjit-connect-1k-c8 | client | 12 | 0.840 ms | 0.875 ms | 0.042 ms |
| host-yjit-connect-1k-c8 | server | 12 | 113.280 ms | 3.135 ms | 0.054 ms |
| host-yjit-grpc-1k-c1 | client | 6 | 0.187 ms | 0.694 ms | 0.003 ms |
| host-yjit-grpc-1k-c1 | server | 6 | 0.693 ms | 1.106 ms | 0.045 ms |
| host-yjit-grpc-1k-c8 | client | 6 | 0.236 ms | 0.096 ms | 0.007 ms |
| host-yjit-grpc-1k-c8 | server | 6 | 101.167 ms | 2.463 ms | 0.045 ms |

Each side reads its CPU clock, GC counters and own counters at both window marks in one bracket and places them at the bracket's midpoint; skew is that point minus the nominal boundary.

### Failures

None.

## Ruby 4.0.9

### Primary comparisons on Ruby 4.0.9

12 primary comparison(s) on this Ruby. A difference is reported only when the two variants' ranges across rounds do not overlap. Range overlap is a descriptive rule, not a significance test. No comparison claims anything below 3 rounds, and a primary comparison below 5 rounds is exploratory, with no finding.

| Group | Metric | A | B | Verdict |
| --- | --- | --- | --- | --- |
| host-connect-1k-c1 | server CPU per 1,000 calls | falcon-h1 0.4152 CPU s/1000 calls [0.4142-0.4188] (n=5) | falcon-h1-rack 0.5041 CPU s/1000 calls [0.4958-0.5120] (n=5) | ranges do not overlap: falcon-h1-rack higher by 21.4% (medians) |
| host-connect-1k-c1 | server CPU per 1,000 calls | falcon-h1+tls 0.4611 CPU s/1000 calls [0.4540-0.4648] (n=5) | falcon-h1-rack+tls 0.5436 CPU s/1000 calls [0.5398-0.5502] (n=5) | ranges do not overlap: falcon-h1-rack+tls higher by 17.9% (medians) |
| host-connect-1k-c1 | server CPU per 1,000 calls | falcon-h1 0.4152 CPU s/1000 calls [0.4142-0.4188] (n=5) | falcon-h2 0.6835 CPU s/1000 calls [0.6749-0.6891] (n=5) | ranges do not overlap: falcon-h2 higher by 64.6% (medians) |
| host-connect-1k-c1 | server CPU per 1,000 calls | falcon-h1+tls 0.4611 CPU s/1000 calls [0.4540-0.4648] (n=5) | falcon-h2+tls 0.7390 CPU s/1000 calls [0.7324-0.7660] (n=5) | ranges do not overlap: falcon-h2+tls higher by 60.3% (medians) |
| host-connect-1k-c8 | server CPU per 1,000 calls | falcon-h1 0.3307 CPU s/1000 calls [0.3273-0.3363] (n=5) | falcon-h1-rack 0.3998 CPU s/1000 calls [0.3877-0.4104] (n=5) | ranges do not overlap: falcon-h1-rack higher by 20.9% (medians) |
| host-connect-1k-c8 | server CPU per 1,000 calls | falcon-h1+tls 0.3625 CPU s/1000 calls [0.3536-0.3746] (n=5) | falcon-h1-rack+tls 0.4336 CPU s/1000 calls [0.4261-0.4448] (n=5) | ranges do not overlap: falcon-h1-rack+tls higher by 19.6% (medians) |
| host-connect-1k-c8 | server CPU per 1,000 calls | falcon-h1 0.3307 CPU s/1000 calls [0.3273-0.3363] (n=5) | falcon-h2 0.5251 CPU s/1000 calls [0.5140-0.5379] (n=5) | ranges do not overlap: falcon-h2 higher by 58.8% (medians) |
| host-connect-1k-c8 | server CPU per 1,000 calls | falcon-h1+tls 0.3625 CPU s/1000 calls [0.3536-0.3746] (n=5) | falcon-h2+tls 0.5762 CPU s/1000 calls [0.5623-0.5938] (n=5) | ranges do not overlap: falcon-h2+tls higher by 58.9% (medians) |
| host-connect-1k-c64 | server CPU per 1,000 calls | falcon-h1 0.3341 CPU s/1000 calls [0.3297-0.3372] (n=5) | falcon-h1-rack 0.4987 CPU s/1000 calls [0.4235-0.5081] (n=5) | ranges do not overlap: falcon-h1-rack higher by 49.3% (medians) |
| host-connect-1k-c64 | server CPU per 1,000 calls | falcon-h1+tls 0.3724 CPU s/1000 calls [0.3624-0.3776] (n=5) | falcon-h1-rack+tls 0.4780 CPU s/1000 calls [0.4601-0.5099] (n=5) | ranges do not overlap: falcon-h1-rack+tls higher by 28.3% (medians) |
| host-connect-1k-c64 | server CPU per 1,000 calls | falcon-h1 0.3341 CPU s/1000 calls [0.3297-0.3372] (n=5) | falcon-h2 0.6046 CPU s/1000 calls [0.5835-0.6080] (n=5) | ranges do not overlap: falcon-h2 higher by 81.0% (medians) |
| host-connect-1k-c64 | server CPU per 1,000 calls | falcon-h1+tls 0.3724 CPU s/1000 calls [0.3624-0.3776] (n=5) | falcon-h2+tls 0.6292 CPU s/1000 calls [0.6235-0.6393] (n=5) | ranges do not overlap: falcon-h2+tls higher by 69.0% (medians) |

### Results

Medians across rounds with [minimum-maximum]. p99 needs at least 1000 calls in a run and p99.9 at least 10000; max is each run's slowest call. CPU-contention groups show p50 only and no maximum, CPU, GC or allocation figures. Throughput and latency count the nominal window; CPU, GC and allocations per call count each side's resource interval (see Resource intervals).

#### host-connect-16b-c1 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | Host CPU per 1,000 calls | Driver CPU per 1,000 calls | Host allocations per call | Host peak sampled RSS | Host VmHWM | Host checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| falcon-h1 | 3/3 | 22148 [21934-22283] (n=3) | 2215/s [2193-2228] (n=3) | 423.9 us [421.9-426.0] (n=3) | 514.0 us [510.0-520.2] (n=3) | 1019.9 us [1019.9-1056.8] (n=3) | 1310.7 us [1294.3-1425.4] (n=3) | 3838.2 us [3431.2-6138.9] (n=3) | 0.4126 s [0.4101-0.4159] (n=3) | 0.1208 s [0.1202-0.1238] (n=3) | 571.1 [571.1-571.1] (n=3) | 54644 kB [52604-55300] (n=3) | 54792 kB [52668-55396] (n=3) (window) | 1258 ns [1256-1358] (n=3) per call |
| falcon-h1-rack | 3/3 | 19598 [19382-19802] (n=3) | 1960/s [1938-1980] (n=3) | 479.2 us [473.1-485.4] (n=3) | 577.5 us [569.3-581.6] (n=3) | 1146.9 us [1146.9-1237.0] (n=3) | 1531.9 us [1433.6-1581.1] (n=3) | 4015.9 us [3701.5-4073.3] (n=3) | 0.4996 s [0.4921-0.5052] (n=3) | 0.1206 s [0.1199-0.1231] (n=3) | 648.7 [648.6-648.8] (n=3) | 55404 kB [53548-57508] (n=3) | 55208 kB [53620-57624] (n=3) (window) | 1283 ns [1203-1700] (n=3) per call |
| async-host | 3/3 | 14699 [14339-14888] (n=3) | 1470/s [1434-1489] (n=3) | 643.1 us [634.9-655.4] (n=3) | 782.3 us [774.1-798.7] (n=3) | 1253.4 us [1228.8-1278.0] (n=3) | 1998.8 us [1646.6-2687.0] (n=3) | 3766.3 us [3733.4-35181.6] (n=3) | 0.6529 s [0.6449-0.6639] (n=3) | 0.2457 s [0.2438-0.2516] (n=3) | 662.8 [662.8-662.8] (n=3) | 47808 kB [47776-48088] (n=3) | 48076 kB [47840-48268] (n=3) (window) | 973 ns [954-1001] (n=3) per call |
| falcon-h2 | 3/3 | 14195 [14127-14519] (n=3) | 1420/s [1413-1452] (n=3) | 663.6 us [651.3-671.7] (n=3) | 811.0 us [798.7-827.4] (n=3) | 1310.7 us [1286.1-1359.9] (n=3) | 1613.8 us [1589.2-2146.3] (n=3) | 3661.2 us [3582.1-4390.4] (n=3) | 0.6772 s [0.6613-0.6786] (n=3) | 0.2545 s [0.2494-0.2559] (n=3) | 677.8 [677.8-677.8] (n=3) | 52080 kB [52060-52688] (n=3) | 52172 kB [52132-52812] (n=3) (window) | 1304 ns [1199-1463] (n=3) per call |

Note: throughput and latency are the Go driver's; a host request counts as served at handler completion with the response message built, before the host encodes and writes it.

Concurrency observed (maximum per-second sample):

| Entry | Round | Host handlers in flight | Driver outstanding calls | Driver open connections |
| --- | --- | --- | --- | --- |
| falcon-h1 | 1 | 0 | 1 | 1 |
| falcon-h1 | 2 | 0 | 1 | 1 |
| falcon-h1 | 3 | 0 | 1 | 1 |
| falcon-h1-rack | 1 | 0 | 1 | 1 |
| falcon-h1-rack | 2 | 0 | 1 | 1 |
| falcon-h1-rack | 3 | 0 | 1 | 1 |
| async-host | 1 | 0 | 1 | 1 |
| async-host | 2 | 0 | 1 | 1 |
| async-host | 3 | 0 | 1 | 1 |
| falcon-h2 | 1 | 0 | 1 | 1 |
| falcon-h2 | 2 | 0 | 1 | 1 |
| falcon-h2 | 3 | 0 | 1 | 1 |

Order by round: 1: falcon-h1, falcon-h1-rack, async-host, falcon-h2, go:h1-plain-pooled, go:h2-plain-pooled; 2: go:h2-plain-pooled, async-host, falcon-h2, falcon-h1-rack, falcon-h1, go:h1-plain-pooled; 3: falcon-h1-rack, go:h1-plain-pooled, falcon-h1, go:h2-plain-pooled, falcon-h2, async-host

#### host-connect-16b-c8 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | Host CPU per 1,000 calls | Driver CPU per 1,000 calls | Host allocations per call | Host peak sampled RSS | Host VmHWM | Host checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| falcon-h1 | 3/3 | 31090 [30974-31354] (n=3) | 3109/s [3097-3135] (n=3) | 2474.0 us [2474.0-2474.0] (n=3) | 3047.4 us [3014.7-3080.2] (n=3) | 3653.6 us [3571.7-3735.6] (n=3) | 4587.5 us [4456.4-4653.1] (n=3) | 6022.0 us [5720.6-6033.4] (n=3) | 0.3217 s [0.3186-0.3226] (n=3) | 0.0843 s [0.0830-0.0845] (n=3) | 552.7 [552.7-552.7] (n=3) | 56764 kB [56404-56896] (n=3) | 56848 kB [56528-57328] (n=3) (window) | 1235 ns [1231-1363] (n=3) per call |
| falcon-h2 | 3/3 | 19716 [19309-19779] (n=3) | 1972/s [1931-1978] (n=3) | 3981.3 us [3948.5-4030.5] (n=3) | 4554.8 us [4522.0-4718.6] (n=3) | 5439.5 us [5177.3-5570.6] (n=3) | 6783.0 us [6586.4-7274.5] (n=3) | 9620.3 us [9382.6-12725.2] (n=3) | 0.5069 s [0.5048-0.5178] (n=3) | 0.1649 s [0.1638-0.1679] (n=3) | 651.3 [651.2-651.3] (n=3) | 53668 kB [53592-53752] (n=3) | 53808 kB [53808-54012] (n=3) (window) | 1375 ns [1213-1417] (n=3) per call |
| async-host | 3/3 | 20310 [20210-20745] (n=3) | 2031/s [2021-2074] (n=3) | 3817.5 us [3768.3-3850.2] (n=3) | 4423.7 us [4325.4-4423.7] (n=3) | 5144.6 us [4915.2-5275.6] (n=3) | 6619.1 us [6094.8-6750.2] (n=3) | 8549.6 us [7928.2-10075.0] (n=3) | 0.4925 s [0.4817-0.4944] (n=3) | 0.1641 s [0.1628-0.1667] (n=3) | 638.2 [638.2-638.3] (n=3) | 48960 kB [48540-49652] (n=3) | 49244 kB [48676-49764] (n=3) (window) | 960 ns [952-1227] (n=3) per call |
| falcon-h1-rack | 3/3 | 26315 [24936-26378] (n=3) | 2632/s [2494-2638] (n=3) | 2932.7 us [2883.6-3047.4] (n=3) | 3571.7 us [3538.9-3899.4] (n=3) | 5144.6 us [4227.1-6094.8] (n=3) | 8650.8 us [5996.5-11599.9] (n=3) | 10568.7 us [6825.6-13280.5] (n=3) | 0.3796 s [0.3791-0.4015] (n=3) | 0.0834 s [0.0823-0.0849] (n=3) | 623.6 [623.5-623.6] (n=3) | 60960 kB [54544-67488] (n=3) | 61672 kB [54852-68008] (n=3) (window) | 1251 ns [1222-1393] (n=3) per call |

Note: throughput and latency are the Go driver's; a host request counts as served at handler completion with the response message built, before the host encodes and writes it.

Concurrency observed (maximum per-second sample):

| Entry | Round | Host handlers in flight | Driver outstanding calls | Driver open connections |
| --- | --- | --- | --- | --- |
| falcon-h1 | 1 | 1 | 8 | 8 |
| falcon-h1 | 2 | 0 | 8 | 8 |
| falcon-h1 | 3 | 0 | 8 | 8 |
| falcon-h2 | 1 | 0 | 8 | 1 |
| falcon-h2 | 2 | 0 | 8 | 1 |
| falcon-h2 | 3 | 0 | 8 | 1 |
| async-host | 1 | 0 | 8 | 1 |
| async-host | 2 | 1 | 8 | 1 |
| async-host | 3 | 0 | 8 | 1 |
| falcon-h1-rack | 1 | 0 | 8 | 8 |
| falcon-h1-rack | 2 | 0 | 8 | 8 |
| falcon-h1-rack | 3 | 0 | 8 | 8 |

Order by round: 1: go:h2-plain-pooled, go:h1-plain-pooled, falcon-h1, falcon-h2, async-host, falcon-h1-rack; 2: falcon-h1-rack, async-host, falcon-h2, falcon-h1, go:h1-plain-pooled, go:h2-plain-pooled; 3: async-host, falcon-h1, falcon-h1-rack, go:h2-plain-pooled, falcon-h2, go:h1-plain-pooled

#### host-connect-16b-c64 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | Host CPU per 1,000 calls | Driver CPU per 1,000 calls | Host allocations per call | Host peak sampled RSS | Host VmHWM | Host checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| async-host | 3/3 | 18347 [18136-18358] (n=3) | 1835/s [1814-1836] (n=3) | 34865.2 us [34865.2-35127.3] (n=3) | 36175.9 us [35913.7-37224.4] (n=3) | 40894.5 us [38797.3-40894.5] (n=3) | 45875.2 us [44040.2-46137.3] (n=3) | 46031.7 us [44460.1-46512.0] (n=3) | 0.5447 s [0.5445-0.5511] (n=3) | 0.1684 s [0.1676-0.1686] (n=3) | 638.7 [638.7-638.7] (n=3) | 48596 kB [48436-48724] (n=3) | 48848 kB [48664-48944] (n=3) (window) | 977 ns [955-983] (n=3) per call |
| falcon-h1-rack | 3/3 | 21551 [21347-22400] (n=3) | 2155/s [2135-2240] (n=3) | 29098.0 us [26476.5-29622.3] (n=3) | 33292.3 us [32768.0-36175.9] (n=3) | 44302.3 us [36175.9-60031.0] (n=3) | 59506.7 us [47972.4-73400.3] (n=3) | 60386.9 us [50906.1-85636.2] (n=3) | 0.4643 s [0.4482-0.4691] (n=3) | 0.1114 s [0.0768-0.1117] (n=3) | 622.7 [621.1-622.7] (n=3) | 94528 kB [69144-157792] (n=3) | 96484 kB [69380-193752] (n=3) (window) | 1358 ns [1215-1409] (n=3) per call |
| falcon-h2 | 3/3 | 17783 [17573-17878] (n=3) | 1778/s [1757-1788] (n=3) | 35913.7 us [35651.6-36175.9] (n=3) | 37748.7 us [36962.3-38273.0] (n=3) | 41943.0 us [41943.0-42467.3] (n=3) | 43778.0 us [43253.8-44564.5] (n=3) | 44203.6 us [43638.5-45156.9] (n=3) | 0.5621 s [0.5588-0.5691] (n=3) | 0.1689 s [0.1681-0.1709] (n=3) | 651.7 [651.7-651.8] (n=3) | 53440 kB [53308-53676] (n=3) | 53740 kB [53640-53900] (n=3) (window) | 1236 ns [1220-1362] (n=3) per call |
| falcon-h1 | 3/3 | 31623 [30666-31920] (n=3) | 3162/s [3067-3192] (n=3) | 20185.1 us [20054.0-20840.4] (n=3) | 22151.2 us [22020.1-22937.6] (n=3) | 25690.1 us [24510.5-26738.7] (n=3) | 29229.1 us [27787.3-32112.6] (n=3) | 33146.1 us [32967.5-34877.8] (n=3) | 0.3160 s [0.3132-0.3256] (n=3) | 0.0691 s [0.0686-0.0692] (n=3) | 550.9 [550.7-551.2] (n=3) | 70192 kB [68756-70564] (n=3) | 70376 kB [69068-70916] (n=3) (window) | 1273 ns [1269-1338] (n=3) per call |

Note: throughput and latency are the Go driver's; a host request counts as served at handler completion with the response message built, before the host encodes and writes it.

Concurrency observed (maximum per-second sample):

| Entry | Round | Host handlers in flight | Driver outstanding calls | Driver open connections |
| --- | --- | --- | --- | --- |
| async-host | 1 | 0 | 64 | 1 |
| async-host | 2 | 0 | 64 | 1 |
| async-host | 3 | 0 | 64 | 1 |
| falcon-h1-rack | 1 | 0 | 64 | 64 |
| falcon-h1-rack | 2 | 1 | 64 | 64 |
| falcon-h1-rack | 3 | 0 | 64 | 64 |
| falcon-h2 | 1 | 0 | 64 | 1 |
| falcon-h2 | 2 | 0 | 64 | 1 |
| falcon-h2 | 3 | 0 | 64 | 1 |
| falcon-h1 | 1 | 0 | 64 | 64 |
| falcon-h1 | 2 | 0 | 64 | 64 |
| falcon-h1 | 3 | 0 | 64 | 64 |

Order by round: 1: async-host, falcon-h1-rack, falcon-h2, go:h1-plain-pooled, go:h2-plain-pooled, falcon-h1; 2: falcon-h2, go:h1-plain-pooled, go:h2-plain-pooled, falcon-h1, async-host, falcon-h1-rack; 3: go:h1-plain-pooled, go:h2-plain-pooled, falcon-h1, async-host, falcon-h1-rack, falcon-h2

#### host-connect-1k-c1 (passed, 5 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | Host CPU per 1,000 calls | Driver CPU per 1,000 calls | Host allocations per call | Host peak sampled RSS | Host VmHWM | Host checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| falcon-h1 | 5/5 | 21943 [21616-22019] (n=5) | 2194/s [2162-2202] (n=5) | 426.0 us [423.9-428.0] (n=5) | 522.2 us [518.1-528.4] (n=5) | 1105.9 us [1081.3-1114.1] (n=5) | 1433.6 us [1343.5-2129.9] (n=5) | 4189.7 us [3360.6-30009.7] (n=5) | 0.4152 s [0.4142-0.4188] (n=5) | 0.1240 s [0.1225-0.1249] (n=5) | 572.1 [572.1-572.1] (n=5) | 55804 kB [55564-56164] (n=5) | 55980 kB [55564-56240] (n=5) (window) | 1380 ns [1303-1511] (n=5) per call |
| falcon-h2 | 5/5 | 14009 [13886-14162] (n=5) | 1401/s [1389-1416] (n=5) | 679.9 us [671.7-684.0] (n=5) | 823.3 us [811.0-831.5] (n=5) | 1335.3 us [1318.9-1351.7] (n=5) | 1769.5 us [1703.9-1916.9] (n=5) | 3681.7 us [3506.2-6707.8] (n=5) | 0.6835 s [0.6749-0.6891] (n=5) | 0.2580 s [0.2550-0.2598] (n=5) | 680.4 [680.4-680.5] (n=5) | 53784 kB [52948-54968] (n=5) | 53784 kB [53056-54980] (n=5) (window) | 1325 ns [1286-1471] (n=5) per call |
| async-host | 5/5 | 14180 [14071-14382] (n=5) | 1418/s [1407-1438] (n=5) | 667.6 us [659.5-675.8] (n=5) | 811.0 us [790.5-815.1] (n=5) | 1294.3 us [1261.6-1310.7] (n=5) | 1630.2 us [1613.8-1941.5] (n=5) | 3518.9 us [2822.6-7946.9] (n=5) | 0.6712 s [0.6644-0.6786] (n=5) | 0.2591 s [0.2539-0.2623] (n=5) | 665.4 [665.4-665.4] (n=5) | 49020 kB [47776-49912] (n=5) | 49284 kB [48148-49912] (n=5) (window) | 1030 ns [991-1135] (n=5) per call |
| falcon-h1-rack+tls | 5/5 | 17984 [17826-18122] (n=5) | 1798/s [1783-1812] (n=5) | 522.2 us [518.1-528.4] (n=5) | 647.2 us [643.1-655.4] (n=5) | 1237.0 us [1196.0-1245.2] (n=5) | 1728.5 us [1679.4-1859.6] (n=5) | 4133.3 us [3278.3-5316.8] (n=5) | 0.5436 s [0.5398-0.5502] (n=5) | 0.1319 s [0.1309-0.1339] (n=5) | 647.9 [647.6-648.0] (n=5) | 58072 kB [56880-59216] (n=5) | 58312 kB [57368-59668] (n=5) (window) | 1312 ns [1248-1627] (n=5) per call |
| falcon-h1+tls | 5/5 | 20072 [19886-20361] (n=5) | 2007/s [1989-2036] (n=5) | 469.0 us [460.8-473.1] (n=5) | 577.5 us [573.4-589.8] (n=5) | 1089.5 us [1081.3-1122.3] (n=5) | 1425.4 us [1359.9-1523.7] (n=5) | 3435.4 us [3255.8-5157.3] (n=5) | 0.4611 s [0.4540-0.4648] (n=5) | 0.1310 s [0.1289-0.1340] (n=5) | 577.0 [577.0-577.0] (n=5) | 59120 kB [58432-59984] (n=5) | 59180 kB [58484-60064] (n=5) (window) | 1514 ns [1358-2448] (n=5) per call |
| falcon-h1-rack | 5/5 | 19320 [19076-19597] (n=5) | 1932/s [1908-1960] (n=5) | 483.3 us [477.2-491.5] (n=5) | 593.9 us [573.4-598.0] (n=5) | 1220.6 us [1212.4-1253.4] (n=5) | 1515.5 us [1507.3-2129.9] (n=5) | 3627.8 us [3391.1-6906.0] (n=5) | 0.5041 s [0.4958-0.5120] (n=5) | 0.1257 s [0.1230-0.1267] (n=5) | 649.9 [649.6-649.9] (n=5) | 59252 kB [56904-61344] (n=5) | 59524 kB [56944-61308] (n=5) (window) | 1434 ns [1222-1731] (n=5) per call |
| async-host+tls | 5/5 | 13189 [13056-13354] (n=5) | 1319/s [1306-1335] (n=5) | 716.8 us [712.7-729.1] (n=5) | 860.2 us [852.0-868.4] (n=5) | 1335.3 us [1318.9-1343.5] (n=5) | 1802.2 us [1581.1-1957.9] (n=5) | 3548.9 us [3171.8-3821.4] (n=5) | 0.7281 s [0.7196-0.7377] (n=5) | 0.2724 s [0.2689-0.2736] (n=5) | 682.7 [682.7-682.8] (n=5) | 50256 kB [49960-51300] (n=5) | 50304 kB [49968-51300] (n=5) (window) | 1211 ns [1075-1229] (n=5) per call |
| falcon-h2+tls | 5/5 | 13041 [12390-13151] (n=5) | 1304/s [1239-1315] (n=5) | 729.1 us [725.0-753.7] (n=5) | 880.6 us [868.4-925.7] (n=5) | 1343.5 us [1310.7-1474.6] (n=5) | 1687.6 us [1679.4-3407.9] (n=5) | 3381.6 us [3159.8-38047.6] (n=5) | 0.7390 s [0.7324-0.7660] (n=5) | 0.2718 s [0.2709-0.2794] (n=5) | 697.7 [697.7-697.7] (n=5) | 55360 kB [54644-55400] (n=5) | 55156 kB [54644-55468] (n=5) (window) | 1379 ns [1304-1446] (n=5) per call |

Note: throughput and latency are the Go driver's; a host request counts as served at handler completion with the response message built, before the host encodes and writes it.

Concurrency observed (maximum per-second sample):

| Entry | Round | Host handlers in flight | Driver outstanding calls | Driver open connections |
| --- | --- | --- | --- | --- |
| falcon-h1 | 1 | 0 | 1 | 1 |
| falcon-h1 | 2 | 0 | 1 | 1 |
| falcon-h1 | 3 | 0 | 1 | 1 |
| falcon-h1 | 4 | 0 | 1 | 1 |
| falcon-h1 | 5 | 0 | 1 | 1 |
| falcon-h2 | 1 | 0 | 1 | 1 |
| falcon-h2 | 2 | 0 | 1 | 1 |
| falcon-h2 | 3 | 0 | 1 | 1 |
| falcon-h2 | 4 | 0 | 1 | 1 |
| falcon-h2 | 5 | 0 | 1 | 1 |
| async-host | 1 | 0 | 1 | 1 |
| async-host | 2 | 0 | 1 | 1 |
| async-host | 3 | 0 | 1 | 1 |
| async-host | 4 | 0 | 1 | 1 |
| async-host | 5 | 0 | 1 | 1 |
| falcon-h1-rack+tls | 1 | 0 | 1 | 1 |
| falcon-h1-rack+tls | 2 | 0 | 1 | 1 |
| falcon-h1-rack+tls | 3 | 0 | 1 | 1 |
| falcon-h1-rack+tls | 4 | 0 | 1 | 1 |
| falcon-h1-rack+tls | 5 | 0 | 1 | 1 |
| falcon-h1+tls | 1 | 0 | 1 | 1 |
| falcon-h1+tls | 2 | 0 | 1 | 1 |
| falcon-h1+tls | 3 | 0 | 1 | 1 |
| falcon-h1+tls | 4 | 0 | 1 | 1 |
| falcon-h1+tls | 5 | 0 | 1 | 1 |
| falcon-h1-rack | 1 | 0 | 1 | 1 |
| falcon-h1-rack | 2 | 0 | 1 | 1 |
| falcon-h1-rack | 3 | 0 | 1 | 1 |
| falcon-h1-rack | 4 | 0 | 1 | 1 |
| falcon-h1-rack | 5 | 0 | 1 | 1 |
| async-host+tls | 1 | 0 | 1 | 1 |
| async-host+tls | 2 | 0 | 1 | 1 |
| async-host+tls | 3 | 0 | 1 | 1 |
| async-host+tls | 4 | 0 | 1 | 1 |
| async-host+tls | 5 | 0 | 1 | 1 |
| falcon-h2+tls | 1 | 0 | 1 | 1 |
| falcon-h2+tls | 2 | 0 | 1 | 1 |
| falcon-h2+tls | 3 | 0 | 1 | 1 |
| falcon-h2+tls | 4 | 0 | 1 | 1 |
| falcon-h2+tls | 5 | 0 | 1 | 1 |

Order by round: 1: go:h1-tls-pooled, falcon-h1, falcon-h2, go:h2-plain-pooled, async-host, falcon-h1-rack+tls, falcon-h1+tls, go:h2-tls-pooled, go:h1-plain-pooled, falcon-h1-rack, async-host+tls, falcon-h2+tls; 2: falcon-h1, go:h1-tls-pooled, go:h2-plain-pooled, falcon-h2, falcon-h1+tls, falcon-h1-rack, async-host, go:h1-plain-pooled, go:h2-tls-pooled, falcon-h1-rack+tls, falcon-h2+tls, async-host+tls; 3: falcon-h1+tls, async-host, go:h2-tls-pooled, go:h1-plain-pooled, go:h1-tls-pooled, falcon-h2+tls, falcon-h1, go:h2-plain-pooled, falcon-h2, async-host+tls, falcon-h1-rack+tls, falcon-h1-rack; 4: falcon-h2, go:h2-plain-pooled, falcon-h1-rack+tls, falcon-h1-rack, go:h1-plain-pooled, go:h1-tls-pooled, go:h2-tls-pooled, falcon-h2+tls, async-host+tls, falcon-h1, async-host, falcon-h1+tls; 5: go:h2-tls-pooled, go:h1-plain-pooled, falcon-h2+tls, async-host+tls, falcon-h2, falcon-h1+tls, go:h2-plain-pooled, falcon-h1-rack, falcon-h1-rack+tls, async-host, go:h1-tls-pooled, falcon-h1

#### host-connect-1k-c8 (passed, 5 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | Host CPU per 1,000 calls | Driver CPU per 1,000 calls | Host allocations per call | Host peak sampled RSS | Host VmHWM | Host checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| falcon-h2+tls | 5/5 | 17346 [16762-17780] (n=5) | 1735/s [1676-1778] (n=5) | 4489.2 us [4423.7-4587.5] (n=5) | 5210.1 us [5013.5-5308.4] (n=5) | 6258.7 us [5734.4-8781.8] (n=5) | 8847.4 us [6783.0-11403.3] (n=5) | 11069.9 us [8440.1-37362.5] (n=5) | 0.5762 s [0.5623-0.5938] (n=5) | 0.1807 s [0.1772-0.1832] (n=5) | 664.0 [664.0-664.2] (n=5) | 57144 kB [56204-60112] (n=5) | 57204 kB [56652-70700] (n=5) (window) | 1355 ns [1326-1402] (n=5) per call |
| async-host | 5/5 | 19301 [18958-19454] (n=5) | 1930/s [1896-1945] (n=5) | 4030.5 us [3997.7-4079.6] (n=5) | 4685.8 us [4653.1-4948.0] (n=5) | 5275.6 us [5242.9-5898.2] (n=5) | 6389.8 us [6225.9-7536.6] (n=5) | 8065.1 us [6719.5-10663.9] (n=5) | 0.5182 s [0.5143-0.5277] (n=5) | 0.1737 s [0.1706-0.1747] (n=5) | 641.1 [641.1-641.2] (n=5) | 48804 kB [48464-52620] (n=5) | 48844 kB [48464-52624] (n=5) (window) | 993 ns [981-1220] (n=5) per call |
| falcon-h1-rack+tls | 5/5 | 23062 [22476-23472] (n=5) | 2306/s [2248-2347] (n=5) | 3326.0 us [3276.8-3375.1] (n=5) | 4112.4 us [3948.5-4112.4] (n=5) | 5406.7 us [4784.1-8192.0] (n=5) | 8159.2 us [5734.4-15138.8] (n=5) | 12792.8 us [7266.3-26201.2] (n=5) | 0.4336 s [0.4261-0.4448] (n=5) | 0.0957 s [0.0917-0.0987] (n=5) | 631.0 [630.8-631.1] (n=5) | 71360 kB [60480-95016] (n=5) | 71620 kB [60524-94700] (n=5) (window) | 1405 ns [1360-1602] (n=5) per call |
| falcon-h1-rack | 5/5 | 24968 [24379-25792] (n=5) | 2497/s [2438-2579] (n=5) | 3063.8 us [3014.7-3162.1] (n=5) | 3817.5 us [3604.5-3899.4] (n=5) | 4718.6 us [4292.6-5636.1] (n=5) | 6357.0 us [5275.6-12320.8] (n=5) | 11697.8 us [6402.9-41083.1] (n=5) | 0.3998 s [0.3877-0.4104] (n=5) | 0.0898 s [0.0867-0.0919] (n=5) | 624.6 [624.5-624.6] (n=5) | 56288 kB [55512-65352] (n=5) | 56824 kB [55632-65476] (n=5) (window) | 1253 ns [1226-1601] (n=5) per call |
| falcon-h1+tls | 5/5 | 27574 [26670-28259] (n=5) | 2757/s [2667-2826] (n=5) | 2801.7 us [2752.5-2883.6] (n=5) | 3424.3 us [3293.2-3571.7] (n=5) | 4161.5 us [3981.3-4423.7] (n=5) | 5177.3 us [4980.7-5767.2] (n=5) | 6965.9 us [6234.7-7063.6] (n=5) | 0.3625 s [0.3536-0.3746] (n=5) | 0.0947 s [0.0940-0.0973] (n=5) | 564.0 [564.0-564.1] (n=5) | 61476 kB [60312-64188] (n=5) | 61600 kB [60420-64368] (n=5) (window) | 1394 ns [1379-1471] (n=5) per call |
| falcon-h1 | 5/5 | 30236 [29738-30520] (n=5) | 3024/s [2974-3052] (n=5) | 2539.5 us [2506.8-2555.9] (n=5) | 3178.5 us [3096.6-3211.3] (n=5) | 3866.6 us [3801.1-3964.9] (n=5) | 4816.9 us [4620.3-5144.6] (n=5) | 6739.6 us [6264.9-8115.5] (n=5) | 0.3307 s [0.3273-0.3363] (n=5) | 0.0877 s [0.0866-0.0892] (n=5) | 553.7 [553.7-553.8] (n=5) | 60212 kB [59764-60772] (n=5) | 60332 kB [59792-60740] (n=5) (window) | 1265 ns [1224-1332] (n=5) per call |
| async-host+tls | 5/5 | 17633 [17506-18100] (n=5) | 1763/s [1751-1810] (n=5) | 4423.7 us [4325.4-4489.2] (n=5) | 5079.0 us [4948.0-5111.8] (n=5) | 5734.4 us [5603.3-6029.3] (n=5) | 7307.3 us [6619.1-10158.1] (n=5) | 9864.0 us [7968.4-12864.3] (n=5) | 0.5672 s [0.5523-0.5715] (n=5) | 0.1798 s [0.1782-0.1821] (n=5) | 651.0 [650.9-651.1] (n=5) | 50692 kB [50528-53952] (n=5) | 50944 kB [50620-55140] (n=5) (window) | 1086 ns [1043-1239] (n=5) per call |
| falcon-h2 | 5/5 | 19033 [18599-19422] (n=5) | 1903/s [1860-1942] (n=5) | 4112.4 us [4030.5-4194.3] (n=5) | 4751.4 us [4587.5-4882.4] (n=5) | 5570.6 us [5341.2-5734.4] (n=5) | 7143.4 us [6553.6-7536.6] (n=5) | 9548.5 us [8435.7-13865.4] (n=5) | 0.5251 s [0.5140-0.5379] (n=5) | 0.1740 s [0.1715-0.1782] (n=5) | 654.1 [654.1-654.2] (n=5) | 54248 kB [53776-54836] (n=5) | 54388 kB [53776-54848] (n=5) (window) | 1277 ns [1236-1534] (n=5) per call |

Note: throughput and latency are the Go driver's; a host request counts as served at handler completion with the response message built, before the host encodes and writes it.

Concurrency observed (maximum per-second sample):

| Entry | Round | Host handlers in flight | Driver outstanding calls | Driver open connections |
| --- | --- | --- | --- | --- |
| falcon-h2+tls | 1 | 1 | 8 | 1 |
| falcon-h2+tls | 2 | 0 | 8 | 1 |
| falcon-h2+tls | 3 | 0 | 8 | 1 |
| falcon-h2+tls | 4 | 0 | 8 | 1 |
| falcon-h2+tls | 5 | 0 | 8 | 1 |
| async-host | 1 | 0 | 8 | 1 |
| async-host | 2 | 0 | 8 | 1 |
| async-host | 3 | 0 | 8 | 1 |
| async-host | 4 | 1 | 8 | 1 |
| async-host | 5 | 0 | 8 | 1 |
| falcon-h1-rack+tls | 1 | 0 | 8 | 8 |
| falcon-h1-rack+tls | 2 | 1 | 8 | 8 |
| falcon-h1-rack+tls | 3 | 0 | 8 | 8 |
| falcon-h1-rack+tls | 4 | 0 | 8 | 8 |
| falcon-h1-rack+tls | 5 | 0 | 8 | 8 |
| falcon-h1-rack | 1 | 0 | 8 | 8 |
| falcon-h1-rack | 2 | 0 | 8 | 8 |
| falcon-h1-rack | 3 | 0 | 8 | 8 |
| falcon-h1-rack | 4 | 0 | 8 | 8 |
| falcon-h1-rack | 5 | 0 | 8 | 8 |
| falcon-h1+tls | 1 | 0 | 8 | 8 |
| falcon-h1+tls | 2 | 0 | 8 | 8 |
| falcon-h1+tls | 3 | 0 | 8 | 8 |
| falcon-h1+tls | 4 | 0 | 8 | 8 |
| falcon-h1+tls | 5 | 0 | 8 | 8 |
| falcon-h1 | 1 | 1 | 8 | 8 |
| falcon-h1 | 2 | 0 | 8 | 8 |
| falcon-h1 | 3 | 0 | 8 | 8 |
| falcon-h1 | 4 | 0 | 8 | 8 |
| falcon-h1 | 5 | 0 | 8 | 8 |
| async-host+tls | 1 | 0 | 8 | 1 |
| async-host+tls | 2 | 0 | 8 | 1 |
| async-host+tls | 3 | 0 | 8 | 1 |
| async-host+tls | 4 | 0 | 8 | 1 |
| async-host+tls | 5 | 0 | 8 | 1 |
| falcon-h2 | 1 | 0 | 8 | 1 |
| falcon-h2 | 2 | 0 | 8 | 1 |
| falcon-h2 | 3 | 0 | 8 | 1 |
| falcon-h2 | 4 | 0 | 8 | 1 |
| falcon-h2 | 5 | 0 | 8 | 1 |

Order by round: 1: go:h2-plain-pooled, falcon-h2+tls, async-host, falcon-h1-rack+tls, go:h2-tls-pooled, falcon-h1-rack, falcon-h1+tls, falcon-h1, async-host+tls, go:h1-plain-pooled, go:h1-tls-pooled, falcon-h2; 2: falcon-h1-rack+tls, async-host, go:h2-plain-pooled, go:h1-tls-pooled, go:h1-plain-pooled, falcon-h1, falcon-h2+tls, async-host+tls, go:h2-tls-pooled, falcon-h1+tls, falcon-h2, falcon-h1-rack; 3: falcon-h1+tls, go:h2-tls-pooled, go:h1-plain-pooled, falcon-h2+tls, falcon-h1-rack, falcon-h1-rack+tls, async-host+tls, go:h1-tls-pooled, falcon-h2, falcon-h1, async-host, go:h2-plain-pooled; 4: go:h1-tls-pooled, go:h2-plain-pooled, falcon-h1-rack+tls, falcon-h2, falcon-h1+tls, async-host+tls, async-host, go:h2-tls-pooled, go:h1-plain-pooled, falcon-h2+tls, falcon-h1-rack, falcon-h1; 5: falcon-h2+tls, go:h1-plain-pooled, falcon-h1+tls, async-host, falcon-h1, go:h1-tls-pooled, go:h2-tls-pooled, falcon-h2, falcon-h1-rack, async-host+tls, go:h2-plain-pooled, falcon-h1-rack+tls

#### host-connect-1k-c64 (passed, 5 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | Host CPU per 1,000 calls | Driver CPU per 1,000 calls | Host allocations per call | Host peak sampled RSS | Host VmHWM | Host checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| async-host+tls | 5/5 | 15906 [15755-16197] (n=5) | 1591/s [1576-1620] (n=5) | 39845.9 us [39059.5-40108.0] (n=5) | 42729.5 us [41943.0-43253.8] (n=5) | 46399.5 us [44826.6-47448.1] (n=5) | 51642.4 us [49807.4-58458.1] (n=5) | 51657.1 us [50261.6-58879.8] (n=5) | 0.6285 s [0.6170-0.6342] (n=5) | 0.1857 s [0.1801-0.1879] (n=5) | 651.3 [651.2-651.4] (n=5) | 51908 kB [51268-52756] (n=5) | 51976 kB [50976-52824] (n=5) (window) | 1139 ns [1043-1266] (n=5) per call |
| falcon-h1 | 5/5 | 29945 [29704-30343] (n=5) | 2994/s [2970-3034] (n=5) | 21233.7 us [20971.5-21495.8] (n=5) | 23855.1 us [23068.7-23855.1] (n=5) | 27918.3 us [25559.0-28180.5] (n=5) | 33816.6 us [30277.6-46661.6] (n=5) | 35680.5 us [35212.1-55509.1] (n=5) | 0.3341 s [0.3297-0.3372] (n=5) | 0.0728 s [0.0724-0.0751] (n=5) | 552.2 [552.1-552.4] (n=5) | 79484 kB [76164-92764] (n=5) | 79764 kB [76692-93040] (n=5) (window) | 1328 ns [1226-1524] (n=5) per call |
| falcon-h1-rack+tls | 5/5 | 20919 [19618-21748] (n=5) | 2092/s [1962-2175] (n=5) | 30146.6 us [29229.1-32374.8] (n=5) | 34340.9 us [32768.0-38010.9] (n=5) | 45088.8 us [36700.2-51380.2] (n=5) | 50069.5 us [38797.3-74973.2] (n=5) | 51009.5 us [40240.9-75394.0] (n=5) | 0.4780 s [0.4601-0.5099] (n=5) | 0.0897 s [0.0878-0.1107] (n=5) | 630.2 [629.7-630.4] (n=5) | 80260 kB [75444-123852] (n=5) | 80460 kB [75768-127776] (n=5) (window) | 1343 ns [1268-1450] (n=5) per call |
| falcon-h1-rack | 5/5 | 20079 [19695-23619] (n=5) | 2008/s [1970-2362] (n=5) | 30408.7 us [26345.5-32374.8] (n=5) | 35913.7 us [30933.0-40370.2] (n=5) | 45088.8 us [38535.2-51642.4] (n=5) | 54788.1 us [40632.3-73905.5] (n=5) | 54904.4 us [42684.1-73905.5] (n=5) | 0.4987 s [0.4235-0.5081] (n=5) | 0.1167 s [0.0832-0.1265] (n=5) | 623.2 [622.4-625.4] (n=5) | 90936 kB [70364-116192] (n=5) | 91688 kB [70724-115984] (n=5) (window) | 1363 ns [1214-1504] (n=5) per call |
| falcon-h2+tls | 5/5 | 15881 [15635-16026] (n=5) | 1588/s [1564-1603] (n=5) | 40108.0 us [39583.7-40370.2] (n=5) | 42729.5 us [42205.2-44040.2] (n=5) | 47710.2 us [44302.3-47972.4] (n=5) | 50593.8 us [47972.4-54526.0] (n=5) | 51421.0 us [48407.5-55665.7] (n=5) | 0.6292 s [0.6235-0.6393] (n=5) | 0.1857 s [0.1838-0.1870] (n=5) | 664.3 [664.2-664.3] (n=5) | 56644 kB [56104-58452] (n=5) | 56648 kB [56124-58456] (n=5) (window) | 1440 ns [1316-1755] (n=5) per call |
| falcon-h2 | 5/5 | 16528 [16429-17113] (n=5) | 1653/s [1643-1711] (n=5) | 38273.0 us [36962.3-38535.2] (n=5) | 41156.6 us [39845.9-41680.9] (n=5) | 44826.6 us [42729.5-46661.6] (n=5) | 49283.1 us [44302.3-57933.8] (n=5) | 49931.4 us [45466.6-59285.3] (n=5) | 0.6046 s [0.5835-0.6080] (n=5) | 0.1799 s [0.1795-0.1816] (n=5) | 654.5 [654.5-654.5] (n=5) | 54612 kB [53780-54652] (n=5) | 54372 kB [53636-54748] (n=5) (window) | 1304 ns [1259-1382] (n=5) per call |
| async-host | 5/5 | 17200 [16778-17239] (n=5) | 1720/s [1678-1724] (n=5) | 36700.2 us [36438.0-37748.7] (n=5) | 40108.0 us [39583.7-40894.5] (n=5) | 44040.2 us [43515.9-51380.2] (n=5) | 52690.9 us [47448.1-120062.0] (n=5) | 54123.5 us [47963.9-130297.7] (n=5) | 0.5808 s [0.5792-0.5955] (n=5) | 0.1817 s [0.1784-0.1832] (n=5) | 641.5 [641.5-641.6] (n=5) | 48184 kB [47776-49112] (n=5) | 48392 kB [47948-49180] (n=5) (window) | 1006 ns [993-1147] (n=5) per call |
| falcon-h1+tls | 5/5 | 26865 [26513-27616] (n=5) | 2686/s [2651-2762] (n=5) | 23724.0 us [23068.7-23986.2] (n=5) | 26083.3 us [25296.9-27000.8] (n=5) | 30277.6 us [29098.0-34865.2] (n=5) | 37748.7 us [31326.2-43253.8] (n=5) | 38717.2 us [33806.3-48884.8] (n=5) | 0.3724 s [0.3624-0.3776] (n=5) | 0.0830 s [0.0809-0.0850] (n=5) | 563.1 [562.9-563.2] (n=5) | 70360 kB [68664-72076] (n=5) | 70644 kB [69200-72700] (n=5) (window) | 1388 ns [1274-1546] (n=5) per call |

Note: throughput and latency are the Go driver's; a host request counts as served at handler completion with the response message built, before the host encodes and writes it.

Concurrency observed (maximum per-second sample):

| Entry | Round | Host handlers in flight | Driver outstanding calls | Driver open connections |
| --- | --- | --- | --- | --- |
| async-host+tls | 1 | 1 | 64 | 1 |
| async-host+tls | 2 | 0 | 64 | 1 |
| async-host+tls | 3 | 0 | 64 | 1 |
| async-host+tls | 4 | 0 | 64 | 1 |
| async-host+tls | 5 | 0 | 64 | 1 |
| falcon-h1 | 1 | 0 | 64 | 64 |
| falcon-h1 | 2 | 0 | 64 | 64 |
| falcon-h1 | 3 | 0 | 64 | 64 |
| falcon-h1 | 4 | 1 | 64 | 64 |
| falcon-h1 | 5 | 0 | 64 | 64 |
| falcon-h1-rack+tls | 1 | 0 | 64 | 64 |
| falcon-h1-rack+tls | 2 | 1 | 64 | 64 |
| falcon-h1-rack+tls | 3 | 0 | 64 | 64 |
| falcon-h1-rack+tls | 4 | 1 | 64 | 64 |
| falcon-h1-rack+tls | 5 | 0 | 64 | 64 |
| falcon-h1-rack | 1 | 0 | 64 | 64 |
| falcon-h1-rack | 2 | 0 | 64 | 64 |
| falcon-h1-rack | 3 | 0 | 64 | 64 |
| falcon-h1-rack | 4 | 0 | 64 | 64 |
| falcon-h1-rack | 5 | 0 | 64 | 64 |
| falcon-h2+tls | 1 | 0 | 64 | 1 |
| falcon-h2+tls | 2 | 0 | 64 | 1 |
| falcon-h2+tls | 3 | 0 | 64 | 1 |
| falcon-h2+tls | 4 | 0 | 64 | 1 |
| falcon-h2+tls | 5 | 0 | 64 | 1 |
| falcon-h2 | 1 | 0 | 64 | 1 |
| falcon-h2 | 2 | 1 | 64 | 1 |
| falcon-h2 | 3 | 0 | 64 | 1 |
| falcon-h2 | 4 | 1 | 64 | 1 |
| falcon-h2 | 5 | 0 | 64 | 1 |
| async-host | 1 | 0 | 64 | 1 |
| async-host | 2 | 0 | 64 | 1 |
| async-host | 3 | 0 | 64 | 1 |
| async-host | 4 | 1 | 64 | 1 |
| async-host | 5 | 0 | 64 | 1 |
| falcon-h1+tls | 1 | 1 | 64 | 64 |
| falcon-h1+tls | 2 | 0 | 64 | 64 |
| falcon-h1+tls | 3 | 0 | 64 | 64 |
| falcon-h1+tls | 4 | 0 | 64 | 64 |
| falcon-h1+tls | 5 | 0 | 64 | 64 |

Order by round: 1: async-host+tls, falcon-h1, falcon-h1-rack+tls, go:h2-tls-pooled, go:h1-tls-pooled, go:h1-plain-pooled, falcon-h1-rack, falcon-h2+tls, falcon-h2, go:h2-plain-pooled, async-host, falcon-h1+tls; 2: go:h2-plain-pooled, async-host+tls, falcon-h1, go:h1-tls-pooled, falcon-h1-rack+tls, falcon-h1-rack, falcon-h2, go:h1-plain-pooled, falcon-h1+tls, go:h2-tls-pooled, falcon-h2+tls, async-host; 3: go:h1-plain-pooled, falcon-h2+tls, async-host, falcon-h2, falcon-h1+tls, go:h2-plain-pooled, go:h2-tls-pooled, async-host+tls, go:h1-tls-pooled, falcon-h1-rack, falcon-h1, falcon-h1-rack+tls; 4: go:h2-tls-pooled, go:h2-plain-pooled, async-host+tls, falcon-h1-rack+tls, falcon-h1, falcon-h2, falcon-h1+tls, falcon-h1-rack, async-host, go:h1-tls-pooled, go:h1-plain-pooled, falcon-h2+tls; 5: falcon-h2+tls, async-host, falcon-h1+tls, falcon-h1-rack, falcon-h2, async-host+tls, go:h2-plain-pooled, falcon-h1, go:h2-tls-pooled, go:h1-plain-pooled, falcon-h1-rack+tls, go:h1-tls-pooled

#### host-connect-64k-c1 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | Host CPU per 1,000 calls | Driver CPU per 1,000 calls | Host allocations per call | Host peak sampled RSS | Host VmHWM | Host checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| falcon-h1 | 3/3 | 15570 [15484-15781] (n=3) | 1557/s [1548-1578] (n=3) | 602.1 us [593.9-606.2] (n=3) | 761.9 us [749.6-766.0] (n=3) | 1318.9 us [1302.5-1327.1] (n=3) | 2089.0 us [1843.2-2572.3] (n=3) | 6177.5 us [3884.6-6632.6] (n=3) | 0.5738 s [0.5643-0.5765] (n=3) | 0.2189 s [0.2170-0.2202] (n=3) | 586.8 [586.8-586.8] (n=3) | 107344 kB [102356-109588] (n=3) | 107736 kB [102732-109588] (n=3) (window) | 2357 ns [2302-2625] (n=3) per call |
| falcon-h2 | 3/3 | 10578 [10147-10788] (n=3) | 1058/s [1015-1079] (n=3) | 884.7 us [868.4-946.2] (n=3) | 1097.7 us [1097.7-1155.1] (n=3) | 1663.0 us [1613.8-1720.3] (n=3) | 3293.2 us [2834.4-3358.7] (n=3) | 6721.0 us [6315.8-25482.2] (n=3) | 0.9026 s [0.8857-0.9572] (n=3) | 0.3696 s [0.3693-0.3723] (n=3) | 745.3 [745.2-745.3] (n=3) | 129020 kB [118736-130864] (n=3) | 129644 kB [119360-131688] (n=3) (window) | 2408 ns [2264-2500] (n=3) per call |
| falcon-h1-rack | 3/3 | 13992 [13822-14114] (n=3) | 1399/s [1382-1411] (n=3) | 671.7 us [663.6-675.8] (n=3) | 835.6 us [831.5-852.0] (n=3) | 1450.0 us [1425.4-1466.4] (n=3) | 2244.6 us [1998.8-2621.4] (n=3) | 3921.8 us [3649.9-6027.8] (n=3) | 0.6757 s [0.6704-0.6846] (n=3) | 0.2213 s [0.2196-0.2216] (n=3) | 659.7 [659.6-659.7] (n=3) | 103704 kB [100172-107056] (n=3) | 104020 kB [103928-116944] (n=3) (window) | 2319 ns [2278-2382] (n=3) per call |
| async-host | 3/3 | 10811 [10809-10908] (n=3) | 1081/s [1081-1091] (n=3) | 868.4 us [864.3-876.5] (n=3) | 1073.2 us [1065.0-1089.5] (n=3) | 1646.6 us [1597.4-1679.4] (n=3) | 2375.7 us [1990.7-2637.8] (n=3) | 4613.1 us [3695.2-5017.4] (n=3) | 0.8843 s [0.8808-0.8870] (n=3) | 0.3683 s [0.3677-0.3704] (n=3) | 730.3 [730.3-730.3] (n=3) | 90080 kB [86544-90496] (n=3) | 90152 kB [86408-90264] (n=3) (window) | 2054 ns [2034-2199] (n=3) per call |

Note: throughput and latency are the Go driver's; a host request counts as served at handler completion with the response message built, before the host encodes and writes it.

Concurrency observed (maximum per-second sample):

| Entry | Round | Host handlers in flight | Driver outstanding calls | Driver open connections |
| --- | --- | --- | --- | --- |
| falcon-h1 | 1 | 0 | 1 | 1 |
| falcon-h1 | 2 | 0 | 1 | 1 |
| falcon-h1 | 3 | 0 | 1 | 1 |
| falcon-h2 | 1 | 0 | 1 | 1 |
| falcon-h2 | 2 | 0 | 1 | 1 |
| falcon-h2 | 3 | 0 | 1 | 1 |
| falcon-h1-rack | 1 | 0 | 1 | 1 |
| falcon-h1-rack | 2 | 0 | 1 | 1 |
| falcon-h1-rack | 3 | 0 | 1 | 1 |
| async-host | 1 | 0 | 1 | 1 |
| async-host | 2 | 0 | 1 | 1 |
| async-host | 3 | 0 | 1 | 1 |

Order by round: 1: go:h1-plain-pooled, falcon-h1, falcon-h2, falcon-h1-rack, go:h2-plain-pooled, async-host; 2: go:h2-plain-pooled, go:h1-plain-pooled, async-host, falcon-h2, falcon-h1, falcon-h1-rack; 3: falcon-h1-rack, async-host, go:h1-plain-pooled, falcon-h1, falcon-h2, go:h2-plain-pooled

#### host-connect-64k-c8 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | Host CPU per 1,000 calls | Driver CPU per 1,000 calls | Host allocations per call | Host peak sampled RSS | Host VmHWM | Host checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| falcon-h1 | 3/3 | 21298 [20700-21443] (n=3) | 2130/s [2070-2144] (n=3) | 3637.2 us [3588.1-3686.4] (n=3) | 4456.4 us [4456.4-4653.1] (n=3) | 5472.3 us [5374.0-6193.2] (n=3) | 6881.3 us [6717.4-9830.4] (n=3) | 8177.8 us [8071.4-12692.9] (n=3) | 0.4692 s [0.4659-0.4828] (n=3) | 0.1772 s [0.1765-0.1829] (n=3) | 569.0 [568.9-569.1] (n=3) | 129744 kB [128848-156008] (n=3) | 130244 kB [130192-185596] (n=3) (window) | 2404 ns [2359-2568] (n=3) per call |
| falcon-h2 | 3/3 | 13759 [13294-13862] (n=3) | 1376/s [1329-1386] (n=3) | 5701.6 us [5668.9-5931.0] (n=3) | 6488.1 us [6488.1-6783.0] (n=3) | 7634.9 us [7602.2-7831.6] (n=3) | 9371.6 us [8978.4-9830.4] (n=3) | 11463.1 us [10255.7-13470.3] (n=3) | 0.7270 s [0.7218-0.7520] (n=3) | 0.2855 s [0.2706-0.2860] (n=3) | 719.9 [710.7-720.0] (n=3) | 133604 kB [133512-136164] (n=3) | 134444 kB [133892-135916] (n=3) (window) | 2342 ns [2292-2455] (n=3) per call |
| falcon-h1-rack | 3/3 | 17154 [17018-17611] (n=3) | 1715/s [1702-1761] (n=3) | 4390.9 us [4292.6-4423.7] (n=3) | 5439.5 us [5439.5-5636.1] (n=3) | 9895.9 us [8650.8-11665.4] (n=3) | 13959.2 us [12779.5-16711.7] (n=3) | 18570.1 us [14604.3-20411.4] (n=3) | 0.5829 s [0.5677-0.5877] (n=3) | 0.1864 s [0.1831-0.1890] (n=3) | 634.6 [634.6-634.7] (n=3) | 211972 kB [154028-295556] (n=3) | 212872 kB [211948-317836] (n=3) (window) | 2433 ns [2378-2548] (n=3) per call |
| async-host | 3/3 | 13688 [13667-14095] (n=3) | 1369/s [1367-1410] (n=3) | 5734.4 us [5570.6-5734.4] (n=3) | 6520.8 us [6324.2-6586.4] (n=3) | 7536.6 us [7241.7-7667.7] (n=3) | 8912.9 us [8060.9-9371.6] (n=3) | 10291.4 us [9695.9-13566.8] (n=3) | 0.7308 s [0.7098-0.7310] (n=3) | 0.2859 s [0.2843-0.2868] (n=3) | 706.9 [706.9-706.9] (n=3) | 95824 kB [93508-96172] (n=3) | 96060 kB [93512-96696] (n=3) (window) | 2226 ns [2119-2282] (n=3) per call |

Note: throughput and latency are the Go driver's; a host request counts as served at handler completion with the response message built, before the host encodes and writes it.

Concurrency observed (maximum per-second sample):

| Entry | Round | Host handlers in flight | Driver outstanding calls | Driver open connections |
| --- | --- | --- | --- | --- |
| falcon-h1 | 1 | 0 | 8 | 8 |
| falcon-h1 | 2 | 0 | 8 | 8 |
| falcon-h1 | 3 | 1 | 8 | 8 |
| falcon-h2 | 1 | 0 | 8 | 1 |
| falcon-h2 | 2 | 0 | 8 | 1 |
| falcon-h2 | 3 | 1 | 8 | 1 |
| falcon-h1-rack | 1 | 0 | 8 | 8 |
| falcon-h1-rack | 2 | 0 | 8 | 8 |
| falcon-h1-rack | 3 | 0 | 8 | 8 |
| async-host | 1 | 0 | 8 | 1 |
| async-host | 2 | 0 | 8 | 1 |
| async-host | 3 | 0 | 8 | 1 |

Order by round: 1: falcon-h1, go:h2-plain-pooled, falcon-h2, falcon-h1-rack, async-host, go:h1-plain-pooled; 2: go:h2-plain-pooled, falcon-h2, falcon-h1-rack, async-host, go:h1-plain-pooled, falcon-h1; 3: falcon-h1-rack, async-host, go:h1-plain-pooled, falcon-h1, go:h2-plain-pooled, falcon-h2

#### host-connect-64k-c64 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | Host CPU per 1,000 calls | Driver CPU per 1,000 calls | Host allocations per call | Host peak sampled RSS | Host VmHWM | Host checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| async-host | 3/3 | 12440 [12324-12651] (n=3) | 1244/s [1232-1265] (n=3) | 51118.1 us [50331.6-51642.4] (n=3) | 54263.8 us [52953.1-54788.1] (n=3) | 57409.5 us [56361.0-59506.7] (n=3) | 58982.4 us [58720.3-68681.7] (n=3) | 64141.9 us [59015.6-68786.1] (n=3) | 0.8030 s [0.7897-0.8102] (n=3) | 0.2744 s [0.2686-0.2747] (n=3) | 697.6 [697.6-697.7] (n=3) | 95640 kB [95604-96744] (n=3) | 95688 kB [95368-97084] (n=3) (window) | 2207 ns [2014-2245] (n=3) per call |
| falcon-h1-rack | 3/3 | 15695 [9919-15996] (n=3) | 1570/s [992-1600] (n=3) | 40632.3 us [39583.7-65011.7] (n=3) | 44302.3 us [43253.8-76021.8] (n=3) | 49283.1 us [48496.6-176160.8] (n=3) | 61341.7 us [51904.5-70778.9] (n=2) | 72365.3 us [54923.2-200549.4] (n=3) | 0.6375 s [0.6261-1.0122] (n=3) | 0.2080 s [0.1921-0.2374] (n=3) | 633.6 [633.4-633.8] (n=3) | 241688 kB [220996-1362116] (n=3) | 242896 kB [221148-1428944] (n=3) (window) | 2476 ns [2298-2506] (n=3) per call |
| falcon-h1 | 3/3 | 20436 [19772-20658] (n=3) | 2044/s [1977-2066] (n=3) | 31326.2 us [30801.9-32243.7] (n=3) | 33816.6 us [33554.4-34865.2] (n=3) | 39321.6 us [37486.6-40894.5] (n=3) | 43253.8 us [42729.5-47185.9] (n=3) | 49576.5 us [44688.5-49718.6] (n=3) | 0.4893 s [0.4842-0.5056] (n=3) | 0.1579 s [0.1566-0.1581] (n=3) | 567.0 [567.0-567.1] (n=3) | 180108 kB [178020-180656] (n=3) | 181132 kB [179664-183232] (n=3) (window) | 2298 ns [2290-2775] (n=3) per call |
| falcon-h2 | 3/3 | 12052 [12047-12236] (n=3) | 1205/s [1205-1224] (n=3) | 52690.9 us [51904.5-52690.9] (n=3) | 56623.1 us [55050.2-56623.1] (n=3) | 60031.0 us [58720.3-60817.4] (n=3) | 63438.8 us [62128.1-65798.1] (n=3) | 63964.5 us [63133.2-67801.0] (n=3) | 0.8287 s [0.8170-0.8293] (n=3) | 0.2749 s [0.2727-0.2770] (n=3) | 710.6 [710.6-710.7] (n=3) | 144416 kB [143192-145024] (n=3) | 144896 kB [143332-145024] (n=3) (window) | 2366 ns [2362-2368] (n=3) per call |

Note: throughput and latency are the Go driver's; a host request counts as served at handler completion with the response message built, before the host encodes and writes it.

Concurrency observed (maximum per-second sample):

| Entry | Round | Host handlers in flight | Driver outstanding calls | Driver open connections |
| --- | --- | --- | --- | --- |
| async-host | 1 | 0 | 64 | 1 |
| async-host | 2 | 1 | 64 | 1 |
| async-host | 3 | 0 | 64 | 1 |
| falcon-h1-rack | 1 | 1 | 64 | 64 |
| falcon-h1-rack | 2 | 0 | 64 | 64 |
| falcon-h1-rack | 3 | 0 | 64 | 64 |
| falcon-h1 | 1 | 0 | 64 | 64 |
| falcon-h1 | 2 | 0 | 64 | 64 |
| falcon-h1 | 3 | 1 | 64 | 64 |
| falcon-h2 | 1 | 0 | 64 | 1 |
| falcon-h2 | 2 | 0 | 64 | 1 |
| falcon-h2 | 3 | 0 | 64 | 1 |

Order by round: 1: go:h2-plain-pooled, async-host, go:h1-plain-pooled, falcon-h1-rack, falcon-h1, falcon-h2; 2: falcon-h2, falcon-h1-rack, async-host, go:h1-plain-pooled, go:h2-plain-pooled, falcon-h1; 3: go:h1-plain-pooled, falcon-h1, falcon-h2, go:h2-plain-pooled, falcon-h1-rack, async-host

#### host-connect-1m-c1 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | Host CPU per 1,000 calls | Driver CPU per 1,000 calls | Host allocations per call | Host peak sampled RSS | Host VmHWM | Host checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| falcon-h1-rack | 3/3 | 3050 [3043-3121] (n=3) | 305/s [304-312] (n=3) | 3178.5 us [3129.3-3227.6] (n=3) | 3768.3 us [3719.2-3866.6] (n=3) | 4522.0 us [4456.4-4751.4] (n=3) | - | 9691.3 us [9448.8-15724.1] (n=3) | 2.9363 s [2.8806-2.9603] (n=3) | 1.5055 s [1.5031-1.5315] (n=3) | 803.4 [803.3-803.5] (n=3) | 124372 kB [115292-127896] (n=3) | 127896 kB [115292-139704] (n=3) (window) | 19983 ns [19896-20551] (n=3) per call |
| falcon-h1 | 3/3 | 3197 [3099-3204] (n=3) | 320/s [310-320] (n=3) | 3031.0 us [3014.7-3129.3] (n=3) | 3686.4 us [3653.6-3850.2] (n=3) | 4522.0 us [4358.1-4948.0] (n=3) | - | 6635.0 us [6195.3-7377.3] (n=3) | 2.7104 s [2.6836-2.7423] (n=3) | 1.5130 s [1.4832-1.5309] (n=3) | 803.9 [803.3-804.3] (n=3) | 128176 kB [115420-130504] (n=3) | 128176 kB [115420-130504] (n=3) (window) | 19949 ns [19841-20338] (n=3) per call |
| falcon-h2 | 3/3 | 2126 [2124-2132] (n=3) | 213/s [212-213] (n=3) | 4456.4 us [4456.4-4620.3] (n=3) | 5341.2 us [5341.2-5374.0] (n=3) | 9699.3 us [6291.5-9764.9] (n=3) | - | 17542.3 us [7773.8-18147.5] (n=3) | 4.1351 s [4.1282-4.1482] (n=3) | 2.2084 s [2.1995-2.2470] (n=3) | 1651.1 [1651.1-1651.2] (n=3) | 225184 kB [195348-230464] (n=3) | 229576 kB [195348-232592] (n=3) (window) | 20094 ns [19873-20754] (n=3) per call |
| async-host | 3/3 | 2208 [2205-2235] (n=3) | 221/s [220-224] (n=3) | 4423.7 us [4390.9-4456.4] (n=3) | 5210.1 us [5111.8-5210.1] (n=3) | 6258.7 us [5996.5-6324.2] (n=3) | - | 8920.6 us [7748.0-9781.2] (n=3) | 3.9604 s [3.9117-3.9910] (n=3) | 2.1898 s [2.1744-2.2141] (n=3) | 1633.0 [1632.9-1633.1] (n=3) | 180364 kB [175292-192840] (n=3) | 180080 kB [179072-192904] (n=3) (window) | 20309 ns [19470-21309] (n=3) per call |

Note: throughput and latency are the Go driver's; a host request counts as served at handler completion with the response message built, before the host encodes and writes it.

Concurrency observed (maximum per-second sample):

| Entry | Round | Host handlers in flight | Driver outstanding calls | Driver open connections |
| --- | --- | --- | --- | --- |
| falcon-h1-rack | 1 | 0 | 1 | 1 |
| falcon-h1-rack | 2 | 0 | 1 | 1 |
| falcon-h1-rack | 3 | 0 | 1 | 1 |
| falcon-h1 | 1 | 0 | 1 | 1 |
| falcon-h1 | 2 | 0 | 1 | 1 |
| falcon-h1 | 3 | 0 | 1 | 1 |
| falcon-h2 | 1 | 0 | 1 | 1 |
| falcon-h2 | 2 | 0 | 1 | 1 |
| falcon-h2 | 3 | 0 | 1 | 1 |
| async-host | 1 | 0 | 1 | 1 |
| async-host | 2 | 0 | 1 | 1 |
| async-host | 3 | 0 | 1 | 1 |

Order by round: 1: falcon-h1-rack, go:h2-plain-pooled, falcon-h1, go:h1-plain-pooled, falcon-h2, async-host; 2: go:h1-plain-pooled, async-host, go:h2-plain-pooled, falcon-h2, falcon-h1-rack, falcon-h1; 3: go:h2-plain-pooled, go:h1-plain-pooled, falcon-h1-rack, async-host, falcon-h1, falcon-h2

#### host-connect-1m-c8 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | Host CPU per 1,000 calls | Driver CPU per 1,000 calls | Host allocations per call | Host peak sampled RSS | Host VmHWM | Host checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| falcon-h2 | 3/3 | 2384 [2288-2432] (n=3) | 238/s [229-243] (n=3) | 33816.6 us [33292.3-34865.2] (n=3) | 40108.0 us [39059.5-42205.2] (n=3) | 46137.3 us [45613.1-50593.8] (n=3) | - | 57327.7 us [53475.6-64283.1] (n=3) | 4.1936 s [4.1063-4.3764] (n=3) | 2.1348 s [2.1163-2.2005] (n=3) | 1607.5 [1607.1-1607.9] (n=3) | 227396 kB [221224-269256] (n=3) | 239820 kB [234376-287588] (n=3) (window) | 20271 ns [20019-21441] (n=3) per call |
| falcon-h1 | 3/3 | 3507 [3497-3511] (n=3) | 351/s [350-351] (n=3) | 21889.0 us [21758.0-21889.0] (n=3) | 27131.9 us [26869.8-27656.2] (n=3) | 38010.9 us [36438.0-38273.0] (n=3) | - | 46884.6 us [43544.1-48101.7] (n=3) | 2.8513 s [2.8501-2.8579] (n=3) | 1.2893 s [1.2623-1.2969] (n=3) | 786.8 [786.6-786.9] (n=3) | 337364 kB [292216-346380] (n=3) | 340208 kB [292060-346240] (n=3) (window) | 19980 ns [19888-21433] (n=3) per call |
| falcon-h1-rack | 3/3 | 2919 [2540-3106] (n=3) | 292/s [254-311] (n=3) | 26083.3 us [24772.6-30670.8] (n=3) | 33030.1 us [29491.2-40632.3] (n=3) | 43515.9 us [38797.3-58982.4] (n=3) | - | 50980.3 us [44577.7-99116.0] (n=3) | 3.4285 s [3.2233-3.9445] (n=3) | 1.2978 s [1.2018-1.3743] (n=3) | 791.0 [790.7-792.4] (n=3) | 533308 kB [373712-1519244] (n=3) | 533076 kB [373428-1739556] (n=3) (window) | 21217 ns [20472-22225] (n=3) per call |
| async-host | 3/3 | 2484 [2417-2520] (n=3) | 248/s [242-252] (n=3) | 32505.9 us [31981.6-32899.1] (n=3) | 38273.0 us [37748.7-39059.5] (n=3) | 43778.0 us [43253.8-45350.9] (n=3) | - | 58607.7 us [50937.8-186400.5] (n=3) | 4.0204 s [3.9727-4.0762] (n=3) | 2.1034 s [2.0841-2.1064] (n=3) | 1592.6 [1591.7-1593.6] (n=3) | 219300 kB [217964-219940] (n=3) | 237248 kB [236172-246456] (n=3) (window) | 20816 ns [20077-21607] (n=3) per call |

Note: throughput and latency are the Go driver's; a host request counts as served at handler completion with the response message built, before the host encodes and writes it.

Concurrency observed (maximum per-second sample):

| Entry | Round | Host handlers in flight | Driver outstanding calls | Driver open connections |
| --- | --- | --- | --- | --- |
| falcon-h2 | 1 | 0 | 8 | 1 |
| falcon-h2 | 2 | 0 | 8 | 1 |
| falcon-h2 | 3 | 1 | 8 | 1 |
| falcon-h1 | 1 | 1 | 8 | 8 |
| falcon-h1 | 2 | 1 | 8 | 8 |
| falcon-h1 | 3 | 1 | 8 | 8 |
| falcon-h1-rack | 1 | 1 | 8 | 8 |
| falcon-h1-rack | 2 | 0 | 8 | 8 |
| falcon-h1-rack | 3 | 1 | 8 | 8 |
| async-host | 1 | 1 | 8 | 1 |
| async-host | 2 | 0 | 8 | 1 |
| async-host | 3 | 1 | 8 | 1 |

Order by round: 1: falcon-h2, falcon-h1, go:h2-plain-pooled, falcon-h1-rack, async-host, go:h1-plain-pooled; 2: go:h1-plain-pooled, falcon-h1-rack, falcon-h2, go:h2-plain-pooled, falcon-h1, async-host; 3: go:h2-plain-pooled, async-host, falcon-h1-rack, falcon-h1, go:h1-plain-pooled, falcon-h2

#### host-grpc-16b-c1 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | Host CPU per 1,000 calls | Driver CPU per 1,000 calls | Host allocations per call | Host peak sampled RSS | Host VmHWM | Host checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| falcon-h2 | 3/3 | 9525 [9461-9598] (n=3) | 952/s [946-960] (n=3) | 995.3 us [991.2-1007.6] (n=3) | 1220.6 us [1196.0-1220.6] (n=3) | 1687.6 us [1679.4-1695.7] (n=3) | - | 4250.1 us [3491.6-4715.3] (n=3) | 1.0090 s [1.0029-1.0172] (n=3) | 0.3362 s [0.3353-0.3409] (n=3) | 960.7 [960.6-960.7] (n=3) | 52512 kB [52396-52552] (n=3) | 52612 kB [52504-52664] (n=3) (window) | 1310 ns [1281-1421] (n=3) per call |
| async-host | 3/3 | 9765 [9763-9766] (n=3) | 976/s [976-977] (n=3) | 974.8 us [970.8-974.8] (n=3) | 1171.5 us [1171.5-1179.6] (n=3) | 1671.2 us [1613.8-1687.6] (n=3) | - | 4030.9 us [3610.7-5219.5] (n=3) | 0.9805 s [0.9798-0.9819] (n=3) | 0.3356 s [0.3337-0.3409] (n=3) | 944.7 [944.6-944.8] (n=3) | 47480 kB [47448-47564] (n=3) | 47564 kB [47560-47680] (n=3) (window) | 994 ns [959-2165] (n=3) per call |

Note: throughput and latency are the Go driver's; a host request counts as served at handler completion with the response message built, before the host encodes and writes it.

Concurrency observed (maximum per-second sample):

| Entry | Round | Host handlers in flight | Driver outstanding calls | Driver open connections |
| --- | --- | --- | --- | --- |
| falcon-h2 | 1 | 0 | 1 | 1 |
| falcon-h2 | 2 | 0 | 1 | 1 |
| falcon-h2 | 3 | 0 | 1 | 1 |
| async-host | 1 | 0 | 1 | 1 |
| async-host | 2 | 0 | 1 | 1 |
| async-host | 3 | 0 | 1 | 1 |

Order by round: 1: go:h2-plain-pooled, falcon-h2, async-host; 2: async-host, go:h2-plain-pooled, falcon-h2; 3: falcon-h2, async-host, go:h2-plain-pooled

#### host-grpc-16b-c8 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | Host CPU per 1,000 calls | Driver CPU per 1,000 calls | Host allocations per call | Host peak sampled RSS | Host VmHWM | Host checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| falcon-h2 | 3/3 | 13298 [12633-13445] (n=3) | 1330/s [1263-1344] (n=3) | 5898.2 us [5865.5-6258.7] (n=3) | 6815.7 us [6717.4-7176.2] (n=3) | 7995.4 us [7831.6-8224.8] (n=3) | 10682.4 us [9175.0-11468.8] (n=3) | 12028.8 us [10171.0-13446.8] (n=3) | 0.7506 s [0.7434-0.7921] (n=3) | 0.2306 s [0.2284-0.2336] (n=3) | 927.0 [926.9-927.0] (n=3) | 53416 kB [53396-53516] (n=3) | 53508 kB [53472-53612] (n=3) (window) | 1250 ns [1233-1416] (n=3) per call |
| async-host | 3/3 | 13229 [13094-13453] (n=3) | 1323/s [1309-1345] (n=3) | 5931.0 us [5832.7-5996.5] (n=3) | 6815.7 us [6684.7-6881.3] (n=3) | 7962.6 us [7667.7-8192.0] (n=3) | 9895.9 us [9568.3-12648.4] (n=3) | 14750.5 us [12557.5-16556.0] (n=3) | 0.7562 s [0.7431-0.7632] (n=3) | 0.2306 s [0.2293-0.2331] (n=3) | 914.6 [914.6-914.6] (n=3) | 48580 kB [48380-48712] (n=3) | 48744 kB [48412-48796] (n=3) (window) | 959 ns [957-976] (n=3) per call |

Note: throughput and latency are the Go driver's; a host request counts as served at handler completion with the response message built, before the host encodes and writes it.

Concurrency observed (maximum per-second sample):

| Entry | Round | Host handlers in flight | Driver outstanding calls | Driver open connections |
| --- | --- | --- | --- | --- |
| falcon-h2 | 1 | 0 | 8 | 1 |
| falcon-h2 | 2 | 0 | 8 | 1 |
| falcon-h2 | 3 | 0 | 8 | 1 |
| async-host | 1 | 0 | 8 | 1 |
| async-host | 2 | 0 | 8 | 1 |
| async-host | 3 | 1 | 8 | 1 |

Order by round: 1: go:h2-plain-pooled, falcon-h2, async-host; 2: async-host, go:h2-plain-pooled, falcon-h2; 3: falcon-h2, async-host, go:h2-plain-pooled

#### host-grpc-16b-c64 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | Host CPU per 1,000 calls | Driver CPU per 1,000 calls | Host allocations per call | Host peak sampled RSS | Host VmHWM | Host checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| falcon-h2 | 3/3 | 12107 [11908-12185] (n=3) | 1211/s [1191-1218] (n=3) | 52428.8 us [52166.7-53215.2] (n=3) | 55574.5 us [54263.8-56623.1] (n=3) | 59244.5 us [58720.3-61079.6] (n=3) | 61603.8 us [60817.4-62128.1] (n=3) | 61939.7 us [61075.4-62346.5] (n=3) | 0.8252 s [0.8201-0.8389] (n=3) | 0.2063 s [0.2027-0.2071] (n=3) | 927.9 [927.9-928.0] (n=3) | 53552 kB [53268-53684] (n=3) | 53700 kB [53344-53764] (n=3) (window) | 1245 ns [1011-1284] (n=3) per call |
| async-host | 3/3 | 12293 [12008-12476] (n=3) | 1229/s [1201-1248] (n=3) | 51642.4 us [50331.6-52690.9] (n=3) | 55050.2 us [55050.2-57147.4] (n=3) | 59768.8 us [57147.4-62128.1] (n=3) | 62390.3 us [58196.0-63701.0] (n=3) | 62397.5 us [58367.0-63974.0] (n=3) | 0.8130 s [0.8012-0.8328] (n=3) | 0.2057 s [0.2046-0.2089] (n=3) | 915.9 [915.9-916.0] (n=3) | 50872 kB [50776-50916] (n=3) | 50964 kB [50876-51072] (n=3) (window) | 968 ns [962-977] (n=3) per call |

Note: throughput and latency are the Go driver's; a host request counts as served at handler completion with the response message built, before the host encodes and writes it.

Concurrency observed (maximum per-second sample):

| Entry | Round | Host handlers in flight | Driver outstanding calls | Driver open connections |
| --- | --- | --- | --- | --- |
| falcon-h2 | 1 | 0 | 64 | 1 |
| falcon-h2 | 2 | 0 | 64 | 1 |
| falcon-h2 | 3 | 0 | 64 | 1 |
| async-host | 1 | 0 | 64 | 1 |
| async-host | 2 | 0 | 64 | 1 |
| async-host | 3 | 0 | 64 | 1 |

Order by round: 1: go:h2-plain-pooled, falcon-h2, async-host; 2: falcon-h2, async-host, go:h2-plain-pooled; 3: async-host, go:h2-plain-pooled, falcon-h2

#### host-grpc-1k-c1 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | Host CPU per 1,000 calls | Driver CPU per 1,000 calls | Host allocations per call | Host peak sampled RSS | Host VmHWM | Host checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| falcon-h2+tls | 3/3 | 8882 [8837-8922] (n=3) | 888/s [884-892] (n=3) | 1073.2 us [1065.0-1081.3] (n=3) | 1294.3 us [1278.0-1302.5] (n=3) | 1802.2 us [1777.7-1810.4] (n=3) | - | 3875.9 us [3451.1-8547.8] (n=3) | 1.0982 s [1.0975-1.1110] (n=3) | 0.3467 s [0.3458-0.3505] (n=3) | 980.6 [980.5-980.7] (n=3) | 55696 kB [55092-55700] (n=3) | 55700 kB [55328-55744] (n=3) (window) | 1498 ns [1491-1519] (n=3) per call |
| async-host+tls | 3/3 | 9085 [9004-9161] (n=3) | 908/s [900-916] (n=3) | 1036.3 us [1032.2-1056.8] (n=3) | 1253.4 us [1253.4-1269.8] (n=3) | 1843.2 us [1777.7-1843.2] (n=3) | - | 4140.7 us [3800.1-15959.4] (n=3) | 1.0655 s [1.0644-1.0873] (n=3) | 0.3480 s [0.3435-0.3497] (n=3) | 964.6 [964.6-964.6] (n=3) | 48864 kB [48836-49200] (n=3) | 48800 kB [48588-49396] (n=3) (window) | 1065 ns [1033-1074] (n=3) per call |
| falcon-h2 | 3/3 | 9502 [9481-9543] (n=3) | 950/s [948-954] (n=3) | 995.3 us [991.2-999.4] (n=3) | 1220.6 us [1212.4-1237.0] (n=3) | 1753.1 us [1720.3-1794.0] (n=3) | - | 5466.9 us [3957.8-6375.7] (n=3) | 1.0267 s [1.0225-1.0273] (n=3) | 0.3381 s [0.3368-0.3384] (n=3) | 962.2 [962.1-962.2] (n=3) | 54936 kB [53800-55036] (n=3) | 54936 kB [53808-55152] (n=3) (window) | 1286 ns [1276-1460] (n=3) per call |
| async-host | 3/3 | 9849 [9642-9851] (n=3) | 985/s [964-985] (n=3) | 958.5 us [958.5-983.0] (n=3) | 1171.5 us [1163.3-1187.8] (n=3) | 1695.7 us [1638.4-1720.3] (n=3) | - | 5103.3 us [3378.6-9655.7] (n=3) | 0.9864 s [0.9853-1.0075] (n=3) | 0.3355 s [0.3346-0.3362] (n=3) | 946.2 [946.1-946.3] (n=3) | 48964 kB [48832-49840] (n=3) | 49124 kB [48896-49840] (n=3) (window) | 1027 ns [1009-1047] (n=3) per call |

Note: throughput and latency are the Go driver's; a host request counts as served at handler completion with the response message built, before the host encodes and writes it.

Concurrency observed (maximum per-second sample):

| Entry | Round | Host handlers in flight | Driver outstanding calls | Driver open connections |
| --- | --- | --- | --- | --- |
| falcon-h2+tls | 1 | 0 | 1 | 1 |
| falcon-h2+tls | 2 | 0 | 1 | 1 |
| falcon-h2+tls | 3 | 0 | 1 | 1 |
| async-host+tls | 1 | 0 | 1 | 1 |
| async-host+tls | 2 | 0 | 1 | 1 |
| async-host+tls | 3 | 0 | 1 | 1 |
| falcon-h2 | 1 | 0 | 1 | 1 |
| falcon-h2 | 2 | 0 | 1 | 1 |
| falcon-h2 | 3 | 0 | 1 | 1 |
| async-host | 1 | 0 | 1 | 1 |
| async-host | 2 | 0 | 1 | 1 |
| async-host | 3 | 0 | 1 | 1 |

Order by round: 1: falcon-h2+tls, go:h2-plain-pooled, async-host+tls, falcon-h2, go:h2-tls-pooled, async-host; 2: async-host, async-host+tls, go:h2-plain-pooled, go:h2-tls-pooled, falcon-h2, falcon-h2+tls; 3: falcon-h2, falcon-h2+tls, async-host, go:h2-plain-pooled, async-host+tls, go:h2-tls-pooled

#### host-grpc-1k-c8 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | Host CPU per 1,000 calls | Driver CPU per 1,000 calls | Host allocations per call | Host peak sampled RSS | Host VmHWM | Host checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| falcon-h2 | 3/3 | 12320 [12256-12381] (n=3) | 1232/s [1226-1238] (n=3) | 6357.0 us [6357.0-6389.8] (n=3) | 7438.3 us [7340.0-7438.3] (n=3) | 8781.8 us [8585.2-8781.8] (n=3) | 10354.7 us [10158.1-11075.6] (n=3) | 11690.5 us [11630.9-13079.0] (n=3) | 0.8116 s [0.8081-0.8163] (n=3) | 0.2396 s [0.2380-0.2420] (n=3) | 928.9 [928.8-929.0] (n=3) | 53688 kB [53572-53848] (n=3) | 53688 kB [53580-53848] (n=3) (window) | 1434 ns [1251-1466] (n=3) per call |
| async-host | 3/3 | 12742 [12741-13208] (n=3) | 1274/s [1274-1321] (n=3) | 6160.4 us [5931.0-6160.4] (n=3) | 7077.9 us [6783.0-7143.4] (n=3) | 8093.7 us [7864.3-8257.5] (n=3) | 9633.8 us [9306.1-11272.2] (n=3) | 12051.5 us [10656.7-15028.7] (n=3) | 0.7846 s [0.7569-0.7854] (n=3) | 0.2360 s [0.2353-0.2378] (n=3) | 916.6 [916.5-916.7] (n=3) | 48560 kB [48348-48588] (n=3) | 48352 kB [48196-48628] (n=3) (window) | 1076 ns [992-1534] (n=3) per call |
| falcon-h2+tls | 3/3 | 11596 [11438-11643] (n=3) | 1160/s [1144-1164] (n=3) | 6783.0 us [6750.2-6881.3] (n=3) | 7798.8 us [7733.2-7897.1] (n=3) | 9240.6 us [9109.5-9240.6] (n=3) | 10944.5 us [10747.9-12255.2] (n=3) | 11930.0 us [11592.3-13711.2] (n=3) | 0.8626 s [0.8591-0.8737] (n=3) | 0.2468 s [0.2459-0.2470] (n=3) | 938.5 [938.4-938.7] (n=3) | 56716 kB [56656-57288] (n=3) | 56852 kB [56840-57480] (n=3) (window) | 1398 ns [1283-1575] (n=3) per call |
| async-host+tls | 3/3 | 12046 [11890-12405] (n=3) | 1205/s [1189-1240] (n=3) | 6520.8 us [6291.5-6586.4] (n=3) | 7471.1 us [7209.0-7733.2] (n=3) | 9175.0 us [8355.8-9371.6] (n=3) | 12779.5 us [12058.6-13369.3] (n=3) | 14881.0 us [13975.1-15742.8] (n=3) | 0.8289 s [0.8049-0.8408] (n=3) | 0.2457 s [0.2430-0.2501] (n=3) | 926.0 [926.0-926.3] (n=3) | 50948 kB [50916-51356] (n=3) | 51016 kB [50920-51364] (n=3) (window) | 1122 ns [1069-1276] (n=3) per call |

Note: throughput and latency are the Go driver's; a host request counts as served at handler completion with the response message built, before the host encodes and writes it.

Concurrency observed (maximum per-second sample):

| Entry | Round | Host handlers in flight | Driver outstanding calls | Driver open connections |
| --- | --- | --- | --- | --- |
| falcon-h2 | 1 | 0 | 8 | 1 |
| falcon-h2 | 2 | 0 | 8 | 1 |
| falcon-h2 | 3 | 0 | 8 | 1 |
| async-host | 1 | 0 | 8 | 1 |
| async-host | 2 | 0 | 8 | 1 |
| async-host | 3 | 0 | 8 | 1 |
| falcon-h2+tls | 1 | 1 | 8 | 1 |
| falcon-h2+tls | 2 | 0 | 8 | 1 |
| falcon-h2+tls | 3 | 0 | 8 | 1 |
| async-host+tls | 1 | 0 | 8 | 1 |
| async-host+tls | 2 | 1 | 8 | 1 |
| async-host+tls | 3 | 0 | 8 | 1 |

Order by round: 1: falcon-h2, async-host, go:h2-plain-pooled, go:h2-tls-pooled, falcon-h2+tls, async-host+tls; 2: async-host, go:h2-tls-pooled, falcon-h2, falcon-h2+tls, async-host+tls, go:h2-plain-pooled; 3: falcon-h2+tls, async-host+tls, go:h2-tls-pooled, go:h2-plain-pooled, falcon-h2, async-host

#### host-grpc-1k-c64 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | Host CPU per 1,000 calls | Driver CPU per 1,000 calls | Host allocations per call | Host peak sampled RSS | Host VmHWM | Host checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| falcon-h2+tls | 3/3 | 11212 [10941-11254] (n=3) | 1121/s [1094-1125] (n=3) | 56623.1 us [56098.8-58196.0] (n=3) | 60031.0 us [59506.7-61603.8] (n=3) | 64749.6 us [64225.3-65273.9] (n=3) | 69730.3 us [68681.7-69730.3] (n=3) | 69751.2 us [69387.8-70301.0] (n=3) | 0.8914 s [0.8874-0.9132] (n=3) | 0.2208 s [0.2182-0.2235] (n=3) | 940.8 [940.8-940.9] (n=3) | 57856 kB [57760-58204] (n=3) | 57976 kB [57760-58216] (n=3) (window) | 1329 ns [1266-1420] (n=3) per call |
| falcon-h2 | 3/3 | 11575 [11506-11702] (n=3) | 1158/s [1151-1170] (n=3) | 54526.0 us [54001.7-55050.2] (n=3) | 58982.4 us [58196.0-59244.5] (n=3) | 63701.0 us [62652.4-65273.9] (n=3) | 67633.2 us [67471.1-77070.3] (n=3) | 67653.1 us [67471.1-82066.8] (n=3) | 0.8635 s [0.8543-0.8685] (n=3) | 0.2113 s [0.2111-0.2149] (n=3) | 929.9 [929.9-929.9] (n=3) | 53800 kB [53772-54080] (n=3) | 54048 kB [53948-54152] (n=3) (window) | 1336 ns [1228-1581] (n=3) per call |
| async-host+tls | 3/3 | 11246 [11087-11791] (n=3) | 1125/s [1109-1179] (n=3) | 56098.8 us [53739.5-57409.5] (n=3) | 60293.1 us [57409.5-61341.7] (n=3) | 65011.7 us [62652.4-66584.6] (n=3) | 67633.2 us [66060.3-73400.3] (n=3) | 68057.7 us [66591.6-73950.9] (n=3) | 0.8881 s [0.8472-0.9018] (n=3) | 0.2229 s [0.2192-0.2235] (n=3) | 928.8 [928.8-928.9] (n=3) | 55524 kB [54248-55580] (n=3) | 55524 kB [54252-55648] (n=3) (window) | 1281 ns [1195-1290] (n=3) per call |
| async-host | 3/3 | 12125 [11914-12240] (n=3) | 1212/s [1191-1224] (n=3) | 52166.7 us [51642.4-53215.2] (n=3) | 56361.0 us [55574.5-57409.5] (n=3) | 61341.7 us [58982.4-62128.1] (n=3) | 65011.7 us [60293.1-73400.3] (n=3) | 65410.9 us [61857.2-73882.6] (n=3) | 0.8241 s [0.8158-0.8387] (n=3) | 0.2108 s [0.2097-0.2131] (n=3) | 918.0 [917.9-918.0] (n=3) | 50852 kB [50560-51188] (n=3) | 50864 kB [50796-51196] (n=3) (window) | 992 ns [976-1001] (n=3) per call |

Note: throughput and latency are the Go driver's; a host request counts as served at handler completion with the response message built, before the host encodes and writes it.

Concurrency observed (maximum per-second sample):

| Entry | Round | Host handlers in flight | Driver outstanding calls | Driver open connections |
| --- | --- | --- | --- | --- |
| falcon-h2+tls | 1 | 0 | 64 | 1 |
| falcon-h2+tls | 2 | 0 | 64 | 1 |
| falcon-h2+tls | 3 | 0 | 64 | 1 |
| falcon-h2 | 1 | 0 | 64 | 1 |
| falcon-h2 | 2 | 0 | 64 | 1 |
| falcon-h2 | 3 | 0 | 64 | 1 |
| async-host+tls | 1 | 0 | 64 | 1 |
| async-host+tls | 2 | 0 | 64 | 1 |
| async-host+tls | 3 | 0 | 64 | 1 |
| async-host | 1 | 1 | 64 | 1 |
| async-host | 2 | 0 | 64 | 1 |
| async-host | 3 | 0 | 64 | 1 |

Order by round: 1: falcon-h2+tls, falcon-h2, go:h2-plain-pooled, async-host+tls, async-host, go:h2-tls-pooled; 2: async-host+tls, go:h2-plain-pooled, falcon-h2+tls, async-host, go:h2-tls-pooled, falcon-h2; 3: go:h2-tls-pooled, async-host+tls, async-host, falcon-h2, go:h2-plain-pooled, falcon-h2+tls

#### host-grpc-64k-c1 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | Host CPU per 1,000 calls | Driver CPU per 1,000 calls | Host allocations per call | Host peak sampled RSS | Host VmHWM | Host checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| async-host | 3/3 | 5329 [5239-5349] (n=3) | 533/s [524-535] (n=3) | 1810.4 us [1794.0-1835.0] (n=3) | 2211.8 us [2211.8-2244.6] (n=3) | 2818.0 us [2801.7-2883.6] (n=3) | - | 5490.1 us [4547.0-5887.2] (n=3) | 1.8123 s [1.8066-1.8421] (n=3) | 0.6719 s [0.6684-0.6734] (n=3) | 1357.1 [1357.0-1357.1] (n=3) | 74736 kB [74556-75372] (n=3) | 75392 kB [74556-75484] (n=3) (window) | 2074 ns [2047-2085] (n=3) per call |
| falcon-h2 | 3/3 | 5233 [5222-5283] (n=3) | 523/s [522-528] (n=3) | 1826.8 us [1802.2-1835.0] (n=3) | 2228.2 us [2211.8-2261.0] (n=3) | 2867.2 us [2850.8-2916.4] (n=3) | - | 5373.3 us [5115.1-5937.0] (n=3) | 1.8501 s [1.8244-1.8510] (n=3) | 0.6726 s [0.6703-0.6738] (n=3) | 1372.8 [1372.8-1373.0] (n=3) | 108136 kB [107152-108184] (n=3) | 108412 kB [107980-108540] (n=3) (window) | 2483 ns [2314-2546] (n=3) per call |

Note: throughput and latency are the Go driver's; a host request counts as served at handler completion with the response message built, before the host encodes and writes it.

Concurrency observed (maximum per-second sample):

| Entry | Round | Host handlers in flight | Driver outstanding calls | Driver open connections |
| --- | --- | --- | --- | --- |
| async-host | 1 | 0 | 1 | 1 |
| async-host | 2 | 0 | 1 | 1 |
| async-host | 3 | 0 | 1 | 1 |
| falcon-h2 | 1 | 0 | 1 | 1 |
| falcon-h2 | 2 | 0 | 1 | 1 |
| falcon-h2 | 3 | 0 | 1 | 1 |

Order by round: 1: async-host, go:h2-plain-pooled, falcon-h2; 2: go:h2-plain-pooled, falcon-h2, async-host; 3: falcon-h2, async-host, go:h2-plain-pooled

#### host-grpc-64k-c8 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | Host CPU per 1,000 calls | Driver CPU per 1,000 calls | Host allocations per call | Host peak sampled RSS | Host VmHWM | Host checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| falcon-h2 | 3/3 | 6213 [6163-6413] (n=3) | 621/s [616-641] (n=3) | 12779.5 us [12386.3-12845.1] (n=3) | 14155.8 us [13893.6-14417.9] (n=3) | 16121.9 us [15728.6-16449.5] (n=3) | - | 20519.3 us [17917.3-21613.2] (n=3) | 1.6102 s [1.5601-1.6226] (n=3) | 0.5651 s [0.5511-0.5842] (n=3) | 1341.6 [1330.4-1344.5] (n=3) | 109716 kB [106540-110152] (n=3) | 109492 kB [107180-111136] (n=3) (window) | 2315 ns [2289-2341] (n=3) per call |
| async-host | 3/3 | 6315 [6304-6548] (n=3) | 632/s [630-655] (n=3) | 12451.8 us [12124.2-12517.4] (n=3) | 13828.1 us [13303.8-14024.7] (n=3) | 16252.9 us [15138.8-16908.3] (n=3) | - | 24173.4 us [22065.4-25453.4] (n=3) | 1.5834 s [1.5281-1.5873] (n=3) | 0.5816 s [0.5571-0.5836] (n=3) | 1332.3 [1329.9-1332.8] (n=3) | 74392 kB [73440-74760] (n=3) | 74508 kB [73408-74588] (n=3) (window) | 2056 ns [2052-2234] (n=3) per call |

Note: throughput and latency are the Go driver's; a host request counts as served at handler completion with the response message built, before the host encodes and writes it.

Concurrency observed (maximum per-second sample):

| Entry | Round | Host handlers in flight | Driver outstanding calls | Driver open connections |
| --- | --- | --- | --- | --- |
| falcon-h2 | 1 | 1 | 8 | 1 |
| falcon-h2 | 2 | 0 | 8 | 1 |
| falcon-h2 | 3 | 0 | 8 | 1 |
| async-host | 1 | 0 | 8 | 1 |
| async-host | 2 | 1 | 8 | 1 |
| async-host | 3 | 0 | 8 | 1 |

Order by round: 1: falcon-h2, async-host, go:h2-plain-pooled; 2: go:h2-plain-pooled, falcon-h2, async-host; 3: async-host, go:h2-plain-pooled, falcon-h2

#### host-grpc-64k-c64 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | Host CPU per 1,000 calls | Driver CPU per 1,000 calls | Host allocations per call | Host peak sampled RSS | Host VmHWM | Host checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| falcon-h2 | 3/3 | 6203 [6143-6279] (n=3) | 620/s [614-628] (n=3) | 102236.2 us [100139.0-104333.3] (n=3) | 110624.8 us [110624.8-111149.1] (n=3) | 118489.1 us [115867.6-136314.9] (n=3) | - | 124253.2 us [118435.4-199793.4] (n=3) | 1.6064 s [1.5919-1.6270] (n=3) | 0.3937 s [0.3867-0.3969] (n=3) | 1336.5 [1328.9-1336.5] (n=3) | 112164 kB [111516-112216] (n=3) | 112056 kB [112000-112268] (n=3) (window) | 2394 ns [2359-2457] (n=3) per call |
| async-host | 3/3 | 6297 [6068-6303] (n=3) | 630/s [607-630] (n=3) | 101187.6 us [100139.0-104333.3] (n=3) | 111149.1 us [106954.8-112197.6] (n=3) | 116916.2 us [113246.2-119537.7] (n=3) | - | 122016.3 us [115325.8-125680.6] (n=3) | 1.5889 s [1.5860-1.6473] (n=3) | 0.3927 s [0.3861-0.3977] (n=3) | 1324.5 [1324.4-1324.7] (n=3) | 110720 kB [107096-110748] (n=3) | 110408 kB [106784-110496] (n=3) (window) | 2090 ns [2024-2137] (n=3) per call |

Note: throughput and latency are the Go driver's; a host request counts as served at handler completion with the response message built, before the host encodes and writes it.

Concurrency observed (maximum per-second sample):

| Entry | Round | Host handlers in flight | Driver outstanding calls | Driver open connections |
| --- | --- | --- | --- | --- |
| falcon-h2 | 1 | 0 | 64 | 1 |
| falcon-h2 | 2 | 0 | 64 | 1 |
| falcon-h2 | 3 | 1 | 64 | 1 |
| async-host | 1 | 0 | 64 | 1 |
| async-host | 2 | 0 | 64 | 1 |
| async-host | 3 | 0 | 64 | 1 |

Order by round: 1: falcon-h2, async-host, go:h2-plain-pooled; 2: async-host, go:h2-plain-pooled, falcon-h2; 3: go:h2-plain-pooled, falcon-h2, async-host

#### host-grpc-1m-c1 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | Host CPU per 1,000 calls | Driver CPU per 1,000 calls | Host allocations per call | Host peak sampled RSS | Host VmHWM | Host checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| async-host | 3/3 | 728 [714-730] (n=3) | 73/s [71-73] (n=3) | 13566.0 us [13500.4-13828.1] (n=3) | 15335.4 us [15073.3-15532.0] (n=3) | - | - | 22106.0 us [21513.6-23045.0] (n=3) | 13.2724 s [13.2518-13.5739] (n=3) | 5.4844 s [5.4805-5.4923] (n=3) | 7569.1 [7567.5-7570.8] (n=3) | 129316 kB [126148-131184] (n=3) | 129320 kB [126148-130884] (n=3) (window) | 19536 ns [19487-20970] (n=3) per call |
| falcon-h2 | 3/3 | 739 [713-749] (n=3) | 74/s [71-75] (n=3) | 13434.9 us [13172.7-13828.1] (n=3) | 14876.7 us [14680.1-15532.0] (n=3) | - | - | 22739.4 us [22219.1-22955.4] (n=3) | 13.1113 s [12.9312-13.5311] (n=3) | 5.4827 s [5.4278-5.5312] (n=3) | 7585.9 [7585.4-7587.2] (n=3) | 150384 kB [142864-153880] (n=3) | 152588 kB [150384-153744] (n=3) (window) | 20466 ns [19966-22348] (n=3) per call |

Note: throughput and latency are the Go driver's; a host request counts as served at handler completion with the response message built, before the host encodes and writes it.

Concurrency observed (maximum per-second sample):

| Entry | Round | Host handlers in flight | Driver outstanding calls | Driver open connections |
| --- | --- | --- | --- | --- |
| async-host | 1 | 0 | 1 | 1 |
| async-host | 2 | 0 | 1 | 1 |
| async-host | 3 | 0 | 1 | 1 |
| falcon-h2 | 1 | 0 | 1 | 1 |
| falcon-h2 | 2 | 0 | 1 | 1 |
| falcon-h2 | 3 | 0 | 1 | 1 |

Order by round: 1: async-host, falcon-h2, go:h2-plain-pooled; 2: go:h2-plain-pooled, async-host, falcon-h2; 3: falcon-h2, go:h2-plain-pooled, async-host

#### host-grpc-1m-c8 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | Host CPU per 1,000 calls | Driver CPU per 1,000 calls | Host allocations per call | Host peak sampled RSS | Host VmHWM | Host checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| async-host | 3/3 | 816 [810-841] (n=3) | 82/s [81-84] (n=3) | 96993.3 us [94371.8-97517.6] (n=3) | 103809.0 us [100663.3-105906.2] (n=3) | - | - | 111548.5 us [108116.0-112439.6] (n=3) | 12.2604 s [11.8561-12.3726] (n=3) | 4.9058 s [4.8511-4.9068] (n=3) | 7521.4 [7492.6-7521.6] (n=3) | 208108 kB [206376-211332] (n=3) | 208108 kB [207596-211332] (n=3) (window) | 19616 ns [19473-20829] (n=3) per call |
| falcon-h2 | 3/3 | 818 [816-820] (n=3) | 82/s [82-82] (n=3) | 97517.6 us [96993.3-97517.6] (n=3) | 104333.3 us [103284.7-104333.3] (n=3) | - | - | 117584.2 us [116478.6-127431.6] (n=3) | 12.2598 s [12.2473-12.3119] (n=3) | 4.9254 s [4.9032-4.9515] (n=3) | 7534.8 [7532.0-7550.4] (n=3) | 213412 kB [209900-214692] (n=3) | 214760 kB [211240-217352] (n=3) (window) | 20937 ns [20106-21487] (n=3) per call |

Note: throughput and latency are the Go driver's; a host request counts as served at handler completion with the response message built, before the host encodes and writes it.

Concurrency observed (maximum per-second sample):

| Entry | Round | Host handlers in flight | Driver outstanding calls | Driver open connections |
| --- | --- | --- | --- | --- |
| async-host | 1 | 0 | 8 | 1 |
| async-host | 2 | 1 | 8 | 1 |
| async-host | 3 | 0 | 8 | 1 |
| falcon-h2 | 1 | 1 | 8 | 1 |
| falcon-h2 | 2 | 0 | 8 | 1 |
| falcon-h2 | 3 | 0 | 8 | 1 |

Order by round: 1: async-host, falcon-h2, go:h2-plain-pooled; 2: go:h2-plain-pooled, async-host, falcon-h2; 3: falcon-h2, go:h2-plain-pooled, async-host

#### host-fresh-connect-1k-c1 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | Host CPU per 1,000 calls | Driver CPU per 1,000 calls | Host allocations per call | Host peak sampled RSS | Host VmHWM | Host checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| falcon-h2 | 3/3 | 6675 [6584-6776] (n=3) | 668/s [658-678] (n=3) | 1384.4 us [1368.1-1400.8] (n=3) | 1728.5 us [1679.4-1761.3] (n=3) | 2293.8 us [2244.6-2392.1] (n=3) | - | 5917.8 us [5103.6-6341.6] (n=3) | 1.4878 s [1.4650-1.5029] (n=3) | 0.5667 s [0.5659-0.5721] (n=3) | 1624.0 [1624.0-1624.1] (n=3) | 54880 kB [54816-55164] (n=3) | 54980 kB [54956-55272] (n=3) (window) | 1282 ns [1275-1307] (n=3) per call |
| async-host+tls | 3/3 | 4636 [4626-4668] (n=3) | 464/s [463-467] (n=3) | 2015.2 us [2007.0-2015.2] (n=3) | 2506.8 us [2474.0-2506.8] (n=3) | 3162.1 us [3113.0-3358.7] (n=3) | - | 7723.8 us [6037.2-7980.9] (n=3) | 2.0669 s [2.0514-2.0703] (n=3) | 1.1454 s [1.1429-1.1525] (n=3) | 1602.4 [1602.4-1602.5] (n=3) | 50688 kB [50436-50792] (n=3) | 50780 kB [50436-50836] (n=3) (window) | 1133 ns [1067-1277] (n=3) per call |
| falcon-h1-rack+tls | 3/3 | 6196 [6189-6290] (n=3) | 620/s [619-629] (n=3) | 1499.1 us [1474.6-1507.3] (n=3) | 1851.4 us [1818.6-1859.6] (n=3) | 2539.5 us [2490.4-2555.9] (n=3) | - | 6248.9 us [6040.3-6519.3] (n=3) | 1.4192 s [1.3994-1.4234] (n=3) | 0.8591 s [0.8460-0.8599] (n=3) | 940.9 [940.9-941.4] (n=3) | 60476 kB [59512-60620] (n=3) | 60548 kB [59568-60744] (n=3) (window) | 1446 ns [1355-1464] (n=3) per call |
| falcon-h2+tls | 3/3 | 4547 [4451-4612] (n=3) | 455/s [445-461] (n=3) | 2072.6 us [2031.6-2113.5] (n=3) | 2523.1 us [2474.0-2621.4] (n=3) | 3260.4 us [3211.3-3326.0] (n=3) | - | 6160.9 us [5253.5-8882.3] (n=3) | 2.1468 s [2.1037-2.1923] (n=3) | 1.1464 s [1.1409-1.1670] (n=3) | 1646.2 [1646.2-1646.3] (n=3) | 58084 kB [57928-58112] (n=3) | 58124 kB [58072-58260] (n=3) (window) | 1359 ns [1347-1442] (n=3) per call |
| async-host | 3/3 | 6930 [6797-7014] (n=3) | 693/s [680-701] (n=3) | 1343.5 us [1318.9-1359.9] (n=3) | 1646.6 us [1613.8-1695.7] (n=3) | 2146.3 us [2129.9-2342.9] (n=3) | - | 4299.4 us [3926.9-5325.3] (n=3) | 1.4310 s [1.4145-1.4568] (n=3) | 0.5584 s [0.5508-0.5687] (n=3) | 1577.3 [1577.3-1577.3] (n=3) | 48432 kB [48408-48492] (n=3) | 48524 kB [48520-48572] (n=3) (window) | 996 ns [980-1140] (n=3) per call |
| falcon-h1+tls | 3/3 | 6568 [6562-6588] (n=3) | 657/s [656-659] (n=3) | 1409.0 us [1409.0-1417.2] (n=3) | 1720.3 us [1712.1-1728.5] (n=3) | 2359.3 us [2342.9-2392.1] (n=3) | - | 7551.9 us [5205.0-76011.3] (n=3) | 1.3200 s [1.3133-1.3241] (n=3) | 0.8541 s [0.8538-0.8595] (n=3) | 872.0 [872.0-872.0] (n=3) | 59556 kB [59192-59908] (n=3) | 59656 kB [59256-60132] (n=3) (window) | 1348 ns [1328-1502] (n=3) per call |
| falcon-h1 | 3/3 | 13101 [13035-13193] (n=3) | 1310/s [1304-1319] (n=3) | 684.0 us [679.9-688.1] (n=3) | 880.6 us [864.3-880.6] (n=3) | 1450.0 us [1425.4-1490.9] (n=3) | 1884.2 us [1843.2-1933.3] (n=3) | 3923.6 us [3776.9-4081.2] (n=3) | 0.7399 s [0.7336-0.7439] (n=3) | 0.2829 s [0.2826-0.2836] (n=3) | 866.5 [866.4-866.5] (n=3) | 55512 kB [55484-57100] (n=3) | 55616 kB [55572-57296] (n=3) (window) | 1348 ns [1240-1497] (n=3) per call |
| falcon-h1-rack | 3/3 | 11988 [11801-12245] (n=3) | 1199/s [1180-1224] (n=3) | 753.7 us [737.3-766.0] (n=3) | 962.6 us [929.8-970.8] (n=3) | 1507.3 us [1450.0-1564.7] (n=3) | 2310.1 us [2015.2-2654.2] (n=3) | 3635.4 us [3632.7-4650.6] (n=3) | 0.8286 s [0.8110-0.8400] (n=3) | 0.2816 s [0.2805-0.2849] (n=3) | 945.1 [944.9-945.3] (n=3) | 55888 kB [55724-56716] (n=3) | 56124 kB [55976-56896] (n=3) (window) | 1253 ns [1237-1276] (n=3) per call |

Note: throughput and latency are the Go driver's; a host request counts as served at handler completion with the response message built, before the host encodes and writes it.

Concurrency observed (maximum per-second sample):

| Entry | Round | Host handlers in flight | Driver outstanding calls | Driver open connections |
| --- | --- | --- | --- | --- |
| falcon-h2 | 1 | 0 | 1 | 1 |
| falcon-h2 | 2 | 0 | 1 | 1 |
| falcon-h2 | 3 | 0 | 1 | 1 |
| async-host+tls | 1 | 0 | 1 | 1 |
| async-host+tls | 2 | 0 | 1 | 1 |
| async-host+tls | 3 | 0 | 1 | 1 |
| falcon-h1-rack+tls | 1 | 0 | 1 | 1 |
| falcon-h1-rack+tls | 2 | 0 | 1 | 1 |
| falcon-h1-rack+tls | 3 | 0 | 1 | 1 |
| falcon-h2+tls | 1 | 0 | 1 | 1 |
| falcon-h2+tls | 2 | 0 | 1 | 1 |
| falcon-h2+tls | 3 | 0 | 1 | 1 |
| async-host | 1 | 0 | 1 | 1 |
| async-host | 2 | 0 | 1 | 1 |
| async-host | 3 | 0 | 1 | 1 |
| falcon-h1+tls | 1 | 0 | 1 | 1 |
| falcon-h1+tls | 2 | 0 | 1 | 1 |
| falcon-h1+tls | 3 | 0 | 1 | 1 |
| falcon-h1 | 1 | 0 | 1 | 1 |
| falcon-h1 | 2 | 0 | 1 | 1 |
| falcon-h1 | 3 | 0 | 1 | 1 |
| falcon-h1-rack | 1 | 0 | 1 | 1 |
| falcon-h1-rack | 2 | 0 | 1 | 1 |
| falcon-h1-rack | 3 | 0 | 1 | 1 |

Order by round: 1: falcon-h2, async-host+tls, go:h1-tls-per-call, falcon-h1-rack+tls, go:h2-tls-per-call, go:h2-plain-per-call, falcon-h2+tls, go:h1-plain-per-call, async-host, falcon-h1+tls, falcon-h1, falcon-h1-rack; 2: falcon-h1+tls, go:h1-plain-per-call, falcon-h2+tls, go:h2-tls-per-call, async-host, go:h1-tls-per-call, falcon-h1-rack, falcon-h2, falcon-h1, async-host+tls, falcon-h1-rack+tls, go:h2-plain-per-call; 3: async-host+tls, falcon-h2, falcon-h1-rack, async-host, falcon-h1, falcon-h2+tls, go:h2-plain-per-call, falcon-h1+tls, falcon-h1-rack+tls, go:h1-plain-per-call, go:h2-tls-per-call, go:h1-tls-per-call

#### host-fresh-connect-1k-c8 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | Host CPU per 1,000 calls | Driver CPU per 1,000 calls | Host allocations per call | Host peak sampled RSS | Host VmHWM | Host checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| falcon-h1+tls | 3/3 | 8539 [8458-8693] (n=3) | 854/s [846-869] (n=3) | 9175.0 us [9044.0-9240.6] (n=3) | 10420.2 us [10158.1-10485.8] (n=3) | 13041.7 us [12976.1-13107.2] (n=3) | - | 20055.4 us [19605.5-22074.6] (n=3) | 1.1715 s [1.1500-1.1830] (n=3) | 0.7941 s [0.7934-0.7953] (n=3) | 853.2 [853.1-853.2] (n=3) | 61064 kB [60816-61372] (n=3) | 61264 kB [61172-61732] (n=3) (window) | 1444 ns [1428-1594] (n=3) per call |
| falcon-h2+tls | 3/3 | 4778 [4659-4890] (n=3) | 478/s [466-489] (n=3) | 16515.1 us [16056.3-16908.3] (n=3) | 18612.2 us [18087.9-19005.4] (n=3) | 21364.7 us [21102.6-22151.2] (n=3) | - | 24942.9 us [24014.1-25294.6] (n=3) | 2.0935 s [2.0447-2.1458] (n=3) | 1.0562 s [1.0446-1.0645] (n=3) | 1652.0 [1651.8-1652.2] (n=3) | 62344 kB [61620-64020] (n=3) | 62388 kB [61712-64156] (n=3) (window) | 1422 ns [1339-1432] (n=3) per call |
| async-host+tls | 3/3 | 4999 [4914-5055] (n=3) | 500/s [491-506] (n=3) | 15728.6 us [15597.6-16056.3] (n=3) | 17563.6 us [17170.4-17563.6] (n=3) | 20578.3 us [20316.2-20709.4] (n=3) | - | 31690.7 us [26449.1-34321.8] (n=3) | 2.0007 s [1.9774-2.0343] (n=3) | 1.0447 s [1.0437-1.0454] (n=3) | 1609.8 [1609.6-1610.0] (n=3) | 53580 kB [53368-53660] (n=3) | 53740 kB [53548-53772] (n=3) (window) | 1146 ns [1143-1265] (n=3) per call |
| falcon-h1 | 3/3 | 14157 [14025-14315] (n=3) | 1416/s [1402-1432] (n=3) | 5472.3 us [5406.7-5505.0] (n=3) | 6389.8 us [6324.2-6488.1] (n=3) | 7929.9 us [7700.5-8159.2] (n=3) | 14811.1 us [13566.0-15663.1] (n=3) | 17773.6 us [16683.6-18276.5] (n=3) | 0.7076 s [0.6996-0.7145] (n=3) | 0.2702 s [0.2659-0.2718] (n=3) | 838.1 [838.1-838.1] (n=3) | 61772 kB [58532-62508] (n=3) | 61876 kB [58876-62728] (n=3) (window) | 1287 ns [1262-1443] (n=3) per call |
| falcon-h1-rack | 3/3 | 11720 [11475-11938] (n=3) | 1172/s [1148-1194] (n=3) | 6389.8 us [6291.5-6520.8] (n=3) | 7995.4 us [7962.6-8126.5] (n=3) | 14221.3 us [11534.3-14876.7] (n=3) | 18874.4 us [18350.1-21758.0] (n=3) | 22699.3 us [21034.1-24240.5] (n=3) | 0.8557 s [0.8387-0.8728] (n=3) | 0.2791 s [0.2775-0.2816] (n=3) | 913.1 [913.1-913.1] (n=3) | 98460 kB [84396-98844] (n=3) | 99636 kB [85752-99808] (n=3) (window) | 1285 ns [1247-1393] (n=3) per call |
| async-host | 3/3 | 7018 [6942-7153] (n=3) | 702/s [694-715] (n=3) | 11272.2 us [11010.0-11337.7] (n=3) | 12517.4 us [12255.2-12714.0] (n=3) | 14876.7 us [14876.7-15007.7] (n=3) | - | 23518.7 us [22308.4-26591.0] (n=3) | 1.4264 s [1.3999-1.4422] (n=3) | 0.5274 s [0.5273-0.5334] (n=3) | 1578.9 [1578.8-1578.9] (n=3) | 53828 kB [53516-54192] (n=3) | 54072 kB [53764-54576] (n=3) (window) | 999 ns [989-1007] (n=3) per call |
| falcon-h2 | 3/3 | 6566 [6467-6817] (n=3) | 657/s [647-682] (n=3) | 11862.0 us [11468.8-12124.2] (n=3) | 13631.5 us [12976.1-13893.6] (n=3) | 16449.5 us [14745.6-16580.6] (n=3) | - | 19985.4 us [18859.6-24470.7] (n=3) | 1.5241 s [1.4685-1.5478] (n=3) | 0.5415 s [0.5384-0.5455] (n=3) | 1622.5 [1622.3-1623.3] (n=3) | 59240 kB [59028-60264] (n=3) | 59428 kB [59144-60392] (n=3) (window) | 1293 ns [1230-1380] (n=3) per call |
| falcon-h1-rack+tls | 3/3 | 7408 [7265-7515] (n=3) | 741/s [726-752] (n=3) | 10420.2 us [10223.6-10551.3] (n=3) | 12648.4 us [12451.8-12976.1] (n=3) | 17170.4 us [15925.2-17825.8] (n=3) | - | 26711.6 us [24315.8-26941.2] (n=3) | 1.3526 s [1.3316-1.3772] (n=3) | 0.8078 s [0.8076-0.8126] (n=3) | 925.2 [925.2-925.2] (n=3) | 117444 kB [93516-118616] (n=3) | 118072 kB [93600-123204] (n=3) (window) | 1405 ns [1341-1439] (n=3) per call |

Note: throughput and latency are the Go driver's; a host request counts as served at handler completion with the response message built, before the host encodes and writes it.

Concurrency observed (maximum per-second sample):

| Entry | Round | Host handlers in flight | Driver outstanding calls | Driver open connections |
| --- | --- | --- | --- | --- |
| falcon-h1+tls | 1 | 0 | 8 | 8 |
| falcon-h1+tls | 2 | 0 | 8 | 8 |
| falcon-h1+tls | 3 | 0 | 8 | 8 |
| falcon-h2+tls | 1 | 0 | 8 | 8 |
| falcon-h2+tls | 2 | 0 | 8 | 8 |
| falcon-h2+tls | 3 | 0 | 8 | 8 |
| async-host+tls | 1 | 0 | 8 | 8 |
| async-host+tls | 2 | 0 | 8 | 8 |
| async-host+tls | 3 | 0 | 8 | 8 |
| falcon-h1 | 1 | 0 | 8 | 8 |
| falcon-h1 | 2 | 0 | 8 | 8 |
| falcon-h1 | 3 | 0 | 8 | 8 |
| falcon-h1-rack | 1 | 0 | 8 | 8 |
| falcon-h1-rack | 2 | 0 | 8 | 8 |
| falcon-h1-rack | 3 | 0 | 8 | 8 |
| async-host | 1 | 0 | 8 | 8 |
| async-host | 2 | 0 | 8 | 8 |
| async-host | 3 | 1 | 8 | 8 |
| falcon-h2 | 1 | 0 | 8 | 8 |
| falcon-h2 | 2 | 0 | 8 | 8 |
| falcon-h2 | 3 | 0 | 8 | 8 |
| falcon-h1-rack+tls | 1 | 0 | 8 | 8 |
| falcon-h1-rack+tls | 2 | 0 | 8 | 8 |
| falcon-h1-rack+tls | 3 | 0 | 8 | 8 |

Order by round: 1: falcon-h1+tls, go:h2-tls-per-call, falcon-h2+tls, async-host+tls, go:h2-plain-per-call, falcon-h1, go:h1-plain-per-call, falcon-h1-rack, go:h1-tls-per-call, async-host, falcon-h2, falcon-h1-rack+tls; 2: falcon-h1-rack, go:h1-plain-per-call, async-host+tls, falcon-h1-rack+tls, go:h1-tls-per-call, go:h2-plain-per-call, async-host, falcon-h2, falcon-h1, go:h2-tls-per-call, falcon-h1+tls, falcon-h2+tls; 3: go:h2-plain-per-call, falcon-h1-rack+tls, go:h2-tls-per-call, go:h1-plain-per-call, falcon-h2, falcon-h1-rack, falcon-h2+tls, go:h1-tls-per-call, falcon-h1+tls, async-host+tls, falcon-h1, async-host

#### host-fresh-grpc-1k-c1 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | Host CPU per 1,000 calls | Driver CPU per 1,000 calls | Host allocations per call | Host peak sampled RSS | Host VmHWM | Host checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| falcon-h2+tls | 3/3 | 3821 [3756-3840] (n=3) | 382/s [376-384] (n=3) | 2490.4 us [2490.4-2523.1] (n=3) | 3014.7 us [2981.9-3096.6] (n=3) | 3784.7 us [3653.6-3915.8] (n=3) | - | 6476.6 us [6420.0-7808.2] (n=3) | 2.5546 s [2.5391-2.6012] (n=3) | 1.2500 s [1.2436-1.2673] (n=3) | 1942.5 [1942.5-1942.5] (n=3) | 56860 kB [56564-57196] (n=3) | 56920 kB [56552-57276] (n=3) (window) | 1386 ns [1316-1403] (n=3) per call |
| falcon-h2 | 3/3 | 5379 [5326-5612] (n=3) | 538/s [533-561] (n=3) | 1736.7 us [1671.2-1753.1] (n=3) | 2179.1 us [2015.2-2195.5] (n=3) | 2736.1 us [2572.3-2834.4] (n=3) | - | 4661.0 us [4148.2-26702.1] (n=3) | 1.8521 s [1.7717-1.8524] (n=3) | 0.6500 s [0.6499-0.6576] (n=3) | 1919.1 [1919.1-1919.1] (n=3) | 54232 kB [54224-54300] (n=3) | 54260 kB [54248-54324] (n=3) (window) | 1307 ns [1107-1397] (n=3) per call |
| async-host+tls | 3/3 | 3907 [3904-3916] (n=3) | 391/s [390-392] (n=3) | 2408.4 us [2408.4-2424.8] (n=3) | 2932.7 us [2932.7-2949.1] (n=3) | 3932.2 us [3833.9-3981.3] (n=3) | - | 7905.6 us [7542.0-9180.2] (n=3) | 2.4427 s [2.4415-2.4641] (n=3) | 1.2359 s [1.2345-1.2397] (n=3) | 1897.7 [1897.7-1897.7] (n=3) | 49876 kB [49540-51016] (n=3) | 49876 kB [49548-51080] (n=3) (window) | 1254 ns [1160-1497] (n=3) per call |
| async-host | 3/3 | 5585 [5572-5709] (n=3) | 558/s [557-571] (n=3) | 1679.4 us [1646.6-1687.6] (n=3) | 2080.8 us [2007.0-2113.5] (n=3) | 2605.1 us [2555.9-2703.4] (n=3) | - | 4848.0 us [4688.2-5932.4] (n=3) | 1.7795 s [1.7423-1.7857] (n=3) | 0.6476 s [0.6353-0.6477] (n=3) | 1871.4 [1871.3-1871.5] (n=3) | 48304 kB [48036-48308] (n=3) | 48348 kB [48100-48352] (n=3) (window) | 1181 ns [1004-1198] (n=3) per call |

Note: throughput and latency are the Go driver's; a host request counts as served at handler completion with the response message built, before the host encodes and writes it.

Concurrency observed (maximum per-second sample):

| Entry | Round | Host handlers in flight | Driver outstanding calls | Driver open connections |
| --- | --- | --- | --- | --- |
| falcon-h2+tls | 1 | 0 | 1 | 1 |
| falcon-h2+tls | 2 | 0 | 1 | 1 |
| falcon-h2+tls | 3 | 0 | 1 | 1 |
| falcon-h2 | 1 | 0 | 1 | 1 |
| falcon-h2 | 2 | 0 | 1 | 1 |
| falcon-h2 | 3 | 0 | 1 | 1 |
| async-host+tls | 1 | 0 | 1 | 1 |
| async-host+tls | 2 | 0 | 1 | 1 |
| async-host+tls | 3 | 0 | 1 | 1 |
| async-host | 1 | 0 | 1 | 1 |
| async-host | 2 | 0 | 1 | 1 |
| async-host | 3 | 0 | 1 | 1 |

Order by round: 1: go:h2-plain-per-call, falcon-h2+tls, falcon-h2, go:h2-tls-per-call, async-host+tls, async-host; 2: falcon-h2+tls, async-host, go:h2-tls-per-call, async-host+tls, falcon-h2, go:h2-plain-per-call; 3: falcon-h2, go:h2-tls-per-call, falcon-h2+tls, async-host, go:h2-plain-per-call, async-host+tls

#### host-fresh-grpc-1k-c8 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | Host CPU per 1,000 calls | Driver CPU per 1,000 calls | Host allocations per call | Host peak sampled RSS | Host VmHWM | Host checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| falcon-h2+tls | 3/3 | 4033 [4032-4092] (n=3) | 403/s [403-409] (n=3) | 19529.7 us [19267.6-19660.8] (n=3) | 21758.0 us [21495.8-21889.0] (n=3) | 24772.6 us [24379.4-25034.8] (n=3) | - | 33951.6 us [30955.8-39044.4] (n=3) | 2.4808 s [2.4441-2.4815] (n=3) | 1.1434 s [1.1399-1.1452] (n=3) | 1945.3 [1944.8-1945.7] (n=3) | 61228 kB [60420-61776] (n=3) | 61404 kB [60512-61884] (n=3) (window) | 1420 ns [1372-1551] (n=3) per call |
| async-host | 3/3 | 5704 [5618-5757] (n=3) | 570/s [562-576] (n=3) | 13893.6 us [13697.0-13893.6] (n=3) | 15204.4 us [15204.4-15597.6] (n=3) | 18743.3 us [17694.7-22282.2] (n=3) | - | 25939.6 us [25707.5-80499.8] (n=3) | 1.7540 s [1.7382-1.7715] (n=3) | 0.6039 s [0.6034-0.6100] (n=3) | 1872.8 [1872.7-1872.9] (n=3) | 52000 kB [51712-52204] (n=3) | 52104 kB [51792-52256] (n=3) (window) | 1015 ns [1015-1016] (n=3) per call |
| falcon-h2 | 3/3 | 5503 [5325-5512] (n=3) | 550/s [532-551] (n=3) | 14286.8 us [14221.3-14811.1] (n=3) | 15990.8 us [15794.2-16580.6] (n=3) | 18612.2 us [18219.0-18743.3] (n=3) | - | 21612.1 us [21580.0-21665.8] (n=3) | 1.8177 s [1.8167-1.8795] (n=3) | 0.6060 s [0.6058-0.6135] (n=3) | 1914.4 [1914.0-1914.4] (n=3) | 59948 kB [59636-60116] (n=3) | 60248 kB [59756-60320] (n=3) (window) | 1274 ns [1253-1752] (n=3) per call |
| async-host+tls | 3/3 | 4283 [4220-4377] (n=3) | 428/s [422-438] (n=3) | 18481.2 us [18087.9-18743.3] (n=3) | 20578.3 us [19791.9-20709.4] (n=3) | 22806.5 us [22544.4-23593.0] (n=3) | - | 25733.6 us [25650.8-30212.8] (n=3) | 2.3349 s [2.2846-2.3706] (n=3) | 1.1224 s [1.1184-1.1351] (n=3) | 1904.4 [1904.3-1904.6] (n=3) | 58064 kB [57360-58352] (n=3) | 58276 kB [57424-58540] (n=3) (window) | 1225 ns [1182-1295] (n=3) per call |

Note: throughput and latency are the Go driver's; a host request counts as served at handler completion with the response message built, before the host encodes and writes it.

Concurrency observed (maximum per-second sample):

| Entry | Round | Host handlers in flight | Driver outstanding calls | Driver open connections |
| --- | --- | --- | --- | --- |
| falcon-h2+tls | 1 | 0 | 8 | 8 |
| falcon-h2+tls | 2 | 0 | 8 | 8 |
| falcon-h2+tls | 3 | 0 | 8 | 8 |
| async-host | 1 | 0 | 8 | 8 |
| async-host | 2 | 0 | 8 | 8 |
| async-host | 3 | 0 | 8 | 8 |
| falcon-h2 | 1 | 0 | 8 | 8 |
| falcon-h2 | 2 | 0 | 8 | 8 |
| falcon-h2 | 3 | 0 | 8 | 8 |
| async-host+tls | 1 | 0 | 8 | 8 |
| async-host+tls | 2 | 0 | 8 | 8 |
| async-host+tls | 3 | 0 | 8 | 8 |

Order by round: 1: go:h2-tls-per-call, falcon-h2+tls, async-host, falcon-h2, go:h2-plain-per-call, async-host+tls; 2: async-host, falcon-h2, async-host+tls, go:h2-plain-per-call, go:h2-tls-per-call, falcon-h2+tls; 3: falcon-h2, async-host, go:h2-plain-per-call, async-host+tls, falcon-h2+tls, go:h2-tls-per-call

#### host-yjit-connect-1k-c1 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | Host CPU per 1,000 calls | Driver CPU per 1,000 calls | Host allocations per call | Host peak sampled RSS | Host VmHWM | Host checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| falcon-h1 | 3/3 | 31583 [31443-31623] (n=3) | 3158/s [3144-3162] (n=3) | 288.8 us [286.7-288.8] (n=3) | 360.4 us [360.4-360.4] (n=3) | 1040.4 us [1036.3-1056.8] (n=3) | 1343.5 us [1343.5-1351.7] (n=3) | 3224.9 us [3038.6-4282.7] (n=3) | 0.2602 s [0.2580-0.2617] (n=3) | 0.1225 s [0.1218-0.1242] (n=3) | 572.1 [572.1-572.1] (n=3) | 63072 kB [62908-63244] (n=3) | 63452 kB [63184-63596] (n=3) (window) | 2140 ns [2043-2191] (n=3) per call |
| falcon-h1-rack | 3/3 | 27571 [27303-27891] (n=3) | 2757/s [2730-2789] (n=3) | 329.7 us [325.6-331.8] (n=3) | 413.7 us [403.5-415.7] (n=3) | 1187.8 us [1155.1-1220.6] (n=3) | 1482.8 us [1458.2-1564.7] (n=3) | 3370.3 us [3354.4-5449.6] (n=3) | 0.3179 s [0.3141-0.3219] (n=3) | 0.1262 s [0.1251-0.1263] (n=3) | 651.1 [651.1-651.1] (n=3) | 62324 kB [62244-62460] (n=3) | 62472 kB [62312-62720] (n=3) (window) | 2047 ns [2044-2050] (n=3) per call |
| async-host | 3/3 | 22694 [22386-23088] (n=3) | 2269/s [2239-2309] (n=3) | 403.5 us [399.4-407.6] (n=3) | 532.5 us [528.4-536.6] (n=3) | 995.3 us [970.8-1003.5] (n=3) | 1376.3 us [1204.2-1433.6] (n=3) | 3259.4 us [3111.6-3614.7] (n=3) | 0.3900 s [0.3851-0.3963] (n=3) | 0.2266 s [0.2232-0.2308] (n=3) | 666.5 [666.5-666.5] (n=3) | 55812 kB [55616-57052] (n=3) | 55832 kB [55636-57056] (n=3) (window) | 1702 ns [1616-1713] (n=3) per call |
| falcon-h2 | 3/3 | 22322 [22316-22462] (n=3) | 2232/s [2232-2246] (n=3) | 409.6 us [409.6-411.6] (n=3) | 544.8 us [544.8-544.8] (n=3) | 1065.0 us [1056.8-1081.3] (n=3) | 1589.2 us [1425.4-1646.6] (n=3) | 3454.2 us [3299.5-5862.4] (n=3) | 0.3976 s [0.3965-0.3986] (n=3) | 0.2284 s [0.2258-0.2284] (n=3) | 681.5 [681.5-681.5] (n=3) | 62360 kB [62100-62380] (n=3) | 62456 kB [62376-62608] (n=3) (window) | 2020 ns [1976-2195] (n=3) per call |

Note: throughput and latency are the Go driver's; a host request counts as served at handler completion with the response message built, before the host encodes and writes it.

Concurrency observed (maximum per-second sample):

| Entry | Round | Host handlers in flight | Driver outstanding calls | Driver open connections |
| --- | --- | --- | --- | --- |
| falcon-h1 | 1 | 0 | 1 | 1 |
| falcon-h1 | 2 | 0 | 1 | 1 |
| falcon-h1 | 3 | 0 | 1 | 1 |
| falcon-h1-rack | 1 | 0 | 1 | 1 |
| falcon-h1-rack | 2 | 0 | 1 | 1 |
| falcon-h1-rack | 3 | 0 | 1 | 1 |
| async-host | 1 | 0 | 1 | 1 |
| async-host | 2 | 0 | 1 | 1 |
| async-host | 3 | 0 | 1 | 1 |
| falcon-h2 | 1 | 0 | 1 | 1 |
| falcon-h2 | 2 | 0 | 1 | 1 |
| falcon-h2 | 3 | 0 | 1 | 1 |

Order by round: 1: falcon-h1, falcon-h1-rack, async-host, falcon-h2; 2: falcon-h2, async-host, falcon-h1-rack, falcon-h1; 3: falcon-h1-rack, falcon-h2, falcon-h1, async-host

#### host-yjit-connect-1k-c8 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | Host CPU per 1,000 calls | Driver CPU per 1,000 calls | Host allocations per call | Host peak sampled RSS | Host VmHWM | Host checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| falcon-h1-rack | 3/3 | 38496 [38301-39316] (n=3) | 3850/s [3830-3932] (n=3) | 1900.5 us [1876.0-1900.5] (n=3) | 2555.9 us [2408.4-2588.7] (n=3) | 5079.0 us [4980.7-5144.6] (n=3) | 9633.8 us [8978.4-10420.2] (n=3) | 15957.1 us [14730.0-20669.2] (n=3) | 0.2594 s [0.2539-0.2609] (n=3) | 0.0838 s [0.0801-0.0860] (n=3) | 625.7 [625.6-625.8] (n=3) | 78220 kB [77100-78884] (n=3) | 78948 kB [78528-79608] (n=3) (window) | 2056 ns [2048-2074] (n=3) per call |
| falcon-h2 | 3/3 | 35334 [34068-35372] (n=3) | 3533/s [3407-3537] (n=3) | 2195.5 us [2179.1-2244.6] (n=3) | 2703.4 us [2703.4-2850.8] (n=3) | 3293.2 us [3276.8-3522.6] (n=3) | 4358.1 us [4079.6-7143.4] (n=3) | 7613.3 us [5952.6-9146.4] (n=3) | 0.2827 s [0.2825-0.2933] (n=3) | 0.1536 s [0.1534-0.1544] (n=3) | 654.9 [654.9-655.0] (n=3) | 61464 kB [61368-61696] (n=3) | 61720 kB [61488-61756] (n=3) (window) | 2078 ns [1993-2119] (n=3) per call |
| async-host | 3/3 | 36906 [36108-36925] (n=3) | 3691/s [3611-3692] (n=3) | 2080.8 us [2072.6-2113.5] (n=3) | 2637.8 us [2605.1-2703.4] (n=3) | 3227.6 us [3145.7-3260.4] (n=3) | 4079.6 us [4030.5-4292.6] (n=3) | 7128.5 us [6397.7-9332.3] (n=3) | 0.2705 s [0.2705-0.2768] (n=3) | 0.1542 s [0.1542-0.1559] (n=3) | 641.9 [641.8-641.9] (n=3) | 56544 kB [56244-57360] (n=3) | 56676 kB [56296-57424] (n=3) (window) | 1749 ns [1689-1806] (n=3) per call |
| falcon-h1 | 3/3 | 48951 [48504-49123] (n=3) | 4895/s [4850-4912] (n=3) | 1556.5 us [1548.3-1564.7] (n=3) | 2097.2 us [2072.6-2129.9] (n=3) | 2801.7 us [2752.5-2818.0] (n=3) | 3489.8 us [3473.4-3719.2] (n=3) | 5985.5 us [4882.1-6523.0] (n=3) | 0.2038 s [0.2030-0.2062] (n=3) | 0.0821 s [0.0814-0.0831] (n=3) | 555.0 [555.0-555.1] (n=3) | 68892 kB [67344-73028] (n=3) | 69024 kB [67256-73160] (n=3) (window) | 2068 ns [2056-2113] (n=3) per call |

Note: throughput and latency are the Go driver's; a host request counts as served at handler completion with the response message built, before the host encodes and writes it.

Concurrency observed (maximum per-second sample):

| Entry | Round | Host handlers in flight | Driver outstanding calls | Driver open connections |
| --- | --- | --- | --- | --- |
| falcon-h1-rack | 1 | 1 | 8 | 8 |
| falcon-h1-rack | 2 | 0 | 8 | 8 |
| falcon-h1-rack | 3 | 0 | 8 | 8 |
| falcon-h2 | 1 | 0 | 8 | 1 |
| falcon-h2 | 2 | 0 | 8 | 1 |
| falcon-h2 | 3 | 0 | 8 | 1 |
| async-host | 1 | 0 | 8 | 1 |
| async-host | 2 | 0 | 8 | 1 |
| async-host | 3 | 0 | 8 | 1 |
| falcon-h1 | 1 | 0 | 8 | 8 |
| falcon-h1 | 2 | 0 | 8 | 8 |
| falcon-h1 | 3 | 0 | 8 | 8 |

Order by round: 1: falcon-h1-rack, falcon-h2, async-host, falcon-h1; 2: async-host, falcon-h1, falcon-h2, falcon-h1-rack; 3: falcon-h1, async-host, falcon-h1-rack, falcon-h2

#### host-yjit-grpc-1k-c1 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | Host CPU per 1,000 calls | Driver CPU per 1,000 calls | Host allocations per call | Host peak sampled RSS | Host VmHWM | Host checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| async-host | 3/3 | 16272 [16169-16336] (n=3) | 1627/s [1617-1634] (n=3) | 565.2 us [565.2-565.2] (n=3) | 741.4 us [737.3-749.6] (n=3) | 1237.0 us [1220.6-1245.2] (n=3) | 1687.6 us [1523.7-1974.3] (n=3) | 3960.5 us [3603.5-6463.3] (n=3) | 0.5690 s [0.5676-0.5721] (n=3) | 0.2894 s [0.2892-0.2902] (n=3) | 946.9 [946.9-947.0] (n=3) | 57100 kB [56416-57784] (n=3) | 57516 kB [56676-57784] (n=3) (window) | 1728 ns [1625-1814] (n=3) per call |
| falcon-h2 | 3/3 | 16031 [16029-16306] (n=3) | 1603/s [1603-1631] (n=3) | 573.4 us [565.2-573.4] (n=3) | 753.7 us [741.4-761.9] (n=3) | 1310.7 us [1278.0-1318.9] (n=3) | 1687.6 us [1630.2-1777.7] (n=3) | 6884.2 us [3453.7-7513.9] (n=3) | 0.5810 s [0.5701-0.5812] (n=3) | 0.2900 s [0.2872-0.2909] (n=3) | 963.0 [962.9-963.0] (n=3) | 62724 kB [62672-62764] (n=3) | 62564 kB [62412-62724] (n=3) (window) | 2072 ns [2039-2084] (n=3) per call |

Note: throughput and latency are the Go driver's; a host request counts as served at handler completion with the response message built, before the host encodes and writes it.

Concurrency observed (maximum per-second sample):

| Entry | Round | Host handlers in flight | Driver outstanding calls | Driver open connections |
| --- | --- | --- | --- | --- |
| async-host | 1 | 0 | 1 | 1 |
| async-host | 2 | 0 | 1 | 1 |
| async-host | 3 | 0 | 1 | 1 |
| falcon-h2 | 1 | 0 | 1 | 1 |
| falcon-h2 | 2 | 0 | 1 | 1 |
| falcon-h2 | 3 | 0 | 1 | 1 |

Order by round: 1: async-host, falcon-h2; 2: falcon-h2, async-host; 3: falcon-h2, async-host

#### host-yjit-grpc-1k-c8 (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | Host CPU per 1,000 calls | Driver CPU per 1,000 calls | Host allocations per call | Host peak sampled RSS | Host VmHWM | Host checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| async-host | 3/3 | 22850 [22561-23102] (n=3) | 2285/s [2256-2310] (n=3) | 3407.9 us [3358.7-3457.0] (n=3) | 4128.8 us [4046.8-4161.5] (n=3) | 5013.5 us [5013.5-5079.0] (n=3) | 7569.4 us [7045.1-9764.9] (n=3) | 15394.8 us [12555.6-16204.1] (n=3) | 0.4375 s [0.4328-0.4424] (n=3) | 0.1976 s [0.1963-0.1993] (n=3) | 917.4 [917.3-917.4] (n=3) | 57588 kB [57280-57628] (n=3) | 57692 kB [57352-58016] (n=3) (window) | 1701 ns [1634-1966] (n=3) per call |
| falcon-h2 | 3/3 | 22390 [21828-22684] (n=3) | 2239/s [2183-2268] (n=3) | 3489.8 us [3457.0-3571.7] (n=3) | 4177.9 us [4128.8-4390.9] (n=3) | 5046.3 us [4882.4-5308.4] (n=3) | 5898.2 us [5767.2-6357.0] (n=3) | 8907.7 us [7951.6-10074.2] (n=3) | 0.4464 s [0.4403-0.4584] (n=3) | 0.2000 s [0.1987-0.2012] (n=3) | 929.7 [929.6-929.7] (n=3) | 64032 kB [62668-64240] (n=3) | 64112 kB [62832-64256] (n=3) (window) | 2049 ns [2046-2082] (n=3) per call |

Note: throughput and latency are the Go driver's; a host request counts as served at handler completion with the response message built, before the host encodes and writes it.

Concurrency observed (maximum per-second sample):

| Entry | Round | Host handlers in flight | Driver outstanding calls | Driver open connections |
| --- | --- | --- | --- | --- |
| async-host | 1 | 1 | 8 | 1 |
| async-host | 2 | 0 | 8 | 1 |
| async-host | 3 | 0 | 8 | 1 |
| falcon-h2 | 1 | 0 | 8 | 1 |
| falcon-h2 | 2 | 0 | 8 | 1 |
| falcon-h2 | 3 | 0 | 8 | 1 |

Order by round: 1: async-host, falcon-h2; 2: falcon-h2, async-host; 3: falcon-h2, async-host

### Go references

Each reference shows what loopback, this machine and the harness allowed for one wire topology with the Go peer on both sides. It says nothing about which side set a Ruby run's pace and suppresses no comparison.

| Group | Reference | Passed | Throughput | p50 | p99 | max |
| --- | --- | --- | --- | --- | --- | --- |
| host-connect-16b-c1 | go:h1-plain-pooled | 3 | 7269/s [7194-7283] (n=3) | 132.1 us [131.1-133.1] (n=3) | 206.8 us [205.8-206.8] (n=3) | 3239.9 us [3120.7-5382.8] (n=3) |
| host-connect-16b-c1 | go:h2-plain-pooled | 3 | 5065/s [5028-5115] (n=3) | 190.5 us [188.4-191.5] (n=3) | 313.3 us [311.3-317.4] (n=3) | 3721.4 us [3269.3-4763.1] (n=3) |
| host-connect-16b-c8 | go:h1-plain-pooled | 3 | 26262/s [25848-26351] (n=3) | 230.4 us [230.4-233.5] (n=3) | 2474.0 us [2457.6-2506.8] (n=3) | 16838.5 us [13542.2-17390.1] (n=3) |
| host-connect-16b-c8 | go:h2-plain-pooled | 3 | 16077/s [15990-16243] (n=3) | 460.8 us [456.7-462.8] (n=3) | 1204.2 us [1196.0-1212.4] (n=3) | 9416.7 us [9005.3-16364.0] (n=3) |
| host-connect-16b-c64 | go:h1-plain-pooled | 3 | 39297/s [39230-39411] (n=3) | 1327.1 us [1327.1-1327.1] (n=3) | 6455.3 us [6422.5-6520.8] (n=3) | 22470.3 us [21959.3-24581.5] (n=3) |
| host-connect-16b-c64 | go:h2-plain-pooled | 3 | 21681/s [21502-22050] (n=3) | 2801.7 us [2752.5-2818.0] (n=3) | 7110.7 us [6979.6-7143.4] (n=3) | 13993.0 us [13201.7-16001.3] (n=3) |
| host-connect-1k-c1 | go:h1-plain-pooled | 5 | 7107/s [6960-7206] (n=5) | 135.2 us [133.1-136.2] (n=5) | 218.1 us [212.0-224.3] (n=5) | 3264.7 us [3026.6-20918.1] (n=5) |
| host-connect-1k-c1 | go:h2-plain-pooled | 5 | 4884/s [4857-4920] (n=5) | 198.7 us [196.6-199.7] (n=5) | 333.8 us [325.6-340.0] (n=5) | 3521.2 us [2959.1-5953.4] (n=5) |
| host-connect-1k-c1 | go:h1-tls-pooled | 5 | 6655/s [6452-6726] (n=5) | 144.4 us [143.4-147.5] (n=5) | 228.4 us [222.2-237.6] (n=5) | 5335.2 us [3218.8-21346.0] (n=5) |
| host-connect-1k-c1 | go:h2-tls-pooled | 5 | 4704/s [4686-4801] (n=5) | 204.8 us [200.7-205.8] (n=5) | 337.9 us [333.8-346.1] (n=5) | 4001.5 us [3238.4-5112.0] (n=5) |
| host-connect-1k-c8 | go:h1-plain-pooled | 5 | 25576/s [25030-25624] (n=5) | 237.6 us [236.5-242.7] (n=5) | 2408.4 us [2326.5-2506.8] (n=5) | 11623.8 us [10388.1-12690.4] (n=5) |
| host-connect-1k-c8 | go:h2-plain-pooled | 5 | 14420/s [14249-14850] (n=5) | 510.0 us [497.7-516.1] (n=5) | 1376.3 us [1286.1-1392.6] (n=5) | 7363.9 us [6642.6-11674.9] (n=5) |
| host-connect-1k-c8 | go:h1-tls-pooled | 5 | 23316/s [23216-23524] (n=5) | 256.0 us [255.0-259.1] (n=5) | 2850.8 us [2687.0-2932.7] (n=5) | 11864.0 us [11347.8-21128.1] (n=5) |
| host-connect-1k-c8 | go:h2-tls-pooled | 5 | 14522/s [14360-14726] (n=5) | 507.9 us [499.7-514.0] (n=5) | 1351.7 us [1327.1-1384.4] (n=5) | 9323.3 us [6625.7-14041.0] (n=5) |
| host-connect-1k-c64 | go:h1-plain-pooled | 5 | 36974/s [35539-37195] (n=5) | 1417.2 us [1400.8-1441.8] (n=5) | 6815.7 us [6619.1-7372.8] (n=5) | 22129.8 us [20174.6-45704.4] (n=5) |
| host-connect-1k-c64 | go:h2-plain-pooled | 5 | 18018/s [17868-18300] (n=5) | 3407.9 us [3358.7-3407.9] (n=5) | 7897.1 us [7831.6-8290.3] (n=5) | 15196.8 us [12114.9-41563.6] (n=5) |
| host-connect-1k-c64 | go:h1-tls-pooled | 5 | 33496/s [33214-33914] (n=5) | 1572.9 us [1556.5-1572.9] (n=5) | 7176.2 us [7110.7-7340.0] (n=5) | 20990.8 us [19545.2-24481.2] (n=5) |
| host-connect-1k-c64 | go:h2-tls-pooled | 5 | 20498/s [20284-20641] (n=5) | 2998.3 us [2981.9-3014.7] (n=5) | 7176.2 us [7110.7-7405.6] (n=5) | 15060.4 us [12949.8-18252.7] (n=5) |
| host-connect-64k-c1 | go:h1-plain-pooled | 3 | 4776/s [4745-4797] (n=3) | 193.5 us [193.5-194.6] (n=3) | 421.9 us [407.6-423.9] (n=3) | 6023.6 us [3303.6-6836.3] (n=3) |
| host-connect-64k-c1 | go:h2-plain-pooled | 3 | 3181/s [3176-3200] (n=3) | 297.0 us [294.9-297.0] (n=3) | 602.1 us [602.1-614.4] (n=3) | 5516.0 us [5430.7-5559.7] (n=3) |
| host-connect-64k-c8 | go:h1-plain-pooled | 3 | 13575/s [13526-13821] (n=3) | 458.8 us [454.7-460.8] (n=3) | 2785.3 us [2572.3-2801.7] (n=3) | 7747.9 us [7628.4-10655.9] (n=3) |
| host-connect-64k-c8 | go:h2-plain-pooled | 3 | 7594/s [7497-7649] (n=3) | 970.8 us [962.6-983.0] (n=3) | 2490.4 us [2457.6-2506.8] (n=3) | 7669.8 us [6636.9-7863.8] (n=3) |
| host-connect-64k-c64 | go:h1-plain-pooled | 3 | 15186/s [15073-15308] (n=3) | 3751.9 us [3702.8-3801.1] (n=3) | 12517.4 us [12386.3-12714.0] (n=3) | 27555.2 us [26927.7-31090.0] (n=3) |
| host-connect-64k-c64 | go:h2-plain-pooled | 3 | 8331/s [8303-8354] (n=3) | 7012.4 us [7012.4-7077.9] (n=3) | 20316.2 us [20185.1-20316.2] (n=3) | 44467.1 us [41861.0-45459.6] (n=3) |
| host-connect-1m-c1 | go:h1-plain-pooled | 3 | 741/s [729-776] (n=3) | 1253.4 us [1204.2-1269.8] (n=3) | 2703.4 us [2687.0-2785.3] (n=3) | 5900.7 us [4506.7-6851.9] (n=3) |
| host-connect-1m-c1 | go:h2-plain-pooled | 3 | 543/s [535-545] (n=3) | 1744.9 us [1728.5-1744.9] (n=3) | 3751.9 us [3719.2-3817.5] (n=3) | 7092.9 us [6782.5-29162.0] (n=3) |
| host-connect-1m-c8 | go:h1-plain-pooled | 3 | 1400/s [1392-1409] (n=3) | 5242.9 us [5210.1-5308.4] (n=3) | 14221.3 us [14090.2-14286.8] (n=3) | 26372.9 us [22109.6-29027.2] (n=3) |
| host-connect-1m-c8 | go:h2-plain-pooled | 3 | 783/s [754-786] (n=3) | 9568.3 us [9502.7-9699.3] (n=3) | 24641.5 us [24117.2-26869.8] (n=3) | 34988.2 us [34882.5-76065.4] (n=3) |
| host-grpc-16b-c1 | go:h2-plain-pooled | 3 | 5771/s [5765-5772] (n=3) | 167.9 us [166.9-167.9] (n=3) | 280.6 us [276.5-284.7] (n=3) | 3255.1 us [3020.1-3609.4] (n=3) |
| host-grpc-16b-c8 | go:h2-plain-pooled | 3 | 19092/s [18975-19129] (n=3) | 387.1 us [387.1-387.1] (n=3) | 1286.1 us [1269.8-1294.3] (n=3) | 9970.6 us [9561.9-10921.5] (n=3) |
| host-grpc-16b-c64 | go:h2-plain-pooled | 3 | 24798/s [24601-24884] (n=3) | 2375.7 us [2375.7-2408.4] (n=3) | 7274.5 us [7209.0-7274.5] (n=3) | 15919.6 us [14157.3-19039.0] (n=3) |
| host-grpc-1k-c1 | go:h2-plain-pooled | 3 | 5654/s [5631-5659] (n=3) | 171.0 us [171.0-171.0] (n=3) | 288.8 us [284.7-303.1] (n=3) | 3458.3 us [3002.5-3534.8] (n=3) |
| host-grpc-1k-c1 | go:h2-tls-pooled | 3 | 5504/s [5437-5515] (n=3) | 175.1 us [174.1-177.2] (n=3) | 294.9 us [290.8-307.2] (n=3) | 3162.1 us [3131.1-3289.6] (n=3) |
| host-grpc-1k-c8 | go:h2-plain-pooled | 3 | 16280/s [16242-16373] (n=3) | 446.5 us [446.5-448.5] (n=3) | 1703.9 us [1441.8-1744.9] (n=3) | 8350.0 us [7617.1-34667.0] (n=3) |
| host-grpc-1k-c8 | go:h2-tls-pooled | 3 | 16373/s [16096-16456] (n=3) | 444.4 us [442.4-452.6] (n=3) | 1441.8 us [1425.4-1474.6] (n=3) | 8672.0 us [8669.0-9923.8] (n=3) |
| host-grpc-1k-c64 | go:h2-plain-pooled | 3 | 20806/s [20700-20875] (n=3) | 2949.1 us [2932.7-2981.9] (n=3) | 7700.5 us [7667.7-7766.0] (n=3) | 15534.1 us [14562.2-16208.3] (n=3) |
| host-grpc-1k-c64 | go:h2-tls-pooled | 3 | 20961/s [20620-21021] (n=3) | 2949.1 us [2932.7-2998.3] (n=3) | 7667.7 us [7602.2-7700.5] (n=3) | 16961.8 us [13427.5-20056.6] (n=3) |
| host-grpc-64k-c1 | go:h2-plain-pooled | 3 | 2702/s [2700-2714] (n=3) | 354.3 us [354.3-354.3] (n=3) | 626.7 us [618.5-639.0] (n=3) | 3406.4 us [3361.0-5401.3] (n=3) |
| host-grpc-64k-c8 | go:h2-plain-pooled | 3 | 5490/s [5466-5521] (n=3) | 1351.7 us [1351.7-1368.1] (n=3) | 3817.5 us [3735.6-3850.2] (n=3) | 12688.9 us [9526.6-14471.3] (n=3) |
| host-grpc-64k-c64 | go:h2-plain-pooled | 3 | 5683/s [5562-5710] (n=3) | 11272.2 us [11206.7-11534.3] (n=3) | 21364.7 us [20578.3-22151.2] (n=3) | 41252.1 us [39035.8-46841.1] (n=3) |
| host-grpc-1m-c1 | go:h2-plain-pooled | 3 | 442/s [438-444] (n=3) | 2179.1 us [2179.1-2211.8] (n=3) | 3571.7 us [3506.2-3604.5] (n=3) | 7073.5 us [5466.4-7417.2] (n=3) |
| host-grpc-1m-c8 | go:h2-plain-pooled | 3 | 642/s [639-657] (n=3) | 11665.4 us [11665.4-11796.5] (n=3) | 27131.9 us [25034.8-29229.1] (n=3) | 43375.2 us [42834.2-53916.4] (n=3) |
| host-fresh-connect-1k-c1 | go:h1-plain-per-call | 3 | 3584/s [3551-3622] (n=3) | 245.8 us [242.7-247.8] (n=3) | 411.6 us [407.6-415.7] (n=3) | 4378.3 us [3348.1-5713.4] (n=3) |
| host-fresh-connect-1k-c1 | go:h1-tls-per-call | 3 | 973/s [967-975] (n=3) | 966.7 us [958.5-970.8] (n=3) | 1400.8 us [1392.6-1409.0] (n=3) | 4858.5 us [4351.0-5146.1] (n=3) |
| host-fresh-connect-1k-c1 | go:h2-plain-per-call | 3 | 2510/s [2503-2513] (n=3) | 354.3 us [352.3-354.3] (n=3) | 667.6 us [667.6-671.7] (n=3) | 4871.2 us [3220.4-5792.5] (n=3) |
| host-fresh-connect-1k-c1 | go:h2-tls-per-call | 3 | 860/s [853-864] (n=3) | 1089.5 us [1089.5-1097.7] (n=3) | 1597.4 us [1564.7-1654.8] (n=3) | 4723.3 us [4281.4-5663.7] (n=3) |
| host-fresh-connect-1k-c8 | go:h1-plain-per-call | 3 | 11451/s [11324-11516] (n=3) | 602.1 us [602.1-610.3] (n=3) | 2637.8 us [2392.1-2785.3] (n=3) | 8611.9 us [7397.7-36970.6] (n=3) |
| host-fresh-connect-1k-c8 | go:h1-tls-per-call | 3 | 3108/s [3062-3130] (n=3) | 2424.8 us [2408.4-2424.8] (n=3) | 5701.6 us [5537.8-6324.2] (n=3) | 13554.7 us [10295.6-16293.9] (n=3) |
| host-fresh-connect-1k-c8 | go:h2-plain-per-call | 3 | 7484/s [7431-7521] (n=3) | 876.5 us [872.4-880.6] (n=3) | 4145.2 us [4128.8-4161.5] (n=3) | 9063.8 us [8140.1-10298.6] (n=3) |
| host-fresh-connect-1k-c8 | go:h2-tls-per-call | 3 | 2698/s [2684-2708] (n=3) | 2736.1 us [2736.1-2736.1] (n=3) | 7077.9 us [7045.1-7209.0] (n=3) | 22624.1 us [18330.5-25772.9] (n=3) |
| host-fresh-grpc-1k-c1 | go:h2-plain-per-call | 3 | 2757/s [2724-2763] (n=3) | 313.3 us [311.3-315.4] (n=3) | 696.3 us [692.2-733.2] (n=3) | 4177.1 us [3288.2-5886.4] (n=3) |
| host-fresh-grpc-1k-c1 | go:h2-tls-per-call | 3 | 867/s [838-879] (n=3) | 1073.2 us [1065.0-1089.5] (n=3) | 1597.4 us [1556.5-2048.0] (n=3) | 4935.1 us [4730.0-6023.4] (n=3) |
| host-fresh-grpc-1k-c8 | go:h2-plain-per-call | 3 | 7672/s [7574-7828] (n=3) | 868.4 us [864.3-876.5] (n=3) | 4046.8 us [3932.2-4096.0] (n=3) | 13330.0 us [9081.7-13778.3] (n=3) |
| host-fresh-grpc-1k-c8 | go:h2-tls-per-call | 3 | 2759/s [2758-2765] (n=3) | 2719.7 us [2703.4-2736.1] (n=3) | 6389.8 us [6258.7-6389.8] (n=3) | 12910.8 us [12133.2-18700.3] (n=3) |
| host-yjit-connect-1k-c1 | go:h1-plain-pooled (from host-connect-1k-c1) | 5 | 7107/s [6960-7206] (n=5) | 135.2 us [133.1-136.2] (n=5) | 218.1 us [212.0-224.3] (n=5) | 3264.7 us [3026.6-20918.1] (n=5) |
| host-yjit-connect-1k-c1 | go:h2-plain-pooled (from host-connect-1k-c1) | 5 | 4884/s [4857-4920] (n=5) | 198.7 us [196.6-199.7] (n=5) | 333.8 us [325.6-340.0] (n=5) | 3521.2 us [2959.1-5953.4] (n=5) |
| host-yjit-connect-1k-c8 | go:h1-plain-pooled (from host-connect-1k-c8) | 5 | 25576/s [25030-25624] (n=5) | 237.6 us [236.5-242.7] (n=5) | 2408.4 us [2326.5-2506.8] (n=5) | 11623.8 us [10388.1-12690.4] (n=5) |
| host-yjit-connect-1k-c8 | go:h2-plain-pooled (from host-connect-1k-c8) | 5 | 14420/s [14249-14850] (n=5) | 510.0 us [497.7-516.1] (n=5) | 1376.3 us [1286.1-1392.6] (n=5) | 7363.9 us [6642.6-11674.9] (n=5) |
| host-yjit-grpc-1k-c1 | go:h2-plain-pooled (from host-grpc-1k-c1) | 3 | 5654/s [5631-5659] (n=3) | 171.0 us [171.0-171.0] (n=3) | 288.8 us [284.7-303.1] (n=3) | 3458.3 us [3002.5-3534.8] (n=3) |
| host-yjit-grpc-1k-c8 | go:h2-plain-pooled (from host-grpc-1k-c8) | 3 | 16280/s [16242-16373] (n=3) | 446.5 us [446.5-448.5] (n=3) | 1703.9 us [1441.8-1744.9] (n=3) | 8350.0 us [7617.1-34667.0] (n=3) |

### Attribution (declared pairs only)

| Group | Pair | A | B | Result |
| --- | --- | --- | --- | --- |
| host-connect-16b-c1 | execution path | falcon-h1 0.4126 CPU s/1000 calls [0.4101-0.4159] (n=3) | falcon-h1-rack 0.4996 CPU s/1000 calls [0.4921-0.5052] (n=3) | execution path difference: ranges do not overlap: falcon-h1-rack higher by 21.1% (medians) |
| host-connect-16b-c8 | execution path | falcon-h1 0.3217 CPU s/1000 calls [0.3186-0.3226] (n=3) | falcon-h1-rack 0.3796 CPU s/1000 calls [0.3791-0.4015] (n=3) | execution path difference: ranges do not overlap: falcon-h1-rack higher by 18.0% (medians) |
| host-connect-16b-c64 | execution path | falcon-h1 0.3160 CPU s/1000 calls [0.3132-0.3256] (n=3) | falcon-h1-rack 0.4643 CPU s/1000 calls [0.4482-0.4691] (n=3) | execution path difference: ranges do not overlap: falcon-h1-rack higher by 46.9% (medians) |
| host-connect-1k-c1 | TLS | falcon-h1-rack 0.5041 CPU s/1000 calls [0.4958-0.5120] (n=5) | falcon-h1-rack+tls 0.5436 CPU s/1000 calls [0.5398-0.5502] (n=5) | TLS difference: ranges do not overlap: falcon-h1-rack+tls higher by 7.8% (medians) |
| host-connect-1k-c1 | TLS | falcon-h1 0.4152 CPU s/1000 calls [0.4142-0.4188] (n=5) | falcon-h1+tls 0.4611 CPU s/1000 calls [0.4540-0.4648] (n=5) | TLS difference: ranges do not overlap: falcon-h1+tls higher by 11.1% (medians) |
| host-connect-1k-c1 | TLS | async-host 0.6712 CPU s/1000 calls [0.6644-0.6786] (n=5) | async-host+tls 0.7281 CPU s/1000 calls [0.7196-0.7377] (n=5) | TLS difference: ranges do not overlap: async-host+tls higher by 8.5% (medians) |
| host-connect-1k-c1 | TLS | falcon-h2 0.6835 CPU s/1000 calls [0.6749-0.6891] (n=5) | falcon-h2+tls 0.7390 CPU s/1000 calls [0.7324-0.7660] (n=5) | TLS difference: ranges do not overlap: falcon-h2+tls higher by 8.1% (medians) |
| host-connect-1k-c1 | execution path | falcon-h1 0.4152 CPU s/1000 calls [0.4142-0.4188] (n=5) | falcon-h1-rack 0.5041 CPU s/1000 calls [0.4958-0.5120] (n=5) | execution path difference: ranges do not overlap: falcon-h1-rack higher by 21.4% (medians) |
| host-connect-1k-c1 | execution path | falcon-h1+tls 0.4611 CPU s/1000 calls [0.4540-0.4648] (n=5) | falcon-h1-rack+tls 0.5436 CPU s/1000 calls [0.5398-0.5502] (n=5) | execution path difference: ranges do not overlap: falcon-h1-rack+tls higher by 17.9% (medians) |
| host-connect-1k-c8 | TLS | falcon-h2 0.5251 CPU s/1000 calls [0.5140-0.5379] (n=5) | falcon-h2+tls 0.5762 CPU s/1000 calls [0.5623-0.5938] (n=5) | TLS difference: ranges do not overlap: falcon-h2+tls higher by 9.7% (medians) |
| host-connect-1k-c8 | TLS | falcon-h1-rack 0.3998 CPU s/1000 calls [0.3877-0.4104] (n=5) | falcon-h1-rack+tls 0.4336 CPU s/1000 calls [0.4261-0.4448] (n=5) | TLS difference: ranges do not overlap: falcon-h1-rack+tls higher by 8.5% (medians) |
| host-connect-1k-c8 | TLS | falcon-h1 0.3307 CPU s/1000 calls [0.3273-0.3363] (n=5) | falcon-h1+tls 0.3625 CPU s/1000 calls [0.3536-0.3746] (n=5) | TLS difference: ranges do not overlap: falcon-h1+tls higher by 9.6% (medians) |
| host-connect-1k-c8 | TLS | async-host 0.5182 CPU s/1000 calls [0.5143-0.5277] (n=5) | async-host+tls 0.5672 CPU s/1000 calls [0.5523-0.5715] (n=5) | TLS difference: ranges do not overlap: async-host+tls higher by 9.4% (medians) |
| host-connect-1k-c8 | execution path | falcon-h1 0.3307 CPU s/1000 calls [0.3273-0.3363] (n=5) | falcon-h1-rack 0.3998 CPU s/1000 calls [0.3877-0.4104] (n=5) | execution path difference: ranges do not overlap: falcon-h1-rack higher by 20.9% (medians) |
| host-connect-1k-c8 | execution path | falcon-h1+tls 0.3625 CPU s/1000 calls [0.3536-0.3746] (n=5) | falcon-h1-rack+tls 0.4336 CPU s/1000 calls [0.4261-0.4448] (n=5) | execution path difference: ranges do not overlap: falcon-h1-rack+tls higher by 19.6% (medians) |
| host-connect-1k-c64 | TLS | async-host 0.5808 CPU s/1000 calls [0.5792-0.5955] (n=5) | async-host+tls 0.6285 CPU s/1000 calls [0.6170-0.6342] (n=5) | TLS difference: ranges do not overlap: async-host+tls higher by 8.2% (medians) |
| host-connect-1k-c64 | TLS | falcon-h1-rack 0.4987 CPU s/1000 calls [0.4235-0.5081] (n=5) | falcon-h1-rack+tls 0.4780 CPU s/1000 calls [0.4601-0.5099] (n=5) | within the observed spread |
| host-connect-1k-c64 | TLS | falcon-h2 0.6046 CPU s/1000 calls [0.5835-0.6080] (n=5) | falcon-h2+tls 0.6292 CPU s/1000 calls [0.6235-0.6393] (n=5) | TLS difference: ranges do not overlap: falcon-h2+tls higher by 4.1% (medians) |
| host-connect-1k-c64 | TLS | falcon-h1 0.3341 CPU s/1000 calls [0.3297-0.3372] (n=5) | falcon-h1+tls 0.3724 CPU s/1000 calls [0.3624-0.3776] (n=5) | TLS difference: ranges do not overlap: falcon-h1+tls higher by 11.5% (medians) |
| host-connect-1k-c64 | execution path | falcon-h1 0.3341 CPU s/1000 calls [0.3297-0.3372] (n=5) | falcon-h1-rack 0.4987 CPU s/1000 calls [0.4235-0.5081] (n=5) | execution path difference: ranges do not overlap: falcon-h1-rack higher by 49.3% (medians) |
| host-connect-1k-c64 | execution path | falcon-h1+tls 0.3724 CPU s/1000 calls [0.3624-0.3776] (n=5) | falcon-h1-rack+tls 0.4780 CPU s/1000 calls [0.4601-0.5099] (n=5) | execution path difference: ranges do not overlap: falcon-h1-rack+tls higher by 28.3% (medians) |
| host-connect-64k-c1 | execution path | falcon-h1 0.5738 CPU s/1000 calls [0.5643-0.5765] (n=3) | falcon-h1-rack 0.6757 CPU s/1000 calls [0.6704-0.6846] (n=3) | execution path difference: ranges do not overlap: falcon-h1-rack higher by 17.8% (medians) |
| host-connect-64k-c8 | execution path | falcon-h1 0.4692 CPU s/1000 calls [0.4659-0.4828] (n=3) | falcon-h1-rack 0.5829 CPU s/1000 calls [0.5677-0.5877] (n=3) | execution path difference: ranges do not overlap: falcon-h1-rack higher by 24.2% (medians) |
| host-connect-64k-c64 | execution path | falcon-h1 0.4893 CPU s/1000 calls [0.4842-0.5056] (n=3) | falcon-h1-rack 0.6375 CPU s/1000 calls [0.6261-1.0122] (n=3) | execution path difference: ranges do not overlap: falcon-h1-rack higher by 30.3% (medians) |
| host-connect-1m-c1 | execution path | falcon-h1 2.7104 CPU s/1000 calls [2.6836-2.7423] (n=3) | falcon-h1-rack 2.9363 CPU s/1000 calls [2.8806-2.9603] (n=3) | execution path difference: ranges do not overlap: falcon-h1-rack higher by 8.3% (medians) |
| host-connect-1m-c8 | execution path | falcon-h1 2.8513 CPU s/1000 calls [2.8501-2.8579] (n=3) | falcon-h1-rack 3.4285 CPU s/1000 calls [3.2233-3.9445] (n=3) | execution path difference: ranges do not overlap: falcon-h1-rack higher by 20.2% (medians) |
| host-grpc-1k-c1 | TLS | falcon-h2 1.0267 CPU s/1000 calls [1.0225-1.0273] (n=3) | falcon-h2+tls 1.0982 CPU s/1000 calls [1.0975-1.1110] (n=3) | TLS difference: ranges do not overlap: falcon-h2+tls higher by 7.0% (medians) |
| host-grpc-1k-c1 | TLS | async-host 0.9864 CPU s/1000 calls [0.9853-1.0075] (n=3) | async-host+tls 1.0655 CPU s/1000 calls [1.0644-1.0873] (n=3) | TLS difference: ranges do not overlap: async-host+tls higher by 8.0% (medians) |
| host-grpc-1k-c8 | TLS | falcon-h2 0.8116 CPU s/1000 calls [0.8081-0.8163] (n=3) | falcon-h2+tls 0.8626 CPU s/1000 calls [0.8591-0.8737] (n=3) | TLS difference: ranges do not overlap: falcon-h2+tls higher by 6.3% (medians) |
| host-grpc-1k-c8 | TLS | async-host 0.7846 CPU s/1000 calls [0.7569-0.7854] (n=3) | async-host+tls 0.8289 CPU s/1000 calls [0.8049-0.8408] (n=3) | TLS difference: ranges do not overlap: async-host+tls higher by 5.6% (medians) |
| host-grpc-1k-c64 | TLS | falcon-h2 0.8635 CPU s/1000 calls [0.8543-0.8685] (n=3) | falcon-h2+tls 0.8914 CPU s/1000 calls [0.8874-0.9132] (n=3) | TLS difference: ranges do not overlap: falcon-h2+tls higher by 3.2% (medians) |
| host-grpc-1k-c64 | TLS | async-host 0.8241 CPU s/1000 calls [0.8158-0.8387] (n=3) | async-host+tls 0.8881 CPU s/1000 calls [0.8472-0.9018] (n=3) | TLS difference: ranges do not overlap: async-host+tls higher by 7.8% (medians) |
| host-fresh-connect-1k-c1 | TLS | async-host 1.4310 CPU s/1000 calls [1.4145-1.4568] (n=3) | async-host+tls 2.0669 CPU s/1000 calls [2.0514-2.0703] (n=3) | TLS difference: ranges do not overlap: async-host+tls higher by 44.4% (medians) |
| host-fresh-connect-1k-c1 | TLS | falcon-h1-rack 0.8286 CPU s/1000 calls [0.8110-0.8400] (n=3) | falcon-h1-rack+tls 1.4192 CPU s/1000 calls [1.3994-1.4234] (n=3) | TLS difference: ranges do not overlap: falcon-h1-rack+tls higher by 71.3% (medians) |
| host-fresh-connect-1k-c1 | TLS | falcon-h2 1.4878 CPU s/1000 calls [1.4650-1.5029] (n=3) | falcon-h2+tls 2.1468 CPU s/1000 calls [2.1037-2.1923] (n=3) | TLS difference: ranges do not overlap: falcon-h2+tls higher by 44.3% (medians) |
| host-fresh-connect-1k-c1 | TLS | falcon-h1 0.7399 CPU s/1000 calls [0.7336-0.7439] (n=3) | falcon-h1+tls 1.3200 CPU s/1000 calls [1.3133-1.3241] (n=3) | TLS difference: ranges do not overlap: falcon-h1+tls higher by 78.4% (medians) |
| host-fresh-connect-1k-c1 | execution path | falcon-h1 0.7399 CPU s/1000 calls [0.7336-0.7439] (n=3) | falcon-h1-rack 0.8286 CPU s/1000 calls [0.8110-0.8400] (n=3) | execution path difference: ranges do not overlap: falcon-h1-rack higher by 12.0% (medians) |
| host-fresh-connect-1k-c1 | execution path | falcon-h1+tls 1.3200 CPU s/1000 calls [1.3133-1.3241] (n=3) | falcon-h1-rack+tls 1.4192 CPU s/1000 calls [1.3994-1.4234] (n=3) | execution path difference: ranges do not overlap: falcon-h1-rack+tls higher by 7.5% (medians) |
| host-fresh-connect-1k-c8 | TLS | falcon-h1 0.7076 CPU s/1000 calls [0.6996-0.7145] (n=3) | falcon-h1+tls 1.1715 CPU s/1000 calls [1.1500-1.1830] (n=3) | TLS difference: ranges do not overlap: falcon-h1+tls higher by 65.6% (medians) |
| host-fresh-connect-1k-c8 | TLS | falcon-h2 1.5241 CPU s/1000 calls [1.4685-1.5478] (n=3) | falcon-h2+tls 2.0935 CPU s/1000 calls [2.0447-2.1458] (n=3) | TLS difference: ranges do not overlap: falcon-h2+tls higher by 37.4% (medians) |
| host-fresh-connect-1k-c8 | TLS | async-host 1.4264 CPU s/1000 calls [1.3999-1.4422] (n=3) | async-host+tls 2.0007 CPU s/1000 calls [1.9774-2.0343] (n=3) | TLS difference: ranges do not overlap: async-host+tls higher by 40.3% (medians) |
| host-fresh-connect-1k-c8 | TLS | falcon-h1-rack 0.8557 CPU s/1000 calls [0.8387-0.8728] (n=3) | falcon-h1-rack+tls 1.3526 CPU s/1000 calls [1.3316-1.3772] (n=3) | TLS difference: ranges do not overlap: falcon-h1-rack+tls higher by 58.1% (medians) |
| host-fresh-connect-1k-c8 | execution path | falcon-h1 0.7076 CPU s/1000 calls [0.6996-0.7145] (n=3) | falcon-h1-rack 0.8557 CPU s/1000 calls [0.8387-0.8728] (n=3) | execution path difference: ranges do not overlap: falcon-h1-rack higher by 20.9% (medians) |
| host-fresh-connect-1k-c8 | execution path | falcon-h1+tls 1.1715 CPU s/1000 calls [1.1500-1.1830] (n=3) | falcon-h1-rack+tls 1.3526 CPU s/1000 calls [1.3316-1.3772] (n=3) | execution path difference: ranges do not overlap: falcon-h1-rack+tls higher by 15.5% (medians) |
| host-fresh-grpc-1k-c1 | TLS | falcon-h2 1.8521 CPU s/1000 calls [1.7717-1.8524] (n=3) | falcon-h2+tls 2.5546 CPU s/1000 calls [2.5391-2.6012] (n=3) | TLS difference: ranges do not overlap: falcon-h2+tls higher by 37.9% (medians) |
| host-fresh-grpc-1k-c1 | TLS | async-host 1.7795 CPU s/1000 calls [1.7423-1.7857] (n=3) | async-host+tls 2.4427 CPU s/1000 calls [2.4415-2.4641] (n=3) | TLS difference: ranges do not overlap: async-host+tls higher by 37.3% (medians) |
| host-fresh-grpc-1k-c8 | TLS | falcon-h2 1.8177 CPU s/1000 calls [1.8167-1.8795] (n=3) | falcon-h2+tls 2.4808 CPU s/1000 calls [2.4441-2.4815] (n=3) | TLS difference: ranges do not overlap: falcon-h2+tls higher by 36.5% (medians) |
| host-fresh-grpc-1k-c8 | TLS | async-host 1.7540 CPU s/1000 calls [1.7382-1.7715] (n=3) | async-host+tls 2.3349 CPU s/1000 calls [2.2846-2.3706] (n=3) | TLS difference: ranges do not overlap: async-host+tls higher by 33.1% (medians) |
| host-yjit-connect-1k-c1 | execution path | falcon-h1 0.2602 CPU s/1000 calls [0.2580-0.2617] (n=3) | falcon-h1-rack 0.3179 CPU s/1000 calls [0.3141-0.3219] (n=3) | execution path difference: ranges do not overlap: falcon-h1-rack higher by 22.2% (medians) |
| host-yjit-connect-1k-c8 | execution path | falcon-h1 0.2038 CPU s/1000 calls [0.2030-0.2062] (n=3) | falcon-h1-rack 0.2594 CPU s/1000 calls [0.2539-0.2609] (n=3) | execution path difference: ranges do not overlap: falcon-h1-rack higher by 27.3% (medians) |

Host groups attribute on server CPU per 1,000 calls (CPU s/1000 calls); their other metrics are exploratory. HTTP/1.1 against HTTP/2 is a whole-pairing comparison, never attributed to a narrower component.

### Connection evidence

| Group | Entry | Evidence | Status | Connections accepted | Opened in window | Calls never on the wire |
| --- | --- | --- | --- | --- | --- | --- |
| host-connect-16b-c1 | falcon-h1 | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-connect-16b-c1 | falcon-h1-rack | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-connect-16b-c1 | async-host | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-connect-16b-c1 | falcon-h2 | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-connect-16b-c1 | go:h1-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-connect-16b-c1 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-connect-16b-c8 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-connect-16b-c8 | go:h1-plain-pooled | port-paired | {"passed" => 3} | [8, 8, 8] | [0, 0, 0] | 0 |
| host-connect-16b-c8 | falcon-h1 | driver-side | {"passed" => 3} | [8, 8, 8] | [0, 0, 0] | 0 |
| host-connect-16b-c8 | falcon-h2 | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-connect-16b-c8 | async-host | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-connect-16b-c8 | falcon-h1-rack | driver-side | {"passed" => 3} | [8, 8, 8] | [0, 0, 0] | 0 |
| host-connect-16b-c64 | async-host | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-connect-16b-c64 | falcon-h1-rack | driver-side | {"passed" => 3} | [64, 64, 64] | [0, 0, 0] | 0 |
| host-connect-16b-c64 | falcon-h2 | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-connect-16b-c64 | go:h1-plain-pooled | port-paired | {"passed" => 3} | [64, 64, 64] | [0, 0, 0] | 0 |
| host-connect-16b-c64 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-connect-16b-c64 | falcon-h1 | driver-side | {"passed" => 3} | [64, 64, 64] | [0, 0, 0] | 0 |
| host-connect-1k-c1 | go:h1-tls-pooled | port-paired | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| host-connect-1k-c1 | falcon-h1 | driver-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| host-connect-1k-c1 | falcon-h2 | driver-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| host-connect-1k-c1 | go:h2-plain-pooled | port-paired | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| host-connect-1k-c1 | async-host | driver-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| host-connect-1k-c1 | falcon-h1-rack+tls | driver-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| host-connect-1k-c1 | falcon-h1+tls | driver-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| host-connect-1k-c1 | go:h2-tls-pooled | port-paired | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| host-connect-1k-c1 | go:h1-plain-pooled | port-paired | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| host-connect-1k-c1 | falcon-h1-rack | driver-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| host-connect-1k-c1 | async-host+tls | driver-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| host-connect-1k-c1 | falcon-h2+tls | driver-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| host-connect-1k-c8 | go:h2-plain-pooled | port-paired | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| host-connect-1k-c8 | falcon-h2+tls | driver-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| host-connect-1k-c8 | async-host | driver-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| host-connect-1k-c8 | falcon-h1-rack+tls | driver-side | {"passed" => 5} | [8, 8, 8, 8, 8] | [0, 0, 0, 0, 0] | 0 |
| host-connect-1k-c8 | go:h2-tls-pooled | port-paired | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| host-connect-1k-c8 | falcon-h1-rack | driver-side | {"passed" => 5} | [8, 8, 8, 8, 8] | [0, 0, 0, 0, 0] | 0 |
| host-connect-1k-c8 | falcon-h1+tls | driver-side | {"passed" => 5} | [8, 8, 8, 8, 8] | [0, 0, 0, 0, 0] | 0 |
| host-connect-1k-c8 | falcon-h1 | driver-side | {"passed" => 5} | [8, 8, 8, 8, 8] | [0, 0, 0, 0, 0] | 0 |
| host-connect-1k-c8 | async-host+tls | driver-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| host-connect-1k-c8 | go:h1-plain-pooled | port-paired | {"passed" => 5} | [8, 8, 8, 8, 8] | [0, 0, 0, 0, 0] | 0 |
| host-connect-1k-c8 | go:h1-tls-pooled | port-paired | {"passed" => 5} | [8, 8, 8, 8, 8] | [0, 0, 0, 0, 0] | 0 |
| host-connect-1k-c8 | falcon-h2 | driver-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| host-connect-1k-c64 | async-host+tls | driver-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| host-connect-1k-c64 | falcon-h1 | driver-side | {"passed" => 5} | [64, 64, 64, 64, 64] | [0, 0, 0, 0, 0] | 0 |
| host-connect-1k-c64 | falcon-h1-rack+tls | driver-side | {"passed" => 5} | [64, 64, 64, 64, 64] | [0, 0, 0, 0, 0] | 0 |
| host-connect-1k-c64 | go:h2-tls-pooled | port-paired | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| host-connect-1k-c64 | go:h1-tls-pooled | port-paired | {"passed" => 5} | [64, 64, 64, 64, 64] | [0, 0, 0, 0, 0] | 0 |
| host-connect-1k-c64 | go:h1-plain-pooled | port-paired | {"passed" => 5} | [64, 64, 64, 64, 64] | [0, 0, 0, 0, 0] | 0 |
| host-connect-1k-c64 | falcon-h1-rack | driver-side | {"passed" => 5} | [64, 64, 64, 64, 64] | [0, 0, 0, 0, 0] | 0 |
| host-connect-1k-c64 | falcon-h2+tls | driver-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| host-connect-1k-c64 | falcon-h2 | driver-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| host-connect-1k-c64 | go:h2-plain-pooled | port-paired | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| host-connect-1k-c64 | async-host | driver-side | {"passed" => 5} | [1, 1, 1, 1, 1] | [0, 0, 0, 0, 0] | 0 |
| host-connect-1k-c64 | falcon-h1+tls | driver-side | {"passed" => 5} | [64, 64, 64, 64, 64] | [0, 0, 0, 0, 0] | 0 |
| host-connect-64k-c1 | go:h1-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-connect-64k-c1 | falcon-h1 | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-connect-64k-c1 | falcon-h2 | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-connect-64k-c1 | falcon-h1-rack | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-connect-64k-c1 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-connect-64k-c1 | async-host | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-connect-64k-c8 | falcon-h1 | driver-side | {"passed" => 3} | [8, 8, 8] | [0, 0, 0] | 0 |
| host-connect-64k-c8 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-connect-64k-c8 | falcon-h2 | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-connect-64k-c8 | falcon-h1-rack | driver-side | {"passed" => 3} | [8, 8, 8] | [0, 0, 0] | 0 |
| host-connect-64k-c8 | async-host | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-connect-64k-c8 | go:h1-plain-pooled | port-paired | {"passed" => 3} | [8, 8, 8] | [0, 0, 0] | 0 |
| host-connect-64k-c64 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-connect-64k-c64 | async-host | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-connect-64k-c64 | go:h1-plain-pooled | port-paired | {"passed" => 3} | [64, 64, 64] | [0, 0, 0] | 0 |
| host-connect-64k-c64 | falcon-h1-rack | driver-side | {"passed" => 3} | [64, 64, 64] | [0, 0, 0] | 0 |
| host-connect-64k-c64 | falcon-h1 | driver-side | {"passed" => 3} | [64, 64, 64] | [0, 0, 0] | 0 |
| host-connect-64k-c64 | falcon-h2 | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-connect-1m-c1 | falcon-h1-rack | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-connect-1m-c1 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-connect-1m-c1 | falcon-h1 | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-connect-1m-c1 | go:h1-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-connect-1m-c1 | falcon-h2 | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-connect-1m-c1 | async-host | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-connect-1m-c8 | falcon-h2 | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-connect-1m-c8 | falcon-h1 | driver-side | {"passed" => 3} | [8, 8, 8] | [0, 0, 0] | 0 |
| host-connect-1m-c8 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-connect-1m-c8 | falcon-h1-rack | driver-side | {"passed" => 3} | [8, 8, 8] | [0, 0, 0] | 0 |
| host-connect-1m-c8 | async-host | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-connect-1m-c8 | go:h1-plain-pooled | port-paired | {"passed" => 3} | [8, 8, 8] | [0, 0, 0] | 0 |
| host-grpc-16b-c1 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-16b-c1 | falcon-h2 | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-16b-c1 | async-host | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-16b-c8 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-16b-c8 | falcon-h2 | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-16b-c8 | async-host | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-16b-c64 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-16b-c64 | falcon-h2 | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-16b-c64 | async-host | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-1k-c1 | falcon-h2+tls | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-1k-c1 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-1k-c1 | async-host+tls | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-1k-c1 | falcon-h2 | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-1k-c1 | go:h2-tls-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-1k-c1 | async-host | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-1k-c8 | falcon-h2 | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-1k-c8 | async-host | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-1k-c8 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-1k-c8 | go:h2-tls-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-1k-c8 | falcon-h2+tls | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-1k-c8 | async-host+tls | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-1k-c64 | falcon-h2+tls | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-1k-c64 | falcon-h2 | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-1k-c64 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-1k-c64 | async-host+tls | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-1k-c64 | async-host | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-1k-c64 | go:h2-tls-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-64k-c1 | async-host | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-64k-c1 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-64k-c1 | falcon-h2 | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-64k-c8 | falcon-h2 | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-64k-c8 | async-host | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-64k-c8 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-64k-c64 | falcon-h2 | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-64k-c64 | async-host | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-64k-c64 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-1m-c1 | async-host | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-1m-c1 | falcon-h2 | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-1m-c1 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-1m-c8 | async-host | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-1m-c8 | falcon-h2 | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-grpc-1m-c8 | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-fresh-connect-1k-c1 | falcon-h2 | driver-side | {"passed" => 3} | [9900, 9924, 10100] | [6674, 6583, 6776] | 0 |
| host-fresh-connect-1k-c1 | async-host+tls | driver-side | {"passed" => 3} | [6898, 6943, 6973] | [4626, 4636, 4668] | 0 |
| host-fresh-connect-1k-c1 | go:h1-tls-per-call | port-paired | {"passed" => 3} | [14517, 14579, 14518] | [9670, 9751, 9725] | 0 |
| host-fresh-connect-1k-c1 | falcon-h1-rack+tls | driver-side | {"passed" => 3} | [9327, 9271, 9369] | [6196, 6189, 6290] | 0 |
| host-fresh-connect-1k-c1 | go:h2-tls-per-call | port-paired | {"passed" => 3} | [12880, 12794, 12830] | [8642, 8531, 8602] | 0 |
| host-fresh-connect-1k-c1 | go:h2-plain-per-call | port-paired | {"passed" => 3} | [37566, 37460, 37719] | [25098, 25034, 25127] | 0 |
| host-fresh-connect-1k-c1 | falcon-h2+tls | driver-side | {"passed" => 3} | [6665, 6873, 6783] | [4451, 4612, 4546] | 0 |
| host-fresh-connect-1k-c1 | go:h1-plain-per-call | port-paired | {"passed" => 3} | [53325, 53705, 54046] | [35512, 35839, 36220] | 0 |
| host-fresh-connect-1k-c1 | async-host | driver-side | {"passed" => 3} | [10238, 10408, 10315] | [6797, 7015, 6930] | 0 |
| host-fresh-connect-1k-c1 | falcon-h1+tls | driver-side | {"passed" => 3} | [9866, 9788, 9829] | [6588, 6562, 6568] | 0 |
| host-fresh-connect-1k-c1 | falcon-h1 | driver-side | {"passed" => 3} | [19548, 19660, 19526] | [13100, 13193, 13035] | 0 |
| host-fresh-connect-1k-c1 | falcon-h1-rack | driver-side | {"passed" => 3} | [18002, 18193, 17691] | [11988, 12245, 11801] | 0 |
| host-fresh-connect-1k-c8 | falcon-h1+tls | driver-side | {"passed" => 3} | [12915, 12939, 12737] | [8540, 8693, 8458] | 0 |
| host-fresh-connect-1k-c8 | go:h2-tls-per-call | port-paired | {"passed" => 3} | [40004, 40483, 40092] | [26841, 27075, 26977] | 0 |
| host-fresh-connect-1k-c8 | falcon-h2+tls | driver-side | {"passed" => 3} | [7270, 7148, 7037] | [4890, 4778, 4659] | 0 |
| host-fresh-connect-1k-c8 | async-host+tls | driver-side | {"passed" => 3} | [7609, 7421, 7399] | [5055, 4999, 4914] | 0 |
| host-fresh-connect-1k-c8 | go:h2-plain-per-call | port-paired | {"passed" => 3} | [110847, 110539, 109765] | [75210, 74845, 74311] | 0 |
| host-fresh-connect-1k-c8 | falcon-h1 | driver-side | {"passed" => 3} | [21524, 21225, 21099] | [14315, 14156, 14025] | 0 |
| host-fresh-connect-1k-c8 | go:h1-plain-per-call | port-paired | {"passed" => 3} | [169116, 168555, 171102] | [113242, 114512, 115156] | 0 |
| host-fresh-connect-1k-c8 | falcon-h1-rack | driver-side | {"passed" => 3} | [17474, 18120, 17828] | [11474, 11938, 11720] | 0 |
| host-fresh-connect-1k-c8 | go:h1-tls-per-call | port-paired | {"passed" => 3} | [46203, 45197, 45622] | [31296, 31083, 30622] | 0 |
| host-fresh-connect-1k-c8 | async-host | driver-side | {"passed" => 3} | [10402, 10757, 10496] | [6941, 7153, 7018] | 0 |
| host-fresh-connect-1k-c8 | falcon-h2 | driver-side | {"passed" => 3} | [9947, 9616, 10202] | [6566, 6467, 6816] | 0 |
| host-fresh-connect-1k-c8 | falcon-h1-rack+tls | driver-side | {"passed" => 3} | [11386, 11113, 10783] | [7515, 7408, 7265] | 0 |
| host-fresh-grpc-1k-c1 | go:h2-plain-per-call | port-paired | {"passed" => 3} | [41134, 41243, 41472] | [27236, 27569, 27633] | 0 |
| host-fresh-grpc-1k-c1 | falcon-h2+tls | driver-side | {"passed" => 3} | [5673, 5755, 5689] | [3756, 3840, 3821] | 0 |
| host-fresh-grpc-1k-c1 | falcon-h2 | driver-side | {"passed" => 3} | [8338, 8062, 7997] | [5613, 5379, 5326] | 0 |
| host-fresh-grpc-1k-c1 | go:h2-tls-per-call | port-paired | {"passed" => 3} | [13007, 13152, 12608] | [8668, 8787, 8384] | 0 |
| host-fresh-grpc-1k-c1 | async-host+tls | driver-side | {"passed" => 3} | [5840, 5842, 5849] | [3904, 3907, 3916] | 0 |
| host-fresh-grpc-1k-c1 | async-host | driver-side | {"passed" => 3} | [8365, 8352, 8495] | [5585, 5572, 5710] | 0 |
| host-fresh-grpc-1k-c8 | go:h2-tls-per-call | port-paired | {"passed" => 3} | [41064, 41228, 40649] | [27655, 27591, 27577] | 0 |
| host-fresh-grpc-1k-c8 | falcon-h2+tls | driver-side | {"passed" => 3} | [6061, 6077, 6146] | [4032, 4033, 4093] | 0 |
| host-fresh-grpc-1k-c8 | async-host | driver-side | {"passed" => 3} | [8580, 8422, 8488] | [5757, 5618, 5704] | 0 |
| host-fresh-grpc-1k-c8 | falcon-h2 | driver-side | {"passed" => 3} | [8224, 7911, 8187] | [5503, 5325, 5512] | 0 |
| host-fresh-grpc-1k-c8 | go:h2-plain-per-call | port-paired | {"passed" => 3} | [116104, 113263, 113421] | [78275, 75738, 76719] | 0 |
| host-fresh-grpc-1k-c8 | async-host+tls | driver-side | {"passed" => 3} | [6327, 6452, 6536] | [4221, 4283, 4378] | 0 |
| host-yjit-connect-1k-c1 | falcon-h1 | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-yjit-connect-1k-c1 | falcon-h1-rack | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-yjit-connect-1k-c1 | async-host | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-yjit-connect-1k-c1 | falcon-h2 | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-yjit-connect-1k-c8 | falcon-h1-rack | driver-side | {"passed" => 3} | [8, 8, 8] | [0, 0, 0] | 0 |
| host-yjit-connect-1k-c8 | falcon-h2 | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-yjit-connect-1k-c8 | async-host | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-yjit-connect-1k-c8 | falcon-h1 | driver-side | {"passed" => 3} | [8, 8, 8] | [0, 0, 0] | 0 |
| host-yjit-grpc-1k-c1 | async-host | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-yjit-grpc-1k-c1 | falcon-h2 | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-yjit-grpc-1k-c8 | async-host | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| host-yjit-grpc-1k-c8 | falcon-h2 | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |

Server-side evidence cannot detect a swap between two overlapping per-call calls, since a Ruby client cannot report its local port (contract R1).

Driver-side evidence (the Falcon and host groups) builds connections from the Go driver's dials, each per-call dial naming its call; host groups also check the host's lifetime request total against the driver's on-wire calls. It never reads the host's accepts (contract R5).

### Resource intervals

| Group | Role | Sides | Largest start skew | Largest end skew | Widest read |
| --- | --- | --- | --- | --- | --- |
| host-connect-16b-c1 | client | 18 | 0.347 ms | 0.419 ms | 0.004 ms |
| host-connect-16b-c1 | server | 18 | 0.780 ms | 2.154 ms | 0.615 ms |
| host-connect-16b-c8 | client | 18 | 0.836 ms | 0.857 ms | 0.004 ms |
| host-connect-16b-c8 | server | 18 | 105.068 ms | 2.685 ms | 0.045 ms |
| host-connect-16b-c64 | client | 18 | 0.941 ms | 0.921 ms | 0.004 ms |
| host-connect-16b-c64 | server | 18 | 102.914 ms | 55.228 ms | 0.041 ms |
| host-connect-1k-c1 | client | 60 | 2.260 ms | 0.905 ms | 0.099 ms |
| host-connect-1k-c1 | server | 60 | 13.864 ms | 1.079 ms | 0.041 ms |
| host-connect-1k-c8 | client | 60 | 2.186 ms | 2.593 ms | 5.180 ms |
| host-connect-1k-c8 | server | 60 | 112.621 ms | 3.899 ms | 1.495 ms |
| host-connect-1k-c64 | client | 60 | 0.911 ms | 1.004 ms | 0.271 ms |
| host-connect-1k-c64 | server | 60 | 111.478 ms | 28.759 ms | 1.224 ms |
| host-connect-64k-c1 | client | 18 | 0.588 ms | 0.398 ms | 0.012 ms |
| host-connect-64k-c1 | server | 18 | 1.517 ms | 1.085 ms | 0.041 ms |
| host-connect-64k-c8 | client | 18 | 0.999 ms | 0.673 ms | 0.518 ms |
| host-connect-64k-c8 | server | 18 | 101.411 ms | 3.238 ms | 0.841 ms |
| host-connect-64k-c64 | client | 18 | 0.695 ms | 0.781 ms | 0.009 ms |
| host-connect-64k-c64 | server | 18 | 111.097 ms | 41.487 ms | 0.042 ms |
| host-connect-1m-c1 | client | 18 | 0.532 ms | 0.891 ms | 0.016 ms |
| host-connect-1m-c1 | server | 18 | 8.167 ms | 3.853 ms | 0.091 ms |
| host-connect-1m-c8 | client | 18 | 1.965 ms | 0.934 ms | 0.016 ms |
| host-connect-1m-c8 | server | 18 | 103.146 ms | 18.448 ms | 0.077 ms |
| host-grpc-16b-c1 | client | 9 | 0.312 ms | 0.381 ms | 0.003 ms |
| host-grpc-16b-c1 | server | 9 | 1.055 ms | 1.059 ms | 0.048 ms |
| host-grpc-16b-c8 | client | 9 | 1.166 ms | 0.339 ms | 2.319 ms |
| host-grpc-16b-c8 | server | 9 | 103.832 ms | 4.208 ms | 0.050 ms |
| host-grpc-16b-c64 | client | 9 | 1.290 ms | 0.599 ms | 0.004 ms |
| host-grpc-16b-c64 | server | 9 | 101.018 ms | 37.062 ms | 0.036 ms |
| host-grpc-1k-c1 | client | 18 | 0.367 ms | 3.139 ms | 0.008 ms |
| host-grpc-1k-c1 | server | 18 | 2.569 ms | 1.251 ms | 0.042 ms |
| host-grpc-1k-c8 | client | 18 | 1.097 ms | 1.014 ms | 0.007 ms |
| host-grpc-1k-c8 | server | 18 | 110.932 ms | 5.088 ms | 0.044 ms |
| host-grpc-1k-c64 | client | 18 | 1.485 ms | 0.645 ms | 0.003 ms |
| host-grpc-1k-c64 | server | 18 | 103.792 ms | 43.556 ms | 0.044 ms |
| host-grpc-64k-c1 | client | 9 | 0.121 ms | 1.789 ms | 0.004 ms |
| host-grpc-64k-c1 | server | 9 | 1.309 ms | 1.666 ms | 0.051 ms |
| host-grpc-64k-c8 | client | 9 | 0.385 ms | 0.764 ms | 0.009 ms |
| host-grpc-64k-c8 | server | 9 | 101.596 ms | 9.699 ms | 0.048 ms |
| host-grpc-64k-c64 | client | 9 | 0.770 ms | 0.928 ms | 0.008 ms |
| host-grpc-64k-c64 | server | 9 | 100.932 ms | 68.227 ms | 0.048 ms |
| host-grpc-1m-c1 | client | 9 | 0.940 ms | 0.633 ms | 0.004 ms |
| host-grpc-1m-c1 | server | 9 | 15.292 ms | 12.167 ms | 0.092 ms |
| host-grpc-1m-c8 | client | 9 | 0.728 ms | 2.186 ms | 0.012 ms |
| host-grpc-1m-c8 | server | 9 | 101.288 ms | 55.020 ms | 0.040 ms |
| host-fresh-connect-1k-c1 | client | 36 | 0.637 ms | 1.833 ms | 0.012 ms |
| host-fresh-connect-1k-c1 | server | 36 | 29.881 ms | 2.665 ms | 0.046 ms |
| host-fresh-connect-1k-c8 | client | 36 | 8.777 ms | 0.904 ms | 1.557 ms |
| host-fresh-connect-1k-c8 | server | 36 | 100.859 ms | 11.986 ms | 0.046 ms |
| host-fresh-grpc-1k-c1 | client | 18 | 0.953 ms | 11.377 ms | 0.054 ms |
| host-fresh-grpc-1k-c1 | server | 18 | 75.367 ms | 5.172 ms | 0.051 ms |
| host-fresh-grpc-1k-c8 | client | 18 | 2.198 ms | 2.060 ms | 0.013 ms |
| host-fresh-grpc-1k-c8 | server | 18 | 100.949 ms | 14.332 ms | 0.044 ms |
| host-yjit-connect-1k-c1 | client | 12 | 0.214 ms | 0.291 ms | 0.003 ms |
| host-yjit-connect-1k-c1 | server | 12 | 0.694 ms | 0.485 ms | 0.046 ms |
| host-yjit-connect-1k-c8 | client | 12 | 0.425 ms | 0.629 ms | 0.003 ms |
| host-yjit-connect-1k-c8 | server | 12 | 100.909 ms | 1.682 ms | 0.058 ms |
| host-yjit-grpc-1k-c1 | client | 6 | 0.243 ms | 0.202 ms | 0.003 ms |
| host-yjit-grpc-1k-c1 | server | 6 | 1.900 ms | 0.941 ms | 0.043 ms |
| host-yjit-grpc-1k-c8 | client | 6 | 0.291 ms | 0.223 ms | 0.003 ms |
| host-yjit-grpc-1k-c8 | server | 6 | 101.217 ms | 2.566 ms | 0.049 ms |

Each side reads its CPU clock, GC counters and own counters at both window marks in one bracket and places them at the bracket's midpoint; skew is that point minus the nominal boundary.

### Failures

None.

## Elapsed time

| Ruby | Group | Elapsed | Median per run |
| --- | --- | --- | --- |
| 3.4.12 | host-connect-16b-c1 | 299.3 s | 16.7 s |
| 3.4.12 | host-connect-16b-c8 | 307.6 s | 16.8 s |
| 3.4.12 | host-connect-16b-c64 | 313.1 s | 16.8 s |
| 3.4.12 | host-connect-1k-c1 | 996.8 s | 16.7 s |
| 3.4.12 | host-connect-1k-c8 | 1020.0 s | 16.8 s |
| 3.4.12 | host-connect-1k-c64 | 1037.9 s | 16.8 s |
| 3.4.12 | host-connect-64k-c1 | 298.1 s | 16.6 s |
| 3.4.12 | host-connect-64k-c8 | 301.3 s | 16.7 s |
| 3.4.12 | host-connect-64k-c64 | 302.3 s | 16.7 s |
| 3.4.12 | host-connect-1m-c1 | 297.2 s | 16.7 s |
| 3.4.12 | host-connect-1m-c8 | 297.5 s | 16.7 s |
| 3.4.12 | host-grpc-16b-c1 | 149.1 s | 16.6 s |
| 3.4.12 | host-grpc-16b-c8 | 152.5 s | 16.7 s |
| 3.4.12 | host-grpc-16b-c64 | 154.4 s | 16.7 s |
| 3.4.12 | host-grpc-1k-c1 | 297.9 s | 16.6 s |
| 3.4.12 | host-grpc-1k-c8 | 303.1 s | 16.7 s |
| 3.4.12 | host-grpc-1k-c64 | 306.5 s | 16.7 s |
| 3.4.12 | host-grpc-64k-c1 | 148.4 s | 16.6 s |
| 3.4.12 | host-grpc-64k-c8 | 149.0 s | 16.6 s |
| 3.4.12 | host-grpc-64k-c64 | 149.1 s | 16.6 s |
| 3.4.12 | host-grpc-1m-c1 | 148.5 s | 16.7 s |
| 3.4.12 | host-grpc-1m-c8 | 148.5 s | 16.7 s |
| 3.4.12 | host-fresh-connect-1k-c1 | 595.7 s | 16.6 s |
| 3.4.12 | host-fresh-connect-1k-c8 | 602.8 s | 16.7 s |
| 3.4.12 | host-fresh-grpc-1k-c1 | 297.1 s | 16.6 s |
| 3.4.12 | host-fresh-grpc-1k-c8 | 300.0 s | 16.6 s |
| 3.4.12 | host-yjit-connect-1k-c1 | 201.2 s | 16.8 s |
| 3.4.12 | host-yjit-connect-1k-c8 | 202.1 s | 16.8 s |
| 3.4.12 | host-yjit-grpc-1k-c1 | 100.3 s | 16.7 s |
| 3.4.12 | host-yjit-grpc-1k-c8 | 100.4 s | 16.7 s |
| 4.0.9 | host-connect-16b-c1 | 299.1 s | 16.6 s |
| 4.0.9 | host-connect-16b-c8 | 307.1 s | 16.8 s |
| 4.0.9 | host-connect-16b-c64 | 313.9 s | 16.8 s |
| 4.0.9 | host-connect-1k-c1 | 996.8 s | 16.6 s |
| 4.0.9 | host-connect-1k-c8 | 1020.7 s | 16.8 s |
| 4.0.9 | host-connect-1k-c64 | 1037.4 s | 16.8 s |
| 4.0.9 | host-connect-64k-c1 | 298.1 s | 16.6 s |
| 4.0.9 | host-connect-64k-c8 | 301.5 s | 16.7 s |
| 4.0.9 | host-connect-64k-c64 | 302.2 s | 16.7 s |
| 4.0.9 | host-connect-1m-c1 | 297.3 s | 16.7 s |
| 4.0.9 | host-connect-1m-c8 | 297.5 s | 16.7 s |
| 4.0.9 | host-grpc-16b-c1 | 149.2 s | 16.6 s |
| 4.0.9 | host-grpc-16b-c8 | 152.6 s | 16.7 s |
| 4.0.9 | host-grpc-16b-c64 | 154.3 s | 16.7 s |
| 4.0.9 | host-grpc-1k-c1 | 298.2 s | 16.6 s |
| 4.0.9 | host-grpc-1k-c8 | 303.7 s | 16.7 s |
| 4.0.9 | host-grpc-1k-c64 | 306.6 s | 16.7 s |
| 4.0.9 | host-grpc-64k-c1 | 148.4 s | 16.6 s |
| 4.0.9 | host-grpc-64k-c8 | 148.9 s | 16.6 s |
| 4.0.9 | host-grpc-64k-c64 | 149.2 s | 16.6 s |
| 4.0.9 | host-grpc-1m-c1 | 148.4 s | 16.6 s |
| 4.0.9 | host-grpc-1m-c8 | 148.5 s | 16.6 s |
| 4.0.9 | host-fresh-connect-1k-c1 | 595.6 s | 16.6 s |
| 4.0.9 | host-fresh-connect-1k-c8 | 602.8 s | 16.7 s |
| 4.0.9 | host-fresh-grpc-1k-c1 | 297.1 s | 16.6 s |
| 4.0.9 | host-fresh-grpc-1k-c8 | 300.0 s | 16.6 s |
| 4.0.9 | host-yjit-connect-1k-c1 | 202.0 s | 16.8 s |
| 4.0.9 | host-yjit-connect-1k-c8 | 202.9 s | 16.9 s |
| 4.0.9 | host-yjit-grpc-1k-c1 | 100.5 s | 16.7 s |
| 4.0.9 | host-yjit-grpc-1k-c8 | 100.8 s | 16.8 s |

Ruby 3.4.12 elapsed: 9977.8 s (passed)
Ruby 4.0.9 elapsed: 9981.3 s (passed)
Supervisor elapsed: 19959.1 s
