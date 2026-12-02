# HTTP framework cost: Shelf vs raw `dart:io`

On endpoints with no database access, the Dart stack trailed Go, Java and Rust by a wide margin. Is that
the connector or the HTTP framework? To find out, the same connector, connection pool and queries were
served twice: once behind Shelf, as in every other Dart measurement in this repository, and once behind a
raw `dart:io` `HttpServer` with manual routing.

## Result

### Throughput

Requests per second, mean of 5 independent sessions; pool of 64 database connections, 4 vCPU. Raw data:
[`http-framework-cost.csv`](http-framework-cost.csv).

| Endpoint | Database work | raw `dart:io` | Shelf | Change | Welch p |
|---|---|---:|---:|---:|---:|
| `/json` | none | 57,887 | 36,160 | +60.1% | 9.3e-07 |
| `/plaintext` | none | 57,247 | 36,952 | +54.9% | 6.7e-07 |
| `/db` | 1 query | 30,991 | 25,460 | +21.7% | 8.1e-11 |
| `/fortunes` | 1 query | 24,858 | 20,500 | +21.3% | 1.3e-08 |
| `/queries` | 20 queries | 3,043 | 2,871 | +6.0% | 5.5e-04 |
| `/updates` | 20 queries | 1,143 | 1,097 | +4.2% | 6.5e-05 |

Every pair is distinguishable (Mann-Whitney p = 0.012, the minimum for 5 against 5).

### CPU

A second battery, with the containers' CPU read directly from cgroup v2, measured what each request costs
in CPU time. Milliseconds of CPU per request, 5 sessions per cell. Raw data:
[`http-framework-cpu.csv`](http-framework-cpu.csv).

| Endpoint | Pool | Shelf, app | raw, app | Framework | Share of Shelf cost | Shelf, app + database | raw, app + database |
|---|---:|---:|---:|---:|---:|---:|---:|
| `/plaintext` | 64 | 0.0304 | 0.0207 | 0.0097 | 31.9% | 0.0305 | 0.0208 |
| `/db` | 4 | 0.0707 | 0.0686 | 0.0022 | 3.1% (n.s.) | 0.1110 | 0.1122 |
| `/db` | 64 | 0.0749 | 0.0742 | 0.0006 | 0.9% (n.s.) | 0.1230 | 0.1346 |

n.s.: not distinguishable. The application-side CPU per request of the two servers differs on
`/plaintext` (Welch p = 6.8e-06) but not on `/db` (p = 0.25 at pool 4, 0.65 at pool 64).

## Reading it

- **The gap on the endpoints without a database was the framework, not the connector.** Removing Shelf
  recovers 55% to 60% of throughput there. The gain shrinks as database work per request grows, to about
  21% with one query and 4% to 6% with twenty.
- **On `/plaintext`, Shelf is a real CPU cost:** about a third of the CPU per request.
- **On `/db`, no CPU cost of the framework is detectable.** The difference in CPU per request is 0.9% at
  pool 64 and not distinguishable from zero. The raw server is faster there while keeping more CPU busy,
  not by doing less work per request: from the same CSV, rps times CPU per request gives about 1.85 cores
  busy behind Shelf and 2.22 behind the raw server, out of 4. This battery does not isolate why Shelf
  leaves that CPU unused.
- **Counting the database, the raw server costs more per request** on `/db` at pool 64 (0.1346 against
  0.1230 ms, +9.4%), because its extra throughput pushes more work onto PostgreSQL.
- **The tail does not improve on database-bound endpoints.** The raw server cuts p99 on `/plaintext` and
  `/json` (1.3 ms against 1.9 ms), but on `/queries` and `/updates` its p99 is higher than Shelf's (174.0
  against 139.0 ms, 125.4 against 107.4 ms), where the database dominates latency.

The CPU split attributes the remainder to "connector plus runtime", never to the connector alone: the raw
server still carries the Dart VM, the decoder and the connection pool. It also applies only to Dart, where
the Shelf and raw pair exists; the comparison with other languages remains whole system against whole
system.

## Setup

- **Hardware:** MacBook Air M4 (fanless), 10 cores, 16 GB, macOS 15.7; Docker Desktop.
- **Database:** PostgreSQL 16 (`postgres:16-alpine`), TechEmpower schema, as in
  [`postgres-http.md`](postgres-http.md).
- **Servers:** `benchmarks/http/dart-native` (Shelf) and `benchmarks/http/dart-native-raw` (raw
  `dart:io`). Same connector, pool and SQL; the native library is byte-identical between the two images,
  only the AOT binary differs.
- **Limits:** 4 vCPU and 4 GB per container (2 vCPU cells were also run; this page reports 4).
- **Load:** `wrk`, 2 threads, 64 connections, 20 s warm-up discarded, 45 s measured.
- **Isolation:** every measurement is its own Docker session (fresh database, seed, warm-up,
  measurement, teardown); 240 throughput measurements.
- **CPU:** cumulative `cpu.stat` counters of the application and database containers, read from cgroup
  v2, divided by requests served. The throughput battery and the CPU battery are separate runs, so their
  rps differ (for example `/db` raw: 30,991 and 29,926).

## Reproduce

From `benchmarks/docker`:

```bash
docker compose -f compose.postgres.yml build
bash run-http-postgres.sh --stacks dart-native,dart-native-raw --topologies 64 --vcpus 4 --sessions 5
```

`run-http-postgres.sh` does not collect CPU. For the CPU cells, run
[`capture-cgroup-stats.sh`](../docker/capture-cgroup-stats.sh) alongside the measurement window of each
cell; its header explains why it reads cgroup v2 directly instead of using `docker stats`.

## Caveats

- **One machine, Apple M4 only.**
- **Absolute values come from their own window** and should not be compared with other reports; the
  comparison is within each pair.
- **Open-loop load generator** (`wrk`); p99 values are comparable within this battery only.
