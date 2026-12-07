# State for this layer lives in the GCS bucket created by 00-bootstrap.
# GCS locks the state automatically while a plan or apply runs.
terraform {
  backend "gcs" {
    bucket = "ccp-roncohen-gcp-tfstate"
    prefix = "gcp/30-platform"
  }
}
