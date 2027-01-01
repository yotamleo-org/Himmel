#!/usr/bin/env bash
# Pre-commit hook: refuse staged changes under graphify-out/, which holds the
# build output of a program and never belongs in a commit. GRAPH_COMMIT_OK=1
# lets one commit through.
# bash 3.2-safe (no mapfile/associative arrays).
set -euo pipefail

if [ "${GRAPH_COMMIT_OK:-}" = "1" ]; then
    exit 0
fi

branch=$(git symbolic-ref --short HEAD 2>/dev/null || echo "")

staged=$(git diff --cached --name-only -- graphify-out/ 2>/dev/null || true)
if [ -z "$staged" ]; then
    exit 0
fi

echo "ERROR: graph-artifact-branch — staged graphify-out/ changes on branch '$branch':" >&2
while IFS= read -r line; do echo "  $line" >&2; done <<< "$staged"
echo "" >&2
echo "graphify-out/ is build output: unstage it, or set GRAPH_COMMIT_OK=1 for this one commit" >&2
echo "" >&2
echo "Commit blocked." >&2
exit 1
