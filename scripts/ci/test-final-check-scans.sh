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
    awk -F '\t' '!/^#/ && NF > 1 {print $1}' "$root/scripts/ci/tree-invariant-suites.txt" || return 1
    printf '%s\n' scripts/ci/test-billed-optin.sh scripts/lib/test-worktree-creators-seed.sh scripts/lib/test-user-scope-writers.sh \
        scripts/api-lane/test-auto-callers.sh scripts/lint/test-check-state-db-writes.sh scripts/parity/test-ws5-invariants.sh
}

faults() {
    local suite kind
    awk -F '\t' 'NR==FNR {if (!/^#/) seen[$1]; next} !($0 in seen) {print "no row: " $0}' "$1" "$work/known"
    awk -F '\t' 'FILENAME == ARGV[1] {if (!/^#/) ledger[$1] = $2; next}
        /^#/ {next}
        seen[$1]++ {print "twice: " $1; next}
        $2 == "run" {
            runs++
            if (NF != 3 || $3 !~ /^[0-9]+$/ || $3 > 5) print "a run row needs seconds, at most 5: " $1
            if ($1 !~ /\.sh$/) print "the final check runs only shell suites: " $1
            if (($1 in ledger) && ledger[$1] > 5) print "suite-durations.tsv has it over 5 seconds: " $1
            next
        }
        $2 == "long" {if (NF != 4 || $3 !~ /^([0-9]+|-)$/ || $4 == "") print "a long row needs seconds and a reason: " $1; next}
        {print "unknown kind: " $1}
        END {if (!runs) print "no run row"}' "$root/scripts/ci/suite-durations.tsv" "$1"
    : > "$work/runs"
    case "$1" in
        "$root"/*|"$work"/*) cp "$1" "$work/list" ;;
        *) echo "a list outside the tree: $1"; return 1 ;;
    esac
    while IFS=$'\t' read -r suite kind _ || [ -n "$suite" ]; do
        case "$suite" in '#'*) continue ;; esac
        if [ ! -f "$root/$suite" ]; then echo "no such suite: $suite"
        elif [ "$kind" = run ]; then printf '%s\n' "$suite" >> "$work/runs"
        fi
    done < "$work/list"
    [ -s "$work/runs" ] || return 0
    (cd "$root" && SUITE_TIER_MODE=all SUITE_REPORT_PR="" SUITE_CHANGED_SINCE="" SUITE_MANIFEST="" SUITE_IMPACTED_FROM_BASE="" \
        bash scripts/ci/run-shell-tests.sh --list --only-list "$work/runs" .) > "$work/plan" 2>&1 || echo "the runner gave no plan"
    awk 'FILENAME == ARGV[1] {if (sub(/^\[RUN \] /, "")) {sub(/^\.\//, ""); plan[$1]} next} !($0 in plan) {print "the runner would not start it: " $0}' "$work/plan" "$work/runs"
}

known | sort -u > "$work/known" || exit 1
[ -s "$work/known" ] || no "found no whole-tree scan at all"
wrong=$(faults "$list")
[ -z "$wrong" ] || no "final-check-scans.txt:
$wrong"

first=$(head -n 1 "$work/known")
{
    grep -v -F "$first"$'\t' "$list"
    printf 'scripts/ci/test-final-check-scans.sh\trun\t1\n'
    printf 'scripts/t/test-gone.sh\trun\t1\n'
    printf 'scripts/t/slow.sh\trun\t6\n'
    printf 'scripts/t/unit.test.mjs\trun\t1\n'
    printf 'scripts/t/noreason.sh\tlong\t9\n'
    printf 'scripts/t/odd.sh\tsometimes\t1\n'
} > "$work/broken"
got=$(faults "$work/broken")
for want in "no row: $first" 'twice: scripts/ci/test-final-check-scans.sh' 'no such suite: scripts/t/test-gone.sh' \
    'at most 5: scripts/t/slow.sh' 'only shell suites: scripts/t/unit.test.mjs' 'a reason: scripts/t/noreason.sh' \
    'unknown kind: scripts/t/odd.sh'; do
    grep -qF -- "$want" <<< "$got" || no "control, not reported: $want"
done
printf 'scripts/t/test-gone.sh\trun\t1' > "$work/tail"
grep -qF 'no such suite: scripts/t/test-gone.sh' <<< "$(faults "$work/tail")" || no "control: a last row without a line end was not checked"
printf '# a note\trun\n' > "$work/empty"
grep -qx 'no run row' <<< "$(faults "$work/empty")" || no "control: a list without a run row was accepted"
printf 'scripts/handover/chief-kit/test-chief-wait.sh\trun\t1\n' > "$work/skipped"
grep -qF 'would not start it: scripts/handover/chief-kit/test-chief-wait.sh' <<< "$(faults "$work/skipped")" || no "control: a suite the runner skips was accepted"
slow=$(awk -F '\t' '!/^#/ && $2 > 5 && $1 ~ /\.sh$/ {print $1; exit}' "$root/scripts/ci/suite-durations.tsv")
printf '%s\trun\t1\n' "$slow" > "$work/ledger"
grep -qF "over 5 seconds: $slow" <<< "$(faults "$work/ledger")" || no "control: a run row the ledger has as slow was accepted"

[ "$bad" = 0 ] && echo "PASS final-check scan list"
exit "$bad"
