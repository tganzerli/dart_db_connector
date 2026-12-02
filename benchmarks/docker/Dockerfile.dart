# Multi-stage build for the Dart bench harness.
#
# Stage 1 (builder): builds the Linux libnative_db.so and AOT-compiles the
# bench binaries. Uses the official Dart image (host arch: on a macOS arm64
# host it produces Linux ARM64 binaries; on x86_64 it produces x86_64).
#
# Stage 2 (runtime): only libpq5 + AOT binaries + libnative_db.so.
# Final image ~80-100MB (Debian slim base).

# ─────────── Stage 1: builder ───────────
FROM dart:stable AS builder

# C toolchain + libpq dev headers + cmake to build libnative_db.so.
RUN apt-get update && apt-get install -y --no-install-recommends \
        build-essential \
        cmake \
        libpq-dev \
        ca-certificates \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /build

# Copy the source. .dockerignore avoids copying build artifacts and CSVs.
# The in-image layout mirrors the repository layout, so the harness's
# `path:` dependency on the package resolves identically in both.
COPY packages/dart_db_connector /build/packages/dart_db_connector
COPY benchmarks/harness-dart /build/benchmarks/harness-dart

# Clean host build artifacts (the host build/ may be macOS arm64;
# .dart_tool/.packages may contain absolute host paths).
RUN rm -rf /build/packages/dart_db_connector/native/c/build \
    && find /build -type d -name '.dart_tool' -exec rm -rf {} + 2>/dev/null || true \
    && find /build -type d -name 'build' -path '*/native/*' -exec rm -rf {} + 2>/dev/null || true

# Build libnative_db.so for Linux. Postgres driver only: the others
# (MySQL/Mongo/SQLite, default ON in CMakeLists) require dev
# headers this builder does not install; disabling them explicitly avoids
# the FATAL_ERROR from `find_program(mysql_config)`. The Postgres bench only
# links libnative_db.so.
RUN cd /build/packages/dart_db_connector/native/c \
    && cmake -B build -S . -DCMAKE_BUILD_TYPE=Release \
        -DBUILD_NATIVE_MYSQL=OFF \
        -DBUILD_NATIVE_MONGO=OFF \
        -DBUILD_NATIVE_SQLITE=OFF \
    && cmake --build build

# Resolve Dart dependencies (the host runs `dart pub get` before the copies
# may leave stale `.dart_tool` directories; we run it again here to ensure
# resolution compatible with the builder's SDK).
RUN cd /build/packages/dart_db_connector && dart pub get
RUN cd /build/benchmarks/harness-dart && dart pub get

# AOT-compile the bench binaries. `dart compile exe` produces a native
# binary for the builder's architecture. The binaries load libnative_db.so
# through DynamicLibrary at runtime (see LD_LIBRARY_PATH in the runtime stage).
RUN mkdir -p /out \
    && cd /build/benchmarks/harness-dart \
    && dart compile exe scripts/tpcc_small.dart -o /out/bench_tpcc_small \
    && dart compile exe scripts/tpcc_multi.dart -o /out/bench_tpcc_multi \
    && dart compile exe scripts/pipeline_vs_sequential.dart -o /out/bench_pipeline \
    && dart compile exe scripts/pool_topology_sweep.dart -o /out/bench_pool_topology \
    && dart compile exe scripts/micro_ffi.dart -o /out/bench_micro_ffi \
    && dart compile exe scripts/pool_diagnostics.dart -o /out/bench_pool_diagnostics \
    && dart compile exe scripts/tpcc_single_isolate.dart -o /out/bench_tpcc_single_isolate \
    && dart compile exe scripts/micro_redundant_rollback.dart -o /out/bench_rollback_micro \
    && dart compile exe fixtures/tpcc_seed.dart -o /out/bench_seed

# Place the .so at the resolver's canonical path. This mirrors the layout of
# a published package (`lib/_native/<os>-<arch>/`), so the resolver finds it
# automatically: the AOT exe sits at `/app/<exe>` and the library at
# `/app/lib/_native/<platform>/<fileName>`.
#
# The architecture is detected with `uname -m` on the host that is
# building the image (Docker Desktop on Apple Silicon reports aarch64).
# Normalised to the resolver's convention:
#   aarch64  → arm64
#   x86_64   → x64
#
RUN MACHINE="$(uname -m)" \
    && case "$MACHINE" in \
         aarch64) ARCH=arm64 ;; \
         x86_64)  ARCH=x64 ;; \
         *)       ARCH="$MACHINE" ;; \
       esac \
    && PLAT="linux-$ARCH" \
    && mkdir -p "/out/lib/_native/$PLAT" \
    && cp /build/packages/dart_db_connector/native/c/build/libnative_db.so "/out/lib/_native/$PLAT/" \
    && echo "[dockerfile] native lib placed at /out/lib/_native/$PLAT/libnative_db.so"

# SQL fixtures, used at runtime to reset the database.
RUN cp /build/benchmarks/harness-dart/fixtures/tpcc_schema.sql /out/

# ─────────── Stage 2: runtime ───────────
FROM debian:stable-slim

# libpq client + ca-certificates only.
RUN apt-get update && apt-get install -y --no-install-recommends \
        libpq5 \
        ca-certificates \
        postgresql-client \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /app

# AOT binaries + native library + fixture schema.
COPY --from=builder /out/ /app/

# Ensures dart:ffi DynamicLibrary.open finds the .so.
ENV LD_LIBRARY_PATH=/app:${LD_LIBRARY_PATH}

# Mount /outputs for CSVs and SVGs.
VOLUME ["/outputs"]

# Default: TPC-C single-isolate, 3 reps × 5k tx, native driver.
# Override via `docker compose run bench-dart <other-args>`.
ENTRYPOINT ["/app/bench_tpcc_small"]
CMD ["--driver", "native", "--tx-count", "5000", "--reps", "3"]
