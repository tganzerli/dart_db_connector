# FFI call overhead

The connector reads results through `dart:ffi` calls into a native library. If each call cost tens of
nanoseconds, reading a wide result set would add up, and batching calls would be worth engineering. This
micro-benchmark measured what one call actually costs, against a baseline FFI call that does no work.

## Result

Nanoseconds per call. Cheap calls are timed in chunks of 1,000 and divided, since a stopwatch per call
would dominate the measurement. Raw data: [`ffi-overhead.csv`](ffi-overhead.csv).

| Call | Kind | Samples | Mean (ns) | p50 (ns) | p99 (ns) | Over baseline (ns) |
|---|---|---:|---:|---:|---:|---:|
| `getpid` (baseline) | baseline | 100,000 | 9.15 | 8 | 33 | 0.00 |
| `clear_result(NULL)` | result access | 100,000 | 10.01 | 9 | 25 | 0.86 |
| `get_field_type` | result access | 100,000 | 9.99 | 9 | 25 | 0.84 |
| `get_col_count` | result access | 100,000 | 10.27 | 9 | 52 | 1.12 |
| `get_field_name` | result access | 100,000 | 12.61 | 11 | 42 | 3.46 |
| `get_raw_length` | result access | 100,000 | 12.58 | 11 | 48 | 3.43 |
| `get_row_count` | result access | 100,000 | 13.43 | 12 | 108 | 4.28 |
| `get_raw_value` | result access | 100,000 | 14.95 | 13 | 55 | 5.80 |
| `poll_result` (idle connection) | result access | 100,000 | 51.00 | 39 | 653 | 41.85 |

For scale, calls that do real work:

| Call | Samples | Mean | p50 | p99 |
|---|---:|---:|---:|---:|
| `SELECT 1`, full round trip (submit, wait, read, clear) | 10,000 | 107,786.80 ns | 107,787 ns | 129,344 ns |
| `close_db` | 10 | 10,000.00 ns | 11,000 ns | 15,000 ns |
| `cancel_query` (idle connection) | 100,000 | 897,083.54 ns | 890,863 ns | 1,003,854 ns |
| `connect_db` | 10 | 15,151,500.00 ns | 6,470,000 ns | 97,694,000 ns |

## Reading it

- **A result-access call costs 10 to 15 ns, 1 to 6 ns above a call that does nothing.** The expectation
  before measuring was 50 to 100 ns; it was off by an order of magnitude. Reading five columns of a row
  costs on the order of 50 ns of FFI.
- **FFI is not where the time goes.** A complete `SELECT 1` round trip takes about 108 µs; the three FFI
  calls on that path account for well under 0.1% of it. The rest is the network, PostgreSQL and the
  completion notification, which this micro-benchmark does not split further.
- **So batching FFI calls would buy nothing.** What pays is reducing round trips to the server, which is
  what the pipeline, multi-read and statement-batching work in this repository does (see
  [`round-trip-amortisation.md`](round-trip-amortisation.md)).
- **`poll_result` on an idle connection costs about 51 ns**, five times the other accessors. The likely
  reason, not isolated here, is libpq's own work inside `PQgetResult` rather than marshalling.
- **`cancel_query` blocks for about 0.9 ms even with nothing running.** `PQcancel` sends a cancel request
  to the server and waits for it, so it is a network round trip, not a fire-and-forget call.

## Setup

- **Hardware:** Apple M4, 10 cores, 16 GB, macOS 15.7.5.
- **Software:** Dart 3.11.6 in JIT mode (`dart run`); PostgreSQL 16 in Docker; libpq 18.3.
- **Baseline:** `getpid()` looked up from the process with the same typedef pattern as the connector's
  bindings, so it isolates the cost of the Dart-to-C transition.
- **Method:** one connection; `SELECT 1 AS x` run once to populate the cached result that the accessor
  calls read; 1,000 warm-up calls per symbol (100 for the round trip).
- **Code:** an early version of the PostgreSQL binding (native ABI 1.0). The binding has changed since,
  and these figures were not re-measured on the current version.

## Reproduce

The harness is [`harness-dart/scripts/micro_ffi.dart`](../harness-dart/scripts/micro_ffi.dart). It calls
internal binding symbols directly, since FFI primitives cannot be timed through the public API, and it
was written against the early binding named above; later changes to the binding may require adapting it.

```bash
cd benchmarks/harness-dart && dart run scripts/micro_ffi.dart
```

## Caveats

- **JIT, not AOT.** Ahead-of-time compilation could inline differently and change the figures.
- **One machine, macOS arm64.** The baseline itself would differ on Linux or x86_64.
- **The round trip includes the Docker bridge network.** Over a Unix socket the round trip shrinks and the
  FFI share grows, though it stays small.
- **`connect_db` has a very wide spread** (p50 6.5 ms, p99 98 ms) over only 10 samples: the first
  connection pays the full handshake.
