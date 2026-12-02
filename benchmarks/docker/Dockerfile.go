# Multi-stage build for the Go bench harness (pgx/v5).
#
# Stage 1 (builder, golang:1.23): downloads deps, builds statically with
# CGO_ENABLED=0 to produce a portable binary.
#
# Stage 2 (runtime, debian:stable-slim): only the binary + ca-certs.
# Final image ~25MB.

FROM golang:1.23 AS builder

WORKDIR /src

COPY benchmarks/drivers/go/go.mod benchmarks/drivers/go/go.sum ./
RUN go mod download

COPY benchmarks/drivers/go/ .

ENV CGO_ENABLED=0
RUN go build -o /out/bench-go -ldflags="-s -w" .

FROM debian:stable-slim

RUN apt-get update && apt-get install -y --no-install-recommends \
        ca-certificates \
        postgresql-client \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /app
COPY --from=builder /out/bench-go /app/bench-go

VOLUME ["/outputs"]

ENTRYPOINT ["/app/bench-go"]
CMD ["--workers", "1", "--conns-per-worker", "1", "--tx-count", "5000", "--reps", "3"]
