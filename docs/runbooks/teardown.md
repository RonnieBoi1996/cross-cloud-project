# Teardown runbook

How to remove what this project built, safely and in the right order.
Each stage adds its own section. **Tear down in reverse stage order**: the newest stage first.

**Daily routine (O1, O2):** the infrastructure is torn down at the end of every working day, everything except the `00-bootstrap` layers, and rebuilt the next day ("Rebuilding after a teardown" below). The `ccp-*` cloud secrets are **kept**, so skip the "cloud secrets" steps on a daily teardown. The weatherapp certificate uses Let's Encrypt staging on daily rebuilds (O3).

Before every step, check where your commands will land:

```bash
aws sts get-caller-identity
gcloud config list
kubectl config get-contexts   # always pass --context ccp-aws or --context ccp-gcp
```

> **Never delete the AWS GitHub OIDC provider** (`token.actions.githubusercontent.com`).
> Another project created it and shares it. This project only reads it through a Terraform
> data source, so `terraform destroy` will not touch it. Don't delete it by hand either.

---

## Stage 6: Observability

### What exists
- **In the clusters:** the Argo CD apps `observability-config`, `alloy`, `kube-state-metrics` and `prometheus-node-exporter` on both clusters. On GCP, also `mimir`, `loki`, `tempo` and `grafana`. No load balancers: Grafana is reached by `kubectl port-forward` (D6.3).
- **Created by a controller, not Terraform:** a GCE persistent disk for each PVC on GKE (Mimir 20 Gi, Loki 10 Gi, Tempo 10 Gi, Grafana 2 Gi). **GKE does not delete these when the cluster is deleted**, so they'd be left behind and billed.
- **Terraform `gcp/30-platform`:** the buckets `ccp-roncohen-gcp-{mimir,loki,tempo}` and their IAM bindings. `force_destroy` is on, so the daily destroy of `30-platform` deletes them with their data. Telemetry doesn't survive a teardown.
- **Cloud secrets:** `ccp-grafana-admin-password` and `ccp-slack-webhook-url`. They're kept on a daily teardown (O2).

### Order
1. **Disks first.** On GKE, delete the Argo CD apps `grafana`, `tempo`, `loki` and `mimir`. Then delete the StatefulSet volumes, which Argo CD doesn't own: `kubectl --context ccp-gcp -n observability delete pvc --all`. Wait until `kubectl --context ccp-gcp get pv` shows none of them, and check that `gcloud compute disks list --filter="name~^pvc-"` is empty.
2. The rest goes with the clusters, or with `30-platform`.

---

## Stage 5: Istio mesh

### What exists
- **In the clusters:** the Argo CD apps `istio-base`, `istiod`, `istio-csr` and `istio-config` on both clusters, and `istio-eastwest` on GCP.
- **Created by a controller, not Terraform:** the GCP forwarding rule for the east-west gateway, on the reserved address `ccp-gcp-eastwest-ip`.
- **Terraform `gcp/30-platform`:** that address and its two firewall rules. **`aws/20-cluster`:** the node security group rule for port 15017.
- **Cloud secrets:** `ccp-mesh-root-cert`, `ccp-mesh-ca-aws`, `ccp-mesh-ca-gcp` and `ccp-istio-remote-gcp`. They're kept on a daily teardown (O2).
- **On your machine:** the root CA in `~/.ccp-mesh-ca`, plus its backup in your password manager. **Never delete these** unless you mean to replace the whole mesh CA.

### Order
1. **Load balancer first.** Delete the Argo CD app `istio-eastwest` on GCP. Then check that `gcloud compute forwarding-rules list` no longer shows it, before any VPC destroy.
2. The rest goes with the clusters, or with `30-platform` and `20-cluster`.

---

## Stage 4: Application, ingress and TLS

### What exists
- **In the clusters:** the `weatherapp` namespace (app, Gateway, certificate, secrets), Envoy Gateway, the `envoy-gateway-config` and `cert-manager-config` apps, and on EKS the AWS Load Balancer Controller.
- **Created by controllers, not Terraform:** the AWS Network Load Balancer `ccp-aws-gateway` and its security groups (by the AWS Load Balancer Controller), and the GCP forwarding rule on the reserved address (by GKE).
- **Terraform `aws/30-platform`:** the zone `ccp.roncohen.click`, its NS record in `roncohen.click`, the cert-manager roles (Pod Identity and GKE federation), the GKE OIDC provider and the load balancer controller role.
- **Terraform `gcp/30-platform`:** the reserved address `ccp-gcp-gateway-ip`.
- **Cloud secrets:** `ccp-aws-account-id`, `ccp-weather-api-key`, `ccp-weatherapp-secret-key`.

### Order
1. **Load balancers first.** Delete the Argo CD apps `weatherapp` and `envoy-gateway-config` on both clusters (and `istio-eastwest` on GCP, Stage 5) (`kubectl --context <ctx> -n argocd delete application <name>`; their finalizers remove what they created). That deletes Envoy's `LoadBalancer` Service, so the controllers remove the NLB and the GCP forwarding rule. Check they're gone: `aws elbv2 describe-load-balancers --names ccp-aws-gateway` should report "not found", and `gcloud compute forwarding-rules list` should be empty. **Do this before any VPC destroy**, or it hangs on the load balancer's network interfaces.
2. **On EKS, delete the AWS Load Balancer Controller app only after step 1**: it's the one that removes the NLB.
3. **Terraform `30-platform`:** removes the zone, the NS record in the parent zone (nothing else in `roncohen.click` is touched), the roles and the reserved address. Route 53 refuses to delete a zone that still has records other than NS and SOA: if cert-manager left a `_acme-challenge` TXT record behind, delete it first.
4. **Cloud secrets:** as in Stage 2, step 4.

**Full teardown (everything except bootstrap):** as long as step 1 is done first, destroying the clusters removes everything inside them.

---

## Stage 2: Platform bootstrap

### What exists
- **In the clusters:** Argo CD and the apps it manages (cert-manager, External Secrets, and on EKS also metrics-server and Cluster Autoscaler).
- **Terraform `*/30-platform`:** IAM roles and Pod Identity associations (AWS), IAM bindings (GCP).
- **Terraform `*/00-bootstrap`:** the GitHub CI identities (AWS roles, the GCP Workload Identity pool `ccp-github` and its service accounts).
- **GitHub:** repo secrets, the `production` environment, branch protection on `main`, and three workflows.
- **Cloud secrets named `ccp-*`:** created by `scripts/secret-put.sh`, not by Terraform.

### Order
1. **Turn off the daily drift check first**, or it fails and emails you once the secrets or roles are gone:
   `gh workflow disable secrets-drift-check`
2. **Cluster add-ons (optional):** if you're destroying the clusters too (Stage 1 teardown), you can skip this step, because everything inside a cluster goes with it.
   To remove them while keeping the clusters:
   - Delete the child Applications **before** Argo CD itself. Most of them have a finalizer, which tells Argo CD to delete everything the app created. That only works while Argo CD is running. If Argo CD is gone first, those Applications get stuck in "deleting".
   - `kubectl --context <ctx> -n argocd delete application root` first, so it can't recreate the children. `root` has no finalizer, so this leaves the children in place.
   - Then delete the other Applications, except `argocd`, and wait until they're gone.
   - Last: `helm --kube-context <ctx> uninstall argocd -n argocd`. The `argocd` Application has no finalizer on purpose, so deleting it never removes Argo CD by accident.
3. **Terraform `30-platform` on both clouds:** destroy through a PR that removes the resources, or locally with `terraform destroy` after reviewing the plan.
4. **Cloud secrets:** list them (`aws secretsmanager list-secrets`, `gcloud secrets list`) and delete the `ccp-*` ones.
   AWS keeps deleted secrets for a recovery window (7 to 30 days). A name can't be reused until that window ends.
5. **CI identities (`00-bootstrap`):** only during a full teardown, and **last**, because CI needs them to apply anything else. Destroy them locally.
6. **GitHub (manual, with `gh`):** delete the repo secrets and the `production` environment, and remove branch protection if you want.

---

## Rebuilding after a teardown

If the bootstrap layers still exist, CI rebuilds everything else in one run (D2.10):
1. `gh workflow run terraform --ref main`. Wave 10 plans both networks; check the job summaries (creates only), then approve `production`.
2. Wave 20 then plans the clusters against the new networks. CI passes the **new** AWS NAT IP to GKE by itself (D2.10a). Approve.
3. Wave 30 plans the platform layers. Approve.
4. Refresh kubeconfig for `ccp-aws` and `ccp-gcp`, run `scripts/bootstrap-argocd.sh aws` and `gcp`, and check that every Argo CD app is Synced and Healthy.
5. `gh workflow enable secrets-drift-check`.
6. **Mesh (Stage 5):** once Argo CD shows `istio-config` Synced on GKE, run `scripts/istio-remote-secret.sh`. A new GKE cluster means a new API CA and new tokens, so the remote secret has to be recreated on every rebuild. The CA secrets survive, because the cloud secrets are kept.
7. **Observability (Stage 6):** nothing to run. Alloy on AWS reaches Mimir, Loki and Tempo through the mesh once step 6 is done, and buffers until then. Check the "telemetry pipeline" dashboard for both clusters.

For a local plan of `gcp/20-cluster`, set `TF_VAR_aws_nat_cidrs` yourself (e.g. `'["<nat-ip>/32"]'`), or the plan removes the AWS NAT from the GKE API allow list.

---

## Stage 1: Foundation

Destroy in this order: `20-cluster`, then `10-network`, then `00-bootstrap`, on each cloud.

- **Kubernetes load balancers first.** Before destroying a VPC, delete every `Service` of type `LoadBalancer` and every Ingress or Gateway, and check in the console or CLI that their load balancers are gone. Otherwise the VPC destroy hangs on network interfaces it doesn't know about. Stage 1 and 2 create none, but later stages will.
- **GKE `deletion_protection`** is on. Set it to `false` and apply before destroying `gcp/20-cluster`.
- **The GCP project** has `deletion_policy = "PREVENT"`. Change that first if you really want to delete the project. Deleting the project removes everything in it, and it can be restored for 30 days.
- **State buckets** are destroyed last, with `00-bootstrap`. Terraform keeps its state in them, so move the state back to a local file first (`terraform init -migrate-state` after removing the backend block).
