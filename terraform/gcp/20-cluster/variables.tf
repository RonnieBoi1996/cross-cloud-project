variable "project_id" {
  type    = string
  default = "ccp-roncohen"
}

variable "region" {
  type    = string
  default = "europe-west1"
}

variable "zone" {
  description = "Zonal cluster (D1.3): control plane and nodes live in this one zone."
  type        = string
  default     = "europe-west1-b"
}

variable "kubernetes_version" {
  description = "Minor version, pinned in docs/DECISIONS.md. GKE picks the newest patch."
  type        = string
  default     = "1.36"
}

variable "machine_type" {
  description = "Node machine type (D1.2): 2 vCPU / 8 GB."
  type        = string
  default     = "e2-standard-2"
}

variable "min_nodes" {
  type    = number
  default = 2
}

variable "max_nodes" {
  description = "Autoscaling ceiling (D1.7). Pending your confirmation in the plan review."
  type        = number
  default     = 4
}

variable "authorized_networks" {
  description = <<-EOT
    Fixed source IPs allowed to reach the GKE API server (D1.4), e.g. your
    own IP. The AWS NAT IP is NOT listed here: it comes from aws_nat_cidrs.
    Set these in terraform.tfvars (git-ignored, because the repo is public).
  EOT
  type = list(object({
    name = string
    cidr = string
  }))
}

variable "aws_nat_cidrs" {
  description = <<-EOT
    The AWS NAT gateway IP(s) as /32 CIDRs, also allowed to reach the GKE API
    (D1.4). CI reads them from aws/10-network's output "nat_public_ips" just
    before planning this layer (D2.10), so a rebuilt NAT is picked up
    automatically. For a local plan, set TF_VAR_aws_nat_cidrs yourself, or
    the plan will remove the AWS NAT from the list.
  EOT
  type        = list(string)
  default     = []
}

variable "deletion_protection" {
  description = "When true, GKE refuses to delete the cluster. Set false on purpose before a teardown."
  type        = bool
  default     = true
}
