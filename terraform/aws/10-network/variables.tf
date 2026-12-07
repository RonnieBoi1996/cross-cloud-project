variable "region" {
  type    = string
  default = "eu-west-1"
}

variable "azs" {
  description = "Two availability zones (EKS requires subnets in at least two)."
  type        = list(string)
  default     = ["eu-west-1a", "eu-west-1b"]
}

variable "vpc_cidr" {
  description = "VPC range (D1.1). Must not overlap GCP (10.20-10.22.x)."
  type        = string
  default     = "10.10.0.0/16"
}
