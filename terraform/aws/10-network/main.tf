# -----------------------------------------------------------------------------
# VPC for the EKS cluster, built with the community VPC module
# (version pinned in docs/DECISIONS.md).
#
# Layout of 10.10.0.0/16:
#   private subnets (nodes and pods)  10.10.0.0/19, 10.10.32.0/19   ~8,000 IPs each
#   public subnets (load balancers, NAT)  10.10.128.0/24, 10.10.129.0/24
#
# With the AWS VPC CNI, EKS pods take IPs from the private subnets,
# which is why those are large.
# -----------------------------------------------------------------------------
module "vpc" {
  source  = "terraform-aws-modules/vpc/aws"
  version = "6.9.0"

  name = "ccp-aws-vpc"
  cidr = var.vpc_cidr
  azs  = var.azs

  private_subnets = ["10.10.0.0/19", "10.10.32.0/19"]
  public_subnets  = ["10.10.128.0/24", "10.10.129.0/24"]

  # A single NAT gateway for the whole VPC (D1.3), to save cost.
  # Trade-off: if its zone fails, private subnets lose outbound internet.
  enable_nat_gateway     = true
  single_nat_gateway     = true
  one_nat_gateway_per_az = false

  # Required by EKS and its load balancers.
  enable_dns_hostnames = true
  enable_dns_support   = true

  # These tags tell Kubernetes load-balancer controllers which subnets to use:
  # internet-facing load balancers go in public subnets, internal ones in private.
  public_subnet_tags = {
    "kubernetes.io/role/elb" = "1"
  }
  private_subnet_tags = {
    "kubernetes.io/role/internal-elb" = "1"
  }
}
