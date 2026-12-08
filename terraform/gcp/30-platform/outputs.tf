output "telemetry_buckets" {
  description = "Bucket name per component, for the Stage 6 Helm values."
  value       = { for k, b in google_storage_bucket.telemetry : k => b.name }
}

output "gateway_address_name" {
  description = "Referenced by name from Envoy Gateway's Service annotation."
  value       = google_compute_address.gateway.name
}

output "eastwest_address_name" {
  description = "Referenced by name from the Istio east-west gateway's Service annotation."
  value       = google_compute_address.eastwest.name
}
