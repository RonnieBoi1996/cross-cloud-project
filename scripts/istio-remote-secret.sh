#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# The one-way Istio remote secret (D5.3): lets the AWS istiod READ the GKE API.
#
#   scripts/istio-remote-secret.sh
#
# Run it after every rebuild, once Argo CD has synced istio-config on GKE (it
# creates the token). A new GKE cluster has a new CA and new tokens, so this
# is also the rotation. What it does:
#   1. Reads the token of istio-reader-service-account (Istio's standard
#      read-only reader role, which includes reading Secrets) and the
#      cluster CA from GKE.
#   2. Builds a kubeconfig for the GKE API endpoint from your ccp-gcp context.
#   3. Stores it as ccp-istio-remote-gcp with scripts/secret-put.sh (both
#      clouds, so the drift check stays green).
#   4. Asks External Secrets on EKS to fetch it now, instead of within 15 min.
# Nothing secret is printed or passed as a command argument.
# -----------------------------------------------------------------------------
set -euo pipefail

GCP_CTX=ccp-gcp
AWS_CTX=ccp-aws
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

TMP_DIR="$(mktemp -d -p /dev/shm ccp-remote.XXXXXX)"
chmod 700 "$TMP_DIR"
trap 'rm -rf "$TMP_DIR"' EXIT

# --- 1. Token and CA from the GKE token Secret (wait for Kubernetes to fill it). ---
for _ in $(seq 1 30); do
  if kubectl --context "$GCP_CTX" -n istio-system get secret istio-reader-token \
    -o jsonpath='{.data.token}' 2>/dev/null | base64 -d >"$TMP_DIR/token" &&
    [[ -s "$TMP_DIR/token" ]]; then
    break
  fi
  sleep 5
done
[[ -s "$TMP_DIR/token" ]] || {
  echo "istio-system/istio-reader-token on $GCP_CTX has no token yet. Is istio-config synced?" >&2
  exit 1
}
kubectl --context "$GCP_CTX" -n istio-system get secret istio-reader-token \
  -o jsonpath='{.data.ca\.crt}' >"$TMP_DIR/ca.b64"

# --- 2. The API endpoint, from your own kubeconfig's ccp-gcp context. ---
cluster="$(kubectl config view -o jsonpath="{.contexts[?(@.name==\"$GCP_CTX\")].context.cluster}")"
server="$(kubectl config view -o jsonpath="{.clusters[?(@.name==\"$cluster\")].cluster.server}")"
[[ "$server" == https://* ]] || { echo "No API server found for context $GCP_CTX." >&2; exit 1; }

# printf is a shell builtin: the token never appears in a process's arguments.
token="$(cat "$TMP_DIR/token")"
ca_b64="$(cat "$TMP_DIR/ca.b64")"
printf '%s\n' \
  "apiVersion: v1" \
  "kind: Config" \
  "clusters:" \
  "  - name: ccp-gcp" \
  "    cluster:" \
  "      server: $server" \
  "      certificate-authority-data: $ca_b64" \
  "users:" \
  "  - name: ccp-gcp" \
  "    user:" \
  "      token: $token" \
  "contexts:" \
  "  - name: ccp-gcp" \
  "    context: {cluster: ccp-gcp, user: ccp-gcp}" \
  "current-context: ccp-gcp" >"$TMP_DIR/kubeconfig"
unset token ca_b64 server

# Check it works and is read-only before storing it.
kc=(kubectl --kubeconfig "$TMP_DIR/kubeconfig")
"${kc[@]}" get services -A >/dev/null
# Read-only: it must not be able to change anything.
for check in "create pods" "delete services" "update secrets" "create clusterrolebindings"; do
  # shellcheck disable=SC2086 # split "verb resource" on purpose
  [[ "$("${kc[@]}" auth can-i $check -A 2>/dev/null || true)" == no ]] ||
    { echo "The reader token can $check; refusing to store it." >&2; exit 1; }
done
echo "Checked: the token can read services, and cannot create, update or delete anything tested."

# --- 3. Store it (both clouds). ---
"$SCRIPT_DIR/secret-put.sh" ccp-istio-remote-gcp <"$TMP_DIR/kubeconfig"

# --- 4. Have External Secrets on EKS pick it up now. ---
kubectl --context "$AWS_CTX" -n istio-system annotate externalsecret istio-remote-secret-ccp-gcp \
  force-sync="$(date +%s)" --overwrite >/dev/null &&
  echo "Asked External Secrets on $AWS_CTX to refresh istio-remote-secret-ccp-gcp."
