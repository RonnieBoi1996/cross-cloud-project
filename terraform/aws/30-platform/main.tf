# Read the EKS cluster built by aws/20-cluster (same cloud).
data "terraform_remote_state" "cluster" {
  backend = "s3"
  config = {
    bucket = "ccp-roncohen-aws-tfstate"
    key    = "aws/20-cluster/terraform.tfstate"
    region = "eu-west-1"
  }
}

data "aws_caller_identity" "current" {}

locals {
  cluster_name = data.terraform_remote_state.cluster.outputs.cluster_name
  account_id   = data.aws_caller_identity.current.account_id

  # ARN pattern for "every secret named ccp-...". AWS adds a random suffix to
  # each secret's ARN (ccp-foo-AbC123), and the * covers it.
  secret_arn_pattern = "arn:aws:secretsmanager:${var.region}:${local.account_id}:secret:${var.secret_prefix}*"
}

# -----------------------------------------------------------------------------
# Shared trust policy for EKS Pod Identity roles: "the EKS Pod Identity
# service may hand this role to a pod". Which pod gets it is decided by the
# aws_eks_pod_identity_association resources below.
# -----------------------------------------------------------------------------
data "aws_iam_policy_document" "pod_identity_trust" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole", "sts:TagSession"]

    principals {
      type        = "Service"
      identifiers = ["pods.eks.amazonaws.com"]
    }
  }
}

# =============================================================================
# 1. External Secrets Operator: READ-ONLY access to ccp-* secrets.
# =============================================================================
data "aws_iam_policy_document" "eso" {
  statement {
    sid    = "ReadProjectSecrets"
    effect = "Allow"
    actions = [
      "secretsmanager:GetSecretValue",
      "secretsmanager:DescribeSecret",
    ]
    resources = [local.secret_arn_pattern]
  }
}

resource "aws_iam_role" "eso" {
  name               = "ccp-aws-external-secrets"
  assume_role_policy = data.aws_iam_policy_document.pod_identity_trust.json
}

resource "aws_iam_role_policy" "eso" {
  name   = "read-ccp-secrets"
  role   = aws_iam_role.eso.id
  policy = data.aws_iam_policy_document.eso.json
}

# The ESO controller's service account (external-secrets/external-secrets)
# gets this role.
resource "aws_eks_pod_identity_association" "eso" {
  cluster_name    = local.cluster_name
  namespace       = "external-secrets"
  service_account = "external-secrets"
  role_arn        = aws_iam_role.eso.arn
}

# =============================================================================
# 2. Cluster Autoscaler: may resize ONLY this cluster's node groups.
#    The policy follows the Cluster Autoscaler AWS docs: read-only
#    "Describe" calls everywhere, but changes only on Auto Scaling groups
#    tagged k8s.io/cluster-autoscaler/<cluster>=owned (EKS adds this tag to
#    managed node groups automatically).
# =============================================================================
data "aws_iam_policy_document" "cluster_autoscaler" {
  statement {
    sid    = "ReadOnlyDiscovery"
    effect = "Allow"
    actions = [
      "autoscaling:DescribeAutoScalingGroups",
      "autoscaling:DescribeAutoScalingInstances",
      "autoscaling:DescribeLaunchConfigurations",
      "autoscaling:DescribeScalingActivities",
      "autoscaling:DescribeTags",
      "ec2:DescribeImages",
      "ec2:DescribeInstanceTypes",
      "ec2:DescribeLaunchTemplateVersions",
      "ec2:GetInstanceTypesFromInstanceRequirements",
      "eks:DescribeNodegroup",
    ]
    resources = ["*"] # these Describe calls don't support narrower resources
  }

  statement {
    sid    = "ScaleOnlyThisCluster"
    effect = "Allow"
    actions = [
      "autoscaling:SetDesiredCapacity",
      "autoscaling:TerminateInstanceInAutoScalingGroup",
    ]
    resources = ["*"]

    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/k8s.io/cluster-autoscaler/${local.cluster_name}"
      values   = ["owned"]
    }
  }
}

resource "aws_iam_role" "cluster_autoscaler" {
  name               = "ccp-aws-cluster-autoscaler"
  assume_role_policy = data.aws_iam_policy_document.pod_identity_trust.json
}

resource "aws_iam_role_policy" "cluster_autoscaler" {
  name   = "scale-ccp-node-groups"
  role   = aws_iam_role.cluster_autoscaler.id
  policy = data.aws_iam_policy_document.cluster_autoscaler.json
}

resource "aws_eks_pod_identity_association" "cluster_autoscaler" {
  cluster_name    = local.cluster_name
  namespace       = "kube-system"
  service_account = "cluster-autoscaler"
  role_arn        = aws_iam_role.cluster_autoscaler.arn
}

# =============================================================================
# 3. GitHub Actions -> AWS (OIDC), for the daily secret drift check (D2.7).
#
# The GitHub OIDC provider already exists in this account (another project
# created it, and there can only be one per account). We only READ it here,
# so this project never changes or deletes it.
# =============================================================================
data "aws_iam_openid_connect_provider" "github" {
  url = "https://token.actions.githubusercontent.com"
}

data "aws_iam_policy_document" "github_drift_trust" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [data.aws_iam_openid_connect_provider.github.arn]
    }

    # The token must be meant for AWS STS...
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }

    # ...and come from THIS repo's main branch only (scheduled and manual runs
    # of the drift check run on main). Other branches, forks and PRs can't
    # assume the role.
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = ["repo:${var.github_repository}:ref:refs/heads/main"]
    }
  }
}

data "aws_iam_policy_document" "github_drift" {
  statement {
    sid       = "ReadProjectSecrets"
    effect    = "Allow"
    actions   = ["secretsmanager:GetSecretValue", "secretsmanager:DescribeSecret"]
    resources = [local.secret_arn_pattern]
  }

  # Listing returns names and metadata only, never values. AWS doesn't allow
  # restricting ListSecrets to specific secrets.
  statement {
    sid       = "ListSecretNames"
    effect    = "Allow"
    actions   = ["secretsmanager:ListSecrets"]
    resources = ["*"]
  }
}

resource "aws_iam_role" "github_drift" {
  name                 = "ccp-aws-github-secrets-drift"
  assume_role_policy   = data.aws_iam_policy_document.github_drift_trust.json
  max_session_duration = 3600
}

resource "aws_iam_role_policy" "github_drift" {
  name   = "read-ccp-secrets"
  role   = aws_iam_role.github_drift.id
  policy = data.aws_iam_policy_document.github_drift.json
}
