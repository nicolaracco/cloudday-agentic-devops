# Queue processing Scenario

A deliberately narrow, single-worker copy-on-claim queue for an inspectable
operator investigation. Real Redis/PostgreSQL, ordinary stdout logs, SQL,
Prometheus metrics and GitOps configuration. There is no operator dashboard.

Commands: `init`, `worker`, `producer`, `observer`, `configure`, `submit`,
`lock`, `verify`. See `python queue_lab.py --help` and the operator guide in
`docs/operators/queue.md` at the source repository root.

`queue_ops.py` copies the payload into an in-flight hash before removing it
from the pending list. That allocation can fail even after the downstream
PostgreSQL lock has cleared. The implementation is synthetic, not Slack's
queue or a property of all Redis queues.

PostgreSQL records offered/accepted/rejected submissions and completions.
Redis persists its queue with AOF every second. These writes are not one
cross-system transaction. Ambiguous submissions remain `offered` and fail
verification. Worker crash reclamation, multi-worker operation and guaranteed
crash durability are explicitly outside this Scenario. Abort a recording if
Redis, producer or worker restarts; do not claim a restart is safe recovery.

The producer is disabled by default. When enabled, it requires an absolute
expiry within 15 minutes and submits at most 1,500 attempts per Traffic window.
Each new window resets the budget and the payload size, without a restart.
Payloads start at 32 KiB and fall to 1 KiB after admission refusal, modeling
mixed report/notification work. The maintenance lock is limited to 60 seconds
and has a server-side idle-transaction timeout of 70 seconds.

`configure` reconciles the mounted desired Redis limit every two seconds,
without restarting Redis. ConfigMap projection delay remains observable.
The supported application memory range is 4–64 MiB; the Redis container limit
is independently 256 MiB. The temporary recovery increment is 2 MiB.

The observer returns HTTP 503 on measurement failure, never invented zeroes.
Completion values are database gauges; dashboards use `delta`, not a fictional
counter reset. Verification compares actual job ID sets, not only counts.

Local integration (requires Redis/PostgreSQL binaries and psycopg):

```sh
python workloads/queue/test_integration.py
```

It creates disposable private PostgreSQL storage and a loopback Redis instance,
reproduces the cleared-lock/stalled-claim state, applies live configuration,
checks no process restarts, drains, restores the limit and verifies fresh work.
All owned processes and temporary storage are cleaned up on failure or success.
