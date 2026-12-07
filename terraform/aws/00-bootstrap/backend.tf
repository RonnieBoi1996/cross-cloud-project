# This layer created the bucket, then moved its own state into it
# (terraform init -migrate-state). use_lockfile = S3's native locking.
terraform {
  backend "s3" {
    bucket       = "ccp-roncohen-aws-tfstate"
    key          = "aws/00-bootstrap/terraform.tfstate"
    region       = "eu-west-1"
    encrypt      = true
    use_lockfile = true
  }
}
