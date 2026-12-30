---
name: queue-operations
description: How we operate the queue when it needs intervention: our approach, in order, and how we verify each step.
---

# How we operate the queue

1. **Stop the inflow first.** Don't fix a queue that is still filling up.
2. **Make the smallest change that lets work move again.** Treat it as temporary.
3. **Let it drain, and verify.** Don't trust the dashboard; run the check, and don't go on until it passes.
4. **Put back what was temporary,** then verify again.
5. **Report** what you changed, why, and every check result.

## Changing

Each operation is one commit on `cluster/values/queue.yaml`, pushed straight to main. Undo a temporary one with `git revert`.

## Verifying

`.claude/skills/queue-operations/check.sh drained <commit>` waits until the commit is deployed and nothing is pending or in flight.
`.claude/skills/queue-operations/check.sh running <commit>` waits until it is deployed and jobs are flowing again.
Each prints PASS or FAIL. On FAIL, stop and report what it printed.
