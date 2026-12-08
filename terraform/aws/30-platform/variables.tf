variable "region" {
  type    = string
  default = "eu-west-1"
}

variable "github_repository" {
  description = "GitHub repository (owner/name) that may assume the CI roles through OIDC."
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

variable "secret_prefix" {
  description = "Only secrets whose names start with this prefix can be read (D2.6)."
  type        = string
  default     = "ccp-"
}

variable "parent_domain" {
  description = "The domain you already own and host in Route 53 (D0.8). Read only, apart from one NS record."
  type        = string
  default     = "roncohen.click"
}

variable "project_subdomain" {
  description = "Child zone for this project: <project_subdomain>.<parent_domain> (D4.4)."
  type        = string
  default     = "ccp"
}

variable "gke_oidc_issuer" {
  description = <<-EOT
    The GKE cluster's service-account token issuer, trusted by AWS so
    cert-manager on GKE can use Route 53 (fixed design). A fixed URL built from
    the GCP project, zone and cluster name. Check:
      kubectl --context ccp-gcp get --raw /.well-known/openid-configuration
  EOT
  type        = string
  default     = "https://container.googleapis.com/v1/projects/ccp-roncohen/locations/europe-west1-b/clusters/ccp-gcp-gke"
}
