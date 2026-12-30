#!/usr/bin/env bash
# Host side of a take: API tunnel, port-forwards, and the agent's kubeconfig.
# Admin credentials stay in ~/oncall/.secrets, which the container never mounts.
set -euo pipefail

LAB="$(cd "$(dirname "$0")/../lab" && pwd)"
SECRETS="$HOME/oncall/.secrets"
mkdir -p "$SECRETS" "$HOME/oncall/.claude"; chmod 700 "$SECRETS"
export KUBECONFIG="$SECRETS/admin.kubeconfig"

# k3s API via SSH: the lab firewall only allows the network it was last opened for.
if ! nc -z 127.0.0.1 16443 2>/dev/null; then
  ssh -F "$LAB/ssh_config" -f -N -o ExitOnForwardFailure=yes -o ServerAliveInterval=15 -L 16443:127.0.0.1:6443 cloudday-lab
fi
sed 's#https://[0-9.]*:6443#https://127.0.0.1:16443#' "$LAB/kubeconfig" > "$KUBECONFIG"
chmod 600 "$KUBECONFIG"

# Forgejo and Postgres through SSH to their Service IPs: kubectl port-forward
# drops after a reset connection, which would cut a take short.
pkill -f "port-forward --address 127.0.0.1" 2>/dev/null || true
if ! nc -z 127.0.0.1 15432 2>/dev/null; then
  forgejo=$(kubectl -n build get svc forgejo-http -o jsonpath='{.spec.clusterIP}')
  pg=$(kubectl -n queue get svc queue-db-rw -o jsonpath='{.spec.clusterIP}')
  ssh -F "$LAB/ssh_config" -f -N -o ExitOnForwardFailure=yes -o ServerAliveInterval=15 \
    -L "13000:$forgejo:3000" -L "15432:$pg:5432" cloudday-lab
fi

# Prometheus (otel-demo) on its own check: the block above is skipped when 15432
# is already open, and a tunnel on 19090 that is already running is left alone.
if ! nc -z 127.0.0.1 19090 2>/dev/null; then
  prom=$(kubectl -n otel-demo get svc prometheus -o jsonpath='{.spec.clusterIP}')
  ssh -F "$LAB/ssh_config" -f -N -o ExitOnForwardFailure=yes -o ServerAliveInterval=15 \
    -L "19090:$prom:9090" cloudday-lab
fi

# Agent kubeconfig: the read-only ServiceAccount, reached through the host tunnel.
if token=$(kubectl -n queue get secret sre-agent-token -o jsonpath='{.data.token}' 2>/dev/null | base64 -d) && [[ -n "$token" ]]; then
  ca=$(kubectl config view --raw -o jsonpath='{.clusters[0].cluster.certificate-authority-data}')
  cat > "$SECRETS/agent.kubeconfig" <<YAML
apiVersion: v1
kind: Config
clusters:
- name: lab
  cluster:
    server: https://host.docker.internal:16443
    tls-server-name: localhost
    certificate-authority-data: $ca
users:
- name: sre-agent
  user:
    token: $token
contexts:
- name: oncall
  context: {cluster: lab, user: sre-agent, namespace: queue}
current-context: oncall
YAML
  chmod 644 "$SECRETS/agent.kubeconfig"
  echo "agent kubeconfig written"
else
  echo "sre-agent token not found: run cluster/apply.sh first" >&2
fi
echo "up: API 127.0.0.1:16443, Forgejo :13000, Postgres :15432, Prometheus :19090"
