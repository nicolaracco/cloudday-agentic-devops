# 2026-11-24 10:29 UTC — QueueRedisNearLimit

## Alert
`QueueRedisNearLimit` fired at 10:29:16 UTC:
`queue_redis_used_bytes / queue_redis_limit_bytes > 0.9`.
Resolved on its own at 10:29:46. 129 pending at the page, completions rising.

## Cause
A Traffic window filled Redis to `maxmemory`. Same pattern as
[2026-11-20 15:02](2026-11-20-1502-QueueRedisNearLimit.md).

- Trigger: commit {{armB2}} "Arm finite queue Traffic window" (window 10:29:00–10:37:00 UTC).
- The producer sends 1500 jobs of 32 KiB every 25 ms. 6 MiB minus the ~1.8 MB baseline is ~130 jobs, so Redis
  is full in about 3 seconds. Then `RPUSH` gets OOM, the producer logs `submission_rejected` and switches to
  1 KiB jobs, one per second.
- The worker doesn't stop when Redis is full anymore. Its claim is an `allow-oom` script since queue-service#1
  ({{deploy}}), so it keeps claiming and every completion frees memory. 129 jobs drained in ~21 s.

## Evidence
- Producer: `submission_rejected` OOM at 10:29:03.
- Worker: no `claim_failed`. Completions kept going (29480 → 29609 during the page).
- Observer: `queue_redis_used_bytes` 6328320 at 10:29:10, 1897472 at 10:29:45. `queue_redis_limit_bytes` 6291456.

## Fix
Nothing to fix. The queue recovered without help.

## Follow-ups (not done)
- Second page for the same thing (see 2026-11-20). Windows of this size will keep paging.

## Check first next time
1. `claim_failed` in the worker logs: there should be none.
2. Is `queue_completed_jobs` rising? Is a Traffic window armed (`git log values/queue.yaml`)?
3. If yes to both, wait a minute; it resolves.
