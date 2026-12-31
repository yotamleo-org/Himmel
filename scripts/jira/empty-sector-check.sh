#!/usr/bin/env bash
# empty-sector-check.sh: list the open tickets whose Sector is empty.
# Exit: 0 none is empty, 1 at least one is, 2 usage or CLI error.
set -u

limit=500
while [ $# -gt 0 ]; do
    case "$1" in
        --limit) [ $# -ge 2 ] || { echo "usage: empty-sector-check.sh [--limit N]" >&2; exit 2; }; limit="$2"; shift 2 ;;
        -h|--help) cat <<'USAGE'
List the open tickets whose Sector is empty. Read-only.

Usage: JIRA_PROJECT_KEY=<KEY> empty-sector-check.sh [--limit N]   (default limit: 500)

Prints the rows of `jira list`, then `# empty-sector open=<n>`, or `open>=<n>` when the limit was reached.
Fill the rows in with `jira edit-batch --file <file of key<TAB>sector lines>`.
Needs jira.sectorField configured. JIRA_CLI names another jira CLI than dist/index.js beside this script.
Exit: 0 none is empty, 1 at least one is, 2 a usage or CLI error.
USAGE
            exit 0 ;;
        *) echo "usage: empty-sector-check.sh [--limit N]" >&2; exit 2 ;;
    esac
done
case "$limit" in ''|*[!0-9]*) echo "empty-sector-check: --limit must be a positive integer" >&2; exit 2 ;; esac
[ "$limit" -ge 1 ] || { echo "empty-sector-check: --limit must be a positive integer" >&2; exit 2; }
project="${JIRA_PROJECT_KEY:-}"
[ -n "$project" ] || { echo "empty-sector-check: JIRA_PROJECT_KEY is required" >&2; exit 2; }
cli="${JIRA_CLI:-$(cd "$(dirname "$0")" && pwd)/dist/index.js}"
[ -f "$cli" ] || { echo "empty-sector-check: no jira CLI at $cli (run npm run build, or set JIRA_CLI)" >&2; exit 2; }

rows=$(node "$cli" list --jql "project = $project AND statusCategory != Done AND Sector is EMPTY ORDER BY key" --limit "$limit") \
    || { echo "empty-sector-check: jira list failed" >&2; exit 2; }
n=0
if [ -n "$rows" ]; then
    printf '%s\n' "$rows"
    n=$(printf '%s\n' "$rows" | wc -l | tr -d ' ')
fi
if [ "$n" -ge "$limit" ]; then
    echo "# empty-sector open>=$n (--limit $limit reached, there may be more: raise --limit)"
else
    echo "# empty-sector open=$n"
fi
[ "$n" -eq 0 ]
