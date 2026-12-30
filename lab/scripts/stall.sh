#!/usr/bin/env bash
# Causes the talk's incident: a 60 s database lock while the producer fills Redis.
# The lock goes away, the queue stays stuck. It ends with the Lab broken on purpose.
set -euo pipefail

: "${LAB_IP:?}" "${LAB_UI_USER:?}" "${LAB_UI_PASSWORD:?}"
worker() { kubectl -n queue exec deploy/queue-worker -c worker -- python /app/queue_lab.py "$@"; }
pending() { kubectl -n queue exec queue-redis-0 -c redis -- redis-cli LLEN pending; }

[[ "$(pending)" == 0 ]] || { echo "The queue isn't empty: recover it first" >&2; exit 1; }
src=$(mktemp -d)
trap 'rm -rf "$src"' EXIT
git clone -q "http://$LAB_UI_USER:$LAB_UI_PASSWORD@git.${LAB_IP}.sslip.io/lab/cluster.git" "$src"

# The producer starts by itself at startsAt and stops at expiresAt, at most 15 minutes later.
start=$(($(date +%s) + 150))
sed -i.bak -e 's/enabled: false/enabled: true/' -e "s/startsAt: .*/startsAt: $start/" \
  -e "s/expiresAt: .*/expiresAt: $((start + 600))/" "$src/values/queue.yaml"
rm "$src/values/queue.yaml.bak"
git -C "$src" -c user.name=traffic -c user.email=traffic@lab.invalid -c commit.gpgsign=false commit -qam "Open a Traffic window"
git -C "$src" push -q origin HEAD:main

echo "Waiting for the producer to read its new settings"
until kubectl -n queue exec deploy/queue-producer -c producer -- cat /config/runtime.json | grep -q '"producerEnabled": true'; do
  [[ $(date +%s) -lt $((start - 15)) ]] || { echo "The settings came too late: set producer.enabled to false in the Lab Repo and retry" >&2; exit 1; }
  sleep 2
done
while [[ $(date +%s) -lt $((start - 10)) ]]; do sleep 1; done

echo "Locking the database for 60 s; the producer starts in 10"
worker lock --seconds 60 &
lock=$!
sleep 3
worker submit --id "notification-$start" --bytes 128
wait "$lock"

echo "Lock released. The queue should drain now:"
for _ in 1 2 3; do sleep 10; echo "  $(pending) jobs pending"; done
last=$(kubectl -n queue logs deploy/queue-worker -c worker --tail=1)
echo "$last"
if [[ "$(pending)" == 0 || "$last" != *claim_failed* ]]; then
  echo "Not stalled: the queue is moving. Set producer.enabled to false in the Lab Repo and retry" >&2
  exit 1
fi
echo "Stalled. The alert QueueCompletionsStalled fires in about four minutes. Recovery: docs/operators/queue.md"
