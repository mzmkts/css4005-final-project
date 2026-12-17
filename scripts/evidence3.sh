#!/bin/bash
# Third evidence pass (run BEFORE terraform destroy): network, IAM, LB, bucket JSON, workload details, terraform state.
source "$(dirname "$0")/env.sh"
h() { echo; echo "### $*"; }
h "subnets (3 tiers, variant CIDR 10.88.0.0/16)"
gcloud compute networks subnets list --filter="network~$PREFIX" --format='table(name,region.basename(),ipCidrRange,privateIpGoogleAccess,purpose)' 2>&1
h "routes"
gcloud compute routes list --filter="network~$PREFIX" --format='table(name,destRange,nextHopGateway.basename(),nextHopInstance.basename(),priority)' 2>&1
h "cloud NAT"
gcloud compute routers nats list --router "$PREFIX-router" --region "$REGION" --format='table(name,natIpAllocateOption,sourceSubnetworkIpRangesToNat)' 2>&1
h "second layer: network firewall policy rules (deny-by-default guard)"
gcloud compute network-firewall-policies rules list --firewall-policy "$PREFIX-guard" --global-firewall-policy --format='table(priority,action,direction,match.srcIpRanges.list():label=SRC,match.destIpRanges.list():label=DST,match.layer4Configs[0].ports.list():label=PORTS)' 2>&1
h "service accounts and their project roles (least privilege)"
gcloud iam service-accounts list --format='table(email,displayName)' 2>&1 | grep -e "$PREFIX" -e EMAIL
gcloud projects get-iam-policy "$PROJECT_ID" --flatten='bindings[].members' --filter="bindings.members~$PREFIX" --format='table(bindings.members,bindings.role)' 2>&1
h "secrets (names only) and a version count"
for s in $(gcloud secrets list --format='value(name.basename())' 2>&1); do echo "$s  versions=$(gcloud secrets versions list $s --format='value(name)' 2>/dev/null | wc -l)"; done
h "load balancer: forwarding rules, url map, backend, health check, certificate"
gcloud compute forwarding-rules list --format='table(name,IPAddress,portRange,target.basename())' 2>&1
gcloud compute url-maps list --format='table(name,defaultService.basename())' 2>&1
gcloud compute backend-services describe "$PREFIX-backend" --global --format='yaml(name,protocol,port,portName,loadBalancingScheme,backends[].group.basename(),healthChecks[].basename(),logConfig)' 2>&1
gcloud compute health-checks list --format='table(name,type,httpHealthCheck.requestPath,httpHealthCheck.port,tcpHealthCheck.port)' 2>&1
gcloud compute ssl-certificates list --format='table(name,type,expireTime)' 2>&1
h "bucket JSON: files bucket (versioning, lifecycle, BPA, encryption)"
gcloud storage buckets describe "gs://$PREFIX-files" --format=json 2>&1 | jq '{name,location,versioning,lifecycle_config:.lifecycle_config,public_access_prevention,uniform_bucket_level_access,default_kms_key}' 2>&1
h "bucket JSON: ops bucket (backups lifecycle 14 d)"
gcloud storage buckets describe "gs://$PREFIX-ops" --format=json 2>&1 | jq '{name,versioning,lifecycle_config:.lifecycle_config,public_access_prevention}' 2>&1
h "artifact registry images (immutable tags)"
gcloud artifacts repositories describe "$PREFIX-repo" --location "$REGION" --format='yaml(name,format,dockerConfig)' 2>&1
gcloud artifacts docker images list "$REGION-docker.pkg.dev/$PROJECT_ID/$PREFIX-repo" --include-tags --format='table(package.basename(),tags,createTime)' 2>&1 | head -12
h "workload: deployment template (requests, limits, probes, security context)"
kube -n app describe deployment course-feedback 2>&1 | sed -n '/Pod Template/,/Conditions/p' | head -60
h "workload: service, ingress, pdb, networkpolicy, hpa, topology spread"
kube -n app get svc,ingress,pdb,networkpolicy,hpa 2>&1
kube -n app get deployment course-feedback -o jsonpath='{.spec.template.spec.topologySpreadConstraints}' 2>&1; echo
h "cluster now"
kube get nodes -L topology.kubernetes.io/zone 2>&1
kube -n app get pods -o wide 2>&1
h "terraform: state size, fmt, validate"
( cd "$(dirname "$0")/../terraform" && echo "resources in state: $(terraform state list 2>/dev/null | wc -l)"; terraform fmt -check -recursive && echo "fmt: ok"; terraform validate -no-color 2>&1 | head -3 )
