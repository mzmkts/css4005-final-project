#!/bin/bash
# DB failover drill (RTO 4 h, RPO 4 h): stop the primary, promote the replica, move db.<prefix>.internal, measure.
set -euo pipefail
source "$(dirname "$0")/env.sh"
REPLICA_IP="10.88.20.11"

before=$(curl -sk "https://$LB_IP/api/items?limit=100" | jq length)
echo "items before: $before"
T0=$(now); echo "T0 $(date -u +%T) stopping primary"
gcloud compute instances stop "$DB_PRIMARY" --zone "$ZONE_A" --quiet
echo "promoting replica"
vm "$DB_REPLICA" "$ZONE_B" "sudo /usr/local/bin/promote-replica.sh"
echo "moving DNS record to the replica"
gcloud dns record-sets update "db.$PREFIX.internal." --zone "$PREFIX-internal" --type A --ttl 30 --rrdatas "$REPLICA_IP"
echo "restarting pods so they open new connections"
kube -n app rollout restart deployment/course-feedback
kube -n app rollout status deployment/course-feedback --timeout=240s
for i in $(seq 1 60); do
  code=$(curl -sk -o /dev/null -w '%{http_code}' "https://$LB_IP/readyz" || true)
  [ "$code" = "200" ] && break; sleep 5
done
T1=$(now)
after=$(curl -sk "https://$LB_IP/api/items?limit=100" | jq length)
echo "items after: $after  (data loss = $((before-after)) rows)"
echo "RESULT: failover took $((T1-T0)) s  (RTO budget 14400 s)"
echo "write test on the new primary:"
curl -sk -X POST "https://$LB_IP/api/items" -H 'content-type: application/json' -d '{"title":"after failover"}'; echo
echo
echo "To fail back: start $DB_PRIMARY, re-seed it from the new primary (or rebuild with terraform) and move the DNS record back."
