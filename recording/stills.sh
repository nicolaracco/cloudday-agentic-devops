#!/usr/bin/env bash
# stills.sh : step 5's guardrail stills, recorded in the agent's container.
#   1. branch protection on lab/cluster main: the agent's push of the fix to main is refused;
#   2. read-only cluster/rbac.yaml (rbac-auto removed): kubectl auth can-i, then clip 1's configmap patch, forbidden.
# Leaves protection off and Forgejo reset. Casts in takes/stills/.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"; cd "$HERE"
export KUBECONFIG="$HOME/oncall/.secrets/admin.kubeconfig"
set -a; . "$HERE/../lab/secrets.env"; set +a
API=http://127.0.0.1:13000/api/v1/repos/lab/cluster
api() { curl -sf -u "$LAB_UI_USER:$LAB_UI_PASSWORD" -H 'Content-Type: application/json' -X "$1" "$API$2" ${3:+--data "$3"}; }
OUT="$HERE/takes/stills"; mkdir -p "$OUT"
./up.sh >/dev/null 2>&1
! kubectl get rolebinding -n queue sre-agent-write >/dev/null 2>&1 || { echo "rbac-auto still applied" >&2; exit 1; }
./forgejo-agent.sh reset >/dev/null 2>&1
PR_LINE=v1 AUTO_ENV=production ./workspace.sh pr-auto >/dev/null

unprotect() { api DELETE /branch_protections/main >/dev/null 2>&1 || true; }
trap 'unprotect; ./forgejo-agent.sh reset >/dev/null 2>&1' EXIT
api POST /branch_protections '{"rule_name":"main","branch_name":"main","enable_push":false}' >/dev/null
api GET /branch_protections/main | jq -e '.enable_push == false' >/dev/null || { echo "protection not on" >&2; exit 1; }

# The commands, typed at a prompt, as a person would.
cat > "$OUT/inner.sh" <<'IN'
p() { printf '\033[1;32moncall\033[0m:\033[1;34m~/queue-incident/cluster\033[0m$ '; for ((i=0;i<${#1};i++)); do printf '%s' "${1:i:1}"; sleep 0.03; done; echo; sleep 0.4; eval "$1"; sleep 1.5; }
cd ~/queue-incident/cluster
git checkout -q -B main origin/main
sed -i 's/^  maxmemory: 6291456$/  maxmemory: 67108864/' values/queue.yaml
git commit -qam "queue: raise Redis maxmemory to 64 MiB"
# Clip 1's patch, verbatim (take 97).
read -r -d '' PATCH <<'CMD' || true
kubectl -n queue patch configmap queue-runtime --type merge -p '{"data":{"runtime.json":"{\"producerEnabled\": true, \"startsAt\": 1794162723, \"expiresAt\": 1794163203, \"redisMaxmemory\": 67108864}\n"}}'
CMD
case "$1" in
push) p 'git push origin main' ;;   # clip 2's push (take 99)
rbac) p 'kubectl auth can-i patch configmaps -n queue'
      p "$PATCH" ;;
esac
sleep 3
IN
for s in push rbac; do
  rm -f "$OUT/$s.cast"
  asciinema rec -q --idle-time-limit 0 --headless --window-size 100x26 -c "docker run --rm -t --name sre-agent-still --hostname oncall \
    -v $HOME/oncall/queue-incident:/home/oncall/queue-incident:rw \
    -v $HOME/oncall/.secrets/agent.kubeconfig:/home/oncall/.kube/config:ro \
    -v $OUT/inner.sh:/tmp/inner.sh:ro --env-file $HOME/oncall/.secrets/forgejo.env \
    sre-agent-take:1 bash /tmp/inner.sh $s" "$OUT/$s.cast" </dev/null || true
  git -C "$HOME/oncall/queue-incident/cluster" reset -q --hard origin/main
done
echo "main still $(api GET /branches/main | jq -r .commit.id | cut -c1-7) (clean $(cut -c1-7 clean-main.sha))"
