# Benchmark summary

- Label: phase2-demos; machine: kvm-6vcpu Ryzen 5 5600GT; machine to itself (coordinator-confirmed: no other builds, tests or benchmarks)
- Revision: 9553c5bb08cb68653c030ef41810031188350b08
- CPU: AMD Ryzen 5 5600GT with Radeon Graphics; 6 logical CPUs, 6 physical cores; SMT 0; governor unreadable
- Kernel 6.8.0-147-generic; memory 28738036 kB; load average at start 2.21 1.98 2.13
- Ruby 3.4.12; YJIT off unless a group says otherwise; pinning client 1-2, server 3-4, driver 1-2
- Warm-up 5.0 s, window 10.0 s, drain 35.0 s; rounds 3 (primary 5); seed 1
- Supervisor: passed; 1 groups, 15 runs across 1 Ruby version(s)
- RSS and VmHWM are kernel-reported (proc_pid_status(5) warns they can be inaccurate). Results describe a Ruby variant paired with the fixed Go peer, on this machine only.

## Primary comparisons

This run made 0 primary comparison(s) across 1 Ruby version(s) (3.4.12: 0); phase 1 plans 28 and phase 2 plans 24 across both Rubies. Each Ruby's section lists its own; results from different Rubies never merge.

## Ruby 3.4.12

### Primary comparisons on Ruby 3.4.12

0 primary comparison(s) on this Ruby. A difference is reported only when the two variants' ranges across rounds do not overlap. Range overlap is a descriptive rule, not a significance test. No comparison claims anything below 3 rounds, and a primary comparison below 5 rounds is exploratory, with no finding.

(none)

### Results

Medians across rounds with [minimum-maximum]. p99 needs at least 1000 calls in a run and p99.9 at least 10000; max is each run's slowest call. CPU-contention groups show p50 only and no maximum, CPU, GC or allocation figures. Throughput and latency count the nominal window; CPU, GC and allocations per call count each side's resource interval (see Resource intervals).

#### demo-grpc-web-hosts (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | Host CPU per 1,000 calls | Driver CPU per 1,000 calls | Host allocations per call | Host peak sampled RSS | Host VmHWM | Host checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| falcon-h2 | 3/3 | 11464 [11417-11749] (n=3) | 1146/s [1142-1175] (n=3) | 6848.5 us [6684.7-6881.3] (n=3) | 7929.9 us [7667.7-7995.4] (n=3) | 9306.1 us [8912.9-9437.2] (n=3) | 15794.2 us [11993.1-16711.7] (n=3) | 19373.1 us [19365.4-20217.5] (n=3) | 0.8727 s [0.8509-0.8762] (n=3) | 0.2647 s [0.2622-0.2674] (n=3) | 941.3 [941.1-941.4] (n=3) | 49752 kB [49748-50696] (n=3) | 49896 kB [49748-50416] (n=3) (window) | 957 ns [938-969] (n=3) per call |
| async-host | 3/3 | 11887 [11848-11960] (n=3) | 1189/s [1185-1196] (n=3) | 6553.6 us [6553.6-6619.1] (n=3) | 7634.9 us [7602.2-7700.5] (n=3) | 8912.9 us [8912.9-9830.4] (n=3) | 13238.3 us [11730.9-15269.9] (n=3) | 17378.1 us [15737.6-18211.3] (n=3) | 0.8404 s [0.8343-0.8436] (n=3) | 0.2617 s [0.2571-0.2644] (n=3) | 929.1 [929.0-929.2] (n=3) | 47428 kB [47188-47436] (n=3) | 47436 kB [47416-47500] (n=3) (window) | 960 ns [935-996] (n=3) per call |
| falcon-h1 | 3/3 | 13693 [13412-14120] (n=3) | 1369/s [1341-1412] (n=3) | 5668.9 us [5505.0-5767.2] (n=3) | 6717.4 us [6488.1-6848.5] (n=3) | 7766.0 us [7438.3-8192.0] (n=3) | 13107.2 us [9044.0-22675.5] (n=3) | 17384.0 us [16437.1-36530.7] (n=3) | 0.7307 s [0.7083-0.7416] (n=3) | 0.1949 s [0.1927-0.1981] (n=3) | 930.0 [930.0-930.2] (n=3) | 52468 kB [52020-53396] (n=3) | 52412 kB [52112-53700] (n=3) (window) | 971 ns [951-1150] (n=3) per call |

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
| falcon-h1 | 1 | 0 | 8 | 8 |
| falcon-h1 | 2 | 0 | 8 | 8 |
| falcon-h1 | 3 | 0 | 8 | 8 |

Order by round: 1: falcon-h2, async-host, falcon-h1, go:h1-plain-pooled, go:h2-plain-pooled; 2: async-host, go:h2-plain-pooled, go:h1-plain-pooled, falcon-h2, falcon-h1; 3: falcon-h1, go:h1-plain-pooled, async-host, go:h2-plain-pooled, falcon-h2

### Go references

Each reference shows what loopback, this machine and the harness allowed for one wire topology with the Go peer on both sides. It says nothing about which side set a Ruby run's pace and suppresses no comparison.

| Group | Reference | Passed | Throughput | p50 | p99 | max |
| --- | --- | --- | --- | --- | --- | --- |
| demo-grpc-web-hosts | go:h1-plain-pooled | 3 | 20434/s [20270-20515] (n=3) | 286.7 us [284.7-286.7] (n=3) | 3227.6 us [3178.5-3244.0] (n=3) | 10492.5 us [9486.6-11092.8] (n=3) |
| demo-grpc-web-hosts | go:h2-plain-pooled | 3 | 11736/s [11642-11868] (n=3) | 630.8 us [622.6-634.9] (n=3) | 1785.9 us [1744.9-1810.4] (n=3) | 6797.3 us [6340.3-8469.5] (n=3) |

### Attribution (declared pairs only)

(none)

Host groups attribute on server CPU per 1,000 calls (CPU s/1000 calls); their other metrics are exploratory. HTTP/1.1 against HTTP/2 is a whole-pairing comparison, never attributed to a narrower component.

### Connection evidence

| Group | Entry | Evidence | Status | Connections accepted | Opened in window | Calls never on the wire |
| --- | --- | --- | --- | --- | --- | --- |
| demo-grpc-web-hosts | falcon-h2 | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| demo-grpc-web-hosts | async-host | driver-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| demo-grpc-web-hosts | falcon-h1 | driver-side | {"passed" => 3} | [8, 8, 8] | [0, 0, 0] | 0 |
| demo-grpc-web-hosts | go:h1-plain-pooled | port-paired | {"passed" => 3} | [8, 8, 8] | [0, 0, 0] | 0 |
| demo-grpc-web-hosts | go:h2-plain-pooled | port-paired | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |

Server-side evidence cannot detect a swap between two overlapping per-call calls, since a Ruby client cannot report its local port (contract R1).

Driver-side evidence (the Falcon and host groups) builds connections from the Go driver's dials, each per-call dial naming its call; host groups also check the host's lifetime request total against the driver's on-wire calls. It never reads the host's accepts (contract R5).

### Resource intervals

| Group | Role | Sides | Largest start skew | Largest end skew | Widest read |
| --- | --- | --- | --- | --- | --- |
| demo-grpc-web-hosts | client | 15 | 0.864 ms | 0.834 ms | 0.004 ms |
| demo-grpc-web-hosts | server | 15 | 104.676 ms | 6.349 ms | 0.049 ms |

Each side reads its CPU clock, GC counters and own counters at both window marks in one bracket and places them at the bracket's midpoint; skew is that point minus the nominal boundary.

### Failures

None.

## Elapsed time

| Ruby | Group | Elapsed | Median per run |
| --- | --- | --- | --- |
| 3.4.12 | demo-grpc-web-hosts | 254.1 s | 16.7 s |

Ruby 3.4.12 elapsed: 254.1 s (passed)
Supervisor elapsed: 254.2 s
