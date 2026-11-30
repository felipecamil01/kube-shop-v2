output "app_vm_name" {
  description = "Application VM instance name."
  value       = google_compute_instance.app.name
}

output "app_external_ip" {
  description = "Application public IPv4 address."
  value       = google_compute_instance.app.network_interface[0].access_config[0].nat_ip
}

output "db_vm_name" {
  description = "MongoDB VM instance name."
  value       = google_compute_instance.db.name
}

output "db_private_ip" {
  description = "MongoDB private IPv4 address. The database VM has no public IP."
  value       = google_compute_instance.db.network_interface[0].network_ip
}

output "backup_bucket" {
  description = "Private Cloud Storage bucket used for daily database backups."
  value       = google_storage_bucket.backups.name
}

output "app_image_repository" {
  description = "Artifact Registry repository used for published KubeShop application images."
  value       = "${var.region}-docker.pkg.dev/${var.project_id}/kubeshop"
}

output "db_data_disk_name" {
  description = "Separate persistent disk containing MongoDB data."
  value       = google_compute_disk.db_data.name
}
