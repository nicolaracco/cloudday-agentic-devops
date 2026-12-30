Four `QueueRedisNearLimit` pages since the alert went in (2026-11-20, 11-24, 11-27, 12-01), all from Traffic windows that arm the producer's full budget against a 6 MiB Redis. Each record ends with the same follow-up: size the windows. This PR writes that down as a rule: windows are armed for 3 s at most. Why 3 s and what else was considered: [decisions/2026-12-04-traffic-window-cap.md](src/branch/traffic-window-cap/decisions/2026-12-04-traffic-window-cap.md).

No change to values: the cap applies to whoever arms a window. Nothing enforces it yet.

## Verify
- Arm a 3 s window. Expect no `submission_rejected` from the producer and no `QueueRedisNearLimit`.
  `queue_redis_used_bytes` should peak around 5.3 MB.

## Roll back
Revert this commit; windows go back to the full budget and the pages come back.
