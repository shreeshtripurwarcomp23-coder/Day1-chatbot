#!/usr/bin/env bash
# Phase 3 evidence - run ON THE EC2 INSTANCE in a Session Manager terminal:
#
#   curl -fsSL https://raw.githubusercontent.com/<owner>/Day1-chatbot/main/scripts/evidence/phase3-server.sh | sudo bash
#   (or paste the commands one by one)
#
# Shows: terminal without SSH, nothing listening on 22, container running with
# the key from Parameter Store, the instance role, and which commit is running.
set -uo pipefail
run() { echo; echo "\$ $1"; eval "$1"; }   # prints a command, then runs it

echo "=== Phase 3 server evidence - $(date -u +%FT%TZ) ==="
run 'whoami; hostname; cat /etc/os-release | grep PRETTY_NAME'
run 'systemctl is-active snap.amazon-ssm-agent.amazon-ssm-agent.service'
run 'ss -ltn | grep -E ":22\b" || echo "nothing listens on port 22"'
run 'systemctl is-enabled ssh.socket ssh.service 2>&1 | head -2'
run 'aws sts get-caller-identity --query Arn --output text'
run 'aws ssm get-parameter --name /shopease/prod/GROQ_API_KEY --with-decryption --query "Parameter.{Name:Name,Type:Type,Version:Version}" --output table'
run 'docker ps --format "table {{.Names}}\t{{.Image}}\t{{.Status}}\t{{.Ports}}"'
run '/opt/shopease/bin/deploy.sh --status'
run 'curl -sS http://127.0.0.1:8501/_stcore/health; echo'
run 'tail -5 /opt/shopease/state/history.log 2>/dev/null'
run 'tail -3 /var/log/shopease-bootstrap.log'
