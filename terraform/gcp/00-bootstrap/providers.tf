# Credentials come from Application Default Credentials
# (gcloud auth application-default login), not from code.
#
# No default project is set here because this layer creates the project.
provider "google" {
  region = var.region

  # Added to every resource that supports labels.
  default_labels = {
    project    = "cross-cloud-project"
    stage      = "1"
    managed-by = "terraform"
    owner      = "roncohen"
    layer      = "gcp-00-bootstrap"
  }
}
