variable "region" {
  type    = string
  default = "eu-west-1"
}

variable "github_repository" {
  description = "GitHub repository (owner/name) that may assume the CI roles through OIDC."
  type        = string
  default     = "RonnieBoi1996/cross-cloud-project"
}

variable "secret_prefix" {
  description = "Only secrets whose names start with this prefix can be read (D2.6)."
  type        = string
  default     = "ccp-"
}
