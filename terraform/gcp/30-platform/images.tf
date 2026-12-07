# =============================================================================
# Stage 3: container images on GCP (D3.4, D3.5, D3.8, D3.11).
#
#   - One Artifact Registry repository, "ccp-images", for this project's images.
#   - GitHub Actions may push to it, ONLY from jobs in the GitHub
#     environment "image-release" (which only main can use). The GitHub
#     identity is the IAM principal itself: no Google service account, no keys.
#   - The GKE node service account may read THIS repository only (D3.4).
#   - The Sigstore policy-controller may read it too, to check signatures.
# =============================================================================

resource "google_artifact_registry_repository" "images" {
  repository_id = "ccp-images"
  location      = var.region
  format        = "DOCKER"
  description   = "Container images for cross-cloud-project"

  # Tags can never be moved to different content (D3.11).
  docker_config {
    immutable_tags = true
  }

  # Retention (D3.11). KEEP rules win over DELETE rules, so this reads:
  # "delete everything older than 7 days, except the 10 newest versions".
  # Each release is 2 versions (the image and its cosign signature), so the
  # 10 newest are the last 5 images with their signatures.
  cleanup_policy_dry_run = false

  cleanup_policies {
    id     = "delete-older-than-7-days"
    action = "DELETE"
    condition {
      tag_state  = "ANY"
      older_than = "604800s" # 7 days
    }
  }

  cleanup_policies {
    id     = "keep-5-newest-releases"
    action = "KEEP"
    most_recent_versions {
      keep_count = 10
    }
  }

  labels = {
    stage = "3"
  }
}

locals {
  repo_ref = {
    project    = google_artifact_registry_repository.images.project
    location   = google_artifact_registry_repository.images.location
    repository = google_artifact_registry_repository.images.name
  }

  # GitHub Actions jobs in the "image-release" environment
  # (pool and prefix are defined in secrets-access.tf).
  github_image_release_principal = "principal://iam.googleapis.com/${local.github_pool_name}/subject/${var.github_subject_prefix}:environment:image-release"
}

# GitHub Actions: push images and signatures (writer can't delete or change settings).
resource "google_artifact_registry_repository_iam_member" "github_push" {
  project    = local.repo_ref.project
  location   = local.repo_ref.location
  repository = local.repo_ref.repository
  role       = "roles/artifactregistry.writer"
  member     = local.github_image_release_principal
}

# GKE nodes pull images (the node's identity pulls, not the pod's).
# The account is created in gcp/20-cluster; looked up by name here.
data "google_service_account" "gke_nodes" {
  account_id = "ccp-gcp-gke-nodes"
}

resource "google_artifact_registry_repository_iam_member" "gke_nodes_pull" {
  project    = local.repo_ref.project
  location   = local.repo_ref.location
  repository = local.repo_ref.repository
  role       = "roles/artifactregistry.reader"
  member     = "serviceAccount:${data.google_service_account.gke_nodes.email}"
}

# Sigstore policy-controller (namespace cosign-system), through Workload Identity.
resource "google_artifact_registry_repository_iam_member" "policy_controller_read" {
  project    = local.repo_ref.project
  location   = local.repo_ref.location
  repository = local.repo_ref.repository
  role       = "roles/artifactregistry.reader"
  member     = "${local.wi_principal_prefix}/ns/cosign-system/sa/policy-controller-webhook"
}

output "artifact_registry_repository" {
  description = "Docker path prefix for images in this repository."
  value       = "${local.repo_ref.location}-docker.pkg.dev/${local.repo_ref.project}/${local.repo_ref.repository}"
}
