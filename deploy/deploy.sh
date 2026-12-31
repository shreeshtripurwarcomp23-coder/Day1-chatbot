#!/usr/bin/env bash
# deploy/deploy.sh - runs ON THE SERVER (as root, through Systems Manager).
#
#   deploy.sh <image>      deploy an image, e.g. ghcr.io/owner/day1-chatbot:<40-char-sha>
#   deploy.sh --rollback   go back to the previous good image
#   deploy.sh --status     show which image / commit is running
#   deploy.sh --check-llm  call Groq with the running container's key and model
#
# Deploy steps:
#   1. pull the new image and read GROQ_API_KEY / GROQ_MODEL from Parameter
#      Store (if either fails, nothing is touched)
#   2. stop the current container and keep it as "shopease-previous"
#   3. start the new container
#   4. verify ON THE SERVER: Docker health = healthy, /_stcore/health = ok,
#      the page loads, and the configured Groq model answers (VERIFY_LLM=true)
#   5. success -> delete the old container, remember the image as "last good"
#      failure -> delete the new container, start the old one again, exit 1
#      (exit 1 makes the SSM command and therefore the GitHub run fail)
#
# Secrets are never printed: no `set -x`, values only travel as environment
# variables into `docker run -e NAME` (no value on the command line).
set -euo pipefail
# SSM Run Command and cloud-init may start us without /snap/bin (aws-cli snap).
export PATH="${PATH:-/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin}:/snap/bin"

NAME=shopease
PREV=shopease-previous
PORT=8501
APP_DIR=/opt/shopease
STATE=$APP_DIR/state
CONF_FILE=/etc/shopease/shopease.conf
HEALTH_TIMEOUT=${HEALTH_TIMEOUT:-150}
VERIFY_LLM=${VERIFY_LLM:-true}

[[ $EUID -eq 0 ]] || { echo "Run as root." >&2; exit 1; }
# shellcheck disable=SC1090
[[ -f $CONF_FILE ]] && source "$CONF_FILE"
PARAM_PREFIX=${PARAM_PREFIX:-/shopease/prod}
mkdir -p "$STATE"; chmod 0700 "$STATE"

log() { echo "[deploy $(date -u +%T)] $*"; }

# One deployment at a time on this server (the pipeline also uses a
# concurrency group). Wait up to 10 minutes for a running deploy to finish.
exec 9>/run/lock/shopease-deploy.lock
if ! flock -w 600 9; then
  log "ERROR: another deployment is still running"; exit 2
fi

imds_region() {
  local token
  token=$(curl -fsS -X PUT http://169.254.169.254/latest/api/token \
            -H "X-aws-ec2-metadata-token-ttl-seconds: 60")
  curl -fsS -H "X-aws-ec2-metadata-token: $token" \
    http://169.254.169.254/latest/meta-data/placement/region
}
export AWS_REGION=${AWS_REGION:-$(imds_region)}

fetch_config() {
  # Values stay in this process's environment only.
  # Explicit checks (not only set -e): this also runs inside "restore_previous
  # || true", where Bash ignores set -e, and an empty key must never start.
  GROQ_API_KEY=$(aws ssm get-parameter --name "$PARAM_PREFIX/GROQ_API_KEY" \
                   --with-decryption --query Parameter.Value --output text) \
    || { log "ERROR: cannot read $PARAM_PREFIX/GROQ_API_KEY from Parameter Store"; return 1; }
  GROQ_MODEL=$(aws ssm get-parameter --name "$PARAM_PREFIX/GROQ_MODEL" \
                   --query Parameter.Value --output text) \
    || { log "ERROR: cannot read $PARAM_PREFIX/GROQ_MODEL from Parameter Store"; return 1; }
  [[ -n $GROQ_API_KEY && -n $GROQ_MODEL ]] \
    || { log "ERROR: GROQ_API_KEY or GROQ_MODEL is empty in Parameter Store"; return 1; }
  export GROQ_API_KEY GROQ_MODEL
  log "config loaded from Parameter Store (model: $GROQ_MODEL, key: ****)"
}

revision_of() { # commit SHA from the image tag (…:<sha>[@digest])
  local ref=${1%@*}
  echo "${ref##*:}"
}

run_container() { # $1 = image
  docker run -d --name "$NAME" \
    --init \
    --restart always \
    --memory 512m --memory-swap 512m --cpus 1.0 --pids-limit 200 \
    --log-driver json-file --log-opt max-size=10m --log-opt max-file=3 \
    --read-only --tmpfs /tmp:rw,noexec,nosuid,nodev,size=64m \
    --cap-drop ALL --security-opt no-new-privileges:true \
    -p "$PORT:8501" \
    -e GROQ_API_KEY -e GROQ_MODEL \
    --label "shopease.revision=$(revision_of "$1")" \
    --label "shopease.deployed-at=$(date -u +%FT%TZ)" \
    "$1" >/dev/null
}

wait_healthy() { # $1 = container ; waits for Docker's HEALTHCHECK
  local waited=0 status running
  while ((waited < HEALTH_TIMEOUT)); do
    running=$(docker inspect -f '{{.State.Running}}' "$1" 2>/dev/null || echo false)
    status=$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "$1" 2>/dev/null || echo missing)
    if [[ $status == healthy ]]; then
      log "$1 is healthy after ${waited}s"; return 0
    fi
    if [[ $status == unhealthy ]]; then
      log "$1 is unhealthy after ${waited}s"; return 1
    fi
    if [[ $running != true && $waited -gt 10 ]]; then
      log "$1 is not running (restarts: $(docker inspect -f '{{.RestartCount}}' "$1" 2>/dev/null || echo ?))"
      return 1
    fi
    sleep 5; waited=$((waited + 5))
  done
  log "$1 did not become healthy within ${HEALTH_TIMEOUT}s (status: $status)"
  return 1
}

check_llm() { # $1 = container ; asks Groq whether the configured model exists
  # models.list() and not models.retrieve(model): model IDs such as
  # "openai/gpt-oss-20b" contain a slash, which retrieve() puts unencoded into
  # the URL path (/models/openai/gpt-oss-20b) and Groq answers 404.
  docker exec "$1" python -c '
import os, sys
from groq import Groq
model = os.environ.get("GROQ_MODEL", "")
try:
    available = {m.id for m in Groq().models.list().data}
except Exception as e:
    print(f"LLM check FAILED (key or API): {type(e).__name__}", file=sys.stderr)
    sys.exit(1)
if model not in available:
    print(f"LLM check FAILED: model {model!r} is not available with this key", file=sys.stderr)
    sys.exit(1)
print(f"LLM check OK: model {model!r} is available with this key")
'
}

verify() { # $1 = container ; all checks run on the server itself
  wait_healthy "$1" || return 1
  if [[ $(curl -fsS --max-time 5 "http://127.0.0.1:$PORT/_stcore/health" || true) != ok ]]; then
    log "health endpoint did not return ok"; return 1
  fi
  curl -fsS --max-time 5 -o /dev/null "http://127.0.0.1:$PORT/" || { log "page did not load"; return 1; }
  log "HTTP checks passed (/_stcore/health = ok, / = 200)"
  if [[ $VERIFY_LLM == true ]]; then
    check_llm "$1" || return 1
  fi
}

record() { echo "$(date -u +%FT%TZ) $1 $2" >> "$STATE/history.log"; }

prune_images() {
  # Remove every ShopEase image that no container uses (the running one stays).
  # Images are pulled by digest and have no local tag, so they are selected by
  # the label set in the Dockerfile. Without this, each release would leave
  # ~800 MB behind until the disk is full. A later --rollback pulls again.
  docker image prune -af --filter "label=org.opencontainers.image.title=shopease-assistant" >/dev/null 2>&1 || true
  log "disk: $(df -h / | awk 'NR==2{print $4" free of "$2}')"
}

restore_previous() {
  if docker inspect "$PREV" >/dev/null 2>&1; then
    log "ROLLBACK: restarting the previous container"
    docker rename "$PREV" "$NAME"
    docker update --restart always "$NAME" >/dev/null
    docker start "$NAME" >/dev/null
  elif [[ -s $STATE/current_image ]]; then
    local last_good
    last_good=$(cat "$STATE/current_image")
    log "ROLLBACK: recreating the last good image $last_good"
    fetch_config || return 1
    run_container "$last_good" || { log "ROLLBACK FAILED: could not start $last_good"; return 1; }
  else
    log "ROLLBACK: no previous version exists (first deployment)"; return 1
  fi
  if wait_healthy "$NAME"; then
    log "ROLLBACK complete: running $(docker inspect -f '{{.Config.Image}}' "$NAME")"
  else
    log "ROLLBACK FAILED: the previous version is not healthy either"; return 1
  fi
}

deploy() { # $1 = image
  local image=$1 current=""
  log "deploying $image (commit $(revision_of "$image"))"

  # 1. Pull and read the configuration BEFORE touching the running container:
  #    a registry outage or a Parameter Store/IAM error stops the deploy here,
  #    with the old version still serving.
  docker pull -q "$image" >/dev/null
  fetch_config

  # 2. Keep the running container as the rollback target.
  docker rm -f "$PREV" >/dev/null 2>&1 || true
  if docker inspect "$NAME" >/dev/null 2>&1; then
    current=$(docker inspect -f '{{.Config.Image}}' "$NAME")
    log "current version: $current"
    # must not come back on its own while the new version is tested
    if ! { docker update --restart no "$NAME" >/dev/null &&
           docker stop -t 20 "$NAME" >/dev/null &&
           docker rename "$NAME" "$PREV"; }; then
      log "ERROR: could not set the running container aside - keeping it live"
      docker update --restart always "$NAME" >/dev/null 2>&1 || true
      docker start "$NAME" >/dev/null 2>&1 || true
      return 1
    fi
  fi

  # 3. Start the new version.
  if run_container "$image" && verify "$NAME"; then
    docker rm -f "$PREV" >/dev/null 2>&1 || true
    if [[ -n $current && $current != "$image" ]]; then
      echo "$current" > "$STATE/previous_image"
    fi
    echo "$image" > "$STATE/current_image"
    record "$image" SUCCESS
    prune_images
    log "SUCCESS: $image is live"
    status
    return 0
  fi

  # 4. Verification failed: collect evidence, remove the new container, roll back.
  log "FAILED: new version did not pass verification - last log lines:"
  # (Streamlit's "External URL" line holds the server's public IP: not copied
  # into the pipeline log, which is public for a public repository.)
  docker logs --tail 30 "$NAME" 2>&1 | grep -v 'External URL' | sed 's/^/    | /' || true
  docker rm -f "$NAME" >/dev/null 2>&1 || true
  record "$image" FAILED_ROLLED_BACK
  restore_previous || true
  status || true
  return 1
}

status() {
  if ! docker inspect "$NAME" >/dev/null 2>&1; then
    echo "No $NAME container on this server."; return 1
  fi
  docker inspect "$NAME" --format \
'container : {{.Name}}
image     : {{.Config.Image}}
commit    : {{index .Config.Labels "org.opencontainers.image.revision"}}
deployed  : {{index .Config.Labels "shopease.deployed-at"}}
state     : {{.State.Status}} / health={{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}} / restarts={{.RestartCount}}
started   : {{.State.StartedAt}}'
}

case ${1:-} in
  --status)    status ;;
  --check-llm) check_llm "$NAME" ;;
  --rollback)
    prev=$(cat "$STATE/previous_image" 2>/dev/null || true)
    [[ -n $prev ]] || { log "no previous image recorded"; exit 1; }
    log "manual rollback to $prev"
    deploy "$prev" ;;
  ghcr.io/*)   deploy "$1" ;;
  *) echo "usage: $0 <ghcr.io/owner/repo:sha> | --rollback | --status | --check-llm" >&2; exit 64 ;;
esac
