# =============================================================================
# Stage 5: the Istio east-west gateway on GKE (D5.4).
#
# The AWS collectors reach the GCP telemetry services through this gateway,
# over mTLS on port 15443. Two pieces:
#   1. A reserved public IP. The gateway's Service asks for it by NAME
#      (GKE annotation), so the IP itself never appears in Git.
#   2. Firewall rules so that ONLY the AWS NAT IP can reach port 15443 on
#      that address. GKE adds its own "allow from anywhere" rule (priority
#      1000) for every LoadBalancer Service; our deny (900) wins over it, and
#      our allow for the AWS NAT (800) wins over the deny.
#      Only port 15443 is restricted: the load balancer's health checks also
#      target this address (on other ports) and must keep working.
# =============================================================================

resource "google_compute_address" "eastwest" {
  name         = "ccp-gcp-eastwest-ip"
  region       = var.region
  address_type = "EXTERNAL"
  network_tier = "PREMIUM"
  description  = "cross-cloud-project: Istio east-west gateway load balancer (D5.4)"
  labels       = { stage = "5" }
}

data "terraform_remote_state" "network" {
  backend = "gcs"
  config = {
    bucket = "ccp-roncohen-gcp-tfstate"
    prefix = "gcp/10-network"
  }
}

# Allow: the AWS NAT IP(s) to the gateway's mTLS port.
# With no NAT IP given (e.g. a local plan without TF_VAR_aws_nat_cidrs), this
# rule is not created and the deny below blocks everyone: it fails closed.
resource "google_compute_firewall" "eastwest_allow_aws" {
  count       = length(var.aws_nat_cidrs) > 0 ? 1 : 0
  name        = "ccp-gcp-eastwest-allow-aws"
  network     = data.terraform_remote_state.network.outputs.network_id
  description = "Only the AWS NAT may reach the Istio east-west gateway (D5.4)"
  direction   = "INGRESS"
  priority    = 800

  source_ranges      = var.aws_nat_cidrs
  destination_ranges = ["${google_compute_address.eastwest.address}/32"]

  allow {
    protocol = "tcp"
    ports    = ["15443"]
  }
}

# Deny: everyone else, on the same port and address.
resource "google_compute_firewall" "eastwest_deny_others" {
  name        = "ccp-gcp-eastwest-deny-others"
  network     = data.terraform_remote_state.network.outputs.network_id
  description = "Block the Istio east-west gateway for all but the AWS NAT (D5.4)"
  direction   = "INGRESS"
  priority    = 900

  source_ranges      = ["0.0.0.0/0"]
  destination_ranges = ["${google_compute_address.eastwest.address}/32"]

  deny {
    protocol = "tcp"
    ports    = ["15443"]
  }
}
