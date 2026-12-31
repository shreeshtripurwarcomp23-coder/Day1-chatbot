# Security gates — what blocks and what warns

Every pull request runs five kinds of scans (`.github/workflows/ci.yml`). The
release workflow scans the image again before it is pushed (new CVEs appear
every day). A blocking finding fails the check, and branch protection then
stops the merge, or stops the push to GHCR.

| # | Scan | Tool (pinned) | Job | BLOCKS the release | Only WARNS |
|---|---|---|---|---|---|
| 1 | Secrets | gitleaks 8.30.1, full Git history, built-in rules + Groq rule (`.gitleaks.toml`) | `secret-scan` | **any** finding | — |
| 1b | Secrets in the image | Trivy secret scanner + `docker history` check | `image-scan`, release | **any** finding | — |
| 2 | Code (SAST) | bandit 1.9.4 | `sast` | severity **HIGH** (confidence ≥ medium) | LOW / MEDIUM (full report printed) |
| 3 | Dependencies | Trivy fs on `requirements.lock` (+ pip-audit 2.10.1) | `dependency-scan` | **HIGH / CRITICAL with a fix available** | MEDIUM / LOW, unfixed CVEs, pip-audit findings |
| 4 | Dockerfile lint | hadolint 2.14.0 (`.hadolint.yaml`) | `dockerfile-lint` | **error** and **warning** rules | info / style |
| 5 | Image | Trivy 0.77.0 image scan (OS + Python packages) | `image-scan`, release | **HIGH / CRITICAL with a fix available** | MEDIUM / LOW, HIGH/CRITICAL without a fix yet |

Why "with a fix available": a blocking rule must be something the team can act
on. A HIGH CVE in a Debian package without a patched version cannot be fixed by
us today; it is printed in the report, tracked in the risk register when it
matters, and blocks automatically as soon as a fix exists.

## Exceptions

A blocking finding that cannot be fixed now may be accepted **only** with:

1. a row in [RISK_REGISTER.md](RISK_REGISTER.md) (finding, severity, decision,
   reason, owner, review date), and
2. an entry in `.trivyignore` with the same ID and an `exp:` date — after that
   date the finding blocks again.

Exceptions go through a pull request like any other change.

## Supply chain of the pipeline itself

- **Third-party actions are pinned to a full commit SHA**, with the version in a
  comment (`uses: actions/checkout@3d3c42e5... # v7.0.1`). A tag can be moved; a
  commit SHA cannot. Dependabot proposes SHA updates as reviewed PRs.
- **Scanners are not run through their vendors' actions.** They are downloaded
  from official releases at a fixed version and checked against a SHA-256 stored
  in `.github/scripts/install-tool.sh`. In March 2026 attackers force-pushed 76
  of 77 tags of `aquasecurity/trivy-action` (and all `setup-trivy` tags) to an
  infostealer that dumped runner memory for secrets, and published a malicious
  Trivy v0.69.4 binary (advisory GHSA-69fq-xp46-6x23, CVE-2026-33634). Pipelines
  that used `@v0.x` tags or `version: latest` ran it. Our pinned version +
  checksum would fail instead of running a swapped file.
  The Python scanners (bandit, pip-audit) follow the same rule: they are
  installed with `--require-hashes` from `.github/ci-tools/requirements.txt`
  (every package and dependency pinned with its SHA-256).
- **Least privilege per job:** the workflow default is `permissions: {}`; each job
  asks only for what it needs:

| Job | Permissions |
|---|---|
| all CI jobs | `contents: read` |
| `build-scan-push` | `contents: read`, `packages: write` |
| `publish-release` | `contents: write` (create the release that stores the SBOM) |
| `deploy-production` | `contents: read`, `id-token: write` (OIDC) |

- `persist-credentials: false` on every checkout: the token is not left in `.git/config`.
- **No long-lived cloud keys:** AWS access is OIDC only, limited to this
  repository's `production` environment, which requires approval and only
  accepts `main`.
- **SBOM with each release:** SPDX and CycloneDX files are saved as a workflow
  artifact (90 days) and attached to the GitHub release `release-<sha>`.

## Secrets handling

| Where | Control |
|---|---|
| Laptop | `.env`, mode `600`, ignored by Git (`.gitignore`), never in the build context (`.dockerignore` allow-list) |
| Git history | gitleaks over all commits on every PR |
| Image | key passed only at run time; Trivy secret scan; `docker history` check |
| Pipeline logs | the pipeline never reads the key; the deploy role has no permission to read it |
| Server | Parameter Store SecureString, customer KMS key that only the instance role can decrypt; value only in process environment (`docker run -e NAME`), never on disk or in logs |
| Submission | screenshots of `docker inspect` use `--format` filters (full inspect shows env values) |
