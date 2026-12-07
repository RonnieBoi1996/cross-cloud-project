output "github_drift_role_arn" {
  description = "Set as the AWS_DRIFT_ROLE_ARN secret of the GitHub repo. It isn't a credential, but a secret keeps the account ID masked in the public Actions logs."
  value       = aws_iam_role.github_drift.arn
}

output "eso_role_arn" {
  value = aws_iam_role.eso.arn
}

output "cluster_autoscaler_role_arn" {
  value = aws_iam_role.cluster_autoscaler.arn
}
