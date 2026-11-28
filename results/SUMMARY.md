| Fault | Mode | Run | Acknowledged | Lost | Ambiguous (present) | Failed (present) | Writes stopped (s) | p50 / p99 ms |
|---|---|---|---|---|---|---|---|---|
| switchover | async | c-switchover-async-1 | 116,455 | **0** | 0 (0) | 62 (0) | 2.1 | 1 / 14 |
| stop | async | c-stop-async-1 | 115,409 | **0** | 0 (0) | 69 (0) | 2.2 | 1 / 10 |
| kill | async | c-kill-async-1 | 85,016 | **0** | 8 (0) | 25,693 (0) | 43.5 | 1 / 7 |
| kill | async | kill-async-1b | 84,159 | **0** | 8 (0) | 26,605 (0) | 44.3 | 1 / 9 |
| pause | async | c-pause-async-1 | 85,189 | **0** | 8 (0) | 25,213 (0) | 41.8 | 1 / 20 |
| partition | async | c-partition-async-1 | 103,291 | **18,414** | 0 (0) | 11,392 (0) | 20.5 | 1 / 7 |
| partition | async | part-async-1 | 101,559 | **18,021** | 0 (0) | 8,364 (0) | 21.8 | 1 / 9 |
| partition | async | part-async-2 | 101,457 | **19,247** | 0 (0) | 9,810 (0) | 20.9 | 1 / 7 |
| etcd-quorum | async | c-etcd-quorum-async-1 | 118,633 | **0** | 0 (0) | 0 (0) | none | 1 / 10 |
