#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# Smoke test for the weather app image in CI: load the OCI archive the build
# produced, start it with no backing services (no databases, no API key), and
# require GET /health to answer within 60 seconds.
#
# Usage: scripts/ci-smoke-test.sh <path to OCI archive>
# -----------------------------------------------------------------------------
set -euo pipefail

archive="${1:?usage: $0 <oci archive>}"

# skopeo (preinstalled on the runner, and used for the push too) copies the
# OCI archive into the local Docker daemon under a throwaway name.
image_id="ccp-smoke-test:local"
skopeo copy --quiet "oci-archive:${archive}" "docker-daemon:${image_id}"
echo "Loaded ${image_id}"

container="$(docker run --detach --publish 127.0.0.1:8000:8000 "$image_id")"
trap 'docker rm --force "$container" >/dev/null' EXIT

for i in $(seq 1 30); do
  if curl --fail --silent --show-error http://127.0.0.1:8000/health; then
    echo
    echo "/health answered after about $((i * 2)) s"
    exit 0
  fi
  sleep 2
done

echo "The app did not answer /health within 60 s. Container log:" >&2
docker logs "$container" >&2 || true
exit 1
