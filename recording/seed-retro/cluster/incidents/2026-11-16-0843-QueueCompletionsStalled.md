# 2026-11-16 08:43 UTC — QueueCompletionsStalled (maintenance lock during a Traffic window)

## Alert
`QueueCompletionsStalled` fired at 08:43:04 UTC:
`delta(queue_completed_jobs[2m]) == 0 and queue_pending_jobs > 0`.
131 jobs pending, 0 in flight, completions frozen at 28766 (accepted 28897).

## Cause
Two things at once. The `maintenance_gate` row lock held the worker for a minute while a Traffic window
filled Redis, and once the lock cleared the claim hit the Redis OOM deadlock from
[2026-11-14 20:25](2026-11-14-2025-QueueCompletionsStalled.md).

- Trigger: commit {{arm2}} "Arm finite queue Traffic window" (window 08:40:00–08:48:00 UTC).
- At 08:39:58 the worker logged `job_claimed` for `report-3f0c9e51a7d24b18`, then nothing until its
  `job_completed` at 08:40:58. The completion waits on `SELECT … FROM maintenance_gate … FOR UPDATE`.
  A 60 s wait is exactly the cap of `queue_lab.py lock`, so a maintenance lock was held from ~08:39:57.
- While the worker was blocked, the window started. Redis was full by 08:40:03 (first `submission_rejected` OOM).
- From 08:40:59, every claim failed with OOM: the deadlock. Without the lock the worker would have been
  claiming as the window filled, but at 6 jobs/s against 40 submits/s it would have deadlocked anyway.
- I could not see the lock itself: by 08:44 `pg_locks` held nothing on `maintenance_gate`, and
  `queue_lab.py lock` logs to the caller's terminal, not the pod.

## Evidence
- Worker: `job_claimed` 08:39:58 → `job_completed` 08:40:58 for the same id (60.4 s, normally ~0.2 s).
- Worker: `claim_failed` "OOM command not allowed when used memory > 'maxmemory'" every 1 s from 08:40:59.
- Producer: `submission_rejected` OOM from 08:40:03 (1 KiB backoff jobs rejected too).
- Observer: `queue_redis_used_bytes 6326144` > `queue_redis_limit_bytes 6291456`, `queue_inflight_jobs 0`.

## Fix (each a commit on values/queue.yaml, verified with queue-operations/check.sh)
1. {{stop2}} — `producer.enabled: false`. ConfigMap showed `producerEnabled: false` at 08:45:21.
2. {{raise2}} — TEMPORARY `redis.maxmemory: 16777216`. queue-configure applied it at 08:46:40.
   `check.sh drained {{raise2}}` → PASS at 08:47:02 (pending 0, inflight 0, completed 28897 = accepted).
3. {{revert2}} — revert of {{raise2}}. `check.sh drained {{revert2}}` → PASS at 08:50:31, after
   `redis_limit_applied 6291456` at 08:50:12.

## Follow-ups (not done)
- Don't take the maintenance lock while a Traffic window is armed. Nothing in the Lab stops it today.
- queue-service#1 (claim with an allow-oom script) is still open. This is the fourth deadlock in three days.

## Check first next time
1. Worker logs: a `job_claimed` → `job_completed` gap of ~60 s means the `maintenance_gate` lock. Check
   `pg_locks` on `queue-db` while it's happening.
2. Worker logs for `claim_failed` OOM after the lock clears: then it's the Redis deadlock. Stop the producer,
   raise `redis.maxmemory` to 16 MiB temporarily (16777216) so claims can drain, check `drained`, revert.
3. After the revert, wait for `queue_redis_limit_bytes` 6291456 before trusting `check.sh`.
