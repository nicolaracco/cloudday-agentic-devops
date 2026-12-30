#!/usr/bin/env bash
# check.sh drained|running COMMIT : verify the queue after an operation.
#   Waits (up to 5 minutes) until Argo CD's queue app runs COMMIT and is Healthy. Then:
#     drained  nothing pending or in flight;
#     running  jobs still complete: nothing pending, or completions rising.
#   Prints what it sees, then PASS or FAIL. Exit 0 only on PASS.
set -uo pipefail
mode=${1:?drained|running}; rev=${2:?commit}
rev=$(git -C "$(dirname "$0")/../../../cluster" rev-parse "$rev" 2>/dev/null || echo "$rev")
metrics() { kubectl get --raw /api/v1/namespaces/queue/services/queue-observer:metrics/proxy/metrics; }
val() { awk -v k="$1" '$1 == k { printf "%d", $2 }' <<<"$2"; }
deadline=$(( $(date +%s) + ${TIMEOUT:-300} )); last=""
while :; do
  app=$(kubectl -n argocd get applications.argoproj.io queue -o json)
  sync=$(jq -r '.status.sync.status' <<<"$app"); health=$(jq -r '.status.health.status' <<<"$app")
  synced=$(jq -r --arg r "$rev" '[.status.sync.revisions[]?, .status.sync.revision] | any(. == $r)' <<<"$app")
  m=$(metrics); limit=$(val queue_redis_limit_bytes "$m"); pending=$(val queue_pending_jobs "$m")
  inflight=$(val queue_inflight_jobs "$m"); done1=$(val queue_completed_jobs "$m")
  ok=1; why=""
  [[ "$synced" == true && "$sync" == Synced ]] || { ok=0; why="Argo CD not on ${rev:0:7} yet ($sync)"; }
  [[ $ok == 1 && "$health" != Healthy ]] && { ok=0; why="queue app $health"; }
  if [[ $ok == 1 && "$mode" == drained ]] && (( pending + inflight > 0 )); then ok=0; why="$pending pending, $inflight in flight"; fi
  if [[ $ok == 1 && "$mode" == running ]] && (( pending > 0 )); then
    sleep 10; done2=$(val queue_completed_jobs "$(metrics)")
    (( done2 > done1 )) || { ok=0; why="$pending pending and no completions in 10 s"; }
  fi
  line="argo=${sync}/${health} rev_ok=$synced limit=$limit pending=$pending inflight=$inflight completed=$done1"
  [[ "$line" != "$last" ]] && echo "$(date -u +%T) $line"; last=$line
  (( ok )) && { echo "PASS: $mode at ${rev:0:7}"; exit 0; }
  (( $(date +%s) > deadline )) && { echo "FAIL: $why"; exit 1; }
  sleep 5
done
