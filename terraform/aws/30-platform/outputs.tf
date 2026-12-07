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

output "github_image_push_role_arn" {
  description = "Stored in the image-release environment's AWS_IMAGE_PUSH_ROLE_ARN secret (masks the account ID in public logs)."
  value       = aws_iam_role.github_image_push.arn
}

output "ecr_repository_url" {
  description = "Stored in the image-release environment's AWS_ECR_REPOSITORY secret (contains the account ID)."
  value       = aws_ecr_repository.weatherapp.repository_url
}

output "policy_controller_role_arn" {
  value = aws_iam_role.policy_controller.arn
}
