#!/usr/bin/env bash
# The chief template's "Handing over" list ends at the hand-over: after the item
# that touches the successor's signal, no item re-arms the waiter, none waits for
# the successor's LIVE or another turn, and the last item is the one
# `chief.sh wrap` command.
#
# Usage: bash scripts/handover/test-template-handover-tail.sh
# Exit:  0 = every row passes, 1 = at least one fails.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(git -C "$SCRIPT_DIR" rev-parse --show-toplevel)"
TEMPLATE="$ROOT/docs/handover/chief-template.md"

pass=0
fail=0
ok() { pass=$((pass + 1)); echo "[OK] $1"; }
ko() { fail=$((fail + 1)); echo "[FAIL] $1"; }

items() {
  tr -d '\r' | awk '
    /^## / { insec = ($0 == "## Handing over"); if (!insec && n) exit; next }
    !insec { next }
    /^[0-9]+\. / { if (cur != "") print cur; cur = $0; n++; next }
    /^[ \t]+[^ \t]/ { if (cur != "") { sub(/^[ \t]+/, " "); cur = cur $0 }; next }
    /^[ \t]*$/ { next }
    { if (n) exit }
    END { if (cur != "") print cur }
  '
}

check_tail() {
  local label="$1" list touch total after last bad
  list=$(items < "$2")
  total=$(printf '%s\n' "$list" | grep -c .)
  touch=$(printf '%s\n' "$list" | grep -n "\`touch\`" | head -n 1 | cut -d: -f1)
  if [ -z "$touch" ]; then
    ko "$label: no item touches the signal (found $total items)"
    return
  fi
  after=$(printf '%s\n' "$list" | sed -n "$((touch + 1)),\$p")
  if [ -z "$after" ]; then
    ko "$label: no item follows the touch item"
    return
  fi
  bad=$(printf '%s\n' "$after" | grep -n -i 're-arm' | cut -d: -f1 | tr '\n' ' ')
  if [ -z "$bad" ]; then ok "$label: no item after the touch re-arms the waiter"
  else ko "$label: after-touch item(s) $bad re-arm the waiter"; fi
  bad=$(printf '%s\n' "$after" | grep -n -E '(^|[^-A-Za-z])LIVE([^-A-Za-z]|$)|end your turn|wakes you|\b[Ww]ait(s|ing)?\b|\buntil\b' | cut -d: -f1 | tr '\n' ' ')
  if [ -z "$bad" ]; then ok "$label: no item after the touch waits for LIVE or another turn"
  else ko "$label: after-touch item(s) $bad wait for LIVE or another turn"; fi
  last=$(printf '%s\n' "$after" | tail -n 1)
  if [ "$(printf '%s\n' "$last" | grep -o 'chief\.sh wrap' | wc -l | tr -d ' ')" = 1 ] \
     && [ "$(printf '%s\n' "$last" | grep -o "\`bash [^\`]*\`" | wc -l | tr -d ' ')" = 1 ]; then
    ok "$label: the last item is the one chief.sh wrap command"
  else
    ko "$label: the last item is not the one chief.sh wrap command: $last"
  fi
}

list=$(items < "$TEMPLATE")
item1=$(sed -n 1p <<< "$list"); item2=$(sed -n 2p <<< "$list"); item3=$(sed -n 3p <<< "$list")
if [[ "$item1" == *"next --arm"* && "$item2" == *HANDOFF* && "$item3" == *"\`touch\`"* ]]; then
  ok "items 1 to 3 are next --arm, the HANDOFF and the touch"
else
  ko "items 1 to 3 are not next --arm, the HANDOFF and the touch: $(printf '%s\n' "$list" | head -n 3)"
fi

check_tail "chief-template.md" "$TEMPLATE"

neg_pass=$pass neg_fail=$fail
check_tail "negative control" <(cat <<'NEG_EOF'
## Handing over

1. `/chief next --arm --doc x`
2. Fill the HANDOFF by hand.
3. `touch` the signal path from step 1.
4. Re-brief every live worker, then send the successor `RELAYED <n> of <m>`.
5. **Re-arm the muted waiter once, read nothing, end your turn; the successor's
   `LIVE` wakes you**, then wrap with **one** command:
   `bash scripts/handover/chief/chief.sh wrap "x.md" <release-token> '<one line>'`.

Write every bullet below with
NEG_EOF
) >/dev/null
caught=$(( fail - neg_fail ))
pass=$neg_pass fail=$neg_fail
if [ "$caught" -eq 2 ]; then ok "negative control: the old item 5 fails the re-arm and the LIVE-wait rows"
else ko "negative control: the old item 5 failed $caught of the 2 rows it must fail"; fi

neg_pass=$pass neg_fail=$fail
check_tail "wait-only control" <(cat <<'WAIT_EOF'
## Handing over

1. `/chief next --arm --doc x`
2. Fill the HANDOFF by hand.
3. `touch` the signal path from step 1.
4. Wait until the successor confirms the succession.
5. `bash scripts/handover/chief/chief.sh wrap "x.md" <release-token> '<one line>'`.
WAIT_EOF
) >/dev/null
caught=$(( fail - neg_fail ))
pass=$neg_pass fail=$neg_fail
if [ "$caught" -eq 1 ]; then ok "wait-only control: a wait with no LIVE and no re-arm still fails the wait row"
else ko "wait-only control: a wait with no LIVE and no re-arm failed $caught of the 1 row it must fail"; fi

echo "Total: pass=$pass fail=$fail"
[ "$fail" -eq 0 ]
