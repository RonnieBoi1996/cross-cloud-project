# =============================================================================
# Stage 2: who can read secrets in GCP Secret Manager.
#
# Every grant has an IAM condition: it only applies to secrets whose names
# start with "ccp-" (D2.6). Secret names in IAM look like
#   projects/<project NUMBER>/secrets/ccp-foo[/versions/N]
# =============================================================================

variable "secret_prefix" {
  description = "Only secrets whose names start with this prefix can be read."
  type        = string
  default     = "ccp-"
}

variable "github_repository" {
  description = "GitHub repository (owner/name) allowed to sign in through OIDC."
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

locals {
  secret_name_prefix = "projects/${data.google_project.this.number}/secrets/${var.secret_prefix}"
  secret_condition   = "resource.name.startsWith(\"${local.secret_name_prefix}\")"
}

# -----------------------------------------------------------------------------
# 1. External Secrets Operator (the controller's own Kubernetes service
#    account, external-secrets/external-secrets) may read ccp-* secrets.
#    No Google service account and no keys: Workload Identity.
# -----------------------------------------------------------------------------
resource "google_project_iam_member" "eso_secret_accessor" {
  project = var.project_id
  role    = "roles/secretmanager.secretAccessor"
  member  = "${local.wi_principal_prefix}/ns/external-secrets/sa/external-secrets"

  condition {
    title      = "only-ccp-secrets"
    expression = local.secret_condition
  }
}

# -----------------------------------------------------------------------------
# 2. GitHub Actions -> GCP, for the daily secret drift check (D2.7).
#    The Workload Identity pool "ccp-github" is created in gcp/00-bootstrap
#    (CI needs it before it can apply anything). Here we only grant access.
# -----------------------------------------------------------------------------
locals {
  github_pool_name = "projects/${data.google_project.this.number}/locations/global/workloadIdentityPools/ccp-github"
}

# The drift check runs on main only (scheduled and manual runs), just like the AWS side.
locals {
  github_main_principal = "principal://iam.googleapis.com/${local.github_pool_name}/subject/${var.github_subject_prefix}:ref:refs/heads/main"
}

# Read ccp-* secret values...
resource "google_project_iam_member" "github_drift_accessor" {
  project = var.project_id
  role    = "roles/secretmanager.secretAccessor"
  member  = local.github_main_principal

  condition {
    title      = "only-ccp-secrets"
    expression = local.secret_condition
  }
}

# ...and list secret names. Listing can't be limited by name, so the drift
# script filters for ccp- itself. The viewer role shows metadata only, never values.
resource "google_project_iam_member" "github_drift_viewer" {
  project = var.project_id
  role    = "roles/secretmanager.viewer"
  member  = local.github_main_principal
}
