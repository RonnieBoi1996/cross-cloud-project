# =============================================================================
# Stage 4: cert-manager may answer DNS-01 challenges in the project zone.
#
# Fixed design: only route53:ChangeResourceRecordSets on the ONE hosted zone,
# plus route53:GetChange and route53:ListHostedZonesByName. These are exactly
# the three calls cert-manager v1.21.3's Route 53 solver makes.
#
# Two roles with the same permissions:
#   - ccp-aws-cert-manager:     EKS, through Pod Identity (normal setup).
#   - ccp-aws-cert-manager-gke: GKE, through OIDC federation from GKE into AWS.
#     AWS trusts the GKE cluster's token issuer; only the service account
#     cert-manager/route53-dns01, with a token meant for AWS STS, may
#     assume the role. No static AWS keys anywhere.
# =============================================================================

data "aws_iam_policy_document" "cert_manager_dns01" {
  statement {
    sid       = "ChangeRecordsInProjectZoneOnly"
    effect    = "Allow"
    actions   = ["route53:ChangeResourceRecordSets"]
    resources = [aws_route53_zone.project.arn]
  }

  statement {
    sid       = "WaitForChanges"
    effect    = "Allow"
    actions   = ["route53:GetChange"]
    resources = ["arn:aws:route53:::change/*"]
  }

  # Finds the zone ID from the domain name, so no zone ID is written in the
  # manifests (a rebuilt zone gets a new ID). AWS allows no narrower resource.
  statement {
    sid       = "FindZoneByName"
    effect    = "Allow"
    actions   = ["route53:ListHostedZonesByName"]
    resources = ["*"]
  }
}

# --- EKS: Pod Identity -------------------------------------------------------
resource "aws_iam_role" "cert_manager" {
  name               = "ccp-aws-cert-manager"
  assume_role_policy = data.aws_iam_policy_document.pod_identity_trust.json
  tags               = local.stage4_tags
}

resource "aws_iam_role_policy" "cert_manager" {
  name   = "dns01-project-zone"
  role   = aws_iam_role.cert_manager.id
  policy = data.aws_iam_policy_document.cert_manager_dns01.json
}

resource "aws_eks_pod_identity_association" "cert_manager" {
  cluster_name    = local.cluster_name
  namespace       = "cert-manager"
  service_account = "cert-manager"
  role_arn        = aws_iam_role.cert_manager.arn
  tags            = local.stage4_tags
}

# --- GKE: OIDC federation into AWS ------------------------------------------
# AWS checks GKE's tokens against the public keys published at this issuer.
# The issuer is a fixed URL built from the GCP project, zone and cluster name,
# so it's passed as a variable: AWS code never reads GCP state.
resource "aws_iam_openid_connect_provider" "gke" {
  url            = var.gke_oidc_issuer
  client_id_list = ["sts.amazonaws.com"] # the token audience cert-manager uses by default
  tags           = local.stage4_tags
}

locals {
  # Token claims are checked against "<issuer without https://>:sub" and ":aud".
  gke_issuer_host = trimprefix(var.gke_oidc_issuer, "https://")
}

data "aws_iam_policy_document" "cert_manager_gke_trust" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.gke.arn]
    }

    # The token must be meant for AWS STS...
    condition {
      test     = "StringEquals"
      variable = "${local.gke_issuer_host}:aud"
      values   = ["sts.amazonaws.com"]
    }

    # ...and belong to cert-manager's dedicated DNS-01 service account only.
    condition {
      test     = "StringEquals"
      variable = "${local.gke_issuer_host}:sub"
      values   = ["system:serviceaccount:cert-manager:route53-dns01"]
    }
  }
}

resource "aws_iam_role" "cert_manager_gke" {
  name                 = "ccp-aws-cert-manager-gke"
  assume_role_policy   = data.aws_iam_policy_document.cert_manager_gke_trust.json
  max_session_duration = 3600
  tags                 = local.stage4_tags
}

resource "aws_iam_role_policy" "cert_manager_gke" {
  name   = "dns01-project-zone"
  role   = aws_iam_role.cert_manager_gke.id
  policy = data.aws_iam_policy_document.cert_manager_dns01.json
}
