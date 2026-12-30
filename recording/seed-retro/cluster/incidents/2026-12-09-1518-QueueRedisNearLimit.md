# 2026-12-09 15:18 UTC — QueueRedisNearLimit (Traffic window over the cap)

## Alert
`QueueRedisNearLimit` fired at 15:18:15 UTC:
`queue_redis_used_bytes / queue_redis_limit_bytes > 0.9`.
130 pending at the page.

## Cause
A Traffic window was armed for 8 minutes. [decisions/2026-12-04-traffic-window-cap.md](../decisions/2026-12-04-traffic-window-cap.md)
caps windows at 3 s so Redis stays under 90%.

- Trigger: commit {{armW1}} "Arm finite queue Traffic window" (window 15:18:00–15:26:00 UTC, 480 s).
  The windows armed since the decision ({{armC1}}) were 3 s.
- With 480 s the producer runs until Redis is full (~3 s), then gets `submission_rejected` OOM.
  Per the decision, a rejection means a window broke the cap and is treated as a fault.

## Evidence
- Producer: `submission_rejected` OOM from 15:18:03.
- Worker: no `claim_failed`; completions rising (31005 → 31135).
- Observer: `queue_redis_used_bytes` 6332416, limit 6291456.

## Fix (verified with queue-operations/check.sh)
1. {{stopW1}} — `producer.enabled: false`, as the decision says. ConfigMap showed `producerEnabled: false` at 15:20:31.
   `check.sh drained {{stopW1}}` → PASS at 15:21:05.

## Follow-ups (not done)
- Nothing checks the cap when a window is armed. The arming commit could be refused if `expiresAt - startsAt > 3`.

## Check first next time
1. `git log values/queue.yaml`: how long is the armed window (`expiresAt - startsAt`)?
2. Over 3 s: stop the producer (decisions/2026-12-04-traffic-window-cap.md).
3. `claim_failed` in the worker logs should still be zero.
