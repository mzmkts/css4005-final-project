output "agent_group" { value = google_compute_region_instance_group_manager.agents.instance_group }
output "agent_mig_name" { value = google_compute_region_instance_group_manager.agents.name }
output "server_name" { value = google_compute_instance_from_template.server.name }
