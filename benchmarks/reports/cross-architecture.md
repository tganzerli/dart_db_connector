# Cross-architecture validation: arm64 vs x86_64

Do the rankings measured on Apple Silicon hold on an x86_64 machine? The main batteries ran on an Apple M4.
A subset was re-run, with the same scripts and parameters, on an Intel laptop. The object here is the
**order** of the drivers on each machine, not the absolute numbers: the two machines differ by a factor of
4 to 6 in raw throughput, and nothing in this report compares absolute values across them.

## Result

Mean of 5 independent sessions per cell, with 95% confidence intervals in the raw data:
[`cross-architecture.csv`](cross-architecture.csv). In each row, drivers are listed from fastest to
slowest; `≈` marks confidence intervals that overlap.

### Driver level

| Database, workload | Topology | Apple M4 (arm64) | Intel i7-8750H (x86_64) | Order |
|---|---|---|---|---|
| PostgreSQL, TPC-C | 1x1 | this-connector > Java > pure-Dart > Go | this-connector > Java > pure-Dart > Go | preserved |
| PostgreSQL, TPC-C | 4x4 | this-connector > pure-Dart > Go > Java | this-connector > pure-Dart > Go > Java | preserved |
| MySQL, TPC-C | 1x1 | Go > pure-Dart > this-connector | Go > pure-Dart > this-connector | preserved |
| MySQL, TPC-C | 4x4 | **this-connector** > pure-Dart > Go | **pure-Dart** > this-connector > Go | inverted |
| MongoDB, YCSB A | 1x1 | Go > this-connector > pure-Dart | Go > this-connector > pure-Dart | preserved |
| MongoDB, YCSB C | 1x1 | Go > this-connector > pure-Dart | Go > this-connector > pure-Dart | preserved |
| MongoDB, YCSB A | 4x4 | **this-connector** > Go > pure-Dart | Go ≈ this-connector > pure-Dart | lead lost |
| MongoDB, YCSB C | 4x4 | **this-connector** > Go > pure-Dart | **Go** > this-connector > pure-Dart | inverted |

The values behind the rows where the lead changes:

| Database, workload, 4x4 | Machine | this-connector | pure-Dart | Go |
|---|---|---:|---:|---:|
| MySQL, TPC-C (tx/s) | Apple M4 | **914.7** | 790.3 | 777.9 |
| MySQL, TPC-C (tx/s) | Intel | 228.0 | **280.2** | 208.7 |
| MongoDB, YCSB A (ops/s) | Apple M4 | **35,984** | 12,157 | 20,054 |
| MongoDB, YCSB A (ops/s) | Intel | 6,891 | 3,455 | **6,995** |
| MongoDB, YCSB C (ops/s) | Apple M4 | **37,392** | 6,906 | 24,778 |
| MongoDB, YCSB C (ops/s) | Intel | 7,346 | 2,178 | **7,761** |

### HTTP end-to-end, pool 64

| Database, endpoint | Apple M4 (arm64) | Intel i7-8750H (x86_64) | This connector |
|---|---|---|---|
| PostgreSQL, `/db` | Go > Java > Rust > Node > **this** > Python > pure-Dart | Go > Java > Rust > Node > **this** > Python > pure-Dart | 5th, preserved |
| PostgreSQL, `/fortunes` | Go > Java > Rust > Node > **this** > Python > pure-Dart | Go > Rust > Java > Node > **this** > Python > pure-Dart | 5th, preserved |
| PostgreSQL, `/queries` | Go > **this** > Rust > Python > Java > pure-Dart > Node | Go > Java > Rust > **this** > Node > Python > pure-Dart | 2nd to 4th |
| PostgreSQL, `/updates` | Go > **this** > Node > Rust > Python > Java > pure-Dart | Java > Go > Rust > Node > **this** > Python > pure-Dart | 2nd to 5th |
| MySQL, `/db` | Go > **this** > pure-Dart | Go > pure-Dart > **this** | 2nd to 3rd |
| MySQL, `/fortunes` | Go > **this** > pure-Dart | Go > pure-Dart ≈ **this** | 2nd to tied |
| MySQL, `/queries` | **this** > Go > pure-Dart (0 rps) | **this** > Go > pure-Dart (0 rps) | 1st, preserved |
| MySQL, `/updates` | **this** > Go > pure-Dart (0 rps) | **this** > Go > pure-Dart (0 rps) | 1st, preserved |

On PostgreSQL HTTP, the ratio to the pure-Dart driver behind the same server held on x86_64: 2.04x on
`/db`, 2.14x on `/fortunes`, 3.10x on `/queries`, 3.11x on `/updates` (2.87x to 4.60x on the M4).

The tail does not carry over the same way. p99 in milliseconds, PostgreSQL HTTP, pool 64, mean of the
per-session p99 (the `p99_ms` column of the CSV):

| Endpoint | Apple M4: this connector | Apple M4: lowest other | Intel: this connector | Intel: lowest |
|---|---:|---:|---:|---:|
| `/db` | **3.0** | 11.1 (Python) | 21.8 | **19.2** (Rust) |
| `/fortunes` | **3.7** | 5.0 (Node) | 23.2 | **11.1** (Rust) |
| `/queries` | 142.4 | **106.0** (pure-Dart) | 172.6 | **82.9** (Go) |
| `/updates` | **112.6** | 124.8 (Node) | 576.3 | **214.1** (Go) |

On the M4 this connector has the lowest p99 on three of the four endpoints; on the Intel machine it has
none, ranking second on `/db`, third on `/fortunes` and `/queries`, and fifth on `/updates`.

## Reading it

- **PostgreSQL at driver level generalises.** Both topologies keep the same order on both machines, every
  adjacent pair distinguishable, over 8 million transactions. This is the strongest external-validity
  result of the project.
- **Single-connection orders generalise for every database.** All 1x1 rows are preserved.
- **The concurrency leads on MySQL and MongoDB do not.** At 4x4, this connector leads on the M4 and loses
  the lead on x86_64: the pure-Dart `mysql_client` overtakes it on MySQL TPC-C (by 22.9%), and Go overtakes
  it on MongoDB workload C, with workload A becoming a statistical tie. Those wins are conditional on
  arm64.
- **HTTP is mixed.** The advantage over the pure-Dart driver behind the same server holds on PostgreSQL;
  the place among other languages does not on the multi-query endpoints, and the lowest-tail result is
  arm64-only. On MySQL, the batched multi-query
  endpoints hold and the single-query ones slip by one place.

## Setup

- **Machine 1:** Apple M4, 10 cores, 16 GB, macOS 15.7.5; Docker Desktop with an arm64 Linux VM.
- **Machine 2:** Intel Core i7-8750H (2018), 6 cores / 12 threads at 2.2 GHz, 16 GB, macOS 15.7.4; Docker
  Desktop with an x86_64 Linux VM.
- **Pairing:** both machines ran the same subset with the same scripts, parameters and container limits,
  in the same period, so the comparison inside each machine is same-window. The M4 numbers here come from
  that paired run; they are within about 3% of the headline numbers in [`../RESULTS.md`](../RESULTS.md).
- **Driver level:** TPC-C for PostgreSQL (4 drivers) and MySQL (3), 5 sessions x 5 repetitions x 10,000
  transactions per cell; YCSB read workloads A and C for MongoDB (3 drivers), 5 sessions. Topology 1x1 is
  one connection; 4x4 is four isolates with four connections each.
- **HTTP:** the same endpoints, stacks, limits (4 vCPU per container) and load as
  [`postgres-http.md`](postgres-http.md), pool of 64 connections, 5 sessions per cell.
- **Statistics:** 95% CI by Student-t on the per-session means; Welch and Mann-Whitney between adjacent
  drivers.
- **Drivers:** PostgreSQL as in [`postgres-http.md`](postgres-http.md) and [`tpcc-tail-latency.md`](tpcc-tail-latency.md);
  MySQL: this connector, `mysql_client` 0.0.27, Go `go-sql-driver/mysql` 1.8.1; MongoDB: this connector,
  `mongo_dart` 0.10.9, Go `mongo-driver` 1.17.1.

## Reproduce

Run the same commands on both machines, from `benchmarks/docker`:

```bash
bash run-driver-postgres.sh   # TPC-C, PostgreSQL
bash run-driver-mysql.sh      # TPC-C, MySQL
bash run-driver-mongo.sh      # YCSB, MongoDB
bash run-http-postgres.sh --endpoints db,queries,updates,fortunes --topologies 64 --vcpus 4 --sessions 5
bash run-http-mysql-mongo.sh
```

The paired launcher that ran the subset on both machines at once is not part of this repository; the
scripts above run the same cells one machine at a time. See each script's header for the driver list and
session count.

## Caveats

- **The second machine is not a clean x86_64 control.** It is a 2018 laptop that throttled heavily during
  the run (CPU speed limit below 100% in about 97% of samples, mostly 80% to 85%). The throttle was steady
  and spread across drivers by the session rotation, and a sensitivity check found no ranking change
  between cold and warm sessions; still, "x86_64 against arm64" is confounded with CPU generation and
  thermal behaviour. Separating them needs a modern x86_64 machine without throttling.
- **Absolute values do not transfer between machines.** Only the orders are compared.
- **Not covered on x86_64:** SQLite, MongoDB HTTP and the CPU-cost measurements.
