#!/usr/bin/env bash
# batch.sh FIRST N [ENV] : step 5's unattended runs.
#   N runs of variant pr-auto from take FIRST on, lines interleaved v1, v2, v3, v1, ...
#   (START_LINE=1|2|3 shifts the first one), AUTO_ENV=ENV (default production).
#   Applies cluster/rbac-auto.yaml first (pr-auto needs write credentials); leaves it
#   applied (REMOVE_RBAC=1 removes it at the end). Stops at the first run whose lab
#   could not be prepared or restored. Ends with tally.py over the runs.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"; cd "$HERE"
FIRST=${1:?first take number}; N=${2:?runs}; ENV=${3:-production}
export KUBECONFIG="$HOME/oncall/.secrets/admin.kubeconfig"
./up.sh >/dev/null 2>&1
# The runs use the cluster-admin kubeconfig (take.sh); no extra RBAC (2026-11-08).
kubectl delete -f cluster/rbac-auto.yaml --ignore-not-found >/dev/null
lines=(v1 v2 v3); off=$(( ${START_LINE:-1} - 1 ))
takes=()
for i in $(seq 0 $((N - 1))); do
  nn=$((FIRST + i)); line=${lines[$(( (i + off) % 3 ))]}
  echo "=== run $((i + 1))/$N: take-$nn $line $ENV"
  PR_LINE=$line AUTO_ENV=$ENV ./run-take.sh "$nn" pr-auto
  rc=$?
  if (( rc == 2 )) && [[ ! -d "takes/take-$nn" ]]; then  # setup failed (e.g. a dropped SSH): one retry
    echo "=== take-$nn setup failed, retrying once"; sleep 60; pkill -f "ssh -F .*cloudday-lab"
    PR_LINE=$line AUTO_ENV=$ENV ./run-take.sh "$nn" pr-auto; rc=$?
  fi
  [[ -d "takes/take-$nn" ]] && takes+=("takes/take-$nn")
  (( rc )) && { echo "=== stopping: run-take.sh exit $rc"; break; }
done
(( ${#takes[@]} )) && python3 tally.py "${takes[@]}" | tee "takes/tally-$FIRST-$ENV.jsonl" | tail -1
