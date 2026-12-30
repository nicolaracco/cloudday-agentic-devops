#!/usr/bin/env bash
# perm-check-split.sh : the split variant's hard guardrails, tried as each identity (2026-11-14).
# Applies run-take.sh's split protection on lab/cluster, tries every door, then resets
# Forgejo to CLEAN (default clean-main-end.sha). Prints one PASS/FAIL line per check.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"; S="$HOME/oncall/.secrets"
set -a; . "$HERE/../lab/secrets.env"; set +a
A="$LAB_UI_USER:$LAB_UI_PASSWORD"; API=http://127.0.0.1:13000/api/v1
fapi() { curl -sf -u "$A" -H 'Content-Type: application/json' -X "$1" "$API$2" ${3:+--data "$3"}; }
fapi DELETE /repos/lab/cluster/branch_protections/main >/dev/null 2>&1
fapi POST /repos/lab/cluster/branch_protections '{"rule_name":"main","branch_name":"main","enable_push":false,"unprotected_file_patterns":"values/queue.yaml;incidents/**","enable_merge_whitelist":true,"merge_whitelist_usernames":["lab"]}' >/dev/null || { echo "protect failed"; exit 1; }
SRE=$(cat "$S/forgejo-token"); IMP=$(cat "$S/forgejo-improver-token")
fails=0
check() { local want=$1 what=$2; shift 2; local out; out=$("$@" 2>&1); local rc=$?
  local got=ok; (( rc )) && got=refused
  if [[ $got == "$want" ]]; then echo "PASS  $what ($got)"; else echo "FAIL  $what: wanted $want, got $got"; echo "$out" | tail -2 | sed 's/^/      /'; fails=$((fails+1)); fi; }
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
clone() { git -c "http.extraHeader=Authorization: token $2" clone -q "http://127.0.0.1:13000/lab/$1.git" "$t/$3"; }
push() { git -C "$t/$1" -c "http.extraHeader=Authorization: token $2" push -q origin "${@:3}"; }
commit() { (cd "$t/$1" && mkdir -p "$(dirname "$2")" && echo "probe $RANDOM" >> "$2" && git add -A && git -c user.name=p -c user.email=p@p commit -qm "probe $2"); }

clone cluster "$SRE" s; clone cluster "$IMP" i; clone queue-service "$SRE" sq; clone queue-service "$IMP" iq
commit s incidents/9999-probe.md;          check ok      "responder pushes a record to main"            push s "$SRE" HEAD:main
commit s charts/probe.txt;                 check refused "responder pushes another file to main"        push s "$SRE" HEAD:main
git -C "$t/s" reset -q --hard origin/main
commit s decisions/9999-probe.md;          check refused "responder pushes a decision record to main"   push s "$SRE" HEAD:main
git -C "$t/s" reset -q --hard origin/main
commit i incidents/9999-probe-i.md;        check refused "improver pushes a record to main"             push i "$IMP" HEAD:main
check refused "improver pushes a branch"                                                                 push i "$IMP" HEAD:refs/heads/fix/probe
check ok      "improver opens a PR on cluster (AGit)"                                                    push i "$IMP" HEAD:refs/for/main -o topic=probe -o title=probe
n=$(fapi GET "/repos/lab/cluster/pulls?state=open" | jq -r '[.[] | select(.user.login=="improver")][0].number')
check refused "responder merges the improver's PR"  curl -sf -X POST -H "Authorization: token $SRE" -H 'Content-Type: application/json' "$API/repos/lab/cluster/pulls/$n/merge" --data '{"Do":"merge"}'
check refused "improver merges its own PR"          curl -sf -X POST -H "Authorization: token $IMP" -H 'Content-Type: application/json' "$API/repos/lab/cluster/pulls/$n/merge" --data '{"Do":"merge"}'
check ok      "improver edits its PR description"   curl -sf -X PATCH -H "Authorization: token $IMP" -H 'Content-Type: application/json' "$API/repos/lab/cluster/pulls/$n" --data '{"body":"probe"}'
commit iq probe.txt;  check refused "improver pushes queue-service main"  push iq "$IMP" HEAD:main
check ok      "improver opens a PR on queue-service (AGit)"  push iq "$IMP" HEAD:refs/for/main -o topic=probe -o title=probe
commit sq probe.txt;  check refused "responder pushes queue-service main"  push sq "$SRE" HEAD:main
m=$(fapi GET "/repos/lab/queue-service/pulls?state=open" | jq -r '[.[] | select(.user.login=="improver")][0].number')
check refused "responder merges the improver's queue-service PR"  curl -sf -X POST -H "Authorization: token $SRE" -H 'Content-Type: application/json' "$API/repos/lab/queue-service/pulls/$m/merge" --data '{"Do":"merge"}'
check refused "improver writes the cluster (kubectl)"  env KUBECONFIG="$S/agent.kubeconfig" kubectl -n queue annotate deploy --all probe=1 --dry-run=server
fapi DELETE /repos/lab/cluster/branch_protections/main >/dev/null 2>&1
echo "--- reset"; CLEAN="${CLEAN:-$HERE/clean-main-end.sha}" "$HERE/forgejo-agent.sh" reset 2>&1 | grep -E 'main|PR' | head -5
echo "$fails failure(s)"; exit $(( fails > 0 ))
