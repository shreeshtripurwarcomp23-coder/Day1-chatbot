#!/usr/bin/env bash
# deploy/bootstrap.sh - prepare a fresh Ubuntu 24.04 EC2 instance for the
# ShopEase Assistant. Safe to run any number of times (idempotent): every step
# first checks the current state and changes only what is missing or different.
#
# Runs automatically from EC2 user data (infra/10-network-server.yaml).
# Run again by hand through Session Manager:
#   sudo PARAM_PREFIX=/shopease/prod GITHUB_REPOSITORY=owner/Day1-chatbot bash bootstrap.sh
#
# Optional: INITIAL_IMAGE=ghcr.io/owner/day1-chatbot:<sha> also deploys that image.
#
# It never reads or prints the Groq key; deploy.sh fetches it at deploy time.
set -euo pipefail
# SSM Run Command and cloud-init may start us without /snap/bin (aws-cli snap).
export PATH="${PATH:-/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin}:/snap/bin"

LOG=/var/log/shopease-bootstrap.log
exec > >(tee -a "$LOG") 2>&1
echo "=== bootstrap start $(date -u +%FT%TZ) ==="

[[ $EUID -eq 0 ]] || { echo "Run as root (sudo)." >&2; exit 1; }

CONF_DIR=/etc/shopease
CONF_FILE=$CONF_DIR/shopease.conf
APP_DIR=/opt/shopease

# Values given now (environment) win; values from an earlier run fill the gaps.
env_param_prefix=${PARAM_PREFIX:-}
env_repository=${GITHUB_REPOSITORY:-}
env_image_repo=${IMAGE_REPO:-}
env_region=${AWS_REGION:-}
if [[ -f $CONF_FILE ]]; then
  # shellcheck disable=SC1090
  source "$CONF_FILE"
fi
PARAM_PREFIX=${env_param_prefix:-${PARAM_PREFIX:-/shopease/prod}}
GITHUB_REPOSITORY=${env_repository:-${GITHUB_REPOSITORY:-}}
[[ -n $GITHUB_REPOSITORY ]] || { echo "set GITHUB_REPOSITORY=owner/name" >&2; exit 1; }
IMAGE_REPO=${env_image_repo:-ghcr.io/${GITHUB_REPOSITORY,,}}   # GHCR names are lower case
AWS_REGION=${env_region:-${AWS_REGION:-}}

changed=0
log() { echo "[bootstrap] $*"; }

imds() { # IMDSv2 lookup
  local token
  token=$(curl -fsS -X PUT http://169.254.169.254/latest/api/token \
            -H "X-aws-ec2-metadata-token-ttl-seconds: 60")
  curl -fsS -H "X-aws-ec2-metadata-token: $token" "http://169.254.169.254/latest/$1"
}
AWS_REGION=${AWS_REGION:-$(imds meta-data/placement/region)}

# 1. OS packages ---------------------------------------------------------------
export DEBIAN_FRONTEND=noninteractive
missing=()
for pkg in docker.io ca-certificates curl jq; do
  [[ $(dpkg-query -W -f='${Status}' "$pkg" 2>/dev/null || true) == "install ok installed" ]] || missing+=("$pkg")
done
if ((${#missing[@]})); then
  log "installing: ${missing[*]}"
  apt-get update -y
  apt-get install -y --no-install-recommends "${missing[@]}"
  changed=1
else
  log "packages already installed"
fi

# 2. AWS CLI v2 (snap) ---------------------------------------------------------
if ! command -v aws >/dev/null 2>&1; then
  log "installing aws-cli"
  snap install aws-cli --classic
  changed=1
else
  log "aws-cli already installed"
fi

# 3. SSM agent (preinstalled on Ubuntu AMIs as a snap) -------------------------
if ! snap list amazon-ssm-agent >/dev/null 2>&1; then
  log "installing amazon-ssm-agent"
  snap install amazon-ssm-agent --classic
  changed=1
fi
systemctl enable --now snap.amazon-ssm-agent.amazon-ssm-agent.service >/dev/null 2>&1 || true
log "ssm agent: $(systemctl is-active snap.amazon-ssm-agent.amazon-ssm-agent.service || true)"

# 4. Docker daemon defaults + start on boot ------------------------------------
desired_daemon_json='{
  "log-driver": "json-file",
  "log-opts": { "max-size": "10m", "max-file": "3" },
  "live-restore": true
}'
mkdir -p /etc/docker
if [[ ! -f /etc/docker/daemon.json ]] || [[ "$(cat /etc/docker/daemon.json)" != "$desired_daemon_json" ]]; then
  log "writing /etc/docker/daemon.json"
  printf '%s\n' "$desired_daemon_json" > /etc/docker/daemon.json
  systemctl restart docker
  changed=1
fi
systemctl enable --now docker >/dev/null 2>&1
log "docker: $(systemctl is-active docker), enabled at boot: $(systemctl is-enabled docker)"

# 5. No SSH daemon (port 22 is also closed in the security group) --------------
for unit in ssh.socket ssh.service; do
  if systemctl is-enabled "$unit" >/dev/null 2>&1 || systemctl is-active "$unit" >/dev/null 2>&1; then
    log "disabling $unit"
    systemctl disable --now "$unit" >/dev/null 2>&1 || true
    changed=1
  fi
done

# 6. Swap file (1 GB) so a t3.micro does not run out of memory during image pulls
if ! grep -qx '/swapfile' <<<"$(swapon --show=NAME --noheadings)"; then
  if [[ ! -f /swapfile ]]; then
    log "creating /swapfile"
    fallocate -l 1G /swapfile
    chmod 600 /swapfile
    mkswap /swapfile >/dev/null
  fi
  swapon /swapfile
  changed=1
fi
grep -q '^/swapfile ' /etc/fstab || { echo '/swapfile none swap sw 0 0' >> /etc/fstab; changed=1; }

# 7. Directories and configuration ---------------------------------------------
install -d -m 0755 "$APP_DIR" "$APP_DIR/bin"
install -d -m 0700 "$APP_DIR/state" "$CONF_DIR"
desired_conf="# Written by deploy/bootstrap.sh - no secrets in this file
PARAM_PREFIX=$PARAM_PREFIX
GITHUB_REPOSITORY=$GITHUB_REPOSITORY
IMAGE_REPO=$IMAGE_REPO
AWS_REGION=$AWS_REGION"
if [[ ! -f $CONF_FILE ]] || [[ "$(cat "$CONF_FILE")" != "$desired_conf" ]]; then
  log "writing $CONF_FILE"
  printf '%s\n' "$desired_conf" > "$CONF_FILE"
  chmod 0600 "$CONF_FILE"
  changed=1
fi

# 8. Install deploy.sh from the same ref (the pipeline refreshes it on every deploy)
if [[ ! -x $APP_DIR/bin/deploy.sh ]]; then
  ref=${BOOTSTRAP_REF:-main}
  log "downloading deploy.sh from $GITHUB_REPOSITORY@$ref"
  curl -fsSL --retry 5 "https://raw.githubusercontent.com/$GITHUB_REPOSITORY/$ref/deploy/deploy.sh" \
    -o "$APP_DIR/bin/deploy.sh"
  chmod 0755 "$APP_DIR/bin/deploy.sh"
  changed=1
fi

# 9. Optional first deployment ---------------------------------------------------
if [[ -n ${INITIAL_IMAGE:-} ]]; then
  if grep -qx shopease <<<"$(docker ps --format '{{.Names}}')"; then
    log "container already running - skipping INITIAL_IMAGE"
  else
    log "deploying INITIAL_IMAGE"
    "$APP_DIR/bin/deploy.sh" "$INITIAL_IMAGE"
    changed=1
  fi
fi

if ((changed)); then
  log "done - changes were made"
else
  log "done - nothing to change (already bootstrapped)"
fi
echo "=== bootstrap end $(date -u +%FT%TZ) ==="
