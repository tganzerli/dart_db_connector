# Round-trip amortisation: pipelining, batching, multi-read and bulk writes

A call into the native library costs nanoseconds (see [`ffi-overhead.md`](ffi-overhead.md)); a round trip
to the database costs hundreds of microseconds. So the levers that move throughput are the ones that send
more work per round trip. This page collects the A/B measurements of those levers across the three
networked databases. Each A/B compares the same build of the connector with and without one lever.

## Result

Raw data, one row per comparison: [`round-trip-amortisation.csv`](round-trip-amortisation.csv). The
`source` column says where each number comes from: `aggregate` rows are derived from the versioned
per-session aggregates; `page-table` rows are transcribed from the result tables of the original report,
because the aggregated files for those two batteries were not kept.

### PostgreSQL

| Lever | What it removes | Topology | Without | With | Change |
|---|---|---|---:|---:|---:|
| Pipeline mode (10 inserts in a transaction) | 11 of 12 round trips | 1 connection | 832.2 tx/s | 3,895.8 tx/s | 4.68x |
| `BEGIN` fused into the first statement (mean of 5 repetitions) | 1 of 3 round trips | 1x1 | p50 543.6 µs | p50 365.6 µs | −32.7% |
| | | | p95 1,216.2 µs | p95 674.6 µs | −44.5% |
| | | | 1,624.0 tx/s | 2,387.1 tx/s | +47.0% |
| Multi-read (independent reads of a TPC-C transaction in one round trip) | several reads per transaction | 1x1 | | | +73.2% tx/s |
| | | 4x4 | | | +93.9% tx/s |

The pipeline row comes from [`pipeline-vs-sequential.md`](pipeline-vs-sequential.md). For multi-read, only
the relative change is given, on purpose; see the caveats.

### MySQL

TPC-C, transactions per second and latency in milliseconds:

| Lever | Topology | Without | With | Change |
|---|---|---:|---:|---:|
| Write batching (the writes of a transaction in one round trip) | 1x1 | 404.8 tx/s | 456.9 tx/s | +12.9% |
| | 4x4 | 1,035.9 tx/s | 1,332.4 tx/s | +28.6% |
| Multi-read, on top of write batching | 1x1 | 610.3 tx/s | 774.3 tx/s | +26.9% |
| | 4x4 | 1,385.9 tx/s | 1,775.8 tx/s | +28.1% |

| Lever | Topology | p50 without | p50 with | p99 without | p99 with |
|---|---|---:|---:|---:|---:|
| Write batching | 1x1 | 2.11 | 1.84 | 8.98 | 7.29 |
| | 4x4 | 12.52 | 8.96 | 51.98 | 50.80 |
| Multi-read, on top of write batching | 1x1 | 1.22 | 1.09 | 4.61 | 4.14 |
| | 4x4 | 8.50 | 4.99 | 44.50 | **50.78** |

### MongoDB

Bulk inserts (`insertMany`) against one insert per call, documents per second, mean of 5 sessions:

| Driver | Topology | Batch 1 | Batch 10 | Batch 100 | Batch 500 |
|---|---|---:|---:|---:|---:|
| this-connector | 1x1 | 13,141 | 82,565 | 177,550 | **199,713** |
| go-mongo-driver-1.17.1 | 1x1 | 17,997 | 84,633 | 123,188 | 153,750 |
| dart-mongo_dart-0.10.9 | 1x1 | 13,239 | 49,175 | 61,081 | 51,728 |
| this-connector | 4x4 | 35,861 | 217,816 | 270,490 | 256,343 |
| go-mongo-driver-1.17.1 | 4x4 | 22,237 | 164,753 | 272,469 | 280,616 |
| dart-mongo_dart-0.10.9 | 4x4 | 33,578 | 69,495 | 65,193 | 52,650 |

## Reading it

- **Only the `BEGIN` fusion lands on what its round-trip count predicts.** It removes one of three round
  trips and cuts the median by 32.7%, against a theoretical 33%. Pipelining removes eleven of twelve and
  multiplies throughput by 4.68, well below the roughly 12x a round-trip count alone would suggest. The
  other levers have no such prediction to check against.
- **Gains are larger at 4x4** for MySQL write batching (+12.9% at 1x1, +28.6% at 4x4) and for PostgreSQL
  multi-read (+73.2% and +93.9%); these batteries do not isolate why.
- **Batching can move the median and the tail in different directions.** MySQL multi-read at 4x4 cuts the
  median by 41% but raises p99 by 14% (44.50 to 50.78 ms), to 10.2 times the median: the typical
  transaction gets faster while the slowest get slower. Longer queueing under 16 connections is a likely
  reading, not isolated in this battery.
- **Bulk inserts scale 15.2x** for this connector at one connection, from batch 1 to 500. At 4x4, from
  batch 100 up, this connector and Go are statistically tied (overlapping confidence intervals), while
  `mongo_dart` peaks at batch 10 to 100 and falls back at 500.

## Setup

- **Hardware:** Apple M4, 10 cores, 16 GB, macOS 15.7.
- **Isolation:** the multi-read, MySQL batching and MongoDB batteries run each session in fresh Docker
  containers (database recreated and seeded). The MySQL A/Bs run both arms in the same session; the
  PostgreSQL multi-read arms are separate sessions. The `BEGIN` A/B runs both arms in one process on a warm
  connection, alternating their order between repetitions; the pipeline setup is in its own report.
- **PostgreSQL `BEGIN` fusion:** a synthetic short transaction (`BEGIN; SELECT 1; COMMIT`), simple query
  protocol, one connection, 500 warm-up transactions discarded, 5 repetitions x 5,000 transactions per arm.
  The table gives the mean of the five repetitions.
- **PostgreSQL multi-read and MySQL batching:** TPC-C subset, 3 warehouses, standard mix (about 45%
  new-order, 43% payment, the rest split between the other three); 5 repetitions x 5,000 transactions per
  session for PostgreSQL (database limited to 2 vCPU), 3 x 5,000 for MySQL. Both arms are the same build,
  switching only the lever.
- **MongoDB bulk inserts:** YCSB-style insert workload, 5 sessions per cell, 95% CI by Student-t.
- **Topologies:** 1x1 is one connection; 4x4 is four isolates with four connections each.

## Reproduce

The harnesses are in [`harness-dart/scripts/`](../harness-dart/scripts/): `pipeline_vs_sequential.dart`,
`txn_short_ab.dart` (`BEGIN` fusion), `transactions_native_multiread.dart` (PostgreSQL multi-read),
`transactions_native_mysql_batched.dart` and `transactions_native_mysql_readmulti.dart` (MySQL), and the
YCSB scripts under `ycsb/` (MongoDB). The driver-level Docker runners in `benchmarks/docker`
(`run-driver-postgres.sh`, `run-driver-mysql.sh`, `run-driver-mongo.sh`) run the full grids; selecting the
lever arms needs the driver names from each script's header.

## Caveats

- **PostgreSQL multi-read: relative change only.** That battery ran on a connector build with a since-fixed
  bug that rolled back TPC-C write transactions, so the database served a lighter write load than the
  standard mix. Both arms ran under the same bug, which makes the relative change meaningful; the absolute
  transactions per second are not representative and are omitted.
- **The MySQL rows cannot be chained.** Write batching and multi-read were measured in separate batteries;
  the "with batching" arm of the first (456.9 tx/s at 1x1) and the "without" arm of the second (610.3) come
  from different sessions and should not be compared with each other.
- **Early driver versions.** These A/Bs were taken while each lever was introduced; later work on the
  drivers changed their absolute numbers. The headline numbers per database are in
  [`../RESULTS.md`](../RESULTS.md).
- **One machine, Apple M4 only.**
