# SQLite: an embedded database, and a negative result

The connector's architecture, a native thread per connection that runs the blocking call and notifies the
isolate when it finishes, pays off when a call waits on the network. SQLite is embedded: there is no
network wait to hide. Does the architecture still pay, or is it a net cost? Both drivers here call the
**same** `libsqlite3` through FFI, so the comparison isolates the architecture, not the library.

## Result

Operations per second, mean of 5 independent sessions (separate processes), each 5 repetitions of 40,000
operations on a 10,000-row table. Raw data: [`sqlite.csv`](sqlite.csv).

| Workload | Topology | this-connector | dart-sqlite3 | Faster | Difference | Welch p | Mann-Whitney p |
|---|---|---:|---:|---|---:|---:|---:|
| read | 1x1 | 93,085 | **390,474** | dart-sqlite3 | 319.5% | < 0.0001 | 0.0122 |
| read | 4x4 | 283,705 | **389,865** | dart-sqlite3 | 37.4% | < 0.0001 | 0.0122 |
| mixed | 1x1 | **74,700** | 60,561 | this-connector | 23.3% | 0.1115 | 0.0367 |
| mixed | 4x4 | **72,928** | 50,945 | this-connector | 43.2% | 0.1050 | 0.5309 |

Variation between sessions (coefficient of variation):

| Workload | Topology | this-connector | dart-sqlite3 |
|---|---|---:|---:|
| read | 1x1 | 0.78% | 0.82% |
| read | 4x4 | 1.06% | 0.54% |
| mixed | 1x1 | 3.43% | 25.66% |
| mixed | 4x4 | 0.97% | 46.20% |

Latency per operation, in microseconds (all samples of all sessions). Raw data:
[`sqlite-latency.csv`](sqlite-latency.csv).

| Driver | Topology | Workload | Operation | p50 | p95 | p99 | p99 / p50 |
|---|---|---|---|---:|---:|---:|---:|
| this-connector | 1x1 | read | read | 10 | 12 | 15 | 1.5 |
| this-connector | 4x4 | read | read | 12 | 19 | 28 | 2.3 |
| this-connector | 4x4 | mixed | update | 14 | 74 | **1275** | **91.1** |
| dart-sqlite3 | 1x1 | read | read | 2 | 2 | 7 | 3.5 |
| dart-sqlite3 | 4x4 | read | read | 2 | 2 | 7 | 3.5 |
| dart-sqlite3 | 4x4 | mixed | update | 22 | 27 | 37 | 1.7 |

## Reading it

- **On reads, the pure-Dart side wins by a wide margin**: 4.2 times the throughput with one connection,
  with strong significance. The `sqlite3` package calls SQLite synchronously on the calling isolate;
  this connector hands each call to a native thread and back, about 8 µs per operation at the median
  (p50 of 10 µs against 2 µs). With no network round trip to hide behind, that hand-off is pure cost.
- **This connector scales with connections and the package does not.** From one to four connections its
  read throughput grows 3.05x (WAL lets readers run in parallel on separate threads); the package stays
  flat at about 390,000, since a single isolate runs all calls. Even so, at four connections the package
  is still 37% ahead.
- **On the mixed read/write workload, the meaningful difference is stability, not speed.** This connector
  is ahead on the mean in both topologies, but the package's sessions vary by 26% to 46%, so the means are
  not distinguishable by Welch; only Mann-Whitney at 1x1 finds this connector ahead. What holds is that
  this connector's throughput is predictable (CV 1% to 3%) and the package's is not.
- **One tail outlier:** updates under four connections reach a p99 of 1.3 ms, 91 times the median, as they
  wait for the WAL write lock and for the hand-off. Every other case of this connector has p99 / p50 at or
  below 2.3.

The conclusion is the plain one: for an embedded database on the same machine, the synchronous in-isolate
package is the better choice for read-heavy work. The architecture that wins over a network is a net cost
here.

## Setup

- **Hardware:** MacBook Air M4, 10 cores, 16 GB, macOS 15.7.5. No Docker: SQLite runs in-process.
- **Database:** SQLite through the same `libsqlite3` for both drivers, WAL journal mode; table
  `kv`, 10,000 rows.
- **Workloads:** `read` is 100% `SELECT` by primary key; `mixed` alternates `SELECT` and `UPDATE` about
  50/50. Ids come from a deterministic generator seeded per session.
- **Topologies:** 1x1 is one connection; 4x4 is four connections.
- **Drivers:** this connector (pool of native threads, WAL); `sqlite3` 3.5.0 from pub.dev (synchronous
  FFI on the calling isolate). Both on Dart 3.11.6.
- **Run mode:** JIT (`dart run`), unlike the HTTP batteries, which use AOT.
- **Statistics:** the per-session mean is the unit of inference; 95% CI by Student-t; Welch and
  Mann-Whitney between the two drivers.

## Reproduce

The harness is in [`harness-dart/scripts/sqlite/`](../harness-dart/scripts/sqlite/): `bench_sqlite.dart`
(one session), `run-sqlite-robust.sh` (5 sessions), `aggregate-sqlite.py` and `plot-sqlite.py`.
From the repository root:

```bash
(cd benchmarks/harness-dart && dart pub get)
bash benchmarks/harness-dart/scripts/sqlite/run-sqlite-robust.sh
python3 benchmarks/harness-dart/scripts/sqlite/aggregate-sqlite.py benchmarks/outputs/sqlite-robust
```

The runner uses the pre-built `libnative_sqlite` shipped for your platform unless `SQLITE_LIB` points
elsewhere; `SESSIONS=1` gives a quick smoke run. See the script's header for the other options.

## Caveats

- **One machine, Apple M4 only.** No x86_64 run for SQLite.
- **JIT, not AOT.** AOT could move this connector's per-operation latency.
- **Synthetic mixed workload.** A 50/50 alternation, not a real OLTP mix.
- **The `libsqlite3` version was not pinned**; both drivers loaded the same library.
