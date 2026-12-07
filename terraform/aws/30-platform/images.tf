# =============================================================================
# Stage 3: container images on AWS (D3.4, D3.5, D3.8, D3.11).
#
#   - One ECR repository for the weather app.
#   - A push role for GitHub Actions, usable ONLY by jobs running in the
#     GitHub environment "image-release" (which only main can use).
#   - Read access to that repository for the Sigstore policy-controller,
#     which must fetch signatures to check them.
#
# EKS nodes already pull from ECR through the AWS managed policy
# AmazonEC2ContainerRegistryReadOnly on the node role (D3.10, kept on purpose:
# EKS's own system images come from AWS-owned ECR repositories).
# =============================================================================

locals {
  stage3_tags = { stage = "3" } # overrides the provider's default stage tag
}

resource "aws_ecr_repository" "weatherapp" {
  name = "ccp-weatherapp"

  # Tags can never be moved to different content (D3.11)...
  image_tag_mutability = "IMMUTABLE_WITH_EXCLUSION"

  # ...except cosign's signature tags ("sha256-<digest>.sig"). In the classic
  # signature format, cosign adds each new signature to that same tag, so it
  # must stay writable. The image itself is still found by its digest.
  image_tag_mutability_exclusion_filter {
    filter      = "sha256-*"
    filter_type = "WILDCARD"
  }

  # Trivy scans in CI (D3.9), so ECR's own scanner stays off.
  image_scanning_configuration {
    scan_on_push = false
  }

  encryption_configuration {
    encryption_type = "AES256"
  }

  # Refuse to delete the repository while it still holds images.
  force_delete = false

  tags = local.stage3_tags
}

# Retention (D3.11): the last 5 app images and their 5 signatures.
# Lower rule numbers are evaluated first.
resource "aws_ecr_lifecycle_policy" "weatherapp" {
  repository = aws_ecr_repository.weatherapp.name

  policy = jsonencode({
    rules = [
      {
        rulePriority = 1
        description  = "Delete untagged leftovers after 7 days"
        selection = {
          tagStatus   = "untagged"
          countType   = "sinceImagePushed"
          countUnit   = "days"
          countNumber = 7
        }
        action = { type = "expire" }
      },
      {
        rulePriority = 2
        description  = "Keep the 5 newest app images (tags git-<commit>)"
        selection = {
          tagStatus     = "tagged"
          tagPrefixList = ["git-"]
          countType     = "imageCountMoreThan"
          countNumber   = 5
        }
        action = { type = "expire" }
      },
      {
        rulePriority = 3
        description  = "Keep the 5 newest cosign signatures"
        selection = {
          tagStatus     = "tagged"
          tagPrefixList = ["sha256-"]
          countType     = "imageCountMoreThan"
          countNumber   = 5
        }
        action = { type = "expire" }
      },
    ]
  })
}

# -----------------------------------------------------------------------------
# Push role for GitHub Actions (D3.5): reuses the existing GitHub OIDC
# provider (read only, see the drift-check section in main.tf).
# -----------------------------------------------------------------------------
data "aws_iam_policy_document" "github_image_push_trust" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [data.aws_iam_openid_connect_provider.github.arn]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }

    # Only jobs in the "image-release" environment. That environment only
    # accepts runs from main, so PRs and other branches can't push images.
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = ["${var.github_subject_prefix}:environment:image-release"]
    }
  }
}

data "aws_iam_policy_document" "github_image_push" {
  # Getting a registry login token can't be limited to one repository.
  statement {
    sid       = "RegistryLogin"
    effect    = "Allow"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }

  # Push and read (cosign reads the image and writes the signature),
  # on this one repository only.
  statement {
    sid    = "PushWeatherapp"
    effect = "Allow"
    actions = [
      "ecr:BatchCheckLayerAvailability",
      "ecr:BatchGetImage",
      "ecr:CompleteLayerUpload",
      "ecr:DescribeImages",
      "ecr:GetDownloadUrlForLayer",
      "ecr:InitiateLayerUpload",
      "ecr:PutImage",
      "ecr:UploadLayerPart",
    ]
    resources = [aws_ecr_repository.weatherapp.arn]
  }
}

resource "aws_iam_role" "github_image_push" {
  name                 = "ccp-aws-github-image-push"
  assume_role_policy   = data.aws_iam_policy_document.github_image_push_trust.json
  max_session_duration = 3600
  tags                 = local.stage3_tags
}

resource "aws_iam_role_policy" "github_image_push" {
  name   = "push-ccp-weatherapp"
  role   = aws_iam_role.github_image_push.id
  policy = data.aws_iam_policy_document.github_image_push.json
}

# -----------------------------------------------------------------------------
# Sigstore policy-controller (D3.8): read-only on this repository, so it can
# fetch an image's signature before letting a pod start.
# -----------------------------------------------------------------------------
data "aws_iam_policy_document" "policy_controller" {
  statement {
    sid       = "RegistryLogin"
    effect    = "Allow"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }

  statement {
    sid    = "ReadWeatherapp"
    effect = "Allow"
    actions = [
      "ecr:BatchGetImage",
      "ecr:DescribeImages",
      "ecr:GetDownloadUrlForLayer",
    ]
    resources = [aws_ecr_repository.weatherapp.arn]
  }
}

resource "aws_iam_role" "policy_controller" {
  name               = "ccp-aws-policy-controller"
  assume_role_policy = data.aws_iam_policy_document.pod_identity_trust.json
  tags               = local.stage3_tags
}

resource "aws_iam_role_policy" "policy_controller" {
  name   = "read-ccp-weatherapp"
  role   = aws_iam_role.policy_controller.id
  policy = data.aws_iam_policy_document.policy_controller.json
}

resource "aws_eks_pod_identity_association" "policy_controller" {
  cluster_name    = local.cluster_name
  namespace       = "cosign-system"
  service_account = "policy-controller-webhook"
  role_arn        = aws_iam_role.policy_controller.arn
  tags            = local.stage3_tags
}
