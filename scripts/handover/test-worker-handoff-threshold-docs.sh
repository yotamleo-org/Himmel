#!/usr/bin/env bash
# test-worker-handoff-threshold-docs.sh — Pins, where a worker and a chief read
# it, that nothing of ours compacts, stops or restarts a session for its size:
# a session compacts at its provider's own summary point. A page may ask for a
# summary page; it refuses nothing. docs/internals/worker-context-guard.md is
# the one reference for the restore gate that follows a compaction.
#
# Docs-only reads, no network, no live state. PLATFORM GUARD:
# Bash 3.2, grep only.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
DOCS="${DOCS:-$HERE/../../docs}"
PREFACE="$DOCS/handover/worker-preface.md"
BRIEF="$DOCS/handover/worker-brief-template.md"
CALIB="$DOCS/internals/lane-calibration.md"
JUDGE="$DOCS/handover/judge-preface.md"
SECTION="$DOCS/handover/worker-sections/context-guard.md"
GUARD="$DOCS/internals/worker-context-guard.md"
fails=0

pass() { printf 'ok - %s\n' "$1"; }
fail() { printf 'FAIL - %s\n' "$1"; fails=$((fails + 1)); }
has() {
    if grep -qF -- "$3" "$2"; then pass "$1"; else fail "$1 (missing '$3')"; fi
}
lacks() {
    local hit rc
    hit="$(grep -nE -m 1 -- "$3" "$2")"; rc=$?
    case "$rc" in
        1) pass "$1" ;;
        0) fail "$1 (found: $hit)" ;;
        *) fail "$1 (grep rc=$rc)" ;;
    esac
}

for f in "$PREFACE" "$BRIEF" "$CALIB" "$GUARD" "$JUDGE" "$SECTION"; do
    [ -s "$f" ] || { echo "FAIL - missing $f"; exit 1; }
done

has   "preface: nothing of ours stops a worker for size" "$PREFACE" '**Session size.** Nothing of ours compacts, stops or restarts you'
has   "preface names the size section" "$PREFACE" 'worker-sections/context-guard.md'
has   "brief template: nothing of ours stops a worker for size" "$BRIEF" 'compacts, stops or restarts a worker for its size'
has   "section: a summary page may be written" "$SECTION" 'You may write your state into your handover doc at any time'
has   "judge preface: fill never ends a run" "$JUDGE" '**Context fill never ends your run:**'
has   "calibration: no worker hands off for size" "$CALIB" '**No worker hands off or checkpoints for its size.**'
has   "guard doc: nothing is refused for size" "$GUARD" '## Nothing is refused for size'
has   "guard doc: the restore gate" "$GUARD" '## The restore after a compaction'
has   "guard doc: the gate bypass" "$GUARD" 'WORKER_RESTORE_GATE_OK=1'
for f in "$PREFACE" "$BRIEF" "$CALIB" "$GUARD" "$JUDGE" "$SECTION"; do
    n="${f##*/}"
    lacks "$n: no terminal-helper size stop" "$f" '280,?000|150k tokens'
    lacks "$n: no percent hand-off line" "$f" '(45|60|65|75) ?% (fill|of )'
    lacks "$n: no mode switch" "$f" '--context-guard compact'
    lacks "$n: no off-switch file" "$f" 'context-defaults-off'
done
has   "preface names close-wrapped-worker.sh as the session end" "$PREFACE" "the chief's \`close-wrapped-worker.sh\` ends the session"
lacks "preface does not tell a worker to exit its own session" "$PREFACE" 'closable-window banner, and \*\*exit\*\*'

if [ "$fails" -gt 0 ]; then
    echo "test-worker-handoff-threshold-docs: $fails failure(s)"
    exit 1
fi
echo "test-worker-handoff-threshold-docs: all passed"
