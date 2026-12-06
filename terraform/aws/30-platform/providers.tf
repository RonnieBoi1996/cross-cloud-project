# The AWS identity comes from your shell (export AWS_PROFILE=...), not from code.
provider "aws" {
  region = var.region

  # Added to every resource this provider creates.
  default_tags {
    tags = {
      project    = "cross-cloud-project"
      stage      = "2"
      managed-by = "terraform"
      owner      = "roncohen"
      layer      = "aws-30-platform"
    }
  }
}
