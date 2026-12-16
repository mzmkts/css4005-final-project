locals {
  nodes = {
    primary = { zone = var.zones[0], ip = var.primary_ip, server_id = 1 }
    replica = { zone = var.zones[1], ip = var.replica_ip, server_id = 2 }
  }
  # MySQL host patterns for the CREATE USER statements: 10.88.10.%  /  10.88.20.%
  app_host_pattern = "${join(".", slice(split(".", cidrhost(var.app_cidr, 0)), 0, 3))}.%"
  db_host_pattern  = "${join(".", slice(split(".", cidrhost(var.db_cidr, 0)), 0, 3))}.%"
}

############################################
# Data disks: separate from the OS disk, encrypted at rest (Google-managed keys), snapshotted
############################################
resource "google_compute_disk" "data" {
  for_each = local.nodes
  name     = "${var.prefix}-db-${each.key}-data"
  zone     = each.value.zone
  type     = "pd-balanced"
  size     = 10
  labels   = merge(var.labels, { role = "db-${each.key}-data" })
}

# Snapshot schedule: interval = RPO (variant: 4 h), retention = variant (14 days)
resource "google_compute_resource_policy" "snapshots" {
  name   = "${var.prefix}-db-snapshots"
  region = var.region

  snapshot_schedule_policy {
    schedule {
      hourly_schedule {
        hours_in_cycle = var.rpo_hours
        start_time     = "00:00"
      }
    }
    retention_policy {
      max_retention_days    = var.backup_retention_days
      on_source_disk_delete = "KEEP_AUTO_SNAPSHOTS"
    }
    snapshot_properties {
      labels            = var.labels
      storage_locations = [var.region]
    }
  }
}

resource "google_compute_disk_resource_policy_attachment" "snap" {
  for_each = local.nodes
  name     = google_compute_resource_policy.snapshots.name
  disk     = google_compute_disk.data[each.key].name
  zone     = each.value.zone
}

############################################
# Instance templates (one per role) with the startup script
############################################
resource "google_compute_instance_template" "db" {
  for_each     = local.nodes
  name_prefix  = "${var.prefix}-db-${each.key}-"
  machine_type = var.machine_type
  region       = var.region
  labels       = merge(var.labels, { role = "db-${each.key}" })

  disk {
    source_image = "ubuntu-os-cloud/ubuntu-2204-lts"
    auto_delete  = true
    boot         = true
    disk_size_gb = 20
    disk_type    = "pd-balanced"
  }

  network_interface {
    subnetwork = var.subnet_id
    # no access_config: no public IP
  }

  service_account {
    email  = var.sa_email
    scopes = ["cloud-platform"] # real permissions are limited by the SA's IAM roles
  }

  shielded_instance_config {
    enable_secure_boot          = true
    enable_vtpm                 = true
    enable_integrity_monitoring = true
  }

  metadata = {
    enable-oslogin         = "TRUE" # SSH only via IAP + OS Login, no keys in metadata
    block-project-ssh-keys = "TRUE"
    ops-bucket             = var.ops_bucket
    startup-script = templatefile(var.startup_script_path, {
      role                = each.key
      prefix              = var.prefix
      project_id          = var.project_id
      ops_bucket          = var.ops_bucket
      primary_ip          = var.primary_ip
      app_host_pattern    = local.app_host_pattern
      db_host_pattern     = local.db_host_pattern
      password_min_length = var.password_min_length
      server_id           = each.value.server_id
      rpo_hours           = var.rpo_hours
    })
  }

  lifecycle {
    create_before_destroy = true
  }
}

resource "google_compute_instance_from_template" "db" {
  for_each                 = local.nodes
  name                     = "${var.prefix}-db-${each.key}"
  zone                     = each.value.zone
  source_instance_template = google_compute_instance_template.db[each.key].self_link_unique

  network_interface {
    subnetwork = var.subnet_id
    network_ip = each.value.ip
  }

  attached_disk {
    source      = google_compute_disk.data[each.key].id
    device_name = "mysql-data"
  }

  # the replica waits for the primary (startup script), so create the primary first
  depends_on = [google_compute_disk_resource_policy_attachment.snap]

  # Stateful nodes are never replaced automatically: a changed startup script/template must
  # not recreate a running database. Roll out changes deliberately (or via the DR runbook).
  lifecycle {
    ignore_changes = [source_instance_template]
  }
}

############################################
# db.<prefix>.internal -> primary. Failover = change this record (TTL 30 s)
############################################
resource "google_dns_record_set" "db" {
  name         = var.db_dns_name
  managed_zone = var.dns_zone
  type         = "A"
  ttl          = 30
  rrdatas      = [var.primary_ip]

  lifecycle {
    ignore_changes = [rrdatas] # the failover drill changes it; do not fight it on the next apply
  }
}
