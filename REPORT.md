# CSS4005 Final Project Report

> Evidence = command output saved in `evidence/` (quoted below) plus console screenshots (figures). Every run happened on 16 Dec 2026 in project `ci-s23069584-6519-lab`; times are UTC unless noted.

## 0. Cover

| | |
|---|---|
| Student | Akhmetzhanov Kalzhan, s23069584 (Narxoz University, School of Digital Technologies) |
| Course / stream | CSS4005 Cloud Infrastructure Construction |
| Track | GCP (own account, free-trial credits) |
| Region / zones | `us-central1`, zones `us-central1-a`, `us-central1-b` |
| Repository | https://github.com/mzmkts/css4005-final-project (public) |
| Demo video (platform torn down afterwards) | https://youtu.be/3yR2pe9ZeT8 (unlisted YouTube video, 8 min 17 s, no narration; contents and timestamps in §13) |
| Submission date | 16 December 2026 |

## 1. Variant applied

| Field | My value | Where it is applied (file / screenshot) |
|---|---|---|
| theme | Course feedback | `APP_NAME=course-feedback` (`terraform/terraform.tfvars`, `k8s/10-configmap.yaml`); items are feedback entries (title, description, attachment) |
| resource_prefix | `ci-s23069584-6519` | all resource names (`terraform/main.tf` `var.prefix`) and label `project=ci-s23069584-6519` on every labelable resource (Figure 1: VM list, every name starts with the prefix) |
| vpc_cidr | `10.88.0.0/16` | `terraform/modules/network/main.tf`: subnets `10.88.0.0/24`, `10.88.10.0/24`, `10.88.20.0/24`; pods use k3s default `10.42.0.0/16` (no overlap) |
| traffic_pattern | spiky | node scaling: fast target tracking, 60 s cool-down, 1 node per 5 min scale-in (`modules/cluster/main.tf` `local.scaling.spiky`); pod scaling: HPA scale-up +100 % per 30 s, 300 s scale-down window (`k8s/50-hpa.yaml`); load test `loadtest/spike.js` |
| rpo | 4 h | snapshot schedule `hours_in_cycle = 4` (`modules/database`); logical dumps every 2 h (`db-startup.sh.tftpl`); replication continuous |
| rto | 4 h | restore test and failover drill timings, §7 |
| monthly_budget_usd | 15 | `google_billing_budget` $15 with 50/90/100 % + forecast rules (`modules/monitoring`); e2-small VMs, one NAT; tear down after tests |
| db_engine | mysql | MySQL 8.0 primary + replica on Ubuntu 22.04 VMs (`modules/database`) |
| clickhouse_required | no | not built |
| cluster | k3s-on-autoscaled-vms | `modules/cluster`: server instance + regional MIG of agents, min 2, 2 zones |
| hpa_cpu_target | 50 | `k8s/50-hpa.yaml` `averageUtilization: 50` (rendered from `hpa_cpu_target`); live: `cpu: 6%/50%  MINPODS 2  MAXPODS 8` (§4) |
| password_min_length | 15 | MySQL `validate_password.length=15`; app `PASSWORD_MIN_LENGTH=15`; CI `tests/test_variant.py` |
| password_require_symbol | yes | `validate_password.policy=MEDIUM` + `special_char_count=1`; app `PASSWORD_REQUIRE_SYMBOL=true`; `random_password.min_special=2` |
| alert_cpu_pct | 80 | `google_monitoring_alert_policy.cpu` threshold 0.8 |
| alert_5xx_per_min | 10 | `google_monitoring_alert_policy.http_5xx` threshold 10 per 60 s |
| backup_retention_days | 14 | snapshot policy `max_retention_days=14`; ops bucket lifecycle `age=14` on `backups/` |

## 2. Architecture

### 2.1 Diagram
See the Mermaid diagram in `README.md` (zones, subnets with CIDRs, LB, k3s nodes, DB primary/replica, NAT, buckets, registry, Secret Manager, monitoring, CI/CD). Figure 2 is the same diagram exported as an image.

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

The public tier holds no VMs (the HTTPS load balancer and Cloud NAT are Google-managed and have no instance in the subnet), so a DB-port test "from the public tier" has no source host; the equivalent test from the internet side is shown below, and the firewall policy denies 3306 from everything except the app and db subnets.

No rule allows `0.0.0.0/0` inbound; the LB ranges are Google's front ends and ports are 80/443 on the LB itself (the LB forwarding rules).

**Second layer**: network firewall policy `ci-s23069584-6519-guard`, evaluated *before* the VPC rules: SSH is denied from everywhere except IAP (priority 90/100); TCP 3306 is denied from everywhere except the app and db subnets (150/200); everything else goes on to the VPC rules (`goto_next`). Reason: even a mistakenly added permissive VPC rule cannot expose SSH or the DB. Evidence (`gcloud compute network-firewall-policies describe ci-s23069584-6519-guard`): priority 90 `goto_next` tcp 22 from `35.235.240.0/20` (IAP); priority 100 `deny` tcp 22 from `0.0.0.0/0`; priority 150 `goto_next` tcp 3306 from `10.88.10.0/24` and `10.88.20.0/24`; priority 200 `deny` tcp 3306 from `0.0.0.0/0`; priority 10000 `goto_next` for everything else.

**Evidence** (`evidence/db-security.txt`, `evidence/20261216-114720.txt`). The six VPC rules exist exactly as in the table (listed by `gcloud compute firewall-rules list`); the only rule with a `0.0.0.0/0` source is `deny-all-ingress` (priority 65000, no allow). From the internet side the database port is unreachable:

```
### DB port from the internet (your laptop) must TIME OUT
bash: connect: No route to host
unreachable (good)
```

Subnets (`evidence3.txt`): `ci-s23069584-6519-public 10.88.0.0/24`, `…-app 10.88.10.0/24`, `…-db 10.88.20.0/24`, all `us-central1`, Private Google Access on; one Cloud NAT `ci-s23069584-6519-nat` for the listed subnets. Only the app tier can reach 3306: `allow-app-to-db` has source SA `…-k3s@…` and target SA `…-db@…`, port tcp:3306.

## 4. Compute, Linux and the Kubernetes cluster

* **Templates and startup scripts**: `google_compute_instance_template` for db-primary, db-replica, k3s-server and k3s-agent; startup scripts in `terraform/scripts/*.tftpl`; VMs come up fully configured, no manual step. No keys or passwords in user data: secrets are read from Secret Manager with the VM's token.
* **Hardening**: shielded VM (secure boot, vTPM, integrity monitoring); no external IPs; `enable-oslogin=TRUE`, project SSH keys blocked, SSH only via IAP; `unattended-upgrades` enabled; MySQL runs as user `mysql`, k3s agent/server as the standard systemd units, the app container as UID 10001. Evidence for the workload (`evidence/evidence3.txt`, live `kubectl describe`): image tag = git SHA, requests 100m/128Mi, limits 500m/256Mi, liveness `/healthz` (period 10 s), readiness `/readyz` (period 5 s), startup probe `/healthz`, secrets mounted read-only from `app-secrets`, `/tmp` as emptyDir; Service `ClusterIP 80`, Ingress class `traefik`, PodDisruptionBudget `minAvailable 1`, NetworkPolicy `only-from-ingress`, HPA `cpu: 7%/50%`, 2-8 replicas. Evidence: `ss -tulpn` on the DB primary shows only `sshd :22`, `mysqld :3306` and the monitoring agents (`fluent-bit :20202`, `otelopscol :20201`); on the k3s server only the k3s ports (6443, 10250, localhost-bound 102xx), `sshd`, `systemd-resolved`, `exim4` on localhost. `systemctl status k3s` = `active (running)`, `systemctl status mysql` = `active (running)`, "Server is operational" (`evidence/20261216-114720.txt`). No service listens on a public address because no VM has one.
* **Cluster** (variant `k3s-on-autoscaled-vms`): one k3s server (zone a, fixed IP 10.88.10.10) + regional MIG `ci-s23069584-6519-k3s-agents` (min 2, max 4, zones a and b). Each node gets the label `topology.kubernetes.io/zone` from the metadata server at join time. Evidence:

```
NAME                               STATUS   ROLES                  VERSION        ZONE
ci-s23069584-6519-k3s-agent-1d69   Ready    <none>                 v1.31.4+k3s1   us-central1-b
ci-s23069584-6519-k3s-agent-3xsx   Ready    <none>                 v1.31.4+k3s1   us-central1-a
ci-s23069584-6519-k3s-server       Ready    control-plane,master   v1.31.4+k3s1   us-central1-a
```
* **Workload** (`k8s/`): Deployment with 2 replicas, requests 100m/128Mi, limits 500m/256Mi, liveness `/healthz`, readiness `/readyz`, startup probe, non-root UID 10001, read-only root filesystem, dropped capabilities; zone spread via `topologySpreadConstraints` on the zone and host labels (`ScheduleAnyway`, i.e. a preference, so pods can still co-locate when capacity is short); Service + Traefik Ingress behind the cloud LB; ConfigMap for settings; Secret `app-secrets` created at boot from Secret Manager and mounted as files; PodDisruptionBudget; NetworkPolicy allowing only Traefik.
* **HPA**: CPU target **50 %**, min 2, max 8. Evidence: `cpu: 6%/50%  MINPODS 2  MAXPODS 8  REPLICAS 2` at rest. During the k6 spike the HPA went to **8 replicas** and then back to 2 in about 8 minutes (`evidence/scaling-watch.txt`: replicas 8, 8, 7, 6, 5, 4, 3, 2 at one-minute steps, the 5-minute stabilisation window plus the scale-down policy).
* **Rolling update and rollback**: strategy `maxUnavailable: 0, maxSurge: 1`; CI deploys with `kubectl set image` and `rollout status`, and automatically `rollout undo` if it fails; manual `rollback` workflow. Evidence: `kubectl rollout history` shows revisions 1, 2, 4, 5, 6 (the gap at revision 3 corresponds to the first CI deploy, which failed readiness because of the CoreDNS problem in §14 and was **automatically rolled back** by the pipeline: `rollout status` timed out, `rollout undo` restored the working version, and the site stayed up). The earlier run with the fix deployed all five jobs green (Figure 8). Run #12 (Figure 8b) failed readiness and was rolled back automatically with no user impact: the safety mechanism works. Root cause of that failure: pods stuck in `ImagePullBackOff` with `failed to fetch oauth token … 401 Unauthorized` from Artifact Registry. The image-pull secret is built from the VM service-account token and was refreshed every 30 minutes by a timer (it ran at 14:51 and 15:21 UTC), but the metadata server can return a token with only about 5 minutes of life left, so between refreshes the secret could be expired (failure at ≈15:16). Fix: refresh every 4 minutes (`terraform/scripts/k3s-server.sh.tftpl`, applied live with a systemd timer edit). Design lesson: a short-lived credential needs a refresh period shorter than its *minimum remaining* lifetime, not its nominal lifetime.
* **Rolling update under load** (`kubectl rollout restart`, readiness URL polled every 2 s through the LB from 18:28:22 UTC): the rollout completed (`maxUnavailable: 0`, `maxSurge: 1`, 2 → 2 replicas, `successfully rolled out` after about 20 s), **30 of 31 probes answered 200**, one answered **502 at 18:28:35** (13 s after the start). A first run of the same test (probe loop interrupted early) also showed 29 × 200 and one failed probe. So the rollout is nearly, but not perfectly, free of errors: about 3 % of probes failed once, at the moment an old pod was terminated. Likely cause: the old pod stops accepting connections a moment before Traefik and the load balancer remove it from rotation, since the Deployment has no `preStop` delay. Fix prepared in the repo (`k8s/20-deployment.yaml`, `lifecycle.preStop: sleep 10`) but **not applied or re-tested on the live cluster**, because CI only updates the image tag.
* **Node / zone drill**: `scripts/drills.sh zone-drain` (cordon + drain zone b), `node-kill`, `pod-kill`. The control plane lives in zone a (ADR-002), so the zone-failure drill is done on zone b. Results (readiness URL `https://136.68.150.73/readyz` polled every 2 s through the load balancer):

| Drill | What was done | Samples | Non-200 answers | Recovery |
|---|---|---|---|---|
| pod-kill (`drill-pod-kill.txt`) | deleted one app pod | 15 | **0** | new pod `Running` in 41 s |
| node-kill (`drill-node-kill.txt`) | deleted VM `…k3s-agent-lrfq` (zone a) | 40 | **0** | MIG shows `ACTION: RECREATING`, replacement VM created automatically; the replacement first failed to join (node-password rejected), fixed by hand, then `Ready` in 30 s (§14) |
| zone-drain (`drill-zone-drain.txt`) | cordon + drain the only zone-b node, evicted app pod and Traefik | 25 | **0** | replacement pod `Running` on the server node in 70 s |

A second `node-kill`, recorded for the demo video at 16:30 UTC (the killed VM `agent-lrfq` this time **hosted one of the two app pods**), was not clean: of 40 probes **6 failed** (`000`, connection failure) between 16:30:45 and 16:31:17 (about 30 s), then 200 continuously from 16:31:22; the MIG started recreating the VM and the pod was rescheduled. Cause: the live Deployment has no short `not-ready` toleration (`Tolerations: <none>`, so Kubernetes waits the default 300 s before evicting) and the LB needs a few health-check rounds to stop sending traffic to the dead node; the 30 s toleration is in `k8s/20-deployment.yaml` in the repo but CI only runs `kubectl set image`, so the manifest change never reached the running cluster. Also, the recreated `lrfq` again stayed `NotReady`: the live server still runs the old clean-up without the node-password fix (§14), because the k3s server VM is deliberately never recreated (`ignore_changes`). So the first drill (killed node held no pod) showed 0 failures, the second (killed node held a pod) showed about 15 % failed probes for 30 s. This is the realistic number for a single-node loss with 2 replicas.

User impact (pod-kill, zone-drain, first node-kill): none visible, because `maxUnavailable: 0`, two replicas, the PodDisruptionBudget and two LB backends keep at least one ready path. Limit found: after the zone-b drain **both** pods ran on the single server node (no other node was left in zone a), so the drill proves survival of a zone loss but not spreading; min agents 2 is too low for real zone redundancy (see §14).

## 5. Load balancing and auto scaling

* **LB**: global external Application LB, HTTPS 443 (self-signed) and HTTP 80 → 301 redirect; backend = the agent MIG in both zones; health check `GET /readyz` on port 30080 (through Traefik); request logging enabled (sample rate 1.0).
* **Scaling for `spiky` traffic**: pods by HPA (50 % CPU, scale-up +100 %/30 s, no up-stabilization, 5 min down-stabilization); nodes by MIG autoscaler (CPU target 0.60, cool-down 60 s, scale-in at most 1 node per 5 min). Reason: spikes need a fast reaction, and slow scale-in avoids flapping when the next spike comes.
* **Load test**: k6, `loadtest/spike.js` (5 → 150 virtual users in 20 s, 4 min peak, back to 5, 8 min observation). Result (`evidence/k6-full.txt`, 150 virtual users maximum, finished 13:15 UTC): **44,461 requests, 0.21 % failed (94), checks 99.85 %, median 198 ms, p90 1.43 s, p95 4.68 s, max 16.6 s**. Threshold `http_req_failed < 2 %` passed; threshold `p(95) < 1 s` was **crossed**, so k6 exit code 99. Interpretation: with spiky traffic the cluster survives but reacts with delay: the first seconds of the spike are served by 2 small `e2-small` nodes before HPA adds pods and the MIG adds VMs. Figure 3 shows the managed instance group and its autoscaler; Figure 4 is the dashboard for the same window (requests, p95, ready pods, nodes).
* **Self-healing**: `drills.sh pod-kill` and `node-kill`; MIG auto-healing uses a TCP check on the kubelet (not `/readyz`, ADR-004). Evidence: §4 drill table; after `node-kill` the MIG recreates the VM by itself.
* **Evidence** (`evidence3.txt`): forwarding rules `…-fr-http` (80) and `…-fr-https` (443) on `136.68.150.73`; URL map default service `…-backend` (EXTERNAL_MANAGED, HTTP, logging sample rate 1.0) with the MIG `…-k3s-agents` as backend; health check `…-app-readyz` HTTP `/readyz` port 30080; node auto-healing check `…-node-hc` TCP 10250 with `initialDelaySec: 420`; self-managed certificate valid until 2027-01-15.
* **HTTPS**: self-signed certificate created by Terraform (ADR-005); browsers warn because no public CA vouches for an IP address; a domain + Google-managed certificate removes the warning.

## 6. Storage

* **Files bucket** `ci-s23069584-6519-files`: versioning on; lifecycle: non-current versions deleted after 30 days, current objects to NEARLINE after 30 days, abandoned multipart uploads aborted after 7 days; public access prevention **enforced**; uniform bucket-level access; encrypted at rest (Google-managed keys). Evidence (`evidence/20261216-114720.txt`): `public_access_prevention: enforced`, `uniform_bucket_level_access: true`, lifecycle rules `Delete` (non-current 30 days), `SetStorageClass NEARLINE` (age 30), `AbortIncompleteMultipartUpload` (7 days).
* **Signed URLs**: `GET /api/items/{id}/attachment` returns a 302 to a V4 signed URL valid for 300 s, signed through IAM `signBlob` with the VM service account (no key file). Evidence: `evidence/signed-url-test.txt` (`scripts/signed-url-test.sh`: upload, 302 to a V4 URL with `X-Goog-Expires=300`, download `HTTP 200` with the file content, wait 310 s, the same URL now answers `HTTP 400` (Cloud Storage reports an expired signature as 400)).
* **DB data disk**: separate 10 GB `pd-balanced` disk per DB VM mounted at `/var/lib/mysql`; encrypted at rest by default; snapshot schedule every **4 h** (= RPO) kept **14 days**. Evidence (`evidence/evidence2.txt`): policy `ci-s23069584-6519-db-snapshots` with `HOURS_IN_CYCLE: 4`, `MAX_RETENTION_DAYS: 14`, attached to both data disks (`db-primary-data`, `db-replica-data`, 10 GB `pd-balanced`; boot disks have no policy). Scheduled snapshots exist for both disks, created at 12:49 UTC (`…d-us-central1-a-20261216124921…` 7.2 MB, `…d-us-central1-b-20261216124921…` 8.8 MB); the next ones were due at 16:49 UTC, after the test window. The schedule started when the platform was first created, so only one cycle fell inside the ~7 h of the run.

## 7. Self-hosted database

* **Engine and placement**: MySQL 8.0 (Ubuntu 22.04 package), primary in zone a (10.88.20.10), replica in zone b (10.88.20.11), asynchronous replication with GTID auto-position; the replica is `read_only` and `super_read_only`. Evidence (`evidence/20261216-114720.txt`): `Replica_IO_Running: Yes`, `Replica_SQL_Running: Yes`, `Seconds_Behind_Source: 0`, `Replica_SQL_Running_State: Replica has read all relay log; waiting for more updates`, GTID set executed. The replication-lag chart is on the dashboard (Figure 4).
* **ClickHouse**: not required by the variant.
* **Roles**: `admin` (all on `campus`, `localhost` only, not used by the app), `app_rw` (SELECT/INSERT/UPDATE/DELETE + CREATE/ALTER/INDEX because the app creates its tables, from the app subnet only), `app_ro` (SELECT only, from the app subnet), plus `repl` (REPLICATION SLAVE, from the db subnet) and `monitor` (PROCESS, REPLICATION CLIENT). Evidence (`evidence/db-security.txt`):

```
Grants for app_ro@10.88.10.%:  GRANT SELECT ON `campus`.* TO `app_ro`@`10.88.10.%`
app_ro INSERT  -> ERROR 1142 (42000): INSERT command denied to user 'app_ro'@'10.88.10.10' for table 'items'
app_rw DROP DATABASE campus -> ERROR 1044 (42000): Access denied for user 'app_rw'@'10.88.10.%' to database 'campus'
```
* **Password policy**: `validate_password` component, `length=15`, `policy=MEDIUM` (mixed case, digit, special), persisted; app endpoint `/api/admin/check-password` with the same parameters; CI tests in `tests/`. Evidence: MySQL rejects `ERROR 1819 (HY000): Your password does not satisfy the current policy requirements` for a too-short password and for one without a symbol; the endpoint answers `{"ok":false,"min_length":15,"require_symbol":true,"rules":{"min_length":false,…}}` for a short one and `{"ok":true,…}` for a valid one.
* **Backups**: disk snapshots every 4 h (14 days) and `mysqldump` to `gs://…-ops/backups/mysql/` every 2 h (bucket lifecycle deletes after 14 days). Worst-case data loss = time since the last snapshot/dump ≤ 4 h, and replication continuously copies to the second zone: **RPO 4 h is met**. Evidence: the dump timer ran at 10:15, 12:15 and 14:15 UTC (`journalctl -t mysql-backup`: `uploaded backups/mysql/…-20261216T141511Z.sql.gz`).
* **Restore test**: `scripts/restore-test.sh`. Steps: the operator finds the newest dump; the DB VM downloads it with its own service account, restores it into a scratch database `campus_restore`, compares row counts and drops the scratch database. Result (`evidence/restore-test.txt`):

```
restoring backups/mysql/ci-s23069584-6519-db-primary-20261216T141511Z.sql.gz
rows in campus_restore.items: 15373
rows in campus.items:         15373
RESTORE took 1 s (RTO budget 14400 s)
```

Finding: the first attempt failed silently because the DB service account may *read* a backup by name but not *list* the bucket (the IAM condition limits it to `backups/`, and list requests are evaluated on the bucket path). I changed the script (the operator lists with their own identity) and the IAM condition in code (`api.getAttribute("storage.googleapis.com/objectListPrefix",…)`); only the script change was needed for the drill. A 1 s restore is realistic only for this small data set (≈15 k rows).
* **Failover drill**: `scripts/failover-drill.sh` (stop primary, promote replica, move `db.ci-s23069584-6519.internal`, restart pods). Result (`evidence/failover-drill.txt`):

```
T0 15:06:23 stopping primary
promoted: read_only=0
db.ci-s23069584-6519.internal  A  TTL 30  ->  10.88.20.11
deployment "course-feedback" successfully rolled out
RESULT: failover took 108 s  (RTO budget 14400 s)
write test on the new primary: {"title":"after failover","id":15374,…}
```

**Measured RTO = 108 s** (target 4 h). **Data loss = 0 rows**: the restored dump had 15,373 rows, and the first insert on the promoted replica got `id` 15374, so the sequence continued without a gap (the `items before/after: 100` line only counts the API page limit and is not the proof). The drill was run with the primary stopped cleanly and replication lag 0; with a crash under write load the loss would be the replication lag at that moment (asynchronous replication), which stays within the 4 h RPO. Not automated: promotion and DNS change are manual steps, and fail-back means rebuilding the old primary from the new one.
* **Self-hosted vs managed (Cloud SQL)**

| | Self-hosted MySQL on VMs (this project) | Cloud SQL for MySQL |
|---|---|---|
| Backups | I schedule snapshots + dumps and must test restores | automated backups + point-in-time recovery, one click restore |
| Patching | unattended-upgrades for the OS; MySQL minor/major upgrades are my job | maintenance windows managed by Google |
| Failover | manual script (minutes); needs a human | HA configuration fails over automatically (typically about a minute) |
| Monitoring | Ops Agent + custom metrics that I wrote | built in |
| Cost (rough, 24/7) | 2 × e2-small + disks ≈ $30/month | comparable HA instance ≈ $50-100+/month |
| Effort | high; but full control (versions, plugins, tuning, learning value) | low |

Conclusion: for a production service with a small team I would choose Cloud SQL (HA + PITR) because operating a database is where most outages and data loss come from. I would self-host when I need a version/extension Cloud SQL lacks, strict cost control at scale, or portability between clouds. Measured here: failover 108 s by script, restore 1 s for the test data set; Cloud SQL HA would do the failover without a human.

## 8. Identity and secrets

* **Service accounts**: `-k3s` (secrets: `db-app-rw`, `secret-key`, `k3s-token`; bucket `files` objectAdmin + bucket get; read `deploy/` prefix of ops bucket; registry reader; log/metric writer; token creator on itself for signed URLs), `-db` (secrets: `db-*`; write and read `backups/` prefix of ops bucket; log/metric writer), `-ci` (registry writer, IAP tunnel, OS Admin Login on project VMs, impersonation only through Workload Identity Federation from this repository). No keys exist for any of them.
* **Evidence** (`evidence3.txt`, `evidence2.txt`): three service accounts exist (`…-db`, `…-ci`, `…-k3s`); project-level roles are only `logging.logWriter` and `monitoring.metricWriter` for the VM accounts and `compute.osAdminLogin` + `compute.viewer` for CI; everything else is granted on single resources (secrets, buckets with prefix conditions, registry). Seven secrets exist (`db-admin`, `db-app-ro`, `db-app-rw`, `db-monitor`, `db-repl`, `k3s-token`, `secret-key`), one version each.
* **Secret Manager** holds the five DB passwords, `secret-key` (64 chars, app requires ≥ 32) and `k3s-token`. VMs fetch them at boot with the metadata token; the app reads `DB_PASSWORD_FILE` and `SECRET_KEY_FILE` from a Kubernetes Secret mounted with mode 0440 (created at boot from Secret Manager).
* **Nothing secret in git/images/user data/outputs**: `terraform.tfvars` contains no secrets; startup scripts contain only secret *names*; Terraform outputs contain no values; the image has no secrets; gitleaks runs over the full history in CI (job `secret-scan`, green in Figure 8; it first flagged dummy passwords in test files and an accidentally committed `terraform/plan.log`, fixed with `.gitleaks.toml` and `git rm --cached`). Passwords are in the Terraform state (ADR-006), which is a private, versioned bucket. Evidence: `terraform output` in `evidence/evidence2.txt` shows only `app_url`, `lb_ip`, `registry_url`, `ssh_via_iap` and the CI identity names, no secret values.
* **Rotation plan (app_rw, no downtime)**: (1) `terraform apply -replace='module.security.random_password.db["app_rw"]'` writes a new secret *version*; (2) `ALTER USER 'app_rw'@'10.88.10.%' IDENTIFIED BY '<new>'` on the primary, replicates to the replica; (3) refresh the Kubernetes Secret from Secret Manager and `kubectl rollout restart deployment/course-feedback` (rolling, `maxUnavailable: 0`); old pods keep working until replaced because existing connections stay valid. Stretch (not performed in this run; the rotation procedure is documented only).

## 9. Containers and CI/CD

* **Image**: multi-stage Dockerfile, `python:3.12-slim`, non-root UID 10001, HEALTHCHECK, no secrets; registry `ci-s23069584-6519-repo` with **immutable tags** = git SHA and vulnerability scanning on push.
* **Pipeline** (`.github/workflows/ci.yml`): `test` (ruff, pytest) ‖ `secret-scan` (gitleaks, full history) ‖ `iac` (terraform fmt/validate, Trivy config) → `build` (docker build, Trivy image scan fail on CRITICAL, push from `main` only) → `deploy` (IAP + `kubectl set image` + `rollout status`, auto-undo on failure) → smoke test through the LB. Evidence: Figure 8 (green run: `test`, `secret-scan`, `iac`, `build`, `deploy`); earlier runs were blocked by real checks (`terraform fmt -check`, gitleaks, a Trivy/`docker build` error), see §10 and §14 (Figure 8b).
* **Rollback**: `rollback.yml` (undo or deploy a given SHA) and automatic undo in `deploy`; the automatic undo was exercised for real by the failed first deploy (§4, revision 3).
* **CI authentication**: GitHub OIDC → Workload Identity Federation → service account `-ci`; the provider accepts only this repository (`attribute_condition`); no JSON keys in GitHub secrets.

## 10. Security checks, findings table

| Check | Tool | Finding | Severity | Status (fixed / accepted + why) |
|---|---|---|---|---|
| Secret scan | gitleaks (CI, full history) | first run: false positives on dummy passwords in tests and the committed `plan.log`; after the fix: 0 findings | low | fixed (allowlist for test paths; log removed and ignored) |
| Secret scan, evidence logs | gitleaks (CI) | after the evidence files were committed, 2 hits in `evidence/destroy.log` (`generic-api-key`): lines `secret_id = "REDACTED" -> null` printed by `terraform destroy`; the value is already masked, so no real secret | low | accepted as false positive (allowlist `^evidence/` in `.gitleaks.toml`; all evidence files were also scanned by hand for keys, tokens and signatures before the commit) |
| Image scan | Trivy (CI, fail on CRITICAL) | build job passed, so no CRITICAL finding in the pushed image | info | fixed / none open |
| IaC scan | Trivy config (CI, fail on CRITICAL) | job passed (no CRITICAL); known lower items: no customer-managed encryption keys (ADR-007), project-wide `cloud-platform` scope on VMs (real permissions are limited by IAM) | medium | accepted (cost and complexity for a lab; IAM is the real limit) |
| Password policy | DB + app + CI test | weak passwords rejected in MySQL and endpoint; CI test `tests/test_variant.py` | info | fixed |
| Network review | manual + `db-security.txt` | DB port unreachable from outside; see §3 table, no 0.0.0.0/0 inbound except the LB path | low | accepted |
| Storage review | manual | both buckets: public access prevention enforced, uniform access, versioning | low | fixed |
| IAM review | manual | CI account has OS Admin Login on project VMs (broad); accepted for a single-purpose lab project (ADR-008) | medium | accepted |
| TLS | manual | self-signed certificate, browser warning (ADR-005) | low | accepted |

## 11. Infrastructure as Code

* **Structure**: `terraform/` root (`main.tf`, `variables.tf`, `terraform.tfvars`, `outputs.tf`, `versions.tf`) and `modules/{security,storage,network,database,cluster,loadbalancer,monitoring}`; startup scripts in `terraform/scripts`; Kubernetes objects in `k8s/*.yaml` (uploaded to the ops bucket by Terraform and applied at server boot; image updates by CI).
* **State**: GCS backend (`ci-s23069584-6519-tfstate`), versioned, private, public access prevented; GCS backend provides state locking.
* **CI**: `terraform fmt -check -recursive` and `terraform validate` on every push.
* **Reproducibility**: Evidence: `terraform apply` from an empty project created the whole platform (§14 lists what had to be fixed in the first run); the destroy output is in §13. Timed `terraform destroy`: **13 min 10 s** (136 resources, 17 Dec 2026). **Rebuild from the empty project (17 Dec 2026, UTC)**: `terraform apply` (`evidence/apply.log`) started 07:11 and stopped after **1 min 35 s** with `Error 409` on the Workload Identity Pool; after the manual fix below, the second `terraform apply` (`evidence/apply2.log`) finished at 07:23:35 after **4 min 28 s** (`Apply complete! Resources: 21 added, 2 changed, 0 destroyed`). Terraform time in total: **about 6 min**. The site answered `/readyz` = 200 for the first time at **07:37:47**, i.e. **about 26 min after the start**, because three things needed a manual step (see §14): the soft-deleted Workload Identity Pool, a first-boot race in the k3s server script, and the first image. All three are now understood, and the second is fixed in code.
* **Evidence**: `terraform state list` = **137 resources**; `terraform fmt -check -recursive` ok; `terraform validate` "Success! The configuration is valid." (`evidence3.txt`); `terraform fmt`/`validate` also run in CI (Figure 8).
* All variant values live in `terraform/terraform.tfvars`.

## 12. Monitoring and logging

* **Dashboard** `ci-s23069584-6519 platform` (12 charts): LB requests by class, 5xx per minute, p95 latency; node CPU and memory; ready pods, HPA replicas, pod restarts, ready nodes (custom metrics published by the k3s server every minute); MySQL replication lag, connections, DB disk used. Figure 4.
* **Alerts (5)**: CPU > 80 %; LB 5xx > 10 per minute; p95 latency > 1 s; DB disk > 80 %; replication lag > 300 s. Notification channel: email (Figure 9: the five policies). Evidence: during the load tests the policies fired and **recovered** by e-mail (Figure 6 and 6b: latency firing 16:40 UTC, recovered after 3 min 59 s; CPU firing 13:10 UTC, recovered after 2 min 6 s): **LB p95 latency > 1 s** (value 16,515 ms), **VM CPU > 80 %** (agent `1d69` 96 %, agent `3xsx` 81 %) and **5xx > 10 per minute** (recovered, last value 8). Figure 5 is the 5xx incident (peak ≈ 45 requests per minute at 18:50 local time, threshold 10); Figure 9 the five policies, all enabled. Note: the console kept the 5xx incident listed as open for hours after the traffic stopped (an incident of this type stays open until it is closed manually or new data arrives); the Alerting overview in the demo video still shows it, which is why the 5xx recovery is evidenced by the metric dropping below the threshold (last value 8) and not by a closed incident.
* **Logs**: Ops Agent ships pod JSON logs (`/var/log/pods/app_*`, parsed so `request_id` is a field) and the MySQL error log to Cloud Logging; LB request logging is on. Saved query to follow one request: `jsonPayload.request_id="<id>"` (app side) next to the LB log entry for the same time and path. Figure 7.

## 13. High availability, Well-Architected and cost

* **Zone-failure drill**: see §4: zone b drained, 25/25 readiness probes answered 200 through the LB, replacement pod running in 70 s; weakness: all pods on one node afterwards.
* **Well-Architected review**
  * *Operational excellence*: everything is code; instance templates boot unattended; scripts for every drill; dashboards and alerts as code; every drill is a script whose output is saved in `evidence/`.
  * *Security*: private VMs, no public SSH, service-account based firewall chaining plus a policy layer, least-privilege IAM, secrets only in Secret Manager, WIF instead of keys, scans in CI.
  * *Reliability*: two zones for nodes and DB, MIG auto-healing, replica + snapshots + dumps, rolling updates with `maxUnavailable: 0`, PDB; known weakness: single k3s server (ADR-002).
  * *Performance efficiency*: HPA + MIG autoscaler tuned for spiky traffic, signed URLs offload file downloads from the app, LB close to users. Measured: p95 4.68 s under the 150-user spike (target 1 s was missed), median 198 ms.
  * *Cost optimization*: e2-small, one NAT, Private Google Access, lifecycle rules, build → test → destroy.
  * *Sustainability*: autoscaling and teardown mean no idle capacity; one region; small instances.
* **Cost**:
  * Google Cloud Pricing Calculator estimate for running 24/7 for one month (Figure 10, us-central1, 16 Dec 2026): **$93.62 per month** = Compute Engine $66.15 (5 × e2-small for 730 h each, i.e. 3,650 instance-hours, with 10 GB balanced boot disks) + global external load balancer $18.27 (2 forwarding rules) + Cloud NAT $9.21 (1 gateway, 5 VMs, 10 GiB). Not in the calculator run: the two 10 GB DB data disks (≈ $2), buckets, Secret Manager and DNS (≈ $2), so the realistic total is about **$98 per month**. The agent group can grow to 4 nodes under load, which adds about $12 per extra e2-small. This is far above the $15 cap, so the platform is only run for tests (≈ $0.13 per hour).
  * Actual spend for the project period (Figure 11, 11c; Billing report 2-16 Dec 2026, by SKU): **$4.40 in total**, fully covered by the free-trial credit (nothing was charged to a card). The largest item is **Container Images Scanned $2.86 (65 %)** (Artifact Registry vulnerability scanning on every pushed image), then E2 instance core $0.49, E2 instance RAM $0.26, load-balancer forwarding rule $0.21, balanced PD $0.16, Cloud NAT data $0.11, and small Network Intelligence Center items (about $0.25 together) plus NAT uptime $0.06. That is below the $15 cap. The estimate of §13 (about $98 per month, roughly $0.13 per hour) matches the order of magnitude: the compute-related items (VMs, LB, disks, NAT) are about $1.3 for the ~7 h the platform ran, and scanning is the surprise.
  * Budget alert at $15: Figure 12 shows budget `budget-15` (monthly, project `ci-s23069584-6519-lab`, alerts at 50/90/100 %, spend $0.02 of $15.00). The live budget was created in the console; the same budget is defined in Terraform (`google_billing_budget` in `modules/monitoring`) and is switched on by setting `billing_account_id`, which is empty in the public `terraform.tfvars` because a billing account id should not be published.
  * Optimizations (≥ 3): (1) single Cloud NAT (ADR-001); (2) e2-small instead of larger types, min 2 agents and max 4; (3) destroy after tests / scale-to-zero schedule; (4) bucket lifecycle to NEARLINE and expiry of old versions; (5) drop the port-80 forwarding rule (saves ≈ $9/month) if redirect is not needed; (6) turn off Artifact Registry vulnerability scanning, which was 65 % of the real bill ($2.86 of $4.40), because CI already scans every image with Trivy and fails on CRITICAL findings (found only in the billing report, applied as a recommendation).
* **Teardown proof** (17 Dec 2026, after the demo video was recorded): `terraform destroy` removed the platform (`evidence/destroy.log`: `Destroy complete! Resources: 136 destroyed.`, wall time **13 min 10 s**; the state listed 137 entries, one of which is a data source and not a resource). Afterwards, `gcloud` listings in project `ci-s23069584-6519-lab` (`evidence/teardown-proof.txt`):

```
### gcloud compute instances list            Listed 0 items.
### gcloud compute disks list                Listed 0 items.
### gcloud compute addresses list            Listed 0 items.
### gcloud compute forwarding-rules list     Listed 0 items.
### gcloud compute networks list             only the project's built-in "default" network (auto mode, not created by Terraform)
### gcloud storage buckets list              only ci-s23069584-6519-tfstate (the Terraform state bucket, created outside Terraform on purpose; contains no compute resources)
### gcloud secrets list                      Listed 0 items.
### gcloud artifacts repositories list       Listed 0 items.
### gcloud dns managed-zones list            Listed 0 items.
```

No VM, disk, address, load balancer, secret, registry or DNS zone is left, so nothing keeps billing. The state bucket costs a few cents per month and holds the (now empty) state needed for the rebuild.
* **Demo video contents** (recorded on the live platform before teardown, 8 min 17 s, screen only, no narration):

| Time | What is shown |
|---|---|
| 0:00 | Site through the HTTPS load balancer: `/healthz` and `/readyz` return `{"status":"ok"}` |
| 0:40 | Cloud Shell: `/`, `/healthz`, `/readyz` through the LB all HTTP 200 |
| 1:00 | `kubectl get nodes` (nodes in two zones), `get pods -o wide` (two app pods on different nodes), `get hpa` (2 to 8, CPU 50 %) |
| 1:30 | Drill 1, `pod-kill`: a pod is deleted, probes stay at 200, Deployment recreates it |
| 3:00 | Drill 2, `node-kill`: a node VM is deleted, a few failed probes (~30 s, see §4), then 200 again while the MIG recreates the VM |
| 4:30 | Nodes after the drill: replacement VM appears |
| 5:30 | Monitoring dashboard `ci-s23069584-6519 platform`: requests, 5xx, p95 latency, CPU (alert 80 %) |
| 6:00 | Alerting: 5 policies, the 5xx alert firing; policy details |
| 7:00 | GitHub Actions: run history and the green run #13 with test, secret scan, IaC, build, deploy |
| 8:00 | Compute Engine VM list (the DB primary stopped after the failover drill, the replica serves) |

## 14. Reflection

* Hardest problem: **cluster DNS on autoscaled nodes**. The pods crash-looped after the first deploy: `db.ci-s23069584-6519.internal` and `metadata.google.internal` did not resolve inside pods, then even cluster names failed with "Temporary failure in name resolution". Two causes: (1) CoreDNS had no forwarder for the private Cloud DNS zone (fixed with a `coredns-custom` ConfigMap forwarding to `169.254.169.254`); (2) CoreDNS had been scheduled on an autoscaled agent that the MIG later deleted, so DNS died with that VM (fixed by pinning CoreDNS to the stable server node). Related hardening found by the drills: stale `NotReady` node objects pile up when the MIG deletes VMs (the server now prunes nodes that are `NotReady` for more than 10 minutes), pods tolerate `not-ready` for only 30 s so they move quickly, and stateful VMs (k3s server, DB) ignore instance-template changes so they are never recreated by accident.
* **Finding from the node-kill drill (found by checking after the drill, not by the drill output)**: the MIG created the replacement VM by itself and users saw no failure (0 non-200 answers), but the replacement `agent-lrfq` stayed `Unhealthy` in the MIG (Figure 3) and the old node object was `NotReady`. The k3s-agent log on the new VM repeated `Node password rejected, duplicate hostname or contents of '/etc/rancher/node/password' may not match server node-passwd entry`. Cause: the MIG recreates a VM under the **same name**; the k3s server keeps a per-node secret `<node>.node-password.k3s` in `kube-system` and refuses a new VM with the same name and a new password. My stale-node cleanup removed the node object but not that secret. Fix applied by hand (`kubectl -n kube-system delete secret …lrfq.node-password.k3s` and delete the node): the node became `Ready` 30 seconds later. Fix in code: the cleanup in `k3s-server.sh.tftpl` now deletes the secret together with the node. Consequence for the drill table in §4: the site stayed up because two other paths (server node, zone-b node) carried the traffic, but capacity of the pool had silently shrunk until the fix, which is why a self-healing test must check that the replacement *rejoins*, not only that the site answers.
* **Findings from the destroy → apply rebuild (the reproducibility test)**: (1) **GCP keeps a deleted Workload Identity Pool for 30 days** (soft delete), so re-creating the same pool id fails with `Error 409: Requested entity already exists`. Fix used: `gcloud iam workload-identity-pools undelete` for the pool and the provider, then `terraform import` of both, then `terraform apply`. For repeated rebuilds in one project the pool id should carry a suffix or the pool should be left out of destroy. (2) **First-boot race in the k3s server startup script**: right after `kubectl create namespace app` the script patched the `default` ServiceAccount, which Kubernetes creates a moment later; `NotFound` + `set -e` stopped the script before the Deployment was created, so the LB answered 404 then 503 (`no healthy upstream`). The same boot had worked in the first build by timing luck. Fix: the script now waits until the ServiceAccount exists (`terraform/scripts/k3s-server.sh.tftpl`); on the running server I re-ran the startup script (`google_metadata_script_runner startup`), which finished with `k3s server bootstrap finished`. (3) The registry is recreated empty, so the Deployment starts with the placeholder tag `bootstrap` (`ErrImagePull`) until CI deploys a real image; re-running the failed `deploy` job fixed it. A re-run of the `build` job for a commit whose image already exists failed with `cannot update tag ... tag immutability`: the registry rejects overwriting a tag, which is the intended behaviour of immutable tags, but the "skip when the tag exists" check did not catch it. After these steps the cluster was healthy: 4 nodes Ready, 2 app pods Running on two different agents, HPA `cpu: 7%/50%`, image = the git-SHA tag built by CI.
* Other defects found and fixed while building: MySQL listened on `127.0.0.1` because my config drop-in was read before the distribution file (renamed `99-ci.cnf` → `zz-ci.cnf`); k3s startup script stopped because a manifests directory did not exist; DB service account could not list backups (§7); the CI deploy was made safe by readiness-gated rollout with automatic undo.
* What I would do differently: three k3s servers with an external datastore, a domain with a managed certificate, automated DB failover, an in-cluster Prometheus for app RED metrics; bigger nodes than `e2-small` and a higher minimum for the spike (p95 missed the 1 s target), `topologySpreadConstraints` that really spread pods when nodes are available, and a lower HPA scale-up delay.
* Sources and tools: k3s documentation, Terraform Google provider documentation, MySQL 8.0 reference (replication, `validate_password`), Google Cloud documentation (IAP, Workload Identity Federation, Load Balancing), course materials. I used Claude (Anthropic's AI assistant, in the claude.ai chat) as a guide and code generator, and I say so openly. Claude wrote the first versions of the Terraform modules, startup scripts, Kubernetes manifests, CI workflow, drill scripts and the report text for my variant, and told me step by step what to do. I executed every command myself in my own GCP project (Cloud Shell), created the accounts and settings, pasted the real outputs and screenshots back, and the failures listed above were debugged together in that loop (CoreDNS, image-pull token expiry, node password, backup permissions). I collected all the evidence, recorded the demo video and ran the destroy. I am preparing to explain every file in the repository myself at the defence.

## Appendix: figures

**Figure 1.** VM list: all names carry the prefix; no external IP; `db-primary` is stopped after the failover drill.

![](screens/01-vms.png)

**Figure 2.** Architecture (exported from the Mermaid diagram in `README.md`).

![](screens/02-architecture.png)

**Figure 3.** Managed instance group `…k3s-agents`: autoscaling on (min 2, max 4), spread over two zones, template `…k3s-agent-2026121609…`, health check `…node-hc`. At the time of the screenshot (about 18 minutes after the node-kill drill replaced `agent-lrfq`) one instance is healthy and the replacement `lrfq` is still reported unhealthy; see the note in §14.

![](screens/03-mig.png)

**Figure 4.** Dashboard `ci-s23069584-6519 platform`, last 6 hours (local time UTC+5; two load-test spikes around 18:00 and 19:00). Top: requests by class, 5xx per minute, p95 latency (peak ≈ 15-20 s), node CPU, memory, ready pods (up to 8).

![](screens/04a-dashboard-1.png)

Bottom: HPA replicas (2 → 8 → 2), pod restarts, ready nodes, MySQL replication lag (0 s). MySQL connections and DB disk show "No data" because those metrics were not published in this window (known gap).

![](screens/04b-dashboard-2.png)

**Figure 5.** Alert incident "LB 5xx responses per minute > 10" with the related load-balancer log lines.

![](screens/05-incident-5xx.png)

**Figure 6.** Alert e-mails during the load test: CPU policy firing at 13:08 UTC (instance `agent-lrfq`, utilisation 1.67 against the 0.8 threshold) and p95 latency policy firing at 13:12 UTC (11,524 ms against 1,000 ms).

![](screens/06a-alert-email-cpu.png)

![](screens/06b-alert-email-latency.png)

**Figure 6b (firing → recovered).** The same policies also sent the *recovered* e-mails. Latency: firing at 16:40 UTC (p95 3,168 ms against 1,000 ms), recovered after 3 min 59 s (value 1.38 ms).

![](screens/06c-latency-firing-1640.png)

![](screens/06d-latency-recovered.png)

CPU: firing at 13:10 UTC (instance `k3s-agent-1d69`, utilisation 0.886 against 0.8), recovered after 2 min 6 s (0.759).

![](screens/06e-cpu-firing-1310.png)

![](screens/06f-cpu-recovered.png)

**Figure 7.** Logs Explorer: the application's structured JSON logs reach Cloud Logging (120,993 entries in 12 hours, query `resource.type="gce_instance" AND jsonPayload.request_id:*`). Every entry is one request with `method`, `path`, `status`, `duration_ms` and a `request_id`; one id can be searched alone with `jsonPayload.request_id="<id>"` to follow a single request.

![](screens/07-logs-request-id.png)

**Figure 8.** GitHub Actions run #13 (commit 17690c6): all five jobs green (`test` 21 s, `secret-scan` 8 s with "No leaks detected", `iac` 22 s, `build` 1 m 37 s, `deploy` 50 s), total 2 m 59 s.

![](screens/08-ci-green-run13.png)

**Figure 8d.** CI run #18 after the rebuild (commit 76a5143): `test`, `secret-scan` ("No leaks detected"), `iac`, `build` and `deploy` all green in 55 s on the freshly rebuilt platform (the first attempt failed only because the smoke test still pointed at the old load-balancer IP in the repository variable `LB_IP`; after updating it to the new IP `136.82.52.209` the pipeline passed).

![](screens/08d-ci-green-after-rebuild.png)

**Figure 8c.** History of the 13 runs: red runs were real failures stopped by the checks (formatting, gitleaks, Trivy/docker, missing manifests directory, CoreDNS rollout, pull-secret expiry), green runs followed each fix.

![](screens/08c-ci-run-history.png)

**Figure 8b.** Log of the `deploy` job of run #12 (commit 5701a69): the rollout stayed at "1 out of 2 new replicas have been updated", `error: timed out waiting for the condition`, then `rollout failed -> rolling back` and `deployment.apps/course-feedback rolled back`. The two old pods kept serving (`/readyz` returned 200 afterwards, pods 31 min old, no restarts), so users saw no outage.

![](screens/08b-deploy-rollback-log.png)

**Figure 9.** Alerting overview: the five policies (replication lag, CPU, p95 latency, 5xx, DB disk), all enabled.

![](screens/09-alerting-policies.png)

**Figure 10.** Google Cloud Pricing Calculator, 24/7 for one month: total $93.62 per month ($1,123.49 per year). Compute Engine (5 × e2-small, 3,650 hours), load balancer, NAT.

![](screens/10a-pricing-top.png)

![](screens/10b-pricing-networking.png)

**Figure 11.** Billing: cost summary and report by service (Free Trial, credit $298.20 of $300 remaining).

![](screens/11a-billing-overview.png)

![](screens/11b-billing-report.png)

**Figure 11c.** Billing, live costs by SKU, 2-16 Dec 2026: actual $4.40, of which Container Images Scanned $2.86.

![](screens/11c-billing-sku.png)

**Figure 12.** Budget `budget-15`: $0.02 of $15.00.

![](screens/12-budget.png)
