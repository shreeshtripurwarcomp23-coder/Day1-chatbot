#!/usr/bin/env bash
# Phase 5 test: print a MADE-UP token in the recognised Groq key format
# (gsk_ + 52 letters/digits). It is random and was never issued by Groq,
# so it is not a real key. Use it ONLY on a throw-away test branch:
#
#   git switch -c test/fake-token-blocked
#   echo "GROQ_API_KEY=$(bash scripts/make-fake-token.sh)" > leaked-config.txt
#   git add leaked-config.txt && git commit -m "test: fake token must be blocked"
#   git push -u origin test/fake-token-blocked   # then open a PR -> secret-scan fails
#
# If GitHub push protection stops the push first, that is a second layer
# working; choose "It's used in tests" to let CI show its own block.
# Afterwards: close the PR without merging and delete the branch.
set -euo pipefail
printf 'gsk_%s\n' "$(LC_ALL=C tr -dc 'A-Za-z0-9' </dev/urandom | head -c 52)"
