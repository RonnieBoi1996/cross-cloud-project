#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# Check that every ccp-* secret has the SAME value in both clouds (D2.7).
#
# Runs daily in GitHub Actions (.github/workflows/secrets-drift-check.yml),
# and also works locally with your own logins.
#
# It never prints a value. It compares SHA-256 hashes of the values and
# prints one line per secret:
#   OK       same value in both clouds
#   DIFFERS  values differ
#   MISSING  the secret exists in only one cloud
# Exits with code 1 if any secret isn't OK, so the CI job fails and GitHub
# emails you.
# -----------------------------------------------------------------------------
set -euo pipefail

AWS_REGION="eu-west-1"
GCP_PROJECT="ccp-roncohen"
PREFIX="ccp-"

# Hash of a value, read from stdin. The value itself is never stored in a variable.
hash() { sha256sum | cut -d' ' -f1; }

# Names of ccp-* secrets in each cloud (names only, no values).
aws_names="$(aws secretsmanager list-secrets --region "$AWS_REGION" \
  --filters Key=name,Values="$PREFIX" --query 'SecretList[].Name' --output text | tr '\t' '\n' | grep "^$PREFIX" || true)"
gcp_names="$(gcloud secrets list --project "$GCP_PROJECT" \
  --filter="name ~ /secrets/$PREFIX" --format='value(name.basename())' || true)"

all_names="$(printf '%s\n%s\n' "$aws_names" "$gcp_names" | grep -v '^$' | sort -u || true)"
if [[ -z "$all_names" ]]; then
  echo "No $PREFIX* secrets found in either cloud."
  exit 0
fi

problems=0
while read -r name; do
  in_aws=false; in_gcp=false
  grep -qx "$name" <<<"$aws_names" && in_aws=true
  grep -qx "$name" <<<"$gcp_names" && in_gcp=true

  if ! $in_aws || ! $in_gcp; then
    echo "MISSING  $name  (aws: $in_aws, gcp: $in_gcp)"
    problems=$((problems + 1))
    continue
  fi

  # The AWS CLI's text output adds one newline at the end, and gcloud prints
  # the value exactly. Strip that one newline (perl: chomp on the last line)
  # so identical values give identical hashes.
  aws_hash="$(aws secretsmanager get-secret-value --region "$AWS_REGION" --secret-id "$name" \
    --query SecretString --output text | perl -pe 'chomp if eof' | hash)"
  gcp_hash="$(gcloud secrets versions access latest --secret "$name" --project "$GCP_PROJECT" | hash)"

  if [[ "$aws_hash" == "$gcp_hash" ]]; then
    echo "OK       $name"
  else
    echo "DIFFERS  $name"
    problems=$((problems + 1))
  fi
done <<<"$all_names"

if ((problems > 0)); then
  echo "$problems secret(s) out of sync. Fix with: scripts/secret-put.sh <name>"
  exit 1
fi
echo "All secrets in sync."
