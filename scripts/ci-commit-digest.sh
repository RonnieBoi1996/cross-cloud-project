#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# Write the newly released image digest into Git and push it to main (D3.1).
# Runs in the image workflow, inside a checkout of main made with the deploy
# key, which is the only actor allowed to bypass main's ruleset (D3.6).
#
# The file is a Kustomize *component* holding only the digest. The app's
# manifests (Stage 4) include it, so both clusters run exactly this digest,
# each from its own registry.
#
# Usage: scripts/ci-commit-digest.sh <sha256:digest> <tag> <source commit>
# -----------------------------------------------------------------------------
set -euo pipefail

digest="${1:?digest}"
tag="${2:?tag}"
source_commit="${3:?source commit}"
file="gitops/base/weatherapp/image/kustomization.yaml"

[[ "$digest" =~ ^sha256:[0-9a-f]{64}$ ]] || { echo "not a digest: $digest" >&2; exit 1; }

git config user.name "ccp-image-bot"
git config user.email "ccp-image-bot@users.noreply.github.com"

# Another commit may land on main while we work: rebase and retry a few times.
for attempt in 1 2 3; do
  git fetch --quiet origin main
  git reset --quiet --hard origin/main

  mkdir -p "$(dirname "$file")"
  cat > "$file" <<YAML
# Written by .github/workflows/image.yml. Do not edit by hand.
# Image tag: ${tag} (built from commit ${source_commit})
apiVersion: kustomize.config.k8s.io/v1alpha1
kind: Component
images:
  - name: weatherapp
    digest: ${digest}
YAML

  if git diff --quiet -- "$file" && git ls-files --error-unmatch "$file" >/dev/null 2>&1; then
    echo "Digest already in main; nothing to commit."
    exit 0
  fi

  git add "$file"
  git commit --quiet -m "weatherapp: release ${tag}" -m "Image digest ${digest}, built from ${source_commit}."
  if git push --quiet origin HEAD:main; then
    echo "Committed ${tag} (${digest}) to main."
    exit 0
  fi
  echo "Push rejected (attempt ${attempt}); retrying." >&2
done

echo "Could not push the digest commit after 3 attempts." >&2
exit 1
