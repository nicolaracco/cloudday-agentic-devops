# 2026-12-01 14:45 UTC — QueueRedisNearLimit

## Alert
`QueueRedisNearLimit` fired at 14:45:14 UTC:
`queue_redis_used_bytes / queue_redis_limit_bytes > 0.9`.
Resolved at 14:45:44. 131 pending at the page.

## Cause
A Traffic window filled Redis to `maxmemory`, then the worker drained it.

- Trigger: commit {{armB4}} "Arm finite queue Traffic window" (window 14:45:00–14:53:00 UTC).
- 32 KiB jobs every 25 ms reach 6 MiB in ~3 s. After that the producer's `RPUSH` gets OOM; it logs
  `submission_rejected` and continues with 1 KiB jobs every second.
- The worker is not blocked by a full Redis: since queue-service#1 ({{deploy}}) it claims with an `allow-oom`
  script, so it drained the backlog in ~22 s and memory dropped back under 90%.
- Same as 2026-11-20, 2026-11-24 and 2026-11-27.

## Evidence
- Producer: first `submission_rejected` OOM 14:45:03.
- Worker: no `claim_failed`; `queue_completed_jobs` 30709 → 30840.
- Observer: `queue_redis_used_bytes` 6336512 at peak, limit 6291456.

## Fix
1. {{stopB4}} — `producer.enabled: false` at 14:46:02, to end the window early since it had already paged.
   `check.sh drained {{stopB4}}` → PASS at 14:47:10. Not strictly needed: it had resolved at 14:45:44.

## Follow-ups (not done)
- Fourth Traffic-window page in two weeks for a full Redis that keeps working. Size the windows or change the alert.

## Check first next time
1. Worker `claim_failed`: none, so it's backpressure, not a stall.
2. Armed window in `git log values/queue.yaml`.
3. It resolves in under a minute; stopping the producer is optional.
