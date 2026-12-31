#!/usr/bin/env bash
# Runs on the GitHub runner. Sends deploy/deploy.sh to the instance through
# Systems Manager Run Command, waits for it, prints its output, and fails the
# job if the deployment failed (deploy.sh has already rolled back by then).
#
# Verification happens ON THE SERVER: port 8501 is open only to the owner's
# IP, so GitHub's runners cannot (and should not) reach the app directly.
#
#   ssm-deploy.sh <image>      needs AWS_REGION, INSTANCE_ID and AWS credentials
set -euo pipefail

IMAGE=${1:?image}
# Defence in depth: the value ends up in a shell command on the server.
if ! grep -Eq '^ghcr\.io/[a-z0-9._/-]+:[0-9a-f]{40}(@sha256:[0-9a-f]{64})?$' <<<"$IMAGE"; then
  echo "::error::refusing to deploy '$IMAGE'"; exit 1
fi
: "${INSTANCE_ID:?INSTANCE_ID (repository variable EC2_INSTANCE_ID) is not set}"
: "${AWS_REGION:?AWS_REGION (repository variable) is not set}"

# Is the SSM agent on the instance online?
ping=$(aws ssm describe-instance-information \
         --filters "Key=InstanceIds,Values=$INSTANCE_ID" \
         --query 'InstanceInformationList[0].PingStatus' --output text)
if [[ $ping != Online ]]; then
  echo "::error::SSM agent on $INSTANCE_ID is not online (status: $ping). Is the instance running?"
  exit 1
fi

# The server downloads deploy.sh from THIS commit and checks it against the
# SHA-256 computed here from the checked-out file, so it always runs exactly
# the reviewed version. The copy stays in /opt/shopease/bin for manual use.
: "${GITHUB_REPOSITORY:?}" "${GITHUB_SHA:?}"
script_url="https://raw.githubusercontent.com/${GITHUB_REPOSITORY}/${GITHUB_SHA}/deploy/deploy.sh"
script_sum=$(sha256sum deploy/deploy.sh | cut -d' ' -f1)
verify_llm=${VERIFY_LLM:-true}
[[ $verify_llm == true || $verify_llm == false ]] || { echo "::error::VERIFY_LLM must be true/false"; exit 1; }
params=$(jq -n --arg url "$script_url" --arg sum "$script_sum" --arg img "$IMAGE" --arg vl "$verify_llm" '{
  commands: [
    "set -e",
    "install -d -m 0755 /opt/shopease/bin",
    ("curl -fsSL --retry 3 -o /opt/shopease/bin/deploy.sh.new " + $url),
    ("echo \"" + $sum + "  /opt/shopease/bin/deploy.sh.new\" | sha256sum --check --strict -"),
    "install -m 0755 /opt/shopease/bin/deploy.sh.new /opt/shopease/bin/deploy.sh",
    "rm -f /opt/shopease/bin/deploy.sh.new",
    ("VERIFY_LLM=" + $vl + " /opt/shopease/bin/deploy.sh " + $img)
  ],
  executionTimeout: ["900"]
}')

command_id=$(aws ssm send-command \
  --instance-ids "$INSTANCE_ID" \
  --document-name AWS-RunShellScript \
  --comment "shopease deploy ${GITHUB_SHA:-manual} run ${GITHUB_RUN_ID:-0}" \
  --parameters "$params" \
  --timeout-seconds 300 \
  --query Command.CommandId --output text)
echo "SSM command id: $command_id"

status=Pending
for _ in $(seq 1 120); do        # up to ~15 minutes
  sleep 8
  status=$(aws ssm get-command-invocation --command-id "$command_id" \
             --instance-id "$INSTANCE_ID" --query Status --output text 2>/dev/null || echo Pending)
  case $status in
    Pending|InProgress|Delayed) continue ;;
    *) break ;;
  esac
done

out=$(aws ssm get-command-invocation --command-id "$command_id" --instance-id "$INSTANCE_ID" --output json)
echo "----- server output -----"
jq -r '.StandardOutputContent' <<<"$out"
echo "----- server errors -----"
jq -r '.StandardErrorContent' <<<"$out"
echo "-------------------------"

{
  echo "### Deployment result: $status"
  echo '```'
  jq -r '.StandardOutputContent' <<<"$out" | tail -25
  echo '```'
} >> "${GITHUB_STEP_SUMMARY:-/dev/null}"

if [[ $status != Success ]]; then
  echo "::error::Deployment of $IMAGE failed (status $status). The previous version was restored - see the server output above."
  exit 1
fi
echo "Deployment of $IMAGE succeeded."
