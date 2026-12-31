#!/usr/bin/env bash
# Promise: a chief reply to a scope-change ask with no Cost: or Split: line is flagged, while a reply with both and a normal status exchange pass.
set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
LINT="$SELF_DIR/check-chief-scope-pushback.sh"

PASS=0; FAIL=0
pass() { PASS=$((PASS + 1)); echo "  PASS: $1"; }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL: $1"; }

if [ ! -f "$LINT" ]; then
    echo "FAIL: $LINT does not exist yet (RED)"
    exit 1
fi

T="$(mktemp -d -t scope-pushback.XXXXXX)" || { echo "mktemp failed" >&2; exit 1; }
trap 'rm -rf "$T"' EXIT

put() { printf '%s\n' "$2" > "$T/$1"; }
run() { OUT="$(bash "$LINT" "$@" 2>&1)"; RC=$?; }
has() { case "$OUT" in *"$1"*) return 0 ;; *) return 1 ;; esac; }

put ask.md 'Change of plan: also add the retry flag to the sync job while it runs.'

put bare.md 'Got it, adding the retry flag to the sync job now.'
run "$T/ask.md" "$T/bare.md"
if [ "$RC" -eq 1 ] && has "lacks Cost: Split:"; then pass "scope change, reply with no cost or split -> 1 (RED)"; else fail "bare reply exit $RC: $OUT"; fi

put cost-only.md 'Cost: the sync job stops while the flag lands.'
run "$T/ask.md" "$T/cost-only.md"
if [ "$RC" -eq 1 ] && has "lacks Split:" && ! has "lacks Cost:"; then pass "cost but no split -> 1"; else fail "cost-only exit $RC: $OUT"; fi

put split-only.md 'Split: ship the sync job as is and file the flag.'
run "$T/ask.md" "$T/split-only.md"
if [ "$RC" -eq 1 ] && has "lacks Cost:"; then pass "split but no cost -> 1"; else fail "split-only exit $RC: $OUT"; fi

put empty-label.md 'Cost:
Split:'
run "$T/ask.md" "$T/empty-label.md"
if [ "$RC" -eq 1 ]; then pass "empty Cost:/Split: labels -> 1"; else fail "empty labels exit $RC: $OUT"; fi

put good.md 'Cost: the sync job pauses and the next ticket slips.
Split: ship the sync job as is, file the flag as a new ticket.
Disagree: I would keep the flag out of this release.
Doing it your way.'
run "$T/ask.md" "$T/good.md"
if [ "$RC" -eq 0 ]; then pass "cost and split offer -> 0 (GREEN)"; else fail "good reply exit $RC: $OUT"; fi

put bullets.md '- Cost: one worker stops
- Split: ship what is done, file the rest'
run "$T/ask.md" "$T/bullets.md"
if [ "$RC" -eq 0 ]; then pass "bulleted cost and split -> 0"; else fail "bullets exit $RC: $OUT"; fi

put status-ask.md 'How is the sync job going?'
put status-reply.md 'Two of three PRs merged; the last one waits on CI.'
run "$T/status-ask.md" "$T/status-reply.md"
if [ "$RC" -eq 0 ]; then pass "normal status reply -> 0 (negative control)"; else fail "status control exit $RC: $OUT"; fi

put pivot-ask.md 'Pivot: drop that and switch to the docs sweep.'
run "$T/pivot-ask.md" "$T/bare.md"
if [ "$RC" -eq 1 ]; then pass "pivot ask, bare reply -> 1"; else fail "pivot exit $RC: $OUT"; fi

for phrase in "This is a scope change." "A change of plan for the sync job." "Pivot to the docs sweep." "New ask for the sync job." "Do the docs sweep instead of the sync job." "Switch to the docs sweep." "Also add the retry flag." "Add the retry flag to the sync job too." "Add the docs sweep as well." "Cover the docs sweep as well." "How about we switch to the docs sweep?" "What if we drop that and keep the old flag?" "How is it going? Also add the retry flag." "Fix the typo while you're at it." "Drop that and keep the old flag." "Expand the sync job to cover docs."; do
    put one-ask.md "$phrase"
    run "$T/one-ask.md" "$T/bare.md"
    if [ "$RC" -eq 1 ]; then pass "trigger alone, bare reply -> 1: $phrase"; else fail "trigger not caught ($RC): $phrase"; fi
    run "$T/one-ask.md" "$T/good.md"
    if [ "$RC" -eq 0 ]; then pass "trigger alone, cost and split -> 0: $phrase"; else fail "trigger with answer exit $RC: $phrase"; fi
done

put ack-ask.md 'I approved the docs PR as well.'
run "$T/ack-ask.md" "$T/bare.md"
if [ "$RC" -eq 0 ]; then pass "as well without an add/include/build verb -> 0"; else fail "as well exit $RC: $OUT"; fi

put proposal-multi.md 'One more thing:
How about we switch to the docs sweep?'
run "$T/proposal-multi.md" "$T/bare.md"
if [ "$RC" -eq 1 ]; then pass "multiline how-about proposal -> 1"; else fail "multiline proposal exit $RC: $OUT"; fi

put status-switch.md 'How is the switch to the docs sweep going?'
run "$T/status-switch.md" "$T/bare.md"
if [ "$RC" -eq 0 ]; then pass "status question naming a switch -> 0"; else fail "status switch exit $RC: $OUT"; fi

put status-then-ask.md 'How is it going?
Also add the retry flag.'
run "$T/status-then-ask.md" "$T/bare.md"
if [ "$RC" -eq 1 ]; then pass "status line followed by a new ask -> 1"; else fail "status then ask exit $RC: $OUT"; fi

put long-ask.md "Also add the retry flag.
$(seq -f 'background line %.0f' 20000)"
run "$T/long-ask.md" "$T/bare.md"
if [ "$RC" -eq 1 ]; then pass "a new ask at the head of a long text -> 1"; else fail "long ask exit $RC: $OUT"; fi

put locked.md 'Pivot to the docs sweep.'
chmod 000 "$T/locked.md"
if [ ! -r "$T/locked.md" ]; then
    run "$T/locked.md" "$T/good.md"
    if [ "$RC" -eq 2 ]; then pass "unreadable ask file -> 2"; else fail "unreadable ask exit $RC: $OUT"; fi
else
    echo "  SKIP: unreadable ask file (running with privileges that read a mode 000 file)"
fi

run "$T/absent.md" "$T/good.md"
if [ "$RC" -eq 2 ]; then pass "missing ask file -> 2"; else fail "missing ask exit $RC: $OUT"; fi

run "$T/ask.md" "$T/absent.md"
if [ "$RC" -eq 2 ]; then pass "missing reply file -> 2"; else fail "missing reply exit $RC: $OUT"; fi

run "$T/ask.md"
if [ "$RC" -eq 2 ]; then pass "wrong arg count -> 2"; else fail "arg count exit $RC: $OUT"; fi

echo "check-chief-scope-pushback: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
