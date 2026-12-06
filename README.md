# cross-cloud-project

This project runs a stateless weather app on **two clouds**: EKS on AWS is primary, and GKE on GCP is the warm standby and runs monitoring.
Route 53 DNS fails clients over automatically from AWS to GCP. Moving back (failback) is a manual step, controlled by a latch.
A Grafana stack on GCP (Mimir, Loki and Tempo) collects metrics, logs and traces from both clusters. Telemetry crosses between clouds over an Istio mesh with mTLS.

It's a single-user learning project, and everything is built as code.

> **Status:** Stage 1 (foundation) built: both clusters running, awaiting approval.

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
    00-bootstrap/   S3 bucket for Terraform state
    10-network/     VPC, subnets, NAT
    20-cluster/     EKS cluster, node groups, OIDC
    30-platform/    ECR, IAM roles, Secrets Manager, GitHub OIDC, DNS zone
    40-dns/         Route 53 failover records, health checks, failback latch
  gcp/
    00-bootstrap/   GCP project and GCS bucket for Terraform state
    10-network/     VPC, subnets, Cloud NAT
    20-cluster/     GKE cluster, node pool, Workload Identity
    30-platform/    Artifact Registry, telemetry buckets, Secret Manager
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
| 1 | Foundation: state, networks, clusters, workload identity | built, in review |
| 2 | Platform: Argo CD, cert-manager, External Secrets, autoscaling | – |
| 3 | Images and CI/CD | – |
| 4 | App, ingress and TLS | – |
| 5 | Istio multi-cluster mesh | – |
| 6 | Observability and alerting | – |
| 7 | DNS failover and failback latch | – |
| 8 | Game day and final docs | – |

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
Detailed runbooks will be added in `docs/runbooks/` as each stage is built.
