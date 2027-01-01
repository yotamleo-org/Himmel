#!/usr/bin/env bash
# Usage:
#   bash scripts/cr/orphan-check.sh [--branch <branch>]
#   --branch defaults to `git branch --show-current`.
# Exit: 0 check ran (the count is the signal), 2 usage or unresolvable branch, 3 not inside a git repository.
set -uo pipefail
case "${BASH_SOURCE[0]}" in */*) _ah_d="${BASH_SOURCE[0]%/*}" ;; *) _ah_d=. ;; esac
. "$_ah_d/anchor-handoff.sh" || exit 2
case "${1:-}" in
-h|--help)
  cat <<'EOF'
orphan-check.sh: count the phase-A review candidates of a branch that no verdict addresses.
Usage: orphan-check.sh [--branch <branch>]   (default: the current branch)
Prints one "orphan-check: <N> ..." line on stdout and each orphan id on stderr.
Exit: 0 check ran (N is the signal, not the exit status), 2 this help, usage error,
unresolvable branch, or a refused anchor hand-off, 3 not inside a git repository.
EOF
  exit 2 ;;
esac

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
