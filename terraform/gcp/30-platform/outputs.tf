output "telemetry_buckets" {
  description = "Bucket name per component, for the Stage 6 Helm values."
  value       = { for k, b in google_storage_bucket.telemetry : k => b.name }
}
