output "network_id" { value = google_compute_network.vpc.id }
output "network_name" { value = google_compute_network.vpc.name }
output "subnet_ids" { value = { for k, s in google_compute_subnetwork.tier : k => s.id } }
output "subnet_cidrs" { value = local.cidr }
output "k3s_server_ip" { value = google_compute_address.k3s_server.address }
output "db_primary_ip" { value = google_compute_address.db_primary.address }
output "db_replica_ip" { value = google_compute_address.db_replica.address }
output "dns_zone" { value = google_dns_managed_zone.internal.name }
output "db_dns_name" { value = "db.${google_dns_managed_zone.internal.dns_name}" }
