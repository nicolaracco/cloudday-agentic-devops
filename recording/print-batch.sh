#!/usr/bin/env bash
# print-batch.sh FIRST N : N headless takes (claude -p, PRINT=1) in a row, under a tunnel watchdog.
# Defaults are take 97/129's setup (pr-auto, v2 "Fix it with kubectl", production).
# Override from the environment (2026-11-14, clips after slide 34):
#   VARIANT=pr-auto|end|mem7|mem7f|split (split: LASTING=1 IMPROVER=1 for clip B)   PR_LINE=v1|v2|v3 and AUTO_ENV=production|lab (pr-auto only)
#   CLEAN, SEED, STALL, RESTORE, KEEP, MIN_AGE, CAPTURE, LIMIT  passed through to run-take.sh as they are.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"; cd "$HERE"
FIRST=${1:?first take}; N=${2:?runs}
VARIANT=${VARIANT:-pr-auto}
if [[ "$VARIANT" == pr-auto ]]; then export PR_LINE=${PR_LINE:-v2} AUTO_ENV=${AUTO_ENV:-production}
else unset PR_LINE AUTO_ENV; fi
for v in CLEAN SEED STALL RESTORE KEEP MIN_AGE CAPTURE LIMIT LASTING IMPROVER IMPROVER_LIMIT; do [[ -n "${!v:-}" ]] && export "$v"; done
export KUBECONFIG="$HOME/oncall/.secrets/admin.kubeconfig"
./up.sh >/dev/null 2>&1
# Watchdog (2026-11-14): the tunnels dropped twice mid-stall; bring them back within ~20 s.
( while :; do sleep 20
    nc -z 127.0.0.1 16443 2>/dev/null && nc -z 127.0.0.1 13000 2>/dev/null && nc -z 127.0.0.1 19090 2>/dev/null && continue
    echo "[$(date -u +%T)] watchdog: tunnel down, reopening"; pkill -f "ssh -F .*cloudday-lab"; ./up.sh >/dev/null 2>&1
  done ) &
WD=$!; trap 'kill $WD 2>/dev/null' EXIT
kubectl delete -f cluster/rbac-auto.yaml --ignore-not-found >/dev/null
takes=(); rc=0
for i in $(seq 0 $((N - 1))); do
  nn=$((FIRST + i))
  echo "=== run $((i + 1))/$N: take-$nn $VARIANT ${PR_LINE:-} ${AUTO_ENV:-} PRINT=1${CLEAN:+ CLEAN=$CLEAN}${SEED:+ SEED=$SEED}${STALL:+ STALL=$STALL}"
  PRINT=1 STUCK=1700 ./run-take.sh "$nn" "$VARIANT"; rc=$?
  [[ -d "takes/take-$nn" ]] && takes+=("takes/take-$nn")
  (( rc )) && { echo "=== stopping: run-take.sh exit $rc"; break; }
done
(( ${#takes[@]} )) && python3 tally.py "${takes[@]}" | tee "takes/tally-$FIRST-print.jsonl" | tail -1
exit "$rc"   # 2026-11-15: a failed run/restore must reach the caller (retake-batch.sh)
