output "k3s_sa_email" { value = google_service_account.k3s.email }
output "db_sa_email" { value = google_service_account.db.email }
output "ci_sa_email" { value = google_service_account.ci.email }
output "registry_url" { value = "${var.region}-docker.pkg.dev/${var.project_id}/${google_artifact_registry_repository.app.repository_id}" }
output "wif_provider" { value = google_iam_workload_identity_pool_provider.github.name }
# secret ids only (never values)
output "secret_ids" { value = { for k, s in google_secret_manager_secret.s : k => s.secret_id } }
