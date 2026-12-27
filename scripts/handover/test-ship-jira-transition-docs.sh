#!/usr/bin/env bash
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
DOCS="${DOCS:-$HERE/../../docs}"
PREFACE="$DOCS/handover/worker-preface.md"
BRIEF="$DOCS/handover/worker-brief-template.md"
RUNBOOK="$HERE/../hooks/initiative-runbook.md"
fails=0

pass() { printf 'ok - %s\n' "$1"; }
fail() { printf 'FAIL - %s\n' "$1"; fails=$((fails + 1)); }
flat() { tr '\n' ' ' | tr -s ' '; }
contains() {
    if printf '%s\n' "$2" | flat | grep -iF -- "$3" > /dev/null; then pass "$1"; else fail "$1 (missing '$3')"; fi
}
section() {
    awk -v re="$2" '
        $0 ~ re { f = 1; next }
        f && /^#+ / { exit }
        f { print }
    ' "$1"
}

for f in "$PREFACE" "$BRIEF" "$RUNBOOK"; do
    [ -r "$f" ] || { printf 'FAIL - unreadable %s\n' "$f"; exit 1; }
done

ship="$(section "$PREFACE" '^## Shipping')"
contains 'preface Shipping: completes-ticket: no -> omit the flag' "$ship" 'completes-ticket: no'
contains 'preface Shipping states the omit branch in words' "$ship" 'omit the flag'
contains 'preface Shipping says never to turn the flag on by default' "$ship" 'never turn it on by default'
wrap="$(section "$PREFACE" '^## Wrapping up')"
contains 'preface Wrapping up: a skip=never-touch-type result is never closed by hand' "$wrap" 'skip=never-touch-type'
contains 'preface Wrapping up: a skip=cannot-verify-type result is never closed by hand' "$wrap" 'skip=cannot-verify-type'
contains 'preface Wrapping up: those deliberate skips go to the chief' "$wrap" 'report it to the chief'
contains 'brief template: no means the ticket spans further PRs' "$(cat "$BRIEF")" 'further PRs'
contains 'initiative runbook: completes-ticket: no -> omit the flag' "$(cat "$RUNBOOK")" 'completes-ticket: no'

if [ "$fails" -eq 0 ]; then
    printf '%s\n' 'PASS - test-ship-jira-transition-docs.sh'
    exit 0
fi
printf 'FAIL - test-ship-jira-transition-docs.sh (%s failure(s))\n' "$fails"
exit 1
