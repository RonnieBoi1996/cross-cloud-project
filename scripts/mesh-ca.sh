#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# The Istio mesh's certificate authority (D5.1). Run on YOUR machine.
#
#   scripts/mesh-ca.sh root                 # once: root key + certificate
#   scripts/mesh-ca.sh intermediate aws     # one intermediate CA per cluster,
#   scripts/mesh-ca.sh intermediate gcp     #   again every year (they last 1 year)
#
# How it fits together:
#   root CA (10 years)       key stays HERE, encrypted with your passphrase.
#     ├─ intermediate aws    (1 year) → secret ccp-mesh-ca-aws → EKS (cert-manager CA issuer)
#     └─ intermediate gcp    (1 year) → secret ccp-mesh-ca-gcp → GKE (cert-manager CA issuer)
#   root certificate (public)         → secret ccp-mesh-root-cert → both clusters (trust anchor)
#
# The files live in $CA_DIR (default ~/.ccp-mesh-ca), never in the repo.
# After "root", save root-key.pem AND its passphrase in your password manager.
# Intermediate keys are made in memory (/dev/shm), uploaded and deleted: only
# the secrets managers keep them. Uploads go through scripts/secret-put.sh,
# so both clouds hold the same value (the drift check compares them).
# -----------------------------------------------------------------------------
set -euo pipefail

CA_DIR="${CA_DIR:-$HOME/.ccp-mesh-ca}"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
ROOT_KEY="$CA_DIR/root-key.pem"
ROOT_CERT="$CA_DIR/root-cert.pem"
ORG="cross-cloud-project"

usage() {
  echo "usage: $0 root | intermediate <aws|gcp>" >&2
  exit 1
}

# Refuse a CA folder inside the repo (the repo is public), before creating it.
CA_DIR="$(realpath -m "$CA_DIR")"
case "$CA_DIR/" in
  "$REPO_DIR"/*) echo "CA_DIR must be outside the repo ($REPO_DIR)." >&2; exit 1 ;;
esac
mkdir -p "$CA_DIR"
chmod 700 "$CA_DIR"

# Temporary folder in memory for intermediate keys; removed when the script
# ends, even on error.
TMP_DIR=""
cleanup() { if [[ -n "$TMP_DIR" ]]; then rm -rf "$TMP_DIR"; fi; }
trap cleanup EXIT

make_root() {
  if [[ -e "$ROOT_KEY" ]]; then
    echo "$ROOT_KEY already exists; refusing to replace the root CA." >&2
    echo "(A new root means new intermediates for BOTH clusters.)" >&2
    exit 1
  fi
  echo "Creating the root key. Choose a strong passphrase; you'll need it once a year."
  # ECDSA P-256 key, encrypted with AES-256 (openssl prompts for the passphrase).
  openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 \
    -aes-256-cbc -out "$ROOT_KEY"
  chmod 600 "$ROOT_KEY"
  # Self-signed root certificate, valid 10 years. It may only sign CAs and CRLs.
  openssl req -x509 -new -key "$ROOT_KEY" -sha256 -days 3650 \
    -subj "/O=$ORG/CN=ccp mesh root CA" \
    -addext "basicConstraints=critical,CA:TRUE" \
    -addext "keyUsage=critical,keyCertSign,cRLSign" \
    -addext "subjectKeyIdentifier=hash" \
    -out "$ROOT_CERT"
  echo "Root CA created in $CA_DIR:"
  openssl x509 -in "$ROOT_CERT" -noout -subject -enddate
  # The root certificate is public; both clusters need it as the trust anchor.
  "$SCRIPT_DIR/secret-put.sh" ccp-mesh-root-cert <"$ROOT_CERT"
  echo
  echo "NOW: save $ROOT_KEY and its passphrase in your password manager."
}

make_intermediate() {
  local cloud="$1" tmp serial
  [[ -f "$ROOT_KEY" && -f "$ROOT_CERT" ]] || { echo "No root CA in $CA_DIR; run '$0 root' first." >&2; exit 1; }

  # Work in memory (/dev/shm); cleanup() deletes it when the script ends.
  TMP_DIR="$(mktemp -d -p /dev/shm ccp-mesh-ca.XXXXXX)"
  chmod 700 "$TMP_DIR"
  tmp="$TMP_DIR"

  # Extensions for an intermediate CA: may sign workload certificates,
  # but not further CAs (pathlen:0).
  cat >"$tmp/ext.cnf" <<'EXT'
basicConstraints=critical,CA:TRUE,pathlen:0
keyUsage=critical,keyCertSign,cRLSign,digitalSignature
subjectKeyIdentifier=hash
authorityKeyIdentifier=keyid:always
EXT

  openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -out "$tmp/key.pem"
  openssl req -new -key "$tmp/key.pem" \
    -subj "/O=$ORG/CN=ccp mesh intermediate CA ccp-$cloud" -out "$tmp/csr.pem"
  serial="0x$(openssl rand -hex 16)"
  echo "Signing the ccp-$cloud intermediate (1 year). Enter the ROOT key passphrase:"
  openssl x509 -req -in "$tmp/csr.pem" -CA "$ROOT_CERT" -CAkey "$ROOT_KEY" \
    -set_serial "$serial" -days 365 -sha256 -extfile "$tmp/ext.cnf" -out "$tmp/cert.pem"

  openssl verify -CAfile "$ROOT_CERT" "$tmp/cert.pem" >/dev/null
  openssl x509 -in "$tmp/cert.pem" -noout -subject -enddate

  # The format cert-manager's CA issuer expects: tls.crt = intermediate + root
  # (the full chain), tls.key = intermediate key, ca.crt = root.
  cat "$tmp/cert.pem" "$ROOT_CERT" >"$tmp/chain.pem"
  jq -n --rawfile crt "$tmp/chain.pem" --rawfile key "$tmp/key.pem" --rawfile ca "$ROOT_CERT" \
    '{"tls.crt": $crt, "tls.key": $key, "ca.crt": $ca}' |
    "$SCRIPT_DIR/secret-put.sh" "ccp-mesh-ca-$cloud"
}

case "${1:-}" in
  root) make_root ;;
  intermediate)
    [[ "${2:-}" == aws || "${2:-}" == gcp ]] || usage
    make_intermediate "$2"
    ;;
  *) usage ;;
esac
