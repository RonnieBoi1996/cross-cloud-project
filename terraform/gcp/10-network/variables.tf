variable "project_id" {
  type    = string
  default = "ccp-roncohen"
}

variable "region" {
  type    = string
  default = "europe-west1"
}

# Address ranges agreed in Stage 1 (D1.1). They must not overlap AWS (10.10.0.0/16).
variable "nodes_cidr" {
  description = "Primary subnet range: node IPs."
  type        = string
  default     = "10.20.0.0/20"
}

variable "pods_cidr" {
  description = "Secondary range: one IP per pod."
  type        = string
  default     = "10.21.0.0/16"
}

variable "services_cidr" {
  description = "Secondary range: Kubernetes Service (ClusterIP) addresses."
  type        = string
  default     = "10.22.0.0/20"
}
