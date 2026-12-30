#!/usr/bin/env bash
# Creates the recorded agent's read-only identities in the lab cluster:
# the sre-agent ServiceAccount (rbac.yaml) and a read-only PostgreSQL role.
# Needs the API tunnel from ../up.sh (127.0.0.1:16443).
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
export KUBECONFIG="${ADMIN_KUBECONFIG:-$HOME/oncall/.secrets/admin.kubeconfig}"
SECRETS="$HOME/oncall/.secrets"
mkdir -p "$SECRETS"; chmod 700 "$SECRETS"

kubectl apply -f "$HERE/rbac.yaml"
# Removed from rbac.yaml: the agent must not read Argo CD Applications.
kubectl -n argocd delete role,rolebinding sre-agent-argocd --ignore-not-found
# Replaced by the cluster-wide read-only roles (2026-11-08).
kubectl -n queue delete role,rolebinding sre-agent-read --ignore-not-found
kubectl -n otel-demo delete role,rolebinding sre-agent-prometheus --ignore-not-found

[[ -s "$SECRETS/pg-password" ]] || (umask 077; openssl rand -hex 24 > "$SECRETS/pg-password")
pw=$(cat "$SECRETS/pg-password")
kubectl -n queue exec -i queue-db-1 -c postgres -- psql -v ON_ERROR_STOP=1 -U postgres -d app <<SQL
DO \$\$ BEGIN
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'sre_agent') THEN
    CREATE ROLE sre_agent LOGIN;
  END IF;
END \$\$;
ALTER ROLE sre_agent WITH LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE PASSWORD '$pw';
ALTER ROLE sre_agent SET default_transaction_read_only = on;
GRANT pg_monitor, pg_read_all_data TO sre_agent;
SQL

echo
echo "Checks (expected: yes yes yes yes no no no no):"
SA=system:serviceaccount:queue:sre-agent
for c in "get pods -n queue" "get pods/log -n queue" "list namespaces" "list applications.argoproj.io -n argocd" "create pods/exec -n queue" \
         "create pods/portforward -n queue" "get secrets -n queue" "patch configmaps -n queue"; do
  printf '  %-36s %s\n' "$c" "$(kubectl auth can-i $c --as=$SA)"
done
