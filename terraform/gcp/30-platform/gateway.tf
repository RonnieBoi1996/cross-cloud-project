# =============================================================================
# Stage 4: a reserved public IP for the GKE gateway's load balancer (D4.1).
#
# Envoy Gateway's Service asks for this address by NAME (GKE annotation
# networking.gke.io/load-balancer-ip-addresses), so the IP itself never
# appears in Git. It stays the same when the Service or Envoy is recreated,
# which the Route 53 failover record (Stage 7) relies on.
# Note: a reserved address that no load balancer uses is still billed.
# =============================================================================

resource "google_compute_address" "gateway" {
  name         = "ccp-gcp-gateway-ip"
  region       = var.region
  address_type = "EXTERNAL"
  network_tier = "PREMIUM"
  description  = "cross-cloud-project: Envoy Gateway load balancer (D4.1)"
  labels       = { stage = "4" }
}
