#!/usr/bin/env bash
# Phase 2 question: "Does Docker restart a container just because it is unhealthy?"
#
# Starts the image with a health check that always fails and restart policy
# "always", waits until Docker marks it unhealthy, and shows RestartCount.
# Expected result: status "unhealthy", RestartCount 0, the same StartedAt.
# The restart policy reacts only when the main process EXITS; health status is
# information (used by deploy.sh, Swarm, orchestrators), not a restart trigger.
#
#   bash scripts/test-unhealthy-restart.sh [image]
set -euo pipefail
IMAGE=${1:-shopease-assistant:local}
NAME=unhealthy-test

docker rm -f "$NAME" >/dev/null 2>&1 || true
docker run -d --name "$NAME" --restart always \
  -e GROQ_API_KEY=not-a-real-key -e GROQ_MODEL=openai/gpt-oss-20b \
  --health-cmd 'exit 1' --health-interval 5s --health-retries 2 --health-start-period 0s \
  "$IMAGE" >/dev/null

started=$(docker inspect -f '{{.State.StartedAt}}' "$NAME")
for _ in $(seq 1 12); do
  sleep 5
  docker inspect -f 'health={{.State.Health.Status}} running={{.State.Running}} restarts={{.RestartCount}}' "$NAME"
done
echo "StartedAt before: $started"
echo "StartedAt now   : $(docker inspect -f '{{.State.StartedAt}}' "$NAME")"
docker ps --filter "name=$NAME" --format 'table {{.Names}}\t{{.Status}}'
docker rm -f "$NAME" >/dev/null
