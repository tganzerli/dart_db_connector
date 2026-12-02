/// Micro-A/B: isolated cost of the redundant `ROLLBACK` after `executePipeline`.
///
/// **Motivation.** Before the fix (native pool worker, `INTRANS || INERROR`),
/// every `executePipeline` inside an outer transaction triggered an extra
/// synchronous `ROLLBACK` on the worker thread. In TPC-C this effect was
/// confounded with (a) the write-set never being committed and (b) the change
/// in load (empty vs populated tables). This micro-bench isolates **exactly
/// one** variable: the round-trip cost of the redundant `ROLLBACK`, keeping
/// the COMMIT constant in both arms.
///
/// - **CLEAN:**    `BEGIN; executePipeline(writes); COMMIT`  (as after the fix).
/// - **ROLLBACK:** same + **one extra `ROLLBACK`** at the end, a no-op on an
///   already committed conn, reproducing the redundant RTT the pre-fix worker paid.
///
/// Δlatency(ROLLBACK − CLEAN) = pure cost of the redundant rollback per
/// transaction. Both arms commit, so the WAL/commit confound stays constant.
///
/// **Threat to validity:** the `ROLLBACK` is injected through the normal Dart
/// `execute` path, not by the pre-fix worker's internal routine. It measures
/// the RTT cost of one extra command (the right quantity) but is not
/// bit-identical to the old native path.
///
/// **Internal-API usage justified:** instantiates `PostgresQueryExecutor`
/// directly on the leased conn to control the exact point where the rollback
/// is injected (same pattern as `pipeline_vs_sequential.dart`).
// ignore_for_file: invalid_use_of_internal_member
library;

import 'dart:io';

import 'package:dart_db_connector/dart_db_connector.dart';
import 'package:dart_db_connector/src/postgres/postgres_query_executor.dart';

import 'tpcc/conn_info.dart';
import 'tpcc/metrics.dart';

/// Representative write-set (same order of magnitude as the terminal batch of
/// NewOrder: ~10 INSERT/UPDATE statements). The content is irrelevant to the
/// Δ (the extra rollback is a constant additive cost per transaction); what
/// matters is that it is identical in both arms.
List<String> _writes(int arm, int rep, int i, int nWrites) {
  return [
    for (var n = 0; n < nWrites; n++)
      "INSERT INTO bench_rollback_micro (arm, rep, i, n, payload) "
          "VALUES ($arm, $rep, $i, $n, 'p${i}_$n')",
  ];
}

Future<void> _release(dynamic rs) async {
  try {
    rs.release();
  } catch (_) {
    // command-tag results (BEGIN/COMMIT/ROLLBACK) may not expose release;
    // ignore defensively.
  }
}

Future<void> _setup(PostgresConnectionPool pool) async {
  await withTransaction(pool, (exec) async {
    await exec.execute('DROP TABLE IF EXISTS bench_rollback_micro');
    await exec.execute('CREATE TABLE bench_rollback_micro ('
        'arm int4 NOT NULL, rep int4 NOT NULL, i int4 NOT NULL, '
        'n int4 NOT NULL, payload text NOT NULL)');
  });
}

/// One transaction of the arm. If [injectRollback], adds the redundant RTT.
/// Returns the latency in microseconds.
Future<int> _oneTx(PostgresQueryExecutor exec, int arm, int rep, int i,
    int nWrites, bool injectRollback) async {
  final writes = _writes(arm, rep, i, nWrites);
  final sw = Stopwatch()..start();
  await _release(await exec.execute('BEGIN'));
  await exec.executePipeline(writes);
  await _release(await exec.execute('COMMIT'));
  if (injectRollback) {
    // No-op on an already committed conn: the server logs the WARNING "no
    // transaction in progress", but the round-trip is paid, which is exactly
    // the lever being measured.
    await _release(await exec.execute('ROLLBACK'));
  }
  sw.stop();
  return sw.elapsedMicroseconds;
}

Future<void> main(List<String> args) async {
  final opts = _parseArgs(args);
  final outputDir =
      Platform.environment['BENCH_OUTPUT_DIR'] ?? '../docker/bench/outputs';
  Directory(outputDir).createSync(recursive: true);
  final csvPath = '$outputDir/${opts.outBase}.csv';

  // A dated out-base is unique, but the bind-mount survives `down -v`:
  // remove the old CSV so it does not accumulate (metrics.dart appends).
  final oldCsv = File(csvPath);
  if (oldCsv.existsSync()) oldCsv.deleteSync();

  final pool = PostgresConnectionPool(
    PoolConfig(connInfo: connInfo(), minSize: 1, maxSize: 1),
  );
  await pool.start();
  await _setup(pool);

  // Single warm conn, reused across all iterations, so acquire/release is
  // excluded from the timed region (isolates the rollback RTT).
  final leased = await pool.acquire();
  final exec = PostgresQueryExecutor(pool.binding, leased.raw);

  print('=== Micro-A/B: cost of the redundant ROLLBACK ===');
  print('reps=${opts.reps}, n=${opts.n}, warmup=${opts.warmup}, '
      'writes/tx=${opts.writes}');

  final collector = MetricsCollector();

  // Warmup (discarded): runs both arms.
  for (var i = 0; i < opts.warmup; i++) {
    await _oneTx(exec, 0, 0, i, opts.writes, false);
    await _oneTx(exec, 1, 0, i, opts.writes, true);
  }

  var runId = 0;
  for (var rep = 1; rep <= opts.reps; rep++) {
    // Interleaving: alternate the arm order per rep to cancel drift.
    final cleanFirst = rep.isOdd;
    print(
        '--- rep $rep (${cleanFirst ? "clean→rollback" : "rollback→clean"}) ---');

    Future<void> runArm(String name, bool injectRollback, int arm) async {
      final lat = <int>[];
      for (var i = 0; i < opts.n; i++) {
        final us = await _oneTx(exec, arm, rep, i, opts.writes, injectRollback);
        lat.add(us);
        collector.recordTx(
            TpccSample(runId++, 'native', name, us, true, topology: 'micro'));
      }
      final p = percentiles(List.of(lat));
      print('  $name: p50=${p['p50']}us p95=${p['p95']}us p99=${p['p99']}us');
    }

    if (cleanFirst) {
      await runArm('clean', false, 0);
      await runArm('rollback', true, 1);
    } else {
      await runArm('rollback', true, 1);
      await runArm('clean', false, 0);
    }
  }

  await leased.release();
  await pool.close();

  await collector.writeSamplesCsv(csvPath);
  print('[csv] $csvPath');

  // Pooled summary (all reps aggregated) + Δ.
  final cleanLat = collector.samples
      .where((s) => s.txType == 'clean')
      .map((s) => s.latencyUs)
      .toList();
  final rollbackLat = collector.samples
      .where((s) => s.txType == 'rollback')
      .map((s) => s.latencyUs)
      .toList();
  final pc = percentiles(List.of(cleanLat));
  final pr = percentiles(List.of(rollbackLat));
  final meanClean = cleanLat.reduce((a, b) => a + b) / cleanLat.length;
  final meanRollback = rollbackLat.reduce((a, b) => a + b) / rollbackLat.length;
  print('\n=== Pooled summary (${cleanLat.length} samples/arm) ===');
  print('clean:    p50=${pc['p50']}us p95=${pc['p95']}us p99=${pc['p99']}us '
      'mean=${meanClean.toStringAsFixed(1)}us');
  print('rollback: p50=${pr['p50']}us p95=${pr['p95']}us p99=${pr['p99']}us '
      'mean=${meanRollback.toStringAsFixed(1)}us');
  print('delta_p50=${pr['p50']! - pc['p50']!}us  '
      'delta_mean=${(meanRollback - meanClean).toStringAsFixed(1)}us  '
      '(= cost of the redundant ROLLBACK per transaction)');
}

class _Opts {
  final int reps;
  final int n;
  final int warmup;
  final int writes;
  final String outBase;
  _Opts(this.reps, this.n, this.warmup, this.writes, this.outBase);
}

_Opts _parseArgs(List<String> args) {
  var reps = 3;
  var n = 5000;
  var warmup = 500;
  var writes = 10;
  var outBase = 'tpcc-rollback-micro';
  for (var i = 0; i < args.length - 1; i++) {
    switch (args[i]) {
      case '--reps':
        reps = int.parse(args[i + 1]);
      case '--n':
        n = int.parse(args[i + 1]);
      case '--warmup':
        warmup = int.parse(args[i + 1]);
      case '--writes':
        writes = int.parse(args[i + 1]);
      case '--out-base':
        outBase = args[i + 1];
    }
  }
  return _Opts(reps, n, warmup, writes, outBase);
}
