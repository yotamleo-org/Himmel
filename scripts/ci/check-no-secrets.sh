#!/usr/bin/env bash
# scripts/ci/check-no-secrets.sh — assert no GitHub Actions secret interpolation
# leaks into workflow files.
# Exit: 0 none found or no scan dir, 1 matches found, 2 help.
set -uo pipefail
case "${1:-}" in
-h|--help)
  cat <<'EOF'
check-no-secrets.sh: no workflow file interpolates a GitHub Actions secret, except the listed lines.
Usage: check-no-secrets.sh [scan-dir]    (default: .github/workflows)
The allowed lines, each tied to one file, are in the script's `allowed` list.
Exit: 0 none found (also when the directory or a file cannot be read), 1 matches printed, 2 this help.
EOF
  exit 2 ;;
esac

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
