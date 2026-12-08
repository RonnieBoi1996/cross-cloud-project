# Read the network built by gcp/10-network (same cloud).
data "terraform_remote_state" "network" {
  backend = "gcs"
  config = {
    bucket = "ccp-roncohen-gcp-tfstate"
    prefix = "gcp/10-network"
  }
}

locals {
  network = data.terraform_remote_state.network.outputs
}

# -----------------------------------------------------------------------------
# Service account for the nodes.
#
# By default, GKE nodes run as the Compute Engine default service account,
# which has the very broad "Editor" role. We use a dedicated account with
# only the permissions a node needs (writing logs and metrics).
# Pods never use this identity: they get their own through Workload Identity.
# -----------------------------------------------------------------------------
resource "google_service_account" "nodes" {
  account_id   = "ccp-gcp-gke-nodes"
  display_name = "GKE node service account (cross-cloud-project)"
}

resource "google_project_iam_member" "nodes_default_role" {
  project = var.project_id
  role    = "roles/container.defaultNodeServiceAccount"
  member  = "serviceAccount:${google_service_account.nodes.email}"
}

# -----------------------------------------------------------------------------
# The GKE cluster (control plane).
# -----------------------------------------------------------------------------
resource "google_container_cluster" "this" {
  name     = "ccp-gcp-gke"
  location = var.zone # one zone = a zonal cluster

  network    = local.network.network_id
  subnetwork = local.network.subnet_id

  # Use the Regular release channel, starting at 1.36.
  release_channel {
    channel = "REGULAR"
  }
  min_master_version = var.kubernetes_version

  # Block automatic *minor* upgrades (1.36 -> 1.37) so both clouds stay on 1.36.
  # Patch upgrades (1.36.x) still happen automatically.
  # The exclusion lasts until 1.36 reaches end of support.
  maintenance_policy {
    # Allow maintenance only on weekend nights (UTC).
    recurring_window {
      start_time = "2026-12-05T01:00:00Z"
      end_time   = "2026-12-05T05:00:00Z"
      recurrence = "FREQ=WEEKLY;BYDAY=SA,SU"
    }

    maintenance_exclusion {
      exclusion_name = "stay-on-1-36"
      start_time     = "2026-12-07T00:00:00Z"
      exclusion_options {
        scope             = "NO_MINOR_UPGRADES"
        end_time_behavior = "UNTIL_END_OF_SUPPORT"
      }
    }
  }

  # Create the cluster with no default node pool. Nodes come only from the
  # separately managed pool below. (On GKE 1.36.4+ this replaces the older
  # "create, then remove the default pool" pattern.)
  initial_node_count = 0

  # VPC-native networking: pods and services use the subnet's secondary ranges.
  networking_mode = "VPC_NATIVE"
  ip_allocation_policy {
    cluster_secondary_range_name  = local.network.pods_range_name
    services_secondary_range_name = local.network.services_range_name
  }

  # Nodes get only private IPs. They reach the internet through Cloud NAT.
  # The control plane keeps a public endpoint, limited to authorized networks.
  private_cluster_config {
    enable_private_nodes    = true
    enable_private_endpoint = false
  }

  # Only these source IPs may reach the API server (D1.4).
  master_authorized_networks_config {
    gcp_public_cidrs_access_enabled = false

    dynamic "cidr_blocks" {
      # Your fixed IPs plus the AWS NAT IP(s) that CI passes in (D2.10).
      for_each = concat(
        var.authorized_networks,
        [for i, cidr in var.aws_nat_cidrs : { name = "aws-nat-${i}", cidr = cidr }],
      )
      content {
        display_name = cidr_blocks.value.name
        cidr_block   = cidr_blocks.value.cidr
      }
    }
  }

  # Workload Identity: lets a Kubernetes service account act as a GCP
  # identity, with no key files.
  workload_identity_config {
    workload_pool = "${var.project_id}.svc.id.goog"
  }

  # Turn off basic auth and client certificates. Access is by Google identity only.
  master_auth {
    client_certificate_config {
      issue_client_certificate = false
    }
  }

  resource_labels = {
    component = "gke"
  }

  deletion_protection = var.deletion_protection
}

# -----------------------------------------------------------------------------
# Node pool with autoscaling (GKE's built-in cluster autoscaler).
# -----------------------------------------------------------------------------
resource "google_container_node_pool" "default" {
  name     = "ccp-gcp-pool"
  location = var.zone
  cluster  = google_container_cluster.this.name

  initial_node_count = var.min_nodes

  autoscaling {
    min_node_count = var.min_nodes
    max_node_count = var.max_nodes
  }

  # GKE repairs broken nodes and keeps node patch versions in step with the control plane.
  management {
    auto_repair  = true
    auto_upgrade = true # required by release channels
  }

  node_config {
    machine_type = var.machine_type
    disk_type    = "pd-balanced"
    disk_size_gb = 50
    image_type   = "COS_CONTAINERD"

    service_account = google_service_account.nodes.email
    # Broad OAuth scope. Actual access is limited by IAM roles. This is Google's recommended setting.
    oauth_scopes = ["https://www.googleapis.com/auth/cloud-platform"]

    # Pods see the Workload Identity metadata server, not the node's identity.
    workload_metadata_config {
      mode = "GKE_METADATA"
    }

    shielded_instance_config {
      enable_secure_boot          = true
      enable_integrity_monitoring = true
    }

    resource_labels = {
      component = "gke-nodes"
    }
  }

  # GKE manages the node count once the autoscaler is running.
  lifecycle {
    ignore_changes = [initial_node_count]
  }
}
