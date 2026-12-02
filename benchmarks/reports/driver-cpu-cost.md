# CPU cost per transaction, driver level

The driver-level TPC-C battery in [`../RESULTS.md`](../RESULTS.md) measured throughput only. A driver
could post more transactions per second simply by burning more CPU. This battery measured how much CPU
each driver, and the database serving it, spends per transaction. It is also the only CPU-cost measurement in
this repository where no HTTP server is involved for any of the competitors: driver against driver.

## Result

CPU milliseconds per transaction, mean of 5 independent sessions with the 95% confidence interval of the
total; lower is better. Raw data: [`driver-cpu-cost.csv`](driver-cpu-cost.csv).

![CPU per transaction by driver, split between the driver container and the PostgreSQL container](driver-cpu-cost.png)

### Topology 1x1

| Driver | tx/s (median) | Driver container | PostgreSQL container | **Total** | 95% CI, total |
|---|---:|---:|---:|---:|---|
| this-connector | 671.2 | 0.5097 | 0.6864 | **1.1858** | 1.1441 to 1.2275 |
| java-pgjdbc | 537.8 | 0.5100 | 1.1086 | 1.6254 | 1.5925 to 1.6583 |
| node-postgres.js | 459.6 | 1.0886 | 1.0220 | 2.1128 | 2.0801 to 2.1454 |
| dart-postgres-3.5.11 | 384.0 | 1.3390 | 1.1410 | 2.4716 | 2.4409 to 2.5024 |
| rust-tokio-postgres | 343.5 | 0.8657 | 1.6506 | 2.5108 | 2.4684 to 2.5531 |
| python-asyncpg | 347.8 | 1.1640 | 1.3563 | 2.5238 | 2.4775 to 2.5701 |
| go-pgx | 345.8 | 1.5339 | 1.4486 | 2.9840 | 2.9664 to 3.0016 |

### Topology 4x4

| Driver | tx/s (median) | Driver container | PostgreSQL container | **Total** | 95% CI, total |
|---|---:|---:|---:|---:|---|
| this-connector | 1782.6 | 0.7170 | 0.8641 | **1.5783** | 1.5636 to 1.5931 |
| python-asyncpg | 1128.4 | 0.7879 | 1.4081 | 2.1962 | 2.1917 to 2.2007 |
| rust-tokio-postgres | 1037.4 | 0.8368 | 1.7404 | 2.5793 | 2.5702 to 2.5884 |
| dart-postgres-3.5.11 | 1123.9 | 1.4134 | 1.2683 | 2.6840 | 2.6581 to 2.7099 |
| go-pgx | 1030.5 | 1.2089 | 1.5234 | 2.7312 | 2.7142 to 2.7483 |
| node-postgres.js | 1144.7 | 1.5525 | 1.2904 | 2.8486 | 2.8109 to 2.8863 |
| java-pgjdbc | 508.8 | 1.4187 | 3.9021 | 5.3054 | 5.2617 to 5.3491 |

## Reading it

- **This connector has the lowest total cost in both topologies**, 1.37x below the second driver at 1x1
  (Java) and 1.39x at 4x4 (Python), with confidence intervals that do not overlap. It delivers more
  transactions per second **and** spends less CPU per transaction, so its throughput lead is not bought
  with extra machine.
- **Much of the difference is on the database side.** At 1x1 the driver containers of this connector and
  of Java cost the same (0.5097 and 0.5100 ms), but PostgreSQL spends 0.69 ms per transaction serving this
  connector against 1.11 ms serving Java. This connector makes the server do less work per transaction;
  this battery does not isolate which of its round-trip reductions accounts for that.
- **The position of a stack depends on what is measured.** Go is the most expensive driver here at 1x1,
  while it leads throughput in the HTTP measurements. Java's cost more than doubles at 4x4 (5.31 ms, 3.90
  of them on the database side), consistent with its throughput drop at 4x4.
- **Per HTTP request, end to end, this connector is not the cheapest.** With an HTTP server in the
  picture, the Dart stack ranks lower on CPU per request; see
  [`full-machine-cost.md`](full-machine-cost.md). Since the connector is the cheapest here and the HTTP
  framework shows no distinguishable CPU cost on `/db` (see
  [`http-framework-cost.md`](http-framework-cost.md)), the difference most likely sits in the Dart runtime
  and HTTP server; that is an inference, not a per-component measurement.

## Setup

- **Hardware:** MacBook Air M4 (fanless), 10 cores (4 performance + 6 efficiency), 16 GB, macOS 15.7.5;
  Docker Desktop with a 12-vCPU VM, overcommitted on 10 physical cores.
- **Database:** PostgreSQL 16 (`postgres:16-alpine`), TPC-C-inspired schema, deterministic seed per
  session.
- **Grid:** 7 drivers x 2 topologies x 5 sessions = 70 isolated sessions; each session runs 5
  repetitions of 10,000 transactions (50,000 transactions). Topology 1x1 is one connection; 4x4 is four
  isolates (or workers) with four connections each.
- **Isolation:** full teardown with volumes removed, fresh server, schema and seed, run, 10 s of
  settling, teardown. Driver order rotated per session.
- **CPU:** cumulative `cpu.stat:usage_usec` counters of the driver container and of the PostgreSQL
  container, read from cgroup v2, divided by the transactions of the session. Computed per session before
  aggregating, so the interval is that of the quantity reported.
- **Anchor check:** this connector's throughput in this battery against the published driver-level
  numbers: 671.2 against 712.9 at 1x1 (−5.9%), 1782.6 against 1790.2 at 4x4 (−0.4%). Both inside the
  ±10% gate set in advance, so the costs can be read alongside the published throughput.
- **Drivers:** as in the driver-level battery of [`../RESULTS.md`](../RESULTS.md): this connector,
  `postgres` 3.5.11, Go pgx, Java pgJDBC, Node postgres.js, Python asyncpg, Rust tokio-postgres.

## Reproduce

From `benchmarks/docker`, run the driver-level battery with
[`capture-cgroup-stats.sh`](../docker/capture-cgroup-stats.sh) sampling the driver and the PostgreSQL
containers during each session:

```bash
bash run-driver-postgres.sh
```

The orchestrator that ran both together for this battery is not part of this repository. The capture
script's header explains why it reads cgroup v2 directly instead of `docker stats`.

## Caveats

- **The collection window covers the container's whole life, including process start.** Every driver
  pays its own start-up, but slow-starting runtimes, the JVM above all, are penalised. The window was
  declared in advance rather than trimmed after seeing the results.
- **"Driver plus runtime", never "driver alone".** The driver container carries the language runtime,
  the decoder and the connection pool.
- **Java runs without an external connection pool**, as in the throughput battery.
- **One machine, Apple M4 only; one database, PostgreSQL 16.**
- **TPC-C-inspired load**, not the audited specification.
- **This connector's 1x1 throughput was 5.9% below the published number.** Inside the gate, but it may
  reflect instrumentation cost or variation between windows.
