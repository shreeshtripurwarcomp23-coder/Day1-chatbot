#!/usr/bin/env bash
# Phase 1 evidence - run on Linux/WSL from the repository root WHILE the app is
# running in another terminal (source .venv/bin/activate && streamlit run app.py).
#
#   bash scripts/evidence/phase1.sh | tee evidence/phase1.txt
#
# Prints commands with their output. Never prints the content of .env.
set -uo pipefail
cd "$(dirname "$0")/../.." || exit 1

run() { echo; echo "\$ $1"; eval "$1"; }   # prints a command, then runs it

echo "=== Phase 1 evidence - $(date -u +%FT%TZ) on $(uname -srm) ==="

echo; echo "## 1. Python virtual environment"
run 'ls -d .venv && .venv/bin/python --version'
run '.venv/bin/pip list 2>/dev/null | grep -Ei "^(streamlit|groq|python-dotenv) "'

echo; echo "## 2. .env readable only by me, and ignored by Git"
run 'stat -c "%A %a %U:%G %n" .env'
run 'git check-ignore -v .env'
run 'git status --short --ignored .env'
run 'git ls-files --error-unmatch .env 2>&1 || echo ".env is NOT tracked by Git"'

echo; echo "## 3. Process ID, port, memory use and user"
pid=$(pgrep -f "streamlit run app.py" | head -1)
run "echo PID=$pid"
run "ps -o pid,user,%cpu,%mem,rss,vsz,etime,cmd -p $pid"
run "ss -ltnp 2>/dev/null | grep -E ':8501\\b' || sudo ss -ltnp | grep -E ':8501\\b'"
run "grep -E 'VmRSS|VmHWM' /proc/$pid/status"

echo; echo "## 4. Health endpoint from a terminal"
run 'curl -sS -i http://localhost:8501/_stcore/health'

echo; echo "## 5/6. Branches and commit messages"
run 'git branch -a'
run 'git log --oneline --graph --decorate -15'

echo; echo "## Full Git history has no key"
run 'git log --all -p | grep -cE "gsk_[A-Za-z0-9]{20,}" || true'
if command -v gitleaks >/dev/null; then
  run 'gitleaks git --config .gitleaks.toml --redact --exit-code 1 . && echo "gitleaks: no leaks found"'
else
  echo "(install gitleaks for a full scan: the CI job secret-scan also scans the full history)"
fi

echo; echo "## Rejected direct push to main (run separately):"
echo '  git switch main && git commit --allow-empty -m "test: direct push" && git push origin main'
echo '  -> expected: "remote: error: GH006: Protected branch update failed" / "rejected"'
echo '  then undo locally: git reset --hard origin/main'
