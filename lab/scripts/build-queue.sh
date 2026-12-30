#!/usr/bin/env bash
# Pushes workloads/queue to lab/queue in Forgejo, waits for the Build Pipeline, and
# prints the image. Skips if the repository already exists. Fixed commit dates keep the
# SHA, so the image tag, the same on every Lab built from the same source.
set -euo pipefail

: "${LAB_IP:?}" "${LAB_UI_USER:?}" "${LAB_UI_PASSWORD:?}"
REPO="http://$LAB_UI_USER:$LAB_UI_PASSWORD@git.${LAB_IP}.sslip.io/lab/queue.git"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"

until curl -fsS -o /dev/null -m 10 "http://git.${LAB_IP}.sslip.io/api/healthz"; do sleep 3; done
if git ls-remote -q "$REPO" main 2>/dev/null | grep -q .; then
  echo "lab/queue already exists, leaving it as is"
  exit 0
fi

src=$(mktemp -d)
trap 'rm -rf "$src"' EXIT
cp -R "$ROOT/workloads/queue/." "$src"
rm -rf "$src/__pycache__"
export GIT_AUTHOR_DATE=2026-01-01T00:00:00Z GIT_COMMITTER_DATE=2026-01-01T00:00:00Z
git -C "$src" init -q -b main
git -C "$src" add -A
git -C "$src" -c user.name=seed -c user.email=seed@lab.invalid -c commit.gpgsign=false commit -q -m "Queue service"
sha=$(git -C "$src" rev-parse HEAD)
git -C "$src" push -q "$REPO" main

echo "Building registry.lab/lab/queue:$sha"
for _ in $(seq 1 120); do
  status=$(kubectl -n build get taskrun -l "lab/revision=$sha" \
    -o jsonpath='{.items[0].status.conditions[?(@.type=="Succeeded")].status}' 2>/dev/null || true)
  case "$status" in
    True) echo "Built"; exit 0 ;;
    False) echo "Build failed: kubectl -n build logs -l lab/revision=$sha --all-containers" >&2; exit 1 ;;
  esac
  sleep 5
done
echo "Build still running after 10 minutes" >&2
exit 1
