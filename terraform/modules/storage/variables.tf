variable "prefix" { type = string }
variable "region" { type = string }
variable "k3s_sa_email" { type = string }
variable "db_sa_email" { type = string }
variable "backup_retention_days" { type = number }
variable "manifests_dir" { type = string }
variable "labels" { type = map(string) }
