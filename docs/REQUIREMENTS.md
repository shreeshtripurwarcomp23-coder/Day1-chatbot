# Requirements traceability

Every requirement of the FDE capstone brief ("Ship the ShopEase Assistant"),
where it is implemented, and how it is proven.

**Status key**
- **Built + verified** — in this repository and tested locally (results noted)
- **Built** — in this repository, lint-checked; can only be proven on GitHub/AWS
- **Verified live** — done on GitHub/AWS; the output or screenshot is in the report (`FDE_Shreesh_Report.pdf`, section named in brackets)

## The three fail conditions

| Rule | Implementation | Status |
|---|---|---|
| No API key or password in Git history, the image, pipeline logs or the submission | `.env` mode 600 + `.gitignore`; `.dockerignore` allow-list; key only at run time; gitleaks over full history on every PR; Trivy secret scan + `docker history` check on the image; pipeline never reads the key (deploy role has no permission); `deploy.sh` prints `key: ****`, no `set -x`, strips Streamlit's "External URL" from logs | **Built + verified**: gitleaks 0 leaks in all commits and working tree; Trivy secret scan 0; `docker history` 0 matches |
| No long-lived AWS keys anywhere in GitHub | OIDC role `infra/20-github-oidc.yaml`; workflows use `aws-actions/configure-aws-credentials` with `role-to-assume`, no secrets | **Built** (cfn-lint, actionlint clean) |
| No SSH port open; 8501 only from your IP | SG `shopease-app-sg`: only TCP 8501 from `AllowedIp` (/32 enforced by pattern); no key pair; `sshd` disabled by bootstrap | **Verified live** — only TCP 8501 from one /32; nothing listens on :22; phone on mobile data cannot open the app (Phase 3) |

## Also follow these two

| Rule | Implementation | Status |
|---|---|---|
| Nothing reaches main without a PR and passing checks | branch protection with 6 required checks, `enforce_admins` (SETUP §1.5); `ci.yml` | **Built + verified** — protection applied 2026-12-31 (PR + 6 checks, admins included, no force-push/delete); direct push rejected with GH006 (`evidence/branch-protection-direct-push.txt`) |
| One region, budget alert before anything else, stop/delete when idle | `infra/00-budget.yaml` (50 %/80 %/forecast 100 %), deployed first (SETUP §3.0); stop/cleanup commands (SETUP "Stop costs") | **Verified live** — budget stack created 12:14, before any other stack (12:22); instance stopped when idle (Phase 3) |

## Client asks

| Ask | How | Status |
|---|---|---|
| "Our API key must never leak." | see fail condition 1; KMS key that only the instance role can decrypt | **Verified live** — key only in a KMS SecureString; full GitHub sweep found 0 keys (Incidents: secret sweep) |
| "Release changes without anyone logging in to the server." | merge → Release → approval → OIDC → SSM Run Command → `deploy.sh` | **Verified live** — every release since PR #4 deployed this way (Phase 4) |
| "If a release is bad, the old version should come back." | `deploy.sh` verify + automatic restore; manual Deploy with old SHA / `--rollback` | **Built + verified**: crash release, failed Groq check, manual rollback, Parameter Store failure — all tested; live in Drill 2 (rollback in 10 s) |
| "If you are on leave, someone else must be able to run this." | everything as code; `docs/SETUP.md`, `docs/RUNBOOK.md`, README | **Built** — the runbook was used for Drills 1–4 |

## Phase 1 — Linux and Git (10)

| # | Requirement | Where | Status |
|---|---|---|---|
| 1 | Run on Linux/WSL in a Python venv | SETUP §1.2 | **Verified live** — WSL Ubuntu, Python 3.12.3 venv (Phase 1) |
| 2 | `.env` only you can read; prove Git ignores it | `chmod 600`, `git check-ignore -v .env` (SETUP §1.3, `scripts/evidence/phase1.sh`) | **Verified live** — `600`, `!! .env`, not tracked (Phase 1) |
| 3 | PID, port, memory, user | `scripts/evidence/phase1.sh` (`pgrep`, `ps`, `ss -ltnp`, `/proc/<pid>/status`) | **Verified live** — PID, :8501, ~150 MB, user (Phase 1) |
| 4 | `/_stcore/health` from a terminal | `curl -i` in phase1.sh | **Verified live** — HTTP 200 `ok` (Phase 1) |
| 5 | Protect main: PRs only | SETUP §1.5 (UI + `gh api` JSON) | **Verified live** — PR + 6 checks + admins (Phase 1) |
| 6 | Short branches, clear commits | local history: `chore/repo-hygiene`, `feat/container`, `feat/aws-infra`, `ci/pipeline`, `docs/runbook`, `fix/audit-findings` (conventional commit messages) | **Verified** — `git log --graph` in Phase 1 |
| ✓ | Chat answers a question | WSL + own Groq key | **Verified live** — screenshot (Phase 1) |
| ✓ | Direct push to main rejected | SETUP §1.6 | **Verified live** — GH006 rejection (Phase 1) |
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
| 1 | VPC with public + private subnet, CIDRs drawn first | `docs/NETWORK.md` (plan + diagram), `infra/10-network-server.yaml` | **Verified live** (section 1, Phase 3) |
| 2 | IGW + route tables; private subnet empty, no internet route | `PublicRouteTable` (0.0.0.0/0→IGW), `PrivateRouteTable` (local only) | **Verified live** — both route tables screenshotted (Phase 3) |
| 3 | Only 8501 from your IP | `AppSecurityGroup` | **Verified live** — inbound rules screenshot (Phase 3) |
| 4 | One Ubuntu EC2 in public subnet; Session Manager, no key pair | `AppInstance` (Ubuntu 24.04 SSM AMI parameter, no `KeyName`), `AmazonSSMManagedInstanceCore`, IMDSv2 | **Verified live** — Session Manager shell, no :22 (Phase 3) |
| 5 | Bootstrap script safe to run twice | `deploy/bootstrap.sh` (check-then-change for every step; prints "nothing to change") | **Verified live** — second run: "nothing to change" (Phase 3) |
| 6 | Key in Parameter Store SecureString; only this server's role can read | KMS key policy: admins encrypt but cannot decrypt; instance role decrypts via SSM only; SETUP §3.2 | **Verified live** — admin gets AccessDenied, instance role reads it (Phase 3) |
| 7 | Run the container with that key | `deploy.sh fetch_config` → `docker run -e` | **Verified live** — container healthy on EC2 (Phase 3) |
| ✓ | Opens from your network, not from mobile data; port 22 closed but terminal works; script prepares a new server | SETUP §3.3–3.4, `scripts/evidence/phase3-server.sh` | **Verified live** — HTTP 200 from my IP; mobile data blocked; :22 closed; bootstrap prepared the instance at launch (Phase 3) |

## Phase 4 — Delivery pipeline (25)

| # | Requirement | Where | Status |
|---|---|---|---|
| 1 | PR: checks only | `ci.yml` (`on: pull_request`, no push/deploy) | **Verified live** (Phase 4) |
| 2 | Merge: build, scan, push to GHCR | `release.yml` `build-scan-push` | **Verified live** (Phase 4) |
| 3 | Tag with commit SHA, never `latest` | `tags: …:${{ github.sha }}`, deploy refuses non-SHA refs | **Verified live** — GHCR tags are SHAs only (Phase 4) |
| 4 | Production environment with manual approval | `environment: production` in `deploy.yml`; SETUP §4.2 | **Verified live** — reviewer required, main only; approval screenshot (Phase 4) |
| 5 | OIDC; role limited to repo and this deployment | trust `sub` = this repository's `production` environment (immutable subject with owner/repo IDs, via `OidcSubjectOverride`); policy: SendCommand to one instance + AWS-RunShellScript | **Verified live** — 0 repository secrets (Phase 4) |
| 6 | Deploy through Systems Manager | `.github/scripts/ssm-deploy.sh` (`ssm send-command`) | **Verified live** (Phase 4) |
| 7 | Verify; on failure restore old version and fail the run | `deploy.sh verify` / `restore_previous`, exit 1 → SSM Failed → job fails | **Verified live** — Drill 2 run 52966608654 red, rolled back (Phase 4) |
| 8 | Never two deployments at once | job `concurrency: production-deploy` + `flock` on the server | **Built + verified** (flock seen in runs) |
| ✓ | Merge goes live hands-off; bad release auto-reverts; which commit runs | deploy summary, `deploy.sh --status`, image label | **Verified live** — success run, approval, rollback run, trust subject (Phase 4) |

## Phase 5 — DevSecOps (15)

| # | Requirement | Where | Status |
|---|---|---|---|
| 1 | Scan secrets, code, deps, Dockerfile lint, image | jobs `secret-scan` (gitleaks), `sast` (bandit), `dependency-scan` (Trivy fs + pip-audit), `dockerfile-lint` (hadolint), `image-scan` (Trivy) | **Verified live** — all gates pass on every PR (Phase 5) |
| 2 | Write down block vs warn | `docs/SECURITY.md` | **Built** (Phase 5) |
| 3 | SBOM with each release | SPDX + CycloneDX artifact + GitHub release asset (`release.yml`) | **Verified live** — SBOMs on every release (Phase 5) |
| 4 | Pin third-party actions to full SHA | every `uses:` pinned (actionlint clean); scanners pinned + SHA-256 | **Verified** (Phase 5) |
| 5 | Least permissions per job | `permissions: {}` default + per-job table in SECURITY.md | **Verified** (Phase 5) |
| 6 | Risk register (finding, severity, decision, reason, owner, review date) | `docs/RISK_REGISTER.md` (12 entries, real scan numbers) | **Built** (section 3) |
| ✓ | Fake token in recognised format blocked | `.gitleaks.toml` Groq rule + `scripts/make-fake-token.sh`, SETUP §5 | **Verified live** — PR #8 blocked (Phase 5) |
| ✓ | Every HIGH/CRITICAL fixed or registered | 0 CRITICAL; 54 HIGH unfixed OS CVEs → RR-1 | **Verified** |

## Phase 6 — Production incidents (15)

| Drill | Where | Status |
|---|---|---|
| Healthy but broken | `docs/INCIDENTS.md` §1; `skip_llm_check` input; `deploy.sh --check-llm` | **Done live** — ≈11 min; deep check then rolled back in 11 s |
| Bad release | §2; rollback | **Done live** — automatic rollback in 10 s |
| Key exposed | §3; RUNBOOK §3 (rotate, redeploy same SHA) | **Done live** — new key live in 17 min, same image |
| Server trouble | §4; `--restart always`, docker enabled at boot, CloudWatch alarms (instance → reboot, system → recover) | **Done live** — reboot back in 97 s; alarm e-mail path tested |
| Report per drill | `docs/INCIDENTS.md` | **Done** — all four reports filled with live results |

## Submission

| Item | Where | Status |
|---|---|---|
| PPT `FDE_<YourName>_Summary.pptx`, 7 slides | submitted separately (not committed) | **Done** |
| PDF `FDE_<YourName>_Report.pdf`, 7 sections, step format | submitted separately (not committed) | **Done** |
| README explains deploy and roll back, with the fork link | `README.md` | Built |
| No keys, tokens or private account details | gitleaks clean; no account IDs/emails in files | **Verified** — account number masked in every screenshot |
| After review: delete AWS resources, parameter, Groq key; send proof | SETUP "Stop costs / clean up" | after the review |

## Be ready to answer

All five phase questions are answered in `docs/ANSWERS.md` (Trivy incident
checked against advisory GHSA-69fq-xp46-6x23).
