#!/bin/bash
# Kubernetes drills.  usage: drills.sh pod-kill | node-kill | zone-drain | zone-restore
set -euo pipefail
source "$(dirname "$0")/env.sh"
watch_lb() { for i in $(seq 1 "$1"); do printf '%s ' "$(date +%T)"; curl -sk -o /dev/null -w '%{http_code}\n' --max-time 3 "https://$LB_IP/readyz" || echo fail; sleep 2; done; }
case "${1:-}" in
  pod-kill)
    kube -n app get pods -o wide
    POD=$(kube -n app get pods -o name | head -1 | tr -d '\r')
    echo "deleting $POD"; kube -n app delete "$POD" --wait=false
    watch_lb 15; kube -n app get pods -o wide ;;
  node-kill)   # self-healing: terminate an agent VM -> LB keeps serving, MIG creates a replacement, k8s reschedules pods
    VM=$(gcloud compute instances list --filter="name~$PREFIX-k3s-agent" --format='value(name)' | head -1)
    ZONE=$(gcloud compute instances list --filter="name=$VM" --format='value(zone.basename())')
    echo "deleting $VM ($ZONE)"; gcloud compute instances delete "$VM" --zone "$ZONE" --quiet &
    watch_lb 40; kube get nodes -L topology.kubernetes.io/zone; kube -n app get pods -o wide
    gcloud compute instance-groups managed list-instances "$PREFIX-k3s-agents" --region "$REGION" ;;
  zone-drain)  # take zone B out: cordon + drain all its nodes, pods must land in zone A while the site keeps answering
    NODES=$(kube get nodes -l topology.kubernetes.io/zone=$ZONE_B -o name | tr '\n' ' ')
    echo "draining: $NODES"
    for n in $NODES; do kube cordon "$n"; done
    for n in $NODES; do kube drain "$n" --ignore-daemonsets --delete-emptydir-data --force --timeout=120s || true; done
    watch_lb 25; kube -n app get pods -o wide ;;
  zone-restore)
    for n in $(kube get nodes -l topology.kubernetes.io/zone=$ZONE_B -o name); do kube uncordon "$n"; done
    kube -n app rollout restart deployment/course-feedback; kube -n app get pods -o wide ;;
  *) echo "usage: $0 pod-kill|node-kill|zone-drain|zone-restore"; exit 1 ;;
esac
