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
# 2. GitHub Actions -> GCP (Workload Identity Federation), for the daily
#    secret drift check (D2.7). Stage 3 reuses this pool for image pushes.
# -----------------------------------------------------------------------------
resource "google_iam_workload_identity_pool" "github" {
  workload_identity_pool_id = "ccp-github"
  display_name              = "GitHub Actions"
  description               = "OIDC tokens from GitHub Actions in ${var.github_repository}"
}

resource "google_iam_workload_identity_pool_provider" "github" {
  workload_identity_pool_id          = google_iam_workload_identity_pool.github.workload_identity_pool_id
  workload_identity_pool_provider_id = "github-oidc"
  display_name                       = "GitHub OIDC"

  oidc {
    issuer_uri = "https://token.actions.githubusercontent.com"
  }

  # Copy useful claims from GitHub's token into attributes we can match on.
  attribute_mapping = {
    "google.subject"       = "assertion.sub"
    "attribute.repository" = "assertion.repository"
    "attribute.ref"        = "assertion.ref"
  }

  # Hard gate: tokens from any other repository are rejected outright.
  attribute_condition = "assertion.repository == \"${var.github_repository}\""
}

# The drift check runs on main only (scheduled and manual runs), just like the AWS side.
locals {
  github_main_principal = "principal://iam.googleapis.com/${google_iam_workload_identity_pool.github.name}/subject/repo:${var.github_repository}:ref:refs/heads/main"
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

output "github_workload_identity_provider" {
  description = "Set as the GCP_WIF_PROVIDER secret of the GitHub repo."
  value       = google_iam_workload_identity_pool_provider.github.name
}
