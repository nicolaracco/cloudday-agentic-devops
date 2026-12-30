---
status: superseded by ADR-0009
---

# Temporal as a second, Postgres-heavy Workload

The OpenTelemetry Demo barely touches its Postgres, so database Scenarios (connection exhaustion, lock contention, WAL and vacuum pressure, slow queries) need a Workload that keeps one busy. Temporal runs alongside it, persisting every workflow state transition to a CloudNativePG cluster, with Temporal's `benchmark-workers` soak test as its Traffic. Hatchet (bundles RabbitMQ by default, load test runs for a fixed duration), Windmill (metrics are enterprise-only) and plain pgbench/HammerDB (benchmarks, not applications, with no app-level telemetry) were rejected. pgbench via `kubectl cnpg pgbench` stays available for injecting extra database load as a Fault.
