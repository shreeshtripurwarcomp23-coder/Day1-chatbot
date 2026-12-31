# Build it from zero — step by step

Follow this page top to bottom and you rebuild the whole system: local app,
hardened container, AWS network and server, delivery pipeline, security gates.
Every step lists the command and how to check it worked. Collect the outputs
as evidence while you go (`scripts/evidence/`).

| You need | Notes |
|---|---|
| GitHub account | fork of `RajanChettri/Day1-chatbot` |
| Linux or WSL 2 (Ubuntu) | Python 3.10+, `git`, `curl` |
| Docker (Docker Desktop with WSL integration, or Docker Engine) | for Phase 2 |
| AWS account | use ONE region the whole time (examples use `ap-south-1`) |
| AWS CloudShell | all `aws` commands below run there, so no AWS keys on your laptop |
| Groq API key | <https://console.groq.com/keys> — never paste it into a file that Git tracks |

---

## Phase 1 — Linux and Git

### 1.1 Fork, clone, enable Actions

1. Open <https://github.com/RajanChettri/Day1-chatbot> → **Fork**.
2. In the fork: **Actions** tab → *I understand my workflows, go ahead and enable them*.
3. Clone in WSL:

```bash
git clone https://github.com/<you>/Day1-chatbot.git && cd Day1-chatbot
git config pull.rebase true
```

### 1.2 Run the app in a virtual environment

```bash
python3 -m venv .venv
source .venv/bin/activate
pip install -r requirements.txt
cp .env.example .env
chmod 600 .env            # rw- --- ---  : only the owner can read/write
nano .env                 # paste your key after GROQ_API_KEY=
streamlit run app.py      # http://localhost:8501 -> ask a question
```

### 1.3 Prove Git ignores `.env`

```bash
stat -c '%A %a %U %n' .env     # -rw------- 600 <you> .env
git check-ignore -v .env       # .gitignore:2:.env   .env
git status --short --ignored   # !! .env
```

### 1.4 Inspect the running process (second terminal)

```bash
pgrep -af "streamlit run"                       # PID
ps -o pid,user,%mem,rss,cmd -p $(pgrep -f "streamlit run" | head -1)
ss -ltnp | grep 8501                            # port + PID
curl -i http://localhost:8501/_stcore/health    # HTTP/1.1 200 OK ... ok
```

Or collect everything at once: `mkdir -p evidence && bash scripts/evidence/phase1.sh | tee evidence/phase1.txt`.

### 1.5 Protect `main` (pull requests only, checks must pass)

Settings → Branches → *Add branch protection rule* for `main`:
**Require a pull request before merging** (0 approvals is fine when you work alone),
**Require status checks to pass** + *Require branches to be up to date* with
`python-checks`, `secret-scan`, `sast`, `dependency-scan`, `dockerfile-lint`, `image-scan`,
**Do not allow bypassing the above settings**, no force pushes, no deletions.

The same with the GitHub CLI:

```bash
gh api -X PUT repos/<you>/Day1-chatbot/branches/main/protection --input - <<'EOF'
{
  "required_status_checks": { "strict": true, "contexts": [
    "python-checks", "secret-scan", "sast", "dependency-scan", "dockerfile-lint", "image-scan" ] },
  "enforce_admins": true,
  "required_pull_request_reviews": { "required_approving_review_count": 0 },
  "restrictions": null,
  "required_linear_history": true,
  "allow_force_pushes": false,
  "allow_deletions": false
}
EOF
```

> Status checks can only be selected after they ran once, so open the first PR
> (which adds `.github/workflows/ci.yml`) before you tick them in the web UI.
> The CLI call above works at any time.

### 1.6 Prove a direct push is rejected

```bash
git switch main
git commit --allow-empty -m "test: direct push to main"
git push origin main      # ! [remote rejected] main -> main (protected branch hook declined)
git reset --hard origin/main
```

### 1.7 Work in short branches with clear messages

```bash
git switch -c feat/hardened-dockerfile
git add Dockerfile .dockerignore
git commit -m "feat(container): multi-stage non-root image with health check"
git push -u origin feat/hardened-dockerfile
gh pr create --fill       # merge only when all checks are green
```

Prove the history holds no key: the `secret-scan` job runs gitleaks over **every
commit** (`fetch-depth: 0`). Locally: `git log --all -p | grep -c 'gsk_'` → `0`.

---

## Phase 2 — Container

```bash
# before: simple Dockerfile; after: hardened Dockerfile -> table of size + build time
bash scripts/measure-builds.sh

# run the hardened container (reads GROQ_API_KEY / GROQ_MODEL from .env at RUN time)
GIT_SHA=$(git rev-parse HEAD) docker compose up -d --build
docker compose ps                         # STATUS: Up ... (healthy)

# evidence: healthy, non-root, limits, read-only, no key in history
bash scripts/evidence/phase2.sh | tee evidence/phase2.txt

# question: does Docker restart an unhealthy container?  (answer: no)
bash scripts/test-unhealthy-restart.sh
```

The production server uses the same flags (`deploy/deploy.sh`, function `run_container`).

Measured on the author's laptop (Docker Desktop 29.10.2, cold builds with `--no-cache`):

| | `Dockerfile.simple` (before) | `Dockerfile` (hardened) | Change |
|---|---|---|---|
| Base image | `python:3.12` (full Debian) | `python:3.12-slim-trixie@sha256:…` | slim, pinned |
| Image size | 2,537 MB | 838 MB | **−67 %** |
| Cold build time | 143 s | 82–92 s | **−36 to −43 %** |
| Rebuild after a code-only change | reinstalls every package | 2 s (only `COPY app.py llm_client.py` runs) | dependency layer CACHED |
| User | root | `app` (uid 10001) | non-root |
| Health check | none | `/_stcore/health`, healthy after ~12 s | |

Re-measure on your own machine with `bash scripts/measure-builds.sh`.

| Requirement | Where |
|---|---|
| multi-stage, slim base, non-root, `.dockerignore` | `Dockerfile`, `.dockerignore` |
| layer order (deps before code) | `COPY requirements.lock` + `pip install` before `COPY app.py llm_client.py` |
| health check | `HEALTHCHECK` → `/_stcore/health` |
| restart, memory/CPU limits, log rotation | `compose.yaml` / `deploy.sh`: `restart`, `mem_limit 512m`, `cpus 1.0`, `json-file 10m x 3` |
| read-only root, only needed writable paths | `read_only: true`, `tmpfs /tmp` (Streamlit's `$HOME=/tmp`) |
| both variables at run time | `environment:` in compose, `-e GROQ_API_KEY -e GROQ_MODEL` in deploy.sh |

---

## Phase 3 — AWS network and server

Open **AWS CloudShell** in your chosen region. Clone your fork there:

```bash
git clone https://github.com/<you>/Day1-chatbot.git && cd Day1-chatbot
export AWS_REGION=ap-south-1          # use the same region for everything
```

### 3.0 Budget alert FIRST (before creating anything)

```bash
aws cloudformation deploy --stack-name shopease-budget \
  --template-file infra/00-budget.yaml \
  --parameter-overrides AlertEmail=<you@example.com> BudgetLimitUSD=10
```

### 3.1 Network + server

Plan first (see [NETWORK.md](NETWORK.md)): VPC `10.20.0.0/16`, public `10.20.1.0/24`,
private `10.20.2.0/24` (empty, no internet route).

```bash
MYIP=$(curl -s https://checkip.amazonaws.com)/32     # run this from YOUR network, not CloudShell!
```

> CloudShell has its own IP. Find your IP on your laptop
> (`curl https://checkip.amazonaws.com`) and type it here.

```bash
aws cloudformation deploy --stack-name shopease-prod \
  --template-file infra/10-network-server.yaml \
  --capabilities CAPABILITY_NAMED_IAM \
  --parameter-overrides AllowedIp=<your.ip.address>/32 \
      GitHubRepository=<you>/Day1-chatbot AlarmEmail=<you@example.com>

aws cloudformation describe-stacks --stack-name shopease-prod \
  --query 'Stacks[0].Outputs' --output table
```

Confirm the SNS e-mail ("AWS Notification - Subscription Confirmation").

### 3.2 Store the Groq key as a SecureString (only the server role can decrypt)

```bash
read -rsp "Groq API key: " GROQ_KEY; echo      # not echoed, not in shell history
aws ssm put-parameter --name /shopease/prod/GROQ_API_KEY --type SecureString \
  --key-id alias/shopease-groq --value "$GROQ_KEY" --overwrite
unset GROQ_KEY
aws ssm get-parameter --name /shopease/prod/GROQ_API_KEY --with-decryption   # AccessDenied for you = correct
```

The KMS key policy lets account admins *encrypt and manage* but not *decrypt*;
only the instance role can decrypt, and only through SSM.

### 3.3 Terminal on the server without SSH

EC2 console → instance `shopease-app` → **Connect** → **Session Manager** → Connect
(or `aws ssm start-session --target <InstanceId>`). Port 22 is not in the
security group, the instance has no key pair, and `sshd` is disabled.

```bash
sudo tail -n 20 /var/log/shopease-bootstrap.log      # bootstrap ran from user data
sudo bash /root/bootstrap.sh                           # run it AGAIN: "nothing to change"
```

### 3.4 First run of the container on EC2

The pipeline (Phase 4) normally does this. To prove Phase 3 on its own, deploy an
image that already exists in GHCR (after your first merge to `main`):

```bash
sudo /opt/shopease/bin/deploy.sh ghcr.io/<you-lowercase>/day1-chatbot:<full-commit-sha>
sudo /opt/shopease/bin/deploy.sh --status
```

Check: `http://<PublicIp>:8501` opens from your network and **does not** open from
mobile data. Evidence: `scripts/evidence/phase3-server.sh` (run in the session).

---

## Phase 4 — Delivery pipeline

### 4.1 OIDC provider + deploy role

Check your fork's OIDC subject format first:

```bash
gh api repos/<you>/Day1-chatbot/actions/oidc/customization/sub
```

- `"use_immutable_subject": false` → the subject is
  `repo:<owner>/<repo>:environment:production`: leave `OidcSubjectOverride` empty.
- `"use_immutable_subject": true` (newer repositories) → the subject adds the
  numeric owner and repository IDs, e.g.
  `repo:<owner>@<owner-id>/<repo>@<repo-id>:environment:production`. Take the
  `sub_claim_prefix` from the output, append `:environment:production`, and pass it
  as `OidcSubjectOverride`. (This fork needed it: a wrong subject fails the deploy
  with *Not authorized to perform sts:AssumeRoleWithWebIdentity*.)

```bash
INSTANCE_ID=$(aws cloudformation describe-stacks --stack-name shopease-prod \
  --query "Stacks[0].Outputs[?OutputKey=='InstanceId'].OutputValue" --output text)
aws cloudformation deploy --stack-name shopease-github-oidc \
  --template-file infra/20-github-oidc.yaml --capabilities CAPABILITY_NAMED_IAM \
  --parameter-overrides GitHubRepository=<you>/Day1-chatbot InstanceId=$INSTANCE_ID
# add CreateOidcProvider=false if your account already has the GitHub provider
```

### 4.2 GitHub settings

1. **Settings → Environments → New environment `production`**
   - *Required reviewers*: yourself (this is the manual approval)
   - *Deployment branches and tags*: **Selected branches** → `main`
2. **Settings → Secrets and variables → Actions → Variables** (variables, not secrets — none of these is secret):

| Variable | Value |
|---|---|
| `AWS_REGION` | e.g. `ap-south-1` |
| `AWS_DEPLOY_ROLE_ARN` | output `DeployRoleArn` of `shopease-github-oidc` |
| `EC2_INSTANCE_ID` | output `InstanceId` of `shopease-prod` |
| `APP_URL` | `http://<PublicIp>:8501` (shown on the deployment) |

3. After the first `Release` run: your profile → **Packages → day1-chatbot →
   Package settings → Change visibility → Public**. The image contains no
   secrets, and the server can then pull it without any registry credential.

### 4.3 Release flow

```
PR opened   -> CI: python-checks, secret-scan, sast, dependency-scan, dockerfile-lint, image-scan
PR merged   -> Release: build -> scan -> push ghcr.io/<you>/day1-chatbot:<sha> -> SBOM release
            -> Deploy: waits for approval -> OIDC -> SSM -> deploy.sh -> verify / roll back
```

Approve in the run page (**Review deployments → production → Approve and deploy**).
Which commit is running: deployment summary, `deploy.sh --status`, or
`docker inspect shopease --format '{{index .Config.Labels "org.opencontainers.image.revision"}}'`.

---

## Phase 5 — DevSecOps

Policy (what blocks, what warns): [SECURITY.md](SECURITY.md). Open findings:
[RISK_REGISTER.md](RISK_REGISTER.md).

Test the secret gate with a **made-up** token (never a real one):

```bash
git switch -c test/fake-token-blocked
echo "GROQ_API_KEY=$(bash scripts/make-fake-token.sh)" > leaked-config.txt
git add leaked-config.txt && git commit -m "test: fake token must be blocked"
git push -u origin test/fake-token-blocked && gh pr create --fill
# -> secret-scan fails: RuleID groq-api-key ... the PR cannot be merged
gh pr close --delete-branch && git switch main && git branch -D test/fake-token-blocked
```

---

## Phase 6 — Production incidents

Run the four drills on the live system: [INCIDENTS.md](INCIDENTS.md).

---

## Stop costs / clean up

Pause: `aws ec2 stop-instances --instance-ids $INSTANCE_ID` (the public IP changes
on the next start: update `APP_URL`). After the review, delete everything:

```bash
aws cloudformation delete-stack --stack-name shopease-github-oidc
aws ssm delete-parameter --name /shopease/prod/GROQ_API_KEY
aws cloudformation delete-stack --stack-name shopease-prod     # VPC, EC2, role, KMS key (7-day wait), alarms
aws cloudformation delete-stack --stack-name shopease-budget
aws cloudformation list-stacks --stack-status-filter DELETE_COMPLETE \
  --query "StackSummaries[?starts_with(StackName,'shopease')].[StackName,DeletionTime]" --output table
```

Then delete the Groq key in the Groq console, and the GHCR package if you wish.
Screenshot the empty lists as proof.
