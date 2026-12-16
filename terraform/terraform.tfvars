# ---------------------------------------------------------------------------
# PERSONAL VARIANT  (CSS4005 Final Project) -- the single place with variant values.
# No secrets in this file.
# ---------------------------------------------------------------------------
prefix                  = "ci-s23069584-6519"
app_name                = "course-feedback"
app_owner               = "Akhmetzhanov Kalzhan (s23069584)"
vpc_cidr                = "10.88.0.0/16"
traffic_pattern         = "spiky"
rpo_hours               = 4
rto_hours               = 4
monthly_budget_usd      = 15
db_engine               = "mysql"
clickhouse_required     = false
cluster                 = "k3s-on-autoscaled-vms"
hpa_cpu_target          = 50
password_min_length     = 15
password_require_symbol = true
alert_cpu_pct           = 80
alert_5xx_per_min       = 10
backup_retention_days   = 14

# ---------------------------------------------------------------------------
# ENVIRONMENT -- fill in before `terraform apply`
# ---------------------------------------------------------------------------
project_id         = "ci-s23069584-6519-lab"
alert_email        = "glemillov@gmail.com"
billing_account_id = "" # e.g. "012345-6789AB-CDEF01"; enables the $15 budget alert
github_repo        = "mzmkts/css4005-final-project"
region             = "us-central1"
zones              = ["us-central1-a", "us-central1-b"]
