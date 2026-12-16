############################################
# Attachments bucket (app data)
############################################
resource "google_storage_bucket" "files" {
  name                        = "${var.prefix}-files"
  location                    = var.region
  storage_class               = "STANDARD"
  force_destroy               = true # lab project: terraform destroy must work
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced" # Block Public Access
  labels                      = var.labels

  versioning {
    enabled = true
  }

  # Objects are encrypted at rest with Google-managed keys (always on). CMEK is an extra, see ADR-007.

  lifecycle_rule { # old versions are expired
    condition {
      with_state                 = "ARCHIVED"
      days_since_noncurrent_time = 30
    }
    action {
      type = "Delete"
    }
  }

  lifecycle_rule { # current objects not touched for 30 days go to a cheaper class
    condition {
      age                   = 30
      matches_storage_class = ["STANDARD"]
    }
    action {
      type          = "SetStorageClass"
      storage_class = "NEARLINE"
    }
  }

  lifecycle_rule { # abandoned multipart uploads
    condition {
      age = 7
    }
    action {
      type = "AbortIncompleteMultipartUpload"
    }
  }
}

############################################
# Ops bucket: logical DB backups (backups/) and k8s manifests (deploy/)
############################################
resource "google_storage_bucket" "ops" {
  name                        = "${var.prefix}-ops"
  location                    = var.region
  storage_class               = "STANDARD"
  force_destroy               = true
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"
  labels                      = var.labels

  versioning {
    enabled = true
  }

  lifecycle_rule { # variant: backup retention (days)
    condition {
      age            = var.backup_retention_days
      matches_prefix = ["backups/"]
    }
    action {
      type = "Delete"
    }
  }

  lifecycle_rule {
    condition {
      days_since_noncurrent_time = 7
      with_state                 = "ARCHIVED"
    }
    action {
      type = "Delete"
    }
  }
}

############################################
# IAM (bucket level, least privilege)
############################################
resource "google_storage_bucket_iam_member" "app_rw" {
  bucket = google_storage_bucket.files.name
  role   = "roles/storage.objectAdmin"
  member = "serviceAccount:${var.k3s_sa_email}"
}

# the app's /readyz calls buckets.get
resource "google_storage_bucket_iam_member" "app_bucket_get" {
  bucket = google_storage_bucket.files.name
  role   = "roles/storage.legacyBucketReader"
  member = "serviceAccount:${var.k3s_sa_email}"
}

resource "google_storage_bucket_iam_member" "k3s_reads_manifests" {
  bucket = google_storage_bucket.ops.name
  role   = "roles/storage.objectViewer"
  member = "serviceAccount:${var.k3s_sa_email}"

  condition {
    title      = "deploy-prefix-only"
    expression = "resource.name.startsWith(\"projects/_/buckets/${google_storage_bucket.ops.name}/objects/deploy/\")"
  }
}

resource "google_storage_bucket_iam_member" "db_writes_backups" {
  bucket = google_storage_bucket.ops.name
  role   = "roles/storage.objectCreator"
  member = "serviceAccount:${var.db_sa_email}"

  condition {
    title      = "backups-prefix-only"
    expression = "resource.name.startsWith(\"projects/_/buckets/${google_storage_bucket.ops.name}/objects/backups/\")"
  }
}

resource "google_storage_bucket_iam_member" "db_reads_backups" {
  bucket = google_storage_bucket.ops.name
  role   = "roles/storage.objectViewer"
  member = "serviceAccount:${var.db_sa_email}"

  condition {
    title      = "backups-prefix-only-read"
    expression = "resource.name.startsWith(\"projects/_/buckets/${google_storage_bucket.ops.name}/objects/backups/\") || api.getAttribute(\"storage.googleapis.com/objectListPrefix\", \"\").startsWith(\"backups/\")"
  }
}

############################################
# Kubernetes manifests, delivered to the k3s server at first boot
############################################
resource "google_storage_bucket_object" "manifest" {
  for_each = fileset(var.manifests_dir, "*.yaml")
  bucket   = google_storage_bucket.ops.name
  name     = "deploy/${each.value}"
  source   = "${var.manifests_dir}/${each.value}"
}
