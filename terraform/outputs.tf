output "lb_ip" {
  description = "Public IP of the load balancer"
  value       = module.loadbalancer.lb_ip
}

output "app_url" {
  value = "https://${module.loadbalancer.lb_ip}/ (self-signed certificate)"
}

output "registry_url" {
  value = module.security.registry_url
}

output "ci" {
  description = "Values for the GitHub Actions variables (no secrets)"
  value = {
    workload_identity_provider = module.security.wif_provider
    service_account            = module.security.ci_sa_email
    k3s_server                 = module.cluster.server_name
    zone                       = var.zones[0]
  }
}

output "ssh_via_iap" {
  value = {
    k3s_server = "gcloud compute ssh ${module.cluster.server_name} --zone ${var.zones[0]} --tunnel-through-iap"
    db_primary = "gcloud compute ssh ${module.database.primary_name} --zone ${var.zones[0]} --tunnel-through-iap"
    db_replica = "gcloud compute ssh ${module.database.replica_name} --zone ${var.zones[1]} --tunnel-through-iap"
  }
}
