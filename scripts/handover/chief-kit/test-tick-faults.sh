#!/usr/bin/env bash
# Promise: the chief tick shows the 24-hour agent fault count per kind as one faults= field, non-zero kinds only, and nothing (exit 0) when empty, absent or unreadable.
# Layer: tick behaviour suite. Nearest test: test-tick-vmspend.sh covers the vmspend= field, not this one. Platform guard: POSIX bash 3.2+.
# Seen failing: against tick.sh without the faults= field. Deterministic: a fixture fault file under the temp root, a fixed fault clock, no network; an unreadable-file case is skipped when mode 000 still reads.
# shellcheck disable=SC2154  # fails/W/SUT/HERE come from the sourced tick-test-fixture.sh
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
if ! { [ -r "$HERE/tick-test-fixture.sh" ] && . "$HERE/tick-test-fixture.sh"; } 2>/dev/null; then
    printf 'FAIL - %s (tick-test-fixture.sh missing, unreadable or failing to load)\n' "$(basename "$0")"
    exit 1
fi
same() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (got '$2', want '$3')"; fi; }

FAULTS="$W/agent-faults.jsonl"
export HIMMEL_AGENT_FAULTS_FILE="$FAULTS" HIMMEL_FAULT_NOW=1800000000
row() { printf '{"ts":%s,"v":1,"kind":"%s","surface":"s","summary":"x"}\n' "$1" "$2"; }
faults_of() { bash "$SUT" 2>/dev/null | sed -n -E 's/.* faults=([^ ]*).*/\1/p'; }
tick_rc() { bash "$SUT" >/dev/null 2>&1; echo "$?"; }

{ row 1799999900 env; row 1799999800 env; row 1799999700 credential; row 1799950000 guard-fp; row 1799000000 tool-silent; } > "$FAULTS"
same 'tick: faults= lists the non-zero kinds in the last 24 hours, rows older than that left out' "$(faults_of)" 'env:2,credential:1,guard-fp:1'
verbose="$(bash "$SUT" --verbose 2>/dev/null)"
case "$verbose" in *$'\n''agent faults 24h: env:2,credential:1,guard-fp:1'$'\n'*) pass 'tick --verbose: one agent faults 24h line' ;; *) fail "tick --verbose: no agent faults 24h line in '$verbose'" ;; esac

row 1799000000 env > "$FAULTS"
same 'tick: only old rows prints no faults=' "$(faults_of)" ''
case "$(bash "$SUT" --verbose 2>/dev/null)" in *'agent faults'*) fail 'tick --verbose: only old rows still printed an agent faults line' ;; *) pass 'tick --verbose: only old rows prints no agent faults line' ;; esac
same 'tick: only old rows still completes (exit 0)' "$(tick_rc)" 0

rm -f "$FAULTS"
same 'tick: no fault file prints no faults=' "$(faults_of)" ''
same 'tick: no fault file still completes (exit 0)' "$(tick_rc)" 0

row 1799999900 env > "$FAULTS"; chmod 000 "$FAULTS"
if [ -r "$FAULTS" ]; then
    skip 'tick: an unreadable fault file (mode 000 still reads here, e.g. as root)'
else
    same 'tick: an unreadable fault file prints no faults=' "$(faults_of)" ''
    same 'tick: an unreadable fault file still completes (exit 0)' "$(tick_rc)" 0
fi
chmod 600 "$FAULTS"

[ "$fails" -eq 0 ] || { printf '%s failed\n' "$fails"; exit 1; }
printf 'all tick faults rows passed\n'
