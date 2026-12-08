variable "project_id" {
  type    = string
  default = "ccp-roncohen"
}

variable "region" {
  type    = string
  default = "europe-west1"
}

variable "telemetry_retention_days" {
  description = "Bucket backstop: objects are deleted this many days after creation (7-day retention + 1 day)."
  type        = number
  default     = 8
}

variable "observability_namespace" {
  description = "Kubernetes namespace where Mimir, Loki and Tempo will run (Stage 6)."
  type        = string
  default     = "observability"
}

variable "aws_nat_cidrs" {
  description = <<-EOT
    The AWS NAT gateway IP(s) as /32 CIDRs: the only sources allowed to reach
    the Istio east-west gateway (D5.4). CI reads them from aws/10-network's
    output "nat_public_ips" just before planning this layer (D2.10a), so a
    rebuilt NAT is picked up automatically. For a local plan, set
    TF_VAR_aws_nat_cidrs yourself; without it the allow rule is removed and
    nobody can reach the gateway (fails closed).
  EOT
  type        = list(string)
  default     = []
}
