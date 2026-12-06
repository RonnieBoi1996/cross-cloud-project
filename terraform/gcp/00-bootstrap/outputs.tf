output "project_id" {
  value = google_project.this.project_id
}

output "project_number" {
  description = "Used in Workload Identity principal names."
  value       = google_project.this.number
}

output "state_bucket" {
  description = "Use this bucket name in every GCP layer's backend.tf."
  value       = google_storage_bucket.state.name
}
