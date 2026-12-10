resource "google_project_service" "apis" {
  for_each = toset([
    "compute.googleapis.com", "container.googleapis.com", "artifactregistry.googleapis.com",
    "secretmanager.googleapis.com", "iam.googleapis.com", "iamcredentials.googleapis.com",
    "sts.googleapis.com", "storage.googleapis.com",
  ])
  service            = each.key
  disable_on_destroy = false
}

locals {
  # Workload Identity principal of a Kubernetes service account (no Google SA, no keys)
  k8s_principal = "principal://iam.googleapis.com/projects/${data.google_project.this.number}/locations/global/workloadIdentityPools/${var.project_id}.svc.id.goog/subject"
  prod_ns       = "${var.prefix}-prod"
}

# --- GKE nodes: only what nodes need (logs, metrics, pulling images) ---
resource "google_service_account" "nodes" {
  account_id   = "${var.prefix}-nodes"
  display_name = "GKE nodes"
}

resource "google_project_iam_member" "nodes" {
  for_each = toset(["roles/logging.logWriter", "roles/monitoring.metricWriter", "roles/monitoring.viewer", "roles/stackdriver.resourceMetadata.writer"])
  project  = var.project_id
  role     = each.key
  member   = "serviceAccount:${google_service_account.nodes.email}"
}

resource "google_artifact_registry_repository_iam_member" "nodes_pull" {
  repository = google_artifact_registry_repository.app.name
  location   = var.region
  role       = "roles/artifactregistry.reader"
  member     = "serviceAccount:${google_service_account.nodes.email}"
}

# --- Pods, through Workload Identity ---
resource "google_secret_manager_secret_iam_member" "eso" {
  for_each  = google_secret_manager_secret.app
  secret_id = each.value.id
  role      = "roles/secretmanager.secretAccessor"
  member    = "${local.k8s_principal}/ns/${var.prefix}-eso/sa/external-secrets"
  # the <project>.svc.id.goog pool exists only after the cluster with Workload Identity is created
  depends_on = [google_container_cluster.main]
}

resource "google_storage_bucket_iam_member" "backup_job" {
  for_each = toset(["roles/storage.objectCreator", "roles/storage.objectViewer"])
  bucket   = google_storage_bucket.backups.name
  role     = each.key
  member   = "${local.k8s_principal}/ns/${local.prod_ns}/sa/${var.prefix}-backup"
  # the <project>.svc.id.goog pool exists only after the cluster with Workload Identity is created
  depends_on = [google_container_cluster.main]
}

resource "google_storage_bucket_iam_member" "app_files" {
  for_each = toset(["roles/storage.objectAdmin", "roles/storage.legacyBucketReader"])
  bucket   = google_storage_bucket.files.name
  role     = each.key
  member   = "${local.k8s_principal}/ns/${local.prod_ns}/sa/${var.prefix}-app"
  # the <project>.svc.id.goog pool exists only after the cluster with Workload Identity is created
  depends_on = [google_container_cluster.main]
}

# --- GitHub Actions: Workload Identity Federation, no JSON keys ---
resource "google_service_account" "ci" {
  account_id   = "${var.prefix}-ci"
  display_name = "GitHub Actions deployer"
}

resource "google_iam_workload_identity_pool" "github" {
  workload_identity_pool_id = "${var.prefix}-gh"
  display_name              = "GitHub Actions"
  depends_on                = [google_project_service.apis]
}

resource "google_iam_workload_identity_pool_provider" "github" {
  workload_identity_pool_id          = google_iam_workload_identity_pool.github.workload_identity_pool_id
  workload_identity_pool_provider_id = "${var.prefix}-ghp"
  display_name                       = "GitHub OIDC"
  attribute_mapping = {
    "google.subject"       = "assertion.sub"
    "attribute.repository" = "assertion.repository"
    "attribute.ref"        = "assertion.ref"
  }
  attribute_condition = "assertion.repository == '${var.github_repo}'"
  oidc {
    issuer_uri = "https://token.actions.githubusercontent.com"
  }
}

resource "google_service_account_iam_member" "ci_wif" {
  service_account_id = google_service_account.ci.name
  role               = "roles/iam.workloadIdentityUser"
  member             = "principalSet://iam.googleapis.com/${google_iam_workload_identity_pool.github.name}/attribute.repository/${var.github_repo}"
}

resource "google_artifact_registry_repository_iam_member" "ci_push" {
  repository = google_artifact_registry_repository.app.name
  location   = var.region
  role       = "roles/artifactregistry.writer"
  member     = "serviceAccount:${google_service_account.ci.email}"
}

# Enough to fetch cluster credentials. What CI may change inside the cluster is
# decided by Kubernetes RBAC (namespace admin in the app namespaces only, see k8s/platform).
resource "google_project_iam_member" "ci_cluster_viewer" {
  project = var.project_id
  role    = "roles/container.clusterViewer"
  member  = "serviceAccount:${google_service_account.ci.email}"
}
