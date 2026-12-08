#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# Static checks for gitops/ (D2.4). Needs no cluster, and runs in CI on every PR.
#
# For every Argo CD Application under gitops/bootstrap/<cloud>/:
#   1. Validate the Application file itself against Argo CD's schema.
#   2. Render what Argo CD would deploy:
#        Helm sources       -> helm template (pinned chart + the same values files)
#        Kustomize sources  -> kubectl kustomize
#   3. Validate every rendered object against the Kubernetes 1.36 schemas and
#      the CRD schemas (cert-manager, ESO, Argo CD ...).
#
# Requires: helm, kubectl, yq (v4), kubeconform.
# -----------------------------------------------------------------------------
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
K8S_VERSION="1.36.0"
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT

# Where kubeconform finds schemas: built-in Kubernetes types first, then the
# community CRD catalog (Group/Kind_version.json).
# CustomResourceDefinition objects are skipped: the Kubernetes schema set has
# no schema for them. They come unchanged from the upstream charts, and the
# custom resources we write ourselves ARE checked, against the CRD catalog.
KUBECONFORM=(kubeconform -strict -summary -kubernetes-version "$K8S_VERSION"
  -skip CustomResourceDefinition
  -schema-location default
  -schema-location 'https://raw.githubusercontent.com/datreeio/CRDs-catalog/main/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json')

failed=0
for app in "$REPO_ROOT"/gitops/bootstrap/*/root.yaml "$REPO_ROOT"/gitops/bootstrap/*/apps/*.yaml; do
  rel="${app#"$REPO_ROOT"/}"
  name="$(yq '.metadata.name' "$app")"
  cloud="$(basename "$(dirname "$(dirname "$app")")")"
  [[ "$(basename "$app")" == root.yaml ]] && cloud="$(basename "$(dirname "$app")")"
  ns="$(yq '.spec.destination.namespace' "$app")"
  rendered="$OUT/$cloud-$name.yaml"
  echo "=== $rel"

  # 1. The Application object itself.
  "${KUBECONFORM[@]}" "$app" || { failed=1; continue; }

  # 2a. Multi-source Helm app: render the chart with its values files.
  if [[ "$(yq '.spec.sources | length' "$app")" -gt 0 ]]; then
    repo="$(yq '.spec.sources[0].repoURL' "$app")"
    chart="$(yq '.spec.sources[0].chart' "$app")"
    version="$(yq '.spec.sources[0].targetRevision' "$app")"
    release="$(yq '.spec.sources[0].helm.releaseName' "$app")"
    values=()
    while read -r vf; do
      values+=(--values "$REPO_ROOT/${vf#\$values/}") # $values/ = this repo's root
    done < <(yq '.spec.sources[0].helm.valueFiles[]' "$app")

    # A repoURL without http(s):// is an OCI registry (e.g. Envoy Gateway on
    # Docker Hub); Argo CD writes it without "oci://", helm needs the prefix.
    if [[ "$repo" == http://* || "$repo" == https://* ]]; then
      chart_ref=("$chart" --repo "$repo")
    else
      chart_ref=("oci://$repo/$chart")
    fi
    helm template "$release" "${chart_ref[@]}" --version "$version" \
      --namespace "$ns" --kube-version "$K8S_VERSION" --include-crds \
      "${values[@]}" > "$rendered" || { failed=1; continue; }

  # 2b. Single source with a path: Kustomize directory, or (root app) plain Applications.
  else
    path="$REPO_ROOT/$(yq '.spec.source.path' "$app")"
    if [[ -f "$path/kustomization.yaml" ]]; then
      kubectl kustomize "$path" > "$rendered" || { failed=1; continue; }
    else
      # Join the files as separate YAML documents.
      for f in "$path"/*.yaml; do echo "---"; cat "$f"; done > "$rendered"
    fi
  fi

  # 3. Validate what would be deployed.
  "${KUBECONFORM[@]}" "$rendered" || failed=1
done

if ((failed)); then
  echo "Validation FAILED." >&2
  exit 1
fi
echo "All GitOps manifests valid."
