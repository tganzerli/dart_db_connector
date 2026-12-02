# HTTP end-to-end against PostgreSQL, seven stacks

How does a Dart back end with this connector compare with the same back end on the pure-Dart driver, and
with the usual back-end stacks in other languages? Seven HTTP stacks served the four database-bound
TechEmpower endpoints, against the same PostgreSQL, in one time window.

## Result

Requests per second, mean of 5 independent sessions, with the 95% confidence interval; pool of 64 database
connections and 4 vCPU per container. Raw data: [`postgres-http.csv`](postgres-http.csv).

| Stack | `/db` | `/queries` (20) | `/updates` (20) | `/fortunes` |
|---|---:|---:|---:|---:|
| go-pgx | **74,772** | **3,217** | **1,223** | **80,179** |
| java-spring-jdbc | 70,508 | 759 | 309 | 57,576 |
| rust-tokio-postgres | 39,641 | 2,190 | 891 | 45,539 |
| node-postgres.js | 27,547 | 491 | 914 | 20,956 |
| this-connector | 26,074 | 2,923 | 1,115 | 20,633 |
| python-asyncpg | 13,837 | 1,258 | 684 | 13,011 |
| dart-postgres-3.5.11 | 9,073 | 668 | 242 | 6,408 |

The two Dart stacks share the HTTP framework (Shelf), the queries and the server code; only the driver
differs. That pair isolates the driver:

| Endpoint | this-connector | dart-postgres-3.5.11 | Ratio | 95% CI, this-connector | 95% CI, pure-Dart |
|---|---:|---:|---:|---|---|
| `/db` | 26,074 | 9,073 | 2.87x | 25,993 to 26,154 | 8,915 to 9,231 |
| `/queries` | 2,923 | 668 | 4.38x | 2,863 to 2,983 | 664 to 671 |
| `/updates` | 1,115 | 242 | 4.60x | 1,106 to 1,125 | 241 to 244 |
| `/fortunes` | 20,633 | 6,408 | 3.22x | 20,496 to 20,770 | 6,336 to 6,479 |

p99 latency, mean of the per-session p99, in milliseconds:

| Stack | `/db` | `/queries` | `/updates` | `/fortunes` |
|---|---:|---:|---:|---:|
| this-connector | **3.0** | 142.4 | **112.6** | **3.7** |
| dart-postgres-3.5.11 | 17.9 | **106.0** | 284.1 | 42.8 |
| go-pgx | 93.2 | 206.5 | 240.1 | 34.0 |
| java-spring-jdbc | 92.8 | 364.7 | 616.3 | 70.7 |
| rust-tokio-postgres | 101.1 | 170.9 | 260.2 | 102.9 |
| node-postgres.js | 13.7 | 258.5 | 124.8 | 5.0 |
| python-asyncpg | 11.1 | 160.3 | 231.1 | 11.3 |

## Reading it

- **Against the pure-Dart driver**, this connector wins all four endpoints by 2.87x to 4.60x, with
  confidence intervals far apart. This is the cleanest number on the page, because everything else in the
  stack is the same.
- **Against the other languages**, it is second on the two multi-query endpoints, behind Go (by 10.1% on
  `/queries` and 9.7% on `/updates`). On the single-query endpoints Go, Java and Rust lead, and it ties
  Node for fourth (the difference is not significant: Welch p = 0.11 on `/db`, 0.58 on `/fortunes`).
- **The tail is where it stands out on single queries, on this machine.** On `/db` and `/fortunes` it has
  the lowest p99 of the seven stacks, 3.0 ms and 3.7 ms, where Go, Java and Rust pay 34 to 103 ms for their higher
  throughput. On the 20-query endpoints every stack has a heavy tail; this connector has the second lowest
  p99 on `/queries`, after the pure-Dart driver, and the lowest on `/updates`.

### Earlier version of the connector (ablation)

The connector used here reads through a non-transactional fast path. Its earlier version wrapped every
read in `BEGIN`/`COMMIT`, three round trips instead of one. The same server, measured three days earlier
in a separate window:

| Endpoint | Fast path? | Earlier version | This version | Change | Pure-Dart driver, same two windows |
|---|---|---:|---:|---:|---:|
| `/db` | yes | 13,004 | 26,074 | 2.01x | 8,372 to 9,073 (1.08x) |
| `/queries` | yes | 1,205 | 2,923 | 2.43x | 600 to 668 (1.11x) |
| `/fortunes` | yes | 11,039 | 20,633 | 1.87x | 6,009 to 6,408 (1.07x) |
| `/updates` | no | 930 | 1,115 | 1.20x | 216 to 242 (1.12x) |

The windows differ, so the pure-Dart driver, which did not change, estimates the drift between them: 7% to
12%. `/updates` kept its transaction and moved 1.20x, close to that drift. The three endpoints that adopted
the fast path moved 1.87x to 2.43x. The earlier version also varied much more between sessions (CV 23% to
28%, against 0.2% to 1.7% here).

### With a single database connection

With a pool of 1, the field reorders: Node with postgres.js leads `/db` at 87,072 rps with a p99 of
1.1 ms; a likely reason, not isolated here, is that its driver pipelines queries on one connection. This connector serialises queries
per connection and drops to 11,044 rps (fourth). That measures each driver's multiplexing strategy rather
than the driver as a whole, which is why the main reading uses a pool sized to the load. Pool size is
studied on its own in [`pool-size-sweep.md`](pool-size-sweep.md).

## Setup

- **Hardware:** MacBook Air M4 (fanless), 10 cores, 16 GB, macOS 15.7; Docker Desktop.
- **Database:** PostgreSQL 16 (`postgres:16-alpine`), TechEmpower schema. `/db` reads one random row of
  `world` (10,000 rows); `/queries` reads 20; `/updates` reads and updates 20 inside a transaction;
  `/fortunes` reads the `fortune` table and renders HTML.
- **Limits:** 4 vCPU and 4 GB for the HTTP server container, and the same for the database container.
- **Load:** `wrk`, 64 connections, 20 s warm-up discarded, 45 s measured.
- **Isolation:** every measurement is its own Docker session: volumes removed, fresh database, seed,
  warm-up, measurement, teardown. 280 measurements (7 stacks x 4 endpoints x 2 pool sizes x 5 sessions),
  no failures.
- **Statistics:** the per-session mean is the unit of inference; 95% CI by Student-t (df = 4); Welch and
  Mann-Whitney tests between adjacent stacks.
- **Stacks:** this connector and `postgres` 3.5.11, both on Dart 3.11 AOT with Shelf; Go 1.23 net/http with
  pgx 5.7; Rust axum 0.7 with tokio-postgres 0.7 and deadpool-postgres 0.14; Node fastify 5 with
  postgres.js 3.4; Python FastAPI 0.115 on uvicorn with asyncpg 0.30; Java 21 Spring Boot MVC with the
  PostgreSQL JDBC driver and HikariCP.

## Reproduce

From `benchmarks/docker`:

```bash
docker compose -f compose.postgres.yml build
bash run-http-postgres.sh --endpoints db,queries,updates,fortunes --topologies 1,64 --vcpus 4 --sessions 5
```

The script names the Dart stacks `dart-native` (this connector) and `dart-pkg` (the pure-Dart package).
The servers in `benchmarks/http/` are the ones measured here, including the fast path. The earlier,
transactional version of the connector is not available in these scripts. The script does not suspend
host background daemons for you; see the host-load section of the [benchmark README](../README.md).

## Caveats

- **One machine.** On a second machine (Intel x86_64) the gap to the pure-Dart driver held, 2.0x to 3.1x,
  but this connector fell from second to fourth on `/queries` and to fifth on `/updates`, and the lowest p99
  on `/db` and `/fortunes` did not hold: Rust's tail was lower on both, and on `/fortunes` Node's too. See
  [`cross-architecture.md`](cross-architecture.md).
- **The ablation crosses two windows.** The fast-path effect is estimated against the drift of a driver
  that did not change, not measured side by side.
- **Open-loop load generator** (`wrk`). The p99 values are comparable between stacks in this battery, not
  absolute latency guarantees.
- **The database gets the same CPU as the application.** Stacks that saturate the database container are
  bounded by that quota; see the caveats in [`pool-size-sweep.md`](pool-size-sweep.md).
