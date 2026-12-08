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
# API authorized networks. CI reads this output and passes it to
# gcp/20-cluster as TF_VAR_aws_nat_cidrs (D2.10); the GCP Terraform code never
# reads AWS state itself.
output "nat_public_ips" {
  value = module.vpc.nat_public_ips
}
