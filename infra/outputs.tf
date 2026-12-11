output "cluster_name" {
  description = "GKE cluster. Credentials: gcloud container clusters get-credentials <name> --zone <zone> --dns-endpoint"
  value       = google_container_cluster.main.name
}

output "app_host" {
  description = "GitHub variable APP_HOST: the DNS name on the prod TLS certificate"
  value       = local.app_host
}

output "ingress_ip" {
  value = google_compute_global_address.ingress.address
}

output "zone" {
  value = var.zone
}

output "registry" {
  description = "Docker registry path for images: <registry>/language-courses:<tag>"
  value       = "${var.region}-docker.pkg.dev/${var.project_id}/${google_artifact_registry_repository.app.repository_id}"
}

output "backup_bucket" {
  value = google_storage_bucket.backups.name
}

output "files_bucket" {
  value = google_storage_bucket.files.name
}

output "secret_ids" {
  description = "Secret Manager placeholders; fill them with ops/init-secrets.sh"
  value       = [for s in google_secret_manager_secret.app : s.secret_id]
}

output "wif_provider" {
  description = "GitHub variable GCP_WIF_PROVIDER"
  value       = google_iam_workload_identity_pool_provider.github.name
}

output "ci_service_account" {
  description = "GitHub variable GCP_CI_SA"
  value       = google_service_account.ci.email
}

output "ops_vm" {
  value = google_compute_instance.ops.name
}

output "subnets" {
  value = {
    public  = google_compute_subnetwork.public.ip_cidr_range
    private = google_compute_subnetwork.private.ip_cidr_range
    pods    = local.pods_cidr
    svc     = local.services_cidr
    master  = local.master_cidr
  }
}
