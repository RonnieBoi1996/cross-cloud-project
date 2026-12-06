variable "region" {
  type    = string
  default = "eu-west-1"
}

variable "kubernetes_version" {
  description = "Pinned in docs/DECISIONS.md."
  type        = string
  default     = "1.36"
}

variable "instance_type" {
  description = "Node instance type (D1.2): 2 vCPU / 8 GB."
  type        = string
  default     = "m7i.large"
}

variable "min_nodes" {
  type    = number
  default = 2
}

variable "max_nodes" {
  description = "Autoscaling ceiling (D1.7). Pending your confirmation in the plan review."
  type        = number
  default     = 3
}

variable "api_allowed_cidrs" {
  description = <<-EOT
    The only source IPs allowed to reach the EKS public API endpoint (D1.5): your own IP.
    Set it in terraform.tfvars (git-ignored, because the repo is public).
  EOT
  type        = list(string)
}
