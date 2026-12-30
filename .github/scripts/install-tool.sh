#!/usr/bin/env bash
# Install a security scanner from its official GitHub release, pinned to an
# exact version AND verified against a SHA-256 checksum recorded in this repo.
#
#   .github/scripts/install-tool.sh trivy|gitleaks|hadolint
#
# Why not the vendors' GitHub Actions? In March 2026 the tags of
# aquasecurity/trivy-action and aquasecurity/setup-trivy were force-pushed to
# credential-stealing code (GHSA-69fq-xp46-6x23). A pinned version plus a
# checksum means a moved tag or a replaced download fails this step instead of
# running inside our pipeline. Versions/checksums change only through a PR.
set -euo pipefail

TRIVY_VERSION=0.77.0
TRIVY_SHA256=c9504e6ff8184b91e8e7266c84ad8538f76347f1e5488e07cb083855883cd9a6
GITLEAKS_VERSION=8.30.1
GITLEAKS_SHA256=551f6fc83ea457d62a0d98237cbad105af8d557003051f41f3e7ca7b3f2470eb
HADOLINT_VERSION=2.14.0
HADOLINT_SHA256=6bf226944684f56c84dd014e8b979d27425c0148f61b3bd99bcc6f39e9dc5a47

dest=${RUNNER_TEMP:-/tmp}/bin
mkdir -p "$dest"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

fetch() { # url sha256 file
  curl -fsSL --retry 3 -o "$tmp/$3" "$1"
  echo "$2  $tmp/$3" | sha256sum --check --strict -
}

case ${1:?tool name} in
  trivy)
    fetch "https://github.com/aquasecurity/trivy/releases/download/v${TRIVY_VERSION}/trivy_${TRIVY_VERSION}_Linux-64bit.tar.gz" \
          "$TRIVY_SHA256" trivy.tgz
    tar -xzf "$tmp/trivy.tgz" -C "$dest" trivy ;;
  gitleaks)
    fetch "https://github.com/gitleaks/gitleaks/releases/download/v${GITLEAKS_VERSION}/gitleaks_${GITLEAKS_VERSION}_linux_x64.tar.gz" \
          "$GITLEAKS_SHA256" gitleaks.tgz
    tar -xzf "$tmp/gitleaks.tgz" -C "$dest" gitleaks ;;
  hadolint)
    fetch "https://github.com/hadolint/hadolint/releases/download/v${HADOLINT_VERSION}/hadolint-linux-x86_64" \
          "$HADOLINT_SHA256" hadolint
    install -m 0755 "$tmp/hadolint" "$dest/hadolint" ;;
  *) echo "unknown tool: $1" >&2; exit 64 ;;
esac

chmod 0755 "$dest"/*
[[ -n ${GITHUB_PATH:-} ]] && echo "$dest" >> "$GITHUB_PATH"
"$dest/$1" --version 2>/dev/null | head -1 || "$dest/$1" version | head -1
