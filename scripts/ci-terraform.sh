#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# Terraform steps for GitHub Actions (D2.9). Used by .github/workflows/terraform.yml.
#
#   scripts/ci-terraform.sh plan  <layer>   e.g. aws/20-cluster
#   scripts/ci-terraform.sh apply <layer>
#
# The repo is PUBLIC, so its Actions logs are public too. This script never
# prints raw Terraform output. Logs and the job summary show only:
#   - which resources change, and how ("create aws_iam_role.eso")
#   - a one-line result, or the "Error:" lines if something fails
# Account ID, project number and IPs are also masked (add-mask) in case they
# appear in an error message.
#
# gcp/20-cluster and gcp/30-platform also need AWS credentials (the read-only
# plan role): before planning them, the script reads the AWS NAT IP from
# aws/10-network's output and passes it in as TF_VAR_aws_nat_cidrs (D2.10a:
# GKE API allow list; D5.4: east-west gateway firewall). Only needed for plan;
# the saved plan already contains the value.
#
# plan:  read-only. Runs with -lock=false, because the plan identity can't
#        write anything, not even a state lock. If there are changes and
#        TF_PLAN_PASSPHRASE is set, saves the plan encrypted as tfplan.gpg.
# apply: decrypts tfplan.gpg and applies exactly that plan. Terraform refuses
#        if the state changed after the plan was made ("stale plan").
# -----------------------------------------------------------------------------
set -euo pipefail

MODE="${1:?usage: $0 <plan|apply> <layer>}"
LAYER="${2:?usage: $0 <plan|apply> <layer>}"
DIR="terraform/$LAYER"
[[ -d "$DIR" ]] || { echo "No such layer: $DIR" >&2; exit 1; }

summary() { echo "$*" >> "${GITHUB_STEP_SUMMARY:-/dev/null}"; }
output()  { echo "$1=$2" >> "${GITHUB_OUTPUT:-/dev/null}"; }

# --- Mask identifying values, in case an error message prints them. ---
mask_sensitive() {
  local value
  if [[ "$LAYER" == aws/* || "$LAYER" == gcp/20-cluster || "$LAYER" == gcp/30-platform ]]; then
    value="$(aws sts get-caller-identity --query Account --output text)"
    echo "::add-mask::$value"
  fi
  if [[ "$LAYER" == gcp/* ]]; then
    value="$(gcloud projects describe ccp-roncohen --format='value(projectNumber)')"
    echo "::add-mask::$value"
  fi
  # Every IPv4 address in the tfvars secrets (admin IP, AWS NAT IP).
  local ip
  for ip in $(printf '%s %s' "${TF_VAR_api_allowed_cidrs:-}" "${TF_VAR_authorized_networks:-}" |
    grep -oE '[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+' | sort -u); do
    echo "::add-mask::$ip"
  done
}

# Print only the "Error:" blocks of a log (first lines of each), never the full output.
show_errors() {
  grep -A4 -E '^(│ )?Error' "$1" || tail -n 5 "$1"
}

run_quiet() { # run_quiet <logfile> <command...>
  local log="$1"; shift
  if ! "$@" > "$log" 2>&1; then
    show_errors "$log"
    return 1
  fi
}

# --- gcp/20 and gcp/30: read the AWS NAT IP(s) from aws/10-network (D2.10a). ---
# The value is masked before it's used, and only reaches Terraform through an
# environment variable. Fails if aws/10-network has no NAT yet: in the waves,
# that layer is always applied before this one is planned.
load_aws_nat_cidrs() {
  local nat_dir=terraform/aws/10-network ips ip
  run_quiet /tmp/nat-init.log terraform -chdir="$nat_dir" init -input=false -no-color
  if ! ips="$(terraform -chdir="$nat_dir" output -json nat_public_ips 2>/dev/null | jq -r '.[]?')" ||
    [[ -z "$ips" ]]; then
    echo "aws/10-network has no NAT IP yet; apply it before planning $LAYER." >&2
    summary "### ❌ \`$LAYER\`: the AWS NAT IP isn't available (apply aws/10-network first)"
    return 1
  fi
  for ip in $ips; do echo "::add-mask::$ip"; done
  TF_VAR_aws_nat_cidrs="$(jq -Rnc '[inputs | . + "/32"]' <<<"$ips")"
  export TF_VAR_aws_nat_cidrs
  echo "AWS NAT IP(s) read from aws/10-network: $(grep -c . <<<"$ips")"
}

mask_sensitive
if [[ "$MODE" == plan && ( "$LAYER" == gcp/20-cluster || "$LAYER" == gcp/30-platform ) ]]; then
  load_aws_nat_cidrs
fi
cd "$DIR"
run_quiet /tmp/init.log terraform init -input=false -no-color

case "$MODE" in
  plan)
    set +e
    terraform plan -input=false -no-color -lock=false -detailed-exitcode -out=tfplan > /tmp/plan.log 2>&1
    rc=$?
    set -e
    if ((rc == 1)); then
      summary "### ❌ \`$LAYER\`: plan failed"
      show_errors /tmp/plan.log
      exit 1
    fi

    # The list of resource changes (addresses and actions only, never values).
    changes="$(terraform show -json tfplan | jq -r '
      .resource_changes[]?
      | select(.change.actions != ["no-op"] and .change.actions != ["read"])
      | "\(.change.actions | join("+"))\t\(.address)"')"
    counts="$(grep -c . <<<"$changes" || true)"

    if ((rc == 0)); then
      echo "$LAYER: no changes"
      summary "### ✅ \`$LAYER\`: no changes"
      output changes false
      exit 0
    fi

    echo "$LAYER: $counts resource change(s)"
    echo "$changes"
    summary "### 📝 \`$LAYER\`: $counts resource change(s)"
    summary '```'
    summary "$changes"
    summary '```'
    if cut -f1 <<<"$changes" | grep -q delete; then # action column only
      summary "> ⚠️ This plan **deletes or replaces** resources. Check the lines above before approving."
    fi
    output changes true

    # On main, keep the exact plan for the apply job, encrypted
    # (the plan file contains real values).
    if [[ -n "${TF_PLAN_PASSPHRASE:-}" ]]; then
      gpg --batch --yes --quiet --pinentry-mode loopback --passphrase-fd 0 \
        --symmetric --cipher-algo AES256 --output tfplan.gpg tfplan <<<"$TF_PLAN_PASSPHRASE"
      rm -f tfplan
    fi
    ;;

  apply)
    [[ -f tfplan.gpg ]] || { echo "No saved plan for $LAYER" >&2; exit 1; }
    gpg --batch --yes --quiet --pinentry-mode loopback --passphrase-fd 0 \
      --decrypt --output tfplan tfplan.gpg <<<"${TF_PLAN_PASSPHRASE:?TF_PLAN_PASSPHRASE not set}"
    if run_quiet /tmp/apply.log terraform apply -input=false -no-color tfplan; then
      result="$(grep -E '^Apply complete' /tmp/apply.log)"
      echo "$LAYER: $result"
      summary "### ✅ \`$LAYER\`: $result"
    else
      summary "### ❌ \`$LAYER\`: apply failed (see the job log)"
      exit 1
    fi
    rm -f tfplan
    ;;

  *)
    echo "Unknown mode: $MODE" >&2
    exit 1
    ;;
esac
