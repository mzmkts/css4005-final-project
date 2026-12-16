# course-feedback platform: production-grade cloud on GCP

> CSS4005 Cloud Infrastructure Construction, final project (Narxoz University).
> Student: Akhmetzhanov Kalzhan (s23069584). Resource prefix: `ci-s23069584-6519`.
> The FastAPI app (`app/`) stores **course feedback** items. The graded part is the platform around it.

Everything is code: Terraform (7 modules), Kubernetes manifests, GitHub Actions, startup scripts, dashboards and alerts.
Destroy and rebuild takes one `terraform apply`.

## Architecture

```mermaid
flowchart TB
  user([Internet]) -->|80 redirect, 443 self-signed TLS| lb["Global HTTPS Load Balancer<br/>health check GET /readyz"]
  subgraph vpc["VPC ci-s23069584-6519-vpc  10.88.0.0/16  (region us-central1)"]
    direction TB
    subgraph app["app subnet 10.88.10.0/24 (private)"]
      subgraph za["zone us-central1-a"]
        srv["k3s server<br/>10.88.10.10"]
        a1["k3s agent (MIG)"]
      end
      subgraph zb["zone us-central1-b"]
        a2["k3s agent (MIG)"]
      end
      pods["Traefik :30080 -> Ingress -> Service -> course-feedback pods<br/>(HPA 50% CPU, zone spread)"]
    end
    subgraph db["db subnet 10.88.20.0/24 (private)"]
      p["MySQL primary<br/>zone a  10.88.20.10<br/>data disk + snapshots/4 h"]
      r["MySQL replica<br/>zone b  10.88.20.11<br/>read-only, GTID async"]
    end
    nat["Cloud NAT (one, ADR-001)"]
    dns["Private DNS<br/>db.ci-s23069584-6519.internal"]
  end
  lb -->|NodePort 30080| a1 & a2
  a1 & a2 & srv --- pods
  pods -->|3306 app_rw| dns --> p
  p -->|binlog / GTID| r
  pods --> gcs[("GCS files bucket<br/>versioned, BPA, signed URLs")]
  p & r -->|dumps every 2 h| ops[("GCS ops bucket<br/>backups 14 d, manifests")]
  sm["Secret Manager<br/>db / app / k3s secrets"] -.boot-time fetch.-> a1 & a2 & srv & p & r
  ar["Artifact Registry<br/>immutable SHA tags, scan on push"] -.image pull.-> pods
  gh["GitHub Actions<br/>OIDC / WIF, no keys"] -->|push image| ar
  gh -->|IAP tunnel + kubectl| srv
  mon["Cloud Monitoring + Logging<br/>5 alerts, dashboard, budget $15"]
  vpc -.-> mon
```

Details: [docs/ADR.md](docs/ADR.md) (8 decision records), [docs/DEPLOY.md](docs/DEPLOY.md) (step by step), [REPORT.md](REPORT.md).

## Personal variant

| Field | Value | Where it is applied |
|---|---|---|
| theme / APP_NAME | Course feedback / `course-feedback` | `terraform.tfvars`, `k8s/10-configmap.yaml` |
| resource_prefix | `ci-s23069584-6519` | every resource name + label `project` |
| vpc_cidr | `10.88.0.0/16` | `modules/network` (3 subnets /24) |
| traffic_pattern | spiky | `modules/cluster` autoscaler, `k8s/50-hpa.yaml`, `loadtest/spike.js` |
| rpo / rto | 4 h / 4 h | snapshot schedule every 4 h, dumps every 2 h, drills |
| monthly_budget_usd | 15 | budget alert, e2-small VMs, one NAT |
| db_engine | mysql (self-hosted, VMs) | `modules/database`, `scripts/db-startup.sh.tftpl` |
| clickhouse_required | no | not built |
| cluster | k3s-on-autoscaled-vms | `modules/cluster` |
| hpa_cpu_target | 50 | `k8s/50-hpa.yaml` |
| password policy | min 15, symbol required | `validate_password`, `app/security.py`, `tests/` |
| alerts | CPU > 80 %, 5xx > 10/min | `modules/monitoring` |
| backup retention | 14 days | snapshot policy + bucket lifecycle |

## Repository layout

```
app/                  FastAPI service (signed URLs, variant password policy added)
k8s/                  Namespace, ConfigMap, Deployment, Service, Ingress, HPA, PDB, NetworkPolicy
terraform/            root + modules: security, storage, network, database, cluster, loadbalancer, monitoring
terraform/scripts/    startup scripts (DB node, k3s server, k3s agent) rendered into the instance templates
scripts/              evidence and drill scripts (failover, restore, zone, node, pod)
loadtest/spike.js     k6 spike test
.github/workflows/    ci.yml (lint, test, gitleaks, IaC scan, build, Trivy, push, deploy) and rollback.yml
docs/                 ADR.md, DEPLOY.md
```

## Deploy

See [docs/DEPLOY.md](docs/DEPLOY.md). Short version: create the state bucket, edit `terraform/terraform.tfvars`, `terraform apply`,
set the GitHub variables printed by `terraform output ci`, push the first image, done.
**Cost warning:** about $110/month if left running 24/7; destroy after testing.

## Run the app locally

```bash
cp .env.example .env && docker compose up --build   # see the original template notes in the git history
make venv && make test && make lint
```

## What I learned

The hard part is not any single service but making every VM come up fully configured from a template with no manual step,
while keeping secrets out of git, images, user data and outputs. See the reflection in the report.
