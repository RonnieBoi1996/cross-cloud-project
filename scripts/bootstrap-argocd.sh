#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# One-time Argo CD install for one cluster (D2.1).
#
#   scripts/bootstrap-argocd.sh aws    # kubectl context ccp-aws
#   scripts/bootstrap-argocd.sh gcp    # kubectl context ccp-gcp
#
# What it does:
#   1. Installs Argo CD with Helm: pinned chart version, values from this repo.
#   2. Applies the "root" app, which points Argo CD at gitops/bootstrap/<cloud>/apps.
#      One of those apps is Argo CD itself, so from then on Argo CD manages
#      its own upgrades from Git.
#
# Safe to run again: helm upgrade --install and kubectl apply only bring
# things in line with the repo.
# -----------------------------------------------------------------------------
set -euo pipefail

CLOUD="${1:-}"
case "$CLOUD" in
  aws | gcp) ;;
  *) echo "usage: $0 <aws|gcp>" >&2; exit 1 ;;
esac

CONTEXT="ccp-$CLOUD"
CHART_VERSION="10.20.4" # keep in step with gitops/bootstrap/<cloud>/apps/argocd.yaml
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"

# --- Safety: show exactly which cluster is targeted, then ask. ---
echo "Target kubectl context: $CONTEXT"
kubectl config view -o jsonpath="{.contexts[?(@.name==\"$CONTEXT\")].context.cluster}" && echo
kubectl --context "$CONTEXT" get nodes
read -r -p "Install Argo CD $CHART_VERSION into this cluster? [y/N] " answer
[[ "$answer" == "y" ]] || { echo "Aborted."; exit 1; }

# --- 1. Install Argo CD with the same chart and values the argocd app uses. ---
helm upgrade --install argocd argo-cd \
  --kube-context "$CONTEXT" \
  --repo https://argoproj.github.io/argo-helm \
  --version "$CHART_VERSION" \
  --namespace argocd --create-namespace \
  --values "$REPO_ROOT/gitops/base/argocd/values.yaml" \
  --values "$REPO_ROOT/gitops/overlays/$CLOUD/argocd/values.yaml" \
  --wait --timeout 10m

# --- 2. Hand over to Git: create the root app. ---
kubectl --context "$CONTEXT" apply -f "$REPO_ROOT/gitops/bootstrap/$CLOUD/root.yaml"

echo
echo "Done. Argo CD now syncs gitops/bootstrap/$CLOUD/apps from the main branch."
echo "Watch it:  kubectl --context $CONTEXT -n argocd get applications -w"
