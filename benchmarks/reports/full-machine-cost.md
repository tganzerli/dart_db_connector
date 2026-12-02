# CPU cost per request, application plus database

How much CPU does each HTTP back-end stack spend to serve one request, counting both the application and
the database it drives? Eight stacks served the same `/db` endpoint, with the CPU of the application
container and of the PostgreSQL container measured separately.

## Result

CPU milliseconds per request on `/db`, pool of 64 connections, 4 vCPU per container; mean of 5 independent
sessions, lower is better. Raw data: [`full-machine-cost.csv`](full-machine-cost.csv).

| Stack | rps | Application | Database | **Total** | 95% CI, total |
|---|---:|---:|---:|---:|---|
| node-postgres.js | 27,759 | 0.0389 | 0.0408 | **0.0796** | 0.0760 to 0.0832 |
| java-spring-jdbc | 72,696 | 0.0533 | 0.0282 | **0.0815** | 0.0809 to 0.0821 |
| go-pgx | 71,184 | 0.0353 | 0.0550 | **0.0903** | 0.0864 to 0.0942 |
| this-connector | 25,885 | 0.0725 | 0.0469 | **0.1193** | 0.1169 to 0.1218 |
| rust-tokio-postgres | 42,125 | 0.0339 | 0.0940 | **0.1280** | 0.1259 to 0.1300 |
| python-asyncpg | 14,058 | 0.0701 | 0.0639 | **0.1340** | 0.1335 to 0.1345 |
| dart-postgres-3.5.11 | 9,196 | 0.1243 | 0.1369 | **0.2612** | 0.2264 to 0.2959 |
| this-connector-earlier | 14,640 | 0.1792 | 0.1225 | **0.3017** | 0.2953 to 0.3081 |

## Reading it

- **This connector is not the cheapest stack per request.** It ranks fourth, behind Node, Java and Go,
  and costs 1.50x Node's total. Against the pure-Dart driver behind the same HTTP server it costs less
  than half (0.1193 against 0.2612).
- **The extra cost is most likely in the Dart HTTP layer, not in the connector.** This is an inference,
  not a per-component measurement: without an HTTP server, at driver level, this connector is the
  cheapest of seven drivers per transaction (see [`driver-cpu-cost.md`](driver-cpu-cost.md)), and the
  HTTP framework shows no distinguishable CPU cost on this endpoint (see
  [`http-framework-cost.md`](http-framework-cost.md)). That leaves the Dart runtime and HTTP server
  around the connector as the likely place.
- **Measuring only the application gives a different ranking.** The share of the cost that sits in the
  database ranges from about 35% (Java) to about 73% (Rust). Ranked by the application container alone, the order
  would be:

  | Stack | Rank, application only | Rank, application + database |
  |---|---:|---:|
  | rust-tokio-postgres | 1 | 5 |
  | go-pgx | 2 | 3 |
  | node-postgres.js | 3 | 1 |
  | java-spring-jdbc | 4 | 2 |
  | python-asyncpg | 5 | 6 |
  | this-connector | 6 | 4 |
  | dart-postgres-3.5.11 | 7 | 7 |
  | this-connector-earlier | 8 | 8 |

  Six of eight stacks move. Rust spends very little CPU in the application and makes PostgreSQL work hard;
  measuring the application alone rewards it for work pushed across the boundary.
- **The earlier version of this connector**, which wrapped every read in a transaction, costs 2.53x as
  much per request in total (2.47x on the application side, 2.61x on the database side). Removing
  `BEGIN`/`COMMIT` from reads relieves the database slightly more than the application.

## Setup

- **Hardware:** MacBook Air M4 (fanless), 10 cores (4 performance + 6 efficiency), 16 GB, macOS 15.7.5;
  Docker Desktop with a 12-vCPU VM, overcommitted on 10 physical cores.
- **Database:** PostgreSQL 16 (`postgres:16-alpine`), TechEmpower schema; `/db` reads one random row of
  `world` (10,000 rows). A check against `pg_stat_statements` (calls against rps x 45 s, ratio 1.00)
  confirmed that every request reached the database.
- **Limits:** 4 vCPU for the application container and 4 vCPU for the database container.
- **Load:** `wrk`, 64 connections, 20 s warm-up discarded, 45 s measured.
- **CPU:** cumulative `cpu.stat:usage_usec` counters of both containers, read from cgroup v2 over the
  measured window, divided by requests served; computed per session before aggregating.
- **Host:** measured overnight with macOS background indexing daemons suspended and host load recorded;
  a first attempt contaminated by those daemons was discarded. Measured CPU never exceeded the 400%
  quota (maximum 395.6%).
- **Stacks:** as in [`postgres-http.md`](postgres-http.md). `this-connector-earlier` is the same
  connector before the non-transactional fast path, with a byte-identical native library; only the Dart
  side differs.

## Reproduce

From `benchmarks/docker`, run the HTTP battery for `/db` with
[`capture-cgroup-stats.sh`](../docker/capture-cgroup-stats.sh) sampling both the application and the
database container of each cell:

```bash
docker compose -f compose.postgres.yml build
bash run-http-postgres.sh --endpoints db --topologies 64 --vcpus 4 --sessions 5
```

The overnight orchestrator that ran both together is not part of this repository, and the earlier version
of the connector is not available in these scripts.

## Caveats

- **The database gets the same CPU as the application, and that favours this connector.** The rule is
  uniform, but it only binds stacks that drive the database hard: at their optimum, Rust runs the database
  container at 395.7% and Go at 390.1% of a 400% ceiling, while this connector runs it at 102.1%. With 8
  vCPU for the database, Go gained 25.0% throughput and Rust 12.0%, while Java, bound by its own
  application, did not move (−0.5%).
- **One machine, Apple M4 only; one database, PostgreSQL 16.** The share of cost in the database will
  differ on MySQL and MongoDB.
- **Open-loop load generator** (`wrk`); this page is about CPU per request and throughput, not latency.
