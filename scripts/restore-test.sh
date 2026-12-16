#!/bin/bash
# Restore test: newest logical backup -> fresh database campus_restore on the primary; row count + duration vs RTO.
set -euo pipefail
source "$(dirname "$0")/env.sh"
# The DB service account may read a backup by name but not list the bucket (IAM condition on prefix), so the
# operator (this shell, with the operator's own identity) finds the newest backup and the DB VM downloads it.
OPS_BUCKET="$PREFIX-ops"
LATEST=$(gcloud storage ls "gs://$OPS_BUCKET/backups/mysql/" | sort | tail -1 | sed "s#gs://$OPS_BUCKET/##")
[ -n "$LATEST" ] || { echo "no backup found"; exit 1; }
vm "$DB_PRIMARY" "$ZONE_A" "LATEST=$LATEST bash -s" <<'REMOTE'
set -euo pipefail
META=http://metadata.google.internal/computeMetadata/v1
B=$(curl -sf -H "Metadata-Flavor: Google" $META/instance/attributes/ops-bucket)
T=$(curl -sf -H "Metadata-Flavor: Google" $META/instance/service-accounts/default/token | jq -r .access_token)
START=$(date +%s)
echo "restoring $LATEST"
ENC=$(printf %s "$LATEST" | jq -sRr @uri)
curl -sf -H "Authorization: Bearer $T" "https://storage.googleapis.com/storage/v1/b/$B/o/$ENC?alt=media" | gunzip \
  | sed 's/`campus`/`campus_restore`/g' | (echo "SET sql_log_bin=0; DROP DATABASE IF EXISTS campus_restore;"; cat) | sudo mysql
echo "rows in campus_restore.items: $(sudo mysql -N -e 'SELECT COUNT(*) FROM campus_restore.items')"
echo "rows in campus.items:         $(sudo mysql -N -e 'SELECT COUNT(*) FROM campus.items')"
sudo mysql -e "SET sql_log_bin=0; DROP DATABASE campus_restore"
echo "RESTORE took $(( $(date +%s) - START )) s (RTO budget 14400 s)"
REMOTE
