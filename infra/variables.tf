variable "project_id" {
  description = "GCP project id."
  type        = string
}

variable "prefix" {
  description = "Variant resource_prefix. Every resource name starts with it."
  type        = string
  default     = "dv-daulet-tokhtarov-8576"
}

variable "region" {
  description = "One region for everything. us-central1 keeps the ops e2-micro in the Always Free tier."
  type        = string
  default     = "us-central1"
}

variable "zone" {
  description = "Zone of the zonal GKE cluster and the ops VM."
  type        = string
  default     = "us-central1-a"
}

variable "vpc_cidr" {
  description = "Variant vpc_cidr. Subnets, pod and service ranges are cut from it."
  type        = string
  default     = "10.197.0.0/16"
}

variable "admin_cidr" {
  description = "Your public IP as a /32. Only it may reach the IP-based GKE endpoint (the DNS endpoint is IAM-only)."
  type        = string
}

variable "github_repo" {
  description = "owner/name of the GitHub repo allowed to deploy through Workload Identity Federation."
  type        = string
}

variable "node_machine_type" {
  description = "GKE node machine type."
  type        = string
  default     = "e2-medium"
}

variable "node_count" {
  description = "GKE nodes. The variant (managed-k8s-if-credits) needs at least 2; e2-medium keeps about 940m CPU per node after GKE system pods, so app + PostgreSQL in two namespaces + monitoring need 3."
  type        = number
  default     = 3
}

variable "backup_retention_days" {
  description = "Variant backup_retention_days: lifecycle rule on the backup bucket."
  type        = number
  default     = 14
}
