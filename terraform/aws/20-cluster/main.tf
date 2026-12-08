# Read the network built by aws/10-network (same cloud).
data "terraform_remote_state" "network" {
  backend = "s3"
  config = {
    bucket = "ccp-roncohen-aws-tfstate"
    key    = "aws/10-network/terraform.tfstate"
    region = "eu-west-1"
  }
}

locals {
  network = data.terraform_remote_state.network.outputs
}

# The admin's SSO role (AdministratorAccess permission set), looked up by name
# at plan time. This keeps the account ID out of this public repo, and makes
# the admin a FIXED identity: the result is the same whether Terraform runs
# on a laptop or in GitHub Actions.
data "aws_iam_roles" "sso_admin" {
  name_regex  = "^AWSReservedSSO_AdministratorAccess_"
  path_prefix = "/aws-reserved/sso.amazonaws.com/"
}

locals {
  admin_role_arn = one(data.aws_iam_roles.sso_admin.arns) # fails loudly if there isn't exactly one match
}

# -----------------------------------------------------------------------------
# EKS cluster, built with the community EKS module
# (version pinned in docs/DECISIONS.md).
# -----------------------------------------------------------------------------
module "eks" {
  source  = "terraform-aws-modules/eks/aws"
  version = "21.30.2"

  name               = "ccp-aws-eks"
  kubernetes_version = var.kubernetes_version

  vpc_id     = local.network.vpc_id
  subnet_ids = local.network.private_subnet_ids # nodes and the API's network interfaces

  # --- API server access (D1.5) ---
  # The public endpoint accepts only your IP. Nodes use the private endpoint
  # inside the VPC.
  endpoint_public_access       = true
  endpoint_public_access_cidrs = var.api_allowed_cidrs
  endpoint_private_access      = true

  # --- Who may use kubectl (D1.5): EKS access entries ---
  # The admin's SSO role gets cluster-admin. It's named explicitly, NOT
  # "whoever runs Terraform" (enable_cluster_creator_admin_permissions):
  # with that setting, a CI run would swap the admin for the CI role.
  # The key "cluster_creator" keeps the existing resource addresses (that
  # role really did create the cluster), so this change doesn't replace anything.
  authentication_mode                      = "API"
  enable_cluster_creator_admin_permissions = false
  access_entries = {
    cluster_creator = {
      principal_arn = local.admin_role_arn
      policy_associations = {
        admin = {
          policy_arn   = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy"
          access_scope = { type = "cluster" }
        }
      }
    }
  }

  # Same reason for the KMS key that encrypts Secrets: fixed key administrator.
  kms_key_administrators = [local.admin_role_arn]

  # --- Pod identity (D1.6): EKS Pod Identity ---
  # Pods get AWS roles through the Pod Identity agent add-on below.
  # IRSA's per-cluster OIDC provider isn't needed, so it's off.
  enable_irsa = false

  # --- Control-plane logs ---
  # Only the audit log, kept 7 days, to limit CloudWatch cost.
  enabled_log_types                      = ["audit"]
  cloudwatch_log_group_retention_in_days = 7

  # Kubernetes Secrets are encrypted with a dedicated KMS key
  # (the module default; the key has a small monthly cost).

  # --- Managed add-ons ---
  # vpc-cni and the Pod Identity agent are installed before the nodes start,
  # so the nodes come up with networking and identity ready.
  # most_recent = the newest add-on build that supports this Kubernetes version.
  addons = {
    vpc-cni = {
      before_compute = true
    }
    eks-pod-identity-agent = {
      before_compute = true
    }
    kube-proxy = {}
    coredns    = {}
  }

  # --- Extra node security group rule (Stage 5, D5.2) ---
  # The control plane calls admission webhooks directly on the pod's port.
  # The module opens the usual webhook ports (443, 4443, 6443, 8443, 9443,
  # 10250), but istiod serves its sidecar-injection and validation webhooks on
  # 15017. Without this rule, creating a pod in a meshed namespace times out.
  node_security_group_additional_rules = {
    ingress_cluster_15017_istio_webhook = {
      description                   = "Control plane to istiod webhooks"
      protocol                      = "tcp"
      from_port                     = 15017
      to_port                       = 15017
      type                          = "ingress"
      source_cluster_security_group = true
    }
  }

  # --- Nodes: one managed node group with autoscaling limits ---
  # The scaling itself (adding and removing nodes) is done by Cluster Autoscaler in Stage 2.
  eks_managed_node_groups = {
    default = {
      name           = "ccp-aws-ng"
      ami_type       = "AL2023_x86_64_STANDARD"
      instance_types = [var.instance_type]
      capacity_type  = "ON_DEMAND"

      min_size     = var.min_nodes
      max_size     = var.max_nodes
      desired_size = var.min_nodes

      # Spread nodes across both zones.
      subnet_ids = local.network.private_subnet_ids
    }
  }
}
