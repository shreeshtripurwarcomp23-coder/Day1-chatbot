# ShopEase Assistant — Groq chatbot, shipped to AWS

A small Streamlit chat page that answers ShopEase staff questions with a Groq
model (`openai/gpt-oss-20b`). This fork takes it from "runs on a laptop" to a
hardened container on EC2 that is released through a gated pipeline, with
automatic rollback. The Python code (`app.py`, `llm_client.py`) is unchanged.

```
PR ──► CI checks (6) ──► merge ──► build ─ scan ─ push ghcr.io/…:<sha> ─ SBOM
                                         └─► approval ─► OIDC ─► SSM ─► EC2: deploy.sh ─► verify ─┬─► live
                                                                                                └─► roll back + red run
Staff (one IP) ──► :8501 ──► EC2 (public subnet, no SSH) ──► container ──► Groq API
```

| What the client asked for | How |
|---|---|
| "Our API key must never leak." | `.env` mode 600 + ignored; key only at run time; Parameter Store SecureString with a KMS key only the server role can decrypt; gitleaks on full history + Trivy secret scan |
| "Release changes without anyone logging in to the server." | merge → GitHub Actions → OIDC → Systems Manager Run Command; no SSH port, no key pair, no AWS keys in GitHub |
| "If a release is bad, the old version should come back." | `deploy.sh` verifies on the server and restores the previous container automatically; manual rollback = redeploy any SHA |
| "If you are on leave, someone else must be able to run this." | everything is code (CloudFormation, scripts, workflows) + [SETUP](docs/SETUP.md) and [RUNBOOK](docs/RUNBOOK.md) |

**Fork:** <https://github.com/shreeshtripurwarcomp23-coder/Day1-chatbot>
(upstream: <https://github.com/RajanChettri/Day1-chatbot>)

## Run it locally

```bash
python3 -m venv .venv && source .venv/bin/activate
pip install -r requirements.txt
cp .env.example .env && chmod 600 .env     # put your Groq key in .env
streamlit run app.py                       # http://localhost:8501
```

Hardened container (same settings as production):

```bash
GIT_SHA=$(git rev-parse HEAD) docker compose up -d --build
docker compose ps                          # (healthy)
```

## Deploy

1. Create a branch, commit, push, open a pull request.
2. Wait for the six checks: `python-checks`, `secret-scan`, `sast`,
   `dependency-scan`, `dockerfile-lint`, `image-scan`. `main` accepts nothing else.
3. Merge. The **Release** workflow builds the image, scans it, pushes
   `ghcr.io/<owner>/day1-chatbot:<commit-sha>` (never `latest`) and saves the SBOM.
4. Approve the **production** deployment (Review deployments → Approve).
5. The deploy job runs `deploy/deploy.sh` on the instance through Systems
   Manager and prints the result. Green = live.

Redeploy an existing image (config change, key rotation): **Actions → Deploy →
Run workflow** → `commit_sha` = full SHA → approve.

Which commit is running? The deployment summary, or in Session Manager:
`sudo /opt/shopease/bin/deploy.sh --status`.

## Roll back

- **Automatic:** if the new container does not become healthy, `/_stcore/health`
  or `/` fail, or the Groq model check fails, the script removes it, starts the
  previous container and marks the run as **failed**.
- **Manual:** **Actions → Deploy → Run workflow** with the last good
  `commit_sha` (see Releases), or on the server
  `sudo /opt/shopease/bin/deploy.sh --rollback`. Then revert the bad commit in a PR.

## Rotate the Groq key

New key in Groq → `aws ssm put-parameter --name /shopease/prod/GROQ_API_KEY
--type SecureString --key-id alias/shopease-groq --overwrite …` → redeploy the
running SHA → delete the old key. No code change, no rebuild. Details:
[RUNBOOK §3](docs/RUNBOOK.md#3-rotate-the-groq-key-suspected-leak).

## Repository map

```
app.py, llm_client.py        the app (unchanged)
requirements.txt / .lock     dependencies / exact versions with hashes (used by the image)
Dockerfile                   hardened multi-stage image
Dockerfile.simple            "before" baseline for the size/build-time comparison
.dockerignore                allow-list build context
compose.yaml                 local hardened run (limits, read-only, log rotation)
deploy/bootstrap.sh          idempotent server setup (EC2 user data)
deploy/deploy.sh             on-server deploy, verify, rollback, status
infra/00-budget.yaml         budget alert (create first)
infra/10-network-server.yaml VPC, subnets, IGW, routes, SG, KMS, role, EC2, alarms
infra/20-github-oidc.yaml    GitHub OIDC provider + least-privilege deploy role
.github/workflows/ci.yml     PR checks only
.github/workflows/release.yml  build, scan, push, SBOM, deploy on merge
.github/workflows/deploy.yml   approval, OIDC, SSM deploy (also manual redeploy/rollback)
.github/scripts/             pinned+checksummed scanner install, SSM deploy driver
scripts/                     evidence collection, build measurement, drill helpers
docs/                        setup, network, security policy, risk register, runbook, incidents
```

## Documentation

- [docs/REQUIREMENTS.md](docs/REQUIREMENTS.md) — every requirement of the brief, where it is built, how it is proven
- [docs/SETUP.md](docs/SETUP.md) — rebuild the whole system step by step
- [docs/NETWORK.md](docs/NETWORK.md) — architecture, CIDR plan, routes, security group, IAM
- [docs/SECURITY.md](docs/SECURITY.md) — scans, what blocks and what warns, pipeline supply chain
- [docs/RISK_REGISTER.md](docs/RISK_REGISTER.md) — accepted risks and open findings
- [docs/RUNBOOK.md](docs/RUNBOOK.md) — deploy, roll back, rotate the key, check logs
- [docs/INCIDENTS.md](docs/INCIDENTS.md) — the four production drills
- [docs/ANSWERS.md](docs/ANSWERS.md) — review questions
- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md), [docs/EXPLANATION.md](docs/EXPLANATION.md) — how the app itself works

## Security note

No key, token or password is stored in this repository, its history, the
image or the pipeline logs. Report anything suspicious by opening an issue
without including the secret itself.
