output "state_bucket" {
  description = "Use this bucket name in every AWS layer's backend.tf."
  value       = aws_s3_bucket.state.id
}
