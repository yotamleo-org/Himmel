#!/usr/bin/env bash
# Usage:
#   bash scripts/cr/orphan-check.sh [--branch <branch>]
#   --branch defaults to `git branch --show-current`.
#
# Missing prior input gives a count of zero. Without aggregate verdicts, every prior candidate counts.
#   stdout -- exactly one line: `orphan-check: <N> unaddressed phase-A candidate(s)`
#   stderr -- one line per orphan id (operator diagnostic).
#
# Exit codes:
#   0  check ran (N may be zero or non-zero -- N is the SIGNAL, not the rc)
#   2  usage error / unresolvable branch
#   3  not inside a git repo (cannot resolve --git-common-dir)
set -uo pipefail
case "${BASH_SOURCE[0]}" in */*) _ah_d="${BASH_SOURCE[0]%/*}" ;; *) _ah_d=. ;; esac
. "$_ah_d/anchor-handoff.sh" || exit 2

branch=""
while [ $# -gt 0 ]; do case "$1" in
  --branch)
    [ $# -ge 2 ] || { echo "orphan-check.sh: --branch requires a value" >&2; exit 2; }
    branch="$2"; shift 2 ;;
  *) echo "orphan-check.sh: unknown arg $1" >&2; exit 2 ;;
esac; done

gd=$(git rev-parse --git-common-dir 2>/dev/null) || gd=""
[ -n "$gd" ] || { echo "orphan-check.sh: not a git repository (cannot resolve --git-common-dir) -- refusing." >&2; exit 3; }

[ -n "$branch" ] || branch=$(git branch --show-current 2>/dev/null || true)
[ -n "$branch" ] || { echo "orphan-check.sh: cannot resolve the branch (detached HEAD?) -- pass --branch explicitly." >&2; exit 2; }

prior_file="${gd}/cr-prior-blocking/${branch}"
agg_file="${gd}/cr-aggregate-verdicts/${branch}"

orphan_count=0
if [ -s "$prior_file" ]; then
    orphan_out=$(awk -v agg="$agg_file" '
        BEGIN {
            while ((getline line < agg) > 0)
                if (line ~ /^VERDICT \[/) {
                    id = line
                    sub(/^VERDICT \[/, "", id); sub(/\].*/, "", id)
                    agg_seen[id] = 1
                }
            close(agg)
        }
        /^VERDICT \[/ {
            id = $(0)
            sub(/^VERDICT \[/, "", id); sub(/\].*/, "", id)
            if (!(id in agg_seen)) { print id; n++ }
        }
        END { print "ORPHAN_COUNT=" n + 0 }
    ' "$prior_file" 2>/dev/null) || orphan_out=""
    orphan_count=$(printf '%s\n' "$orphan_out" | awk -F'=' '/^ORPHAN_COUNT=/{print $(2); exit}')
    case "$orphan_count" in ''|*[!0-9]*) orphan_count=0 ;; esac
    printf '%s\n' "$orphan_out" | while read -r oline; do
        case "$oline" in
            ORPHAN_COUNT=*) ;;
            ?*) echo "orphan phase-A candidate: $oline -- no matching aggregate VERDICT line; treating as unaddressed (fail-closed)" >&2 ;;
        esac
    done
fi
echo "orphan-check: $orphan_count unaddressed phase-A candidate(s)"
