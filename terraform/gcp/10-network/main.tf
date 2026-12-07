# -----------------------------------------------------------------------------
# VPC network for the GKE cluster.
#
# Plain resources rather than a module: a GCP network is only a few
# resources, and this way every setting is visible here.
# -----------------------------------------------------------------------------

# A "custom mode" VPC: no subnets are created automatically.
resource "google_compute_network" "this" {
  name                    = "ccp-gcp-vpc"
  auto_create_subnetworks = false
  routing_mode            = "REGIONAL"
}

# One subnet in the region. Nodes take addresses from the primary range.
# Pods and Services take addresses from the two named secondary ranges
# (a "VPC-native" GKE cluster).
resource "google_compute_subnetwork" "gke" {
  name          = "ccp-gcp-gke-subnet"
  region        = var.region
  network       = google_compute_network.this.id
  ip_cidr_range = var.nodes_cidr

  secondary_ip_range {
    range_name    = "pods"
    ip_cidr_range = var.pods_cidr
  }

  secondary_ip_range {
    range_name    = "services"
    ip_cidr_range = var.services_cidr
  }

  # Lets nodes without public IPs reach Google APIs (GCS, Artifact Registry)
  # over Google's network instead of through NAT.
  private_ip_google_access = true
}

# -----------------------------------------------------------------------------
# Outbound internet for private nodes (they have no public IPs).
# Cloud NAT runs on a Cloud Router.
# -----------------------------------------------------------------------------
resource "google_compute_router" "this" {
  name    = "ccp-gcp-router"
  region  = var.region
  network = google_compute_network.this.id
}

resource "google_compute_router_nat" "this" {
  name   = "ccp-gcp-nat"
  router = google_compute_router.this.name
  region = var.region

  # GCP picks and manages the external IPs automatically.
  nat_ip_allocate_option             = "AUTO_ONLY"
  source_subnetwork_ip_ranges_to_nat = "ALL_SUBNETWORKS_ALL_IP_RANGES"

  # Log only connection errors, to keep log volume (and cost) low.
  log_config {
    enable = true
    filter = "ERRORS_ONLY"
  }
}
