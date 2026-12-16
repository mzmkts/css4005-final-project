############################################
# Personal variant (see terraform.tfvars)
############################################
variable "prefix" {
  description = "resource_prefix from the personal variant; used in EVERY resource name and the project label"
  type        = string
}

variable "app_name" {
  description = "theme from the variant: APP_NAME shown by the app"
  type        = string
}

variable "app_owner" {
  description = "Shown on / and /info (name and student ID)"
  type        = string
}

variable "vpc_cidr" {
  type = string
}

variable "traffic_pattern" {
  description = "steady | spiky | scheduled-peaks (drives the scaling policy)"
  type        = string
  validation {
    condition     = contains(["steady", "spiky", "scheduled-peaks"], var.traffic_pattern)
    error_message = "traffic_pattern must be steady, spiky or scheduled-peaks."
  }
}

variable "rpo_hours" {
  description = "Max data loss in hours; the snapshot interval must not exceed it"
  type        = number
}

variable "rto_hours" {
  type = number
}

variable "monthly_budget_usd" {
  type = number
}

variable "db_engine" {
  type = string
  validation {
    condition     = var.db_engine == "mysql"
    error_message = "This platform implements the mysql variant (see modules/database)."
  }
}

variable "clickhouse_required" {
  type = bool
}

variable "cluster" {
  type = string
  validation {
    condition     = var.cluster == "k3s-on-autoscaled-vms"
    error_message = "This platform implements the k3s-on-autoscaled-vms variant (see modules/cluster)."
  }
}

variable "hpa_cpu_target" {
  type = number
}

variable "password_min_length" {
  type = number
}

variable "password_require_symbol" {
  type = bool
}

variable "alert_cpu_pct" {
  type = number
}

variable "alert_5xx_per_min" {
  type = number
}

variable "backup_retention_days" {
  type = number
}

############################################
# Environment
############################################
variable "project_id" {
  description = "GCP project id"
  type        = string
}

variable "region" {
  type    = string
  default = "us-central1"
}

variable "zones" {
  description = "Exactly two zones of the region"
  type        = list(string)
  default     = ["us-central1-a", "us-central1-b"]
}

variable "alert_email" {
  description = "Notification channel for alerts and the budget"
  type        = string
}

variable "billing_account_id" {
  description = "Billing account id (XXXXXX-XXXXXX-XXXXXX) for the budget alert; empty = skip the budget resource"
  type        = string
  default     = ""
}

variable "github_repo" {
  description = "owner/repo allowed to deploy through Workload Identity Federation"
  type        = string
}

variable "app_image_tag" {
  description = "Image tag deployed by Terraform on first boot; CI replaces it with the git SHA"
  type        = string
  default     = "bootstrap"
}

variable "agent_machine_type" {
  type    = string
  default = "e2-small"
}

variable "server_machine_type" {
  type    = string
  default = "e2-small"
}

variable "db_machine_type" {
  type    = string
  default = "e2-small"
}

variable "agent_min" {
  type    = number
  default = 2
}

variable "agent_max" {
  type    = number
  default = 4
}
