# Decision log

Every architectural decision for this project, recorded as it is made.
Section A is the fixed design from the implementation brief, and section B holds the decisions made stage by stage.
To change anything here, raise it as a new decision first, so nothing changes silently.

---

## A. Fixed design (from the brief, section 3)

### Goal

A stateless weatherapp monolith with a Grafana observability stack, disaster recovery (DR) and failover.
This is a single-user learning project, so scale is minimal.

### Topology and roles

- There are two independent Kubernetes clusters, each with its own control plane: EKS on AWS and GKE on GCP. Neither cluster is stretched across clouds.
- **AWS is primary.** It serves clients, runs the full app and runs the telemetry collectors.
- **GCP handles monitoring and DR.** It runs the Grafana stack and a warm standby of the app. The standby starts at 1 replica, and the HPA and Cluster Autoscaler scale it as needed.
- The app is stateless and has no database. It exposes a **shallow `/health`** endpoint that checks only the app and its ingress, never the external weather API.

### Provisioning and GitOps

- Terraform keeps **separate state per cloud**:
  - AWS state lives in S3 with native locking.
  - GCP state lives in GCS, which locks state on its own.
  - Both state buckets are encrypted, versioned and access-restricted.
- A small bootstrap config creates the state buckets.
- Within each cloud, state is split into layers (see B-0.6).
- Route 53 and the failover resources live in the AWS state.
- **There is no `terraform_remote_state` across clouds.** Cross-cloud values arrive as variables or through data sources.
- Each cloud runs its own Argo CD instance. Both sync from one shared GitHub repo with per-cluster overlays.
- GitHub hosts the repo and runs CI/CD with GitHub Actions.

### Service mesh (Istio)

- Istio runs in sidecar mode, with one istiod per cluster (multi-primary) and one network per cloud (multi-network). The two networks are joined through east-west gateways.
- **Only the collectors (on AWS) and the observability stack (on GCP) are in the mesh.** The weatherapp is not meshed.
- Telemetry traffic is protected by strict mTLS (`PeerAuthentication`). An `AuthorizationPolicy` allows writes only from the collector's service account.
- Both clusters share one root CA, and cert-manager with istio-csr issues each cluster its own intermediate CA. The clusters share a mesh ID and trust domain but have distinct cluster IDs and network labels.
- The east-west gateways expose **only the telemetry services**.
- Cross-cluster discovery uses a **one-way, read-only remote secret**: AWS istiod reads the GCP API server. That secret is kept in a secrets manager, not in Git, and it is rotated.

### DNS failover and failback (Route 53)

- Route 53 failover routing sends clients to the AWS ingress (primary) and falls back to the GCP ingress (secondary).
- Health checks run every 10 s, mark a target unhealthy after 3 failures, and probe the shallow `/health`. The TTL is about 60 s, and the secondary has its own health check.
- Failover is automatic. Failback is manual, through a latch (option A):
  - The primary record uses a calculated health check: AND(endpoint check, "failback allowed" flag).
  - The flag is a CloudWatch custom metric with an alarm in us-east-1. Its initial state is *allow*.
  - When the primary check fails, an alarm triggers automation (EventBridge or SNS, then a Lambda). The automation sets the flag to *hold* and sends a Slack alert.
  - An operator releases the latch by setting the flag back to *allow*. A release script and a runbook will cover this.
  - If the automation fails, failback becomes automatic, which is the safe direction. Failover itself never depends on the automation.
- The standby runs 1 replica, and the HPA and Cluster Autoscaler add capacity on demand.

### Images, certificates and secrets

- **Images:**
  - GitHub Actions builds each image once and pushes the **same digest** to both ECR and Artifact Registry. It authenticates to both clouds with OIDC federation.
  - Each cluster pulls from its own cloud's registry, using IRSA or Pod Identity on AWS and Workload Identity on GCP. No pull secrets.
- **Certificates:**
  - cert-manager uses the **DNS-01** challenge, so the standby also holds a valid certificate for the shared hostname.
  - On GCP, cert-manager reaches Route 53 through **workload identity federation from GKE into AWS**:
    - An IAM OIDC identity provider trusts the GKE cluster's issuer.
    - cert-manager's service account assumes a role whose trust policy checks the service account's subject and the token audience.
    - The role allows only `route53:ChangeResourceRecordSets` on the one hosted zone, plus `route53:GetChange` and `route53:ListHostedZonesByName`.
    - No static AWS keys are used.
  - On AWS, cert-manager uses its normal IRSA or Pod Identity role.
- **Secrets:**
  - Each cluster runs External Secrets Operator, which reads that cloud's native store.
  - One script or CI job writes each secret to both stores.
  - A periodic drift check compares the two stores.

### Observability (in GCP)

- Mimir runs in monolithic mode as a single instance, with replication factor 1 and multi-tenancy off.
- Loki and Tempo each run as a single binary, alongside Grafana.
- Storage for all three is in GCS.
- The AWS collectors send metrics, logs and traces through the mesh. They buffer locally and retry when the link is down. GCP has its own local collection.
- Logging is at info level with access logs on. Traces are sampled at 100%, and metrics are scraped every 30 s.
- **Retention is 7 days** in every component, with an 8-day bucket lifecycle rule as a backstop.
- Alerts go to Slack in two ways:
  - Grafana alerts.
  - A Route 53 health-check alarm path through SNS that doesn't depend on GCP.

### Sizing (starting point)

| | AWS | GCP |
|---|---|---|
| Nodes | 2 × about 2 vCPU / 8 GB | 2 × about 2 vCPU / 8 GB |
| Autoscaling headroom | Yes | 1–2 extra nodes |

Rough requests on GCP:

| Component | CPU | Memory | Disk |
|---|---|---|---|
| Mimir | 1 vCPU | 2 GB | 20 GB |
| Loki | 0.5 vCPU | 1 GB | 10 GB |
| Tempo | 0.5 vCPU | 1 GB | 10 GB |
| Grafana | 0.25 vCPU | 512 MB | 2 GB |

### Out of scope

- Multi-region and active-active setups.
- Databases.
- WAF and CDN.
- Meshing the app.
- App code changes, except adding `/health`, and only with approval.

---

## B. Decisions by stage

### Stage 0: Preparation (decided 2026-12-06)

| # | Decision | Choice |
|---|---|---|
| 0.1 | Repo layout | Cloud first, then layer (option A). See the README for the tree. |
| 0.2 | Naming | Resources are named `ccp-<cloud>-<component>`, for example `ccp-aws-eks`. Globally unique names such as buckets add the owner's username: `ccp-roncohen-<cloud>-<component>`, for example `ccp-roncohen-aws-tfstate`. A name clash fails at plan or apply time with a clear error, and nothing is created. |
| 0.3 | Tags and labels | Every resource carries `project=cross-cloud-project`, `stage=<n>`, `managed-by=terraform` and `owner=roncohen`. |
| 0.4 | Regions | AWS `eu-west-1` (Ireland) and GCP `europe-west1` (Belgium). The Route 53 latch metric and alarm are in `us-east-1`, as the fixed design requires. |
| 0.5 | Accounts | AWS keeps the existing account (the one used by the earlier project) but gets a **new** EKS cluster. The `weatherapp` cluster from another project is not touched or reused. GCP gets a new dedicated project, created by the GCP bootstrap layer (see the notes below). |
| 0.6 | Terraform layers | Each layer has its own state. AWS: `00-bootstrap`, `10-network`, `20-cluster`, `30-platform`, `40-dns`. GCP: `00-bootstrap`, `10-network`, `20-cluster`, `30-platform`. |
| 0.7 | Git workflow | One branch per stage (`stage-N-<name>`). The branch is committed after approval, then pushed with a PR when requested. The owner merges on GitHub. |
| 0.8 | Domain | `roncohen.click` is owned. This project uses only subdomains of it (see the notes below). |
| 0.9 | Pinned versions | Approved. See the table below. |

#### Notes on Stage 0 decisions

- **GCP project:**
  - The proposed project ID is `ccp-roncohen`, because GCP project IDs are globally unique.
  - Creating a project with code needs a billing account ID. It's supplied as a variable, never committed.
  - This is confirmed in Stage 1.
- **DNS layout:** this is a proposal, confirmed in Stage 1 after checking where `roncohen.click` is hosted.
  - A delegated child zone, `ccp.roncohen.click`, holds this project's records, so the parent domain is never edited beyond one NS delegation.
  - The app hostname would be `weather.ccp.roncohen.click`.
  - The child zone must exist before cert-manager runs in Stage 4, so it lives in `aws/30-platform`. The failover records, health checks and latch live in `aws/40-dns` (Stage 7).
- **Kubernetes version:** 1.36 on both clouds. GKE uses the Regular channel with a "no minor upgrades" maintenance exclusion, so both clouds stay on 1.36. GKE still applies patch updates automatically.

#### Pinned version table (approved 2026-12-06)

| Component | Version | Source / chart |
|---|---|---|
| Kubernetes (EKS and GKE) | 1.36 | |
| Terraform | 1.17.3 | S3 backend `use_lockfile = true`; GCS has built-in locking |
| hashicorp/aws | 6.75.0 | |
| hashicorp/google (and google-beta) | 8.12.0 | |
| hashicorp/kubernetes | 3.6.0 | |
| hashicorp/helm | 3.3.0 | |
| terraform-aws-modules/eks | 21.30.2 | |
| terraform-aws-modules/vpc | 6.9.0 | |
| terraform-google-modules/kubernetes-engine | 47.1.0 | |
| terraform-google-modules/network | 18.3.1 | |
| Istio and istioctl | 1.32.1 | `https://blob.istio.io/istio-release/charts` (base, istiod, gateway 1.32.1) |
| Argo CD and its CLI | v3.6.4 | `argo/argo-cd` 10.20.4 |
| cert-manager | v1.21.3 | `jetstack/cert-manager` v1.21.3 |
| istio-csr | v0.19.1 | `jetstack/cert-manager-istio-csr` v0.19.1 |
| External Secrets Operator | v2.15.0 | `external-secrets/external-secrets` 2.15.0 |
| metrics-server | 0.9.0 | `metrics-server/metrics-server` 3.14.0 |
| Cluster Autoscaler | 1.36.2 | `autoscaler/cluster-autoscaler`. The chart matching 1.36.2 is pinned in Stage 2. |
| Mimir | 3.2.7 | `grafana/mimir-distributed` 6.2.3. Monolithic mode is checked in Stage 6. |
| Loki | 3.7.11 | `grafana-community/loki` 21.6.6 |
| Tempo | 3.1.1 | `grafana-community/tempo` 3.2.1 (single binary) |
| Grafana | 13.3.2 | `grafana-community/grafana` 14.7.1 |
| Alloy (if chosen in Stage 6) | v1.22.0 | `grafana/alloy` 1.16.0 |

### Stage 1: Foundation (decided 2026-12-06)

| # | Decision | Choice |
|---|---|---|
| 1.1 | Network CIDRs | AWS VPC `10.10.0.0/16`: private `10.10.0.0/19` and `10.10.32.0/19`, public `10.10.128.0/24` and `10.10.129.0/24`. GCP: nodes `10.20.0.0/20`, pods `10.21.0.0/16`, services `10.22.0.0/20`. None of the ranges overlap. |
| 1.2 | Node types | AWS `m7i.large` and GCP `e2-standard-2` (2 vCPU / 8 GB each, x86, on-demand). |
| 1.3 | Zones | AWS: subnets in 2 zones, nodes spread over both, **one** NAT gateway to save cost. GCP: **zonal** cluster in `europe-west1-b`. |
| 1.4 | GKE API exposure | Public endpoint limited by authorized networks to the admin IP and the AWS NAT IP. Nodes are private. |
| 1.5 | EKS API access | Public endpoint limited to the admin IP, plus the private endpoint. Access is managed with EKS access entries (`authentication_mode = "API"`), and the creator's SSO role gets cluster-admin. |
| 1.6 | Pod-to-AWS identity | **EKS Pod Identity** (IRSA is off on EKS). The GKE-to-AWS OIDC federation for cert-manager is separate (Stage 4). |
| 1.7 | Autoscaling | AWS 2–3 nodes, GCP 2–4 nodes. GKE uses its own built-in autoscaler, so the separate Cluster Autoscaler is installed on EKS only (Stage 2). |
| 1.8 | Inputs | GCP project `ccp-roncohen`. The billing account ID is kept in `~/.config/ccp/billing-account` (mode 600, outside the repo). DNS: delegated zone `ccp.roncohen.click`, app at `weather.ccp.roncohen.click` (zone created in Stage 4). Terraform takes the AWS profile from `AWS_PROFILE`. |

#### Implementation notes (not architectural)

- IPs (your own and the AWS NAT IP) go only in git-ignored `terraform.tfvars` files, because the repo is public. `*.tfvars.example` files show the format.
- The GCP network and GKE are plain resources instead of the Google modules, so every setting stays visible. The AWS VPC and EKS use the pinned modules.
- GKE nodes run as a dedicated service account with `roles/container.defaultNodeServiceAccount`, not the default Compute account, which has the broad Editor role.
- GKE is created with `initial_node_count = 0` and no default pool. That replaces the `remove_default_node_pool` pattern, which is deprecated for GKE 1.36.4+.
- EKS Secrets are encrypted with a dedicated KMS key (module default). Only the audit log is kept, for 7 days.
- The telemetry buckets have no versioning and no soft delete, delete objects after 8 days, and give each component's Kubernetes service account `roles/storage.objectUser` on its own bucket only.
- Safety settings:
  - The project has `deletion_policy = "PREVENT"`.
  - Both state buckets have `prevent_destroy`.
  - GKE has `deletion_protection = true`.
  - Each must be switched off on purpose before a teardown.

#### Correction to the brief: image pulls

On both clouds, the **node's** identity pulls container images, not the pod's.

- On EKS, the node role has `AmazonEC2ContainerRegistryReadOnly`.
- On GKE, the node service account gets Artifact Registry reader (Stage 3).

There are still no pull secrets anywhere, but pulls don't go through Pod Identity or Workload Identity. Those only cover calls made by code inside a pod.

### Stage 2: Platform bootstrap (decided 2026-12-06)

| # | Decision | Choice |
|---|---|---|
| 2.1 | Argo CD bootstrap | One-time script, `scripts/bootstrap-argocd.sh <aws\|gcp>`: Helm install with the pinned chart and the repo's values, then the root app. After that, Argo CD manages itself from Git. |
| 2.2 | Repo credential | None. The repo is public, so Argo CD reads it anonymously over HTTPS. If the repo becomes private, add a read-only deploy key. |
| 2.3 | Argo CD structure | **App-of-apps**: `gitops/bootstrap/<cloud>/root.yaml` points at `gitops/bootstrap/<cloud>/apps/`, one plain Application per component. ApplicationSets were considered: with one Argo CD per cluster, their multi-cluster benefit doesn't apply, and our components differ too much for a useful shared template. Revisit if identical apps appear. |
| 2.4 | Delivery flow | **Standard PR flow:** push to the stage branch, open a PR, CI static checks (`validate` workflow) must pass, merge to `main`, Argo CD deploys from `main`, then verify on the clusters. Claude may push to stage branches and open PRs. Merging needs the owner's OK. Terraform follows the same flow through GitHub Actions (2.9). Only the bootstrap layers are applied locally. |
| 2.5 | Sync policy | Automated, with `prune` and `selfHeal`. |
| 2.6 | Secret naming | `ccp-<name>` on **both** clouds, with hyphens for consistency. Both clusters have a `ClusterSecretStore` named `cloud-secrets`, so the same `ExternalSecret` works on either cluster. Readers can only access `ccp-*` secrets (an IAM resource pattern on AWS, an IAM condition on GCP). ESO uses its controller's own identity (Pod Identity or Workload Identity), with no `auth` block. |
| 2.7 | Drift check | Daily GitHub Actions job (`secrets-drift-check`). It signs in through OIDC to both clouds, only `main` can assume the roles, and it compares SHA-256 hashes, never values. The AWS GitHub OIDC provider already exists in the account (another project created it): this project only **reads** it through a data source and never manages it. If it's ever deleted, the drift check loses AWS access. GCP uses a dedicated Workload Identity pool, `ccp-github`, which Stage 3 reuses. |
| 2.8 | Argo CD UI access | `kubectl port-forward` only, for now. |
| 2.9 | Terraform in CI (decided 2026-12-07) | Workflow `terraform`: a pull request plans every non-bootstrap layer with **read-only** identities. A push to `main` plans again and saves each changed layer's plan, **encrypted**. The `apply` job runs in the GitHub environment **`production`**, which waits for the owner's approval, then applies exactly those plans in dependency order. This replaces the brief's "Claude shows the plan and waits for approval" rule and its no-auto-approve rule: approving in GitHub is the approval. The bootstrap layers (`00-bootstrap`) stay local, because they create the state buckets and the CI identities themselves. |
| 2.9a | Public logs | The repo and its Actions logs are public. `scripts/ci-terraform.sh` never prints raw Terraform output. It prints only `action address` lines, a one-line result, or the `Error:` lines. Account ID, project number and IPs are masked too. The full plan is passed between jobs only in encrypted form (AES-256, with a passphrase stored as a repo secret). The detailed diff can be seen with a local `terraform plan`. The IPs are in the repo secrets `TF_VAR_API_ALLOWED_CIDRS` and `TF_VAR_AUTHORIZED_NETWORKS`. |
| 2.9b | CI identities | **Plan:** AWS `ccp-aws-github-tf-plan` (`ReadOnlyAccess`) and GCP `ccp-gcp-github-tf-plan` (`viewer`, `iam.securityReviewer`, and read on the state bucket). Usable only by `pull_request` jobs and pushes to `main`. Plans run with `-lock=false`, so this identity never writes. **Apply:** AWS `ccp-aws-github-tf-apply` (`AdministratorAccess`) and GCP `ccp-gcp-github-tf-apply` (Owner of `ccp-roncohen` only). They're trusted **only** for `environment:production`, and that environment requires approval and allows deploys only from protected branches. They're admin-equivalent on purpose: any identity that can create IAM roles can grant itself anything. All four are defined in the bootstrap layers. |
| 2.9c | Branch protection | `main`: changes only through a pull request, the `validate` checks must pass with the branch up to date, and force pushes and deletion are blocked. Admins can bypass in an emergency. |
| 2.10 | Terraform pipeline in waves (decided 2026-12-08) | The `terraform` workflow runs three **waves** in order: layer 10 on both clouds, then 20, then 30 (reusable workflow `terraform-wave.yml`). On `main`, each wave plans only after the previous wave is applied, and its `apply` waits for approval in `production` only if it has changes. Each plan therefore sees the real outputs of the layers below it, so a rebuild from zero or a change spanning layers works in **one run** and still applies exactly the approved plan (D2.9). Rejected: a manual "layers" input (3 runs; cross-layer PRs still break) and a one-approval "rebuild" mode (approves plans before they exist). **Terragrunt** was considered and not adopted for now: each layer is deployed once, so it would remove little repetition, and it still needs waves to keep D2.9. It can be revisited later as a separate step. On a pull request, every wave plans against the current state, so a higher wave's plan can't see a lower wave's unapplied change. |
| 2.10a | AWS NAT IP to GKE (decided 2026-12-08) | Before planning `gcp/20-cluster`, CI logs into AWS with the **read-only plan role**, reads `aws/10-network`'s output `nat_public_ips`, masks it, and passes it as `TF_VAR_aws_nat_cidrs`. The GKE authorized networks are `authorized_networks` (your fixed IPs, from the secret `TF_VAR_AUTHORIZED_NETWORKS`) plus these. A rebuilt NAT is picked up automatically. The GCP Terraform code still never reads AWS state; only the pipeline carries the value across. |

#### Stage 2 notes
- metrics-server and Cluster Autoscaler run on **EKS only**. GKE has its own managed metrics-server and a built-in node autoscaler.
- The Cluster Autoscaler chart was never released with app version 1.36, so chart `9.61.0` is used with `image.tag: v1.36.2` to match Kubernetes 1.36.
- The GitHub repo secrets `AWS_DRIFT_ROLE_ARN` and `GCP_WIF_PROVIDER` are identifiers, not credentials. They're kept as secrets so the account ID and project number stay masked in public Actions logs.
- All GitHub Actions are pinned to a full commit SHA, with the version in a comment.
- GitHub OIDC tokens for this repo use the **immutable subject** `repo:<owner>@<owner-id>/<repo>@<repo-id>:<context>`. Every CI trust policy uses that prefix, and the GCP pool also checks the numeric `repository_id`.
- **The EKS admin is a fixed identity:** the SSO `AdministratorAccess` role, looked up by name at plan time, holds the access entry and is the KMS key administrator. The module's "cluster creator" setting is off, because it uses whoever runs Terraform, and in CI that would have replaced the admin with the CI role. A PR plan caught this before any apply.

### Stage 3: Images and CI/CD (decided 2026-12-07)

| # | Decision | Choice |
|---|---|---|
| 3.1 | Digest updates | CI commits the new image digest **straight to `main`** (no PR). |
| 3.2 | Scanning and signing | **Trivy** scans and **cosign** signs every release. |
| 3.3 | App source | The weather app source and Dockerfile live in **this repo**, under `app/`. |
| 3.4 | GKE image pulls | The GKE node service account gets `artifactregistry.reader` on the **one repository** that holds the images (`ccp-images`), not on the whole project. |
| 3.5 | CI push identities | Reuse the existing AWS GitHub OIDC provider (read only, as in D2.7) and the GCP pool `ccp-github`. Both trust **only** jobs in the GitHub environment `image-release`, which only `main` can use. |
| 3.6 | Bypassing `main`'s protection | `main` moves from classic branch protection to a **repository ruleset** with the same rules. A **write deploy key** is the only bypass actor. Its private half is a secret of the `image-release` environment. This is a deliberate exception to "no static keys": the key can push only to this repo. |
| 3.7 | cosign mode | **Keyless**: the certificate comes from Sigstore's Fulcio, based on the workflow's GitHub OIDC identity. Signatures are recorded in the public Rekor log. |
| 3.8 | Enforcement | **Sigstore policy-controller** on both clusters. Opt-in per namespace (label `policy.sigstore.dev/include=true`). In those namespaces, images must be signed by `.github/workflows/image.yml` on `main`, and images no policy covers are refused. |
| 3.8b | Signature format | cosign **v3** signs in the **classic format** (`--new-bundle-format=false --use-signing-config=false`), because policy-controller can't fully verify cosign v3 bundles yet ([policy-controller#1968](https://github.com/sigstore/policy-controller/pull/1968)). Drop the two flags and set `signatureFormat: bundle` once it can. cosign v2.6.6 was considered: it gives the same result but stays on the v2 maintenance line. |
| 3.9 | Trivy gate | Fail on **CRITICAL or HIGH with a fix available** (`--ignore-unfixed`). Full results go to the repo's Security tab, which is public. Pull requests are scanned too, without pushing. |
| 3.10 | EKS image pulls | Keep the managed `AmazonEC2ContainerRegistryReadOnly` on the node role. EKS system images (VPC CNI, kube-proxy, CoreDNS, Pod Identity agent) come from AWS-owned ECR repositories in other accounts. |
| 3.11 | Registry settings | ECR `ccp-weatherapp` and Artifact Registry `ccp-images/weatherapp`. Tags are `git-<12-char commit>` and **immutable**. Manifests pin the **digest**. Retention: the **5** newest images with their signatures; untagged leftovers are deleted after 7 days. |
| 3.12 | App base image | **`python:3.13-slim`, pinned by digest** (was `python:3.10-slim`, end of life October 2026, which left 10 fixable HIGH Debian CVEs). `pymongo` 4.20.2, and `dnspython` pinned to 2.9.2 (2 HIGH CVEs in 2.8.0). The 3.12+ images no longer ship setuptools/wheel, which removes 2 more findings. CI also smoke-tests `/health` on every build, before anything is pushed. |
| 3.13 | Remaining scan findings (decided 2026-12-08) | **Fix them in the build:** `apt-get upgrade` installs Debian security fixes released after the base image was built (OpenSSL, zstd), and `pip uninstall pip` after installing the requirements removes pip's own bundled old copies of urllib3, msgpack and setuptools. The app never uses pip at runtime. Rejected: a distroless/Chainguard base (bigger change) and `.trivyignore` (hides fixable problems). Trade-off: the upgraded packages depend on the build day; the pushed digest records exactly what was built. |

#### Stage 3 versions (approved 2026-12-07)

| Component | Version | Notes |
|---|---|---|
| Trivy | 0.77.0 | Official release binary, SHA-256 checked against the release's checksums file (`scripts/ci-install-trivy.sh`) |
| cosign | v3.1.6 | Installed with `sigstore/cosign-installer` v4.1.4 |
| policy-controller | v0.15.1 | Chart `sigstore/policy-controller` 0.10.8 (ships v0.13.1), image overridden and pinned by digest |
| docker/setup-buildx-action | v4.4.1 | |
| docker/build-push-action | v7.4.0 | |
| aws-actions/amazon-ecr-login | v2.2.0 | |
| github/codeql-action (upload-sarif) | v4.39.5 | The "v2.27.6" in the proposal was the CodeQL analysis bundle of the same release line, not the action. |
| docker/login-action | v4.8.0 | Approved, but not used: Artifact Registry login is a plain `docker login` with a gcloud token. |

#### Stage 3 notes
- **Same digest in both registries:** the image is built once into a local OCI archive, scanned, and then copied byte for byte to both registries with `skopeo copy --preserve-digests`. The workflow fails if the two digests differ. Provenance and SBOM attachments are off, so the image is one plain manifest.
- **The GitHub identity is the IAM principal on GCP:** Artifact Registry access is granted straight to the `image-release` principal of the `ccp-github` pool, with no Google service account.
- **The policy-controller reads signatures with its own identity:** EKS Pod Identity role `ccp-aws-policy-controller` (read on `ccp-weatherapp` only) and Workload Identity principal `cosign-system/policy-controller-webhook` (reader on `ccp-images` only).
- **No account ID in the repo:** the ECR rule in the ClusterImagePolicy uses `*.dkr.ecr.eu-west-1.amazonaws.com/ccp-weatherapp**`. In CI, the ECR address comes from a secret, so it's masked in the logs.
- **ECR signature tags stay writable:** the repository is `IMMUTABLE_WITH_EXCLUSION`, with `sha256-*` excluded, because cosign's classic format adds signatures to the tag `sha256-<digest>.sig`. Artifact Registry has no exclusions. Each digest is signed once, so this only matters if a release is signed again.
- **Digest file:** CI writes `gitops/base/weatherapp/image/kustomization.yaml`, a Kustomize component holding only the digest. Stage 4's app manifests use it.
- The ClusterImagePolicy relies on the CRD's default signature format (`legacy`) instead of writing `signatureFormat: legacy`: CI's kubeconform uses a public schema catalog that predates that field.
- The chart's post-delete cleanup job image (`cgr.dev/chainguard/kubectl`, tag `latest-dev` only) is pinned by digest.

### Stage 4: Application, ingress and TLS (decided 2026-12-08)

| # | Decision | Choice |
|---|---|---|
| 4.1 | Ingress | **Envoy Gateway** on both clusters (Gateway API). TLS ends at Envoy with cert-manager's certificate. Rejected: ingress-nginx (retired March 2026, no security fixes), the clouds' own controllers (an ALB needs ACM certificates, not cert-manager's), and Istio's gateway (ties the app's front door to the mesh, and Stage 5 comes later). |
| 4.2 | AWS load balancer | The **AWS Load Balancer Controller** creates a **Network Load Balancer** for Envoy's Service. It runs with its own Pod Identity role and is used only for that. |
| 4.3 | ECR address in manifests | An **Argo CD config-management plugin** fills in the registry host when the app's manifests are built. The host comes from the secret `ccp-ecr-registry`, synced by External Secrets. The account ID never enters the repo. |
| 4.4 | DNS delegation | Terraform (`aws/30-platform`) creates the child zone `ccp.roncohen.click` **and** its one NS record in the existing `roncohen.click` zone. It touches no other record in the parent zone. |
| 4.5 | `/health` | **Approved.** The existing shallow `/health` (returns `{"status":"ok"}`, checks nothing external) is used for readiness and liveness probes, and later for the Route 53 health checks. |
| 4.6 | Size and scaling | AWS **2–6** replicas, GCP **1–4**, HPA at **70 % CPU**. Each pod requests 100m CPU / 256 MiB, memory limit 512 MiB, 2 gunicorn workers. |
| 4.7 | Optional services | **None** (no MySQL, MongoDB or Redis): the app is stateless. OTLP tracing is switched on in Stage 6. `SECRET_KEY` is still set, so every replica signs cookies with the same key. |

#### Stage 4 notes
- **The account ID secret** is `ccp-aws-account-id` (on both clouds, so the drift check sees it on both). The plugin uses it for the ECR address on AWS and for the federated role's ARN in GCP's ClusterIssuers.
- **EKS Pod Identity only reaches pods created after the association exists.** cert-manager was installed in Stage 2, before its Pod Identity link (Stage 4), so its pod had no AWS credentials until it was recreated. On a rebuild from zero this doesn't happen, because Terraform runs before Argo CD is installed. When a new Pod Identity link is added for a running add-on, recreate that add-on's pod.
- **Envoy Gateway and its EnvoyProxy:** the EnvoyProxy is created one sync wave before the GatewayClass, because creating both at once left the GatewayClass with a stale "InvalidParameters" status on EKS.
- **Certificates:** both clusters got a Let's Encrypt **staging** certificate first (GKE's through the federated role, which proves the GKE→AWS federation); then the Certificate was switched to `letsencrypt-prod`.

#### Stage 4 versions (approved 2026-12-08)

| Component | Version | Source / chart | Notes |
|---|---|---|---|
| Envoy Gateway | v1.10.0 | `oci://docker.io/envoyproxy/gateway-helm` 1.10.0 | Supports Kubernetes 1.34–1.37, Gateway API v1.6, end of life 2027-05-05. |
| AWS Load Balancer Controller | v3.7.1 | `eks/aws-load-balancer-controller` 3.7.1 (`https://aws.github.io/eks-charts`) | |
| Argo CD plugin sidecar | v3.6.4 | the Argo CD image already in use | Reuses its bundled kustomize; no new image. |

#### Things found while researching versions (2026-12-06)

- **Istio charts have moved.** The old Google-hosted Helm URL is being removed in December 2026, so this project uses `blob.istio.io`. Istio 1.30 reaches end of life on 2026-12-16, which is why 1.32 was chosen.
- **The Grafana, Loki and Tempo charts moved to `grafana-community`.** Mimir and Alloy stay in the `grafana` repo.
- **cert-manager's Route 53 solver supports `auth.kubernetes.serviceAccountRef`.** It uses STS `AssumeRoleWithWebIdentity`, and the docs say it "works even when cert-manager is deployed outside AWS". The GKE issuer and token-audience details are verified in Stage 4.


### Operations: daily teardown (decided 2026-12-08)

| # | Decision | Choice |
|---|---|---|
| O1 | When to tear down | **At the end of every working day**, when the user says "done for today". Scope as on 2026-12-07: everything except the `00-bootstrap` layers. Each layer still runs as a reviewed, saved destroy plan. Rebuilt the next day through the CI waves (D2.10). |
| O2 | `ccp-*` cloud secrets | **Kept across teardowns** (about $0.40 per secret per month). Deleting them would mean re-entering them daily, and AWS blocks a deleted secret's name for 7–30 days. |
| O3 | Let's Encrypt on daily rebuilds | The Certificate uses **`letsencrypt-staging`** by default. Production allows 5 certificates a week for the same name, and each rebuild uses 2. Production (verified 2026-12-08) is switched on only for a demo day or Stage 8. |

### Stage 5: Istio mesh (decided 2026-12-08)

| # | Decision | Choice |
|---|---|---|
| 5.1 | Root CA | The user creates the **root CA on their own machine** (ECDSA P-256, 10 years, key encrypted with a passphrase) with `scripts/mesh-ca.sh`, and keeps the key in their password manager. The script also signs **one intermediate CA per cluster** (1 year, path length 0). Only the intermediates and the root *certificate* go to the secrets managers (`ccp-mesh-ca-aws`, `ccp-mesh-ca-gcp`, `ccp-mesh-root-cert`); External Secrets delivers each cluster its own. The root key never reaches a cloud. Renewing an intermediate is a yearly manual step. Rejected: root key in Secrets Manager with in-cluster intermediates (a leak from either cluster exposes the whole mesh), AWS Private CA (about $400 a month). |
| 5.2 | Istio install | The official **Helm charts through Argo CD** (`base`, `istiod`, `gateway`), like every other add-on. Rejected: `istioctl install` (outside GitOps), the Sail operator (one more controller). |
| 5.3 | Remote secret | `scripts/istio-remote-secret.sh` creates a **read-only** service account token on GKE and stores the kubeconfig in the secrets managers as `ccp-istio-remote-gcp`. External Secrets puts it on EKS with Istio's multicluster label. GKE is recreated on every rebuild (new CA, new tokens), so the script is a **rebuild step**, which also makes it the rotation. Rejected: a CronJob refreshing short-lived tokens (needs cross-cloud credentials), GKE login plugins (Istio refuses exec plugins in remote secrets by default). |
| 5.4 | East-west gateways | **One east-west gateway, on GCP only.** Traffic flows only from AWS to GCP, and only EKS holds a remote secret, so a gateway on AWS would carry nothing. It exposes only the telemetry services (plus the echo test service during Stage 5). Its load balancer uses a reserved address, and GCP firewall rules let **only the AWS NAT IP** reach its mTLS port; CI passes the NAT IP as in D2.10a. |

#### Stage 5 versions and names (approved 2026-12-08)

| Component | Version | Source / chart | Notes |
|---|---|---|---|
| Istio (base, istiod, gateway) | 1.32.1 | `https://blob.istio.io/istio-release/charts` | Already pinned in Stage 0. Includes the fix for GHSA-jjv7-h974-mjch (high). |
| istio-csr | **v0.20.0** (was v0.19.1) | `oci://quay.io/jetstack/charts/cert-manager-istio-csr` | Security release for GHSA-4j63-6mgw-6w6j (high: workload impersonation through a mis-encoded SAN, exactly this setup). Only in the OCI registry; `charts.jetstack.io` still ends at v0.19.1. |

Names: mesh ID `ccp-mesh`; trust domain `cluster.local` (shared); cluster IDs `ccp-aws` and `ccp-gcp`; networks `network-aws` and `network-gcp`.

#### Stage 5 notes
- **Reader role: Istio's standard one (decided 2026-12-08, option A).** At first a narrower role without Secrets was used, but the AWS istiod lists Secrets cluster-wide in a remote cluster and never finished syncing GKE ("secrets is forbidden"). There's no istiod setting to turn that watch off, and Kubernetes RBAC can't limit it to some Secret types. So the remote secret uses the chart's standard reader role: read-only, but it can read every Secret on GKE. Limits: the GKE API is reachable only from the AWS NAT and the admin IP, the token is recreated on every daily rebuild, and `scripts/istio-remote-secret.sh` refuses a token that can create, update or delete. Rejected: no remote secret (static ServiceEntries on AWS), which drops the brief's one-way remote secret and automatic discovery.
- **East-west gateway ports.** The gateway chart's `networkGateway` shortcut also exposes 15012 and 15017. Those are only for clusters whose istiod serves another, so the network settings are set by hand, and the Service exposes only 15443 (mTLS) and 15021 (health).
- **EKS webhook port.** istiod serves its webhooks on 15017, which the EKS module's node security group doesn't open. `aws/20-cluster` adds that one rule. GKE needs nothing: its control plane already reaches other webhook ports.
- **DNS capture on.** Sidecars answer DNS for services that only exist in the other cluster (`ISTIO_META_DNS_CAPTURE`), so AWS collectors can resolve the GCP telemetry services without placeholder Services.
- **The permanent `AuthorizationPolicy`** (only the collector's service account may write) is created in Stage 6 together with the `observability` namespace and the collector. Stage 5 tests the same mechanism on the echo service.
- **Pipeline bug found (2026-12-08): single-plan applies did nothing.** The apply job downloaded the wave's plans with a name pattern. With two matches each plan landed in its own folder; with **one** match it landed elsewhere, the loop skipped it, and the job still went green. So the gcp/30 east-west resources (PR #17) and the EKS 15017 rule (PR #18) were approved but never applied. Fix: download each cloud's plan **by name** into `plans/<cloud>/`, using per-cloud outputs from the `changes` job. The job now fails if an expected plan is missing or if nothing was applied. Lesson: check the resources in the cloud, not just the job's green tick.
- **Follow-ups (approved 2026-12-08).**
  - The east-west Service no longer exposes the health port 15021. GKE's automatic firewall rule opened it to anyone, and the load balancer's health check uses kube-proxy on each node instead (`externalTrafficPolicy: Cluster`). Only 15443 remains, reachable from the AWS NAT alone.
  - **Start order on rebuild:** Argo CD now reports a child Application's real health to `root` (a health check for `argoproj.io/Application` in `argocd-cm`). The GCP `istio-eastwest` app is in **sync wave 1**, so it's created only after every wave-0 app, istiod included, is Healthy. Created earlier, its pod gets no proxy and is stuck on the image `auto`. AWS has no waves: its `istio-config` stays Degraded until the remote secret exists, and it mustn't block istiod.

### Stage 6: Observability and alerting (decided 2026-12-08)

| # | Decision | Choice |
|---|---|---|
| 6.1 | Collector | **Grafana Alloy** on both clusters. It scrapes metrics, reads pod logs and receives OTLP traces, and sends them to Mimir, Loki and Tempo. On AWS, metrics are buffered on disk (remote-write WAL); logs and traces are buffered in memory and retried. Rejected: the OpenTelemetry Collector (more configuration, less natural fit with the Grafana stack). |
| 6.2 | Mimir as a monolith | **Our own manifests** (StatefulSet, config, Service) with the official `grafana/mimir` image: `-target=all`, one pod, the classic architecture (no Kafka), replication factor 1, multi-tenancy off. The pinned `mimir-distributed` chart has no monolithic mode, and by default deploys 16 workloads including Kafka and MinIO. Rejected: a trimmed chart (still about 10 pods, not monolithic). |
| 6.3 | Grafana access | **`kubectl port-forward`** only: nothing exposed. Admin password generated into `ccp-grafana-admin-password`; anonymous access off. Rejected: exposing it through Envoy Gateway (a public login page; staging certificates on daily rebuilds). |
| 6.4 | First dashboards | As code: (1) per-cluster overview (nodes, pods, CPU, memory); (2) weatherapp traffic from Envoy Gateway metrics (requests, errors, latency per cloud); (3) telemetry pipeline health (collector buffers, rejected samples, ingestion). Traces and logs through Grafana Explore. |
| 6.5 | First alert rules | Grafana-managed, to Slack: a scrape target down 5 min; no samples from `ccp-aws` for 5 min; a collector buffer growing for 10 min; weatherapp 5xx above 5 % for 5 min; a pod restarting repeatedly. The Route 53 → SNS alarm path is Stage 7. |
| 6.6 | Slack | A **Slack incoming webhook** for **#ccp-alerts**, stored as `ccp-slack-webhook-url` (written by the user with `scripts/secret-put.sh`) and delivered to Grafana by External Secrets. The URL never enters Git. Rejected for now: a bot token. |

#### Stage 6 versions (checked 2026-12-08)

All Stage 0 pins are still the newest releases, with no new security advisories: Mimir 3.2.7 (image), Loki chart 21.6.6 (3.7.11), Tempo chart 3.2.1 (3.1.1), Grafana chart 14.7.1 (13.3.2), Alloy chart 1.16.0 (v1.22.0). Added (approved 2026-12-09): `prometheus-community/kube-state-metrics` 9.1.1 (v2.20.0) and `prometheus-community/prometheus-node-exporter` 6.0.0 (v1.13.1).

#### Stage 6 design notes (2026-12-08, found while building)

- **One Alloy per cluster.** A single Deployment does everything: it scrapes metrics, reads pod logs through the Kubernetes API (`loki.source.kubernetes`) and receives OTLP traces. No DaemonSet and no host log mounts are needed. That is enough at this size.
- **The AWS buffer is on an emptyDir, not a disk.** EKS here has no EBS CSI driver, so no PersistentVolume is possible. The metrics WAL (kept up to 8 h) survives a Mimir or link outage while the Alloy pod lives, but is lost if the pod restarts. Logs and traces are buffered in memory and retried (traces for up to 30 min).
- **kube-state-metrics and node-exporter run in `kube-system`, outside the mesh.** node-exporter uses the host network and can't have a sidecar. Alloy, which is in the mesh, scrapes both over plain HTTP.
- **Dashboard 2 (6.4)** uses the weatherapp's own metrics (requests, 5xx ratio, latency by endpoint), plus one panel of Envoy Gateway response classes and a panel of the app's warning and error logs. Rule 4 (6.5) uses the app's metric `weatherapp_http_requests_total`.
- **Rule 2 (6.5)** is `absent(up{cluster="ccp-aws"})` for 1 min. A series goes stale 5 min after its last sample, so the rule fires about 6 min after AWS goes quiet.
- **Who may write.** Mimir, Loki and Tempo have Istio AuthorizationPolicies: only Alloy (from either cluster) and the component itself may call them, and Grafana may only read. Grafana can't call the push paths.
