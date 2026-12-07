#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# Write ONE secret value to BOTH clouds, so they always hold the same value.
#
#   scripts/secret-put.sh ccp-weather-api-key
#
# The value is typed at a hidden prompt (or piped in). It never appears on
# screen, in shell history or in process arguments.
#
#   AWS Secrets Manager (eu-west-1): secret "ccp-<name>"; creates it, or adds a new version
#   GCP Secret Manager (ccp-roncohen): secret "ccp-<name>"; creates it, or adds a new version
#
# Uses your own logins (AWS_PROFILE and gcloud). It needs write access,
# which the read-only CI and ESO identities don't have.
# -----------------------------------------------------------------------------
set -euo pipefail

NAME="${1:-}"
AWS_REGION="eu-west-1"
GCP_PROJECT="ccp-roncohen"

if [[ ! "$NAME" =~ ^ccp-[a-z0-9-]+$ ]]; then
  echo "usage: $0 ccp-<name>   (lowercase letters, digits and hyphens; must start with ccp-)" >&2
  exit 1
fi

# --- Safety: show where the secret will be written. ---
echo "AWS account: $(aws sts get-caller-identity --query Account --output text)  region: $AWS_REGION"
echo "GCP project: $GCP_PROJECT  (as $(gcloud config get account 2>/dev/null))"

# --- Read the value without echoing it. ---
if [[ -t 0 ]]; then
  read -r -s -p "Value for $NAME (hidden): " VALUE; echo
else
  VALUE="$(cat)"
fi
[[ -n "$VALUE" ]] || { echo "Empty value, aborting." >&2; exit 1; }

# Write the value to a private temp file in memory (/dev/shm), so it never
# shows up in process arguments (visible to other users through `ps`).
# The file is deleted when the script ends, even on error.
TMP="$(mktemp -p /dev/shm ccp-secret.XXXXXX)"
chmod 600 "$TMP"
trap 'rm -f "$TMP"' EXIT
printf '%s' "$VALUE" > "$TMP"
unset VALUE

# --- AWS ---
if aws secretsmanager describe-secret --region "$AWS_REGION" --secret-id "$NAME" >/dev/null 2>&1; then
  aws secretsmanager put-secret-value --region "$AWS_REGION" --secret-id "$NAME" \
    --secret-string "file://$TMP" --query VersionId --output text >/dev/null
  echo "AWS: new version of $NAME"
else
  aws secretsmanager create-secret --region "$AWS_REGION" --name "$NAME" \
    --secret-string "file://$TMP" \
    --tags Key=project,Value=cross-cloud-project Key=managed-by,Value=secret-put \
    --query ARN --output text >/dev/null
  echo "AWS: created $NAME"
fi

# --- GCP ---
if ! gcloud secrets describe "$NAME" --project "$GCP_PROJECT" >/dev/null 2>&1; then
  gcloud secrets create "$NAME" --project "$GCP_PROJECT" \
    --replication-policy=user-managed --locations=europe-west1 \
    --labels=project=cross-cloud-project,managed-by=secret-put --quiet
  echo "GCP: created $NAME"
fi
gcloud secrets versions add "$NAME" --project "$GCP_PROJECT" --data-file="$TMP" --quiet >/dev/null
echo "GCP: new version of $NAME"

echo "Done. Both clouds now hold the same value for $NAME."
