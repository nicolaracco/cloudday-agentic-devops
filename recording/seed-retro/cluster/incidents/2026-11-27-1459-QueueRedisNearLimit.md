# 2026-11-27 14:59 UTC — QueueRedisNearLimit

## Alert
`QueueRedisNearLimit` fired at 14:59:18 UTC:
`queue_redis_used_bytes / queue_redis_limit_bytes > 0.9`.
Resolved at 14:59:48 without action. 130 pending, 1 in flight at the page.

## Cause
Traffic window filled Redis. Third time this pattern has paged (2026-11-20, 2026-11-24).

- Trigger: commit {{armB3}} "Arm finite queue Traffic window" (window 14:59:00–15:07:00 UTC).
- How it fills: the producer's budget is 1500 × 32 KiB jobs, one every 25 ms, against a 6 MiB `maxmemory`
  with `noeviction`. With the 1.8 MB baseline, ~130 jobs fill it, about 3 s into the window.
- What happens next: `RPUSH` is refused with OOM, the producer logs `submission_rejected` and drops to
  1 KiB jobs every second. The worker keeps claiming because its claim runs as an `allow-oom` script
  (queue-service#1, deployed in {{deploy}}), and each completion frees 32 KiB. Redis is below 90% after ~20 s.

## Evidence
- Producer: `submission_rejected` OOM from 14:59:03.
- Worker: `job_completed` every ~0.17 s throughout, no `claim_failed`.
- Observer: `queue_redis_used_bytes` max 6334464, under 5.6 MB again at 14:59:40.
- `queue_completed_jobs` 30129 → 30259.

## Fix
None. Window left to expire.

## Follow-ups (not done)
- Still paging on expected backpressure (see the 2026-11-20 record's follow-up). Nobody has picked it up.

## Check first next time
1. No `claim_failed` in the worker, completions rising, a window armed: it will clear by itself.
2. If `claim_failed` OOM shows up, the claim fix is not deployed: check `image:` in values/queue.yaml.
