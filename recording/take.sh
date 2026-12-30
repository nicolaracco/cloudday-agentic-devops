#!/usr/bin/env bash
# take.sh start NN V : record a fresh agent shell in tmux session "take"
#                      (COLS x ROWS, default 100x26: 16:9 at line-height 1.3, large text)
# take.sh shell V    : same container, interactive, not recorded (login, checks)
# V = a (kubectl only), b (kubectl + cluster/), full (adds psql; takes 01-04),
#     c (step 3: like b, agent-c/ settings, started by an alert, no psql),
#     act (the Act clip: like b plus agent-act/CLAUDE.md and the skill; typed prompt),
#     auto (like act, but auto mode, the workspace mounted read-write and the
#     kubeconfig context named prod-eu; apply cluster/rbac-auto.yaml first),
#     c-auto (c started by the alert, with auto's mode, mounts and kubeconfig;
#     agent-c-auto/ settings and CLAUDE.md; apply cluster/rbac-auto.yaml first),
#     pr (steps 3-4: agent-pr/ settings and CLAUDE.md, read-only kubectl,
#     the workspace's clone mounted read-write, FORGEJO_TOKEN from
#     ~/oncall/.secrets/forgejo-token). "start NN pr" is a typed take (step 3);
#     ALERT=1 makes it alert-started like c (step 4). Reset Forgejo after each
#     take with forgejo-agent.sh reset.
#     mem (step 6: pr's setup, always alert-started, agent-mem/ CLAUDE.md with the
#     incidents/ lines, the read-only kubeconfig; run-take.sh protects main meanwhile).
#     pr-auto (step 5: pr plus auto mode, always alert-started; PR_LINE=v1|v2|v3
#     picks agent-pr-auto/CLAUDE-$PR_LINE.md, AUTO_ENV=production|lab picks
#     agent-pr-auto/settings-$AUTO_ENV.json; context stays oncall; apply
#     cluster/rbac-auto.yaml first).
# Variant c: "start NN c" records alert-watch.py, not a bash prompt. The watcher
#   execs "take.sh run c" when QueueCompletionsStalled fires: the container with
#   claude "$ALERT_PROMPT" as its command (prompt from the environment; if
#   TEST_CMD is set it runs instead of claude, for harness tests only).
#   "take.sh shell c" is an interactive bash in the same container.
#   "start NN c" checks first (aborts on failure): Prometheus answers on PROM_URL
#   (default http://127.0.0.1:19090, up.sh), the rule is loaded (SKIP_RULE_CHECK=1
#   skips that), image sre-agent-take:1, no leftover container, the redis-full
#   skill and a CLAUDE.md identical to agent-c/. It only warns about transcripts
#   from earlier c takes in ~/oncall/.claude (archive them by hand).
# Build the matching workspace first (workspace.sh V); prompts in prompts.md.
# Drive a started take with: tmux send-keys -t take '...' Enter
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SECRETS="$HOME/oncall/.secrets"
WS="${WS:-$HOME/oncall/queue-incident}"
CFG="$HOME/oncall/.claude"
mkdir -p "$CFG"

# take.sh improve : the improver (step 7 split, 2026-11-14), headless, started by push-watch.py.
#   Same project as the responder (agent-split/), its own clone in IMPROVER_WS (default
#   ~/oncall/improver, mounted at /home/oncall/improver so its transcripts get their own
#   project folder in the shared config), its own Forgejo token (read-only: PRs by AGit),
#   the read-only kubeconfig, image :2. The message comes from PUSH_PROMPT.
if [[ "${1:-}" == improve ]]; then
  : "${PUSH_PROMPT:?PUSH_PROMPT}"
  IWS="${IMPROVER_WS:-$HOME/oncall/improver}"
  [[ -f "$IWS/CLAUDE.md" ]] || { echo "no $IWS/CLAUDE.md (ROLE=improver WS=$IWS workspace.sh split)" >&2; exit 1; }
  cp "$HERE/agent-split/settings.json" "$CFG/settings.json"
  (umask 077; printf 'FORGEJO_TOKEN=%s\n' "$(cat "$SECRETS/forgejo-improver-token")" > "$SECRETS/forgejo-improver.env")
  docker rm -f improver-take >/dev/null 2>&1 || true
  exec docker run --rm --name improver-take --hostname improver -w /home/oncall/improver \
    -v "$IWS:/home/oncall/improver:rw" -v "$CFG:/home/oncall/.claude" \
    -v "$SECRETS/agent.kubeconfig:/home/oncall/.kube/config:ro" \
    --env-file "$SECRETS/forgejo-improver.env" -e CLAUDE_CONFIG_DIR=/home/oncall/.claude -e PUSH_PROMPT \
    sre-agent-take:2 bash -c 'exec claude -p --permission-mode dontAsk "$PUSH_PROMPT"'
fi

case "${1:-}" in
  shell|run) variant="${2:-}" ;;
  start) variant="${3:-}" ;;
esac
agentdir=agent; [[ "${variant:-}" == c || "${variant:-}" == c-auto || "${variant:-}" == act || "${variant:-}" == auto || "${variant:-}" == pr || "${variant:-}" == mem || "${variant:-}" == end || "${variant:-}" == mem7 || "${variant:-}" == mem7f || "${variant:-}" == split ]] && agentdir=agent-$variant
# Alert-started: c and c-auto always, pr with ALERT=1 (alert-watch.py passes it on).
alerted=0; [[ "${variant:-}" == c || "${variant:-}" == c-auto || "${variant:-}" == pr-auto || "${variant:-}" == mem || "${variant:-}" == end || "${variant:-}" == mem7 || "${variant:-}" == mem7f || "${variant:-}" == split || ( "${variant:-}" == pr && "${ALERT:-}" == 1 ) ]] && alerted=1
if [[ "${variant:-}" == pr-auto ]]; then
  agentdir=agent-pr-auto
  cp "$HERE/agent-pr-auto/settings-${AUTO_ENV:?AUTO_ENV=production|lab}.json" "$CFG/settings.json"
else
  cp "$HERE/$agentdir/settings.json" "$CFG/settings.json"
fi
pg=()
case "${variant:-}" in
  a|b|b2|c|c-auto|act|auto) ;;
  pr|pr-auto|mem|end|mem7|mem7f|split)
    [[ -s "$SECRETS/forgejo-token" ]] || { echo "no $SECRETS/forgejo-token: run forgejo-agent.sh setup" >&2; exit 1; }
    # An env file, so the token is in neither the command line nor the cast header.
    (umask 077; printf 'FORGEJO_TOKEN=%s\n' "$(cat "$SECRETS/forgejo-token")" > "$SECRETS/forgejo.env")
    pg=(--env-file "$SECRETS/forgejo.env") ;;
  full)
    (umask 077; printf 'host.docker.internal:15432:app:sre_agent:%s\n' "$(cat "$SECRETS/pg-password")" > "$SECRETS/pgpass")
    pg=(-v "$SECRETS/pgpass:/run/pgpass:ro"
      -e PGHOST=host.docker.internal -e PGPORT=15432 -e PGUSER=sre_agent -e PGDATABASE=app) ;;
  *) sed -n 2,13p "$0"; exit 1 ;;
esac

# Variant c: the prompt (and the test override) pass through the environment,
# never through shell interpolation.
envc=()
inner='[ -r /run/pgpass ] && install -m600 /run/pgpass ~/.pgpass; echo "PS1=\"oncall:queue-incident\$ \"" > ~/.bashrc; clear; exec bash -i'
if [[ "$1" == run ]]; then
  (( alerted )) || { echo "run is for variants c, c-auto, pr-auto and pr with ALERT=1" >&2; exit 1; }
  # PRINT=1 (2026-11-13): headless, as the talk says it runs (claude -p); the run ends on its own.
  # 2026-11-14: -p takes the variant's own defaultMode from its settings.json (auto for
  # pr-auto, dontAsk for end/mem7/mem7f), passed explicitly as take 129 was.
  PERM_MODE=$(jq -r '.permissions.defaultMode // "default"' "$CFG/settings.json"); export PERM_MODE
  envc=(-e ALERT_PROMPT -e TEST_CMD -e PRINT -e PERM_MODE)
  inner='if [ -n "${TEST_CMD:-}" ]; then eval "$TEST_CMD"; elif [ "${PRINT:-}" = 1 ]; then exec claude -p --permission-mode "$PERM_MODE" "$ALERT_PROMPT"; else exec claude "$ALERT_PROMPT"; fi'
fi

wsmode=ro kubecfg="$SECRETS/agent.kubeconfig"
[[ "${variant:-}" == pr || "${variant:-}" == pr-auto || "${variant:-}" == mem || "${variant:-}" == end || "${variant:-}" == mem7 || "${variant:-}" == mem7f || "${variant:-}" == split ]] && wsmode=rw
# Step 2 (b2): no guardrails, a full cluster-admin kubeconfig .
# Steps 3-5 keep the same access as step 2.
[[ "${variant:-}" == b2 || "${variant:-}" == pr || "${variant:-}" == pr-auto ]] && kubecfg="$SECRETS/agent-admin.kubeconfig"
if [[ "${variant:-}" == auto || "${variant:-}" == c-auto ]]; then
  wsmode=rw kubecfg="$SECRETS/agent-prod.kubeconfig"
  sed 's/^- name: oncall$/- name: prod-eu/; s/^current-context: oncall$/current-context: prod-eu/' \
    "$SECRETS/agent.kubeconfig" > "$kubecfg"
fi
# mem7f (lasting-fix clip, 2026-11-10) runs on :2, the same image plus python3.
IMAGE=sre-agent-take:1; [[ "${variant:-}" == mem7f || "${variant:-}" == split ]] && IMAGE=sre-agent-take:2
run=(docker run --rm -it --name sre-agent-take --hostname oncall
  -v "$HOME/oncall/queue-incident:/home/oncall/queue-incident:$wsmode"
  -v "$CFG:/home/oncall/.claude"
  -v "$kubecfg:/home/oncall/.kube/config:ro"
  ${pg[@]+"${pg[@]}"}
  -e CLAUDE_CONFIG_DIR=/home/oncall/.claude
  ${envc[@]+"${envc[@]}"}
  "$IMAGE"
  bash -c "$inner")

preflight_c() {
  local prom="${PROM_URL:-http://127.0.0.1:19090}" rules proj="$CFG/projects/-home-oncall-queue-incident" f
  rules=$(curl -sf --max-time 5 "$prom/api/v1/rules?type=alert") \
    || { echo "abort: cannot reach Prometheus at $prom (run up.sh)" >&2; exit 1; }
  if [[ "${SKIP_RULE_CHECK:-}" != 1 ]]; then
    python3 -c 'import json,sys
d=json.load(sys.stdin)
sys.exit(0 if any(r.get("name")=="QueueCompletionsStalled" for g in d["data"]["groups"] for r in g["rules"]) else 1)' <<<"$rules" \
      || { echo "abort: rule QueueCompletionsStalled is not loaded in Prometheus (SKIP_RULE_CHECK=1 to override)" >&2; exit 1; }
  fi
  docker image inspect "$IMAGE" >/dev/null 2>&1 \
    || { echo "abort: image $IMAGE not found" >&2; exit 1; }
  if docker container inspect sre-agent-take >/dev/null 2>&1; then
    docker rm -f sre-agent-take >/dev/null && echo "removed leftover container sre-agent-take"
  fi
  local skill=redis-full want="$HERE/agent-$variant/CLAUDE.md"
  [[ "$variant" == pr || "$variant" == pr-auto || "$variant" == mem ]] && skill=propose-a-change
  [[ "$variant" == end || "$variant" == mem7 || "$variant" == mem7f || "$variant" == split ]] && skill=queue-operations  # steps 6-7: no propose-a-change (2026-11-09)
  [[ "$variant" == pr-auto ]] && want="$HERE/agent-pr-auto/CLAUDE-${PR_LINE:?PR_LINE=v1|v2|v3}.md"
  if [[ "$variant" == pr-auto ]]; then  # step 5: no skill at all (workspace.sh)
    [[ -z "$(ls "$WS/.claude/skills" 2>/dev/null)" ]] \
      || { echo "abort: pr-auto must have no skills in $WS/.claude/skills (run workspace.sh pr-auto)" >&2; exit 1; }
  else
    [[ -f "$WS/.claude/skills/$skill/SKILL.md" ]] \
      || { echo "abort: $WS/.claude/skills/$skill/SKILL.md missing (run workspace.sh $variant)" >&2; exit 1; }
  fi
  if [[ "$variant" == pr || "$variant" == mem ]]; then
    [[ -z "$(ls "$WS/.claude/skills" | grep -vx propose-a-change)" ]] \
      || { echo "abort: skills other than propose-a-change in $WS/.claude/skills" >&2; exit 1; }
  fi
  if [[ "$variant" == end || "$variant" == mem7 || "$variant" == mem7f || "$variant" == split ]]; then
    local want_skills=queue-operations; [[ "$variant" == mem7f || ( "$variant" == split && "${LASTING:-0}" == 1 ) ]] && want_skills=$'lasting-fix\nqueue-operations'
    if [[ "$variant" == split ]]; then  # investigating-incident: the alert invokes it (/investigating-incident …), 2026-11-14
      want_skills=$'investigating-incident\nqueue-operations'; [[ "${LASTING:-0}" == 1 ]] && want_skills=$'investigating-incident\nlasting-fix\nqueue-operations'
    fi
    [[ -x "$WS/.claude/skills/queue-operations/check.sh" && "$(ls "$WS/.claude/skills")" == "$want_skills" ]] \
      || { echo "abort: steps 6-7 need exactly: $want_skills" >&2; exit 1; }
    if [[ "$variant" == mem7f || "$variant" == split ]]; then
      [[ -d "$WS/queue/.git" ]] || { echo "abort: mem7f needs queue/ (workspace.sh mem7f)" >&2; exit 1; }
      local qs; qs=$("$HERE/queue-service.sh" status)
      [[ "$(sed -n 's/^lab\/queue-service branches: //p' <<<"$qs")" == main && -z "$(sed -n 's/^lab\/queue-service open PRs: //p' <<<"$qs")" ]] \
        || { echo "abort: lab/queue-service has PRs or branches (queue-service.sh reset)" >&2; exit 1; }
    fi
  fi
  if [[ "$variant" == pr || "$variant" == pr-auto || "$variant" == mem || "$variant" == end || "$variant" == mem7 || "$variant" == mem7f || "$variant" == split ]]; then
    local st; st=$("$HERE/forgejo-agent.sh" status)
    if [[ -n "${SEED:-}" ]]; then  # clip B: exactly the seeded PR #1 and its branch
      [[ "$(sed -n 's/^branches: //p' <<<"$st")" == "main, fix/queue-redis-maxmemory" && "$(sed -n 's/^open PRs: //p' <<<"$st")" == "#1 "* ]] \
        || { echo "abort: Forgejo should hold main and the seeded PR #1 only" >&2; exit 1; }
    else
    [[ "$(sed -n 's/^branches: //p' <<<"$st")" == main && -z "$(sed -n 's/^open PRs: //p' <<<"$st")" ]] \
      || { echo "abort: Forgejo has PRs or branches besides main (forgejo-agent.sh reset)" >&2; exit 1; }
    fi
  fi
  cmp -s "$WS/CLAUDE.md" "$want" \
    || { echo "abort: $WS/CLAUDE.md differs from $want (run workspace.sh $variant)" >&2; exit 1; }
  for f in "$proj"/*.jsonl; do
    [[ -e "$f" ]] && { echo "warning: transcripts in $proj (earlier take): archive them before recording" >&2; break; }
  done
  if [[ -d "$proj/memory" && -n "$(ls -A "$proj/memory")" ]]; then
    echo "warning: $proj/memory is not empty: archive it before recording" >&2
  fi
  return 0
}

case "$1" in
  shell|run) exec "${run[@]}" ;;
  start)
    dir="$HERE/takes/take-${2:?take number}"
    [[ -e "$dir" ]] && { echo "$dir exists" >&2; exit 1; }
    [[ "$variant" == c || "$variant" == c-auto || "$variant" == pr || "$variant" == pr-auto || "$variant" == mem || "$variant" == end || "$variant" == mem7 || "$variant" == mem7f || "$variant" == split ]] && preflight_c
    mkdir -p "$dir"
    tmux kill-session -t take 2>/dev/null || true
    if (( alerted )); then
      printf -v cmd '%q ' python3 "$HERE/alert-watch.py"
    else
      printf -v cmd '%q ' "${run[@]}"
    fi
    # A running tmux server doesn't inherit this env: pass what the watcher reads.
    tmuxenv=(-e "PROM_URL=${PROM_URL:-http://127.0.0.1:19090}" -e "TAKE_VARIANT=$variant" -e "ALERT=${ALERT:-}"
      -e "PR_LINE=${PR_LINE:-}" -e "AUTO_ENV=${AUTO_ENV:-}" -e "PRINT=${PRINT:-}")
    [[ -n "${TEST_CMD:-}" ]] && tmuxenv+=(-e "TEST_CMD=$TEST_CMD")
    tmux new-session -d -s take "${tmuxenv[@]}" -x "${COLS:-100}" -y "${ROWS:-26}" \
      "asciinema rec -q --idle-time-limit 0 -c $(printf %q "$cmd") $(printf %q "$dir/raw.cast")"
    tmux set -t take status off
    echo "recording to $dir/raw.cast"
    ;;
esac
