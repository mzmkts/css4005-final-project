output "dashboard_id" { value = google_monitoring_dashboard.main.id }
output "notification_channel" { value = google_monitoring_notification_channel.email.id }
