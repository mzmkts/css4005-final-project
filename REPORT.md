# CSS4005 Final Project Report

> Items marked **TODO(evidence)** need a screenshot or command output from the real run (see `docs/DEPLOY.md` §4 for the script that produces each one). Label screenshots with the prefix `ci-s23069584-6519` visible.

## 0. Cover

| | |
|---|---|
| Student | Akhmetzhanov Kalzhan, s23069584 (Narxoz University, School of Digital Technologies) |
| Course / stream | CSS4005 / TODO (ENG-1 or ENG-2) |
| Track | GCP (own account, free-trial credits) |
| Region / zones | `us-central1`, zones `us-central1-a`, `us-central1-b` |
| Repository | https://github.com/TODO-USER/TODO-REPO (public) |
| Demo video (if torn down) | TODO |
| Submission date | TODO |

## 1. Variant applied

| Field | My value | Where it is applied (file / screenshot) |
|---|---|---|
| theme | Course feedback | `APP_NAME=course-feedback` (`terraform/terraform.tfvars`, `k8s/10-configmap.yaml`); items are feedback entries (title, description, attachment) |
| resource_prefix | `ci-s23069584-6519` | all resource names (`terraform/main.tf` `var.prefix`) and label `project=ci-s23069584-6519` on every labelable resource; TODO(evidence): console screenshot of resource list |
| vpc_cidr | `10.88.0.0/16` | `terraform/modules/network/main.tf`: subnets `10.88.0.0/24`, `10.88.10.0/24`, `10.88.20.0/24`; pods use k3s default `10.42.0.0/16` (no overlap) |
| traffic_pattern | spiky | node scaling: fast target tracking, 60 s cool-down, 1 node per 5 min scale-in (`modules/cluster/main.tf` `local.scaling.spiky`); pod scaling: HPA scale-up +100 % per 30 s, 300 s scale-down window (`k8s/50-hpa.yaml`); load test `loadtest/spike.js` |
| rpo | 4 h | snapshot schedule `hours_in_cycle = 4` (`modules/database`); logical dumps every 2 h (`db-startup.sh.tftpl`); replication continuous |
| rto | 4 h | restore test and failover drill timings, §7 |
| monthly_budget_usd | 15 | `google_billing_budget` $15 with 50/90/100 % + forecast rules (`modules/monitoring`); e2-small VMs, one NAT; tear down after tests |
| db_engine | mysql | MySQL 8.0 primary + replica on Ubuntu 22.04 VMs (`modules/database`) |
| clickhouse_required | no | not built |
| cluster | k3s-on-autoscaled-vms | `modules/cluster`: server instance + regional MIG of agents, min 2, 2 zones |
| hpa_cpu_target | 50 | `k8s/50-hpa.yaml` `averageUtilization: 50` (rendered from `hpa_cpu_target`); TODO(evidence): `kubectl get hpa` |
| password_min_length | 15 | MySQL `validate_password.length=15`; app `PASSWORD_MIN_LENGTH=15`; CI `tests/test_variant.py` |
| password_require_symbol | yes | `validate_password.policy=MEDIUM` + `special_char_count=1`; app `PASSWORD_REQUIRE_SYMBOL=true`; `random_password.min_special=2` |
| alert_cpu_pct | 80 | `google_monitoring_alert_policy.cpu` threshold 0.8 |
| alert_5xx_per_min | 10 | `google_monitoring_alert_policy.http_5xx` threshold 10 per 60 s |
| backup_retention_days | 14 | snapshot policy `max_retention_days=14`; ops bucket lifecycle `age=14` on `backups/` |

## 2. Architecture

### 2.1 Diagram
See the Mermaid diagram in `README.md` (zones, subnets with CIDRs, LB, k3s nodes, DB primary/replica, NAT, buckets, registry, Secret Manager, monitoring, CI/CD). TODO: export it as an image for the PDF.

### 2.2 Shared responsibility
Google is responsible for the physical data centres, the hypervisor, the managed control planes of the services I use (Load Balancing, Cloud NAT, Secret Manager, Artifact Registry, GCS, Cloud DNS, Monitoring) and for the encryption of data at rest by default.
I am responsible for: the OS of every VM (patching via unattended-upgrades, hardening, no public SSH), the k3s cluster (version, upgrades, etcd on the single server, pod security), **the whole database** (installation, replication, role design, password policy, backups, restore, failover, version upgrades; with Cloud SQL most of this would be Google's job, §7.9), IAM design, firewall rules, secrets handling, the application image and its dependencies, CI/CD, monitoring, and cost.

### 2.3 Architecture Decision Records
Eight ADRs in `docs/ADR.md`: ADR-001 one NAT, ADR-002 k3s single server + autoscaled agents, ADR-003 async GTID replication with manual promotion, ADR-004 ingress path via NodePort/Traefik, ADR-005 self-signed TLS, ADR-006 secrets via Terraform → Secret Manager, ADR-007 Google-managed encryption, ADR-008 IAP + WIF deploy.

## 3. Networking

**Subnet plan** (GCP subnets are regional; VMs sit in two zones)

| Tier | Zones used | CIDR | Route / egress |
|---|---|---|---|
| public | none (LB and Cloud NAT are managed services, not VMs in a subnet) | 10.88.0.0/24 | default route to internet gateway |
| app | a (server, agent), b (agent) | 10.88.10.0/24 | default route → Cloud NAT |
| db | a (primary 10.88.20.10), b (replica 10.88.20.11) | 10.88.20.0/24 | default route → Cloud NAT; Private Google Access on |

**Firewall rules** (layer 1, VPC; matching by *service account identity*, not CIDR)

| Rule | Source | Port | Target | Why |
|---|---|---|---|---|
| allow-lb-to-nodes | Google LB/health-check ranges `130.211.0.0/22`, `35.191.0.0/16` | tcp 30080, 10250 | k3s SA | the only internet-facing path (LB → Traefik); 10250 for the MIG kubelet check |
| allow-k3s-internal | k3s SA | tcp 6443, 10250, 30000-32767; udp 8472; icmp | k3s SA | API, kubelet, NodePorts, flannel VXLAN |
| allow-app-to-db | k3s SA | tcp 3306 | db SA | only the app tier talks to MySQL |
| allow-db-replication | db SA | tcp 3306 | db SA | replica → primary |
| allow-iap-ssh | IAP `35.235.240.0/20` | tcp 22 | k3s SA, db SA | administration without public SSH |
| deny-all-ingress | 0.0.0.0/0 | all | all | explicit default deny, logged |

No rule allows `0.0.0.0/0` inbound; the LB ranges are Google's front ends and ports are 80/443 on the LB itself (the LB forwarding rules).

**Second layer**: network firewall policy `ci-s23069584-6519-guard`, evaluated *before* the VPC rules: SSH is denied from everywhere except IAP (priority 90/100); TCP 3306 is denied from everywhere except the app and db subnets (150/200); everything else goes on to the VPC rules (`goto_next`). Reason: even a mistakenly added permissive VPC rule cannot expose SSH or the DB.

**Evidence** TODO(evidence): `scripts/db-security-tests.sh` output "DB port … unreachable"; firewall table from `scripts/evidence.sh`.

## 4. Compute, Linux and the Kubernetes cluster

* **Templates and startup scripts**: `google_compute_instance_template` for db-primary, db-replica, k3s-server and k3s-agent; startup scripts in `terraform/scripts/*.tftpl`; VMs come up fully configured, no manual step. No keys or passwords in user data: secrets are read from Secret Manager with the VM's token.
* **Hardening**: shielded VM (secure boot, vTPM, integrity monitoring); no external IPs; `enable-oslogin=TRUE`, project SSH keys blocked, SSH only via IAP; `unattended-upgrades` enabled; MySQL runs as user `mysql`, k3s agent/server as the standard systemd units, the app container as UID 10001. TODO(evidence): `systemctl status` and `ss -tulpn` from `scripts/evidence.sh`.
* **Cluster** (variant `k3s-on-autoscaled-vms`): one k3s server (zone a, fixed IP 10.88.10.10) + regional MIG `ci-s23069584-6519-k3s-agents` (min 2, max 4, zones a and b). Each node gets the label `topology.kubernetes.io/zone` from the metadata server at join time. TODO(evidence): `kubectl get nodes -L topology.kubernetes.io/zone`.
* **Workload** (`k8s/`): Deployment with 2 replicas, requests 100m/128Mi, limits 500m/256Mi, liveness `/healthz`, readiness `/readyz`, startup probe, non-root UID 10001, read-only root filesystem, dropped capabilities; zone spread via `topologySpreadConstraints` on the zone label; Service + Traefik Ingress behind the cloud LB; ConfigMap for settings; Secret `app-secrets` created at boot from Secret Manager and mounted as files; PodDisruptionBudget; NetworkPolicy allowing only Traefik.
* **HPA**: CPU target **50 %**, min 2, max 8. TODO(evidence): `kubectl get hpa` during the load test.
* **Rolling update and rollback**: strategy `maxUnavailable: 0, maxSurge: 1`; CI deploys with `kubectl set image` and `rollout status`, and automatically `rollout undo` if it fails; manual `rollback` workflow. TODO(evidence): `kubectl rollout history` and the Actions run.
* **Node / zone drill**: `scripts/drills.sh zone-drain` (cordon + drain zone b), `node-kill`, `pod-kill`. The control plane lives in zone a (ADR-002), so the zone-failure drill is done on zone b. TODO(evidence): outputs, user impact (requests failed during drill).

## 5. Load balancing and auto scaling

* **LB**: global external Application LB, HTTPS 443 (self-signed) and HTTP 80 → 301 redirect; backend = the agent MIG in both zones; health check `GET /readyz` on port 30080 (through Traefik); request logging enabled (sample rate 1.0).
* **Scaling for `spiky` traffic**: pods by HPA (50 % CPU, scale-up +100 %/30 s, no up-stabilization, 5 min down-stabilization); nodes by MIG autoscaler (CPU target 0.60, cool-down 60 s, scale-in at most 1 node per 5 min). Reason: spikes need a fast reaction, and slow scale-in avoids flapping when the next spike comes.
* **Load test**: k6, `loadtest/spike.js` (5 → 150 virtual users in 20 s, 4 min peak, back to 5, 8 min observation). TODO(evidence): graphs of requests, p95 latency, ready pods, nodes (dashboard).
* **Self-healing**: `drills.sh pod-kill` and `node-kill`; MIG auto-healing uses a TCP check on the kubelet (not `/readyz`, ADR-004). TODO(evidence).
* **HTTPS**: self-signed certificate created by Terraform (ADR-005); browsers warn because no public CA vouches for an IP address; a domain + Google-managed certificate removes the warning.

## 6. Storage

* **Files bucket** `ci-s23069584-6519-files`: versioning on; lifecycle: non-current versions deleted after 30 days, current objects to NEARLINE after 30 days, abandoned multipart uploads aborted after 7 days; public access prevention **enforced**; uniform bucket-level access; encrypted at rest (Google-managed keys). TODO(evidence): `gcloud storage buckets describe` output (in `evidence.sh`).
* **Signed URLs**: `GET /api/items/{id}/attachment` returns a 302 to a V4 signed URL valid for 300 s, signed through IAM `signBlob` with the VM service account (no key file). TODO(evidence): download works, and the same URL fails after expiry.
* **DB data disk**: separate 10 GB `pd-balanced` disk per DB VM mounted at `/var/lib/mysql`; encrypted at rest by default; snapshot schedule every **4 h** (= RPO) kept **14 days**. TODO(evidence): snapshot list with dates.

## 7. Self-hosted database

* **Engine and placement**: MySQL 8.0 (Ubuntu 22.04 package), primary in zone a (10.88.20.10), replica in zone b (10.88.20.11), asynchronous replication with GTID auto-position; the replica is `read_only` and `super_read_only`. TODO(evidence): `SHOW REPLICA STATUS` and the replication-lag chart.
* **ClickHouse**: not required by the variant.
* **Roles**: `admin` (all on `campus`, `localhost` only, not used by the app), `app_rw` (SELECT/INSERT/UPDATE/DELETE + CREATE/ALTER/INDEX because the app creates its tables, from the app subnet only), `app_ro` (SELECT only, from the app subnet), plus `repl` (REPLICATION SLAVE, from the db subnet) and `monitor` (PROCESS, REPLICATION CLIENT). TODO(evidence): `SHOW GRANTS` and one denied action per limited role (`scripts/db-security-tests.sh`).
* **Password policy**: `validate_password` component, `length=15`, `policy=MEDIUM` (mixed case, digit, special), persisted; app endpoint `/api/admin/check-password` with the same parameters; CI tests in `tests/`. TODO(evidence): a rejected weak password in MySQL and in the endpoint.
* **Backups**: disk snapshots every 4 h (14 days) and `mysqldump` to `gs://…-ops/backups/mysql/` every 2 h (bucket lifecycle deletes after 14 days). Worst-case data loss = time since the last snapshot/dump ≤ 4 h, and replication continuously copies to the second zone: **RPO 4 h is met**.
* **Restore test**: `scripts/restore-test.sh`. TODO(evidence): steps, row counts, duration vs RTO 4 h.
* **Failover drill**: `scripts/failover-drill.sh` (stop primary, promote replica, move `db.ci-s23069584-6519.internal`, restart pods). TODO(evidence): downtime and data loss vs RTO/RPO.
* **Self-hosted vs managed (Cloud SQL)**

| | Self-hosted MySQL on VMs (this project) | Cloud SQL for MySQL |
|---|---|---|
| Backups | I schedule snapshots + dumps and must test restores | automated backups + point-in-time recovery, one click restore |
| Patching | unattended-upgrades for the OS; MySQL minor/major upgrades are my job | maintenance windows managed by Google |
| Failover | manual script (minutes); needs a human | HA configuration fails over automatically (typically about a minute) |
| Monitoring | Ops Agent + custom metrics that I wrote | built in |
| Cost (rough, 24/7) | 2 × e2-small + disks ≈ $30/month | comparable HA instance ≈ $50-100+/month |
| Effort | high; but full control (versions, plugins, tuning, learning value) | low |

Conclusion: for a production service with a small team I would choose Cloud SQL (HA + PITR) because operating a database is where most outages and data loss come from. I would self-host when I need a version/extension Cloud SQL lacks, strict cost control at scale, or portability between clouds. TODO: adjust with measured numbers.

## 8. Identity and secrets

* **Service accounts**: `-k3s` (secrets: `db-app-rw`, `secret-key`, `k3s-token`; bucket `files` objectAdmin + bucket get; read `deploy/` prefix of ops bucket; registry reader; log/metric writer; token creator on itself for signed URLs), `-db` (secrets: `db-*`; write and read `backups/` prefix of ops bucket; log/metric writer), `-ci` (registry writer, IAP tunnel, OS Admin Login on project VMs, impersonation only through Workload Identity Federation from this repository). No keys exist for any of them.
* **Secret Manager** holds the five DB passwords, `secret-key` (64 chars, app requires ≥ 32) and `k3s-token`. VMs fetch them at boot with the metadata token; the app reads `DB_PASSWORD_FILE` and `SECRET_KEY_FILE` from a Kubernetes Secret mounted with mode 0440 (created at boot from Secret Manager).
* **Nothing secret in git/images/user data/outputs**: `terraform.tfvars` contains no secrets; startup scripts contain only secret *names*; Terraform outputs contain no values; the image has no secrets; gitleaks runs over the full history in CI. Passwords are in the Terraform state (ADR-006), which is a private, versioned bucket. TODO(evidence): gitleaks run, `terraform output` screenshot.
* **Rotation plan (app_rw, no downtime)**: (1) `terraform apply -replace='module.security.random_password.db["app_rw"]'` writes a new secret *version*; (2) `ALTER USER 'app_rw'@'10.88.10.%' IDENTIFIED BY '<new>'` on the primary, replicates to the replica; (3) refresh the Kubernetes Secret from Secret Manager and `kubectl rollout restart deployment/course-feedback` (rolling, `maxUnavailable: 0`); old pods keep working until replaced because existing connections stay valid. Stretch: TODO whether done.

## 9. Containers and CI/CD

* **Image**: multi-stage Dockerfile, `python:3.12-slim`, non-root UID 10001, HEALTHCHECK, no secrets; registry `ci-s23069584-6519-repo` with **immutable tags** = git SHA and vulnerability scanning on push.
* **Pipeline** (`.github/workflows/ci.yml`): `test` (ruff, pytest) ‖ `secret-scan` (gitleaks, full history) ‖ `iac` (terraform fmt/validate, Trivy config) → `build` (docker build, Trivy image scan fail on CRITICAL, push from `main` only) → `deploy` (IAP + `kubectl set image` + `rollout status`, auto-undo on failure) → smoke test through the LB. TODO(evidence): screenshot of a green run and of a run blocked by a check.
* **Rollback**: `rollback.yml` (undo or deploy a given SHA) and automatic undo in `deploy`. TODO(evidence).
* **CI authentication**: GitHub OIDC → Workload Identity Federation → service account `-ci`; the provider accepts only this repository (`attribute_condition`); no JSON keys in GitHub secrets.

## 10. Security checks, findings table

| Check | Tool | Finding | Severity | Status (fixed / accepted + why) |
|---|---|---|---|---|
| Secret scan | gitleaks | TODO(run) | | |
| Image scan | Trivy / Artifact Registry | TODO(run) | | |
| IaC scan | Trivy config | TODO(run); expected items: no CMEK (accepted, ADR-007), project-wide `cloud-platform` scope on VMs (accepted: real permissions are limited by IAM) | | |
| Password policy | DB + app + CI test | weak passwords rejected in MySQL and endpoint; CI test `tests/test_variant.py` | info | fixed |
| Network review | manual | see §3 table, no 0.0.0.0/0 inbound except the LB path | low | accepted |
| Storage review | manual | both buckets: public access prevention enforced, uniform access, versioning | low | fixed |
| IAM review | manual | CI account has OS Admin Login on project VMs (broad); accepted for a single-purpose lab project (ADR-008) | medium | accepted |
| TLS | manual | self-signed certificate, browser warning (ADR-005) | low | accepted |

## 11. Infrastructure as Code

* **Structure**: `terraform/` root (`main.tf`, `variables.tf`, `terraform.tfvars`, `outputs.tf`, `versions.tf`) and `modules/{security,storage,network,database,cluster,loadbalancer,monitoring}`; startup scripts in `terraform/scripts`; Kubernetes objects in `k8s/*.yaml` (uploaded to the ops bucket by Terraform and applied at server boot; image updates by CI).
* **State**: GCS backend (`ci-s23069584-6519-tfstate`), versioned, private, public access prevented; GCS backend provides state locking.
* **CI**: `terraform fmt -check -recursive` and `terraform validate` on every push.
* **Reproducibility**: TODO(evidence): `time terraform destroy` then `time terraform apply` and the time until `/readyz` returns 200 via the LB.
* All variant values live in `terraform/terraform.tfvars`.

## 12. Monitoring and logging

* **Dashboard** `ci-s23069584-6519 platform` (12 charts): LB requests by class, 5xx per minute, p95 latency; node CPU and memory; ready pods, HPA replicas, pod restarts, ready nodes (custom metrics published by the k3s server every minute); MySQL replication lag, connections, DB disk used. TODO(evidence): screenshot.
* **Alerts (5)**: CPU > 80 %; LB 5xx > 10 per minute; p95 latency > 1 s; DB disk > 80 %; replication lag > 300 s. Notification channel: email. TODO(evidence): one alert firing and resolving (CPU via load test).
* **Logs**: Ops Agent ships pod JSON logs (`/var/log/pods/app_*`, parsed so `request_id` is a field) and the MySQL error log to Cloud Logging; LB request logging is on. Saved query to follow one request: `jsonPayload.request_id="<id>"` (app side) next to the LB log entry for the same time and path. TODO(evidence): query screenshot.

## 13. High availability, Well-Architected and cost

* **Zone-failure drill**: TODO(evidence) (`scripts/drills.sh zone-drain`), result and user-visible impact.
* **Well-Architected review**
  * *Operational excellence*: everything is code; instance templates boot unattended; scripts for every drill; dashboards and alerts as code. TODO(evidence).
  * *Security*: private VMs, no public SSH, service-account based firewall chaining plus a policy layer, least-privilege IAM, secrets only in Secret Manager, WIF instead of keys, scans in CI.
  * *Reliability*: two zones for nodes and DB, MIG auto-healing, replica + snapshots + dumps, rolling updates with `maxUnavailable: 0`, PDB; known weakness: single k3s server (ADR-002).
  * *Performance efficiency*: HPA + MIG autoscaler tuned for spiky traffic, signed URLs offload file downloads from the app, LB close to users. TODO(evidence): load-test graphs.
  * *Cost optimization*: e2-small, one NAT, Private Google Access, lifecycle rules, build → test → destroy.
  * *Sustainability*: autoscaling and teardown mean no idle capacity; one region; small instances.
* **Cost** (to fill with real numbers):
  * Pricing Calculator estimate for 24/7 one month: TODO(evidence). My rough estimate: 5 × e2-small ≈ $61, 2 LB forwarding rules ≈ $36, disks ≈ $12, NAT/DNS/secrets ≈ $2, i.e. about **$110/month**, which is far above the $15 cap, so the platform is only run for tests (≈ $0.15-0.20 per hour).
  * Actual spend for the project period: TODO(evidence) billing report.
  * Budget alert at $15: `google_billing_budget` TODO(evidence) screenshot.
  * Optimizations (≥ 3): (1) single Cloud NAT (ADR-001); (2) e2-small instead of larger types, min 2 agents and max 4; (3) destroy after tests / scale-to-zero schedule; (4) bucket lifecycle to NEARLINE and expiry of old versions; (5) drop the port-80 forwarding rule (saves ≈ $18/month) if redirect is not needed.
* **Teardown proof**: TODO(evidence): `terraform destroy` output and empty `gcloud compute instances/disks/addresses list`.

## 14. Reflection

* Hardest problem: TODO (write from experience; likely candidates: making the replica join the primary unattended, getting the LB health check to pass through Traefik, or the signed URL without a key file).
* What I would do differently: three k3s servers with an external datastore, a domain with a managed certificate, automated failover, an in-cluster Prometheus for app RED metrics.
* Sources and tools: k3s documentation, Terraform Google provider documentation, MySQL 8.0 reference (replication, `validate_password`), Google Cloud documentation (IAP, Workload Identity Federation, Load Balancing), course materials. AI assistant (Claude) used to draft Terraform, scripts and documentation; I reviewed, ran and can explain every file. TODO: edit to describe your own use honestly.
