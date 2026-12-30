# The database recovered. The jobs didn't.

A runnable, synthetic adaptation of the failure described in [Slack Engineering's 2017 queue account](https://slack.engineering/scaling-slacks-job-queue/). This is our deliberately constrained queue, not Slack's implementation and not a property of every Redis queue.

## Run

Requires Python 3.9+ and local `redis-server`, `redis-cli`, `initdb`, `pg_ctl`, and `psql` on PATH. No Python packages, Docker, credentials or shared cluster are needed, and nothing listens on the network.

From the repository root:

```sh
python3 demos/queue-stall/lab.py --output /tmp/queue-stall
```

On Debian and Ubuntu, `initdb` and `pg_ctl` are in `/usr/lib/postgresql/<version>/bin`: add it to PATH.

`--operator-console` runs the recovery one button at a time, on http://127.0.0.1:8765. Its memory panel needs macOS.

For a pause at the broken state, add `--pause-at-stall`. The runner prints local inspection commands, waits for Enter, and then performs the bounded recovery. Ctrl-C shuts down the temporary services. A sandbox must permit Postgres shared memory and Unix sockets.

The runner owns a temporary Postgres database and Redis server, accessible only through sockets in a private directory. It stops both in `finally`. Redis persistence is disabled because this is a disposable process-level reproduction. This does not test durability across a server crash.

## What happens

1. A notification completes normally.
2. An actual Postgres row lock blocks the next worker's database transaction.
3. Producers submit large report tasks and smaller notifications until Redis rejects both. Variable payload sizes are intentional and visible in the source.
4. The database lock is released. The blocked worker completes and database queries work again.
5. New claims still fail with real Redis OOM errors. Pending work remains intact. Three attempts spaced one second apart demonstrate the stall.
6. With producers stopped, the runner adds 2 MiB of bounded Redis headroom, drains accepted work, restores the original memory limit, and verifies a fresh task completes.

`queue_ops.py` is the key evidence: claiming a job copies its payload into an in-flight hash before removing it from the pending list. WATCH and MULTI/EXEC protect the transaction. If Redis refuses the allocating HSET while commands are queued, DISCARD leaves the pending task intact. This path needs write headroom to make progress. The runner uses one worker and does not claim to be a production queue library or a crash-recovery protocol.

The original Lua variant did not reliably remain stuck: with memory just below the limit Redis could admit the script and drain. It was discarded. The final demonstration uses the explicit transaction above, verified against Redis 8.10.2 and Postgres 18.6. The runner fails rather than faking the symptom if another server/version does not reproduce it.

## Evidence and boundaries

Each run writes `events.jsonl`, `result.json` on success, and server logs. The success check compares every accepted job ID with the database completion ledger, verifies no queued/in-flight work remains, and exercises new work under the restored limit. Counts are measured per run, not hardcoded stage numbers. The first rejected producer task was never accepted and is not counted as lost work.

Recovery is scripted validation, or explicitly approved through Enter in pause mode. The talk's clips were not recorded here but on the [lab](../../lab), where an agent investigated the same failure. Inspection commands printed by pause mode use the lab administrator's local identity; they are not a read-only agent permission boundary.

For a recording, expose only observations to the investigator: the stalled-job alert, worker errors, queue depth, Redis memory/configuration, database waits/completions, and `queue_ops.py`. Keep this README and the fault runner out of the investigator's workspace. Prepare read-only tool wrappers/credentials before claiming that the agent cannot mutate the lab.

Ordinary queue-depth/completion-rate monitoring supplies the trigger. An agent's task is to connect the evidence and propose recovery. In a deployment, first verify host/container capacity and persistence requirements, pause incoming work, and review the proposed memory adjustment. The extra 2 MiB is a lab setting, not a production recommendation. Retain the human execution boundary.
