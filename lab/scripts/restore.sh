#!/usr/bin/env bash
# Loads a scripts/backup.sh directory into a fresh Core, replacing Forgejo's and the
# registry's contents. Runs between `make core` and `make seed` (see `make up-restored`):
# the queue's image must be in the registry before Argo CD deploys it.
set -euo pipefail

: "${BACKUP:?set BACKUP to a directory made by make backup}"
: "${LAB_IP:?}" "${LAB_UI_USER:?}" "${LAB_UI_PASSWORD:?}"
source "$(cd "$(dirname "$0")" && pwd)/pvc-pod.sh"
DOMAIN="${LAB_IP}.sslip.io"
GIT="http://git.$DOMAIN"
(cd "$BACKUP" && shasum -a 256 -c --quiet SHA256SUMS)

kubectl -n build scale deployment/forgejo statefulset/zot --replicas=0 >/dev/null
kubectl -n build wait --for=delete pod -l 'app.kubernetes.io/name in (forgejo, zot)' --timeout=180s

kubectl -n build exec -i forgejo-db-1 -c postgres -- pg_restore -U postgres -d forgejo \
  --clean --if-exists --no-owner --role=forgejo --single-transaction --exit-on-error < "$BACKUP/forgejo.dump"
pvc_pod gitea-shared-storage
kubectl -n build exec -i pvc-pod -- sh -c 'find /pvc -mindepth 1 -delete; tar -C /pvc -xzf -' < "$BACKUP/forgejo-data.tar.gz"
pvc_pod zot-pvc-zot-0
kubectl -n build exec -i pvc-pod -- sh -c 'find /pvc -mindepth 1 -delete; tar -C /pvc -xzf -' < "$BACKUP/registry.tar.gz"
pvc_pod_delete

kubectl -n build scale deployment/forgejo statefulset/zot --replicas=1 >/dev/null
kubectl -n build rollout status deployment/forgejo --timeout=300s
kubectl -n build rollout status statefulset/zot --timeout=300s
until curl -fsS -o /dev/null -m 10 "$GIT/api/healthz"; do sleep 3; done

# The smoke check waits for a build of lab/smoke, which only a new push starts.
curl -sS -o /dev/null -u "$LAB_UI_USER:$LAB_UI_PASSWORD" -X DELETE "$GIT/api/v1/repos/lab/smoke"

# The Lab Repo names the Lab's domain: follow the server if its address changed.
src=$(mktemp -d)
trap 'rm -rf "$src"' EXIT
git clone -q "http://$LAB_UI_USER:$LAB_UI_PASSWORD@git.$DOMAIN/lab/cluster.git" "$src"
if ! grep -qx "domain: $DOMAIN" "$src/apps/lab.yaml"; then
  sed -i.bak "s/^domain: .*/domain: $DOMAIN/" "$src/apps/lab.yaml"
  git -C "$src" -c user.name=seed -c user.email=seed@lab.invalid -c commit.gpgsign=false \
    commit -q -m "Set the Lab's domain" apps/lab.yaml
  git -C "$src" push -q origin main
  echo "Lab Repo now points at $DOMAIN"
fi
echo "Restored $BACKUP"
