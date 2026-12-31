# Be ready to answer — review notes

## Phase 1

**What does each digit in your file permission mean?** `chmod 600 .env` →
`-rw-------`. Three octal digits = **owner, group, others**; each digit is the
sum of read (4) + write (2) + execute (1). `6` = 4+2 = read+write for the owner,
`0` = nothing for the group, `0` = nothing for everyone else. (A leading fourth
digit, e.g. `0600`, holds setuid/setgid/sticky bits.)

**Is a key safe if it is committed, then deleted?** No. The commit that added it
stays in the history (`git log -p` shows it), in every clone and fork, in GitHub's
PR refs and caches, and bots scan public pushes within seconds. Treat it as
leaked: **rotate the key first**, then optionally rewrite history
(`git filter-repo`) — rewriting alone is not enough.

## Phase 2

**Does Docker restart a container just because it is unhealthy?** No.
`scripts/test-unhealthy-restart.sh` runs the image with a health check that
always fails and `--restart always`: the status becomes `unhealthy`,
`RestartCount` stays `0`, `StartedAt` does not change. A restart policy acts only
when the main process **exits**. Health status is information for others to act
on — our `deploy.sh` (rollback), or an orchestrator (Swarm, ECS, Kubernetes
probes) — not a restart trigger in plain Docker.

## Phase 3

**What makes a subnet public?** Its route table has `0.0.0.0/0 → internet
gateway`. (Instances also need a public IP to be reachable.) The private subnet's
table has only the `local` route.

**What would you put in the private one?** Anything that must not be reachable
from the internet: a database, a cache, internal services — or the app servers
themselves behind an ALB in the public subnets, with outbound access through
a NAT gateway or VPC endpoints (SSM, KMS, ECR/S3).

**What happens to the public IP after a stop and start?** The auto-assigned
public IPv4 is released on stop and a **new** one is assigned on start (a reboot
keeps it). The security group still works (it filters by source IP), but the URL
changes: update `APP_URL`, or use an Elastic IP.

## Phase 4

**Your port is closed to GitHub's runners. Where should verification run?** On the
server itself. The deploy job sends `deploy.sh` through SSM; the script checks
Docker health, `curl localhost:8501/_stcore/health`, `curl localhost:8501/` and a
Groq model call **from inside the instance**, rolls back if any fails, and
returns its exit code to the job through `get-command-invocation`. Opening 8501
to GitHub's IP ranges would expose the login-less app to thousands of shared
runners.

**OIDC subject (hint):** a job with `environment: production` gets the subject
`repo:<owner>/<repo>:environment:production` instead of
`repo:<owner>/<repo>:ref:refs/heads/main`. The role trusts exactly that subject,
so the `main`-only rule is enforced by the environment's deployment-branch policy.
Newer repositories use GitHub's *immutable* subject, which also carries the
numeric IDs (`repo:<owner>@<owner-id>/<repo>@<repo-id>:environment:production`):
a deleted-and-recreated repository with the same name gets a new ID and cannot
assume the role. This fork uses that form (stack parameter `OidcSubjectOverride`).

## Phase 5

**What happened to the Trivy GitHub Action in March 2026?** On 19 March 2026 an
attacker with stolen credentials (left over from a late-February compromise whose
credential rotation was not atomic) force-pushed 76 of 77 version tags of
`aquasecurity/trivy-action` and all 7 tags of `aquasecurity/setup-trivy` to
malicious commits, and published a malicious Trivy **v0.69.4** release (binary,
images, deb/rpm). The injected code ran before the real scan, dumped the
`Runner.Worker` process memory and swept the runner for secrets (cloud
credentials, SSH keys, tokens, `.env` files), encrypted them and sent them to the
attacker. On 22 March malicious `aquasec/trivy:0.69.5/0.69.6` images were pushed
to Docker Hub. Only tag `0.35.0` (immutable release) and pipelines pinned to a
safe commit SHA were unaffected. Advisory GHSA-69fq-xp46-6x23 / CVE-2026-33634.

**How does your pipeline protect itself?**
1. Every action is pinned to a full commit SHA — a moved tag cannot change what runs.
2. Scanners are installed from official releases at a fixed version **and** a
   SHA-256 checksum kept in the repo; a replaced file fails the install.
   No `latest`, no vendor action for Trivy/gitleaks/hadolint.
3. `permissions: {}` by default, minimal per job; `persist-credentials: false`.
4. The scan jobs hold no cloud credentials at all: AWS access exists only in the
   deploy job, via OIDC, after a manual approval, for one repo/environment.
5. Dependabot proposes version/SHA bumps as PRs that go through the same checks.
