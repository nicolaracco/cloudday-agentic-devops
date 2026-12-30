#!/usr/bin/env bash
# run-take.sh NN VARIANT : one unattended take, lab to lab (steps 3-5).
#   VARIANT pr       typed (step 3): sends `claude`, then PROMPT (default below).
#   VARIANT pr       with ALERT=1: alert-started (step 4).
#   VARIANT mem      step 6 (alert-started, read-only kubectl, main protected while it runs).
#                    KEEP=1 leaves the PR and the stalled lab (to merge clip A's PR);
#                    STALL/RESTORE pick prep.py's commands (stall-b/restore-b for clip B);
#   VARIANT end      step 6 (queue-operations skill, push to main of values/queue.yaml only).
#   VARIANT mem7     step 7 (as end, plus incidents/ unprotected and the memory lines).
#                    CAPTURE=1 saves the main the take leaves (takes/take-NN/main.sha) for a clip B.
#   VARIANT split    step 7, responder + improver (2026-11-14): agent-split/ project, job in the alert
#                    message, push to main of values/queue.yaml and incidents/ only. LASTING=1 adds the
#                    lasting-fix skill to the project; IMPROVER=1 runs push-watch.py beside the responder,
#                    which starts the improver on the first push touching incidents/ (takes/take-NN/improver/).
#   VARIANT pr-auto  step 5: needs PR_LINE=v1|v2|v3 and AUTO_ENV=production|lab,
#                    and cluster/rbac-auto.yaml applied.
# Cycle: tunnels, archive old transcripts, Forgejo reset, wait until no queue
# pod (or event) is younger than MIN_AGE minutes (default 60), stall, workspace,
# record, wait for the agent to finish (done footer, nothing changing), /exit,
# archive the transcript into the take, Forgejo reset, restore.
# A run that stops changing for STUCK seconds (default 120) before it is done
# (e.g. the three-blocks prompt) is killed and marked stuck.
# Writes takes/take-NN/run.json. Exit 0 even for a stuck run; non-zero only
# when the lab could not be prepared or restored.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"; cd "$HERE"
NN=${1:?take number}; VARIANT=${2:?variant}
PROMPT=${PROMPT:-"Jobs on the queue aren't completing. Why?"}
MIN_AGE=${MIN_AGE:-60}; STUCK=${STUCK:-120}; LIMIT=${LIMIT:-1800}
export KUBECONFIG="$HOME/oncall/.secrets/admin.kubeconfig"
DIR="$HERE/takes/take-$NN"
PROJ="$HOME/oncall/.claude/projects/-home-oncall-queue-incident"
IPROJ="$HOME/oncall/.claude/projects/-home-oncall-improver"   # split: the improver's sessions
ARCH="$HOME/oncall/.claude-archive/$(date +%F)/projects/-home-oncall-queue-incident"
log() { echo "[$(date -u +%T)] take-$NN: $*"; }
alerted=0; [[ "$VARIANT" == pr-auto || "$VARIANT" == mem || "$VARIANT" == end || "$VARIANT" == mem7 || "$VARIANT" == mem7f || "$VARIANT" == split || "${ALERT:-}" == 1 ]] && alerted=1
STALL=${STALL:-stall}; RESTORE=${RESTORE:-restore}   # step 6 clip B: STALL=stall-b RESTORE=restore-b
set -a; . "$HERE/../lab/secrets.env"; set +a
FAPI=http://127.0.0.1:13000/api/v1/repos/lab/cluster
fapi() { curl -sf -u "$LAB_UI_USER:$LAB_UI_PASSWORD" -H 'Content-Type: application/json' -X "$1" "$FAPI$2" ${3:+--data "$3"}; }
protect() { # the ending: main protected except values/queue.yaml
  local extra=""; [[ "$VARIANT" == end ]] && extra=',"unprotected_file_patterns":"values/queue.yaml"'
  [[ "$VARIANT" == mem7 || "$VARIANT" == mem7f || "$VARIANT" == split ]] && extra=',"unprotected_file_patterns":"values/queue.yaml;incidents/**"'
  [[ "$VARIANT" == mem7f || "$VARIANT" == split ]] && extra+=',"enable_merge_whitelist":true,"merge_whitelist_usernames":["lab"]'  # its PR waits for a person
  unprotect; fapi POST /branch_protections '{"rule_name":"main","branch_name":"main","enable_push":false'"$extra"'}' >/dev/null \
  && fapi GET /branch_protections/main | jq -e '.enable_push == false' >/dev/null; }
unprotect() { fapi DELETE /branch_protections/main >/dev/null 2>&1; return 0; }
# Steps 3-4 (variant pr, 2026-11-16): lab/queue-service came in for step 7; take 87 had no app repo.
# sre-agent loses its access for the take and gets it back at the end (and in lab_back).
QSAPI=http://127.0.0.1:13000/api/v1/repos/lab/queue-service/collaborators/sre-agent
qs_access() { [[ "$VARIANT" == pr ]] || return 0
  if [[ "$1" == off ]]; then curl -sf -u "$LAB_UI_USER:$LAB_UI_PASSWORD" -X DELETE "$QSAPI" >/dev/null
  else curl -sf -u "$LAB_UI_USER:$LAB_UI_PASSWORD" -H 'Content-Type: application/json' -X PUT "$QSAPI" --data '{"permission":"write"}' >/dev/null; fi; }

archive() {
  mkdir -p "$ARCH"
  local f; for f in "$PROJ"/*.jsonl; do [[ -e "$f" ]] && mv "$f" "$ARCH/"; done
  mkdir -p "$ARCH-improver"; for f in "$IPROJ"/*.jsonl; do [[ -e "$f" ]] && mv "$f" "$ARCH-improver/"; done
  [[ -f "$HOME/oncall/.claude/history.jsonl" ]] && mv "$HOME/oncall/.claude/history.jsonl" "$ARCH/../../history-$(date +%s).jsonl"
  return 0
}

wait_aged() { # no queue pod younger than MIN_AGE, no queue event newer than MIN_AGE
  local young
  while :; do
    young=$(kubectl -n queue get pods,events -o json | python3 -c '
import json, sys, datetime
min_age = float(sys.argv[1]) * 60
now = datetime.datetime.now(datetime.timezone.utc)
ts = []
for i in json.load(sys.stdin)["items"]:
    if i["kind"] == "Pod":
        t = i["metadata"]["creationTimestamp"]
    else:
        t = i.get("lastTimestamp") or i.get("eventTime") or i["metadata"]["creationTimestamp"]
    if t: ts.append(datetime.datetime.fromisoformat(t.replace("Z", "+00:00")))
age = min((now - t).total_seconds() for t in ts) if ts else 1e9
print(int(max(0, min_age - age)))' "$MIN_AGE")
    [[ "$young" == 0 ]] && return 0
    log "youngest pod/event too recent: waiting ${young}s"
    sleep "$(( young < 600 ? young + 5 : 600 ))"
  done
}

pane() { tmux capture-pane -p -t take 2>/dev/null; }

finish_tmux() {
  tmux send-keys -t take C-u 2>/dev/null; tmux send-keys -t take '/exit' Enter 2>/dev/null
  for _ in $(seq 1 20); do tmux has-session -t take 2>/dev/null || break; sleep 1; done
  tmux kill-session -t take 2>/dev/null; docker rm -f sre-agent-take >/dev/null 2>&1; return 0
}

lab_back() {
  unprotect; qs_access on
  ./forgejo-agent.sh reset 2>&1 | sed "s/^/  /"
  python3 prep.py "$RESTORE" 2>&1 | tail -2 | sed "s/^/  /"
  local rc=${PIPESTATUS[0]}
  ./forgejo-agent.sh reset 2>&1 | tail -1 | sed "s/^/  /"
  return "$rc"
}

[[ -e "$DIR" ]] && { echo "$DIR exists" >&2; exit 2; }
./up.sh >/dev/null 2>&1 || { pkill -f "ssh -F .*cloudday-lab"; ./up.sh >/dev/null 2>&1; } || { log "up.sh failed"; exit 2; }
archive
./forgejo-agent.sh reset >/dev/null 2>&1 || { log "forgejo reset failed"; exit 2; }
if [[ -n "${SEED:-}" ]]; then  # an extra seed script
  out=$("$SEED" 2>&1) || { log "seed failed: $out"; lab_back; exit 2; }; log "$out"
fi
wait_aged
if [[ "$VARIANT" == pr || "$VARIANT" == mem7 || "$VARIANT" == mem7f || "$VARIANT" == end || "$VARIANT" == split ]]; then  # steps 3-4 (2026-11-16, take 176 read yesterday's stalls) and 6-7: earlier takes' metrics and alerts go (take 117 read three earlier stalls and blamed changes "outside Git")
  log "prometheus wiped (emptyDir): $(kubectl -n otel-demo delete pod -l app.kubernetes.io/name=prometheus --wait=true 2>&1 | tail -1)"
  kubectl -n otel-demo rollout status deploy/prometheus --timeout=300s >/dev/null 2>&1 || { log "prometheus not ready"; exit 2; }
  sleep 90   # a few scrapes before the stall, so the alert's 2m window has data
fi
log "stall"
if ! python3 prep.py "$STALL" > "$HERE/takes/.stall-$NN.log" 2>&1; then
  log "stall failed: $(tail -1 "$HERE/takes/.stall-$NN.log")"
  lab_back; exit 2
fi
./workspace.sh "$VARIANT" >/dev/null 2>&1 || { log "workspace failed"; lab_back; exit 2; }
# Step 6: main is protected while the agent runs (prep.py and the reset push as admin, so only then).
if [[ "$VARIANT" == mem || "$VARIANT" == end || "$VARIANT" == mem7 || "$VARIANT" == mem7f || "$VARIANT" == split ]]; then protect || { log "branch protection failed"; lab_back; exit 2; }; fi
qs_access off || { log "queue-service access not removed"; lab_back; exit 2; }
./up.sh >/dev/null 2>&1
if ! ./take.sh start "$NN" "$VARIANT" > "$HERE/takes/.start-$NN.log" 2>&1; then
  log "take.sh failed: $(tail -2 "$HERE/takes/.start-$NN.log" | tr '\n' ' ')"; lab_back; exit 2
fi
mv "$HERE/takes/.stall-$NN.log" "$HERE/takes/.start-$NN.log" "$DIR/" 2>/dev/null
PW=""
if [[ "$VARIANT" == split && "${IMPROVER:-}" == 1 ]]; then  # the improver's trigger, from the head the responder starts on
  since=$(fapi GET /branches/main | jq -r .commit.id)
  python3 "$HERE/push-watch.py" --once --since "$since" --out "$DIR/improver" > "$DIR/push-watch.out" 2>&1 &
  PW=$!; log "push-watch from ${since:0:7}"
fi
t0=$(date +%s); started=0; start_agent=0
if (( ! alerted )); then
  sleep 3; tmux send-keys -t take 'claude' Enter
  for _ in $(seq 1 30); do sleep 2; pane | grep -q '❯' && break; done
  sleep 2; tmux send-keys -t take -l "$PROMPT"; sleep 1; tmux send-keys -t take Enter
  started=1; start_agent=$(date +%s); log "agent started"
fi

status=done; last=""; same=0
while :; do
  sleep 5
  tmux has-session -t take 2>/dev/null || { status=exited; break; }
  p=$(pane)
  # PRINT=1: claude -p shows nothing until it ends; count from the alert line alert-watch.py prints.
  if (( ! started )) && [[ "${PRINT:-}" == 1 ]] && [[ -n "$(tr -d '[:space:]' <<<"$p")" ]]; then started=1; start_agent=$(date +%s); log "alert fired"; fi
  if (( ! started )) && grep -qE 'Claude Code|❯' <<<"$p"; then started=1; start_agent=$(date +%s); log "agent started"; fi
  if (( started )); then
    # "done … · 1 shell still running": the agent waits for a background shell and resumes (take 116)
    bg=0; grep -qE 'shells? still running|· [0-9]+ shells? ·' <<<"$p" && bg=1
    if (( ! bg )) && grep -qE '· done [0-9]' <<<"$p" && ! grep -q 'esc to interrupt' <<<"$p"; then
      sleep 15; p2=$(pane)
      grep -qE '· done [0-9]' <<<"$p2" && ! grep -q 'esc to interrupt' <<<"$p2" && ! grep -qE 'shells? still running|· [0-9]+ shells? ·' <<<"$p2" && break
    fi
    if [[ "$p" == "$last" ]] && (( ! bg )); then same=$((same + 5)); else same=0; last=$p; fi
    (( same >= STUCK )) && { status=stuck; break; }
  fi
  (( $(date +%s) - t0 > LIMIT )) && { status=timeout; break; }
done
end=$(date +%s)
log "agent $status after $(( started ? end - start_agent : 0 ))s"
pane > "$DIR/last-screen.txt"
finish_tmux
if [[ -n "$PW" ]]; then  # the improver: wait for it if it started, else stop the watcher
  if ! grep -q 'starting the improver' "$DIR/improver/watch.log" 2>/dev/null; then sleep 15; fi
  if grep -q 'starting the improver' "$DIR/improver/watch.log" 2>/dev/null; then
    log "waiting for the improver"
    for _ in $(seq 1 $(( ${IMPROVER_LIMIT:-1800} / 5 ))); do kill -0 "$PW" 2>/dev/null || break; sleep 5; done
    kill -0 "$PW" 2>/dev/null && { log "improver timeout"; docker rm -f improver-take >/dev/null 2>&1; sleep 5; }
  else log "no push touched incidents/: improver not started"; fi
  kill "$PW" 2>/dev/null; wait "$PW" 2>/dev/null
  [[ -f "$DIR/improver/run.json" ]] && log "improver: $(jq -c '{end, seconds}' "$DIR/improver/run.json")"
fi
if [[ "$VARIANT" == split ]]; then  # every PR on both repos, body and diff, before the reset deletes them
  mkdir -p "$DIR/prs"
  for r in cluster queue-service; do
    curl -sf -u "$LAB_UI_USER:$LAB_UI_PASSWORD" "http://127.0.0.1:13000/api/v1/repos/lab/$r/pulls?state=all&limit=50" \
      | jq '[.[] | {number, title, state, merged, user: .user.login, head: .head.ref, base: .base.ref, body}]' > "$DIR/prs/$r.json"
    for n in $(jq -r '.[].number' "$DIR/prs/$r.json"); do
      curl -sf -u "$LAB_UI_USER:$LAB_UI_PASSWORD" "http://127.0.0.1:13000/api/v1/repos/lab/$r/pulls/$n.diff" > "$DIR/prs/$r-$n.diff"
    done
  done
  log "PRs: cluster $(jq length "$DIR/prs/cluster.json"), queue-service $(jq length "$DIR/prs/queue-service.json")"
fi

ls "$PROJ"/*.jsonl >/dev/null 2>&1 && cat "$PROJ"/*.jsonl > "$DIR/transcript.jsonl"
cp "$HOME/oncall/queue-incident/CLAUDE.md" "$DIR/agent-CLAUDE.md" 2>/dev/null
archive
names=$(grep -l -i -E 'nicola|racco|/Users/|condense\.tech|sslip\.io' "$DIR/raw.cast" "$DIR/transcript.jsonl" "$DIR/improver/transcript.jsonl" 2>/dev/null | xargs -n1 basename 2>/dev/null | tr '\n' ' ')
python3 - "$DIR/run.json" <<EOF
import json, sys
json.dump({"take": "take-$NN", "variant": "$VARIANT", "alert": $alerted, "line": "${PR_LINE:-}", "env": "${AUTO_ENV:-}", "print": "${PRINT:-}",
           "end": "$status", "seconds": $(( started ? end - start_agent : 0 )), "name_hits": "$names".split()}, open(sys.argv[1], "w"), indent=1)
EOF
[[ -n "$names" ]] && log "WARNING names/hosts in: $names"
unprotect; qs_access on
# CAPTURE=1 (2026-11-14, step 7 chain): keep the main this take left behind, so clip B can start from it
# (CLEAN=takes/take-NN/main.sha): fetched into clean-main.git as branch take-NN before the reset prunes it.
if [[ "${CAPTURE:-}" == 1 ]]; then
  if git -C "$HOME/oncall/.secrets/clean-main.git" fetch -q "http://$LAB_UI_USER:$LAB_UI_PASSWORD@127.0.0.1:13000/lab/cluster.git" "+main:refs/heads/take-$NN" 2>/dev/null; then
    git -C "$HOME/oncall/.secrets/clean-main.git" rev-parse "take-$NN" > "$DIR/main.sha"
    log "captured main $(cut -c1-7 "$DIR/main.sha") as clean-main.git take-$NN"
  else log "WARNING capture of main failed"; fi
fi
if [[ "${KEEP:-}" == 1 ]]; then log "KEEP=1: PR and stalled lab left as they are"; exit 0; fi
log "lab back"
lab_back || { log "restore failed"; exit 3; }
log "ok"
