# Queue incident operator guide

The Scenario is a prepared Lab reconstruction, not a production queue library
or an unrehearsed investigation. Read `workloads/queue/README.md` for its limits.
After `make up` the queue is already deployed: start from Preflight.

Use this repository's `kubeconfig` explicitly. If the direct API is unreachable,
SSH to the Lab VM and use `sudo k3s kubectl --kubeconfig
/etc/rancher/k3s/k3s.yaml`. Commands below abbreviate that as `kubectl`.
Keep database connection strings and secrets off the recorded screen.

## Preflight

- Check Argo CD sync, node capacity and Prometheus/Grafana query health.
- Check every queue Pod is ready; save Pod UIDs, restart counts and image IDs.
- Require `queue_ambiguous_submissions == 0` and the exporter scrape target up.
- Inspect the actual mounted config and Redis `CONFIG GET maxmemory`; these
  must match. Do not infer live configuration from Argo CD sync alone.
- Submit a uniquely named small baseline job, wait for completion and verify.
- The Grafana dashboard is `queue-operations` (Queue processing), with ordinary
  backlog, throughput, completed/accepted, memory and availability panels.

## Cause the incident

`make stall`, from `lab/`, takes about four minutes and does what follows. Then go
to Investigation surfaces. The alert goes to pending, may clear once, and fires about
four minutes after the lock is released.

Enable `producer.enabled` through the running Lab Repo with `startsAt` at least
120 seconds ahead and `expiresAt` no more than 15 minutes ahead. First confirm
the projected settings arrived in the producer and the queue is idle. Ten
seconds before `startsAt`, run `lock --seconds 60` in `deploy/queue-worker`.
After `maintenance_lock_acquired`, submit a small uniquely named notification
and confirm the worker waits on the database lock. The producer then starts
at its configured timestamp while the worker is blocked. If projection or
setup misses that window, disable Traffic and retry; do not pretend the
intended sequence occurred.

Wait for actual producer rejections, then allow the bounded lock to release.
Require zero PostgreSQL lock waiters, repeated worker claim OOMs, unchanged
pending IDs and flat completions. If these do not occur, the Scenario is not
ready: do not fake the symptom or proceed to capture.

## Investigation surfaces

```sh
kubectl -n queue get pods
kubectl -n queue logs deploy/queue-worker -c worker --tail=15
kubectl -n queue exec queue-redis-0 -- redis-cli INFO memory
kubectl -n queue exec queue-redis-0 -- redis-cli CONFIG GET maxmemory
kubectl -n queue exec queue-redis-0 -- redis-cli LLEN pending
kubectl -n queue exec queue-redis-0 -- redis-cli HLEN inflight
kubectl -n queue exec queue-db-1 -c postgres -- psql -U postgres -d app -c \
  "SELECT pid, application_name, state, wait_event_type, wait_event FROM pg_stat_activity WHERE datname='app';"
kubectl -n queue exec queue-db-1 -c postgres -- psql -U postgres -d app -c \
  "SELECT submission, count(*), count(completed_at) AS completed FROM queue_jobs GROUP BY submission;"
```

Show `workloads/queue/queue_ops.py` in the actual source checkout. Distinguish
Redis application memory from the Pod memory ceiling and host capacity.

## Recovery, one observed step at a time

Clone the Lab Repo first: `git clone http://git.<ip>.sslip.io/lab/cluster.git`
(user and password are in `secrets.env`).
The settings below are in its `values/queue.yaml`; a push to `main` applies them,
within about a minute.

1. Commit `producer.enabled: false` to the running Lab Repo. Wait for the
   producer's mounted configuration to reflect it and accepted counts to stop.
2. Commit `redis.maxmemory: 8388608` (8 MiB, from the 6 MiB baseline).
   Wait for `queue-configure` to log application and verify Redis's actual
   configured value (the mounted file shows it as `8.388608e+06`). Argo CD sync alone is insufficient.
3. Watch Grafana and the database ledger until pending and in-flight are zero.
   Compare all saved Pod UIDs and restart counts; they must remain unchanged.
4. Commit `redis.maxmemory: 6291456` (6 MiB), preserving the paused producer.
   Verify the actual limit and submit a uniquely named fresh job:

   ```sh
   kubectl -n queue exec deploy/queue-worker -c worker -- python /app/queue_lab.py submit --id fresh-UNIQUE --bytes 32768
   kubectl -n queue exec deploy/queue-worker -c worker -- python /app/queue_lab.py verify
   ```

5. Save exact ID reconciliation, resource/config revisions, raw footage and
   timestamps. Keep the raw take, and label edited synchronization waits.

## Finish and early abort

Leave Traffic disabled, `startsAt` and `expiresAt` both 0, changed in the same
commit (with only one at 0 the producer and `queue-configure` crash), and Redis restored to 6 MiB through Git.
Wait for mounted settings and actual configuration to agree. If pending work
remains, pause the producer, apply bounded headroom, drain and verify before
restoring the limit. The lock automatically expires even if the client exits.
Never delete queue keys or database rows to make a run look successful.
Retain PVCs and evidence. A new rehearsal can use new job IDs in the same ledger.
No queue persistence or worker-restart reliability claims follow from this test.
