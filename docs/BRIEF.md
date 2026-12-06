# Implementation brief: multi-cloud Kubernetes (EKS + GKE) with Istio, DNS failover and Grafana observability

Read this entire brief before doing anything. Then start at Stage 0. Never start a stage until I explicitly tell you to.

---

## 1. Who I am and how to work with me

- I'm in a DevOps training program and hold a B.Sc. in computer science. My theory is solid, but I have little hands-on coding experience.
- Keep code and config simple, readable and commented. Prefer boring, well-documented approaches over clever ones.
- Explain what you do and why, in plain language, without assuming I know the tool. After each stage, give me commands I can run to check the result myself.
- Use metric units everywhere.

---

## 2. Operating rules (apply to every stage)

### 2.1 Stages and gates
- Work only on the current stage. At the end of each stage, deliver the stage report (2.4) and **stop**. Wait for my approval before continuing.
- At the start of each stage: restate the goal, list what you plan to create, and ask me every decision that stage needs (2.2), all in one batch.
- Everything is infrastructure as code in the repo. No console clicking. If something truly can't be code, give me exact manual steps and ask me to do them.

### 2.2 Architectural decisions belong to me
An **architectural decision** is any choice between technologies, patterns, topologies or security postures that is not already fixed in section 3. It also covers anything that materially changes cost, and any change to a fixed decision.

When you reach one:
1. **Stop.** Do not pick silently, and do not choose a default and tell me afterwards.
2. Present it as: the question, 2 to 3 options with pros and cons, **your recommendation and why**, and what else depends on the choice. Use your question tool if you have one.
3. Wait for my answer, then record it in `docs/DECISIONS.md`.

Section 3 is final. If one of those decisions turns out to be infeasible or wrong, stop and show me the evidence and options. Do not work around it.

Not architectural (just proceed and mention it in the report): variable names, file names within the agreed layout, formatting, comments.

### 2.3 Safety rules
- **Before any command that changes a cloud or cluster**, show me the active identity and target: `aws sts get-caller-identity`, `gcloud config list`, `kubectl config current-context`. Hitting the wrong account, project or cluster is the biggest risk.
- **Terraform:** run `fmt`, `validate`, `plan`. Show me a summary (creates, changes, destroys, and call out every destroy or replace) and wait for my explicit approval before `apply`. Never use `-auto-approve`. Never run `destroy` unless I ask.
- Don't `kubectl delete` or `helm uninstall` anything you didn't create in this project. Don't use `--force` flags.
- **Secrets:** never put them in the repo, logs, chat or committed variable files. Add a proper `.gitignore`. Values go only into the cloud secret stores. When I must supply a value, tell me how to enter it myself without it being echoed. Terraform state can contain secrets, so use encrypted, versioned, access-restricted remote state.
- **Least privilege** for all IAM. Use federation or workload identity instead of static cloud keys. If you believe an exception is needed, ask me.
- Tag and label every resource (project, stage) so cost and teardown are traceable.
- **Cost:** before the first apply of each stage, name the main cost drivers. Don't quote prices from memory. Check the providers' current pricing pages if I ask. Don't leave anything running that the stage doesn't need.
- **Versions:** before Stage 1, research current stable versions and compatibility from official docs (Terraform and providers, Kubernetes on EKS and GKE, Istio and its supported Kubernetes versions, Argo CD, cert-manager, External Secrets Operator, Mimir, Loki, Tempo, Grafana, Alloy). Propose one pinned version table for my approval. Pin everything, with no `latest`.
- Don't rely on memory for fast-moving details (Helm values, flags, APIs). Check the official docs for the pinned versions, and tell me if the docs contradict this brief.
- If a command fails twice for the same reason, stop and explain instead of looping.
- **Git:** one branch per stage. Commit at the end of a stage only after I approve. Don't push or merge unless I ask.
- **Teardown:** destroy in reverse stage order. Before destroying a VPC, make sure load balancers created by Kubernetes controllers are gone first, or the destroy will hang. Document this in the relevant stage report.

### 2.4 Stage report format
1. What was built, in plain language, and why.
2. Files created or changed.
3. How I can verify it myself (commands).
4. The verification results you ran.
5. Anything that deviated from this brief or surprised you.
6. Teardown notes for this stage.
7. Decisions I'll need to make in the next stage (preview).

Then stop and wait.

---

## 3. Final design decisions (do not change without asking)

**Goal:** a stateless weatherapp monolith, with a Grafana observability stack, DR and failover. It is a single-user learning project, so scale is minimal.

**Topology and roles**
- One independent Kubernetes cluster per cloud: EKS on AWS and GKE on GCP, each with its own control plane. No stretched cluster.
- **AWS = primary.** It serves clients, runs the full app, and runs telemetry collectors.
- **GCP = monitoring and DR.** It runs the Grafana stack and a warm standby of the app (1 replica, scaled by HPA and Cluster Autoscaler as needed).
- The app is stateless with no database. It needs a **shallow `/health` endpoint** (app and ingress only, never the external weather API).

**Provisioning and GitOps**
- Terraform for infrastructure, with **separate state per cloud**: AWS-side state in S3 with native locking, GCP-side state in GCS (encrypted and versioned; check the current locking docs for the pinned Terraform version). A small bootstrap config creates the state buckets. Within each cloud, state is split into layers (such as network, cluster, platform); the layer boundaries are proposed in Stage 0 for my approval. Route 53 and failover resources live in the AWS-side state. **Do not use `terraform_remote_state` across clouds**: pass cross-cloud values as variables, or read the real resource through a data source.
- Argo CD, **one instance per cloud**, each syncing from one shared GitHub repo with per-cluster overlays.
- GitHub hosts the repo and runs CI/CD (GitHub Actions).

**Service mesh (Istio)**
- Multi-primary (each cluster has its own istiod) and multi-network (one network per cloud, joined through east-west gateways). Sidecar mode.
- **Only the collectors (AWS) and the observability stack (GCP) are in the mesh.** The weatherapp itself is not meshed.
- The mesh secures telemetry: strict mTLS (`PeerAuthentication`) plus an `AuthorizationPolicy` allowing only the collector's service account to write.
- Shared root CA, with a per-cluster intermediate CA issued via cert-manager and istio-csr. Same mesh ID and trust domain, distinct cluster IDs and network labels.
- East-west gateways expose **only the telemetry services**, not everything.
- Cross-cluster discovery uses a **one-way, read-only remote secret** (AWS istiod reads the GCP API server). It lives in a secrets manager, not in Git, and is rotated.

**DNS failover and failback (Route 53)**
- Failover routing: primary is the AWS ingress, secondary is the GCP ingress.
- Health checks: fast 10 s interval, 3 failures, against the shallow `/health`. TTL about 60 s. The secondary has a health check too.
- **Automatic failover, manual failback via a latch (option A):**
  - The primary record uses a **calculated health check** = AND(endpoint health check, "failback allowed" flag).
  - The flag is a CloudWatch custom metric with an alarm, in us-east-1, initial state *allow*.
  - When the primary endpoint check fails, an alarm triggers automation (EventBridge or SNS, then Lambda) that sets the flag to *hold* and sends a Slack alert.
  - I release it by setting the flag to *allow* (provide a script and a runbook).
  - If the automation fails, failback becomes automatic, which is the safe direction. Failover itself must never depend on the automation.
- Standby scaling: 1 replica, with HPA and Cluster Autoscaler adding replicas and nodes on demand.

**Images, certificates and secrets**
- GitHub Actions builds once and pushes the **same digest** to ECR and Artifact Registry, authenticating with OIDC federation. Each cluster pulls from its **own cloud's registry** using IRSA or Pod Identity (AWS) and Workload Identity (GCP), with no pull secrets.
- cert-manager issues certificates using the **DNS-01** challenge, so the standby has a valid certificate for the shared hostname.
- The GCP cert-manager authenticates to Route 53 by **workload identity federation from GKE into AWS**: an IAM OIDC identity provider trusts the GKE cluster's OIDC issuer, and cert-manager's service account assumes an IAM role (with trust conditions on the service account subject and audience). The role allows only the needed Route 53 actions: `route53:ChangeResourceRecordSets` on the one hosted zone, plus `route53:GetChange` and `route53:ListHostedZonesByName`. **No static AWS keys.** The AWS cert-manager uses its normal IRSA or Pod Identity role. Check that the pinned cert-manager version supports web-identity authentication, and tell me if it doesn't.
- External Secrets Operator in each cluster, reading that cloud's native store (AWS Secrets Manager, GCP Secret Manager). A single script or CI job writes each secret to both stores, and a periodic drift check compares them.

**Observability (in GCP)**
- Single-instance **Mimir** (monolithic mode, replication factor 1, multi-tenancy off), Loki (single binary), Tempo (single binary) and Grafana. Storage is GCS buckets.
- Collectors on AWS send metrics, logs and traces through the mesh to GCP. They buffer locally and retry if the link or GCP is down. The GCP cluster has its own local collection.
- Info-level logs with access logs on, 100% trace sampling, 30 s metric scrapes.
- **Retention: 7 days** for metrics, logs and traces, set in each component, plus an 8-day bucket lifecycle rule as a backstop.
- Alerting goes to **Slack**: Grafana alerts, plus a Route 53 health-check alarm path through SNS that does not depend on GCP.

**Sizing (starting point, to adjust after measuring)**
- AWS: 2 nodes of about 2 vCPU / 8 GB, with autoscaling headroom.
- GCP: 2 nodes of about 2 vCPU / 8 GB, with autoscaling headroom of 1 to 2 nodes.
- Rough requests on GCP: Mimir 1 vCPU / 2 GB, Loki 0.5 vCPU / 1 GB, Tempo 0.5 vCPU / 1 GB, Grafana 0.25 vCPU / 512 MB. Disks: Mimir 20 GB, Loki 10 GB, Tempo 10 GB, Grafana 2 GB.

**Out of scope:** multi-region, active-active, databases, WAF or CDN, meshing the app, and application code changes (except adding `/health` if it's missing, and only with my approval).

---

## 4. Decisions NOT yet made (ask me at the stage shown, with options and your recommendation)

| Stage | Decision |
|---|---|
| 0 | Repo layout, naming and tagging convention, regions, AWS account and GCP project, domain and Route 53 hosted zone (existing or new), the **layer boundaries within each cloud's Terraform state** (for example network, cluster, platform), git workflow, the pinned version table |
| 1 | Network CIDRs (non-overlapping), node instance types, single-AZ vs multi-AZ nodes, **GKE API server exposure** (needed for the one-way remote secret; suggest a public endpoint restricted by authorized networks to the AWS NAT egress IPs), EKS API access |
| 2 | Argo CD bootstrap method, repo credential type (deploy key, GitHub App or token), Argo structure (app-of-apps or ApplicationSet) |
| 3 | How CI updates image digests in the overlays (PR or direct commit), image scanning and signing, location of the app source and Dockerfile |
| 4 | Ingress or Gateway API implementation (**verify current maintenance status; ingress-nginx was announced for retirement, so don't propose it unless you confirm it's still maintained**), whether `/health` exists |
| 5 | Root CA generation and where the root key is stored (never in the repo), remote-secret rotation approach, Istio install method (suggest Helm via Argo CD) |
| 6 | Collector choice (Grafana Alloy vs OpenTelemetry Collector), how I access Grafana (port-forward or exposed with authentication), initial dashboards and alert rules |
| 7 | Alias vs CNAME records, how SNS notifications reach Slack, runtime details of the automation |

---

## 5. Stages

### Stage 0: Preparation (no cloud changes)
- Check that required tools are installed (terraform, kubectl, helm, aws, gcloud, istioctl, argocd, gh). Tell me what's missing.
- Ask me the Stage 0 decisions and gather every input you need in one batch.
- Research versions and propose the pinned table.
- Propose the repo layout, for example `terraform/`, `gitops/base`, `gitops/overlays/aws`, `gitops/overlays/gcp`, `.github/workflows/`, `scripts/` and `docs/`.
- Create `docs/DECISIONS.md` (all of section 3 plus my answers) and a README skeleton.
- **Deliverable:** the confirmed inputs and decisions, and the empty repo structure.

### Stage 1: Foundation
- State backends (a small bootstrap config creates the S3 and GCS state buckets, then migrates its own state into them), separate state per cloud and layer, networks, EKS and GKE clusters with autoscaling node pools, OIDC and workload-identity setup, the GCS buckets (7-day plus 1-day lifecycle) for Mimir, Loki and Tempo.
- **Verify:** `kubectl get nodes` on both contexts, and workload identity or IRSA works with a small test.

### Stage 2: Platform bootstrap
- Argo CD in each cluster, wired to the GitHub repo and managing itself.
- cert-manager, External Secrets Operator with a `ClusterSecretStore` per cloud, metrics-server and Cluster Autoscaler.
- The secrets-sync script and the drift-check job.
- **Verify:** a test secret syncs from each cloud's store into its cluster, and Argo CD shows everything healthy.

### Stage 3: Images and CI/CD
- ECR and Artifact Registry, the GitHub Actions workflow with OIDC to both clouds, same-digest push, and the digest-update mechanism I chose.
- **Verify:** a test build lands in both registries with identical digests, and each cluster can pull its own copy.

### Stage 4: Application and ingress
- Deploy the weatherapp on AWS at full size, and the standby on GCP (1 replica, HPA, Cluster Autoscaler).
- Ingress or Gateway, and TLS through cert-manager DNS-01. For GCP, create the federation into AWS (an IAM OIDC provider trusting the GKE issuer, plus a Route 53-scoped role for cert-manager's service account) and configure the issuer to use it. Add `/health` only if I approve.
- **Verify:** both ingresses serve valid HTTPS for the shared hostname. Test the standby directly, for example with a hosts-file override or `curl --resolve`. Confirm the GCP certificate was issued through the federated role, with no static AWS key anywhere.

### Stage 5: Istio mesh
- Generate the root CA (key stored outside the repo as I decide), per-cluster intermediates via cert-manager and istio-csr, istiod multi-primary and multi-network, east-west gateways restricted to the telemetry services, the one-way read-only remote secret, strict mTLS and the `AuthorizationPolicy`.
- Sidecar injection only in the collector and observability namespaces.
- Before the real stack exists, test with a temporary echo service on GCP and a client on AWS, then delete both.
- **Verify:** `istioctl` shows both clusters' endpoints, the allowed client succeeds, and an unauthorized client is denied.

### Stage 6: Observability and alerting
- GCP: Mimir (monolithic, RF 1, multi-tenancy off), Loki, Tempo and Grafana, with GCS storage and 7-day retention configured in each component.
- AWS: collectors that ship metrics, logs and traces through the mesh, with local buffering.
- Grafana data sources, basic dashboards, and Slack alerting with a small set of rules (for example target down, ingestion failing, collector buffer growing).
- **Verify:** data from both clusters is visible, the 7-day settings are confirmed in config, and a deliberate test alert reaches Slack.

### Stage 7: DNS failover and the failback latch
- Route 53 health checks (primary and secondary), failover records, the calculated health check, the CloudWatch flag metric and alarm (us-east-1), the automation that sets *hold* on failure, SNS to Slack alerts, and the release script and runbook.
- Check Route 53 and CloudWatch behavior against the official docs, especially calculated checks, handling of insufficient alarm data, and what happens when both targets are unhealthy. Tell me about any difference from this brief.
- Keep any code (such as the Lambda) simple and commented, and explain it to me.
- **Verify:** dry-run the logic before the game day.

### Stage 8: Game day and documentation
Run these tests with me, one at a time, and record timings:
1. Block or scale down the AWS ingress and time the failover.
2. Confirm the latch holds traffic on GCP after AWS recovers.
3. Release the flag, and confirm the failback and scale-down.
4. Take GCP down and check the alerts and collector buffering.
5. Rotate the remote secret and run the secret drift check.

Fix issues found, then finalize the docs: architecture overview, runbooks (failover, failback, secret rotation, teardown), the decision log, and a cost and teardown guide.

---

**Begin with Stage 0 now. Do not go beyond it.**
