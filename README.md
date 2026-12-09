# cross-cloud-project

This project runs a stateless weather app on **two clouds**: EKS on AWS is primary, and GKE on GCP is the warm standby and runs monitoring.
Route 53 DNS fails clients over automatically from AWS to GCP. Moving back (failback) is a manual step, controlled by a latch.
A Grafana stack on GCP (Mimir, Loki and Tempo) collects metrics, logs and traces from both clusters. Telemetry crosses between clouds over an Istio mesh with mTLS.

It's a single-user learning project, and everything is built as code.

> **Status:** Stage 6 (observability and alerting) done. Stage 7 (DNS failover and the failback latch) is next.

## Architecture at a glance

```
            clients
               │  weather.ccp.roncohen.click
        ┌──────▼──────┐   Route 53 failover (primary → secondary)
        │             │
   ┌────▼────┐   ┌────▼────┐
   │ AWS EKS │   │ GCP GKE │
   │ primary │   │ standby │
   │ app ×N  │   │ app ×1  │
   │collector├──►│ Mimir   │  telemetry over the Istio mesh
   │         │   │ Loki    │  (strict mTLS, east-west gateways)
   │         │   │ Tempo   │
   │         │   │ Grafana │
   └─────────┘   └─────────┘
```

Every design decision is recorded in [docs/DECISIONS.md](docs/DECISIONS.md).

## Repository layout

```
terraform/
  aws/
    00-bootstrap/   S3 bucket for Terraform state, GitHub CI roles
    10-network/     VPC, subnets, NAT
    20-cluster/     EKS cluster, node groups, OIDC
    30-platform/    IAM roles for cluster add-ons and CI, ECR, DNS zone
    40-dns/         Route 53 failover records, health checks, failback latch
  gcp/
    00-bootstrap/   GCP project, GCS bucket for Terraform state, GitHub CI identities
    10-network/     VPC, subnets, Cloud NAT
    20-cluster/     GKE cluster, node pool, Workload Identity
    30-platform/    telemetry buckets, secret access, Artifact Registry, gateway IP
  modules/          small shared modules, if any
gitops/
  bootstrap/        Argo CD root applications, one per cluster
  base/             manifests and Helm values shared by both clusters
  overlays/aws/     AWS-specific settings
  overlays/gcp/     GCP-specific settings
.github/workflows/  CI/CD: build once, push the same image digest to both registries
scripts/            secret sync, drift check, failback latch release
docs/               decision log, runbooks, architecture notes
```

Each Terraform folder is one **layer** with its **own state**. Apply layers in number order and destroy them in reverse.
The two clouds never read each other's Terraform state.

## Stages

| Stage | What | Status |
|---|---|---|
| 0 | Preparation: decisions, versions, repo layout | done |
| 1 | Foundation: state, networks, clusters, workload identity | done |
| 2 | Platform: Argo CD, cert-manager, External Secrets, autoscaling, Terraform in CI | done |
| 3 | Images and CI/CD | done |
| 4 | App, ingress and TLS | done |
| 5 | Istio multi-cluster mesh | done |
| 6 | Observability and alerting | done |
| 7 | DNS failover and failback latch | – |
| 8 | Game day and final docs | – |

## Day-to-day operations

| Task | How |
|---|---|
| Change infrastructure | Open a PR. The `terraform` workflow posts read-only plans. After merge it runs in three waves (layers 10, 20, 30): approve each wave that has changes in the GitHub environment `production`. Only `00-bootstrap` layers are applied locally. |
| Change cluster add-ons | Edit `gitops/`, open a PR, merge. Argo CD syncs from `main` within about 3 minutes. |
| Add or change a secret | `scripts/secret-put.sh ccp-<name>` writes the value to both clouds from a hidden prompt. Reference it from an `ExternalSecret` that uses the `ClusterSecretStore` `cloud-secrets`. |
| Check that secrets match | Runs daily (`secrets-drift-check` workflow). Locally: `scripts/secrets-drift-check.sh`. |
| Open the Argo CD UI | `kubectl --context ccp-aws -n argocd port-forward svc/argocd-server 8080:443` (use `ccp-gcp` for GKE). User `admin`; the password is in the Secret `argocd-initial-admin-secret`. |
| Release a new app image | Merge a change under `app/` to `main`. The `image` workflow builds, scans, pushes the same digest to ECR and Artifact Registry, signs it, and commits the digest to `gitops/`. |
| Install Argo CD on a new cluster | `scripts/bootstrap-argocd.sh <aws\|gcp>` (one time only). |
| Open Grafana | `kubectl --context ccp-gcp -n observability port-forward svc/grafana 3000:80`, then http://localhost:3000. User `admin`; the password is the cloud secret `ccp-grafana-admin-password` (`gcloud secrets versions access latest --secret ccp-grafana-admin-password --project ccp-roncohen`). Alerts go to Slack #ccp-alerts. |

## Prerequisites

Install these command-line tools (the versions are pinned in [docs/DECISIONS.md](docs/DECISIONS.md)):
- terraform 1.17.3
- kubectl
- helm
- aws CLI v2
- gcloud
- istioctl 1.32.1
- argocd CLI v3.6.4
- gh

## Safety

- **Secrets never go into this repo.** They live only in AWS Secrets Manager and GCP Secret Manager. See `.gitignore`.
- **Terraform state is stored remotely**, in encrypted, versioned buckets, because state can contain secrets.
- **Check before you change anything.** Before any command that changes a cloud or a cluster, confirm where it will land:
  ```
  aws sts get-caller-identity
  gcloud config list
  kubectl config current-context
  ```

## Teardown

Destroy layers in reverse stage order. Before destroying a VPC, delete any load balancers that Kubernetes created, or the destroy will hang.
See [docs/runbooks/teardown.md](docs/runbooks/teardown.md). It grows with each stage.
