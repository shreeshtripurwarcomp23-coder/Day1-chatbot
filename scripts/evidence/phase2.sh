#!/usr/bin/env bash
# Phase 2 evidence - run after `docker compose up -d --build`.
#
#   bash scripts/evidence/phase2.sh [container-name] | tee evidence/phase2.txt
#
# docker inspect is filtered with --format: the full inspect output contains the
# container's environment (including GROQ_API_KEY) and must never be shared.
set -uo pipefail
C=${1:-shopease}
run() { echo; echo "\$ $1"; eval "$1"; }   # prints a command, then runs it

echo "=== Phase 2 evidence - $(date -u +%FT%TZ) ==="

echo; echo "## docker ps shows healthy"
run "docker ps --filter name=^$C\$ --format 'table {{.Names}}\t{{.Image}}\t{{.Status}}\t{{.Ports}}'"

echo; echo "## docker exec shows a non-root user"
run "docker exec $C whoami"
run "docker exec $C id"

echo; echo "## docker inspect shows limits, restart policy, log rotation and read-only root"
run "docker inspect $C --format '{{json .HostConfig.ReadonlyRootfs}} ReadonlyRootfs
{{.HostConfig.Memory}} Memory(bytes)  {{.HostConfig.MemorySwap}} MemorySwap
{{.HostConfig.NanoCpus}} NanoCpus  {{.HostConfig.PidsLimit}} PidsLimit
{{json .HostConfig.RestartPolicy}} RestartPolicy
{{json .HostConfig.LogConfig}} LogConfig
{{json .HostConfig.Tmpfs}} Tmpfs
{{json .HostConfig.CapDrop}} CapDrop  {{json .HostConfig.SecurityOpt}} SecurityOpt
{{.Config.User}} User'"
run "docker inspect $C --format 'health={{.State.Health.Status}} check exit codes:{{range .State.Health.Log}} {{.ExitCode}}{{end}}'"

echo; echo "## Only /tmp is writable"
run "docker exec $C sh -c 'touch /app/x 2>&1; touch /tmp/ok && echo /tmp is writable && rm /tmp/ok'"

echo; echo "## Both variables arrive at run time (names only, values hidden)"
run "docker exec $C sh -c 'for v in GROQ_API_KEY GROQ_MODEL; do [ -n \"\$(printenv \$v)\" ] && echo \"\$v is set\"; done'"

echo; echo "## docker history shows no key"
img=$(docker inspect "$C" --format '{{.Config.Image}}')
run "docker history --no-trunc --format '{{.CreatedBy}}' $img | grep -Eic 'gsk_|GROQ_API_KEY=' || echo 'no key in image history'"
run "docker history --format 'table {{.Size}}\t{{.CreatedBy}}' $img | head -20"
run "docker image ls --format 'table {{.Repository}}\t{{.Tag}}\t{{.Size}}' | grep -E 'shopease|REPOSITORY'"
