#!/usr/bin/env bash
# Pushes gitops/ to the Lab Repo in Forgejo, adding apps/lab.yaml with the Lab's
# domain. Skips if the Lab Repo already exists, so the agent's commits survive
# `make up`; FORCE=1 (`make reseed`) overwrites its history with gitops/.
set -euo pipefail

: "${LAB_IP:?}" "${LAB_UI_USER:?}" "${LAB_UI_PASSWORD:?}"
DOMAIN="${LAB_IP}.sslip.io"
REPO="http://$LAB_UI_USER:$LAB_UI_PASSWORD@git.$DOMAIN/lab/cluster.git"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"

if [[ "${FORCE:-}" != 1 ]] && git ls-remote -q "$REPO" main >/dev/null 2>&1; then
  echo "Lab Repo lab/cluster already exists, leaving it as is (make reseed to overwrite)"
  exit 0
fi

src=$(mktemp -d)
trap 'rm -rf "$src"' EXIT
cp -R "$ROOT/gitops/." "$src"
cat > "$src/apps/lab.yaml" <<YAML
# Written by scripts/seed.sh: the Lab's public domain.
domain: $DOMAIN
YAML
# The queue runs the image built from this Lab's own lab/queue (build-queue.sh).
queue=$(git ls-remote "${REPO%cluster.git}queue.git" main | cut -f1)
[[ -n "$queue" ]] || { echo "lab/queue is missing: run make queue first" >&2; exit 1; }
sed -i.bak "s#^image: .*#image: registry.lab/lab/queue:$queue#" "$src/values/queue.yaml"
rm "$src/values/queue.yaml.bak"
git -C "$src" init -q -b main
git -C "$src" add -A
git -C "$src" -c user.name=seed -c user.email=seed@lab.invalid -c commit.gpgsign=false \
  commit -q -m "Seed the Lab Repo from $(git -C "$ROOT" rev-parse --short HEAD)"
git -C "$src" push -q --force "$REPO" main
echo "Seeded lab/cluster at http://git.$DOMAIN/lab/cluster"
