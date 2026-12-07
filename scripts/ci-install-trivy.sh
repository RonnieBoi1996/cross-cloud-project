#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# Install a pinned Trivy release in CI, after checking its SHA-256 checksum
# against the checksums file published with the same release.
#
# We download the official binary instead of using a third-party GitHub
# Action, so one fewer outside component runs with access to the job.
#
# Usage: scripts/ci-install-trivy.sh <version without v, e.g. 0.77.0>
# -----------------------------------------------------------------------------
set -euo pipefail

version="${1:?usage: $0 <version>}"
base="https://github.com/aquasecurity/trivy/releases/download/v${version}"
archive="trivy_${version}_Linux-64bit.tar.gz"
workdir="$(mktemp -d)"

curl -fsSL -o "$workdir/$archive" "$base/$archive"
curl -fsSL -o "$workdir/checksums.txt" "$base/trivy_${version}_checksums.txt"

# Keep only the line for our archive, then let sha256sum check it.
(cd "$workdir" && grep " ${archive}\$" checksums.txt | sha256sum --check --strict -)

tar -xzf "$workdir/$archive" -C "$workdir" trivy
sudo install -m 0755 "$workdir/trivy" /usr/local/bin/trivy
rm -rf "$workdir"
trivy --version
