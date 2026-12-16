locals {
  # Node-level scaling follows traffic_pattern (variant: spiky):
  #   spiky           -> target tracking on CPU with a SHORT cool-down and slow scale-in
  #   steady          -> target tracking with a modest target, long cool-down
  #   scheduled-peaks -> same target tracking, plus scheduled min-size actions (add in the autoscaler below)
  scaling = {
    spiky           = { cpu_target = 0.60, cooldown = 60, scale_in_window = 300, scale_in_max = 1 }
    steady          = { cpu_target = 0.70, cooldown = 120, scale_in_window = 600, scale_in_max = 1 }
    "scheduled-peaks" = { cpu_target = 0.65, cooldown = 90, scale_in_window = 600, scale_in_max = 1 }
  }
  scale = local.scaling[var.traffic_pattern]
}

############################################
# k3s SERVER: instance template -> instance in zone A with a fixed private IP
############################################
resource "google_compute_instance_template" "server" {
  name_prefix  = "${var.prefix}-k3s-server-"
  machine_type = var.server_machine_type
  region       = var.region
  labels       = merge(var.labels, { role = "k3s-server" })

  disk {
    source_image = "debian-cloud/debian-12"
    auto_delete  = true
    boot         = true
    disk_size_gb = 20
    disk_type    = "pd-balanced"
  }

  network_interface {
    subnetwork = var.subnet_id
  }

  service_account {
    email  = var.sa_email
    scopes = ["cloud-platform"]
  }

  shielded_instance_config {
    enable_secure_boot          = true
    enable_vtpm                 = true
    enable_integrity_monitoring = true
  }

  metadata = {
    enable-oslogin         = "TRUE"
    block-project-ssh-keys = "TRUE"
    startup-script = templatefile(var.server_script_path, {
      prefix                  = var.prefix
      project_id              = var.project_id
      region                  = var.region
      ops_bucket              = var.ops_bucket
      server_ip               = var.server_ip
      k3s_version             = var.k3s_version
      image                   = var.image
      app_name                = var.app_name
      app_owner               = var.app_owner
      files_bucket            = var.files_bucket
      db_url                  = var.db_url
      hpa_cpu_target          = var.hpa_cpu_target
      password_min_length     = var.password_min_length
      password_require_symbol = var.password_require_symbol
      manifest_files          = join(" ", var.manifest_files)
    })
  }

  lifecycle {
    create_before_destroy = true
  }
}

resource "google_compute_instance_from_template" "server" {
  name                     = "${var.prefix}-k3s-server"
  zone                     = var.zones[0]
  source_instance_template = google_compute_instance_template.server.self_link_unique

  network_interface {
    subnetwork = var.subnet_id
    network_ip = var.server_ip
  }

  # The control plane holds cluster state: do not recreate it because the template changed.
  lifecycle {
    ignore_changes = [source_instance_template]
  }
}

############################################
# k3s AGENTS: instance template + regional MIG over 2 zones + autoscaler
############################################
resource "google_compute_instance_template" "agent" {
  name_prefix  = "${var.prefix}-k3s-agent-"
  machine_type = var.agent_machine_type
  region       = var.region
  labels       = merge(var.labels, { role = "k3s-agent" })

  disk {
    source_image = "debian-cloud/debian-12"
    auto_delete  = true
    boot         = true
    disk_size_gb = 20
    disk_type    = "pd-balanced"
  }

  network_interface {
    subnetwork = var.subnet_id
  }

  service_account {
    email  = var.sa_email
    scopes = ["cloud-platform"]
  }

  shielded_instance_config {
    enable_secure_boot          = true
    enable_vtpm                 = true
    enable_integrity_monitoring = true
  }

  metadata = {
    enable-oslogin         = "TRUE"
    block-project-ssh-keys = "TRUE"
    startup-script = templatefile(var.agent_script_path, {
      prefix      = var.prefix
      project_id  = var.project_id
      server_ip   = var.server_ip
      k3s_version = var.k3s_version
    })
  }

  lifecycle {
    create_before_destroy = true
  }
}

# Auto-healing: TCP check on the kubelet. (NOT /readyz: a database outage must not make the MIG kill healthy nodes.)
resource "google_compute_health_check" "node" {
  name                = "${var.prefix}-node-hc"
  check_interval_sec  = 15
  timeout_sec         = 5
  healthy_threshold   = 2
  unhealthy_threshold = 4

  tcp_health_check {
    port = 10250
  }
}

resource "google_compute_region_instance_group_manager" "agents" {
  name                      = "${var.prefix}-k3s-agents"
  region                    = var.region
  base_instance_name        = "${var.prefix}-k3s-agent"
  distribution_policy_zones = var.zones

  version {
    instance_template = google_compute_instance_template.agent.self_link_unique
  }

  named_port {
    name = "http"
    port = 30080
  }

  auto_healing_policies {
    health_check      = google_compute_health_check.node.id
    initial_delay_sec = 420 # k3s install + join takes a few minutes
  }

  update_policy {
    type                           = "PROACTIVE"
    minimal_action                 = "REPLACE"
    max_surge_fixed                = 3 # >= number of zones
    max_unavailable_fixed          = 0
    replacement_method             = "SUBSTITUTE"
  }

  depends_on = [google_compute_instance_from_template.server]
}

resource "google_compute_region_autoscaler" "agents" {
  name   = "${var.prefix}-k3s-agents-as"
  region = var.region
  target = google_compute_region_instance_group_manager.agents.id

  autoscaling_policy {
    min_replicas    = var.agent_min # >= 2, spread over both zones
    max_replicas    = var.agent_max
    cooldown_period = local.scale.cooldown

    cpu_utilization {
      target = local.scale.cpu_target
    }

    scale_in_control {
      time_window_sec = local.scale.scale_in_window
      max_scaled_in_replicas {
        fixed = local.scale.scale_in_max
      }
    }
  }
}
