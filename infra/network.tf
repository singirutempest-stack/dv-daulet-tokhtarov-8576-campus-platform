locals {
  # all ranges come from var.vpc_cidr (10.197.0.0/16)
  public_cidr   = cidrsubnet(var.vpc_cidr, 8, 0)    # 10.197.0.0/24   ops VM
  private_cidr  = cidrsubnet(var.vpc_cidr, 4, 1)    # 10.197.16.0/20  GKE nodes
  services_cidr = cidrsubnet(var.vpc_cidr, 4, 2)    # 10.197.32.0/20  k8s services
  master_cidr   = cidrsubnet(var.vpc_cidr, 12, 768) # 10.197.48.0/28  GKE control plane peering
  pods_cidr     = cidrsubnet(var.vpc_cidr, 2, 1)    # 10.197.64.0/18  k8s pods
}

resource "google_compute_network" "vpc" {
  name                    = "${var.prefix}-vpc"
  auto_create_subnetworks = false
  depends_on              = [google_project_service.apis]
}

resource "google_compute_subnetwork" "public" {
  name                     = "${var.prefix}-public"
  network                  = google_compute_network.vpc.id
  region                   = var.region
  ip_cidr_range            = local.public_cidr
  private_ip_google_access = true
}

resource "google_compute_subnetwork" "private" {
  name                     = "${var.prefix}-private"
  network                  = google_compute_network.vpc.id
  region                   = var.region
  ip_cidr_range            = local.private_cidr
  private_ip_google_access = true

  secondary_ip_range {
    range_name    = "pods"
    ip_cidr_range = local.pods_cidr
  }
  secondary_ip_range {
    range_name    = "services"
    ip_cidr_range = local.services_cidr
  }
}

# Private nodes have no public IPs; NAT gives them egress to pull public images.
resource "google_compute_router" "nat" {
  name    = "${var.prefix}-router"
  network = google_compute_network.vpc.id
  region  = var.region
}

resource "google_compute_router_nat" "nat" {
  name                               = "${var.prefix}-nat"
  router                             = google_compute_router.nat.name
  region                             = var.region
  nat_ip_allocate_option             = "AUTO_ONLY"
  source_subnetwork_ip_ranges_to_nat = "LIST_OF_SUBNETWORKS"
  subnetwork {
    name                    = google_compute_subnetwork.private.id
    source_ip_ranges_to_nat = ["ALL_IP_RANGES"]
  }
}

# Ingress: SSH to the ops VM only through Identity-Aware Proxy. Nothing else is opened here;
# GKE adds its own rules for the control plane and for load balancer health checks.
resource "google_compute_firewall" "iap_ssh" {
  name          = "${var.prefix}-allow-iap-ssh"
  network       = google_compute_network.vpc.id
  direction     = "INGRESS"
  source_ranges = ["35.235.240.0/20"] # Google IAP TCP forwarding range
  target_tags   = ["${var.prefix}-ops"]
  allow {
    protocol = "tcp"
    ports    = ["22"]
  }
}

resource "google_compute_firewall" "deny_all_ingress" {
  name          = "${var.prefix}-deny-all-ingress"
  network       = google_compute_network.vpc.id
  direction     = "INGRESS"
  priority      = 65000
  source_ranges = ["0.0.0.0/0"]
  deny {
    protocol = "all"
  }
  log_config {
    metadata = "EXCLUDE_ALL_METADATA"
  }
}
