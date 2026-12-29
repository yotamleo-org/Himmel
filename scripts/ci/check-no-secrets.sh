#!/usr/bin/env bash
# scripts/ci/check-no-secrets.sh — assert no GitHub Actions secret interpolation
# leaks into workflow files.
#
# Greps .github/workflows/ (or $1) for ${{ secrets.* }} patterns.
# If any match is found, prints the offending lines and exits 1.
# Six lines are allowed, each in one named file: the `allowed` list below (the scheduled Snyk
# scan, the Socket dependency scan, and the nightly model checks and live Jira suite, which run
# from main only). Every other match still fails.
# If the scan directory does not exist, exits 0 (nothing to leak).
#
# Usage:
#   check-no-secrets.sh [scan-dir]   # default: .github/workflows
#
# Exit codes:
#   0 — no secret interpolation found (or scan dir absent)
#   1 — at least one match found
set -uo pipefail

scan="${1:-.github/workflows}"

if [ ! -d "$scan" ]; then
  exit 0
fi

matches=$(grep -rnE '\$\{\{[^}]*secrets\.' \
  --include='*.yml' --include='*.yaml' \
  "$scan" 2>/dev/null || true)

# shellcheck disable=SC2016  # single quotes intentional: a literal interpolation
allowed=(
  'snyk-weekly.yml|SNYK_TOKEN: ${{ secrets.SNYK_TOKEN }}'
  'socket-scan.yml|SOCKET_DEV_API_KEY: ${{ secrets.SOCKET_DEV_API_KEY }}'
  'model-nightly.yml|OPENROUTER_TEST_API_KEY: ${{ secrets.OPENROUTER_TEST_API_KEY }}'
  'jira-live.yml|JIRA_BASE_URL: ${{ secrets.JIRA_BASE_URL }}'
  'jira-live.yml|JIRA_EMAIL: ${{ secrets.JIRA_EMAIL }}'
  'jira-live.yml|JIRA_API_TOKEN: ${{ secrets.JIRA_API_TOKEN }}'
)
kept=""
while IFS= read -r m; do
  [ -n "$m" ] || continue
  ok=0
  for pair in "${allowed[@]}"; do
    allowed_file="${pair%%|*}"
    allowed_text="${pair#*|}"
    case "$m" in
      "${scan%/}/$allowed_file:"*)
        rest="${m#"${scan%/}/$allowed_file:"}"
        if [[ "$rest" =~ ^[0-9]+:[[:space:]]*(.*[^[:space:]])[[:space:]]*$ ]] \
          && [ "${BASH_REMATCH[1]}" = "$allowed_text" ]; then
          ok=1
        fi
        ;;
    esac
  done
  [ "$ok" -eq 1 ] && continue
  kept+="$m"$'\n'
done <<< "$matches"
matches="${kept%$'\n'}"

if [ -n "$matches" ]; then
  printf 'ERROR: secret interpolation found in workflow files:\n'
  printf '%s\n' "$matches"
  exit 1
fi

exit 0
