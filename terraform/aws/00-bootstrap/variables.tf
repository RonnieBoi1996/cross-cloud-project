variable "region" {
  description = "AWS region for the state bucket."
  type        = string
  default     = "eu-west-1"
}

variable "state_bucket_name" {
  description = "Name of the S3 bucket that holds Terraform state for every AWS layer. Must be globally unique."
  type        = string
  default     = "ccp-roncohen-aws-tfstate"
}
