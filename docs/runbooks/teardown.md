# Teardown runbook

How to remove what this project built, safely and in the right order.
Each stage adds its own section. **Tear down in reverse stage order**: the newest stage first.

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

For a local plan of `gcp/20-cluster`, set `TF_VAR_aws_nat_cidrs` yourself (e.g. `'["<nat-ip>/32"]'`), or the plan removes the AWS NAT from the GKE API allow list.

---

## Stage 1: Foundation

Destroy in this order: `20-cluster`, then `10-network`, then `00-bootstrap`, on each cloud.

- **Kubernetes load balancers first.** Before destroying a VPC, delete every `Service` of type `LoadBalancer` and every Ingress or Gateway, and check in the console or CLI that their load balancers are gone. Otherwise the VPC destroy hangs on network interfaces it doesn't know about. Stage 1 and 2 create none, but later stages will.
- **GKE `deletion_protection`** is on. Set it to `false` and apply before destroying `gcp/20-cluster`.
- **The GCP project** has `deletion_policy = "PREVENT"`. Change that first if you really want to delete the project. Deleting the project removes everything in it, and it can be restored for 30 days.
- **State buckets** are destroyed last, with `00-bootstrap`. Terraform keeps its state in them, so move the state back to a local file first (`terraform init -migrate-state` after removing the backend block).
