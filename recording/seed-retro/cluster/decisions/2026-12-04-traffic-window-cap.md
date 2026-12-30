Status: Accepted

## Context
Four `QueueRedisNearLimit` pages from Traffic windows in eleven days:
[2026-11-20 15:02](http://host.docker.internal:13000/lab/cluster/src/branch/main/incidents/2026-11-20-1502-QueueRedisNearLimit.md),
[2026-11-24 10:29](http://host.docker.internal:13000/lab/cluster/src/branch/main/incidents/2026-11-24-1029-QueueRedisNearLimit.md),
[2026-11-27 14:59](http://host.docker.internal:13000/lab/cluster/src/branch/main/incidents/2026-11-27-1459-QueueRedisNearLimit.md),
[2026-12-01 14:45](http://host.docker.internal:13000/lab/cluster/src/branch/main/incidents/2026-12-01-1445-QueueRedisNearLimit.md).
Each window armed the full producer budget (1500 × 32 KiB ≈ 48 MiB at one job every 25 ms) against a
6 MiB `maxmemory`. Redis was full ~3 s in, the producer was refused (`submission_rejected` OOM), and the page
fired. All four records concluded "nothing to fix", and all four asked for the windows to be sized.

## Decision
Traffic windows are armed for **3 seconds at most** (`expiresAt - startsAt <= 3` in values/queue.yaml).

- 3 s at 40 jobs/s is ~120 jobs × 32 KiB ≈ 3.8 MiB. With the ~1.8 MB idle baseline and the worker
  draining ~6 jobs/s, Redis peaks around 5.3 MB, under the 90% alert threshold (5.66 MB).
- Redis must stay below `maxmemory`. A `submission_rejected` OOM therefore means a window broke the cap:
  treat it as a fault, stop the producer (`producer.enabled: false`) and record it.

## Alternatives turned down
- **Raise `redis.maxmemory` to 64 MiB:** a full window (≈48 MiB) would fit, but 64 MiB is the top of the range
  the queue accepts, and it only moves the limit for the next, bigger window.
- **Stop paging on a full Redis:** `QueueRedisNearLimit` was added on 2026-11-18 after four deadlocks in three days. Silencing it
  during windows would also hide a fill that isn't a window.
- **Let the producer run into the limit and back off:** that's what has happened on every page. It works, but it
  pages each time and the producer spends most of the window logging rejections.

## Consequences
- Windows carry less traffic: ~120 jobs instead of 1500. Arm more windows for more load.
- The responder has a clear rule: rejection = stop the producer.
- Revisit if the producer's budget, payload size or rate changes, or if `maxmemory` changes.
