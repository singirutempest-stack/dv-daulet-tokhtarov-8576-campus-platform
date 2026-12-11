# Fixed address for the prod Ingress. A managed TLS certificate needs a DNS name that points at
# it; sslip.io answers 1-2-3-4.sslip.io with 1.2.3.4, so no domain has to be bought.
resource "google_compute_global_address" "ingress" {
  name       = "${var.prefix}-ingress-ip"
  depends_on = [google_project_service.apis]
}

locals {
  app_host = "${replace(google_compute_global_address.ingress.address, ".", "-")}.sslip.io"
}
