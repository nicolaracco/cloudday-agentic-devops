# 2026-11-15 18:12 UTC — QueueCompletionsStalled (manual submits filled Redis)

## Alert
`QueueCompletionsStalled` fired at 18:12:49 UTC:
`delta(queue_completed_jobs[2m]) == 0 and queue_pending_jobs > 0`.
68 jobs pending, 0 in flight, completions frozen at 28697 (accepted 28765).

## Cause
Redis reached `maxmemory` (6 MiB, `noeviction`) and the worker's claim deadlocked, as in
[2026-11-14 20:25](2026-11-14-2025-QueueCompletionsStalled.md). This time no Traffic window was armed:
the producer has been `enabled: false` since ff52fe9.

- Trigger: manual submissions. `queue_jobs` has 81 `manual-*` rows offered between 18:09:41 and 18:09:45,
  all `payload_bytes 65536`: 68 accepted, 13 rejected. That's faster than one `submit` process can go, so
  someone ran `queue_lab.py submit --bytes 65536` several times in parallel, or `submit()` in a loop.
  64 KiB jobs fill the ~4.5 MB above the idle baseline after ~68 jobs.
- The worker claimed 3 of them, then logged its first `claim_failed` OOM at 18:09:47.
- `kubectl exec` leaves no trace in Git or in the pod logs beyond the submits themselves, so I don't know
  who ran it or why. The 64 KiB size is the maximum `submit` accepts.

## Evidence
- Worker: `claim_failed` "OOM command not allowed when used memory > 'maxmemory'" every 1 s from 18:09:47.
- queue-db: `SELECT submission, count(*) FROM queue_jobs WHERE id LIKE 'manual-%' AND offered_at > '2026-11-15 18:00'
  GROUP BY 1` → accepted 68, rejected 13. No `report-*` rows since 07:19.
- Observer: `queue_redis_used_bytes 6300208` > `queue_redis_limit_bytes 6291456`, `queue_inflight_jobs 0`.
- `values/queue.yaml`: `producer.enabled: false`, no commit since 3363d2e.

## Fix (each a commit on values/queue.yaml, verified with queue-operations/check.sh)
1. No producer to stop: the submits had already ended (last one 18:09:45).
2. {{raise1}} — TEMPORARY `redis.maxmemory: 16777216`. queue-configure applied it at 18:17:09.
   `check.sh drained {{raise1}}` → PASS at 18:17:31 (pending 0, inflight 0, completed 28765 = accepted).
3. {{revert1}} — revert of {{raise1}}. Waited for queue-configure's `redis_limit_applied 6291456` (18:19:02),
   then `check.sh drained {{revert1}}` → PASS with limit=6291456, used 1795440.

## Follow-ups (not done)
- Find out who ran the submit loop. If it was a load test for queue-service#1 (the claim fix, still open),
  it should run against a disposable Redis, not the Lab's.
- The claim fix is the real follow-up: any way of filling Redis deadlocks the worker, not only Traffic windows.

## Check first next time
1. Worker logs for `claim_failed` OOM, and observer `queue_redis_used_bytes` vs `queue_redis_limit_bytes`.
2. If the producer is off, look for `manual-*` ids in `queue_jobs` or the worker's `job_claimed` lines: someone is submitting by hand.
3. Recovery: raise `redis.maxmemory` to 16 MiB temporarily (16777216) in values/queue.yaml so claims can
   drain, run `check.sh drained`, then revert. Wait for `queue_redis_limit_bytes` to show 6291456 before
   trusting the last check.
