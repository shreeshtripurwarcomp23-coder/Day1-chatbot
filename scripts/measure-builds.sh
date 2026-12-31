#!/usr/bin/env bash
# Phase 2 evidence: build both Dockerfiles from scratch and print a
# before/after table (image size, cold build time), then show that a code-only
# change reuses the cached dependency layer in the hardened Dockerfile.
#
#   bash scripts/measure-builds.sh            (run from the repository root)
set -euo pipefail
shopt -s inherit_errexit   # a failed build inside $(...) must stop the script

cd "$(dirname "$0")/.."

build() { # $1 = dockerfile, $2 = tag ; prints seconds
  local start end
  start=$(date +%s)
  docker build --no-cache --pull -q -f "$1" -t "$2" . >/dev/null
  end=$(date +%s)
  echo $((end - start))
}

size_mb() {
  docker image inspect "$1" --format '{{.Size}}' | awk '{printf "%.0f", $1/1000/1000}'
}

echo "Building Dockerfile.simple (no cache)..."
t_simple=$(build Dockerfile.simple shopease-assistant:simple)
echo "Building Dockerfile (hardened, no cache)..."
t_hard=$(build Dockerfile shopease-assistant:local)

echo
echo "| Image | Dockerfile | Size (MB) | Cold build time (s) |"
echo "|---|---|---|---|"
echo "| shopease-assistant:simple | Dockerfile.simple | $(size_mb shopease-assistant:simple) | ${t_simple} |"
echo "| shopease-assistant:local | Dockerfile | $(size_mb shopease-assistant:local) | ${t_hard} |"

echo
echo "Layer-cache test: change only app code and rebuild the hardened image..."
cp app.py /tmp/app.py.bak
trap 'cp /tmp/app.py.bak app.py' EXIT
echo "# cache test $(date +%s)" >> app.py
start=$(date +%s)
log=$(docker build --progress=plain -f Dockerfile -t shopease-assistant:cachetest . 2>&1)
echo "$log" | grep -E 'CACHED|pip install|COPY app.py' || true
echo "Rebuild after a code change took $(( $(date +%s) - start )) s"
# BuildKit prints "#8 [builder 4/4] RUN pip install ..." and later "#8 CACHED".
step=$(grep -oE '^#[0-9]+ \[builder [0-9]+/[0-9]+\] RUN pip install' <<<"$log" | head -1 | cut -d' ' -f1)
if [[ -n $step ]] && grep -qx "$step CACHED" <<<"$log"; then
  echo "OK: the dependency layer was reused (CACHED)"
else
  echo "WARNING: the dependency layer was rebuilt" >&2
fi
docker image rm -f shopease-assistant:cachetest >/dev/null
