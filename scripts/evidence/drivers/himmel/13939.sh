#!/usr/bin/env bash
# evidence: listing the branch verdict records names every record and starts as many processes for twenty records as for two
# not-shown: the time on a real verdict store; only the process count of a small fixture is measured
# verify: fix
# mutate: scripts/lib/go-gate.sh::if (b && !pr) print f
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
tree="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-13939.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
# shellcheck source=scripts/lib/go-gate.sh
. "$tree/scripts/lib/go-gate.sh" || fail "cannot load the gate library"

many() {
    local i n=$2
    for ((i = 0; i < n; i++)); do
        mkdir -p "$1/q$i" || return 1
        printf '## Verdict\n\n**GO** x.\n\nbranch: feat/a\n\nEvidence.\n' > "$1/q$i/j.md" || return 1
    done
}
listing_calls() (
    : > "$w/calls"
    # shellcheck disable=SC2329
    awk() { echo awk >> "$w/calls"; command awk "$@"; }
    # shellcheck disable=SC2329
    grep() { echo grep >> "$w/calls"; command grep "$@"; }
    go_branch_records "$1" > "$w/listed" || exit 1
    wc -l < "$w/calls"
)

many "$w/two" 2 || fail "fixture"
many "$w/twenty" 20 || fail "fixture"
two=$(listing_calls "$w/two") || fail "the listing of two records failed"
twenty=$(listing_calls "$w/twenty") || fail "the listing of twenty records failed"
listed=$(command grep -c . "$w/listed")
echo "processes counted: two records $two, twenty records $twenty; listed $listed of 20"
[ "$listed" -eq 20 ] || fail "the listing of twenty records holds $listed names"
[ "$two" -eq "$twenty" ] || fail "the count grows with the records"
echo "EVIDENCE-CLAIM holds"
