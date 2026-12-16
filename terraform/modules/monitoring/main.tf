data "google_project" "this" {
  project_id = var.project_id
}

resource "google_monitoring_notification_channel" "email" {
  display_name = "${var.prefix} alerts"
  type         = "email"
  labels = {
    email_address = var.alert_email
  }
}

locals {
  channels   = [google_monitoring_notification_channel.email.id]
  vm_filter  = "metadata.user_labels.\"project\"=\"${var.prefix}\""
  cpu_thresh = var.alert_cpu_pct / 100
}

############################################
# Alerts (>= 4): variant thresholds on CPU and 5xx, plus latency, DB disk, replication lag
############################################
resource "google_monitoring_alert_policy" "cpu" {
  display_name = "${var.prefix} CPU above ${var.alert_cpu_pct}%"
  combiner     = "OR"
  conditions {
    display_name = "VM CPU utilization > ${var.alert_cpu_pct}%"
    condition_threshold {
      filter          = "metric.type=\"compute.googleapis.com/instance/cpu/utilization\" AND resource.type=\"gce_instance\" AND ${local.vm_filter}"
      comparison      = "COMPARISON_GT"
      threshold_value = local.cpu_thresh
      duration        = "120s"
      aggregations {
        alignment_period   = "60s"
        per_series_aligner = "ALIGN_MEAN"
      }
    }
  }
  notification_channels = local.channels
  user_labels           = var.labels
}

resource "google_monitoring_alert_policy" "http_5xx" {
  display_name = "${var.prefix} 5xx errors above ${var.alert_5xx_per_min}/min"
  combiner     = "OR"
  conditions {
    display_name = "LB 5xx responses per minute > ${var.alert_5xx_per_min}"
    condition_threshold {
      filter          = "metric.type=\"loadbalancing.googleapis.com/https/request_count\" AND resource.type=\"https_lb_rule\" AND metric.labels.response_code_class=\"500\""
      comparison      = "COMPARISON_GT"
      threshold_value = var.alert_5xx_per_min
      duration        = "0s"
      aggregations {
        alignment_period     = "60s"
        per_series_aligner   = "ALIGN_DELTA"
        cross_series_reducer = "REDUCE_SUM"
      }
    }
  }
  notification_channels = local.channels
  user_labels           = var.labels
}

resource "google_monitoring_alert_policy" "latency" {
  display_name = "${var.prefix} p95 latency above 1 s"
  combiner     = "OR"
  conditions {
    display_name = "LB p95 total latency > 1000 ms"
    condition_threshold {
      filter          = "metric.type=\"loadbalancing.googleapis.com/https/total_latencies\" AND resource.type=\"https_lb_rule\""
      comparison      = "COMPARISON_GT"
      threshold_value = 1000
      duration        = "180s"
      aggregations {
        alignment_period     = "60s"
        per_series_aligner   = "ALIGN_PERCENTILE_95"
        cross_series_reducer = "REDUCE_MAX"
      }
    }
  }
  notification_channels = local.channels
  user_labels           = var.labels
}

resource "google_monitoring_alert_policy" "db_disk" {
  display_name = "${var.prefix} DB disk usage above 80%"
  combiner     = "OR"
  conditions {
    display_name = "DB VM disk used > 80%"
    condition_threshold {
      filter          = "metric.type=\"agent.googleapis.com/disk/percent_used\" AND resource.type=\"gce_instance\" AND metric.labels.state=\"used\" AND metadata.user_labels.\"role\"=starts_with(\"db-\")"
      comparison      = "COMPARISON_GT"
      threshold_value = 80
      duration        = "300s"
      aggregations {
        alignment_period   = "60s"
        per_series_aligner = "ALIGN_MEAN"
      }
    }
  }
  notification_channels = local.channels
  user_labels           = var.labels
}

resource "google_monitoring_alert_policy" "replication_lag" {
  display_name = "${var.prefix} MySQL replication lag above 300 s"
  combiner     = "OR"
  conditions {
    display_name = "replica is more than 300 s behind (or replication is broken)"
    condition_threshold {
      filter          = "metric.type=\"custom.googleapis.com/mysql/replication_lag_seconds\" AND resource.type=\"gce_instance\""
      comparison      = "COMPARISON_GT"
      threshold_value = 300
      duration        = "120s"
      aggregations {
        alignment_period   = "60s"
        per_series_aligner = "ALIGN_MAX"
      }
    }
  }
  notification_channels = local.channels
  user_labels           = var.labels
}

############################################
# Dashboard (as code): LB, app RED (from LB), nodes, pods/HPA, DB
############################################
locals {
  charts = [
    { title = "LB requests per second by response class", filter = "metric.type=\"loadbalancing.googleapis.com/https/request_count\" AND resource.type=\"https_lb_rule\"", aligner = "ALIGN_RATE", reducer = "REDUCE_SUM", group = ["metric.label.response_code_class"] },
    { title = "LB 5xx per minute (alert threshold ${var.alert_5xx_per_min})", filter = "metric.type=\"loadbalancing.googleapis.com/https/request_count\" AND resource.type=\"https_lb_rule\" AND metric.labels.response_code_class=\"500\"", aligner = "ALIGN_DELTA", reducer = "REDUCE_SUM", group = [] },
    { title = "LB latency p95 (ms)", filter = "metric.type=\"loadbalancing.googleapis.com/https/total_latencies\" AND resource.type=\"https_lb_rule\"", aligner = "ALIGN_PERCENTILE_95", reducer = "REDUCE_MAX", group = [] },
    { title = "Node CPU utilization (alert ${var.alert_cpu_pct}%)", filter = "metric.type=\"compute.googleapis.com/instance/cpu/utilization\" AND resource.type=\"gce_instance\" AND ${local.vm_filter}", aligner = "ALIGN_MEAN", reducer = "REDUCE_NONE", group = [] },
    { title = "Node memory used (%)", filter = "metric.type=\"agent.googleapis.com/memory/percent_used\" AND resource.type=\"gce_instance\" AND metric.labels.state=\"used\" AND ${local.vm_filter}", aligner = "ALIGN_MEAN", reducer = "REDUCE_NONE", group = [] },
    { title = "Ready pods", filter = "metric.type=\"custom.googleapis.com/k8s/ready_pods\" AND resource.type=\"gce_instance\"", aligner = "ALIGN_MAX", reducer = "REDUCE_MAX", group = [] },
    { title = "HPA current replicas", filter = "metric.type=\"custom.googleapis.com/k8s/hpa_replicas\" AND resource.type=\"gce_instance\"", aligner = "ALIGN_MAX", reducer = "REDUCE_MAX", group = [] },
    { title = "Pod restarts (total)", filter = "metric.type=\"custom.googleapis.com/k8s/pod_restarts\" AND resource.type=\"gce_instance\"", aligner = "ALIGN_MAX", reducer = "REDUCE_MAX", group = [] },
    { title = "Ready k8s nodes", filter = "metric.type=\"custom.googleapis.com/k8s/ready_nodes\" AND resource.type=\"gce_instance\"", aligner = "ALIGN_MAX", reducer = "REDUCE_MAX", group = [] },
    { title = "MySQL replication lag (s)", filter = "metric.type=\"custom.googleapis.com/mysql/replication_lag_seconds\" AND resource.type=\"gce_instance\"", aligner = "ALIGN_MAX", reducer = "REDUCE_NONE", group = [] },
    { title = "MySQL connections", filter = "metric.type=\"workload.googleapis.com/mysql.connection.count\" AND resource.type=\"gce_instance\"", aligner = "ALIGN_MEAN", reducer = "REDUCE_NONE", group = [] },
    { title = "DB disk used (%)", filter = "metric.type=\"agent.googleapis.com/disk/percent_used\" AND resource.type=\"gce_instance\" AND metric.labels.state=\"used\" AND metadata.user_labels.\"role\"=starts_with(\"db-\")", aligner = "ALIGN_MEAN", reducer = "REDUCE_NONE", group = [] },
  ]
}

resource "google_monitoring_dashboard" "main" {
  dashboard_json = jsonencode({
    displayName = "${var.prefix} platform"
    mosaicLayout = {
      columns = 12
      tiles = [for i, c in local.charts : {
        xPos   = (i % 2) * 6
        yPos   = floor(i / 2) * 4
        width  = 6
        height = 4
        widget = {
          title = c.title
          xyChart = {
            dataSets = [{
              plotType = "LINE"
              timeSeriesQuery = {
                timeSeriesFilter = {
                  filter = c.filter
                  aggregation = {
                    alignmentPeriod    = "60s"
                    perSeriesAligner   = c.aligner
                    crossSeriesReducer = c.reducer
                    groupByFields      = c.group
                  }
                }
              }
            }]
          }
        }
      }]
    }
  })
}

############################################
# Budget alert at the variant cap
############################################
resource "google_billing_budget" "cap" {
  count           = var.billing_account_id == "" ? 0 : 1
  billing_account = var.billing_account_id
  display_name    = "${var.prefix} budget ${var.monthly_budget_usd} USD"

  budget_filter {
    projects = ["projects/${data.google_project.this.number}"]
  }

  amount {
    specified_amount {
      currency_code = "USD"
      units         = tostring(var.monthly_budget_usd)
    }
  }

  threshold_rules {
    threshold_percent = 0.5
  }
  threshold_rules {
    threshold_percent = 0.9
  }
  threshold_rules {
    threshold_percent = 1.0
  }
  threshold_rules {
    threshold_percent = 1.0
    spend_basis       = "FORECASTED_SPEND"
  }

  all_updates_rule {
    monitoring_notification_channels = local.channels
    disable_default_iam_recipients   = false
  }
}
