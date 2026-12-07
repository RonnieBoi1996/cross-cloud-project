# =============================================================================
# GitHub Actions identities for Terraform (D2.9). Applied LOCALLY, because CI
# can't create its own access.
#
# GitHub signs in through a Workload Identity pool (no keys), then acts as one
# of two service accounts:
#   ccp-gcp-github-tf-plan   READ-ONLY. Pull requests and the plan on main.
#                            Plans run with -lock=false, so it never writes.
#   ccp-gcp-github-tf-apply  Project OWNER (no billing rights). Only jobs in
#                            the "production" environment, after manual approval.
#
# The pool is also used by the secret drift check (gcp/30-platform) and the
# image pushes (Stage 3).
# =============================================================================

variable "github_repository" {
  description = "GitHub repository (owner/name) allowed to sign in."
  type        = string
  default     = "RonnieBoi1996/cross-cloud-project"
}

variable "github_subject_prefix" {
  description = <<-EOT
    Start of the "sub" claim in this repo's GitHub OIDC tokens. GitHub uses the
    *immutable* format, with numeric owner and repo IDs:
      repo:<owner>@<owner-id>/<repo>@<repo-id>:<context>
    If the repo were deleted and recreated under the same name, the IDs would
    change and old trust would stop matching, which is safer than names alone.
    Check: gh api repos/<owner>/<repo>/actions/oidc/customization/sub
  EOT
  type        = string
  default     = "repo:RonnieBoi1996@173453917/cross-cloud-project@1485486384"
}

resource "google_iam_workload_identity_pool" "github" {
  project                   = google_project.this.project_id
  workload_identity_pool_id = "ccp-github"
  display_name              = "GitHub Actions"
  description               = "OIDC tokens from GitHub Actions in ${var.github_repository}"

  depends_on = [google_project_service.this]
}

resource "google_iam_workload_identity_pool_provider" "github" {
  project                            = google_project.this.project_id
  workload_identity_pool_id          = google_iam_workload_identity_pool.github.workload_identity_pool_id
  workload_identity_pool_provider_id = "github-oidc"
  display_name                       = "GitHub OIDC"

  oidc {
    issuer_uri = "https://token.actions.githubusercontent.com"
  }

  # Copy claims from GitHub's token into attributes we can match on.
  attribute_mapping = {
    "google.subject"       = "assertion.sub"
    "attribute.repository" = "assertion.repository"
    "attribute.ref"        = "assertion.ref"
    "attribute.repo_id"    = "assertion.repository_id"
  }

  # Hard gate: tokens from any other repository are rejected outright.
  # Matched on the immutable numeric repo ID (the last number in the subject prefix).
  attribute_condition = "assertion.repository_id == \"${element(split("@", var.github_subject_prefix), 2)}\""
}

locals {
  # principal://.../subject/<GitHub "sub" claim>
  github_subject_prefix = "principal://iam.googleapis.com/${google_iam_workload_identity_pool.github.name}/subject/${var.github_subject_prefix}"

  # Fixed keys (pr, main) because for_each keys must be known at plan time,
  # and the pool name only exists after apply.
  github_plan_principals = {
    pr   = "${local.github_subject_prefix}:pull_request"
    main = "${local.github_subject_prefix}:ref:refs/heads/main"
  }
  github_apply_principal = "${local.github_subject_prefix}:environment:production"
}

# --- Plan service account: read-only ------------------------------------------
resource "google_service_account" "github_tf_plan" {
  project      = google_project.this.project_id
  account_id   = "ccp-gcp-github-tf-plan"
  display_name = "Terraform plan from GitHub Actions (read-only)"
}

# viewer: read every resource. securityReviewer: read IAM policies, which
# terraform plan needs to refresh *_iam_member resources.
# Neither role can read secret values.
resource "google_project_iam_member" "github_tf_plan" {
  for_each = toset(["roles/viewer", "roles/iam.securityReviewer"])

  project = google_project.this.project_id
  role    = each.value
  member  = "serviceAccount:${google_service_account.github_tf_plan.email}"
}

# Read the Terraform state files.
resource "google_storage_bucket_iam_member" "github_tf_plan_state" {
  bucket = google_storage_bucket.state.name
  role   = "roles/storage.objectViewer"
  member = "serviceAccount:${google_service_account.github_tf_plan.email}"
}

# Let the plan principals (PRs and main) act as this service account.
resource "google_service_account_iam_member" "github_tf_plan_wi" {
  for_each = local.github_plan_principals

  service_account_id = google_service_account.github_tf_plan.name
  role               = "roles/iam.workloadIdentityUser"
  member             = each.value
}

# --- Apply service account: project owner, behind the approval gate -----------
resource "google_service_account" "github_tf_apply" {
  project      = google_project.this.project_id
  account_id   = "ccp-gcp-github-tf-apply"
  display_name = "Terraform apply from GitHub Actions (production environment only)"
}

# Owner of THIS project only (D2.9b). Gets no rights on the billing account or
# any other project.
resource "google_project_iam_member" "github_tf_apply" {
  project = google_project.this.project_id
  role    = "roles/owner"
  member  = "serviceAccount:${google_service_account.github_tf_apply.email}"
}

# Only jobs in the "production" GitHub environment can act as it.
resource "google_service_account_iam_member" "github_tf_apply_wi" {
  service_account_id = google_service_account.github_tf_apply.name
  role               = "roles/iam.workloadIdentityUser"
  member             = local.github_apply_principal
}

output "github_workload_identity_provider" {
  description = "Full provider name, for the GCP_WIF_PROVIDER repo secret."
  value       = google_iam_workload_identity_pool_provider.github.name
}

output "github_tf_plan_sa" {
  value = google_service_account.github_tf_plan.email
}

output "github_tf_apply_sa" {
  value = google_service_account.github_tf_apply.email
}
