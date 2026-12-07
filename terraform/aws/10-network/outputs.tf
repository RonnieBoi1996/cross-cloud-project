# Read by aws/20-cluster (same cloud, so terraform_remote_state is allowed).
output "vpc_id" {
  value = module.vpc.vpc_id
}

output "private_subnet_ids" {
  value = module.vpc.private_subnets
}

output "public_subnet_ids" {
  value = module.vpc.public_subnets
}

# The fixed public IP that EKS traffic leaves from. GCP needs it for the GKE
# API authorized networks (passed by hand, never by cross-cloud remote state).
output "nat_public_ips" {
  value = module.vpc.nat_public_ips
}
