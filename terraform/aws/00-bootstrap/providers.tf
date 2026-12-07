# The AWS identity comes from your shell (export AWS_PROFILE=...), not from code.
provider "aws" {
  region = var.region

  # default_tags are added to every resource this provider creates,
  # so cost and teardown can be traced back to this project and stage.
  default_tags {
    tags = {
      project    = "cross-cloud-project"
      stage      = "1"
      managed-by = "terraform"
      owner      = "roncohen"
      layer      = "aws-00-bootstrap"
    }
  }
}
