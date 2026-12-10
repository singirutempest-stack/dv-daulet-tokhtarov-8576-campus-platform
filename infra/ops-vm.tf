# Small ops VM in the public subnet (Always Free e2-micro). Its startup script installs
# ops/healthcheck.sh and a systemd timer that probes the app every 5 minutes.
# SSH only through IAP; the VM has no cloud keys, only its service account.
resource "google_service_account" "ops" {
  account_id   = "${var.prefix}-ops"
  display_name = "ops VM"
}

resource "google_project_iam_member" "ops_logs" {
  project = var.project_id
  role    = "roles/logging.logWriter"
  member  = "serviceAccount:${google_service_account.ops.email}"
}

resource "google_compute_instance" "ops" {
  name         = "${var.prefix}-ops"
  machine_type = "e2-micro"
  zone         = var.zone
  tags         = ["${var.prefix}-ops"]
  labels       = { owner = var.prefix }

  boot_disk {
    initialize_params {
      image = "debian-cloud/debian-12"
      size  = 10
      type  = "pd-standard"
    }
  }

  network_interface {
    subnetwork = google_compute_subnetwork.public.id
    access_config {} # public subnet: ephemeral external IP for egress; ingress stays closed except IAP SSH
  }

  metadata = {
    enable-oslogin         = "TRUE"
    block-project-ssh-keys = "TRUE"
    app-url                = "" # set after the first deploy: gcloud compute instances add-metadata ... app-url=http://<ingress-ip>
  }
  metadata_startup_script = templatefile("${path.module}/ops-vm-startup.sh.tftpl", {
    healthcheck = file("${path.module}/../ops/healthcheck.sh")
  })

  service_account {
    email  = google_service_account.ops.email
    scopes = ["cloud-platform"]
  }

  shielded_instance_config {
    enable_secure_boot          = true
    enable_vtpm                 = true
    enable_integrity_monitoring = true
  }

  lifecycle {
    ignore_changes = [metadata["app-url"]]
  }
  depends_on = [google_project_service.apis]
}
