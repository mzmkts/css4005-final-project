locals {
  labels = {
    project = var.prefix # variant: "Project" tag/label on every resource
    course  = "css4005"
  }

  apis = [
    "compute.googleapis.com",
    "iam.googleapis.com",
    "iamcredentials.googleapis.com",
    "sts.googleapis.com",
    "cloudresourcemanager.googleapis.com",
    "serviceusage.googleapis.com",
    "secretmanager.googleapis.com",
    "artifactregistry.googleapis.com",
    "containerscanning.googleapis.com", # vulnerability scan on push
    "dns.googleapis.com",
    "iap.googleapis.com",
    "oslogin.googleapis.com",
    "logging.googleapis.com",
    "monitoring.googleapis.com",
    "billingbudgets.googleapis.com",
    "cloudbilling.googleapis.com",
  ]

  manifest_files = sort(tolist(fileset("${path.root}/../k8s", "*.yaml")))
}

resource "google_project_service" "apis" {
  for_each           = toset(local.apis)
  service            = each.value
  disable_on_destroy = false
}

module "security" {
  source              = "./modules/security"
  prefix              = var.prefix
  region              = var.region
  project_id          = var.project_id
  password_min_length = var.password_min_length
  github_repo         = var.github_repo
  labels              = local.labels
  depends_on          = [google_project_service.apis]
}

module "storage" {
  source                = "./modules/storage"
  prefix                = var.prefix
  region                = var.region
  k3s_sa_email          = module.security.k3s_sa_email
  db_sa_email           = module.security.db_sa_email
  backup_retention_days = var.backup_retention_days
  manifests_dir         = "${path.root}/../k8s"
  labels                = local.labels
}

module "network" {
  source       = "./modules/network"
  prefix       = var.prefix
  region       = var.region
  vpc_cidr     = var.vpc_cidr
  k3s_sa_email = module.security.k3s_sa_email
  db_sa_email  = module.security.db_sa_email
  depends_on   = [google_project_service.apis]
}

module "database" {
  source                = "./modules/database"
  prefix                = var.prefix
  project_id            = var.project_id
  region                = var.region
  zones                 = var.zones
  machine_type          = var.db_machine_type
  subnet_id             = module.network.subnet_ids["db"]
  app_cidr              = module.network.subnet_cidrs["app"]
  db_cidr               = module.network.subnet_cidrs["db"]
  primary_ip            = module.network.db_primary_ip
  replica_ip            = module.network.db_replica_ip
  sa_email              = module.security.db_sa_email
  ops_bucket            = module.storage.ops_bucket
  rpo_hours             = var.rpo_hours
  backup_retention_days = var.backup_retention_days
  password_min_length   = var.password_min_length
  dns_zone              = module.network.dns_zone
  db_dns_name           = module.network.db_dns_name
  startup_script_path   = "${path.root}/scripts/db-startup.sh.tftpl"
  labels                = local.labels
  depends_on            = [module.security, module.storage]
}

module "cluster" {
  source                  = "./modules/cluster"
  prefix                  = var.prefix
  project_id              = var.project_id
  region                  = var.region
  zones                   = var.zones
  subnet_id               = module.network.subnet_ids["app"]
  server_ip               = module.network.k3s_server_ip
  sa_email                = module.security.k3s_sa_email
  server_machine_type     = var.server_machine_type
  agent_machine_type      = var.agent_machine_type
  agent_min               = var.agent_min
  agent_max               = var.agent_max
  traffic_pattern         = var.traffic_pattern
  ops_bucket              = module.storage.ops_bucket
  files_bucket            = module.storage.files_bucket
  image                   = "${module.security.registry_url}/${var.app_name}:${var.app_image_tag}"
  app_name                = var.app_name
  app_owner               = var.app_owner
  db_url                  = "mysql+pymysql://app_rw:$${DB_PASSWORD}@${trimsuffix(module.network.db_dns_name, ".")}:3306/campus"
  hpa_cpu_target          = var.hpa_cpu_target
  password_min_length     = var.password_min_length
  password_require_symbol = var.password_require_symbol
  manifest_files          = local.manifest_files
  server_script_path      = "${path.root}/scripts/k3s-server.sh.tftpl"
  agent_script_path       = "${path.root}/scripts/k3s-agent.sh.tftpl"
  labels                  = local.labels
  depends_on              = [module.database, module.storage]
}

module "loadbalancer" {
  source      = "./modules/loadbalancer"
  prefix      = var.prefix
  agent_group = module.cluster.agent_group
  labels      = local.labels
}

module "monitoring" {
  source             = "./modules/monitoring"
  prefix             = var.prefix
  project_id         = var.project_id
  alert_email        = var.alert_email
  alert_cpu_pct      = var.alert_cpu_pct
  alert_5xx_per_min  = var.alert_5xx_per_min
  billing_account_id = var.billing_account_id
  monthly_budget_usd = var.monthly_budget_usd
  labels             = local.labels
  depends_on         = [google_project_service.apis]
}
