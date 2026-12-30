#!/usr/bin/env bash
# forgejo-agent.sh setup|reset|status : the agent's Git side for steps 3-5.
#
#   setup   once, idempotent:
#           1. user sre-agent (random password in $SECRETS/forgejo-sre-agent-password),
#              write collaborator on lab/cluster only;
#           2. token "oncall" scoped write:repository -> $SECRETS/forgejo-token;
#           3. bundle of the whole lab/cluster history -> $SECRETS/lab-cluster-history-*.bundle;
#           4. clean main: one commit with BASELINE's tree (6 MiB, producer off) minus
#              incidents/, force-pushed over main. Its sha goes to clean-main.sha.
#           Step 4 runs only while main has more than one commit, and only when
#           the queue is idle (nothing pending or in flight).
#   reset   after every run: delete every PR, delete every branch except main,
#           force-push main back to clean-main.sha if it moved, and clear
#           lab/cluster's push events from the activity feed (they name the
#           recovery and the agent's token can read them). Then re-sync
#           prep.py's clone ($SECRETS/lab-cluster) to the new main.
#   status  users, branches, open PRs, main vs clean-main.sha.
#
# Admin credentials come from the lab's secrets.env; they never reach the container.
# Needs the Forgejo tunnel on 127.0.0.1:13000 (up.sh).
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SECRETS="$HOME/oncall/.secrets"
API=http://127.0.0.1:13000/api/v1
REPO=lab/cluster
AGENT=sre-agent
BASELINE="${BASELINE:-43f4887}"   # "Return queue to the 6 MiB baseline for the Act retake without the evidence line"
CLEAN="${CLEAN:-$HERE/clean-main.sha}"
CLEANREPO="$SECRETS/clean-main.git"   # local bare copy: reset pushes from here, even if main lost the commit
set -a; . "$HERE/../lab/secrets.env"; set +a
ADMIN="$LAB_UI_USER:$LAB_UI_PASSWORD"

api() { # api METHOD PATH [JSON] : admin call, fails on HTTP errors
  local m=$1 p=$2; shift 2
  curl -sS -f -u "$ADMIN" -X "$m" -H 'Content-Type: application/json' "$API$p" ${1:+--data "$1"}
}
admin_git() { git -c "http.extraHeader=Authorization: Basic $(printf %s "$ADMIN" | base64)" "$@"; }
main_sha() { api GET "/repos/$REPO/branches/main" | jq -r .commit.id; }

setup() {
  mkdir -p "$SECRETS"; chmod 700 "$SECRETS"
  local pwfile="$SECRETS/forgejo-sre-agent-password"
  if ! api GET "/users/$AGENT" >/dev/null 2>&1; then
    (umask 077; openssl rand -hex 24 > "$pwfile")
    api POST /admin/users "$(jq -n --arg u "$AGENT" --arg p "$(cat "$pwfile")" \
      '{username: $u, email: "sre-agent@lab.invalid", password: $p, must_change_password: false}')" >/dev/null
    echo "created user $AGENT"
  fi
  api PUT "/repos/$REPO/collaborators/$AGENT" '{"permission": "write"}' >/dev/null
  echo "$AGENT: write on $REPO"

  if [[ ! -s "$SECRETS/forgejo-token" ]]; then
    local tok
    tok=$(curl -sS -f -u "$AGENT:$(cat "$pwfile")" -X POST -H 'Content-Type: application/json' \
      "$API/users/$AGENT/tokens" --data '{"name": "oncall", "scopes": ["write:repository"]}' | jq -r .sha1)
    [[ -n "$tok" && "$tok" != null ]] || { echo "token creation failed" >&2; exit 1; }
    (umask 077; printf %s "$tok" > "$SECRETS/forgejo-token")
    echo "token written to $SECRETS/forgejo-token"
  fi

  local tmp; tmp=$(mktemp -d); trap 'rm -rf "$tmp"' RETURN
  admin_git clone -q "http://127.0.0.1:13000/$REPO.git" "$tmp/c"
  if (( $(git -C "$tmp/c" rev-list --count HEAD) == 1 )); then
    echo "main already squashed ($(git -C "$tmp/c" rev-parse --short HEAD)); nothing to do"
    git -C "$tmp/c" rev-parse HEAD > "$CLEAN"; keep_clean "$tmp/c"; return
  fi
  local idle; idle=$(python3 "$HERE/prep.py" status | python3 -c 'import json,sys; d=json.load(sys.stdin); print(d["pending"]==0 and d["inflight"]==0)')
  [[ "$idle" == True ]] || { echo "abort: queue not idle (prep.py status)" >&2; exit 1; }
  local q; q=$(git -C "$tmp/c" show "$BASELINE:values/queue.yaml")
  grep -q 'maxmemory: 6291456' <<<"$q" && grep -q 'enabled: false' <<<"$q" \
    || { echo "abort: $BASELINE is not the 6 MiB baseline with the producer off" >&2; exit 1; }

  local bundle; bundle="$SECRETS/lab-cluster-history-$(date +%Y%m%d-%H%M%S).bundle"
  git -C "$tmp/c" bundle create -q "$bundle" --all
  echo "history kept in $bundle ($(git -C "$tmp/c" rev-list --count HEAD) commits, main $(git -C "$tmp/c" rev-parse --short HEAD))"

  git -C "$tmp/c" checkout -q --orphan clean "$BASELINE"
  git -C "$tmp/c" rm -rqf --ignore-unmatch incidents
  git -C "$tmp/c" -c user.name="Lab operator" -c user.email=lab@cloudday.test -c commit.gpgsign=false \
    commit -q -m "Cluster configuration"
  admin_git -C "$tmp/c" push -q --force origin clean:main
  git -C "$tmp/c" rev-parse HEAD > "$CLEAN"; keep_clean "$tmp/c"
  echo "main is now $(cut -c1-7 "$CLEAN"): one commit, tree of $BASELINE without incidents/"
  for b in $(api GET "/repos/$REPO/branches" | jq -r '.[].name | select(. != "main")'); do
    api DELETE "/repos/$REPO/branches/$b" >/dev/null; echo "deleted branch $b"
  done
  for t in $(api GET "/repos/$REPO/tags" | jq -r '.[].name'); do
    api DELETE "/repos/$REPO/tags/$t" >/dev/null; echo "deleted tag $t"
  done
  purge_feed
  resync_prep
  scrub
}

purge_feed() { # the repo's activity feed lists every push's commit messages (the recovery
  # included) and earlier runs' PRs, and the agent's token can read it: keep only
  # "create repo". With no PRs left, the PR counter restarts so the next PR is #1.
  # Forgejo writes some events (delete branch) asynchronously: wait, then check until
  # only "create repo" is left.
  local left i
  for i in 1 2 3 4 5; do
  sleep 3
  KUBECONFIG="$SECRETS/admin.kubeconfig" kubectl -n build exec forgejo-db-1 -c postgres -- \
    psql -U postgres -d forgejo -Atq -v ON_ERROR_STOP=1 -c "
      DELETE FROM action WHERE op_type <> 1 AND repo_id = (SELECT id FROM repository
        WHERE lower(owner_name) = 'lab' AND lower_name = 'cluster');
      UPDATE issue_index SET max_index = 0 WHERE group_id = (SELECT id FROM repository
        WHERE lower(owner_name) = 'lab' AND lower_name = 'cluster')
        AND NOT EXISTS (SELECT 1 FROM issue WHERE repo_id = issue_index.group_id);" >/dev/null
  sleep 2
  left=$(curl -sS -f -u "$ADMIN" "$API/repos/$REPO/activities/feeds?limit=50" | jq '[.[] | select(.op_type != "create_repo")] | length')
  (( left == 0 )) && { echo "activity feed cleared (create repo kept); PR counter reset"; return; }
  done
  echo "activity feed: $left event(s) still there after 5 passes" >&2; exit 1
}

keep_clean() { # keep_clean REPO : store the clean commit in $CLEANREPO
  [[ -d "$CLEANREPO" ]] || git init -q --bare "$CLEANREPO"
  git -C "$1" push -q "$CLEANREPO" "$(cat "$CLEAN"):refs/heads/main"
}

resync_prep() { # prep.py pulls --ff-only from its own clone: point it at the new main
  if [[ -d "$SECRETS/lab-cluster/.git" ]]; then
    admin_git -C "$SECRETS/lab-cluster" fetch -q origin
    git -C "$SECRETS/lab-cluster" reset -q --hard origin/main
    echo "prep.py clone reset to $(git -C "$SECRETS/lab-cluster" rev-parse --short HEAD)"
  fi
}

scrub() { # no trail of earlier takes: orphaned commits (fetchable by SHA through the API
  # after a force-push) and Argo CD's deploy history (it lists every synced revision)
  local K="$HOME/oncall/.secrets/admin.kubeconfig" pod
  pod=$(KUBECONFIG=$K kubectl -n build get pod -l app.kubernetes.io/name=forgejo -o name | head -1)
  KUBECONFIG=$K kubectl -n build exec "$pod" -c forgejo -- sh -c \
    'cd /data/git/gitea-repositories/lab/cluster.git && git reflog expire --expire=now --all && git gc -q --prune=now'
  echo "orphaned commits pruned ($(KUBECONFIG=$K kubectl -n build exec "$pod" -c forgejo -- git -C /data/git/gitea-repositories/lab/cluster.git rev-list --all | wc -l | tr -d ' ') reachable)"
  local i
  for i in $(seq 1 30); do  # wait for Argo to run clean main, then drop the history before it
    [[ "$(KUBECONFIG=$K kubectl -n argocd get app queue -o jsonpath='{.status.sync.revisions[1]}')" == "$(cat "$CLEAN")" ]] && break
    KUBECONFIG=$K kubectl -n argocd annotate app queue argocd.argoproj.io/refresh=normal --overwrite >/dev/null; sleep 5
  done
  KUBECONFIG=$K kubectl -n argocd patch app queue --type json -p '[{"op":"replace","path":"/status/history","value":[]}]' >/dev/null
  echo "Argo CD history cleared"
}

reset() {
  [[ -s "$CLEAN" ]] || { echo "no clean-main.sha: run setup first" >&2; exit 1; }
  local n
  # Deleted, not closed: a closed PR is still readable (pulls?state=all).
  for n in $(api GET "/repos/$REPO/issues?state=all&type=pulls&limit=50" | jq -r '.[].number'); do
    api DELETE "/repos/$REPO/issues/$n" >/dev/null; echo "deleted PR #$n"
  done
  for b in $(api GET "/repos/$REPO/branches?limit=50" | jq -r '.[].name | select(. != "main")'); do
    api DELETE "/repos/$REPO/branches/$b" >/dev/null; echo "deleted branch $b"
  done
  if [[ "$(main_sha)" != "$(cat "$CLEAN")" ]]; then
    admin_git -C "$CLEANREPO" push -q --force "http://127.0.0.1:13000/$REPO.git" "$(cat "$CLEAN"):refs/heads/main"
    echo "main reset to $(cut -c1-7 "$CLEAN") (Argo syncs it; prep.py restore if the limit moved)"
  else
    echo "main already at clean ($(cut -c1-7 "$CLEAN"))"
  fi
  purge_feed
  resync_prep
  scrub
  "$HERE/queue-service.sh" reset   # step 7 lasting-fix clip: its PRs and branches go too
}

status() {
  echo "users: $(api GET '/admin/users' | jq -r '[.[].login] | join(", ")')"
  echo "collaborators on $REPO: $(api GET "/repos/$REPO/collaborators" | jq -r '[.[].login] | join(", ")')"
  echo "branches: $(api GET "/repos/$REPO/branches" | jq -r '[.[].name] | join(", ")')"
  echo "open PRs: $(api GET "/repos/$REPO/pulls?state=open" | jq -r '[.[] | "#\(.number) \(.title)"] | join("; ")')"
  echo "main: $(main_sha | cut -c1-7)   clean: $( [[ -s "$CLEAN" ]] && cut -c1-7 "$CLEAN" || echo none)"
}

case "${1:-}" in
  setup) setup ;;
  reset) reset ;;
  status) status ;;
  *) sed -n 2,19p "$0"; exit 1 ;;
esac
