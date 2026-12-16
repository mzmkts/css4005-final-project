output "primary_name" { value = google_compute_instance_from_template.db["primary"].name }
output "replica_name" { value = google_compute_instance_from_template.db["replica"].name }
output "snapshot_policy" { value = google_compute_resource_policy.snapshots.name }
