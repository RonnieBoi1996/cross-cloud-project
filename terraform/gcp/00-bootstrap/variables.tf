variable "project_id" {
  description = "ID of the GCP project to create. Must be globally unique."
  type        = string
  default     = "ccp-roncohen"
}

variable "billing_account" {
  description = <<-EOT
    Billing account ID to link to the project (format XXXXXX-XXXXXX-XXXXXX).
    Don't put it in a file. Set it in your shell:
      read -r TF_VAR_billing_account && export TF_VAR_billing_account
  EOT
  type        = string
  sensitive   = true
}

variable "region" {
  description = "GCP region for the state bucket."
  type        = string
  default     = "europe-west1"
}

variable "state_bucket_name" {
  description = "Name of the GCS bucket that holds Terraform state for every GCP layer. Must be globally unique."
  type        = string
  default     = "ccp-roncohen-gcp-tfstate"
}
