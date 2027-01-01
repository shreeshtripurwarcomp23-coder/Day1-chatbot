# Production incident drills

All four drills were run on the live system on 31 December 2026 (times in IST).
Each drill has the steps to repeat it, then a report: symptom, how it was
detected, commands and logs in order, root cause, fix and recovery time,
prevention. Recovery time = from the moment the fault was introduced to the
moment the app answered a question again.

---

## Drill 1 — Healthy but broken

**Do:** set `GROQ_MODEL` to a model that does not exist and redeploy.

```bash
# CloudShell
aws ssm put-parameter --name /shopease/prod/GROQ_MODEL --type String \
  --value openai/model-that-does-not-exist --overwrite
```

Actions → **Deploy** → `commit_sha` = running SHA, tick **skip_llm_check** (this
reproduces the situation *before* the deep check existed) → approve.

**What you will see:** the run is green. `docker ps` shows `(healthy)`,
`curl localhost:8501/_stcore/health` returns `ok`, the page loads and shows
`model: openai/model-that-does-not-exist` — but every question returns
*"Sorry, something went wrong…"* with `NotFoundError: Error code: 404 … model_not_found`.

**Why the health check still passes:** `/_stcore/health` is answered by
Streamlit's own web server. It proves the Python process and the web server are
up. It never calls Groq — the model is only used when a user sends a question,
and `llm_client.ask_llm` catches the error and returns a friendly message
instead of crashing. So the container is alive (liveness) but cannot do its job
(readiness / correctness).

**A check that catches it:**

```bash
sudo /opt/shopease/bin/deploy.sh --check-llm
# LLM check FAILED: model 'openai/model-that-does-not-exist' is not available with this key
```

`--check-llm` lists the models Groq offers for the running container's real key
(`Groq().models.list()`) and checks that `$GROQ_MODEL` is among them (no tokens used).
`models.retrieve()` is not used: it puts the slash of `openai/...` unencoded into the
URL path and gets a 404 even for a valid model - found on the first live deploy.

**Fix:** set the parameter back to `openai/gpt-oss-20b` and redeploy (normal
deploy, no tick) → green, chat answers again.

**Prove the check now blocks the fault:** set the bad model again and run a
normal deploy (no tick). The check runs on **every deploy**: it fails, the new
container is removed, the previous container (started with the valid model in
the fix step) comes back, and the run is red. Finally set the parameter back to
`openai/gpt-oss-20b` so the next deploy uses the right model.

**Report**

| Field | What happened |
|---|---|
| Symptom | 13:34 IST: the page loads and health says `ok`, but every chat answer is "Sorry, something went wrong" |
| Detected by | a person asking a question; `docker ps` = healthy and `/_stcore/health` = ok, so only `deploy.sh --check-llm` showed it (`model ... is not available with this key`) |
| Commands / logs in order | `sudo docker ps` → healthy · `curl -s localhost:8501/_stcore/health` → ok · `sudo /opt/shopease/bin/deploy.sh --check-llm` → FAILED · Parameter Store `/shopease/prod/GROQ_MODEL` showed `openai/model-that-does-not-exist` |
| Root cause | a wrong value for `GROQ_MODEL` in Parameter Store (set 13:30 IST); deployed with the LLM check skipped (run 52927837958), so nothing blocked it |
| Fix and recovery time | model set back to `openai/gpt-oss-20b`, Deploy same SHA (run 52928823263, LLM check OK); live again 13:40:52 IST → **about 11 min**. Proof the check blocks it: bad model + normal Deploy (run 52929480053) → red, `ROLLBACK complete` in 11 s |
| Prevention | deep check on every deploy (done); periodic check → CloudWatch alarm (RR-9); validate the parameter value against `models.list()` before saving it |

---

## Drill 2 — Bad release (automatic rollback)

**Do:** merge a Dockerfile change that stops the app from starting. A realistic
typo — on a branch:

```dockerfile
CMD ["streamlit", "run", "ap.py"]
```

```bash
git switch -c fix/dockerfile-cmd && git commit -am "chore(container): tidy CMD" \
  && git push -u origin fix/dockerfile-cmd && gh pr create --fill
```

The PR checks pass (they lint, scan and build the image; they do not start the
container). Merge → approve the deployment.

**What you will see** in `deploy-production`: the new container starts, Streamlit
exits with `Error: Invalid value: File does not exist: ap.py`, Docker restarts it,
it never becomes healthy → `FAILED: new version did not pass verification` → last
log lines → `ROLLBACK: restarting the previous container` →
`ROLLBACK complete: running ghcr.io/...:<previous sha>` → the run is **red**.
The app stayed on the last good version (≈ 1–3 minutes of downtime during the attempt).

**Evidence:** the red run, the server output, `deploy.sh --status` (previous
commit), `history.log` line `FAILED_ROLLED_BACK`.

**Fix forward:** `git revert <bad sha>` in a new PR → merge → approve.

**Report**

| Field | What happened |
|---|---|
| Symptom | none for users: the release run turned red; the site kept answering |
| Detected by | `deploy.sh` on the server: the new container never became healthy (`File does not exist: ap.py`). All 6 PR checks had passed (PR #10) |
| Commands / logs in order | Release run 52966608654 → deploy job log: `unhealthy after 20s` → `FAILED: new version did not pass verification` → `ROLLBACK: restarting the previous container` → `ROLLBACK complete: running …:952ab8f` |
| Root cause | a one-letter typo in the Dockerfile `CMD` (`ap.py`); CI builds and scans the image but never starts it |
| Fix and recovery time | automatic rollback **10 s** after detection (18:26:46 → 18:26:56 IST), no human action. Fix forward: `git revert` in PR #11 → Release run 52969540839 green, `4f67900` live 18:37:21 IST |
| Prevention | add a "container starts and becomes healthy" job to PR checks (`docker run` + wait for `healthy`) so this is blocked before merge |

---

## Drill 3 — Key exposed

**Do:** assume the Groq key leaked. Follow [RUNBOOK.md §3](RUNBOOK.md#3-rotate-the-groq-key-suspected-leak):
create a new key → `put-parameter --overwrite` → **Deploy** the *same* commit SHA
→ delete the old key in Groq.

**Show:** a new key in use with no code change and no image rebuild —

- the Deploy run used an existing image (same SHA as before, no `Release` run),
- `aws ssm get-parameter --name /shopease/prod/GROQ_API_KEY --query Parameter.Version`
  went up by one (do not decrypt it),
- `deploy.sh --check-llm` → OK, and a chat question works,
- the old key shows as deleted in the Groq console (a test with the old key would fail).

**Report**

| Field | What happened |
|---|---|
| Symptom | none visible: a leak is assumed (18:42 IST); the risk is someone else using the key |
| Detected by | report of a leak (drill); in real life gitleaks on a PR, GitHub push protection, or Groq usage that is not ours |
| Commands / logs in order | Groq console: create `shopease-prod-2` → AWS console: edit SecureString `/shopease/prod/GROQ_API_KEY` (KMS `alias/shopease-groq`) → **Version 2** → Deploy run 52972968662 with the same SHA `4f67900` (no Release, no rebuild): `LLM check OK` → chat works → Groq console: delete the old key → chat still works |
| Root cause | (drill) a key that has been seen by someone else |
| Fix and recovery time | old key dead 18:53 IST (**11 min**), new key live in the app 18:59:06 IST (**17 min**). The old key was deleted before the redeploy, so chat failed for ~6 min: the no-downtime order is Deploy → check chat → delete old key; deleting first is right only if the key is being abused |
| Prevention | key only in Parameter Store (KMS, instance role only); gitleaks on every PR; GitHub push protection; Groq spend limits; rotate every 90 days |

---

## Drill 4 — Server trouble

**Do (Session Manager):**

```bash
sudo docker stop shopease          # step 1: stop the container
sudo docker ps -a                  # Exited (0) ... it stays down
# wait 2 minutes: nothing brings it back
sudo reboot                        # step 2: reboot the instance
```

After 1–2 minutes, open a new Session Manager session:

```bash
uptime; sudo docker ps; sudo /opt/shopease/bin/deploy.sh --status; curl -s localhost:8501/_stcore/health
```

**What recovers by itself and what does not**

| Thing | After `docker stop` | After reboot |
|---|---|---|
| Container | **does not** come back — a restart policy never overrides a manual stop | **comes back**: Docker is enabled at boot and the policy is `always` |
| Docker daemon, SSM agent | — | come back (systemd units enabled by bootstrap) |
| Public IP | unchanged | **unchanged** on reboot (it changes only on stop/start) |
| Chat history of open browser sessions | lost (kept in Streamlit memory) | lost |
| CloudWatch alarm | **does not fire** — the instance is fine, only the app is down | fires only if the OS itself fails its status check |

(With `--restart unless-stopped` the container would stay down even after the
reboot — the reason this project uses `always` on the server.)

**CloudWatch alarm for a failed instance status check:** `shopease-instance-status-check-failed`
(`StatusCheckFailed_Instance ≥ 1` for 2 × 1 minute → SNS e-mail + automatic
**reboot**), plus `shopease-system-status-check-failed` (→ e-mail + **recover**).
Test the notification path. **Simplest, and what was used** (works in the console, no CLI, no side effects): SNS → Topics → `shopease-alarms` → check the e-mail subscription is *Confirmed* → **Publish message** → the e-mail arrives.

With the CLI, forcing the alarm also tests the alarm itself — but note that `set-alarm-state` runs the alarm's actions, so this one **also reboots the instance** (about 1–2 minutes down):

```bash
aws cloudwatch set-alarm-state --alarm-name shopease-instance-status-check-failed \
  --state-value ALARM --state-reason "Drill 4 test"
# -> e-mail arrives, the instance reboots; the alarm returns to OK at the next evaluation
aws cloudwatch describe-alarm-history --alarm-name shopease-instance-status-check-failed \
  --history-item-type StateUpdate --max-items 5
```

**Report**

| Field | What happened |
|---|---|
| Symptom | A: site does not load after `docker stop`; B: site down for 97 s during the reboot |
| Detected by | browser and an outside health check every 5 s (DOWN 19:24:12, ok 19:25:49 IST). **No CloudWatch alarm fired** — the status checks watch the instance, not the app |
| Commands / logs in order | `sudo docker stop shopease` → `docker ps -a` = Exited, stays down → `sudo reboot` → new Session Manager session: `uptime` (up 1 min), `docker ps` (Up, healthy), `deploy.sh --status` (same commit `4f67900`), health `ok`. Alarm path: SNS `shopease-alarms` → Publish message → e-mail arrived 19:31 IST |
| Root cause | A: a manual stop (a restart policy never overrides it); B: a planned reboot |
| Fix and recovery time | A: needs a person (`docker start shopease` or a Deploy). B: automatic, **97 s**, same container, same public IP (Docker enabled at boot + `restart=always`) |
| Prevention | app-level alarm (gap: a stopped container triggers nothing) — e.g. the periodic `--check-llm` / health check publishing a CloudWatch metric (RR-9); Elastic IP if the address must survive stop/start |
