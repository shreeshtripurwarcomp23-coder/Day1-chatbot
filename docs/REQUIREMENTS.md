# Requirements traceability

Every requirement of the FDE capstone brief ("Ship the ShopEase Assistant"),
where it is implemented, and how it is proven.

**Status key**
- **Built + verified** — in this repository and tested locally (results noted)
- **Built** — in this repository, lint-checked; can only be proven on GitHub/AWS
- **You** — a step only the owner can do (account access, live system, screenshots); exact steps referenced

## The three fail conditions

| Rule | Implementation | Status |
|---|---|---|
| No API key or password in Git history, the image, pipeline logs or the submission | `.env` mode 600 + `.gitignore`; `.dockerignore` allow-list; key only at run time; gitleaks over full history on every PR; Trivy secret scan + `docker history` check on the image; pipeline never reads the key (deploy role has no permission); `deploy.sh` prints `key: ****`, no `set -x`, strips Streamlit's "External URL" from logs | **Built + verified**: gitleaks 0 leaks in all commits and working tree; Trivy secret scan 0; `docker history` 0 matches |
| No long-lived AWS keys anywhere in GitHub | OIDC role `infra/20-github-oidc.yaml`; workflows use `aws-actions/configure-aws-credentials` with `role-to-assume`, no secrets | **Built** (cfn-lint, actionlint clean) |
| No SSH port open; 8501 only from your IP | SG `shopease-app-sg`: only TCP 8501 from `AllowedIp` (/32 enforced by pattern); no key pair; `sshd` disabled by bootstrap | **Built** — **You**: prove with mobile data test + `ss -ltn` (SETUP §3.3–3.4) |

## Also follow these two

| Rule | Implementation | Status |
|---|---|---|
| Nothing reaches main without a PR and passing checks | branch protection with 6 required checks, `enforce_admins` (SETUP §1.5); `ci.yml` | **Built + verified** — protection applied 2026-12-31 (PR + 6 checks, admins included, no force-push/delete); direct push rejected with GH006 (`evidence/branch-protection-direct-push.txt`) |
| One region, budget alert before anything else, stop/delete when idle | `infra/00-budget.yaml` (50 %/80 %/forecast 100 %), deployed first (SETUP §3.0); stop/cleanup commands (SETUP "Stop costs") | **Built** — **You**: create budget first, screenshot |

## Client asks

| Ask | How | Status |
|---|---|---|
| "Our API key must never leak." | see fail condition 1; KMS key that only the instance role can decrypt | Built + verified (local parts) |
| "Release changes without anyone logging in to the server." | merge → Release → approval → OIDC → SSM Run Command → `deploy.sh` | Built |
| "If a release is bad, the old version should come back." | `deploy.sh` verify + automatic restore; manual Deploy with old SHA / `--rollback` | **Built + verified**: crash release, failed Groq check, manual rollback, Parameter Store failure — all tested |
| "If you are on leave, someone else must be able to run this." | everything as code; `docs/SETUP.md`, `docs/RUNBOOK.md`, README | Built |

## Phase 1 — Linux and Git (10)

| # | Requirement | Where | Status |
|---|---|---|---|
| 1 | Run on Linux/WSL in a Python venv | SETUP §1.2 | **You** (WSL Ubuntu present on this PC) |
| 2 | `.env` only you can read; prove Git ignores it | `chmod 600`, `git check-ignore -v .env` (SETUP §1.3, `scripts/evidence/phase1.sh`) | **You** |
| 3 | PID, port, memory, user | `scripts/evidence/phase1.sh` (`pgrep`, `ps`, `ss -ltnp`, `/proc/<pid>/status`) | **You** |
| 4 | `/_stcore/health` from a terminal | `curl -i` in phase1.sh | **You** |
| 5 | Protect main: PRs only | SETUP §1.5 (UI + `gh api` JSON) | **Built + verified** (6 PRs merged through checks) |
| 6 | Short branches, clear commits | local history: `chore/repo-hygiene`, `feat/container`, `feat/aws-infra`, `ci/pipeline`, `docs/runbook`, `fix/audit-findings` (conventional commit messages) | Built |
| ✓ | Chat answers a question | needs your Groq key | **You** |
| ✓ | Direct push to main rejected | SETUP §1.6 | **Verified** — GH006 output saved; **You**: screenshot for the report |
| ✓ | Full history has no key | gitleaks on all commits | **Built + verified** (0 leaks) + CI job `secret-scan` |

## Phase 2 — Container (15)

| # | Requirement | Where | Status |
|---|---|---|---|
| 1 | Simple Dockerfile, size + build time | `Dockerfile.simple`; measured 2,537 MB / 143 s | **Built + verified** |
| 2 | Multi-stage, slim base, non-root, `.dockerignore` | `Dockerfile` (builder/runtime, `python:3.12-slim-trixie@sha256`, uid 10001), `.dockerignore` allow-list | **Built + verified**: 838 MB, `whoami` = `app` |
| 3 | Layer order: code change does not reinstall deps | lock copied + installed before code; commit label last | **Built + verified**: code change + new SHA → only `COPY app.py` ran, 2 s |
| 4 | Health check | `HEALTHCHECK` → `/_stcore/health` | **Built + verified**: healthy after ~12 s |
| 5 | Restart policy, memory + CPU limits, log rotation | `compose.yaml` / `deploy.sh run_container` | **Built + verified**: inspect shows 512 MiB, 1 CPU, pids 200, json-file 10m×3, restart policy |
| 6 | Read-only root; only needed writable paths | `read_only` + `tmpfs /tmp` (`HOME=/tmp`) | **Built + verified**: `/app` read-only, `/tmp` writable |
| 7 | Both variables at run time | compose `environment`, `docker run -e` | **Built + verified**: both set inside, none in image |
| ✓ | `docker ps` healthy / `exec` non-root / `inspect` limits + read-only / `history` no key | `scripts/evidence/phase2.sh` | **Built + verified** (output in `evidence/phase2.txt`, git-ignored) |
| ? | Does Docker restart an unhealthy container? | `scripts/test-unhealthy-restart.sh` | **Verified: no** (restarts 0, same StartedAt) |

## Phase 3 — AWS network and server (15)

| # | Requirement | Where | Status |
|---|---|---|---|
| 1 | VPC with public + private subnet, CIDRs drawn first | `docs/NETWORK.md` (plan + diagram), `infra/10-network-server.yaml` | Built |
| 2 | IGW + route tables; private subnet empty, no internet route | `PublicRouteTable` (0.0.0.0/0→IGW), `PrivateRouteTable` (local only) | Built |
| 3 | Only 8501 from your IP | `AppSecurityGroup` | Built |
| 4 | One Ubuntu EC2 in public subnet; Session Manager, no key pair | `AppInstance` (Ubuntu 24.04 SSM AMI parameter, no `KeyName`), `AmazonSSMManagedInstanceCore`, IMDSv2 | Built |
| 5 | Bootstrap script safe to run twice | `deploy/bootstrap.sh` (check-then-change for every step; prints "nothing to change") | Built (shellcheck clean) — **You**: run twice, screenshot |
| 6 | Key in Parameter Store SecureString; only this server's role can read | KMS key policy: admins encrypt but cannot decrypt; instance role decrypts via SSM only; SETUP §3.2 | Built — **You**: `put-parameter`, show your own AccessDenied |
| 7 | Run the container with that key | `deploy.sh fetch_config` → `docker run -e` | **Built + verified** (stubbed AWS) |
| ✓ | Opens from your network, not from mobile data; port 22 closed but terminal works; script prepares a new server | SETUP §3.3–3.4, `scripts/evidence/phase3-server.sh` | **You** |

## Phase 4 — Delivery pipeline (25)

| # | Requirement | Where | Status |
|---|---|---|---|
| 1 | PR: checks only | `ci.yml` (`on: pull_request`, no push/deploy) | Built |
| 2 | Merge: build, scan, push to GHCR | `release.yml` `build-scan-push` | Built |
| 3 | Tag with commit SHA, never `latest` | `tags: …:${{ github.sha }}`, deploy refuses non-SHA refs | Built |
| 4 | Production environment with manual approval | `environment: production` in `deploy.yml`; SETUP §4.2 | Built — **You**: create environment + reviewer |
| 5 | OIDC; role limited to repo and this deployment | trust `sub` = this repository's `production` environment (immutable subject with owner/repo IDs, via `OidcSubjectOverride`); policy: SendCommand to one instance + AWS-RunShellScript | Built |
| 6 | Deploy through Systems Manager | `.github/scripts/ssm-deploy.sh` (`ssm send-command`) | Built |
| 7 | Verify; on failure restore old version and fail the run | `deploy.sh verify` / `restore_previous`, exit 1 → SSM Failed → job fails | **Built + verified** (7 scenarios) |
| 8 | Never two deployments at once | job `concurrency: production-deploy` + `flock` on the server | Built (+ flock verified in runs) |
| ✓ | Merge goes live hands-off; bad release auto-reverts; which commit runs | deploy summary, `deploy.sh --status`, image label | Built — **You**: one success run, approval, rollback run, trust policy screenshots |

## Phase 5 — DevSecOps (15)

| # | Requirement | Where | Status |
|---|---|---|---|
| 1 | Scan secrets, code, deps, Dockerfile lint, image | jobs `secret-scan` (gitleaks), `sast` (bandit), `dependency-scan` (Trivy fs + pip-audit), `dockerfile-lint` (hadolint), `image-scan` (Trivy) | **Built + verified locally**: all blocking gates pass |
| 2 | Write down block vs warn | `docs/SECURITY.md` | Built |
| 3 | SBOM with each release | SPDX + CycloneDX artifact + GitHub release asset (`release.yml`) | Built |
| 4 | Pin third-party actions to full SHA | every `uses:` pinned (actionlint clean); scanners pinned + SHA-256 | Built |
| 5 | Least permissions per job | `permissions: {}` default + per-job table in SECURITY.md | Built |
| 6 | Risk register (finding, severity, decision, reason, owner, review date) | `docs/RISK_REGISTER.md` (12 entries, real scan numbers) | Built |
| ✓ | Fake token in recognised format blocked | `.gitleaks.toml` Groq rule + `scripts/make-fake-token.sh`, SETUP §5 | Built — **You**: open the test PR |
| ✓ | Every HIGH/CRITICAL fixed or registered | 0 CRITICAL; 53 HIGH unfixed OS CVEs → RR-1 | **Verified** |

## Phase 6 — Production incidents (15)

| Drill | Where | Status |
|---|---|---|
| Healthy but broken | `docs/INCIDENTS.md` §1; `skip_llm_check` input; `deploy.sh --check-llm` | Built + check verified — **You**: run live |
| Bad release | §2; rollback | Built + **verified locally** — **You**: run live |
| Key exposed | §3; RUNBOOK §3 (rotate, redeploy same SHA) | Built — **You** |
| Server trouble | §4; `--restart always`, docker enabled at boot, CloudWatch alarms (instance → reboot, system → recover) | Built — **You** |
| Report per drill | templates in INCIDENTS.md | **You** fill in |

## Submission

| Item | Where | Status |
|---|---|---|
| PPT `FDE_<YourName>_Summary.pptx`, 7 slides | `submission/` (draft, git-ignored) | Draft — **You**: add screenshots, recovery times |
| PDF `FDE_<YourName>_Report.pdf`, 7 sections, step format | `submission/` (draft) | Draft — **You**: add evidence, export PDF |
| README explains deploy and roll back, with the fork link | `README.md` | Built |
| No keys, tokens or private account details | gitleaks clean; no account IDs/emails in files | Verified (re-check screenshots) |
| After review: delete AWS resources, parameter, Groq key; send proof | SETUP "Stop costs / clean up" | **You** |

## Be ready to answer

All five phase questions are answered in `docs/ANSWERS.md` (Trivy incident
checked against advisory GHSA-69fq-xp46-6x23).
