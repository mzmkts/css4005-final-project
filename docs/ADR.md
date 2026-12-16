# Architecture Decision Records

Format: Context → Decision → Alternatives considered → Consequences.

## ADR-001 One Cloud NAT for both zones
**Context.** Private app and db subnets need internet egress (apt, k3s install, Ops Agent repo, container images). Variant budget is $15/month.
**Decision.** One Cloud Router + one Cloud NAT for the whole region. Google APIs (Secret Manager, GCS, Artifact Registry) go through Private Google Access and do not use NAT at all.
**Alternatives.** (a) one NAT per zone: a NAT is regional in GCP, so there is no real "second NAT in zone B" to build; (b) external IPs on VMs: rejected, breaks "no public IP / no SSH from the internet"; (c) no NAT and pre-baked images: more work, no time.
**Consequences.** Cloud NAT is a regional managed service, so a zone failure does not take it down (unlike a single AWS NAT Gateway). Cost is a few cents per day plus data. Egress IPs are Google-assigned and change if the NAT is recreated.

## ADR-002 k3s with one server and autoscaled agents (variant `k3s-on-autoscaled-vms`)
**Context.** The variant requires a k3s server plus agents in a MIG (min ≥ 2, 2 zones) that join at boot. GKE is not allowed for this variant and also costs more.
**Decision.** One k3s server VM in zone A (fixed private IP 10.88.10.10, also schedules pods) and a regional MIG of agents spread over zones A and B, min 2, max 4, built from an instance template whose startup script joins the cluster with a token read from Secret Manager.
**Alternatives.** 3-server HA with embedded etcd (needs an odd quorum over 2 zones, so one zone always holds the majority; more RAM than the budget allows); managed GKE (not this variant).
**Consequences.** The control plane is a single point of failure for *changes* (scheduling, HPA, deploys). Running pods and the LB keep serving if the server dies, because kubelets keep their pods and kube-proxy rules stay in place. A zone-A failure therefore costs scheduling ability, not traffic. Recovery = `terraform apply` recreates the server from the template (state in etcd is lost; manifests are re-applied from the bucket, which is acceptable for a stateless app tier). The drill in the report uses zone B for this reason.

## ADR-003 MySQL asynchronous GTID replication with manual promotion
**Context.** Variant: MySQL, self-hosted, primary + replica in different zones, RPO 4 h, RTO 4 h.
**Decision.** MySQL 8.0 on Ubuntu 22.04 VMs. Async replication with GTID auto-positioning. The replica is `super_read_only` (it also serves `app_ro`). Failover is a documented script: stop primary → `promote-replica.sh` → move the Cloud DNS record `db.ci-s23069584-6519.internal` (TTL 30 s) → restart pods. Snapshots every 4 h (= RPO) and logical dumps every 2 h.
**Alternatives.** Group Replication / InnoDB Cluster (3 nodes, more RAM, over budget); semi-sync (adds write latency and blocks writes if the replica is down); automatic failover with Orchestrator/MHA (more moving parts than a 4 h RTO needs).
**Consequences.** Async replication can lose the last transactions at crash time; with a 4 h RPO that is acceptable (lag is published as a metric and measured in report §7). Failover is manual but expected to take minutes, far inside the 4 h RTO (measured in report §7). DNS indirection means no app redeploy is needed to switch.

## ADR-004 Ingress path: global HTTPS LB → NodePort 30080 → Traefik
**Context.** The cloud load balancer must front a self-managed k3s cluster; no GKE ingress controller exists.
**Decision.** k3s ships Traefik; it is switched to `NodePort` (HelmChartConfig) with fixed port 30080. The global external Application Load Balancer uses the MIG as backend (named port `http`=30080) and health-checks `/readyz` *through* Traefik, so the LB only sends traffic to nodes whose app can reach the DB and the bucket.
**Alternatives.** Standalone NEGs with a custom controller (not available for k3s); one LB per node (wasteful); `LoadBalancer` Service with servicelb (needs a node public IP).
**Consequences.** Simple and cheap. An extra hop (NodePort → Traefik → pod). Traefik is a normal Deployment (2 replicas) and is covered by the same self-healing as the app. Health-check `/readyz` means a DB outage marks all backends unhealthy (503 from the LB), which is the honest signal; the MIG auto-healing check is therefore a *separate* TCP check on the kubelet, so a DB outage never makes the MIG delete healthy nodes.

## ADR-005 HTTPS with a self-signed certificate
**Context.** No domain name is part of the assignment or budget; Google-managed certificates need a domain.
**Decision.** Terraform `tls` provider creates a self-signed cert for the LB IP; port 80 only redirects to 443.
**Alternatives.** Google-managed cert with a domain (best, costs a domain); Let's Encrypt in-cluster (needs a domain too).
**Consequences.** Browsers show a warning (documented); `curl -k` is needed in tests. The private key is in the Terraform state (protected, ADR-006). With a real domain it becomes a 5-line change.

## ADR-006 Secrets generated by Terraform, stored in Secret Manager, delivered at boot
**Context.** Rubric: all secrets in the secret manager, fetched at boot, nothing secret in git/images/user data/outputs.
**Decision.** `random_password` creates DB passwords (24 chars, ≥ 2 upper/lower/digit/symbol, so the variant policy "≥ 15 + symbol" holds), the app `SECRET_KEY` (64 chars) and the k3s token; each is written to its own Secret Manager secret. IAM lets each service account read only the secrets it needs. VMs read them with the metadata-server token at boot; the app gets them as mounted files (`DB_PASSWORD_FILE`, `SECRET_KEY_FILE`, mode 0440). No Terraform output contains a value.
**Alternatives.** Generate outside Terraform and upload by hand (not reproducible); SOPS-encrypted files in git (secret material in git, even if encrypted).
**Consequences.** The *values are in the Terraform state*, so the state bucket (`ci-s23069584-6519-tfstate`) is private, versioned, uniform-access, not public, and only the project owner can read it. Rotation = `terraform apply -replace=random_password.db["app_rw"]` plus `ALTER USER`, then rolling restart (plan in report §8).

## ADR-007 Google-managed encryption (not CMEK) for disks and buckets
**Context.** Encryption at rest is required on buckets and all disks.
**Decision.** Default Google-managed keys (always on, AES-256).
**Alternatives.** CMEK in Cloud KMS: gives key-rotation control and revocation, costs $1/key/month plus operations and one more thing that can break a restore.
**Consequences.** Meets the requirement; we cannot revoke access by disabling a key. Documented as the next step for regulated data.

## ADR-008 Deploy through IAP SSH + kubectl, authenticated by Workload Identity Federation
**Context.** The Kubernetes API (6443) must not be exposed to the internet, and GitHub runners cannot reach private IPs. Long-lived JSON keys are forbidden.
**Decision.** GitHub Actions authenticates with OIDC → Workload Identity Federation (restricted to this repository) → CI service account, which may only push to the registry and open an IAP tunnel to the k3s server; `kubectl set image` and `rollout status` run there.
**Alternatives.** Self-hosted runner in the VPC (an always-on VM, more cost); public API with IP allow-list (GitHub runner IPs change).
**Consequences.** No keys anywhere, no open ports. The CI account has `osAdminLogin` on VMs in the project, which is broad; accepted for a single-purpose lab project and listed in the IAM review.
