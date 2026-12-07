# =============================================================================
# GitHub Actions identities for Terraform (D2.9). Applied LOCALLY, because CI
# can't create its own access.
#
#   ccp-aws-github-tf-plan   READ-ONLY. Used by pull requests and by the plan
#                            on main. Plans run with -lock=false, so this role
#                            never writes anything, not even the state lock.
#   ccp-aws-github-tf-apply  ADMIN. Only jobs in the "production" GitHub
#                            environment can assume it, and that environment
#                            waits for the owner's manual approval.
#
# The GitHub OIDC provider already exists in this account (another project
# created it). We only READ it here, and never change or delete it.
# =============================================================================

variable "github_repository" {
  description = "GitHub repository (owner/name) allowed to assume the CI roles."
  type        = string
  default     = "RonnieBoi1996/cross-cloud-project"
}

variable "github_subject_prefix" {
  description = <<-EOT
    Start of the "sub" claim in this repo's GitHub OIDC tokens. GitHub uses the
    *immutable* format, with numeric owner and repo IDs:
      repo:<owner>@<owner-id>/<repo>@<repo-id>:<context>
    If the repo were deleted and recreated under the same name, the IDs would
    change and old trust would stop matching, which is safer than names alone.
    Check: gh api repos/<owner>/<repo>/actions/oidc/customization/sub
  EOT
  type        = string
  default     = "repo:RonnieBoi1996@173453917/cross-cloud-project@1485486384"
}

data "aws_iam_openid_connect_provider" "github" {
  url = "https://token.actions.githubusercontent.com"
}

# Trust policy builder: GitHub tokens for this repo, with the given "sub" (subject) claims.
#   repo:<repo>:pull_request              a pull_request job
#   repo:<repo>:ref:refs/heads/main       a push job on main
#   repo:<repo>:environment:production    a job in the protected environment
data "aws_iam_policy_document" "github_trust" {
  for_each = {
    plan  = ["${var.github_subject_prefix}:pull_request", "${var.github_subject_prefix}:ref:refs/heads/main"]
    apply = ["${var.github_subject_prefix}:environment:production"]
  }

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

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = each.value
    }
  }
}

# --- Plan role: read-only ----------------------------------------------------
resource "aws_iam_role" "github_tf_plan" {
  name                 = "ccp-aws-github-tf-plan"
  description          = "Terraform plan from GitHub Actions (read-only)"
  assume_role_policy   = data.aws_iam_policy_document.github_trust["plan"].json
  max_session_duration = 3600
}

# AWS-managed ReadOnlyAccess: Describe/Get/List on everything, which is what
# terraform plan needs to refresh state. It includes reading S3 objects (such as
# the state files), but NOT secret values in Secrets Manager.
resource "aws_iam_role_policy_attachment" "github_tf_plan" {
  role       = aws_iam_role.github_tf_plan.name
  policy_arn = "arn:aws:iam::aws:policy/ReadOnlyAccess"
}

# --- Apply role: admin, behind the approval gate -----------------------------
# Admin-equivalent on purpose (D2.9b): applies create IAM roles, and an identity
# that can create IAM roles can effectively grant itself anything. The protection
# is in WHO can assume it: only the "production" environment, after manual approval.
resource "aws_iam_role" "github_tf_apply" {
  name                 = "ccp-aws-github-tf-apply"
  description          = "Terraform apply from GitHub Actions (production environment only)"
  assume_role_policy   = data.aws_iam_policy_document.github_trust["apply"].json
  max_session_duration = 3600
}

resource "aws_iam_role_policy_attachment" "github_tf_apply" {
  role       = aws_iam_role.github_tf_apply.name
  policy_arn = "arn:aws:iam::aws:policy/AdministratorAccess"
}

output "github_tf_plan_role_arn" {
  value = aws_iam_role.github_tf_plan.arn
}

output "github_tf_apply_role_arn" {
  value = aws_iam_role.github_tf_apply.arn
}
