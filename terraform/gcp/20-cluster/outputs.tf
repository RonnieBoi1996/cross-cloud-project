output "cluster_name" {
  value = google_container_cluster.this.name
}

output "cluster_location" {
  value = google_container_cluster.this.location
}

output "cluster_endpoint" {
  description = "Public IP of the GKE API server (reachable only from authorized networks)."
  value       = google_container_cluster.this.endpoint
}

# Needed in Stage 4: AWS IAM trusts this issuer so GCP's cert-manager can reach Route 53.
output "oidc_issuer_url" {
  value = "https://container.googleapis.com/v1/projects/${var.project_id}/locations/${var.zone}/clusters/${google_container_cluster.this.name}"
}

output "workload_pool" {
  value = "${var.project_id}.svc.id.goog"
}

output "get_credentials_command" {
  value = "gcloud container clusters get-credentials ${google_container_cluster.this.name} --zone ${var.zone} --project ${var.project_id}"
}
