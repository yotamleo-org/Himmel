#!/usr/bin/env bash
# Promise: the guard-ticket block of the worker brief template opens with the two defensive-test framing lines in full, so a guard worker reads that its rows test our own guard, never build a bypass and write no payload of their own.
# Layer: docs suite. Nearest test: test-worker-handoff-threshold-docs.sh pins other template wording, not this block. Platform guard: POSIX bash 3.2+, grep and sed only.
# Seen failing: with "it never" changed to "it now" or the payload clause removed in a copy of the template. Deterministic: reads one file, no clock, no network, same result from a worktree.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
BRIEF="${BRIEF:-$HERE/../../docs/handover/worker-brief-template.md}"
fails=0

pass() { printf 'ok - %s\n' "$1"; }
fail() { printf 'FAIL - %s\n' "$1"; fails=$((fails + 1)); }

want1='> **Defensive tests only:** this checks that our own guard denies a class of escape; it never'
want2='> builds, runs or improves a bypass, and the worker writes no payload of its own.'
block="$(grep -A 2 -F 'Guard escape tests (guard/hook tickets only; drop otherwise):' "$BRIEF")"
got1="$(printf '%s\n' "$block" | sed -n 2p)"
got2="$(printf '%s\n' "$block" | sed -n 3p)"
if [ "$got1" = "$want1" ] && [ "$got2" = "$want2" ]; then pass 'guard escape tests block opens with both defensive-test framing lines in full'; else fail "guard escape tests block does not open with the two framing lines (got '$got1' / '$got2')"; fi

[ "$fails" -eq 0 ] || { printf '%s failed\n' "$fails"; exit 1; }
printf 'all guard brief framing rows passed\n'
