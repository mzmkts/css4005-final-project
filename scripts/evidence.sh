#!/bin/bash
# Collects the command outputs the report asks for (sections 3, 4, 7). Output goes to evidence/<timestamp>.txt
set -uo pipefail
source "$(dirname "$0")/env.sh"
OUT="evidence/$(date +%Y%m%d-%H%M%S).txt"; mkdir -p evidence
{
echo "### kubectl get nodes -L topology.kubernetes.io/zone"; kube get nodes -L topology.kubernetes.io/zone -o wide
echo "### kubectl -n app get pods -o wide";                    kube -n app get pods -o wide
echo "### kubectl -n app get hpa";                             kube -n app get hpa
echo "### kubectl -n app rollout history deployment/course-feedback"; kube -n app rollout history deployment/course-feedback
echo "### ss -tulpn (k3s server)";                             vm "$SERVER" "$ZONE_A" "sudo ss -tulpn"
echo "### systemctl status k3s";                               vm "$SERVER" "$ZONE_A" "sudo systemctl status k3s --no-pager | head -15"
echo "### ss -tulpn (db primary)";                             vm "$DB_PRIMARY" "$ZONE_A" "sudo ss -tulpn"
echo "### systemctl status mysql (primary)";                   vm "$DB_PRIMARY" "$ZONE_A" "sudo systemctl status mysql --no-pager | head -15"
echo "### replication status (replica)";                       vm "$DB_REPLICA" "$ZONE_B" "sudo mysql -e 'SHOW REPLICA STATUS\G' | egrep 'Source_Host|Replica_IO_Running|Replica_SQL_Running|Seconds_Behind_Source|Executed_Gtid_Set'"
echo "### snapshots";   gcloud compute snapshots list --filter="name~$PREFIX OR sourceDisk~$PREFIX" --format="table(name,creationTimestamp,sourceDisk.basename(),status)"
echo "### firewall rules"; gcloud compute firewall-rules list --filter="name~$PREFIX" --format="table(name,direction,priority,sourceRanges.list(),sourceServiceAccounts.list(),targetServiceAccounts.list(),allowed[].map().firewall_rule().list())"
echo "### bucket settings"; gcloud storage buckets describe "gs://$PREFIX-files" --format="yaml(versioning,lifecycle_config,public_access_prevention,uniform_bucket_level_access)"
} 2>&1 | tee "$OUT"
echo "saved to $OUT"
