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

output "project_zone_name" {
  value = aws_route53_zone.project.name
}

output "project_zone_name_servers" {
  value = aws_route53_zone.project.name_servers
}

output "cert_manager_role_arn" {
  value = aws_iam_role.cert_manager.arn
}

output "cert_manager_gke_role_arn" {
  description = "Assumed by cert-manager on GKE. The manifests build it from the account ID (D4.3), so the ID never enters Git."
  value       = aws_iam_role.cert_manager_gke.arn
}

output "load_balancer_controller_role_arn" {
  value = aws_iam_role.load_balancer_controller.arn
}
