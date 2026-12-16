############################################
# Subnet plan (all carved from the variant CIDR 10.88.0.0/16)
#   public 10.88.0.0/24   LB frontends / NAT live here logically (GCP LB + NAT are not in a subnet)
#   app    10.88.10.0/24  k3s server + agents (private, regional subnet, VMs in 2 zones)
#   db     10.88.20.0/24  MySQL primary (zone a) + replica (zone b) (private)
############################################
locals {
  cidr = {
    public = cidrsubnet(var.vpc_cidr, 8, 0)
    app    = cidrsubnet(var.vpc_cidr, 8, 10)
    db     = cidrsubnet(var.vpc_cidr, 8, 20)
  }
  gfe_ranges = ["130.211.0.0/22", "35.191.0.0/16"] # Google front ends / health checkers
  iap_range  = "35.235.240.0/20"                   # Identity-Aware Proxy TCP forwarding
}

resource "google_compute_network" "vpc" {
  name                                      = "${var.prefix}-vpc"
  auto_create_subnetworks                   = false
  routing_mode                              = "REGIONAL"
  network_firewall_policy_enforcement_order = "BEFORE_CLASSIC_FIREWALL" # policy layer first, then VPC rules
}

resource "google_compute_subnetwork" "tier" {
  for_each                 = local.cidr
  name                     = "${var.prefix}-${each.key}"
  region                   = var.region
  network                  = google_compute_network.vpc.id
  ip_cidr_range            = each.value
  private_ip_google_access = true # Secret Manager / GCS / registry without NAT
}

############################################
# Egress for private tiers: ONE Cloud NAT for both zones (ADR-001: cost vs. zone independence)
############################################
resource "google_compute_router" "r" {
  name    = "${var.prefix}-router"
  region  = var.region
  network = google_compute_network.vpc.id
}

resource "google_compute_router_nat" "nat" {
  name                               = "${var.prefix}-nat"
  router                             = google_compute_router.r.name
  region                             = var.region
  nat_ip_allocate_option             = "AUTO_ONLY"
  source_subnetwork_ip_ranges_to_nat = "LIST_OF_SUBNETWORKS"

  dynamic "subnetwork" {
    for_each = ["app", "db"]
    content {
      name                    = google_compute_subnetwork.tier[subnetwork.value].id
      source_ip_ranges_to_nat = ["ALL_IP_RANGES"]
    }
  }

  log_config {
    enable = true
    filter = "ERRORS_ONLY"
  }
}

############################################
# Stable private addresses (inside the subnets)
############################################
resource "google_compute_address" "k3s_server" {
  name         = "${var.prefix}-k3s-server-ip"
  region       = var.region
  subnetwork   = google_compute_subnetwork.tier["app"].id
  address_type = "INTERNAL"
  address      = cidrhost(local.cidr.app, 10)
}

resource "google_compute_address" "db_primary" {
  name         = "${var.prefix}-db-primary-ip"
  region       = var.region
  subnetwork   = google_compute_subnetwork.tier["db"].id
  address_type = "INTERNAL"
  address      = cidrhost(local.cidr.db, 10)
}

resource "google_compute_address" "db_replica" {
  name         = "${var.prefix}-db-replica-ip"
  region       = var.region
  subnetwork   = google_compute_subnetwork.tier["db"].id
  address_type = "INTERNAL"
  address      = cidrhost(local.cidr.db, 11)
}

############################################
# Private DNS: the app connects to db.<prefix>.internal; failover = move this A record
############################################
resource "google_dns_managed_zone" "internal" {
  name          = "${var.prefix}-internal"
  dns_name      = "${var.prefix}.internal."
  visibility    = "private"
  force_destroy = true

  private_visibility_config {
    networks {
      network_url = google_compute_network.vpc.id
    }
  }
}

############################################
# Layer 2: network firewall policy (evaluated BEFORE the VPC rules)
############################################
resource "google_compute_network_firewall_policy" "guard" {
  name        = "${var.prefix}-guard"
  description = "Deny-by-default guard rails in front of the VPC firewall rules"
}

resource "google_compute_network_firewall_policy_association" "guard" {
  name              = "${var.prefix}-guard-assoc"
  attachment_target = google_compute_network.vpc.id
  firewall_policy   = google_compute_network_firewall_policy.guard.name
}

# SSH: only from IAP; the internet can never reach port 22
resource "google_compute_network_firewall_policy_rule" "ssh_iap_pass" {
  firewall_policy = google_compute_network_firewall_policy.guard.name
  priority        = 90
  direction       = "INGRESS"
  action          = "goto_next"
  match {
    src_ip_ranges = [local.iap_range]
    layer4_configs {
      ip_protocol = "tcp"
      ports       = ["22"]
    }
  }
}

resource "google_compute_network_firewall_policy_rule" "ssh_deny" {
  firewall_policy = google_compute_network_firewall_policy.guard.name
  priority        = 100
  direction       = "INGRESS"
  action          = "deny"
  enable_logging  = true
  match {
    src_ip_ranges = ["0.0.0.0/0"]
    layer4_configs {
      ip_protocol = "tcp"
      ports       = ["22"]
    }
  }
}

# Database port: only from the app and db subnets; denied from the internet and from the public tier
resource "google_compute_network_firewall_policy_rule" "db_internal_pass" {
  firewall_policy = google_compute_network_firewall_policy.guard.name
  priority        = 150
  direction       = "INGRESS"
  action          = "goto_next"
  match {
    src_ip_ranges = [local.cidr.app, local.cidr.db]
    layer4_configs {
      ip_protocol = "tcp"
      ports       = ["3306"]
    }
  }
}

resource "google_compute_network_firewall_policy_rule" "db_deny" {
  firewall_policy = google_compute_network_firewall_policy.guard.name
  priority        = 200
  direction       = "INGRESS"
  action          = "deny"
  enable_logging  = true
  match {
    src_ip_ranges = ["0.0.0.0/0"]
    layer4_configs {
      ip_protocol = "tcp"
      ports       = ["3306"]
    }
  }
}

resource "google_compute_network_firewall_policy_rule" "next" {
  firewall_policy = google_compute_network_firewall_policy.guard.name
  priority        = 10000
  direction       = "INGRESS"
  action          = "goto_next"
  match {
    src_ip_ranges = ["0.0.0.0/0"]
    layer4_configs {
      ip_protocol = "all"
    }
  }
}

############################################
# Layer 1: VPC firewall rules. Chaining is by SERVICE ACCOUNT identity, not by CIDR.
############################################
resource "google_compute_firewall" "lb_to_nodes" {
  name                    = "${var.prefix}-allow-lb-to-nodes"
  network                 = google_compute_network.vpc.name
  direction               = "INGRESS"
  priority                = 1000
  source_ranges           = local.gfe_ranges # LB + health checks, the only internet-facing path
  target_service_accounts = [var.k3s_sa_email]
  allow {
    protocol = "tcp"
    ports    = ["30080", "10250"] # Traefik NodePort (LB + health check) and kubelet (MIG auto-healing TCP check)
  }
}

resource "google_compute_firewall" "k3s_internal" {
  name                    = "${var.prefix}-allow-k3s-internal"
  network                 = google_compute_network.vpc.name
  direction               = "INGRESS"
  priority                = 1000
  source_service_accounts = [var.k3s_sa_email]
  target_service_accounts = [var.k3s_sa_email]
  allow {
    protocol = "tcp"
    ports    = ["6443", "10250", "30000-32767"]
  }
  allow {
    protocol = "udp"
    ports    = ["8472"] # flannel VXLAN
  }
  allow {
    protocol = "icmp"
  }
}

resource "google_compute_firewall" "app_to_db" {
  name                    = "${var.prefix}-allow-app-to-db"
  network                 = google_compute_network.vpc.name
  direction               = "INGRESS"
  priority                = 1000
  source_service_accounts = [var.k3s_sa_email]
  target_service_accounts = [var.db_sa_email]
  allow {
    protocol = "tcp"
    ports    = ["3306"]
  }
}

resource "google_compute_firewall" "db_replication" {
  name                    = "${var.prefix}-allow-db-replication"
  network                 = google_compute_network.vpc.name
  direction               = "INGRESS"
  priority                = 1000
  source_service_accounts = [var.db_sa_email]
  target_service_accounts = [var.db_sa_email]
  allow {
    protocol = "tcp"
    ports    = ["3306"]
  }
}

resource "google_compute_firewall" "iap_ssh" {
  name                    = "${var.prefix}-allow-iap-ssh"
  network                 = google_compute_network.vpc.name
  direction               = "INGRESS"
  priority                = 1000
  source_ranges           = [local.iap_range]
  target_service_accounts = [var.k3s_sa_email, var.db_sa_email]
  allow {
    protocol = "tcp"
    ports    = ["22"]
  }
}

resource "google_compute_firewall" "deny_all_ingress" {
  name          = "${var.prefix}-deny-all-ingress"
  network       = google_compute_network.vpc.name
  direction     = "INGRESS"
  priority      = 65000
  source_ranges = ["0.0.0.0/0"]
  deny {
    protocol = "all"
  }
  log_config {
    metadata = "EXCLUDE_ALL_METADATA"
  }
}
