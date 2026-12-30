#!/usr/bin/env bash
# Fails loudly unless the Lab is healthy and Traffic is flowing.
set -euo pipefail

: "${LAB_IP:?}" "${LAB_UI_USER:?}" "${LAB_UI_PASSWORD:?}"
NS=otel-demo
BASE="http://lab.${LAB_IP}.sslip.io"
# Argo CD deploys the Workloads after `make apps` returns, so allow for a first sync.
DEADLINE=$((SECONDS + 1200))

fail() { echo "SMOKE FAIL: $*" >&2; exit 1; }
ok() { echo "ok  $*"; }

retry() {
  local what=$1; shift
  until "$@" >/dev/null 2>&1; do
    ((SECONDS < DEADLINE)) || fail "$what"
    sleep 10
  done
  ok "$what"
}

GIT="http://git.${LAB_IP}.sslip.io"
ARGOCD="http://argocd.${LAB_IP}.sslip.io"

http_ok() { curl -fsS -o /dev/null -m 10 -u "$LAB_UI_USER:$LAB_UI_PASSWORD" "${2:-$BASE}$1"; }

prom_present() {
  kubectl get --raw "/api/v1/namespaces/$NS/services/prometheus:9090/proxy/api/v1/query?query=$1" \
    | jq -e '.data.result | length > 0'
}

# One list call: `kubectl wait --all` spends its timeout pod by pod and runs out.
pods_ready() {
  kubectl get pods --all-namespaces --field-selector=status.phase!=Succeeded -o json \
    | jq -e '[.items[] | select(any(.status.conditions[]?; .type == "Ready" and .status == "True") | not)] | length == 0'
}

apps_synced() {
  kubectl -n argocd get applications.argoproj.io -o json \
    | jq -e '.items | length > 1 and all(.status.sync.status == "Synced" and .status.health.status == "Healthy")'
}

retry "Argo CD answers through ingress" http_ok /healthz "$ARGOCD"
retry "all Argo CD Applications Synced and Healthy" apps_synced
retry "all pods Ready" pods_ready
retry "Grafana answers through ingress" http_ok /grafana/api/health
curl -sS -o /dev/null -m 10 -w '%{http_code}' "$BASE/grafana/" | grep -q 401 || fail "ingress is not protected by basic auth"
ok "ingress rejects anonymous requests"
retry "Prometheus scraping the queue (queue_accepted_jobs present)" \
  prom_present 'queue_accepted_jobs'

# Build Pipeline: push a one-line Dockerfile, wait for its build, run the image.
# Fixed commit dates keep the SHA stable, so reruns reuse the existing build.
build_succeeded() {
  kubectl -n build get taskrun -l "lab/revision=$1" \
    -o jsonpath='{.items[*].status.conditions[?(@.type=="Succeeded")].status}' | grep -q True
}
retry "Forgejo answers through ingress" http_ok /api/healthz "$GIT"
src=$(mktemp -d)
trap 'rm -rf "$src"' EXIT
printf 'FROM busybox:1.37\nCMD ["echo", "built in the Lab"]\n' > "$src/Dockerfile"
export GIT_AUTHOR_DATE=2026-01-01T00:00:00Z GIT_COMMITTER_DATE=2026-01-01T00:00:00Z
git -C "$src" init -q -b main
git -C "$src" add Dockerfile
git -C "$src" -c user.name=smoke -c user.email=smoke@example.com -c commit.gpgsign=false commit -q -m smoke
sha=$(git -C "$src" rev-parse HEAD)
git -C "$src" push -q --force "http://$LAB_UI_USER:$LAB_UI_PASSWORD@git.${LAB_IP}.sslip.io/$LAB_UI_USER/smoke.git" main \
  || fail "git push to Forgejo"
ok "pushed $LAB_UI_USER/smoke@${sha:0:7} to Forgejo"
retry "Tekton built the image" build_succeeded "$sha"
image_ran() { kubectl -n build logs smoke-image | grep -q "built in the Lab"; }
kubectl -n build delete pod smoke-image --ignore-not-found >/dev/null
kubectl -n build run smoke-image --restart=Never --image="registry.lab/$LAB_UI_USER/smoke:$sha" >/dev/null
retry "pod runs the built image from registry.lab" image_ran
kubectl -n build delete pod smoke-image --wait=false >/dev/null

echo
echo "Lab is up:  $BASE/grafana/   (user: $LAB_UI_USER, password in secrets.env)"
echo "  Git       $GIT/   (Lab Repo: $GIT/lab/cluster)"
echo "  Argo CD   $ARGOCD/"
echo "  Registry  http://registry.${LAB_IP}.sslip.io/"
echo "  Tekton    http://tekton.${LAB_IP}.sslip.io/"
