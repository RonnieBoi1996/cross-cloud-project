data "google_project" "this" {
  project_id = var.project_id
}

# The Workload Identity pool (<project>.svc.id.goog) only exists once a GKE
# cluster with Workload Identity has been created. Reading it from the cluster
# layer's state makes that order explicit: apply gcp/20-cluster first.
data "terraform_remote_state" "cluster" {
  backend = "gcs"
  config = {
    bucket = "ccp-roncohen-gcp-tfstate"
    prefix = "gcp/20-cluster"
  }
}

# -----------------------------------------------------------------------------
# One GCS bucket each for Mimir (metrics), Loki (logs) and Tempo (traces).
#
# Retention is 7 days, configured inside each component in Stage 6.
# The bucket lifecycle rule (8 days) is a backstop in case that setting fails.
# -----------------------------------------------------------------------------
locals {
  # component name => Kubernetes service account that may use the bucket
  telemetry = {
    mimir = "mimir"
    loki  = "loki"
    tempo = "tempo"
  }

  # Prefix of every Workload Identity principal in this project.
  wi_principal_prefix = "principal://iam.googleapis.com/projects/${data.google_project.this.number}/locations/global/workloadIdentityPools/${data.terraform_remote_state.cluster.outputs.workload_pool}/subject"
}

resource "google_storage_bucket" "telemetry" {
  for_each = local.telemetry

  name     = "ccp-roncohen-gcp-${each.key}"
  location = var.region

  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"

  # Telemetry is disposable and rewritten constantly, so object versioning
  # and soft delete would only add storage cost.
  versioning {
    enabled = false
  }
  soft_delete_policy {
    retention_duration_seconds = 0
  }

  # Backstop: delete any object older than 8 days.
  lifecycle_rule {
    condition {
      age = var.telemetry_retention_days
    }
    action {
      type = "Delete"
    }
  }

  # Telemetry data can be thrown away, so a teardown may empty the bucket.
  force_destroy = true

  labels = {
    component = each.key
  }
}

# -----------------------------------------------------------------------------
# Workload Identity: let each component's Kubernetes service account
# read and write ONLY its own bucket. No keys and no extra Google service account:
# the Kubernetes identity itself is the IAM principal.
# -----------------------------------------------------------------------------
resource "google_storage_bucket_iam_member" "telemetry_rw" {
  for_each = local.telemetry

  bucket = google_storage_bucket.telemetry[each.key].name
  role   = "roles/storage.objectUser" # read, write and delete objects. Can't change the bucket or its IAM.
  member = "${local.wi_principal_prefix}/ns/${var.observability_namespace}/sa/${each.value}"
}

# Tempo reads its bucket's metadata at startup (storage.buckets.get), which
# objectUser doesn't include. Mimir and Loki don't need it. bucketViewer adds
# only bucket metadata, no object access, and only on Tempo's own bucket.
resource "google_storage_bucket_iam_member" "tempo_bucket_viewer" {
  bucket = google_storage_bucket.telemetry["tempo"].name
  role   = "roles/storage.bucketViewer"
  member = "${local.wi_principal_prefix}/ns/${var.observability_namespace}/sa/${local.telemetry["tempo"]}"
}
