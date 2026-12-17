#!/bin/bash
# Demo for the video: runs the terminal part in order with captions (no narration needed).
# Usage: export PROJECT_ID=ci-s23069584-6519-lab; bash scripts/demo.sh
source "$(dirname "$0")/env.sh"
F() { grep -v -e WARNING -e NumPy -e tunnel -e "^$" -e "private SSH key" -e "environment: untagged" -e "Updated property"; }
k() { gcloud compute ssh "$SERVER" --zone "$ZONE_A" --tunnel-through-iap --quiet --command "sudo kubectl $*" 2>/dev/null; }
say() { echo; echo "=================================================================="; echo "  $*"; echo "=================================================================="; sleep 2; }

say "1/6  SITE through the load balancer: https://$LB_IP/  (HTTP status of / and /readyz)"
for p in / /healthz /readyz; do printf '%-9s -> HTTP %s\n' "$p" "$(curl -sk -o /dev/null -w '%{http_code}' https://$LB_IP$p)"; done; sleep 4

say "2/6  CLUSTER: k3s nodes in two zones"
k get nodes -L topology.kubernetes.io/zone; sleep 5

say "3/6  APP PODS spread over nodes"
k -n app get pods -o wide; sleep 5

say "4/6  HPA: CPU target 50%, min 2, max 8 pods"
k -n app get hpa; sleep 5

say "5/6  DRILL A: kill one app pod - the site must keep answering (200 every 2 s)"
bash "$(dirname "$0")/drills.sh" pod-kill 2>&1 | F; sleep 3

say "6/6  DRILL B: delete a node VM - the LB keeps serving, the MIG recreates the VM"
bash "$(dirname "$0")/drills.sh" node-kill 2>&1 | F

say "DONE. Next: terraform destroy; the platform is rebuilt from code with terraform apply"
