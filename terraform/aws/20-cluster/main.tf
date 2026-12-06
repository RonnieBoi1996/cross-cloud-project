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
  # The identity that creates the cluster (your SSO admin role) gets
  # cluster-admin. More entries can be added later in `access_entries`.
  authentication_mode                      = "API"
  enable_cluster_creator_admin_permissions = true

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
