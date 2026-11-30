locals {
  common_labels = {
    application = "kubeshop"
    environment = var.environment
    managed_by  = "terraform"
  }

  required_apis = toset([
    "compute.googleapis.com",
    "iam.googleapis.com",
    "iamcredentials.googleapis.com",
    "iap.googleapis.com",
    "oslogin.googleapis.com",
    "cloudresourcemanager.googleapis.com",
    "artifactregistry.googleapis.com",
    "serviceusage.googleapis.com",
    "sts.googleapis.com",
    "storage.googleapis.com",
  ])
}

resource "google_project_service" "required" {
  for_each = local.required_apis

  project            = var.project_id
  service            = each.value
  disable_on_destroy = false
}

resource "google_compute_network" "kubeshop" {
  name                    = "kubeshop-${var.environment}-network"
  auto_create_subnetworks = false
  routing_mode            = "REGIONAL"

  depends_on = [google_project_service.required]
}

resource "google_compute_subnetwork" "kubeshop" {
  name                     = "kubeshop-${var.environment}-subnet"
  ip_cidr_range            = "10.40.0.0/24"
  region                   = var.region
  network                  = google_compute_network.kubeshop.id
  private_ip_google_access = true
}

resource "google_compute_firewall" "http" {
  name      = "kubeshop-${var.environment}-http"
  network   = google_compute_network.kubeshop.name
  direction = "INGRESS"
  priority  = 1000
  target_tags = [
    "kubeshop-${var.environment}-app",
  ]

  allow {
    protocol = "tcp"
    ports    = ["8080"]
  }

  source_ranges = ["0.0.0.0/0"]
}

resource "google_compute_firewall" "iap_ssh" {
  name      = "kubeshop-${var.environment}-iap-ssh"
  network   = google_compute_network.kubeshop.name
  direction = "INGRESS"
  priority  = 1000
  target_tags = [
    "kubeshop-${var.environment}-app",
    "kubeshop-${var.environment}-db",
  ]

  allow {
    protocol = "tcp"
    ports    = ["22"]
  }

  source_ranges = ["35.235.240.0/20"]
}

resource "google_compute_firewall" "mongo" {
  name      = "kubeshop-${var.environment}-mongo"
  network   = google_compute_network.kubeshop.name
  direction = "INGRESS"
  priority  = 1000
  target_tags = [
    "kubeshop-${var.environment}-db",
  ]

  allow {
    protocol = "tcp"
    ports    = ["27017"]
  }

  source_tags = [
    "kubeshop-${var.environment}-app",
  ]
}

resource "google_compute_firewall" "app_egress_gateway" {
  name      = "kubeshop-${var.environment}-app-egress-gateway"
  network   = google_compute_network.kubeshop.name
  direction = "INGRESS"
  priority  = 1000
  target_tags = [
    "kubeshop-${var.environment}-app",
  ]

  allow {
    protocol = "tcp"
    ports    = ["80", "443"]
  }

  source_tags = [
    "kubeshop-${var.environment}-db",
  ]
}

resource "google_compute_route" "db_egress_via_app" {
  name                   = "kubeshop-${var.environment}-db-egress"
  network                = google_compute_network.kubeshop.name
  dest_range             = "0.0.0.0/0"
  priority               = 900
  next_hop_instance      = google_compute_instance.app.self_link
  next_hop_instance_zone = var.zone
  tags                   = ["kubeshop-${var.environment}-db"]
}

resource "google_service_account" "vm" {
  account_id   = "kubeshop-${var.environment}-vm"
  display_name = "KubeShop ${var.environment} VM service account"

  depends_on = [google_project_service.required]
}

resource "google_storage_bucket" "backups" {
  name                        = "kubeshop-${var.project_id}-${var.environment}-bk"
  location                    = var.region
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"
  force_destroy               = false
  labels                      = local.common_labels

  lifecycle_rule {
    action {
      type = "Delete"
    }
    condition {
      age            = 30
      matches_prefix = ["daily/"]
    }
  }

  depends_on = [google_project_service.required]
}

resource "google_storage_bucket_iam_member" "vm_backup_writer" {
  bucket = google_storage_bucket.backups.name
  role   = "roles/storage.objectUser"
  member = "serviceAccount:${google_service_account.vm.email}"
}

resource "google_artifact_registry_repository_iam_member" "vm_image_reader" {
  project    = var.project_id
  location   = var.region
  repository = "kubeshop"
  role       = "roles/artifactregistry.reader"
  member     = "serviceAccount:${google_service_account.vm.email}"

  depends_on = [google_project_service.required]
}

resource "google_compute_instance" "app" {
  name                      = var.app_vm_name
  machine_type              = var.machine_type
  zone                      = var.zone
  tags                      = ["kubeshop-${var.environment}-app"]
  allow_stopping_for_update = true
  can_ip_forward            = true
  labels                    = local.common_labels

  boot_disk {
    auto_delete = true
    initialize_params {
      image = "projects/ubuntu-os-cloud/global/images/family/ubuntu-2404-lts-amd64"
      size  = var.app_disk_size_gb
      type  = "pd-standard"
    }
  }

  network_interface {
    subnetwork = google_compute_subnetwork.kubeshop.id
    access_config {}
  }

  service_account {
    email  = google_service_account.vm.email
    scopes = ["cloud-platform"]
  }

  metadata = {
    enable-oslogin         = "TRUE"
    block-project-ssh-keys = "TRUE"
  }

  scheduling {
    automatic_restart   = true
    on_host_maintenance = "MIGRATE"
    provisioning_model  = "STANDARD"
  }
}

resource "google_compute_instance" "db" {
  name                      = var.db_vm_name
  machine_type              = var.machine_type
  zone                      = var.zone
  tags                      = ["kubeshop-${var.environment}-db"]
  allow_stopping_for_update = true
  labels                    = local.common_labels

  boot_disk {
    auto_delete = true
    initialize_params {
      image = "projects/ubuntu-os-cloud/global/images/family/ubuntu-2404-lts-amd64"
      size  = var.db_disk_size_gb
      type  = "pd-standard"
    }
  }

  attached_disk {
    source      = google_compute_disk.db_data.id
    device_name = "mongodb-data"
    mode        = "READ_WRITE"
  }

  network_interface {
    subnetwork = google_compute_subnetwork.kubeshop.id
  }

  service_account {
    email  = google_service_account.vm.email
    scopes = ["cloud-platform"]
  }

  metadata = {
    enable-oslogin         = "TRUE"
    block-project-ssh-keys = "TRUE"
  }

  scheduling {
    automatic_restart   = true
    on_host_maintenance = "MIGRATE"
    provisioning_model  = "STANDARD"
  }
}

resource "google_compute_disk" "db_data" {
  name = "kubeshop-${var.environment}-mongo-data"
  type = "pd-standard"
  zone = var.zone
  size = var.db_data_disk_size_gb

  labels = local.common_labels
}
