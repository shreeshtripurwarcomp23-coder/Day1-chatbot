# Risk register

Findings and risks that are **not fixed**, with a decision. Every HIGH or
CRITICAL scanner finding is either fixed or listed here. Review each row on its
review date; update it with the latest scan results before the review.

| ID | Finding / risk | Severity | Decision | Reason | Owner | Review date |
|---|---|---|---|---|---|---|
| RR-1 | 54 HIGH OS CVEs in the `python:3.12-slim-trixie` base image, all with Debian status *affected* / *fix_deferred* and **no fixed version** (e.g. util-linux CVE-2026-76642/78408/78409/78410, sqlite CVE-2026-119373…154740, glibc CVE-2026-146838, ncurses CVE-2025-69720, systemd CVE-2026-16742, dpkg CVE-2026-91094, perl-base CVE-2026-9538, libacl1 CVE-2026-54369). 0 CRITICAL. | High | Accept (monitor) | No fixed version exists; packages are not reachable from the app's network path; image is rebuilt on every merge and Dependabot proposes new base digests weekly. Blocks automatically once a fix is released (`--ignore-unfixed`). | Shreesh | 2027-02-01 |
| RR-2 | The app has no login; anyone who can reach port 8501 can use the Groq quota | High | Mitigate (accepted for now) | Security group allows one /32 only. Before real users: put it behind an ALB with Cognito/SSO or an internal VPN. | Shreesh | 2027-01-31 |
| RR-3 | Plain HTTP on port 8501 (no TLS) | Medium | Accept (short term) | Traffic only from one trusted IP; no credentials are typed into the app. Fix with ALB + ACM certificate before real users. | Shreesh | 2027-01-31 |
| RR-4 | `docker inspect` on the server shows the key in the container environment | Medium | Accept | The app (not to be changed) reads the key from an environment variable. Only root on the instance can run `docker inspect`; there is no SSH, Session Manager access is IAM-controlled and logged. | Shreesh | 2027-03-01 |
| RR-5 | Single EC2 instance in one AZ; a deploy restarts the container (≈30–60 s downtime) | Medium | Accept | Internal staff tool, cost limit. Status-check alarms reboot/recover the instance. Before real users: ASG of 2 behind an ALB, blue/green. | Shreesh | 2027-03-01 |
| RR-6 | Public GHCR package (anyone can pull the image) | Low | Accept | Image contains no secrets (Trivy secret scan, `.dockerignore` allow-list); app code is already public in the fork. Avoids storing a registry token on the server. | Shreesh | 2027-03-01 |
| RR-7 | Deployment branch protection relies on GitHub environment settings (OIDC subject has no branch for environment jobs) | Medium | Mitigate | Environment `production` allows only `main` and requires a reviewer; the role trusts only this repo's `production` environment. | Shreesh | 2027-02-01 |
| RR-8 | `kms:Decrypt` on the instance role is scoped to `key/*` (not the key ARN) to avoid a CloudFormation circular reference | Low | Accept | The KMS key policy of `alias/shopease-groq` is the real boundary; other keys' policies do not grant this role. Condition `kms:ViaService = ssm`. | Shreesh | 2027-03-01 |
| RR-9 | No deep (LLM) health check after deployment time; a key revoked by Groq later is only seen when a user asks | Medium | Mitigate (planned) | `deploy.sh --check-llm` exists and runs on every deploy. Next: a 5-minute systemd timer that runs it and publishes a CloudWatch metric + alarm. | Shreesh | 2027-02-01 |
| RR-10 | PR refs keep the commit with the made-up test token (`refs/pull/<n>/head`) | Info | Accept | The token is random and was never issued by Groq; it proves the gate works. | Shreesh | 2027-03-01 |
| RR-11 | Pillow 13.0.0 CVE-2026-137940 (denial of service through integer overflow in `ImageMath` division), pulled in by Streamlit; no fixed version yet | Medium | Accept (monitor) | The app never calls `ImageMath` or processes user-uploaded images; Dependabot/Trivy will show the fix as soon as it is released. | Shreesh | 2027-02-01 |
| RR-12 | The AWS managed policy `AmazonSSMManagedInstanceCore` on the instance role also allows `ssm:GetParameter(s)` on `*`, so the server could read other (non-encrypted) parameters in the account/region | Low | Accept | No other parameters exist in this account/region; SecureStrings of other KMS keys stay unreadable. Managed policy kept because Session Manager and Run Command depend on it. Before real users: replace with a custom minimal policy (ssm:UpdateInstanceInformation, ssmmessages:*, ec2messages:*). | Shreesh | 2027-03-01 |

## Scanner results at submission

Image and dependency rows: latest `Release` run 53094869852 (1 January 2027,
image `685c9e3`, Actions → run → `build-scan-push` → "Scan image - full
report"). Code, Dockerfile and history rows: the PR checks, green on every
merged PR (latest: PR #12, the same code).

| Scanner | CRITICAL | HIGH | MEDIUM | LOW | Unknown | Blocking findings |
|---|---|---|---|---|---|---|
| Trivy image (OS + Python) | 0 | 54 (0 fixable, RR-1) | 107 | 71 | 23 | **0** |
| Trivy dependencies (44 locked packages) | 0 | 0 | 1 (RR-11) | 0 | 0 | **0** |
| Trivy secret scan (image) | — | — | — | — | — | **0** |
| bandit | — | 0 | 0 | 0 | — | **0** |
| hadolint (`Dockerfile`) | — | — | — | — | — | **0** |
| gitleaks (full history + working tree) | — | — | — | — | — | **0** |
