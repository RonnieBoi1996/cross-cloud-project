# This layer created the bucket, then moved its own state into it
# (terraform init -migrate-state). GCS locks state automatically.
terraform {
  backend "gcs" {
    bucket = "ccp-roncohen-gcp-tfstate"
    prefix = "gcp/00-bootstrap"
  }
}
