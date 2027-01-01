#!/usr/bin/env bash
# scripts/cr/pr-check-step0.sh - /pr-check step 0 as one no-argument script, so the runbook runs one bare literal.
set -uo pipefail

if himmel_repo=$(printenv HIMMEL_REPO | grep .); then
    exec bash "$himmel_repo/scripts/cr/pr-check-context.sh"
else
    echo "pr-check: HIMMEL_REPO is unset or empty — cannot locate himmel from a trusted source outside the repo under review; adopt/setup wires it into settings.json env, or export it non-empty in your launching shell, then re-run" >&2
    exit 2
fi
