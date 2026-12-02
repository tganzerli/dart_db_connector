# MySQL: HTTP end-to-end and driver-level TPC-C

How does this connector do on MySQL, against the pure-Dart `mysql_client` and against Go? Two levels: an
HTTP back end serving the TechEmpower endpoints, and the driver alone running TPC-C.

## Result

### HTTP end-to-end, pool 64

Requests per second, mean of 5 independent sessions, 4 vCPU per container. Raw data:
[`mysql.csv`](mysql.csv).

| Endpoint | this-connector | dart-mysql_client-0.0.27 | go-sql-driver-mysql-1.8.1 |
|---|---:|---:|---:|
| `/db` | 26,053 | 23,484 | **49,848** |
| `/fortunes` | 19,470 | 16,185 | **39,754** |
| `/queries` (20) | **9,617** | 0 (collapse) | 2,849 |
| `/updates` (20) | **2,541** | 0 (collapse) | 539 |

p99 latency, mean of the per-session p99, in milliseconds:

| Endpoint | this-connector | dart-mysql_client-0.0.27 | go-sql-driver-mysql-1.8.1 |
|---|---:|---:|---:|
| `/db` | 3.5 | 3.3 | 61.4 |
| `/fortunes` | 4.1 | 4.6 | 28.9 |
| `/queries` | 18.6 | n/a | 153.6 |
| `/updates` | 78.3 | n/a | 307.6 |

### HTTP end-to-end, pool 1

| Endpoint | this-connector | dart-mysql_client-0.0.27 | go-sql-driver-mysql-1.8.1 |
|---|---:|---:|---:|
| `/db` | 11,621 | **23,518** | 9,220 |
| `/fortunes` | 10,376 | **16,295** | 16,156 |
| `/queries` (20) | **3,182** | 0 (collapse) | 482 |
| `/updates` (20) | **1,244** | 0 (collapse) | 136 |

### Driver level, TPC-C

Transactions per second, 5 sessions x 5 repetitions x 10,000 transactions:

| Topology | this-connector | dart-mysql_client-0.0.27 | go-sql-driver-mysql-1.8.1 |
|---|---:|---:|---:|
| 1x1 | 539.5 | 578.7 | **735.4** |
| 4x4 | **914.7** | 790.3 | 777.9 |

## Reading it

- **Against the pure-Dart driver**, this connector wins `/db` by 10.9% and `/fortunes` by 20.3% at pool
  64, both distinguishable (Welch p < 0.001). On `/queries` and `/updates`, `mysql_client` completes no
  request at all under this load (see below).
- **Go leads the single-query endpoints by about 2x**, and pays for it in the tail: p99 of 61 ms on `/db`
  against 3.5 ms for both Dart stacks.
- **On the 20-query endpoints this connector leads Go by 3.4x and 4.7x.** This is a comparison of
  mechanisms, not of identical code. Each server uses what a project would write with that driver: this
  connector sends the 20 reads of `/queries` in one round trip (`executeMultiRead`), and on `/updates`
  batches the reads and the writes inside one transaction; the Go server runs 20 goroutines, one query
  each (one transaction per update). The lead measures the batching primitive as much as the driver.
- **With one connection the order changes.** The pure-Dart `mysql_client` leads `/db` and `/fortunes`;
  this connector's model, a native thread per connection, needs connections to scale.
- **The `mysql_client` collapse.** Each `/queries` or `/updates` request fires 20 queries in parallel
  (`Future.wait`); under 64 concurrent requests that is about 1,280 queries against a pool of 64. Every
  request times out and none completes in the measurement window. It is not a functional failure: a
  single request returns valid data, and the same server serves `/db` at about 23,500 rps under the same
  load. The cell is reported as 0 and excluded from ranking.
- **TPC-C inverts with topology.** Go leads with one connection; this connector leads at 4x4, 15.7%
  ahead of `mysql_client`.

## Setup

- **Hardware:** MacBook Air M4, 10 cores, 16 GB, macOS 15.7; Docker Desktop.
- **Database:** MySQL 8.4 (`mysql:8.4`, native password authentication). HTTP: TechEmpower `world`
  (10,000 rows) and `fortune`; `/queries` and `/updates` with 20 queries. TPC-C: 3 warehouses
  (9,000 customers, 100,000 items, 300,000 stock rows), deterministic seed.
- **Load (HTTP):** `wrk`, 64 connections, 20 s warm-up discarded, then the measured window; 4 vCPU and
  4 GB per container.
- **Isolation:** every measurement is its own Docker session: fresh database, seed, warm-up,
  measurement, teardown.
- **Drivers:** this connector (FFI over MariaDB Connector/C, native thread per connection) on Dart AOT;
  `mysql_client` 0.0.27 (pure Dart) on Dart AOT; Go 1.23 with `go-sql-driver/mysql` 1.8.1.
- **Statistics:** per-session mean as the unit of inference; 95% CI by Student-t; Welch and Mann-Whitney
  between adjacent drivers.

## Reproduce

From `benchmarks/docker`:

```bash
bash run-http-mysql-mongo.sh   # HTTP, MySQL and MongoDB stacks
bash run-driver-mysql.sh       # TPC-C
```

The servers in `benchmarks/http/dart-native-mysql`, `dart-pkg-mysql` and `go-mysql` are the ones measured
here; the header of `dart-native-mysql/bin/server.dart` lists the mechanism used per endpoint. See each
script's header for options. A full Docker VM disk makes MySQL hang instead of failing cleanly: prune the
build cache and check free space before a long run.

## Caveats

- **Arm64 only, as a headline.** On an Intel x86_64 machine, `mysql_client` edges out this connector on
  `/db` and ties on `/fortunes`, and leads TPC-C at 4x4. See [`cross-architecture.md`](cross-architecture.md).
- **Mechanism, not identical code**, on `/queries` and `/updates` (above).
- **Open-loop load generator** (`wrk`); p99 values are comparable within this battery only.
- **TPC-C at 4x4 has heavy tails for every driver** on some transaction type. The worst p99/p50 ratio is
  20.3 for Go (payment), 26.2 for this connector (stock-level) and 54.7 for `mysql_client` (stock-level).
  Per-transaction latency: [`mysql-tpcc-latency.csv`](mysql-tpcc-latency.csv).
