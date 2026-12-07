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
