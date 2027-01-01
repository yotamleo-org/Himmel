#!/usr/bin/env bash
# JIRA_PROJECT_KEY verify, with an optionality gate.
set -euo pipefail

mode="${1:-optional}"
case "$mode" in
  required|optional) ;;
  -h|--help)
    cat <<'USAGE'
check-jira-key.sh - check that setup can use Jira: JIRA_PROJECT_KEY is set and the tracker is jira.

Usage: check-jira-key.sh [required|optional]     (default: optional)
Exit codes: 0 the key is usable, or optional and Jira is skipped; 1 required but not
usable, or the tracker setting is invalid (also TRACKER=jira without a key, in either mode); 2 usage.
USAGE
    exit 0 ;;
  *) echo "usage: check-jira-key.sh <required|optional>" >&2; exit 2 ;;
esac

# shellcheck source=../lib/project-mode.sh
# shellcheck disable=SC1091
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../lib/project-mode.sh"
tracker=$(project_mode_tracker) || exit 1
if [ "$tracker" = jira ]; then
  echo "  JIRA_PROJECT_KEY=$JIRA_PROJECT_KEY"
  exit 0
fi
note="  (tracker resolved to '$tracker' — scripts/lib/project-mode.sh: TRACKER, git config himmel.tracker, else jira when JIRA_PROJECT_KEY is set)"
if [ "$(JIRA_PROJECT_KEY=X project_mode_tracker)" != jira ]; then
  if [ "$mode" = "required" ]; then
    echo "ERROR: --with-jira needs the jira tracker, but JIRA_PROJECT_KEY is overridden." >&2
    echo "$note" >&2
    exit 1
  fi
  echo "  Skipped: the tracker is not jira, so Jira-dependent steps will be skipped."
  echo "$note"
  exit 0
fi

if [ "$mode" = "required" ]; then
  cat >&2 <<'JIRA_KEY_ERR'
ERROR: JIRA_PROJECT_KEY is not set.

--with-jira requires JIRA_PROJECT_KEY (e.g. ACME, HIMMEL).
There is no hardcoded fallback.

Fix:
  1. Add JIRA_PROJECT_KEY=<your-key> to .env (see .env.example).
  2. Or export it in the shell that launches setup.sh.

Then re-run: bash scripts/setup.sh --with-jira
JIRA_KEY_ERR
  echo "$note" >&2
  exit 1
fi

echo "  Skipped: JIRA_PROJECT_KEY not set (Jira is optional without --with-jira)."
echo "  Jira-dependent steps will be skipped; set JIRA_* in .env and re-run with --with-jira to enable."
echo "$note"
exit 0
