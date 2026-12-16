variable "prefix" { type = string }
variable "project_id" { type = string }
variable "alert_email" { type = string }
variable "alert_cpu_pct" { type = number }
variable "alert_5xx_per_min" { type = number }
variable "billing_account_id" { type = string }
variable "monthly_budget_usd" { type = number }
variable "labels" { type = map(string) }
