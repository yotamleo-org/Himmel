#!/usr/bin/env bash
# selector: tree-scan
# Promise: every whole-tree scan is named in final-check-scans.txt, as run by the final check or as too long for it.
set -uo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd) || exit 1
list=$root/scripts/ci/final-check-scans.txt
work=$(mktemp -d "${TMPDIR:?}/scans.XXXXXX") || exit 1
trap 'rm -rf "$work"' EXIT
bad=0
no() { echo "FAIL $*"; bad=1; }

known() {
    git -C "$root" grep -l -E '^# selector: tree-scan$' -- '*test-*.sh' || return 1
    awk -F '\t' '!/^#/ && $1 ~ /\.sh$/ {print $1}' "$root/scripts/ci/tree-invariant-suites.txt" || return 1
    printf '%s\n' scripts/ci/test-billed-optin.sh scripts/lib/test-worktree-creators-seed.sh scripts/lib/test-user-scope-writers.sh \
        scripts/api-lane/test-auto-callers.sh scripts/lint/test-check-state-db-writes.sh scripts/parity/test-ws5-invariants.sh
}
unlisted() { awk -F '\t' 'NR==FNR {if (!/^#/) seen[$1]; next} !($0 in seen)' "$1" "$work/known"; }

known | sort -u > "$work/known" || exit 1
[ -s "$work/known" ] || no "found no whole-tree scan at all"
missing=$(unlisted "$list") || exit 1
[ -z "$missing" ] || no "not in final-check-scans.txt (add a run or a long row):
$missing"

first=$(head -n 1 "$work/known")
grep -v -F "$first"$'\t' "$list" > "$work/short"
[ "$(unlisted "$work/short")" = "$first" ] || no "control: a dropped row was not found"

wrong=$(awk -F '\t' '/^#/ {next}
    seen[$1]++ {print "twice: " $1; next}
    $2 == "run" {if (NF != 3 || $3 !~ /^[0-9]+$/ || $3 > 5) print "a run row needs seconds, at most 5: " $1; else runs++; next}
    $2 == "long" {if (NF != 4 || $3 !~ /^[0-9]+$/ || $4 == "") print "a long row needs seconds and a reason: " $1; next}
    {print "unknown kind: " $1}
    END {if (!runs) print "no run row"}' "$list") || exit 1
[ -z "$wrong" ] || no "$wrong"

while IFS=$'\t' read -r suite kind _; do
    case "$suite" in '#'*) continue ;; esac
    [ -f "$root/$suite" ] || no "no such suite: $suite"
    [ "$kind" = run ] || continue
    ! awk -F '\t' -v s="$suite" '$1 == s && ($2 == "quarantine" || $2 == "daily") {found=1} END {exit !found}' "$root/scripts/ci/suite-tiers.tsv" ||
        no "the runner skips it, so it can never pass: $suite"
done < "$list"

[ "$bad" = 0 ] && echo "PASS final-check scan list"
exit "$bad"
