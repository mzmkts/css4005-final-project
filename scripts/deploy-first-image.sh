#!/bin/bash
# FIRST image: the cluster boots with tag "bootstrap". Push the app once so the pods can start.
# After this, GitHub Actions does it (tag = git SHA). Requires docker + gcloud on your machine.
set -euo pipefail
source "$(dirname "$0")/env.sh"
REG="$REGION-docker.pkg.dev/$PROJECT_ID/$PREFIX-repo"
gcloud auth configure-docker "$REGION-docker.pkg.dev" --quiet
docker build -t "$REG/course-feedback:bootstrap" .
docker push "$REG/course-feedback:bootstrap"
kube -n app rollout restart deployment/course-feedback
kube -n app rollout status deployment/course-feedback --timeout=300s
