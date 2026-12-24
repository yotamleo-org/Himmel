#!/usr/bin/env bash
# evidence: a pull request body that lists its open work under a "## Remaining" heading is read as unfinished work, and a body with nothing left still reads as finished.
# verify: fix
# mutate: scripts/lib/pr_remainder.py::units, remaining = listed
# not-shown: a real automatic go-ahead or merge (https://github.com/yotamleo-org/Himmel); the suite scripts/handover/chief-kit/test-auto-go.sh runs auto-go.sh on both kinds of body.
set -u

ROOT="${EVIDENCE_REPO:-$PWD}"
fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup() { echo "setup: $1"; exit 2; }
reader="$ROOT/scripts/lib/pr_remainder.py"
[ -f "$reader" ] || setup "no reader"

read_body() { printf '## Ticket coverage\n- the first ask: done\n\n%s\n' "$1" | python3 -I "$reader" ACME-1; }

out=$(read_body 'Everything is finished.') || setup "the reader failed on a finished body"
echo "nothing left: $out"
[ "$out" = none ] || setup "a finished body reads as '$out'"
out=$(read_body $'## Remaining\n- none') || setup "the reader failed on a list that says none"
echo "a list that says none: $out"
[ "$out" = none ] || fail "a list that says none reads as '$out'"
out=$(read_body $'## Remaining\n- the docs page\n- the live proof') || setup "the reader failed on a Remaining list"
echo "a Remaining list: $out"
[ "$out" = $'remaining\tthe docs page; the live proof' ] || fail "the Remaining list was not read"
echo "EVIDENCE-CLAIM holds"
