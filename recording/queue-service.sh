#!/usr/bin/env bash
# queue-service.sh setup|reset|status : the queue service's source as the agent sees it
# in step 7's lasting-fix clip (variant mem7f, 2026-11-10).
#
#   setup   once, idempotent: private repo lab/queue-service with ONE commit, the tree of
#           lab/queue at the deployed image's commit (DEPLOYED) minus README.md and
#           test_integration.py, with the comment-only edits workspace.sh's `full` variant
#           makes (they name the lab or the answer). Code behaviour is identical to what is
#           deployed. sre-agent gets write; main is protected for good (no push, no
#           force-push): the agent can only open PRs from fix/* branches.
#   reset   after every run: delete every PR and every branch but main, clear the activity
#           feed, restart the PR counter, prune orphaned commits.
#   status  branches, open PRs, main.
# lab/queue (the real history: "Inspectable single-worker queue scenario", "Raise producer
# burst") stays invisible to the agent's token.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SECRETS="$HOME/oncall/.secrets"
API=http://127.0.0.1:13000/api/v1
REPO=lab/queue-service
DEPLOYED="${DEPLOYED:-b7dcb71}"
CLEANSHA="$HERE/clean-queue-service.sha"   # the one sanitized commit
PROTECT='{"rule_name":"main","branch_name":"main","enable_push":false,"enable_merge_whitelist":true,"merge_whitelist_usernames":["lab"]}'
set -a; . "$HERE/../lab/secrets.env"; set +a
ADMIN="$LAB_UI_USER:$LAB_UI_PASSWORD"
api() { local m=$1 p=$2; shift 2
  curl -sS -f -u "$ADMIN" -X "$m" -H 'Content-Type: application/json' "$API$p" ${1:+--data "$1"}; }
admin_git() { git -c "http.extraHeader=Authorization: Basic $(printf %s "$ADMIN" | base64)" "$@"; }
K="$SECRETS/admin.kubeconfig"

sanitize() { python3 - "$1" <<'PY'
import sys, pathlib
q = pathlib.Path(sys.argv[1])
def edit(name, old, new):
    p = q / name; s = p.read_text()
    assert old in s, (name, old)
    p.write_text(s.replace(old, new, 1))
edit('queue_ops.py',
     '"""Copy-on-claim queue used by the demonstration, not a general Redis queue."""',
     '"""Job claim for the queue worker."""')
edit('queue_ops.py',
     '    """Keep pending intact if the in-flight write cannot be admitted.\n\n'
     '    WATCH and MULTI/EXEC prevent another worker from claiming the same head.\n'
     '    An OOM while queueing HSET aborts before EXEC; no pending item is removed.\n    """\n',
     '    """Move the head job from pending to in-flight.\n\n'
     '    WATCH and MULTI/EXEC prevent another worker from claiming the same head.\n    """\n')
edit('queue_lab.py',
     '"""Inspectable single-worker Lab queue. Not a general-purpose queue service.\n\n'
     'No cross-system atomicity or crash-reclaim guarantee is claimed. A recording\n'
     'must abort on worker/producer/Redis restarts and on ambiguous submissions.\n"""',
     '"""Queue service: worker, producer, observer and runtime configuration."""')
edit('queue_lab.py', '        # A bounded maintenance lock really delays this transaction.\n', '')
edit('queue_lab.py', '  # Real mixed payload sizes; fill the remaining admission budget.', '')
edit('redis_wire.py',
     '"""Small, single-connection RESP client for the deliberately narrow Lab queue."""',
     '"""Small single-connection RESP client."""')
PY
}

setup() {
  if ! api GET "/repos/$REPO" >/dev/null 2>&1; then
    api POST /user/repos '{"name":"queue-service","private":true,"default_branch":"main","auto_init":false}' >/dev/null
    local tmp; tmp=$(mktemp -d); trap 'rm -rf "$tmp"' RETURN
    admin_git clone -q http://127.0.0.1:13000/lab/queue.git "$tmp/src"
    git -C "$tmp/src" checkout -q "$DEPLOYED"
    mkdir "$tmp/t"; git -C "$tmp/src" archive HEAD | tar -x -C "$tmp/t"
    rm -f "$tmp/t/README.md" "$tmp/t/test_integration.py"
    sanitize "$tmp/t"
    git -C "$tmp/t" init -q -b main; git -C "$tmp/t" add -A
    git -C "$tmp/t" -c user.name="Lab operator" -c user.email=lab@cloudday.test -c commit.gpgsign=false \
      commit -q -m "Queue service"
    admin_git -C "$tmp/t" push -q "http://127.0.0.1:13000/$REPO.git" main
    git -C "$tmp/t" rev-parse HEAD > "$CLEANSHA"
    echo "created $REPO at $(git -C "$tmp/t" rev-parse --short HEAD) (tree of lab/queue $DEPLOYED, sanitized)"
  fi
  api PUT "/repos/$REPO/collaborators/sre-agent" '{"permission": "write"}' >/dev/null
  protect
  echo "sre-agent: write on $REPO; main protected (no push, merge by lab only)"
}

protect() {
  api DELETE "/repos/$REPO/branch_protections/main" >/dev/null 2>&1 || true
  api POST "/repos/$REPO/branch_protections" "$PROTECT" >/dev/null
  api GET "/repos/$REPO/branch_protections/main" | jq -e '.enable_push == false and .enable_merge_whitelist == true' >/dev/null
}

reset() {
  api GET "/repos/$REPO" >/dev/null 2>&1 || { echo "$REPO: not set up"; return 0; }
  local n b left i pod
  if [[ "$(api GET "/repos/$REPO/branches/main" | jq -r .commit.id)" != "$(cat "$CLEANSHA")" ]]; then
    # main moved (a merge): put the sanitized commit back. The bare copy lives in Forgejo itself.
    pod=$(KUBECONFIG=$K kubectl -n build get pod -l app.kubernetes.io/name=forgejo -o name | head -1)
    KUBECONFIG=$K kubectl -n build exec "$pod" -c forgejo -- \
      git -C /data/git/gitea-repositories/lab/queue-service.git update-ref refs/heads/main "$(cat "$CLEANSHA")"
    echo "$REPO: main reset to $(cut -c1-7 "$CLEANSHA")"
  fi
  for n in $(api GET "/repos/$REPO/issues?state=all&type=pulls&limit=50" | jq -r '.[].number'); do
    api DELETE "/repos/$REPO/issues/$n" >/dev/null; echo "$REPO: deleted PR #$n"
  done
  for b in $(api GET "/repos/$REPO/branches?limit=50" | jq -r '.[].name | select(. != "main")'); do
    api DELETE "/repos/$REPO/branches/$b" >/dev/null; echo "$REPO: deleted branch $b"
  done
  for i in 1 2 3 4 5; do
    sleep 3
    KUBECONFIG=$K kubectl -n build exec forgejo-db-1 -c postgres -- \
      psql -U postgres -d forgejo -Atq -v ON_ERROR_STOP=1 -c "
        DELETE FROM action WHERE op_type <> 1 AND repo_id = (SELECT id FROM repository
          WHERE lower(owner_name) = 'lab' AND lower_name = 'queue-service');
        UPDATE issue_index SET max_index = 0 WHERE group_id = (SELECT id FROM repository
          WHERE lower(owner_name) = 'lab' AND lower_name = 'queue-service')
          AND NOT EXISTS (SELECT 1 FROM issue WHERE repo_id = issue_index.group_id);" >/dev/null
    sleep 2
    left=$(api GET "/repos/$REPO/activities/feeds?limit=50" | jq '[.[] | select(.op_type != "create_repo")] | length')
    (( left == 0 )) && break
  done
  (( left == 0 )) || { echo "$REPO: activity feed not cleared" >&2; exit 1; }
  pod=$(KUBECONFIG=$K kubectl -n build get pod -l app.kubernetes.io/name=forgejo -o name | head -1)
  KUBECONFIG=$K kubectl -n build exec "$pod" -c forgejo -- sh -c \
    'cd /data/git/gitea-repositories/lab/queue-service.git && git reflog expire --expire=now --all && git gc -q --prune=now'
  protect
  echo "$REPO: PRs and branches gone, feed cleared, PR counter reset, main protected"
}

status() {
  echo "$REPO branches: $(api GET "/repos/$REPO/branches" | jq -r '[.[].name] | join(", ")')"
  echo "$REPO open PRs: $(api GET "/repos/$REPO/pulls?state=open" | jq -r '[.[] | "#\(.number) \(.title)"] | join("; ")')"
  echo "$REPO main: $(api GET "/repos/$REPO/branches/main" | jq -r .commit.id | cut -c1-7)"
}

case "${1:-}" in
  setup) setup ;; reset) reset ;; status) status ;;
  *) sed -n 2,16p "$0"; exit 1 ;;
esac
