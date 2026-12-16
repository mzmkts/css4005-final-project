#!/bin/bash
# Shared settings for the drill scripts. Run them from your laptop / Cloud Shell with gcloud logged in.
export PREFIX="ci-s23069584-6519"
export PROJECT_ID="${PROJECT_ID:?export PROJECT_ID=<your project id>}"
export REGION="${REGION:-us-central1}"
export ZONE_A="${ZONE_A:-us-central1-a}"
export ZONE_B="${ZONE_B:-us-central1-b}"
export SERVER="$PREFIX-k3s-server"
export DB_PRIMARY="$PREFIX-db-primary"
export DB_REPLICA="$PREFIX-db-replica"
export LB_IP="${LB_IP:-$(gcloud compute addresses describe $PREFIX-lb-ip --global --format='value(address)')}"
gcloud config set project "$PROJECT_ID" >/dev/null

# run a command on a VM through IAP (no public SSH anywhere)
vm() { local name="$1" zone="$2"; shift 2; gcloud compute ssh "$name" --zone "$zone" --tunnel-through-iap --quiet --command "$*"; }
kube() { vm "$SERVER" "$ZONE_A" "sudo kubectl $*"; }
now() { date +%s; }
