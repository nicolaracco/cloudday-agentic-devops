Fixes the Redis-OOM claim deadlock behind both `QueueCompletionsStalled` pages (2026-11-14 20:25 and 2026-11-15 07:14). Why this approach and what else was considered: [decisions/2026-11-15-worker-claim-allow-oom.md](src/branch/worker-claim-allow-oom/decisions/2026-11-15-worker-claim-allow-oom.md).

**Not tested against a live Redis.** I had no Redis binary, compiler, or pod/exec rights. The `allow-oom` behavior was checked in the Redis 8.2.2 source (cited in the record), and the Python only syntax-checked.

## Rollout
1. After the merge, the Build Pipeline builds `registry.lab/lab/queue-service:<merge sha>`. Make sure the PipelineRun in `build` succeeds.
2. **A person must bump `image:` in `cluster/values/queue.yaml`** to that tag (the current image is `registry.lab/lab/queue:86f5a70…`). Argo CD then recreates the worker. The other roles share the image, but their code is unchanged.
3. Until step 2 is live, keep the 07:14 record's advice: don't arm another 1500 × 32 KiB Traffic window.

## Verify
- The worker logs `job_claimed` / `job_completed` after the restart. Run `check.sh drained <commit>` → PASS.
- Then test the outcome that was broken: arm one Traffic window. Expect `submission_rejected` OOM from the producer (backpressure). Expect **no** `claim_failed` from the worker, and `queue_completed_jobs` to keep rising while `queue_redis_used_bytes` sits at the limit. `QueueCompletionsStalled` must not fire. After the window, `check.sh drained` → PASS with `queue_redis_limit_bytes` 6291456 and no operator `maxmemory` bump.

## Roll back
Revert the `image:` bump in `cluster/values/queue.yaml`, or `git revert` this commit and roll the rebuilt image. If it stalls first, use the 3-commit recovery in the 07:14 incident record.

