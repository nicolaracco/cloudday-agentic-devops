#!/usr/bin/env bash
# improver.sh setup|status : the improver's Forgejo identity (step 7 split, 2026-11-14).
#   setup   once, idempotent: user improver, READ on lab/cluster and lab/queue-service,
#           token "improver" -> ~/oncall/.secrets/forgejo-improver-token.
#           Read is enough to open a PR with AGit (git push origin HEAD:refs/for/main):
#           it cannot push main or any branch, and cannot merge (probed 2026-11-14).
#   status  the improver's permission on both repos.
# Its PRs are deleted by forgejo-agent.sh reset / queue-service.sh reset like any other.
set -euo pipefail
S="$HOME/oncall/.secrets"; API=http://127.0.0.1:13000/api/v1
set -a; . "$(cd "$(dirname "$0")" && pwd)/../lab/secrets.env"; set +a
ADMIN="$LAB_UI_USER:$LAB_UI_PASSWORD"
api() { local m=$1 p=$2; shift 2
  curl -sS -f -u "$ADMIN" -X "$m" -H 'Content-Type: application/json' "$API$p" ${1:+--data "$1"}; }
setup() {
  if ! api GET /users/improver >/dev/null 2>&1; then
    (umask 077; openssl rand -hex 24 > "$S/forgejo-improver-password")
    api POST /admin/users "$(jq -n --arg p "$(cat "$S/forgejo-improver-password")" \
      '{username:"improver",email:"improver@lab.invalid",password:$p,must_change_password:false}')" >/dev/null
    echo "created user improver"
  fi
  for r in cluster queue-service; do api PUT "/repos/lab/$r/collaborators/improver" '{"permission":"read"}' >/dev/null; done
  if [[ ! -s "$S/forgejo-improver-token" ]]; then
    local t; t=$(curl -sS -f -u "improver:$(cat "$S/forgejo-improver-password")" -X POST -H 'Content-Type: application/json' \
      "$API/users/improver/tokens" --data '{"name":"improver","scopes":["write:repository"]}' | jq -r .sha1)
    [[ -n "$t" && "$t" != null ]] || { echo "token creation failed" >&2; exit 1; }
    (umask 077; printf %s "$t" > "$S/forgejo-improver-token")
  fi
  status
}
status() {
  for r in cluster queue-service; do
    echo "improver on lab/$r: $(api GET "/repos/lab/$r/collaborators/improver/permission" | jq -r .permission)"
  done
}
case "${1:-}" in setup) setup ;; status) status ;; *) sed -n 2,9p "$0"; exit 1 ;; esac
