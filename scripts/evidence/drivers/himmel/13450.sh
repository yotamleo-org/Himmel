#!/usr/bin/env bash
# evidence: a pull request body that lists open work under "## Remaining" is read as unfinished work even beside a deferred or owed line, and a list that says none or only repeats the deferred line adds nothing.
# verify: fix
# mutate: scripts/lib/pr_remainder.py::units, remaining = listed
# not-shown: a real merge or a Jira transition (https://github.com/yotamleo-org/Himmel); the suites scripts/handover/test-merge-on-green-b.sh and scripts/handover/chief-kit/test-auto-go.sh run the callers.
set -u

ROOT="${EVIDENCE_REPO:-$PWD}"
fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup() { echo "setup: $1"; exit 2; }
reader="$ROOT/scripts/lib/pr_remainder.py"
[ -f "$reader" ] || setup "no reader"

read_body() { printf '## Ticket coverage\n- %s\n\n%s\n' "$1" "$2" | python3 -I "$reader" ACME-1; }

deferred='S2 deferred -> ACME-2'
out=$(read_body "$deferred" 'Nothing else.') || setup "the reader failed on a deferred line"
echo "a deferred line alone: $out"
[ "$out" = $'handed-off\tACME-2\tS2 deferred -> ACME-2' ] || setup "a deferred line alone reads as '$out'"
out=$(read_body "$deferred" $'## Remaining\n- none') || setup "the reader failed on a list that says none"
echo "beside a list that says none: $out"
[ "$out" = $'handed-off\tACME-2\tS2 deferred -> ACME-2' ] || fail "a list that says none reads as '$out'"
out=$(read_body "$deferred" $'## Remaining\n- S2') || setup "the reader failed on a repeating list"
echo "beside a list that repeats it: $out"
[ "$out" = $'handed-off\tACME-2\tS2 deferred -> ACME-2' ] || fail "a list that repeats the deferred line reads as '$out'"
out=$(read_body "$deferred" $'## Remaining\n- the docs page\n- the live proof') || setup "the reader failed on a Remaining list"
echo "beside a list of open work: $out"
[ "$out" = $'remaining\tthe docs page; the live proof; S2 deferred -> ACME-2' ] || fail "the list beside a deferred line was dropped: '$out'"
owed='run it: owed -> proof by 2026-12-05'
out=$(read_body "$owed" $'## Remaining\n- the docs page') || setup "the reader failed on an owed line with a list"
echo "an owed line beside a list: $out"
[ "$out" = $'remaining\tthe docs page; run it: owed -> proof by 2026-12-05' ] || fail "the list beside an owed line was dropped: '$out'"
echo "EVIDENCE-CLAIM holds"
