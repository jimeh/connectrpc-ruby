# Benchmark summary

- Label: demos; machine: kvm-6vcpu Ryzen 5 5600GT; machine to itself (coordinator-confirmed)
- Revision: e25d7fb7800b3b69c7ce7d78436d7fb24ed53c60
- CPU: AMD Ryzen 5 5600GT with Radeon Graphics; 6 logical CPUs, 6 physical cores; SMT 0; governor unreadable
- Kernel 6.8.0-147-generic; memory 28738036 kB; load average at start 1.81 1.39 1.88
- Ruby 3.4.12; YJIT off unless a group says otherwise; pinning client 1-2, server 3-4, driver 1-2
- Warm-up 5.0 s, window 10.0 s, drain 35.0 s; rounds 3 (primary 5); seed 1
- Supervisor: passed; 2 groups, 9 runs across 1 Ruby version(s)
- RSS and VmHWM are kernel-reported (proc_pid_status(5) warns they can be inaccurate). Results describe a Ruby variant paired with the fixed Go peer, on this machine only.

## Primary comparisons

This run made 0 primary comparison(s) across 1 Ruby version(s) (3.4.12: 0); phase 1 plans 28 across both Rubies. Each Ruby's section lists its own; results from different Rubies never merge.

## Ruby 3.4.12

### Primary comparisons on Ruby 3.4.12

0 primary comparison(s) on this Ruby. A difference is reported only when the two variants' ranges across rounds do not overlap. Range overlap is a descriptive rule, not a significance test. No comparison claims anything below 3 rounds, and a primary comparison below 5 rounds is exploratory, with no finding.

(none)

### Results

Medians across rounds with [minimum-maximum]. p99 needs at least 1000 calls in a run and p99.9 at least 10000; max is each run's slowest call. CPU-contention groups show p50 only and no maximum, CPU, GC or allocation figures. Throughput and latency count the nominal window; CPU, GC and allocations per call count each side's resource interval (see Resource intervals).

#### demo-stream-limit (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | CPU per 1,000 calls | Allocations per call | Peak sampled RSS | VmHWM | Checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| threaded-observed | 3/3 | 1768 [1768-1768] (n=3) | 177/s [177-177] (n=3) | 90701.8 us [90701.8-90701.8] (n=3) | 92274.7 us [91750.4-92274.7] (n=3) | 93847.6 us [93323.3-93847.6] (n=3) | - | 94751.4 us [93824.0-95152.5] (n=3) | 0.8670 s [0.8652-0.8755] (n=3) | 605.1 [604.7-605.2] (n=3) | 52180 kB [52040-52316] (n=3) | 52300 kB [52200-52420] (n=3) (window) | 132 ns [124-151] (n=3) per call |

Note: closed-loop throughput counts calls completed inside the window.

Concurrency observed (maximum per-second sample):

| Entry | Round | Outstanding (harness) | Client pending_calls | Client active connections | Go server in flight | Go server open connections | Go server stream limit |
| --- | --- | --- | --- | --- | --- | --- | --- |
| threaded-observed | 1 | 16 | 12 | 1 | 4 | 1 | 4 |
| threaded-observed | 2 | 16 | 12 | 1 | 4 | 1 | 4 |
| threaded-observed | 3 | 16 | 12 | 1 | 4 | 1 | 4 |

Async `pending_calls` includes calls waiting for HTTP/2 stream capacity; hyper's counts only callers waiting for a dial; `active` counts connections. A variant without an observer reports them as unknown.

Order by round: 1: threaded-observed; 2: threaded-observed; 3: threaded-observed

#### demo-one-connection (passed, 3 round(s))

| Entry | Passed | Completed in window | Throughput | p50 | p90 | p99 | p99.9 | max | CPU per 1,000 calls | Allocations per call | Peak sampled RSS | VmHWM | Checker cost |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| threaded-observed | 3/3 | 14694 [14515-14780] (n=3) | 1469/s [1452-1478] (n=3) | 5275.6 us [5242.9-5341.2] (n=3) | 6291.5 us [6225.9-6357.0] (n=3) | 8585.2 us [8224.8-8847.4] (n=3) | 10747.9 us [10420.2-10813.4] (n=3) | 12590.2 us [11942.6-14082.5] (n=3) | 0.6844 s [0.6816-0.6947] (n=3) | 565.6 [565.5-565.8] (n=3) | 48252 kB [48156-51876] (n=3) | 48408 kB [48376-51992] (n=3) (window) | 124 ns [124-126] (n=3) per call |
| hyper-pooled-observed | 3/3 | 69401 [65725-69601] (n=3) | 6940/s [6572-6960] (n=3) | 1089.5 us [1081.3-1114.1] (n=3) | 1531.9 us [1515.5-1622.0] (n=3) | 2146.3 us [2097.2-2392.1] (n=3) | 3784.7 us [3424.3-5144.6] (n=3) | 6963.6 us [5490.1-45448.1] (n=3) | 0.2207 s [0.2203-0.2269] (n=3) | 151.9 [151.9-151.9] (n=3) | 45568 kB [45304-46056] (n=3) | 46336 kB [45500-46336] (n=3) (window) | 141 ns [124-147] (n=3) per call |

Note: hyper's native (Rust) memory appears only in RSS; GC and allocation counters do not see it.
Note: closed-loop throughput counts calls completed inside the window.

Concurrency observed (maximum per-second sample):

| Entry | Round | Outstanding (harness) | Client pending_calls | Client active connections | Go server in flight | Go server open connections | Go server stream limit |
| --- | --- | --- | --- | --- | --- | --- | --- |
| threaded-observed | 1 | 8 | 0 | 1 | 3 | 1 | 250 |
| threaded-observed | 2 | 8 | 0 | 1 | 3 | 1 | 250 |
| threaded-observed | 3 | 8 | 0 | 1 | 2 | 1 | 250 |
| hyper-pooled-observed | 1 | 8 | 0 | 1 | 1 | 1 | 250 |
| hyper-pooled-observed | 2 | 8 | 0 | 1 | 2 | 1 | 250 |
| hyper-pooled-observed | 3 | 8 | 0 | 1 | 0 | 1 | 250 |

Async `pending_calls` includes calls waiting for HTTP/2 stream capacity; hyper's counts only callers waiting for a dial; `active` counts connections. A variant without an observer reports them as unknown.

Order by round: 1: threaded-observed, hyper-pooled-observed; 2: hyper-pooled-observed, threaded-observed; 3: threaded-observed, hyper-pooled-observed

### Go references

Each reference shows what loopback, this machine and the harness allowed for one wire topology with the Go peer on both sides. It says nothing about which side set a Ruby run's pace and suppresses no comparison.

(none)

### Attribution (declared pairs only)

(none)

### Connection evidence

| Group | Entry | Evidence | Status | Connections accepted | Opened in window | Calls never on the wire |
| --- | --- | --- | --- | --- | --- | --- |
| demo-stream-limit | threaded-observed | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| demo-one-connection | threaded-observed | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |
| demo-one-connection | hyper-pooled-observed | server-side | {"passed" => 3} | [1, 1, 1] | [0, 0, 0] | 0 |

Server-side evidence cannot detect a swap between two overlapping per-call calls, since a Ruby client cannot report its local port (contract R1).

### Resource intervals

| Group | Role | Sides | Largest start skew | Largest end skew | Widest read |
| --- | --- | --- | --- | --- | --- |
| demo-stream-limit | client | 3 | 0.141 ms | 0.100 ms | 0.033 ms |
| demo-stream-limit | server | 3 | 0.961 ms | 0.928 ms | 0.003 ms |
| demo-one-connection | client | 6 | 2.729 ms | 3.406 ms | 0.049 ms |
| demo-one-connection | server | 6 | 0.857 ms | 0.529 ms | 0.003 ms |

Each side reads its CPU clock, GC counters and own counters at both window marks in one bracket and places them at the bracket's midpoint; skew is that point minus the nominal boundary.

### Failures

None.

## Elapsed time

| Ruby | Group | Elapsed | Median per run |
| --- | --- | --- | --- |
| 3.4.12 | demo-stream-limit | 49.7 s | 16.6 s |
| 3.4.12 | demo-one-connection | 100.9 s | 16.8 s |

Ruby 3.4.12 elapsed: 150.5 s (passed)
Supervisor elapsed: 150.5 s
