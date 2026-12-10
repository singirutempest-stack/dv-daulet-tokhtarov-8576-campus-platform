resource "google_artifact_registry_repository" "app" {
  repository_id = var.prefix
  location      = var.region
  format        = "DOCKER"
  description   = "language-courses images, tagged with git SHA and semver"

  # the free tier is 0.5 GB: keep the last 10 images, drop anything older than 30 days
  cleanup_policies {
    id     = "keep-recent"
    action = "KEEP"
    most_recent_versions {
      keep_count = 10
    }
  }
  cleanup_policies {
    id     = "delete-old"
    action = "DELETE"
    condition {
      older_than = "2592000s"
    }
  }
  depends_on = [google_project_service.apis]
}

resource "google_storage_bucket" "backups" {
  name                        = "${var.prefix}-backups"
  location                    = var.region
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"
  force_destroy               = true

  lifecycle_rule {
    condition {
      age = var.backup_retention_days
    }
    action {
      type = "Delete"
    }
  }
}

resource "google_storage_bucket" "files" {
  name                        = "${var.prefix}-files"
  location                    = var.region
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"
  force_destroy               = true
}

# Placeholders only: values are added by ops/init-secrets.sh, never by Terraform,
# so no secret ever lands in the state file.
locals {
  secret_names = ["secret-key", "db-postgres-password", "db-admin-password", "db-app-rw-password", "db-app-ro-password", "grafana-admin-password"]
}

resource "google_secret_manager_secret" "app" {
  for_each  = toset(local.secret_names)
  secret_id = "${var.prefix}-${each.key}"
  replication {
    auto {}
  }
  depends_on = [google_project_service.apis]
}
