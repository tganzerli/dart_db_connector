# Results

Measured with the harnesses in this directory. Every number below comes from
5 independent sessions per cell under strict isolation, with 95% confidence
intervals. Read [`README.md`](README.md) for the protocol, and the
[limitations](#limitations) section before quoting anything.

**Primary environment:** Apple M4 (arm64), 10-core, 16 GB, macOS 15.7.5, Docker
Desktop. **Second environment:** Intel i7-8750H (x86_64), 6-core.

In the tables, *developed* is this connector and *pub.dev* is the incumbent
pure-Dart package for the same database.

---

## PostgreSQL

### Driver level, TPC-C

Seven drivers, N = 5 sessions x 5 repetitions x 10 000 transactions (3.5M total),
same time window. Throughput in transactions per second:

| Topology | Leader | Second | Rest of the field |
|---|---|---|---|
| 1x1 | **developed 712.9** | Java 561.3 | Node 484.4 > pub.dev 383.1 > Python 367.7 ≈ Rust 366.1 > Go 337.1 |
| 4x4 | **developed 1790.2** | Node 1143.0 ≈ pub.dev 1126.5 ≈ Python 1122.8 | Go 1036.0 ≈ Rust 1035.9 > Java 497.3 |

The connector leads both topologies by a distinguishable margin. At 4x4 the tail
outlier moves to Java, which ran without an external connection pool (a declared
handicap); per-transaction p99 is in [`reports/tpcc-tail-latency.md`](reports/tpcc-tail-latency.md).

### HTTP end-to-end

TechEmpower-style endpoints, pool = 64, 4 vCPU, 5 sessions per cell, all seven
stacks in the same time window. Comparing this connector against the pub.dev driver
behind the same HTTP framework isolates the driver's contribution:

| Endpoint | developed | pub.dev | Ratio | CI | p99 developed vs Go |
|---|---|---|---|---|---|
| `/db` | **26 074** | 9 073 | 2.87x | separated | **3.0 ms** vs 93.2 ms |
| `/queries` (20) | **2 923** | 668 | 4.38x | separated | 142.4 ms vs 206.5 ms |
| `/updates` | **1 115** | 242 | 4.60x | separated | 112.6 ms vs 240.1 ms |
| `/fortunes` | **20 633** | 6 408 | 3.22x | separated | **3.7 ms** vs 34.0 ms |

Against the pub.dev driver it wins all four endpoints with separated confidence
intervals. Against the other stacks it is second on `/queries` and `/updates`,
behind Go, and ties Node for fourth on `/db` and `/fortunes`, where Go, Java and
Rust lead. On this machine its p99 is an order of magnitude below Go, Java and Rust
on the single-query endpoints; on the multi-query endpoints it is lower, but not by
that much. That tail result does not hold on x86_64 (see Limitations).

These numbers use a non-transactional fast path for reads. The earlier version of
the connector wrapped every read in a transaction and reached 13 004 rps on `/db`;
the fast path accounts for 1.87x to 2.43x on the three read endpoints, while
`/updates`, which keeps its transaction, moved 1.20x. The two versions were measured
in different windows, so this is an estimate, not a side-by-side measurement. Details in
[`reports/postgres-http.md`](reports/postgres-http.md).

### Where the remaining gap lives

On endpoints with no database access, the Dart stack trailed the fast native
stacks. Swapping the HTTP framework for a raw `dart:io` server, same connector,
recovered **+54.9%** on `/plaintext` and **+60.1%** on `/json` (both p < 1e-3).
The gain shrinks as database work per request grows: +21.7% on `/db` and +21.3% on
`/fortunes` (one query each), +4-6% on `/queries` and `/updates` (20 queries each).

That gap was the HTTP framework, not the driver. Worth stating plainly, because the
opposite conclusion would have been the convenient one. A later CPU measurement
qualifies it: on `/db` the CPU per request of the two servers is not distinguishable
(Welch p = 0.65); the raw server is faster while keeping more CPU busy. See [`reports/http-framework-cost.md`](reports/http-framework-cost.md).

### More results

- [Tail latency (p99) by TPC-C transaction type](reports/tpcc-tail-latency.md)
- [Pipeline mode vs sequential round-trips](reports/pipeline-vs-sequential.md)
- [Connection pool size sweep, HTTP `/db`](reports/pool-size-sweep.md)
- [HTTP end-to-end, all seven stacks](reports/postgres-http.md)
- [HTTP framework cost: Shelf vs raw `dart:io`](reports/http-framework-cost.md)
- [CPU cost per transaction, driver level](reports/driver-cpu-cost.md)
- [CPU cost per request, application plus database](reports/full-machine-cost.md)
- [FFI call overhead](reports/ffi-overhead.md)

Across databases:

- [Round-trip amortisation: batching, multi-read, bulk writes](reports/round-trip-amortisation.md)
- [Cross-architecture validation: arm64 vs x86_64](reports/cross-architecture.md)

---

## MySQL

Parity driver. Driver-level TPC-C, N = 5 x 5, transactions per second:

| Topology | 1st | 2nd | 3rd |
|---|---|---|---|
| 1x1 | Go **735.4** | pub.dev 578.7 | developed 539.5 |
| 4x4 | **developed 914.7** | pub.dev 790.3 | Go 777.9 |

The ranking **inverts with topology**: Go leads single-connection, this connector
leads at concurrency (+15.7% over pub.dev, distinguishable).

HTTP end-to-end, pool = 64: this connector beats the pub.dev `mysql_client` on all
four endpoints (`/db` 26 053 vs 23 484, +10.9%; `/fortunes` +20.3%). Go leads the
single-query endpoints (`/db` 49 848, `/fortunes` 39 754), with a p99 on `/db` of
61 ms against 3.5 ms here. On `/queries` and `/updates` this connector sends the
20 queries of a request in one round trip, and leads (9 617 and 2 541 rps, against
Go's 2 849 and 539); under the same load the pure-Dart `mysql_client` **collapses
to 0 rps** (pool saturation, root-caused, cell excluded from ranking). Details in
[`reports/mysql.md`](reports/mysql.md).

---

## MongoDB

Parity driver, document model. YCSB read workloads, operations per second:

| Workload | Topology | developed | Go | pub.dev (`mongo_dart`) |
|---|---|---|---|---|
| read C | 1x1 | 13 262 | **17 374** | 5 071 |
| read C | 4x4 | **37 392** (+50.9%) | 24 778 | 6 906 |
| read A | 4x4 | **35 984** (+79.4%) | 20 054 | 12 157 |

Same inversion by topology. At 4x4 this connector dominates reads and is the only
fast driver without a tail outlier — Go's tail blows out by 39-57x.

Bulk writes scale **15.2x** from batch size 1 to 500, reaching a technical tie with
Go at high batch and 4x4, while `mongo_dart` saturates and regresses.

HTTP end-to-end: Go leads `/db` at 30 526 against 23 034 here.

---

## SQLite

Embedded, so there is no network latency to hide behind and no connection pool to
amortise. On pure reads the pub.dev `sqlite3` package, which calls SQLite
synchronously on the calling isolate, wins by a wide margin: 390 474 against 93 085
operations per second with one connection, 389 865 against 283 705 at 4x4. The
thread-per-connection pool pays a hand-off per call that a network round trip would
normally hide. On the mixed read/write workload this connector's mean is higher
(74 700 against 60 561 at 1x1, 72 928 against 50 945 at 4x4), but the difference is
not distinguishable by Welch; what stands out there is that the package's results
vary much more between sessions. Included because a negative result under a
clearly stated condition is still a result. Details in
[`reports/sqlite.md`](reports/sqlite.md).

---

## Limitations

These qualify every number above.

**The concurrency advantage is architecture-dependent.** On x86_64, the 4x4
leadership in MySQL and MongoDB **inverts** — pub.dev leads MySQL 4x4 on Intel.
PostgreSQL at driver level is the exception: its TPC-C ranking is preserved across
both ISAs in both topologies, with zero inversions over 8M transactions in a paired
design. So the PostgreSQL driver-level result generalises across architecture; the
MySQL and MongoDB concurrency wins are conditional on arm64. Tables in
[`reports/cross-architecture.md`](reports/cross-architecture.md).

**The tail advantage is also architecture-dependent.** MongoDB's clean tail at 4x4
on Apple Silicon does not survive the move to x86_64.

**The second environment is not a clean control.** It is a 2018 Intel laptop, so
"x86_64 vs arm64" is confounded with generation and thermal behaviour. Separating
those requires a modern x86 machine without throttling, which was not available.

**The HTTP placing does not fully carry over to x86_64.** PostgreSQL and MySQL HTTP
were also measured on the second environment. For PostgreSQL, the gap to the pub.dev
driver holds (2.0x to 3.1x), but the connector's place among the seven stacks does
not: it drops from second to fourth on `/queries` and to fifth on `/updates`, and its
lowest p99 on `/db` and `/fortunes` gives way to Rust's. For
MySQL, the pub.dev package edges out this connector on `/db` on x86_64 (5 008
against 4 664 rps). SQLite, MongoDB HTTP and the CPU-cost measurements are Apple M4
only, and should be read as such.

**Absolute values are host-sensitive.** They shift with load on the host. What
should reproduce is the ordering and the shape of the tail, not the magnitudes.
