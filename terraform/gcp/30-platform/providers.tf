# Credentials come from Application Default Credentials
# (gcloud auth application-default login), not from code.
provider "google" {
  project = var.project_id
  region  = var.region

  # Added to every resource that supports labels.
  default_labels = {
    project    = "cross-cloud-project"
    stage      = "1"
    managed-by = "terraform"
    owner      = "roncohen"
    layer      = "gcp-30-platform"
  }
}
