#!/usr/bin/env bash
# Saves what lives only on the Lab VM into $BACKUP: Forgejo (database and files:
# repositories, users, tokens, webhooks), the registry's images, and the queue's
# ledger. Also copies secrets.env, whose passwords the saved data expects.
# Everything else is rebuilt from this repository. Contains secrets: keep it private.
set -euo pipefail

: "${BACKUP:?set BACKUP to the target directory}"
HERE="$(cd "$(dirname "$0")" && pwd)"
source "$HERE/pvc-pod.sh"
[[ ! -e "$BACKUP" ]] || { echo "$BACKUP already exists" >&2; exit 1; }
umask 077
mkdir -p "$BACKUP"

kubectl -n build exec forgejo-db-1 -c postgres -- pg_dump -U postgres -Fc forgejo > "$BACKUP/forgejo.dump"
kubectl -n queue exec queue-db-1 -c postgres -- pg_dump -U postgres -Fc app > "$BACKUP/queue-app.dump"

pvc_pod gitea-shared-storage
kubectl -n build exec pvc-pod -- tar -C /pvc -czf - . > "$BACKUP/forgejo-data.tar.gz"
# Images only: zot rebuilds its indexes, and the vulnerability database is a cache.
pvc_pod zot-pvc-zot-0
kubectl -n build exec pvc-pod -- tar -C /pvc -czf - lab > "$BACKUP/registry.tar.gz"
pvc_pod_delete

cp "$HERE/../secrets.env" "$BACKUP/secrets.env"
gzip -t "$BACKUP"/*.tar.gz
(cd "$BACKUP" && shasum -a 256 -- * > SHA256SUMS)
ls -lh "$BACKUP"
