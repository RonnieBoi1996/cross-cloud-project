# State for this layer lives in the S3 bucket created by 00-bootstrap.
# use_lockfile = S3's native locking: a .tflock object is written next to the
# state while a plan or apply runs, so two runs can't collide.
terraform {
  backend "s3" {
    bucket       = "ccp-roncohen-aws-tfstate"
    key          = "aws/30-platform/terraform.tfstate"
    region       = "eu-west-1"
    encrypt      = true
    use_lockfile = true
  }
}
