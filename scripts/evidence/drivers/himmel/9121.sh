#!/usr/bin/env bash
# evidence: a hand-off bullet with a negation in an earlier clause names its successor, and a bullet that negates the hand-off itself names none.
# verify: fix
# mutate: scripts/lib/worker-successor.sh::[^;.,]{0,30}[Hh]and-?off/ { next }
# not-shown: the tick and the window close that read the library, which run against a real T3 thread list (https://github.com/pingdotgg/t3code)
# shellcheck disable=SC2016
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
lib="$PWD/scripts/lib/worker-successor.sh"
[ -f "$lib" ] || fail "no successor library"
w=$(mktemp -d "${TMPDIR:?}/ev-9121.XXXXXX") || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
doc="$w/ACME-9-N80-demo-2026-01-01.md"
next="$w/ACME-9-N80b-demo-2026-01-01-RESUME.md"
printf '# successor\n\n## Results\n\n- 10:30 LIVE - resumed\n' > "$next"

named() {
    printf '# worker\n\n## Results\n\n- 10:00 WRAPPED - %s %s\n' "$1" "$next" > "$doc"
    out=$(bash -c '. "$1"; worker_named_successor "$2"' _ "$lib" "$doc") || bad="$bad reader-failed"
    echo "-- \"$1 <doc>\" names: ${out##*/} (end)"
}
bad=""
named "PR not merged yet, hand-off to"
[ "$out" = "$next" ] || bad="$bad real-hand-off-hidden"
bash -c '. "$1"; worker_handoff_tail "$2"' _ "$lib" "$doc" || bad="$bad real-hand-off-no-tail"
named "no hand-off to"
[ -z "$out" ] || bad="$bad negated-hand-off-named"
named "this is not, in fact, a hand-off to"
[ -z "$out" ] || bad="$bad aside-negation-named"

[ -z "$bad" ] || fail "$bad"
echo "EVIDENCE-CLAIM holds"
