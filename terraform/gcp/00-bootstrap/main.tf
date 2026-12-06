# -----------------------------------------------------------------------------
# 1. The GCP project that holds everything on the GCP side.
# -----------------------------------------------------------------------------
resource "google_project" "this" {
  project_id      = var.project_id
  name            = var.project_id
  billing_account = var.billing_account

  # Don't create the "default" VPC network with its wide-open firewall rules.
  # We build our own network in 10-network.
  auto_create_network = false

  # Safety: Terraform refuses to delete the project. To tear down at the end,
  # change this to "DELETE" on purpose, then destroy.
  deletion_policy = "PREVENT"
}

# -----------------------------------------------------------------------------
# 2. APIs (services) the project needs, for this stage and later ones.
#    Enabling an API is free; you pay only for what you use.
# -----------------------------------------------------------------------------
locals {
  services = [
    "serviceusage.googleapis.com",         # manage APIs
    "cloudresourcemanager.googleapis.com", # project metadata
    "iam.googleapis.com",                  # service accounts, IAM
    "iamcredentials.googleapis.com",       # short-lived credentials
    "sts.googleapis.com",                  # token exchange (Workload Identity, GitHub OIDC)
    "compute.googleapis.com",              # VPC, NAT, VM disks
    "container.googleapis.com",            # GKE
    "storage.googleapis.com",              # GCS buckets
    "artifactregistry.googleapis.com",     # container images (Stage 3)
    "secretmanager.googleapis.com",        # secrets (Stage 2)
    "logging.googleapis.com",              # GKE system logs
    "monitoring.googleapis.com",           # GKE system metrics
  ]
}

resource "google_project_service" "this" {
  for_each = toset(local.services)

  project = google_project.this.project_id
  service = each.value

  # Don't turn APIs off when this resource is removed. Other layers depend on them.
  disable_on_destroy = false
}

# -----------------------------------------------------------------------------
# 3. GCS bucket for Terraform state (all GCP layers).
#
# Terraform state can contain secrets, so the bucket is:
#   - encrypted at rest (Google-managed keys, always on)
#   - versioned
#   - never public
# GCS locks state on its own, so no separate lock table is needed.
# -----------------------------------------------------------------------------
resource "google_storage_bucket" "state" {
  project  = google_project.this.project_id
  name     = var.state_bucket_name
  location = var.region

  # Access is controlled only by IAM (no per-object ACLs).
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"

  versioning {
    enabled = true
  }

  # Keep the 20 most recent old versions of each state file.
  lifecycle_rule {
    condition {
      num_newer_versions = 20
      with_state         = "ARCHIVED"
    }
    action {
      type = "Delete"
    }
  }

  # Safety: refuse to delete the bucket while it still holds state files.
  force_destroy = false

  lifecycle {
    prevent_destroy = true
  }

  depends_on = [google_project_service.this]
}
