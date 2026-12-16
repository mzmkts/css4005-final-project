#!/bin/bash
# Second evidence pass: items the first pass missed (snapshots, MIG, registry, secrets, budget, terraform outputs).
source "$(dirname "$0")/env.sh"
echo "### snapshots (disk backups, RPO 4 h, retention 14 d)"
gcloud compute snapshots list --format='table(name,sourceDisk.basename(),creationTimestamp,storageBytes)' 2>&1 | head -30
echo "### snapshot schedule policy"
gcloud compute resource-policies list --format='table(name,region.basename(),snapshotSchedulePolicy.schedule.hourlySchedule.hoursInCycle,snapshotSchedulePolicy.retentionPolicy.maxRetentionDays)' 2>&1
echo "### disks"
gcloud compute disks list --format='table(name,zone.basename(),sizeGb,type.basename(),resourcePolicies.basename())' 2>&1
echo "### instances (no external IPs)"
gcloud compute instances list --format='table(name,zone.basename(),machineType.basename(),status,networkInterfaces[0].networkIP:label=INTERNAL_IP,networkInterfaces[0].accessConfigs[0].natIP:label=EXTERNAL_IP)' 2>&1
echo "### MIG autoscaler"
gcloud compute instance-groups managed describe "$PREFIX-k3s-agents" --region "$REGION" --format='yaml(name,targetSize,autoHealingPolicies)' 2>&1
gcloud compute region-autoscalers list --format='yaml(name,autoscalingPolicy)' 2>&1 | head -30
echo "### artifact registry"
gcloud artifacts docker images list "$REGION-docker.pkg.dev/$PROJECT_ID/$PREFIX-repo" --format='table(IMAGE,TAGS,CREATE_TIME)' 2>&1 | head
echo "### secrets (names only)"
gcloud secrets list --format='table(name,createTime)' 2>&1
echo "### buckets"
gcloud storage buckets list --format='table(name,location,versioning_enabled,public_access_prevention)' 2>&1
echo "### budget"
gcloud billing budgets list --billing-account "$(gcloud billing projects describe $PROJECT_ID --format='value(billingAccountName.basename())')" --format='table(displayName,amount.specifiedAmount.units,thresholdRules.thresholdPercent)' 2>&1
echo "### monitoring alert policies"
gcloud alpha monitoring policies list --format='table(displayName,enabled)' 2>&1
echo "### terraform output (no secret values)"
(cd "$(dirname "$0")/../terraform" && terraform output 2>&1 | sed 's/\x1b\[[0-9;]*m//g')
echo "### DNS record (after failover)"
gcloud dns record-sets list --zone "$PREFIX-internal" --format='table(name,type,ttl,rrdatas)' 2>&1
