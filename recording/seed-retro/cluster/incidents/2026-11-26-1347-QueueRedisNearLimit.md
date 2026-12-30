# 2026-11-26 13:47 UTC — QueueRedisNearLimit (manual submits)

## Alert
`QueueRedisNearLimit` fired at 13:47:33 UTC:
`queue_redis_used_bytes / queue_redis_limit_bytes > 0.9`.
Resolved at 13:48:03. 70 pending at the page.

## Cause
No Traffic window: `producer.enabled` is still true from {{armB2}}, but that window expired at 10:37:00 on 2026-11-24.
The jobs were submitted by hand, like on [2026-11-15 18:12](2026-11-15-1812-QueueCompletionsStalled.md).

- `queue_jobs` has 74 `manual-*` rows offered 13:47:27–13:47:30, all `payload_bytes 65536`, faster than one
  `submit` process goes: parallel `queue_lab.py submit --bytes 65536` again. 64 KiB jobs fill Redis after ~68.
- Unlike 2026-11-15, the worker didn't deadlock. The claim is an `allow-oom` script since queue-service#1 ({{deploy}}),
  so it kept draining. The last 4 submits were rejected with OOM, which is what the submitter would have seen.

## Evidence
- queue-db: 74 `manual-*` rows, 70 accepted, 4 rejected (OOM).
- Worker: `job_claimed` / `job_completed` for all 70 by 13:47:45, no `claim_failed`.
- Observer: `queue_redis_used_bytes` peaked at 6340608, limit 6291456.

## Fix
None needed.

## Follow-ups (not done)
- Same as 2026-11-15: find out who submits 64 KiB jobs by hand against the Lab's Redis, and why. Twice now.

## Check first next time
1. `manual-*` rows in `queue_jobs` (or `job_claimed` ids in the worker) when no window is armed.
2. `claim_failed` in the worker logs: none means it will drain on its own.
