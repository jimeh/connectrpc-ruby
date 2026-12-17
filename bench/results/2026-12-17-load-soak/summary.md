# Sustained load soak

**passed**

Revision `39e11ed8ee5bb78a79d873b74b93e9fd6f1cd62a`, dirty `false`. Settings `{"seed":342,"duration":300,"roll_every":60,"ruby":"4.0.9","callers":64,"warmup":1,"deadline":4,"grace":3,"stream_window":65536,"connection_window":262144,"fault_per_thousand":1}`.

AMD Ryzen 5 5600GT with Radeon Graphics, 6 CPUs. Kernel `6.8.0-147-generic`.

The client groups calls by start epoch, stream events by attempt epoch, and GOAWAYs by arrival. The server counts work on each actual listener. A call can cross the switch. Rates use starts in the window, including calls that finished later.

Each fraction gives events per opportunity. A zero denominator means no opportunities. Credit waits can repeat per output. Unavailable memory fields are marked n/a. RSS alone cannot establish retention.

Separate controls-async observations were `{"heads":61,"output.control":70,"stream_attempts":16,"resets":12,"reset.7":4,"held_reset":4,"refused":13,"retry_decisions":6,"retry_heads":6,"responses":38,"reset.8":7,"reset.2":1,"response_overlap":4,"goaways":11,"goaway_overlap":9,"goaway_refused":9,"last_refused_id":3,"last_cutoff":1,"head_refused":9,"writer_registered":9,"stream_refused":3,"unsent_reroutes":1,"fallback_requests":10,"pending":0,"bodies":9,"eof":6,"fallback_reset":2,"after_eof":1,"closing":0,"closed":9,"drains":9,"active_at_drain":2,"pending_at_drain":2,"closing_at_drain":1,"other_close_error":4,"credit.control":4,"client_wait":3,"server_wait":1,"expired":3,"active_at_expiry":2,"pending_at_expiry":2,"closing_at_expiry":1}`.

Separate controls-falcon observations were `{"fallback_requests":2,"output.control":2,"pending":0,"bodies":2,"eof":2,"resets":2,"reset.8":2,"fallback_reset":2,"after_eof":2,"closing":0,"closed":2,"drains":2,"active_at_drain":0,"pending_at_drain":0,"closing_at_drain":0}`.

## transport

Relay switches at 60.0005, 120.0007, 180.0008, 240.0007 s.

Rolling drain of generation 1 requested at 60.0011 s.

Rolling drain of generation 2 requested at 120.0046 s.

Rolling drain of generation 3 requested at 180.0064 s.

Rolling drain of generation 4 requested at 240.0014 s.

Final drain of generation 5 requested at 300.0691 s.

### server (go1.27.3)

Last finish at 300.341 s.

#### Generation totals

`active` 0, `checked` 249472, `checked_stream` 13375, `graceful` 5, `requests` 263095, `retiring_active` 137

| Event | Count / opportunities | Base |
| --- | ---: | --- |
| `selected` | 248 / 263095 | `requests` |
| `injected` | 248 / 248 | `selected` |

#### Generation 1

Drain took 0.06993 s.

`active` 0, `checked` 50494, `checked_stream` 2792, `graceful` 1, `requests` 53341, `retiring_active` 38

| Event | Count / opportunities | Base |
| --- | ---: | --- |
| `selected` | 55 / 53341 | `requests` |
| `injected` | 55 / 55 | `selected` |

#### Generation 2

Drain took 0.03419 s.

`active` 0, `checked` 50841, `checked_stream` 2655, `graceful` 1, `requests` 53557, `retiring_active` 19

| Event | Count / opportunities | Base |
| --- | ---: | --- |
| `selected` | 61 / 53557 | `requests` |
| `injected` | 61 / 61 | `selected` |

#### Generation 3

Drain took 0.0694 s.

`active` 0, `checked` 50714, `checked_stream` 2613, `graceful` 1, `requests` 53360, `retiring_active` 22

| Event | Count / opportunities | Base |
| --- | ---: | --- |
| `selected` | 33 / 53360 | `requests` |
| `injected` | 33 / 33 | `selected` |

#### Generation 4

Drain took 0.06841 s.

`active` 0, `checked` 49293, `checked_stream` 2725, `graceful` 1, `requests` 52078, `retiring_active` 58

| Event | Count / opportunities | Base |
| --- | ---: | --- |
| `selected` | 60 / 52078 | `requests` |
| `injected` | 60 / 60 | `selected` |

#### Generation 5

Drain took 0.00144 s.

`active` 0, `checked` 48130, `checked_stream` 2590, `graceful` 1, `requests` 50759, `retiring_active` 0

| Event | Count / opportunities | Base |
| --- | ---: | --- |
| `selected` | 39 / 50759 | `requests` |
| `injected` | 39 / 39 | `selected` |

#### Process memory

| Memory | First | Peak | Last | Post GC |
| --- | ---: | ---: | ---: | ---: |
| rss_kb | 31628 | 43404 | 37020 | 37432 |
| heap_bytes | 11548184 | 20650376 | 18258408 | 9068104 |
| heap_live_slots | n/a | n/a | n/a | n/a |
| old_objects | n/a | n/a | n/a | n/a |
| gc | 7 | 529 | 529 | 532 |
| major_gc | n/a | n/a | n/a | n/a |
| uordblks | n/a | n/a | n/a | n/a |
| fordblks | n/a | n/a | n/a | n/a |

### relay (go1.27.3)

Last finish at 300.3401 s.

#### Generation totals

`paired` 5

#### Generation 1

`paired` 1

#### Generation 2

`paired` 1

#### Generation 3

`paired` 1

#### Generation 4

`paired` 1

#### Generation 5

`paired` 1

#### Process memory

| Memory | First | Peak | Last | Post GC |
| --- | ---: | ---: | ---: | ---: |
| rss_kb | 14584 | 17652 | 16984 | 17056 |
| heap_bytes | 1645656 | 3194776 | 2041568 | 1530152 |
| heap_live_slots | n/a | n/a | n/a | n/a |
| old_objects | n/a | n/a | n/a | n/a |
| gc | 0 | 2 | 2 | 3 |
| major_gc | n/a | n/a | n/a | n/a |
| uordblks | n/a | n/a | n/a | n/a |
| fordblks | n/a | n/a | n/a | n/a |

### client (ruby 4.0.9 (2026-10-23 revision 3e93b23afc) +PRISM [x86_64-linux])

Last finish at 300.3391 s.

263095 calls, 877.0 calls/s, 876.2 successful/s.

#### Generation totals

`calls` 263095, `connection.attempt_finished` 4, `connection.connection_closed` 5, `connection.counts_changed` 461, `connection.state_changed` 14, `goaways` 5, `heads` 263099, `large` 24660, `ok` 262847, `output.1024` 238439, `output.65536` 24660, `refused` 4, `responses` 262847, `small` 225049, `stream` 13386, `stream_attempts` 13386

| Event | Count / opportunities | Base |
| --- | ---: | --- |
| `resets` | 248 / 263099 | `heads` |
| `held_reset` | 0 / 248 | `resets` |
| `response_overlap` | 0 / 262847 | `responses` |
| `goaway_overlap` | 0 / 5 | `goaways` |
| `goaway_refused` | 4 / 263099 | `heads` |
| `head_refused` | 0 / 4 | `goaway_refused` |
| `writer_registered` | 0 / 0 | `head_refused` |
| `stream_refused` | 0 / 13386 | `stream_attempts` |
| `unsent_reroutes` | 54 / 263095 | `calls` |
| `retry_decisions` | 4 / 4 | `refused` |
| `retry_heads` | 4 / 263099 | `heads` |
| `stream_failures` | 11 / 13386 | `stream` |
| `producer_failures` | 11 / 13386 | `stream` |
| `credit.1024` | 2401 / 238439 | `output.1024` |
| `credit.65536` | 3540 / 24660 | `output.65536` |
| `reset.2` | 248 / 248 | `resets` |
| `error.internal.Protocol::HTTP::RemoteError` | 237 / 263095 (0.09%) | `calls` |
| `producer_error.internal.Protocol::HTTP2::StreamError.2` | 11 / 13386 (0.08%) | `stream` |
| `error.internal.Protocol::HTTP2::StreamError.2` | 11 / 263095 (0.00%) | `calls` |
| `stream_error.internal.Protocol::HTTP2::StreamError.2` | 11 / 13386 (0.08%) | `stream` |

#### Generation 1

889.2 calls/s, 888.3 successful/s.

`calls` 53352, `heads` 53340, `large` 4954, `ok` 53297, `output.1024` 48386, `output.65536` 4954, `responses` 53285, `small` 45604, `stream` 2794, `stream_attempts` 2794

| Event | Count / opportunities | Base |
| --- | ---: | --- |
| `resets` | 55 / 53340 | `heads` |
| `held_reset` | 0 / 55 | `resets` |
| `response_overlap` | 0 / 53285 | `responses` |
| `goaway_overlap` | 0 / 0 | `goaways` |
| `goaway_refused` | 0 / 53340 | `heads` |
| `head_refused` | 0 / 0 | `goaway_refused` |
| `writer_registered` | 0 / 0 | `head_refused` |
| `stream_refused` | 0 / 2794 | `stream_attempts` |
| `unsent_reroutes` | 0 / 53352 | `calls` |
| `retry_decisions` | 0 / 0 | `refused` |
| `retry_heads` | 0 / 53340 | `heads` |
| `stream_failures` | 2 / 2794 | `stream` |
| `producer_failures` | 2 / 2794 | `stream` |
| `credit.1024` | 412 / 48386 | `output.1024` |
| `credit.65536` | 645 / 4954 | `output.65536` |
| `reset.2` | 55 / 55 | `resets` |
| `error.internal.Protocol::HTTP::RemoteError` | 53 / 53352 (0.10%) | `calls` |
| `producer_error.internal.Protocol::HTTP2::StreamError.2` | 2 / 2794 (0.07%) | `stream` |
| `error.internal.Protocol::HTTP2::StreamError.2` | 2 / 53352 (0.00%) | `calls` |
| `stream_error.internal.Protocol::HTTP2::StreamError.2` | 2 / 2794 (0.07%) | `stream` |

#### Generation 2

892.7 calls/s, 891.7 successful/s.

`calls` 53562, `connection.attempt_finished` 1, `connection.connection_closed` 1, `connection.counts_changed` 111, `connection.state_changed` 3, `goaways` 1, `heads` 53559, `large` 5050, `last_cutoff` 108625, `last_refused_id` 108627, `ok` 53501, `output.1024` 48510, `output.65536` 5049, `refused` 1, `responses` 53497, `small` 45852, `stream` 2660, `stream_attempts` 2659

| Event | Count / opportunities | Base |
| --- | ---: | --- |
| `resets` | 61 / 53559 | `heads` |
| `held_reset` | 0 / 61 | `resets` |
| `response_overlap` | 0 / 53497 | `responses` |
| `goaway_overlap` | 0 / 1 | `goaways` |
| `goaway_refused` | 1 / 53559 | `heads` |
| `head_refused` | 0 / 1 | `goaway_refused` |
| `writer_registered` | 0 / 0 | `head_refused` |
| `stream_refused` | 0 / 2659 | `stream_attempts` |
| `unsent_reroutes` | 10 / 53562 | `calls` |
| `retry_decisions` | 1 / 1 | `refused` |
| `retry_heads` | 1 / 53559 | `heads` |
| `stream_failures` | 4 / 2660 | `stream` |
| `producer_failures` | 4 / 2660 | `stream` |
| `credit.1024` | 375 / 48510 | `output.1024` |
| `credit.65536` | 688 / 5049 | `output.65536` |
| `reset.2` | 61 / 61 | `resets` |
| `producer_error.internal.Protocol::HTTP2::StreamError.2` | 4 / 2660 (0.15%) | `stream` |
| `error.internal.Protocol::HTTP2::StreamError.2` | 4 / 53562 (0.01%) | `calls` |
| `stream_error.internal.Protocol::HTTP2::StreamError.2` | 4 / 2660 (0.15%) | `stream` |
| `error.internal.Protocol::HTTP::RemoteError` | 57 / 53562 (0.11%) | `calls` |

#### Generation 3

889.4 calls/s, 888.9 successful/s.

`calls` 53367, `connection.attempt_finished` 1, `connection.connection_closed` 1, `connection.counts_changed` 120, `connection.state_changed` 2, `goaways` 1, `heads` 53360, `large` 5071, `last_cutoff` 107113, `last_refused_id` 107115, `ok` 53334, `output.1024` 48289, `output.65536` 5071, `refused` 1, `responses` 53326, `small` 45682, `stream` 2614, `stream_attempts` 2614

| Event | Count / opportunities | Base |
| --- | ---: | --- |
| `resets` | 33 / 53360 | `heads` |
| `held_reset` | 0 / 33 | `resets` |
| `response_overlap` | 0 / 53326 | `responses` |
| `goaway_overlap` | 0 / 1 | `goaways` |
| `goaway_refused` | 1 / 53360 | `heads` |
| `head_refused` | 0 / 1 | `goaway_refused` |
| `writer_registered` | 0 / 0 | `head_refused` |
| `stream_refused` | 0 / 2614 | `stream_attempts` |
| `unsent_reroutes` | 15 / 53367 | `calls` |
| `retry_decisions` | 1 / 1 | `refused` |
| `retry_heads` | 1 / 53360 | `heads` |
| `stream_failures` | 1 / 2614 | `stream` |
| `producer_failures` | 1 / 2614 | `stream` |
| `credit.1024` | 443 / 48289 | `output.1024` |
| `credit.65536` | 611 / 5071 | `output.65536` |
| `reset.2` | 33 / 33 | `resets` |
| `error.internal.Protocol::HTTP::RemoteError` | 32 / 53367 (0.06%) | `calls` |
| `producer_error.internal.Protocol::HTTP2::StreamError.2` | 1 / 2614 (0.04%) | `stream` |
| `error.internal.Protocol::HTTP2::StreamError.2` | 1 / 53367 (0.00%) | `calls` |
| `stream_error.internal.Protocol::HTTP2::StreamError.2` | 1 / 2614 (0.04%) | `stream` |

#### Generation 4

867.7 calls/s, 866.7 successful/s.

`calls` 52060, `connection.attempt_finished` 1, `connection.connection_closed` 1, `connection.counts_changed` 117, `connection.state_changed` 3, `goaways` 1, `heads` 52079, `large` 4787, `last_cutoff` 106719, `last_refused_id` 106721, `ok` 52000, `output.1024` 47293, `output.65536` 4786, `refused` 1, `responses` 52018, `small` 44544, `stream` 2729, `stream_attempts` 2729

| Event | Count / opportunities | Base |
| --- | ---: | --- |
| `resets` | 60 / 52079 | `heads` |
| `held_reset` | 0 / 60 | `resets` |
| `response_overlap` | 0 / 52018 | `responses` |
| `goaway_overlap` | 0 / 1 | `goaways` |
| `goaway_refused` | 1 / 52079 | `heads` |
| `head_refused` | 0 / 1 | `goaway_refused` |
| `writer_registered` | 0 / 0 | `head_refused` |
| `stream_refused` | 0 / 2729 | `stream_attempts` |
| `unsent_reroutes` | 25 / 52060 | `calls` |
| `retry_decisions` | 1 / 1 | `refused` |
| `retry_heads` | 1 / 52079 | `heads` |
| `stream_failures` | 4 / 2729 | `stream` |
| `producer_failures` | 4 / 2729 | `stream` |
| `credit.1024` | 583 / 47293 | `output.1024` |
| `credit.65536` | 767 / 4786 | `output.65536` |
| `reset.2` | 60 / 60 | `resets` |
| `error.internal.Protocol::HTTP::RemoteError` | 56 / 52060 (0.11%) | `calls` |
| `producer_error.internal.Protocol::HTTP2::StreamError.2` | 4 / 2729 (0.15%) | `stream` |
| `error.internal.Protocol::HTTP2::StreamError.2` | 4 / 52060 (0.01%) | `calls` |
| `stream_error.internal.Protocol::HTTP2::StreamError.2` | 4 / 2729 (0.15%) | `stream` |

#### Generation 5

845.9 calls/s, 845.3 successful/s.

`calls` 50754, `connection.attempt_finished` 1, `connection.connection_closed` 2, `connection.counts_changed` 113, `connection.state_changed` 6, `goaways` 2, `heads` 50761, `large` 4798, `last_cutoff` 104155, `last_refused_id` 104157, `ok` 50715, `output.1024` 45961, `output.65536` 4800, `refused` 1, `responses` 50721, `small` 43367, `stream` 2589, `stream_attempts` 2590

| Event | Count / opportunities | Base |
| --- | ---: | --- |
| `resets` | 39 / 50761 | `heads` |
| `held_reset` | 0 / 39 | `resets` |
| `response_overlap` | 0 / 50721 | `responses` |
| `goaway_overlap` | 0 / 2 | `goaways` |
| `goaway_refused` | 1 / 50761 | `heads` |
| `head_refused` | 0 / 1 | `goaway_refused` |
| `writer_registered` | 0 / 0 | `head_refused` |
| `stream_refused` | 0 / 2590 | `stream_attempts` |
| `unsent_reroutes` | 4 / 50754 | `calls` |
| `retry_decisions` | 1 / 1 | `refused` |
| `retry_heads` | 1 / 50761 | `heads` |
| `stream_failures` | 0 / 2589 | `stream` |
| `producer_failures` | 0 / 2589 | `stream` |
| `credit.65536` | 829 / 4800 | `output.65536` |
| `credit.1024` | 588 / 45961 | `output.1024` |
| `reset.2` | 39 / 39 | `resets` |
| `error.internal.Protocol::HTTP::RemoteError` | 39 / 50754 (0.08%) | `calls` |

#### Process memory

| Memory | First | Peak | Last | Post GC |
| --- | ---: | ---: | ---: | ---: |
| rss_kb | 67900 | 89936 | 89936 | 84376 |
| heap_bytes | n/a | n/a | n/a | n/a |
| heap_live_slots | 143936 | 192578 | 172994 | 94816 |
| old_objects | 94328 | 127925 | 127925 | 94397 |
| gc | 24 | 2040 | 2040 | 2053 |
| major_gc | 5 | 7 | 7 | 8 |
| uordblks | 35023520 | 50172304 | 44348208 | 19828256 |
| fordblks | 3401056 | 20399744 | 12967120 | 31486432 |

## async

Relay switches at 60.0009, 120.0027, 180.0029, 240.0154 s.

Rolling drain of generation 1 requested at 60.0017 s.

Rolling drain of generation 2 requested at 120.0038 s.

Rolling drain of generation 3 requested at 180.004 s.

Rolling drain of generation 4 requested at 240.0192 s.

Final drain of generation 5 requested at 300.0472 s.

### server (ruby 4.0.9 (2026-10-23 revision 3e93b23afc) +PRISM [x86_64-linux])

Last finish at 300.3573 s.

#### Generation totals

`active` 0, `active_at_drain` 255, `bodies` 20335, `closed` 20335, `closing` 0, `closing_at_drain` 0, `drains` 5, `fallback_requests` 20335, `graceful` 5, `output.1024` 162913, `output.196608` 20335, `output.65536` 17985, `pending` 0, `pending_at_drain` 30, `requests` 201233, `resets` 570, `retiring_active` 256, `retiring_closing` 0, `retiring_pending` 31

| Event | Count / opportunities | Base |
| --- | ---: | --- |
| `fallback_reset` | 63 / 20335 | `fallback_requests` |
| `after_eof` | 0 / 63 | `fallback_reset` |
| `eof` | 20272 / 20335 | `bodies` |
| `other_close_error` | 0 / 20335 | `closed` |
| `expired` | 0 / 5 | `drains` |
| `credit.1024` | 94592 / 162913 | `output.1024` |
| `credit.65536` | 20720 / 17985 | `output.65536` |
| `credit.196608` | 45249 / 20335 | `output.196608` |
| `reset.8` | 570 / 570 | `resets` |

#### Generation 1

Drain took 0.55497 s.

`active` 0, `active_at_drain` 64, `bodies` 2834, `closed` 2834, `closing` 0, `closing_at_drain` 0, `drains` 1, `fallback_requests` 2834, `graceful` 1, `output.1024` 22935, `output.196608` 2834, `output.65536` 2579, `pending` 0, `pending_at_drain` 2, `requests` 28348, `resets` 413, `retiring_active` 64, `retiring_closing` 0, `retiring_pending` 2

| Event | Count / opportunities | Base |
| --- | ---: | --- |
| `fallback_reset` | 45 / 2834 | `fallback_requests` |
| `after_eof` | 0 / 45 | `fallback_reset` |
| `eof` | 2789 / 2834 | `bodies` |
| `other_close_error` | 0 / 2834 | `closed` |
| `expired` | 0 / 1 | `drains` |
| `credit.1024` | 13951 / 22935 | `output.1024` |
| `credit.65536` | 3097 / 2579 | `output.65536` |
| `credit.196608` | 6331 / 2834 | `output.196608` |
| `reset.8` | 413 / 413 | `resets` |

#### Generation 2

Drain took 0.08995 s.

`active` 0, `active_at_drain` 64, `bodies` 4904, `closed` 4904, `closing` 0, `closing_at_drain` 0, `drains` 1, `fallback_requests` 4904, `graceful` 1, `output.1024` 39489, `output.196608` 4904, `output.65536` 4312, `pending` 0, `pending_at_drain` 10, `requests` 48705, `resets` 40, `retiring_active` 64, `retiring_closing` 0, `retiring_pending` 11

| Event | Count / opportunities | Base |
| --- | ---: | --- |
| `fallback_reset` | 3 / 4904 | `fallback_requests` |
| `after_eof` | 0 / 3 | `fallback_reset` |
| `eof` | 4901 / 4904 | `bodies` |
| `other_close_error` | 0 / 4904 | `closed` |
| `expired` | 0 / 1 | `drains` |
| `credit.1024` | 19440 / 39489 | `output.1024` |
| `credit.65536` | 4201 / 4312 | `output.65536` |
| `credit.196608` | 9036 / 4904 | `output.196608` |
| `reset.8` | 40 / 40 | `resets` |

#### Generation 3

Drain took 0.10466 s.

`active` 0, `active_at_drain` 63, `bodies` 4428, `closed` 4428, `closing` 0, `closing_at_drain` 0, `drains` 1, `fallback_requests` 4428, `graceful` 1, `output.1024` 34774, `output.196608` 4428, `output.65536` 3803, `pending` 0, `pending_at_drain` 10, `requests` 43005, `resets` 52, `retiring_active` 64, `retiring_closing` 0, `retiring_pending` 10

| Event | Count / opportunities | Base |
| --- | ---: | --- |
| `fallback_reset` | 6 / 4428 | `fallback_requests` |
| `after_eof` | 0 / 6 | `fallback_reset` |
| `eof` | 4422 / 4428 | `bodies` |
| `other_close_error` | 0 / 4428 | `closed` |
| `expired` | 0 / 1 | `drains` |
| `credit.196608` | 12257 / 4428 | `output.196608` |
| `credit.1024` | 24679 / 34774 | `output.1024` |
| `credit.65536` | 5148 / 3803 | `output.65536` |
| `reset.8` | 52 / 52 | `resets` |

#### Generation 4

Drain took 0.08654 s.

`active` 0, `active_at_drain` 64, `bodies` 4600, `closed` 4600, `closing` 0, `closing_at_drain` 0, `drains` 1, `fallback_requests` 4600, `graceful` 1, `output.1024` 37070, `output.196608` 4600, `output.65536` 4115, `pending` 0, `pending_at_drain` 8, `requests` 45785, `resets` 39, `retiring_active` 64, `retiring_closing` 0, `retiring_pending` 8

| Event | Count / opportunities | Base |
| --- | ---: | --- |
| `fallback_reset` | 6 / 4600 | `fallback_requests` |
| `after_eof` | 0 / 6 | `fallback_reset` |
| `eof` | 4594 / 4600 | `bodies` |
| `other_close_error` | 0 / 4600 | `closed` |
| `expired` | 0 / 1 | `drains` |
| `credit.1024` | 19475 / 37070 | `output.1024` |
| `credit.65536` | 4475 / 4115 | `output.65536` |
| `credit.196608` | 9290 / 4600 | `output.196608` |
| `reset.8` | 39 / 39 | `resets` |

#### Generation 5

Drain took 0.00241 s.

`active` 0, `active_at_drain` 0, `bodies` 3569, `closed` 3569, `closing` 0, `closing_at_drain` 0, `drains` 1, `fallback_requests` 3569, `graceful` 1, `output.1024` 28645, `output.196608` 3569, `output.65536` 3176, `pending` 0, `pending_at_drain` 0, `requests` 35390, `resets` 26, `retiring_active` 0, `retiring_closing` 0, `retiring_pending` 0

| Event | Count / opportunities | Base |
| --- | ---: | --- |
| `fallback_reset` | 3 / 3569 | `fallback_requests` |
| `after_eof` | 0 / 3 | `fallback_reset` |
| `eof` | 3566 / 3569 | `bodies` |
| `other_close_error` | 0 / 3569 | `closed` |
| `expired` | 0 / 1 | `drains` |
| `credit.1024` | 17047 / 28645 | `output.1024` |
| `credit.196608` | 8335 / 3569 | `output.196608` |
| `credit.65536` | 3799 / 3176 | `output.65536` |
| `reset.8` | 26 / 26 | `resets` |

#### Process memory

| Memory | First | Peak | Last | Post GC |
| --- | ---: | ---: | ---: | ---: |
| rss_kb | 60960 | 123692 | 123692 | 123576 |
| heap_bytes | n/a | n/a | n/a | n/a |
| heap_live_slots | 124069 | 280304 | 259602 | 93214 |
| old_objects | 92853 | 124408 | 97056 | 93190 |
| gc | 22 | 1227 | 1227 | 1230 |
| major_gc | 4 | 9 | 9 | 10 |
| uordblks | 30868672 | 72426048 | 64295168 | 19122896 |
| fordblks | 4336448 | 36925312 | 21606144 | 67122480 |

### relay (go1.27.3)

Last finish at 300.3264 s.

#### Generation totals

`paired` 5

#### Generation 1

`paired` 1

#### Generation 2

`paired` 1

#### Generation 3

`paired` 1

#### Generation 4

`paired` 1

#### Generation 5

`paired` 1

#### Process memory

| Memory | First | Peak | Last | Post GC |
| --- | ---: | ---: | ---: | ---: |
| rss_kb | 14664 | 17580 | 17200 | 16464 |
| heap_bytes | 1651568 | 3183688 | 2041976 | 1530752 |
| heap_live_slots | n/a | n/a | n/a | n/a |
| old_objects | n/a | n/a | n/a | n/a |
| gc | 0 | 2 | 2 | 3 |
| major_gc | n/a | n/a | n/a | n/a |
| uordblks | n/a | n/a | n/a | n/a |
| fordblks | n/a | n/a | n/a | n/a |

### driver (go1.27.3)

Last finish at 300.3174 s.

201233 calls, 670.8 calls/s, 668.9 successful/s.

#### Generation totals

`acquisitions` 201233, `calls` 201233, `fallback` 20335, `fresh` 4, `heads` 201233, `large` 17985, `ok` 200663, `small` 162913

| Event | Count / opportunities | Base |
| --- | ---: | --- |
| `reacquired` | 0 / 201233 | `acquisitions` |
| `repeat_heads` | 0 / 201233 | `heads` |
| `selected` | 186 / 201233 | `calls` |
| `injected` | 186 / 186 | `selected` |
| `error.canceled.headers` | 186 / 201233 (0.09%) | `calls` |
| `error.deadline_exceeded.context` | 384 / 201233 (0.19%) | `calls` |

#### Generation 1

472.5 calls/s, 465.6 successful/s.

`acquisitions` 28348, `calls` 28348, `fallback` 2834, `heads` 28348, `large` 2579, `ok` 27935, `small` 22935

| Event | Count / opportunities | Base |
| --- | ---: | --- |
| `reacquired` | 0 / 28348 | `acquisitions` |
| `repeat_heads` | 0 / 28348 | `heads` |
| `selected` | 29 / 28348 | `calls` |
| `injected` | 29 / 29 | `selected` |
| `error.canceled.headers` | 29 / 28348 (0.10%) | `calls` |
| `error.deadline_exceeded.context` | 384 / 28348 (1.35%) | `calls` |

#### Generation 2

811.7 calls/s, 811.0 successful/s.

`acquisitions` 48701, `calls` 48701, `fallback` 4904, `fresh` 1, `heads` 48701, `large` 4312, `ok` 48661, `small` 39485

| Event | Count / opportunities | Base |
| --- | ---: | --- |
| `reacquired` | 0 / 48701 | `acquisitions` |
| `repeat_heads` | 0 / 48701 | `heads` |
| `selected` | 40 / 48701 | `calls` |
| `injected` | 40 / 40 | `selected` |
| `error.canceled.headers` | 40 / 48701 (0.08%) | `calls` |

#### Generation 3

716.8 calls/s, 715.9 successful/s.

`acquisitions` 43008, `calls` 43008, `fallback` 4428, `fresh` 1, `heads` 43008, `large` 3803, `ok` 42956, `small` 34777

| Event | Count / opportunities | Base |
| --- | ---: | --- |
| `reacquired` | 0 / 43008 | `acquisitions` |
| `repeat_heads` | 0 / 43008 | `heads` |
| `selected` | 52 / 43008 | `calls` |
| `injected` | 52 / 52 | `selected` |
| `error.canceled.headers` | 52 / 43008 (0.12%) | `calls` |

#### Generation 4

762.9 calls/s, 762.3 successful/s.

`acquisitions` 45784, `calls` 45784, `fallback` 4600, `fresh` 1, `heads` 45784, `large` 4115, `ok` 45745, `small` 37069

| Event | Count / opportunities | Base |
| --- | ---: | --- |
| `reacquired` | 0 / 45784 | `acquisitions` |
| `repeat_heads` | 0 / 45784 | `heads` |
| `selected` | 39 / 45784 | `calls` |
| `injected` | 39 / 39 | `selected` |
| `error.canceled.headers` | 39 / 45784 (0.09%) | `calls` |

#### Generation 5

590.0 calls/s, 589.6 successful/s.

`acquisitions` 35392, `calls` 35392, `fallback` 3569, `fresh` 1, `heads` 35392, `large` 3176, `ok` 35366, `small` 28647

| Event | Count / opportunities | Base |
| --- | ---: | --- |
| `reacquired` | 0 / 35392 | `acquisitions` |
| `repeat_heads` | 0 / 35392 | `heads` |
| `selected` | 26 / 35392 | `calls` |
| `injected` | 26 / 26 | `selected` |
| `error.canceled.headers` | 26 / 35392 (0.07%) | `calls` |

#### Process memory

| Memory | First | Peak | Last | Post GC |
| --- | ---: | ---: | ---: | ---: |
| rss_kb | 23252 | 27788 | 27108 | 19832 |
| heap_bytes | 5290552 | 8310720 | 6815368 | 2078640 |
| heap_live_slots | n/a | n/a | n/a | n/a |
| old_objects | n/a | n/a | n/a | n/a |
| gc | 20 | 6147 | 6147 | 6159 |
| major_gc | n/a | n/a | n/a | n/a |
| uordblks | n/a | n/a | n/a | n/a |
| fordblks | n/a | n/a | n/a | n/a |

## falcon

Relay switches at 60.0103, 120.0216, 180.0085, 240.0058 s.

Rolling drain of generation 1 requested at 60.0119 s.

Rolling drain of generation 2 requested at 120.0282 s.

Rolling drain of generation 3 requested at 180.013 s.

Rolling drain of generation 4 requested at 240.0109 s.

Final drain of generation 5 requested at 300.0696 s.

### server (ruby 4.0.9 (2026-10-23 revision 3e93b23afc) +PRISM [x86_64-linux])

Last finish at 300.358 s.

#### Generation totals

`active` 0, `active_at_drain` 235, `bodies` 11970, `closed` 11970, `closing` 0, `closing_at_drain` 1, `drains` 10, `fallback_requests` 11970, `graceful` 5, `output.1024` 200068, `output.196608` 11970, `output.65536` 22104, `pending` 0, `pending_at_drain` 15, `requests` 234142, `resets` 196, `retiring_active` 251, `retiring_closing` 0, `retiring_pending` 15

| Event | Count / opportunities | Base |
| --- | ---: | --- |
| `fallback_reset` | 14 / 11970 | `fallback_requests` |
| `after_eof` | 0 / 14 | `fallback_reset` |
| `eof` | 11956 / 11970 | `bodies` |
| `other_close_error` | 0 / 11970 | `closed` |
| `expired` | 0 / 10 | `drains` |
| `credit.1024` | 48688 / 200068 | `output.1024` |
| `credit.65536` | 10147 / 22104 | `output.65536` |
| `credit.196608` | 20284 / 11970 | `output.196608` |
| `reset.8` | 196 / 196 | `resets` |

#### Generation 1

Drain took 0.12535 s.

`active` 0, `active_at_drain` 63, `bodies` 2162, `closed` 2162, `closing` 0, `closing_at_drain` 1, `drains` 2, `fallback_requests` 2162, `graceful` 1, `output.1024` 38037, `output.196608` 2162, `output.65536` 4051, `pending` 0, `pending_at_drain` 3, `requests` 44250, `resets` 41, `retiring_active` 62, `retiring_closing` 0, `retiring_pending` 4

| Event | Count / opportunities | Base |
| --- | ---: | --- |
| `fallback_reset` | 3 / 2162 | `fallback_requests` |
| `after_eof` | 0 / 3 | `fallback_reset` |
| `eof` | 2159 / 2162 | `bodies` |
| `other_close_error` | 0 / 2162 | `closed` |
| `expired` | 0 / 2 | `drains` |
| `credit.1024` | 11799 / 38037 | `output.1024` |
| `credit.65536` | 2534 / 4051 | `output.65536` |
| `credit.196608` | 5486 / 2162 | `output.196608` |
| `reset.8` | 41 / 41 | `resets` |

#### Generation 2

Drain took 0.08745 s.

`active` 0, `active_at_drain` 62, `bodies` 2454, `closed` 2454, `closing` 0, `closing_at_drain` 0, `drains` 2, `fallback_requests` 2454, `graceful` 1, `output.1024` 40155, `output.196608` 2454, `output.65536` 4534, `pending` 0, `pending_at_drain` 7, `requests` 47143, `resets` 48, `retiring_active` 63, `retiring_closing` 0, `retiring_pending` 7

| Event | Count / opportunities | Base |
| --- | ---: | --- |
| `fallback_reset` | 3 / 2454 | `fallback_requests` |
| `after_eof` | 0 / 3 | `fallback_reset` |
| `eof` | 2451 / 2454 | `bodies` |
| `other_close_error` | 0 / 2454 | `closed` |
| `expired` | 0 / 2 | `drains` |
| `credit.1024` | 9732 / 40155 | `output.1024` |
| `reset.8` | 48 / 48 | `resets` |
| `credit.65536` | 2030 / 4534 | `output.65536` |
| `credit.196608` | 3900 / 2454 | `output.196608` |

#### Generation 3

Drain took 0.11691 s.

`active` 0, `active_at_drain` 64, `bodies` 2508, `closed` 2508, `closing` 0, `closing_at_drain` 0, `drains` 2, `fallback_requests` 2508, `graceful` 1, `output.1024` 40989, `output.196608` 2508, `output.65536` 4618, `pending` 0, `pending_at_drain` 3, `requests` 48115, `resets` 37, `retiring_active` 64, `retiring_closing` 0, `retiring_pending` 2

| Event | Count / opportunities | Base |
| --- | ---: | --- |
| `fallback_reset` | 2 / 2508 | `fallback_requests` |
| `after_eof` | 0 / 2 | `fallback_reset` |
| `eof` | 2506 / 2508 | `bodies` |
| `other_close_error` | 0 / 2508 | `closed` |
| `expired` | 0 / 2 | `drains` |
| `credit.1024` | 6482 / 40989 | `output.1024` |
| `credit.65536` | 1411 / 4618 | `output.65536` |
| `credit.196608` | 2552 / 2508 | `output.196608` |
| `reset.8` | 37 / 37 | `resets` |

#### Generation 4

Drain took 0.14724 s.

`active` 0, `active_at_drain` 46, `bodies` 2415, `closed` 2415, `closing` 0, `closing_at_drain` 0, `drains` 2, `fallback_requests` 2415, `graceful` 1, `output.1024` 40102, `output.196608` 2415, `output.65536` 4415, `pending` 0, `pending_at_drain` 2, `requests` 46932, `resets` 32, `retiring_active` 62, `retiring_closing` 0, `retiring_pending` 2

| Event | Count / opportunities | Base |
| --- | ---: | --- |
| `fallback_reset` | 3 / 2415 | `fallback_requests` |
| `after_eof` | 0 / 3 | `fallback_reset` |
| `eof` | 2412 / 2415 | `bodies` |
| `other_close_error` | 0 / 2415 | `closed` |
| `expired` | 0 / 2 | `drains` |
| `credit.1024` | 8946 / 40102 | `output.1024` |
| `credit.196608` | 3515 / 2415 | `output.196608` |
| `credit.65536` | 1804 / 4415 | `output.65536` |
| `reset.8` | 32 / 32 | `resets` |

#### Generation 5

Drain took 0.00266 s.

`active` 0, `active_at_drain` 0, `bodies` 2431, `closed` 2431, `closing` 0, `closing_at_drain` 0, `drains` 2, `fallback_requests` 2431, `graceful` 1, `output.1024` 40785, `output.196608` 2431, `output.65536` 4486, `pending` 0, `pending_at_drain` 0, `requests` 47702, `resets` 38, `retiring_active` 0, `retiring_closing` 0, `retiring_pending` 0

| Event | Count / opportunities | Base |
| --- | ---: | --- |
| `fallback_reset` | 3 / 2431 | `fallback_requests` |
| `after_eof` | 0 / 3 | `fallback_reset` |
| `eof` | 2428 / 2431 | `bodies` |
| `other_close_error` | 0 / 2431 | `closed` |
| `expired` | 0 / 2 | `drains` |
| `credit.1024` | 11729 / 40785 | `output.1024` |
| `credit.196608` | 4831 / 2431 | `output.196608` |
| `credit.65536` | 2368 / 4486 | `output.65536` |
| `reset.8` | 38 / 38 | `resets` |

#### Process memory

| Memory | First | Peak | Last | Post GC |
| --- | ---: | ---: | ---: | ---: |
| rss_kb | 71312 | 123856 | 123856 | 124432 |
| heap_bytes | n/a | n/a | n/a | n/a |
| heap_live_slots | 143775 | 273118 | 232068 | 101109 |
| old_objects | 100960 | 116188 | 116188 | 101084 |
| gc | 16 | 1369 | 1369 | 1374 |
| major_gc | 4 | 7 | 7 | 8 |
| uordblks | 33238512 | 66103392 | 53093008 | 20590928 |
| fordblks | 15348240 | 37551456 | 36662640 | 69369520 |

### relay (go1.27.3)

Last finish at 300.3377 s.

#### Generation totals

`paired` 10

#### Generation 1

`paired` 2

#### Generation 2

`paired` 2

#### Generation 3

`paired` 2

#### Generation 4

`paired` 2

#### Generation 5

`paired` 2

#### Process memory

| Memory | First | Peak | Last | Post GC |
| --- | ---: | ---: | ---: | ---: |
| rss_kb | 14724 | 17552 | 17240 | 17252 |
| heap_bytes | 1654160 | 3163560 | 2077200 | 1540296 |
| heap_live_slots | n/a | n/a | n/a | n/a |
| old_objects | n/a | n/a | n/a | n/a |
| gc | 0 | 2 | 2 | 3 |
| major_gc | n/a | n/a | n/a | n/a |
| uordblks | n/a | n/a | n/a | n/a |
| fordblks | n/a | n/a | n/a | n/a |

### driver (go1.27.3)

Last finish at 300.336 s.

118652 calls, 395.5 calls/s, 395.1 successful/s.

#### Generation totals

`acquisitions` 118652, `calls` 118652, `fallback` 11970, `fresh` 4, `heads` 118652, `large` 10571, `ok` 118532, `small` 96111

| Event | Count / opportunities | Base |
| --- | ---: | --- |
| `reacquired` | 0 / 118652 | `acquisitions` |
| `repeat_heads` | 0 / 118652 | `heads` |
| `selected` | 120 / 118652 | `calls` |
| `injected` | 120 / 120 | `selected` |
| `error.canceled.headers` | 120 / 118652 (0.10%) | `calls` |

#### Generation 1

365.8 calls/s, 365.5 successful/s.

`acquisitions` 21954, `calls` 21954, `fallback` 2162, `heads` 21954, `large` 1945, `ok` 21931, `small` 17847

| Event | Count / opportunities | Base |
| --- | ---: | --- |
| `reacquired` | 0 / 21954 | `acquisitions` |
| `repeat_heads` | 0 / 21954 | `heads` |
| `selected` | 23 / 21954 | `calls` |
| `injected` | 23 / 23 | `selected` |
| `error.canceled.headers` | 23 / 21954 (0.10%) | `calls` |

#### Generation 2

400.6 calls/s, 400.1 successful/s.

`acquisitions` 24040, `calls` 24040, `fallback` 2454, `fresh` 1, `heads` 24040, `large` 2135, `ok` 24011, `small` 19451

| Event | Count / opportunities | Base |
| --- | ---: | --- |
| `reacquired` | 0 / 24040 | `acquisitions` |
| `repeat_heads` | 0 / 24040 | `heads` |
| `selected` | 29 / 24040 | `calls` |
| `injected` | 29 / 29 | `selected` |
| `error.canceled.headers` | 29 / 24040 (0.12%) | `calls` |

#### Generation 3

414.2 calls/s, 413.7 successful/s.

`acquisitions` 24844, `calls` 24844, `fallback` 2506, `fresh` 1, `heads` 24844, `large` 2261, `ok` 24818, `small` 20077

| Event | Count / opportunities | Base |
| --- | ---: | --- |
| `reacquired` | 0 / 24844 | `acquisitions` |
| `repeat_heads` | 0 / 24844 | `heads` |
| `selected` | 26 / 24844 | `calls` |
| `injected` | 26 / 26 | `selected` |
| `error.canceled.headers` | 26 / 24844 (0.10%) | `calls` |

#### Generation 4

399.2 calls/s, 398.8 successful/s.

`acquisitions` 23949, `calls` 23949, `fallback` 2415, `fresh` 1, `heads` 23949, `large` 2106, `ok` 23929, `small` 19428

| Event | Count / opportunities | Base |
| --- | ---: | --- |
| `reacquired` | 0 / 23949 | `acquisitions` |
| `repeat_heads` | 0 / 23949 | `heads` |
| `selected` | 20 / 23949 | `calls` |
| `injected` | 20 / 20 | `selected` |
| `error.canceled.headers` | 20 / 23949 (0.08%) | `calls` |

#### Generation 5

397.8 calls/s, 397.4 successful/s.

`acquisitions` 23865, `calls` 23865, `fallback` 2433, `fresh` 1, `heads` 23865, `large` 2124, `ok` 23843, `small` 19308

| Event | Count / opportunities | Base |
| --- | ---: | --- |
| `reacquired` | 0 / 23865 | `acquisitions` |
| `repeat_heads` | 0 / 23865 | `heads` |
| `selected` | 22 / 23865 | `calls` |
| `injected` | 22 / 22 | `selected` |
| `error.canceled.headers` | 22 / 23865 (0.09%) | `calls` |

#### Process memory

| Memory | First | Peak | Last | Post GC |
| --- | ---: | ---: | ---: | ---: |
| rss_kb | 23124 | 25512 | 23928 | 23120 |
| heap_bytes | 6174472 | 6591216 | 3916936 | 2070352 |
| heap_live_slots | n/a | n/a | n/a | n/a |
| old_objects | n/a | n/a | n/a | n/a |
| gc | 8 | 4755 | 4755 | 4773 |
| major_gc | n/a | n/a | n/a | n/a |
| uordblks | n/a | n/a | n/a | n/a |
| fordblks | n/a | n/a | n/a | n/a |

### client (ruby 4.0.9 (2026-10-23 revision 3e93b23afc) +PRISM [x86_64-linux])

Last finish at 300.3349 s.

115490 calls, 385.0 calls/s, 385.0 successful/s.

#### Generation totals

`calls` 115490, `connection.attempt_finished` 4, `connection.connection_closed` 5, `connection.counts_changed` 48, `connection.state_changed` 15, `goaways` 8, `heads` 115490, `large` 11533, `ok` 115490, `output.1024` 103957, `output.65536` 11533, `responses` 115490, `small` 103957

| Event | Count / opportunities | Base |
| --- | ---: | --- |
| `resets` | 0 / 115490 | `heads` |
| `held_reset` | 0 / 0 | `resets` |
| `response_overlap` | 0 / 115490 | `responses` |
| `goaway_overlap` | 0 / 8 | `goaways` |
| `goaway_refused` | 0 / 115490 | `heads` |
| `head_refused` | 0 / 0 | `goaway_refused` |
| `writer_registered` | 0 / 0 | `head_refused` |
| `stream_refused` | 0 / 0 | `stream_attempts` |
| `unsent_reroutes` | 2 / 115490 | `calls` |
| `retry_decisions` | 0 / 0 | `refused` |
| `retry_heads` | 0 / 115490 | `heads` |
| `credit.1024` | 570 / 103957 | `output.1024` |
| `credit.65536` | 12008 / 11533 | `output.65536` |

#### Generation 1

371.4 calls/s, 371.4 successful/s.

`calls` 22285, `heads` 22285, `large` 2105, `ok` 22285, `output.1024` 20180, `output.65536` 2105, `responses` 22285, `small` 20180

| Event | Count / opportunities | Base |
| --- | ---: | --- |
| `resets` | 0 / 22285 | `heads` |
| `held_reset` | 0 / 0 | `resets` |
| `response_overlap` | 0 / 22285 | `responses` |
| `goaway_overlap` | 0 / 0 | `goaways` |
| `goaway_refused` | 0 / 22285 | `heads` |
| `head_refused` | 0 / 0 | `goaway_refused` |
| `writer_registered` | 0 / 0 | `head_refused` |
| `stream_refused` | 0 / 0 | `stream_attempts` |
| `unsent_reroutes` | 0 / 22285 | `calls` |
| `retry_decisions` | 0 / 0 | `refused` |
| `retry_heads` | 0 / 22285 | `heads` |
| `credit.1024` | 118 / 20180 | `output.1024` |
| `credit.65536` | 2225 / 2105 | `output.65536` |

#### Generation 2

385.0 calls/s, 385.0 successful/s.

`calls` 23107, `connection.attempt_finished` 1, `connection.connection_closed` 1, `connection.counts_changed` 29, `connection.state_changed` 3, `goaways` 2, `heads` 23107, `large` 2400, `ok` 23107, `output.1024` 20707, `output.65536` 2400, `responses` 23107, `small` 20707

| Event | Count / opportunities | Base |
| --- | ---: | --- |
| `resets` | 0 / 23107 | `heads` |
| `held_reset` | 0 / 0 | `resets` |
| `response_overlap` | 0 / 23107 | `responses` |
| `goaway_overlap` | 0 / 2 | `goaways` |
| `goaway_refused` | 0 / 23107 | `heads` |
| `head_refused` | 0 / 0 | `goaway_refused` |
| `writer_registered` | 0 / 0 | `head_refused` |
| `stream_refused` | 0 / 0 | `stream_attempts` |
| `unsent_reroutes` | 0 / 23107 | `calls` |
| `retry_decisions` | 0 / 0 | `refused` |
| `retry_heads` | 0 / 23107 | `heads` |
| `credit.1024` | 106 / 20707 | `output.1024` |
| `credit.65536` | 2508 / 2400 | `output.65536` |

#### Generation 3

387.8 calls/s, 387.8 successful/s.

`calls` 23264, `connection.attempt_finished` 1, `connection.connection_closed` 1, `connection.counts_changed` 1, `connection.state_changed` 3, `goaways` 2, `heads` 23260, `large` 2357, `ok` 23264, `output.1024` 20903, `output.65536` 2357, `responses` 23260, `small` 20907

| Event | Count / opportunities | Base |
| --- | ---: | --- |
| `resets` | 0 / 23260 | `heads` |
| `held_reset` | 0 / 0 | `resets` |
| `response_overlap` | 0 / 23260 | `responses` |
| `goaway_overlap` | 0 / 2 | `goaways` |
| `goaway_refused` | 0 / 23260 | `heads` |
| `head_refused` | 0 / 0 | `goaway_refused` |
| `writer_registered` | 0 / 0 | `head_refused` |
| `stream_refused` | 0 / 0 | `stream_attempts` |
| `unsent_reroutes` | 0 / 23264 | `calls` |
| `retry_decisions` | 0 / 0 | `refused` |
| `retry_heads` | 0 / 23260 | `heads` |
| `credit.1024` | 135 / 20903 | `output.1024` |
| `credit.65536` | 2456 / 2357 | `output.65536` |

#### Generation 4

382.6 calls/s, 382.6 successful/s.

`calls` 22957, `connection.attempt_finished` 1, `connection.connection_closed` 1, `connection.counts_changed` 1, `connection.state_changed` 3, `goaways` 1, `heads` 22959, `large` 2304, `ok` 22957, `output.1024` 20656, `output.65536` 2303, `responses` 22959, `small` 20653

| Event | Count / opportunities | Base |
| --- | ---: | --- |
| `resets` | 0 / 22959 | `heads` |
| `held_reset` | 0 / 0 | `resets` |
| `response_overlap` | 0 / 22959 | `responses` |
| `goaway_overlap` | 0 / 1 | `goaways` |
| `goaway_refused` | 0 / 22959 | `heads` |
| `head_refused` | 0 / 0 | `goaway_refused` |
| `writer_registered` | 0 / 0 | `head_refused` |
| `stream_refused` | 0 / 0 | `stream_attempts` |
| `unsent_reroutes` | 0 / 22957 | `calls` |
| `retry_decisions` | 0 / 0 | `refused` |
| `retry_heads` | 0 / 22959 | `heads` |
| `credit.1024` | 108 / 20656 | `output.1024` |
| `credit.65536` | 2372 / 2303 | `output.65536` |

#### Generation 5

398.0 calls/s, 398.0 successful/s.

`calls` 23877, `connection.attempt_finished` 1, `connection.connection_closed` 2, `connection.counts_changed` 17, `connection.state_changed` 6, `goaways` 3, `heads` 23879, `large` 2367, `ok` 23877, `output.1024` 21511, `output.65536` 2368, `responses` 23879, `small` 21510

| Event | Count / opportunities | Base |
| --- | ---: | --- |
| `resets` | 0 / 23879 | `heads` |
| `held_reset` | 0 / 0 | `resets` |
| `response_overlap` | 0 / 23879 | `responses` |
| `goaway_overlap` | 0 / 3 | `goaways` |
| `goaway_refused` | 0 / 23879 | `heads` |
| `head_refused` | 0 / 0 | `goaway_refused` |
| `writer_registered` | 0 / 0 | `head_refused` |
| `stream_refused` | 0 / 0 | `stream_attempts` |
| `unsent_reroutes` | 2 / 23877 | `calls` |
| `retry_decisions` | 0 / 0 | `refused` |
| `retry_heads` | 0 / 23879 | `heads` |
| `credit.65536` | 2447 / 2368 | `output.65536` |
| `credit.1024` | 103 / 21511 | `output.1024` |

#### Process memory

| Memory | First | Peak | Last | Post GC |
| --- | ---: | ---: | ---: | ---: |
| rss_kb | 56784 | 75292 | 74956 | 74956 |
| heap_bytes | n/a | n/a | n/a | n/a |
| heap_live_slots | 115964 | 151750 | 134762 | 93638 |
| old_objects | 92743 | 96563 | 96563 | 93352 |
| gc | 14 | 1087 | 1087 | 1092 |
| major_gc | 4 | 5 | 5 | 6 |
| uordblks | 28978112 | 42042160 | 29260304 | 18865776 |
| fordblks | 5641280 | 20814864 | 18376176 | 28770704 |

## rack

Final drain of generation 1 requested at 300.1768 s.

### server (ruby 4.0.9 (2026-10-23 revision 3e93b23afc) +PRISM [x86_64-linux])

Last finish at 300.4434 s.

#### Generation 1

Drain took 0.02396 s.

`active` 0, `closing` 0, `graceful` 1, `pending` 0, `requests` 58048, `retiring_active` 0, `retiring_closing` 0, `retiring_pending` 0

#### Process memory

| Memory | First | Peak | Last | Post GC |
| --- | ---: | ---: | ---: | ---: |
| rss_kb | 111164 | 160784 | 144876 | 144980 |
| heap_bytes | n/a | n/a | n/a | n/a |
| heap_live_slots | 141495 | 170201 | 157931 | 100429 |
| old_objects | 102259 | 107939 | 107939 | 100186 |
| gc | 16 | 737 | 737 | 741 |
| major_gc | 5 | 11 | 11 | 12 |
| uordblks | 76683232 | 107368960 | 84939168 | 20295632 |
| fordblks | 14198816 | 67220672 | 26349152 | 92041264 |

### driver (go1.27.3)

Last finish at 300.4305 s.

58048 calls, 193.5 calls/s, 193.5 successful/s.

#### Generation 1

193.5 calls/s, 193.5 successful/s.

`acquisitions` 58048, `calls` 58048, `heads` 58048, `large` 58048, `ok` 58048

| Event | Count / opportunities | Base |
| --- | ---: | --- |
| `reacquired` | 0 / 58048 | `acquisitions` |
| `repeat_heads` | 0 / 58048 | `heads` |

#### Process memory

| Memory | First | Peak | Last | Post GC |
| --- | ---: | ---: | ---: | ---: |
| rss_kb | 23248 | 38616 | 36340 | 25124 |
| heap_bytes | 5167856 | 18641648 | 10128104 | 2154680 |
| heap_live_slots | n/a | n/a | n/a | n/a |
| old_objects | n/a | n/a | n/a | n/a |
| gc | 17 | 2748 | 2748 | 2760 |
| major_gc | n/a | n/a | n/a | n/a |
| uordblks | n/a | n/a | n/a | n/a |
| fordblks | n/a | n/a | n/a | n/a |
