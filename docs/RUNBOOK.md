# Runbook — ShopEase Assistant

For whoever is on duty. No SSH and no AWS keys needed: use the GitHub Actions
UI and the AWS console (Session Manager / CloudShell).

| Item | Where |
|---|---|
| App | `http://<PublicIp>:8501` (repository variable `APP_URL`), allowed IP only |
| Server | EC2 `shopease-app`, stack `shopease-prod`, region in variable `AWS_REGION` |
| Image | `ghcr.io/<owner>/day1-chatbot:<commit-sha>` |
| Secret | Parameter Store `/shopease/prod/GROQ_API_KEY` (SecureString), model in `/shopease/prod/GROQ_MODEL` |
| Alarms | `shopease-instance-status-check-failed`, `shopease-system-status-check-failed` → SNS `shopease-alarms` |
| Server state | `/opt/shopease/state/{current_image,previous_image,history.log}` |

## 1. Deploy

1. Open a PR → wait for the 6 checks → merge.
2. Actions → **Release** run → after `build-scan-push`, click **Review deployments**
   → `production` → **Approve and deploy**.
3. The `deploy-production` job shows the server output and ends green with
   `SUCCESS: ghcr.io/...:<sha> is live`. If it ends red, the old version was
   restored automatically (see "Rollback" below to confirm).

Redeploy an existing image without a build (config change, key rotation):
Actions → **Deploy** → *Run workflow* (branch `main`) → `commit_sha` = the full SHA → approve.

## 2. Roll back

**Automatic:** if the new container is not healthy, does not answer
`/_stcore/health` and `/`, or the Groq model check fails, `deploy.sh` deletes it,
starts the previous container again and fails the run.

**Manual (a release is live but bad):**

- Preferred: Actions → **Deploy** → *Run workflow* → `commit_sha` = last good SHA
  (Releases page or `history.log` lists them) → approve.
- From the server (Session Manager): `sudo /opt/shopease/bin/deploy.sh --rollback`
  (goes back to `previous_image`).
- Then fix forward with a PR (revert the bad commit: `git revert <sha>`).

## 3. Rotate the Groq key (suspected leak)

No code change, no image rebuild.

1. Groq console → API Keys → **Create API Key** (new key).
2. CloudShell:
   ```bash
   read -rsp "New Groq key: " K; echo
   aws ssm put-parameter --name /shopease/prod/GROQ_API_KEY --type SecureString \
     --key-id alias/shopease-groq --value "$K" --overwrite; unset K
   ```
3. Actions → **Deploy** → `commit_sha` = the running SHA → approve. The new
   container reads the new parameter version; the deploy's Groq check proves it works.
4. Groq console → **delete the old key** (now it is useless to anyone who has it).
5. Check: `sudo /opt/shopease/bin/deploy.sh --check-llm` → `LLM check OK`.
6. Look for misuse: Groq usage dashboard; GitHub/CloudTrail for where it leaked.

## 4. Check logs and state

Session Manager on `shopease-app`, then:

```bash
sudo /opt/shopease/bin/deploy.sh --status         # image, commit, health, restarts
docker ps -a                                      # (needs sudo) container states
sudo docker logs --tail 100 shopease              # app logs (rotated: 3 x 10 MB)
sudo docker inspect shopease --format '{{json .State.Health}}' | jq   # health-check history
sudo tail -20 /opt/shopease/state/history.log     # deployments (SUCCESS / FAILED_ROLLED_BACK)
sudo /opt/shopease/bin/deploy.sh --check-llm      # does the key + model work right now?
curl -s localhost:8501/_stcore/health; echo       # ok
free -m; df -h /; uptime                          # memory, disk, load
sudo journalctl -u docker --since "1 hour ago"    # Docker daemon
sudo tail -50 /var/log/shopease-bootstrap.log     # server setup
```

Pipeline side: Actions → run → job logs; SSM: Systems Manager → Run Command →
Command history (every deploy has the comment `shopease deploy <sha> run <id>`).

## 5. Common faults

| Symptom | First checks | Usual fix |
|---|---|---|
| Page does not open | Your IP changed? (`curl checkip.amazonaws.com` vs security group) · instance running? · `deploy.sh --status` | update `AllowedIp` stack parameter; start instance; redeploy |
| Page opens, answers fail | `deploy.sh --check-llm`, `docker logs` | wrong model → fix `/shopease/prod/GROQ_MODEL` + redeploy; bad key → rotate (3) |
| Deploy job: "SSM agent is not online" | instance state, Fleet Manager | start the instance; reboot |
| Deploy job: pull fails | GHCR package public? tag exists? | make package public; deploy an existing SHA |
| Deploy job: OIDC "Not authorized to perform sts:AssumeRoleWithWebIdentity" | Settings → Actions → OIDC subject vs role trust | update `OidcSubjectOverride` in stack `shopease-github-oidc` |
| Alarm e-mail: instance status check failed | EC2 → Status checks, System log | alarm reboots automatically; if it repeats: stop/start (new public IP) |
| Instance replaced / new server | — | redeploy stack or run `deploy/bootstrap.sh`, then **Deploy** a known SHA |

## 6. Costs

Stop the instance when nobody works (`aws ec2 stop-instances`); the public IP changes
on start. Budget `shopease-monthly` mails at 50 %, 80 % and forecast 100 %.
