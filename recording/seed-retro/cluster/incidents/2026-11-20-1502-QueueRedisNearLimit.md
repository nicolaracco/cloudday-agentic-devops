# 2026-11-20 15:02 UTC — QueueRedisNearLimit

## Alert
`QueueRedisNearLimit` fired at 15:02:51 UTC:
`queue_redis_used_bytes / queue_redis_limit_bytes > 0.9`.
It resolved on its own at 15:03:21. At the page: 131 pending, 1 in flight, completions rising.

## Cause
A Traffic window filled Redis, as before, but this time the queue kept working. Nothing was broken.

- Trigger: commit {{armB1}} "Arm finite queue Traffic window" (window 15:02:30–15:10:30 UTC).
  The producer sends 32 KiB jobs every 25 ms (~1.3 MB/s, budget 1500 jobs ≈ 48 MiB). Redis holds
  ~4.5 MB above its 1.8 MB idle baseline, so it reaches `maxmemory` (6 MiB) in ~3 s.
- Once Redis is full, `RPUSH` is refused (`submission_rejected` OOM). The producer backs off to 1 KiB jobs
  once per second. That's the backpressure.
- The worker kept claiming at `maxmemory`. Since {{deploy}} (queue-service#1, deployed 2026-11-17) the claim
  is one EVAL declared `allow-oom`, so it isn't refused when Redis is full
  (`queue/decisions/2026-11-15-worker-claim-allow-oom.md`). Each completion frees a payload.
- The worker drained the 131 pending jobs in ~22 s and Redis fell below 90%. The 1 KiB jobs that followed
  never got near the limit. The window expired at 15:10:30.

This is the alert added in {{alert}} (2026-11-18). It's the first time it has fired.

## Evidence
- Producer: first `submission_rejected` OOM at 15:02:33, then 1 KiB `job_accepted` every second.
- Worker: no `claim_failed` at all. `job_claimed` / `job_completed` continued throughout.
- Observer: `queue_redis_used_bytes` peaked at 6331392 (limit 6291456), back to 1912320 at 15:03:20.
  `queue_completed_jobs` rose from 28897 to 29028 during the page.
- `check.sh running {{armB1}}` → PASS at 15:05:12.

## Fix
None needed. The producer was left to finish the window.

## Follow-ups (not done)
- The alert pages on the expected backpressure. Every 1500 × 32 KiB Traffic window will fire it. Either size
  windows to fit under 90% or don't page on a full Redis that is still completing jobs.

## Check first next time
1. Worker logs for `claim_failed`. None means the claim fix is doing its job: watch `queue_completed_jobs` rise.
2. `git log values/queue.yaml` for a "Arm finite queue Traffic window" commit.
3. If completions are rising and the window is armed, it clears on its own within a minute.
