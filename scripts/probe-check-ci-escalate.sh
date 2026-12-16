#!/usr/bin/env bash
# probe-check-ci-escalate.sh — the escalation-only fast lane over
# scripts/test-check-ci.sh.
#
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SUITE="$SCRIPT_DIR/test-check-ci.sh"
[ -r "$SUITE" ] || { echo "FATAL: cannot read $SUITE" >&2; exit 1; }

CASES=${*:-"44 45 46 47 48 49 50 51 52 77 78 79 80 81 82 83 84 85 86 90 91 92 93"}

# shellcheck source=lib/prim.sh
. "$SCRIPT_DIR/lib/prim.sh" || { echo "FATAL: cannot load scripts/lib/prim.sh" >&2; exit 1; }
WORK=$(tmpdir) || { echo "FATAL: could not create a scratch directory" >&2; exit 1; }
trap 'rm -rf "$WORK"' EXIT
SPLICED="$WORK/spliced.sh"

{
    awk '/^echo "test-check-ci\.sh"$/ { exit } { print }' "$SUITE"
    printf 'SCRIPT_DIR=%q\nSCRIPT=%q\n' "$SCRIPT_DIR" "$SCRIPT_DIR/check-ci.sh"
    awk '/^EMPTY_LEDGER_REPO=/ { p=1 } p && /^run_in_repo /  { exit } p { print }' "$SUITE"
    echo 'echo "probe-check-ci-escalate.sh (spliced from test-check-ci.sh)"'
} > "$SPLICED"

for c in $CASES; do
    if ! grep -q -- "^# $c — " "$SUITE"; then
        echo "FATAL: case $c not found in $SUITE (renumbered?)" >&2
        exit 1
    fi
    awk -v want="$c" '
        $0 ~ "^# " want " — " { p=1 }
        p && /^(run|run_in_repo) / { seen=1 }
        p && seen && /^[[:space:]]*$/ { p=0; seen=0; print ""; next }
        p { print }
    ' "$SUITE" >> "$SPLICED"
done

cat >> "$SPLICED" <<'FOOTER'
echo
echo "ran $COUNT cases; PASS=$PASS FAIL=$FAIL"
[ "$COUNT" -gt 0 ] || { echo "SPLICE ERROR: no case ran"; exit 1; }
[ "$FAIL" -eq 0 ] || exit 1
FOOTER

bash "$SPLICED"
