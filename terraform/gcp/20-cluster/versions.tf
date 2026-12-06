# Pin Terraform and the Google provider to the versions approved in docs/DECISIONS.md.
terraform {
  required_version = "1.17.3"

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "8.12.0"
    }
  }
}
