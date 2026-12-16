# Deploying the platform (GCP)

Everything below is run from your laptop or Cloud Shell with `gcloud` and `terraform` (>= 1.6) installed.
Budget: **$15/month cap**. 24/7 this platform costs roughly **$110/month** (estimate, see the report §13), so it is meant to be
**built, tested, recorded and destroyed within about two days (≈ 8 USD)**. Do step 0 first.

## 0. Money safety (before any resource)
1. Create a GCP project (`ci-s23069584-6519-<random>`), link billing, use your own card.
2. Billing → Budgets & alerts → budget **$15**, alerts at 50/90/100 %. (Terraform also creates one when `billing_account_id` is set.)
3. `gcloud auth login && gcloud auth application-default login && gcloud config set project <PROJECT_ID>`

## 1. Terraform state bucket (the one thing Terraform cannot create for itself)
```bash
export PROJECT_ID=<your project id>
gcloud services enable storage.googleapis.com
gcloud storage buckets create gs://ci-s23069584-6519-tfstate --location=us-central1 \
  --uniform-bucket-level-access --public-access-prevention
gcloud storage buckets update gs://ci-s23069584-6519-tfstate --versioning
```

## 2. Configure and apply
Edit the *environment* part of `terraform/terraform.tfvars` (`project_id`, `alert_email`, `github_repo`, optional `billing_account_id`).
```bash
cd terraform
terraform fmt -recursive
terraform init
terraform plan -out=plan.tfplan
time terraform apply plan.tfplan       # note the time: it is the "destroy -> apply rebuild" number for the report
```
Boot takes about 8–12 more minutes after `apply` (DB bootstrap, k3s install, agents join, LB health checks go green).

## 3. First image and GitHub
```bash
terraform output ci          # -> GitHub repo variables
terraform output lb_ip
```
GitHub → Settings → Secrets and variables → Actions → **Variables**: `GCP_PROJECT_ID`, `GCP_REGION`, `WIF_PROVIDER`, `CI_SERVICE_ACCOUNT`, `K3S_SERVER`, `K3S_ZONE`, `LB_IP`.
```bash
export PROJECT_ID=<id>; ./scripts/deploy-first-image.sh     # pushes tag "bootstrap" so pods can start
curl -k https://$(terraform output -raw lb_ip)/readyz
```
From now on every push to `main` runs the pipeline (lint → test → gitleaks → IaC → build → Trivy → push → deploy → smoke test).

## 4. Evidence for the report
```bash
export PROJECT_ID=<id>
./scripts/evidence.sh                     # nodes by zone, pods, HPA, rollout history, ss -tulpn, snapshots, firewall, bucket
./scripts/db-security-tests.sh            # roles, denied actions, weak password rejected, DB unreachable
k6 run -e LB_IP=<ip> loadtest/spike.js    # spiky load; watch `kubectl get hpa -w` and the dashboard
./scripts/drills.sh pod-kill
./scripts/drills.sh node-kill
./scripts/drills.sh zone-drain && ./scripts/drills.sh zone-restore
./scripts/restore-test.sh                 # needs one backup in the bucket (timer runs every 2 h; or run /usr/local/bin/mysql-backup.sh on the primary)
./scripts/failover-drill.sh               # last: it leaves the replica as primary
```
Rolling update + rollback: push a commit, watch the `deploy` job, then run the `rollback` workflow (or `kubectl rollout undo`).
Alert firing → resolving: `ssh` to an agent via IAP and run `stress --cpu 2 --timeout 400` (or the load test); the CPU alert (> 80 %) fires and resolves.

## 5. Teardown (mandatory)
```bash
cd terraform && time terraform destroy
gcloud compute instances list; gcloud compute disks list; gcloud compute addresses list   # screenshots = teardown proof
```
Then delete the state bucket if you are completely done: `gcloud storage rm -r gs://ci-s23069584-6519-tfstate`.

## Troubleshooting
* Node not joining: `gcloud compute ssh <vm> --tunnel-through-iap` then `sudo tail -n 100 /var/log/ci-startup.log`.
* LB 502 right after apply: health checks need ~3 min; check pods `kubectl -n app get pods` (ImagePullBackOff = first image not pushed yet).
* DB replica stuck "waiting for the primary": the primary needs ~5 min to finish bootstrapping; the replica retries for 40 min.
