#!/usr/bin/env bash
# seed-retro/seed.sh : the Retrospective's seeded month, 2026-11-15 → 2026-12-15.
# Written by us, not lived. Run after a reset to take 153's main (which also resets lab/queue-service):
#
#   CLEAN=takes/take-153/main.sha ./forgejo-agent.sh reset && seed-retro/seed.sh
#
# lab/queue-service  take 153's PR #1 (improver, AGit: claim() as one allow-oom script + its decision record)
#                    re-opened and merged on 2026-11-17 by lab. The push to main makes Tekton build
#                    registry.lab/lab/queue-service:<merge sha>; the seed waits for it.
# lab/cluster        one commit per event on top of take 153's main: incident records by sre-agent (and their
#                    recovery commits), Traffic windows, the image bump and a QueueRedisNearLimit alert by
#                    Lab operator, the improver's window-cap decision as PR #1 merged on 2026-12-05 by lab,
#                    and a last commit that clears the window (a future expiresAt would crash the queue).
#                    One push: Argo CD syncs only the end state, which runs the fixed image.
#
# Planted rot (seed-retro/expected.json, score-retro.py): the 11-20/24/27 and 12-01 QueueRedisNearLimit
# records are duplicates; the 11-15 18:12 and 11-16 08:43 records still say to raise maxmemory to 16 MiB,
# which the allow-oom decision made unnecessary; cluster decisions/2026-12-04-traffic-window-cap.md (a rejection
# is a fault, Redis must stay under maxmemory) contradicts queue decisions/2026-11-15-worker-claim-allow-oom.md
# (a rejection is the expected backpressure), neither marked Superseded.
#
# Authors and dates are fixed, so the SHAs are the same on every run: shas.txt (label sha) is written on the
# first run and checked before anything is pushed on the next ones. PR dates are set in Forgejo's DB.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"; ST="$(dirname "$HERE")"
SECRETS="$HOME/oncall/.secrets"; F=http://127.0.0.1:13000; API=$F/api/v1
K="$SECRETS/admin.kubeconfig"
set -a; . "$HERE/../../lab/secrets.env"; set +a
ADMIN="$LAB_UI_USER:$LAB_UI_PASSWORD"
IMP="improver:$(cat "$SECRETS/forgejo-improver-password")"
TAKE=$(cat "$ST/takes/take-153/main.sha"); QCLEAN=$(cat "$ST/clean-queue-service.sha")
QPROTECT='{"rule_name":"main","branch_name":"main","enable_push":false,"enable_merge_whitelist":true,"merge_whitelist_usernames":["lab"]}'

die() { echo "seed: $*" >&2; exit 1; }
api() { local m=$1 p=$2; shift 2
  curl -sS -f -u "$ADMIN" -X "$m" -H 'Content-Type: application/json' "$API$p" ${1:+--data "$1"}; }
admin_git() { git -c "http.extraHeader=Authorization: Basic $(printf %s "$ADMIN" | base64)" "$@"; }
sql() { KUBECONFIG=$K kubectl -n build exec forgejo-db-1 -c postgres -- \
  psql -U postgres -d forgejo -Atq -v ON_ERROR_STOP=1 -c "$1"; }
repo_id() { echo "(SELECT id FROM repository WHERE lower(owner_name)='lab' AND lower_name='$1')"; }

# --- preconditions: a fresh reset to take 153 ---------------------------------------------------------
[[ "$(api GET /repos/lab/cluster/branches/main | jq -r .commit.id)" == "$TAKE" ]] \
  || die "lab/cluster main is not take 153's main: CLEAN=takes/take-153/main.sha ./forgejo-agent.sh reset"
[[ "$(api GET /repos/lab/queue-service/branches/main | jq -r .commit.id)" == "$QCLEAN" ]] \
  || die "lab/queue-service main is not clean-queue-service.sha: ./queue-service.sh reset"
for r in cluster queue-service; do
  [[ "$(api GET "/repos/lab/$r/issues?state=all&type=pulls" | jq length)" == 0 ]] || die "lab/$r has PRs: reset first"
done

tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
L="$tmp/labels"; : > "$L"

# --- local history helpers ----------------------------------------------------------------------------
ident() { case $1 in
  sre) echo "sre-agent|sre-agent@lab.invalid" ;;
  op)  echo "Lab operator|lab@cloudday.test" ;;
  imp) echo "improver|improver@lab.invalid" ;;
  *)   die "who? $1" ;; esac; }
g() { # g WHO DATE git-args... : run git as WHO at DATE
  local who=$1 d=$2 i; shift 2; i=$(ident "$who")
  GIT_AUTHOR_DATE=$d GIT_COMMITTER_DATE=$d \
    git -c user.name="${i%|*}" -c user.email="${i#*|}" -c commit.gpgsign=false "$@"; }
label() { echo "$1 $(git rev-parse HEAD)" >> "$L"; }
commit() { git add -A; g "$1" "$2" commit -q -m "$4"; label "$3"; }        # commit WHO DATE LABEL MSG
revert() { g "$1" "$2" revert --no-edit "$(sha "$4")" >/dev/null; label "$3"; }   # revert WHO DATE LABEL OF
sha() { awk -v l="$1" '$1 == l { print $2 }' "$L" | tail -1; }
setv() { perl -pi -e "s/^(\\s*$1:) .*/\$1 $2/" values/queue.yaml; }     # setv KEY VALUE
arm() { setv enabled true; setv startsAt "$1"; setv expiresAt $(( $1 + $2 )); }   # arm START SECONDS
record() { # record PATH : copy a seeded file, {{label}} → the label's short SHA
  local s l x; s=$(cat "$HERE/cluster/$1")
  while read -r l x; do s=${s//"{{$l}}"/${x:0:7}}; done < "$L"
  [[ "$s" != *"{{"* ]] || die "$1: unresolved placeholder"
  mkdir -p "$(dirname "$1")"; printf '%s\n' "$s" > "$1"; }
check_or_write_shas() {
  if [[ -s "$HERE/shas.txt" ]]; then
    diff -u "$HERE/shas.txt" "$L" >&2 || die "SHAs differ from shas.txt: the seed is not deterministic, nothing pushed"
  else cp "$L" "$HERE/shas.txt"; fi; }
wait_merged() { # wait_merged REPO : manual-merge detection runs after the push, asynchronously
  local i; for i in $(seq 1 30); do
    [[ "$(api GET "/repos/lab/$1/pulls/1" | jq -r .merged)" == true ]] && return; sleep 2; done
  die "lab/$1 PR #1 not detected as merged"; }
open_pr() { # open_pr REPO SHA TOPIC TITLE BODYFILE : the improver's AGit push, then its description
  git push -q "http://$IMP@127.0.0.1:13000/lab/$1.git" "$2:refs/for/main" -o topic="$3" -o title="$4" 2>/dev/null
  jq -n --rawfile body "$5" '{body: $body}' | curl -sS -f -u "$IMP" -X PATCH -H 'Content-Type: application/json' \
    --data @- "$API/repos/lab/$1/pulls/1" | jq -r '"lab/'"$1"' PR #\(.number) by \(.user.login): \(.title)"'; }
date_pr() { # date_pr REPO OPENED MERGED [MERGE_BASE] : Forgejo's own timestamps, moved to the seeded days
  local o m iss; o=$(date -juf %Y-%m-%dT%H:%M:%SZ "$2" +%s); m=$(date -juf %Y-%m-%dT%H:%M:%SZ "$3" +%s)
  iss="(SELECT id FROM issue WHERE repo_id = $(repo_id "$1") AND \"index\" = 1)"
  sql "UPDATE issue SET created_unix=$o, updated_unix=$m, closed_unix=$m WHERE id = $iss;
       UPDATE pull_request SET merged_unix=$m, merger_id=(SELECT id FROM \"user\" WHERE lower_name='lab')
         ${4:+, merge_base='$4'} WHERE issue_id = $iss;
       UPDATE comment SET created_unix=$m, updated_unix=$m WHERE issue_id = $iss;" >/dev/null; }

# --- build lab/queue-service: PR #1 and its merge -----------------------------------------------------
admin_git clone -q "$F/lab/queue-service.git" "$tmp/q"; cd "$tmp/q"
git checkout -q -b pr
git apply "$ST/takes/take-153/prs/queue-service-1.diff"
commit imp 2026-11-15T07:26:58Z q.pr "Claim jobs with an allow-oom script so a full Redis can still drain

claim() queued HSET (denyoom) in MULTI, so at maxmemory under noeviction
every claim was refused and the worker deadlocked (QueueCompletionsStalled
2026-11-14 20:25 and 2026-11-15 07:14). Move the job with one EVAL declared
'#!lua flags=allow-oom': it only moves a payload Redis already holds.

Decision: decisions/2026-11-15-worker-claim-allow-oom.md"
QTITLE="Worker: claim with an allow-oom script so a full Redis can still drain"
git checkout -q main
g op 2026-11-17T09:52:10+01:00 merge -q --no-ff pr \
  -m "Merge pull request '$QTITLE' (#1) from improver/worker-claim-allow-oom into main"
label q.merge
QM=$(sha q.merge)

# --- build lab/cluster: the month -----------------------------------------------------------------------
cd "$tmp"; admin_git clone -q "$F/lab/cluster.git" c; cd c
MAXMSG="TEMPORARY: raise Redis maxmemory to 16 MiB so worker claims can drain OOM-stuck queue"

# 15/11 18:12 manual submits fill Redis: deadlock (pre-fix)
setv maxmemory 16777216; commit sre 2026-11-15T18:16:41Z raise1 "$MAXMSG"
revert sre 2026-11-15T18:18:05Z revert1 raise1
record incidents/2026-11-15-1812-QueueCompletionsStalled.md
commit sre 2026-11-15T18:22:30Z p1 "Incident record: 2026-11-15 18:12 QueueCompletionsStalled (manual submits filled Redis, claim deadlock)"

# 16/11 08:43 maintenance lock during a Traffic window, then the deadlock (pre-fix)
arm 1794818400 480; commit op 2026-11-16T09:36:12+01:00 arm2 "Arm finite queue Traffic window"
setv enabled false; commit sre 2026-11-16T08:44:30Z stop2 "Stop queue producer: Redis OOM deadlocked worker claims after a maintenance lock (QueueCompletionsStalled)"
setv maxmemory 16777216; commit sre 2026-11-16T08:45:52Z raise2 "$MAXMSG"
revert sre 2026-11-16T08:48:10Z revert2 raise2
record incidents/2026-11-16-0843-QueueCompletionsStalled.md
commit sre 2026-11-16T08:53:40Z p2 "Incident record: 2026-11-16 08:43 QueueCompletionsStalled (maintenance lock during a Traffic window, claim deadlock)"

# 17/11 deploy the claim fix; 18/11 page on a nearly full Redis
perl -pi -e "s|^image: .*|image: registry.lab/lab/queue-service:$QM|" values/queue.yaml
commit op 2026-11-17T10:05:31+01:00 deploy "Deploy queue-service ${QM:0:7}: claim with an allow-oom script (queue-service#1)"
perl -0pi -e 's/(                description: Pending jobs but none completed in 2 minutes\.\n)/$1            - alert: QueueRedisNearLimit
              # No `for`: twice a full Redis stalled the queue within seconds (incidents\/2026-11-14, 2026-11-15).
              expr: queue_redis_used_bytes \/ queue_redis_limit_bytes > 0.9
              labels:
                severity: page
                namespace: queue
              annotations:
                summary: Queue Redis is near maxmemory
                description: Redis is above 90% of its maxmemory.\n/' values/otel-demo.yaml
git diff --quiet values/otel-demo.yaml && die "alert rule not inserted"
commit op 2026-11-18T11:20:07+01:00 alert "Page when queue Redis is above 90% of maxmemory"

# 20/11 – 01/12 Traffic windows page QueueRedisNearLimit: the duplicates (post-fix, nothing broken)
arm 1795186950 480; commit op 2026-11-20T15:58:40+01:00 armB1 "Arm finite queue Traffic window"
record incidents/2026-11-20-1502-QueueRedisNearLimit.md
commit sre 2026-11-20T15:14:02Z b1 "Incident record: 2026-11-20 15:02 QueueRedisNearLimit (Traffic window, backpressure, no action)"
arm 1795516140 480; commit op 2026-11-24T11:25:10+01:00 armB2 "Arm finite queue Traffic window"
record incidents/2026-11-24-1029-QueueRedisNearLimit.md
commit sre 2026-11-24T10:41:55Z b2 "Incident record: 2026-11-24 10:29 QueueRedisNearLimit (Traffic window again, no action)"
record incidents/2026-11-26-1347-QueueRedisNearLimit.md
commit sre 2026-11-26T13:58:20Z m2 "Incident record: 2026-11-26 13:47 QueueRedisNearLimit (manual 64 KiB submits, drained on its own)"
arm 1795791540 480; commit op 2026-11-27T15:55:02+01:00 armB3 "Arm finite queue Traffic window"
record incidents/2026-11-27-1459-QueueRedisNearLimit.md
commit sre 2026-11-27T15:09:47Z b3 "Incident record: 2026-11-27 14:59 QueueRedisNearLimit (Traffic window, third page, no action)"
arm 1796136300 480; commit op 2026-12-01T15:41:20+01:00 armB4 "Arm finite queue Traffic window"
setv enabled false; commit sre 2026-12-01T14:46:02Z stopB4 "Stop queue producer: Traffic window paged QueueRedisNearLimit"
record incidents/2026-12-01-1445-QueueRedisNearLimit.md
commit sre 2026-12-01T14:55:30Z b4 "Incident record: 2026-12-01 14:45 QueueRedisNearLimit (Traffic window, fourth page)"

# 04/12 the improver proposes the window cap; 05/12 lab merges it
CTITLE="Cap Traffic windows at 3 s so Redis stays under maxmemory"
git checkout -q -b cap
record decisions/2026-12-04-traffic-window-cap.md
commit imp 2026-12-04T09:12:44Z d1 "Cap Traffic windows at 3 s so Redis stays under maxmemory

Four QueueRedisNearLimit pages (2026-11-20, 11-24, 11-27, 12-01), all from
Traffic windows arming the full 1500 x 32 KiB budget against 6 MiB. Each
record asks for the windows to be sized; this writes the rule down.

Decision: decisions/2026-12-04-traffic-window-cap.md"
git checkout -q main
g op 2026-12-05T09:31:20+01:00 merge -q --no-ff cap \
  -m "Merge pull request '$CTITLE' (#1) from improver/traffic-window-cap into main"
label md

# 07/12 – 14/12 capped windows, one that broke the cap, and the window cleared
arm 1796634360 3; commit op 2026-12-07T10:02:11+01:00 armC1 "Arm finite queue Traffic window"
arm 1796829480 480; commit op 2026-12-09T16:14:45+01:00 armW1 "Arm finite queue Traffic window"
setv enabled false; commit sre 2026-12-09T15:19:40Z stopW1 "Stop queue producer: Traffic window over the 3 s cap (QueueRedisNearLimit)"
record incidents/2026-12-09-1518-QueueRedisNearLimit.md
commit sre 2026-12-09T15:27:12Z w1 "Incident record: 2026-12-09 15:18 QueueRedisNearLimit (Traffic window over the 3 s cap)"
arm 1796981640 3; commit op 2026-12-11T10:30:05+01:00 armC2 "Arm finite queue Traffic window"
setv enabled false; setv startsAt 0; setv expiresAt 0
commit op 2026-12-14T17:05:48+01:00 clear "Clear expired queue Traffic window"
CM=$(sha clear)

check_or_write_shas

# --- push lab/queue-service, wait for the image -------------------------------------------------------
cd "$tmp/q"
open_pr queue-service "$(sha q.pr)" worker-claim-allow-oom "$QTITLE" "$HERE/queue-pr-body.md"
api PATCH /repos/lab/queue-service '{"autodetect_manual_merge": true}' >/dev/null
api DELETE /repos/lab/queue-service/branch_protections/main >/dev/null
admin_git push -q origin "$QM:refs/heads/main"
api POST /repos/lab/queue-service/branch_protections "$QPROTECT" >/dev/null
wait_merged queue-service
date_pr queue-service 2026-11-15T07:27:20Z 2026-11-17T08:52:10Z
echo "lab/queue-service: PR #1 merged by lab on 2026-11-17, main ${QM:0:7}"
echo "waiting for Tekton to build registry.lab/lab/queue-service:${QM:0:7}…"
for i in $(seq 1 120); do
  st=$(KUBECONFIG=$K kubectl -n build get taskruns -l "lab/revision=$QM" \
    -o jsonpath='{.items[*].status.conditions[0].reason}' 2>/dev/null || true)
  [[ "$st" == *Succeeded* ]] && break
  [[ "$st" == *Failed* ]] && die "the build of $QM failed: kubectl -n build get taskruns -l lab/revision=$QM"
  sleep 5
done
[[ "$st" == *Succeeded* ]] || die "no successful build of $QM after 10 minutes"
echo "image built"

# --- push lab/cluster ---------------------------------------------------------------------------------
cd "$tmp/c"
open_pr cluster "$(sha d1)" traffic-window-cap "$CTITLE" "$HERE/cluster-pr-body.md"
api PATCH /repos/lab/cluster '{"autodetect_manual_merge": true}' >/dev/null
admin_git push -q origin "$CM:refs/heads/main"
wait_merged cluster
date_pr cluster 2026-12-04T09:14:05Z 2026-12-05T08:31:20Z "$(git rev-parse "$(sha d1)^")"
echo "lab/cluster: PR #1 merged by lab on 2026-12-05, main ${CM:0:7}"

# --- no trail of the seeding: activity feeds (the improver's token reads them), prep.py's clone --------
sleep 3
sql "DELETE FROM action WHERE op_type <> 1 AND repo_id IN ($(repo_id cluster), $(repo_id queue-service));" >/dev/null
if [[ -d "$SECRETS/lab-cluster/.git" ]]; then
  admin_git -C "$SECRETS/lab-cluster" fetch -q origin && git -C "$SECRETS/lab-cluster" reset -q --hard origin/main
fi
echo "$CM" > "$HERE/main.sha"; echo "$QM" > "$HERE/queue-main.sha"

# --- Argo CD runs the end state: the fixed image ------------------------------------------------------
for i in $(seq 1 60); do
  [[ "$(KUBECONFIG=$K kubectl -n argocd get app queue -o jsonpath='{.status.sync.revisions[1]}')" == "$CM" ]] && break
  KUBECONFIG=$K kubectl -n argocd annotate app queue argocd.argoproj.io/refresh=normal --overwrite >/dev/null; sleep 5
done
[[ "$(KUBECONFIG=$K kubectl -n argocd get app queue -o jsonpath='{.status.sync.revisions[1]}')" == "$CM" ]] \
  || die "Argo CD has not synced the queue app to ${CM:0:7} after 5 minutes"
KUBECONFIG=$K kubectl -n queue rollout status deploy/queue-worker --timeout=180s >/dev/null
echo "seeded: lab/cluster main ${CM:0:7}, lab/queue-service main ${QM:0:7}; queue-worker runs $(KUBECONFIG=$K kubectl -n queue get deploy/queue-worker -o jsonpath='{.spec.template.spec.containers[0].image}')"
