#!/usr/bin/env bash
# Suite for the exit-code contract of run-hook-with-bash.js --chain on a
# PreToolUse call, and the hook-writing rule that states it.
#
# Usage: bash scripts/hooks/test-chain-exit-contract.sh
#
# Claude Code blocks a PreToolUse call on exit 2 or a JSON deny on exit 0;
# exit 1 is logged and the call runs. The chain runner keeps that for an ordinary member: a member that
# exits 1 does not stop the chain, and the chain itself exits 1, never 2. So a
# guard that fails with exit 1 lets the call through, and the table in
# scripts/hooks/CLAUDE.md must say so rather than "non-zero exit blocks".
#
# Exit codes: 0 all rows passed, 1 at least one failed.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
RUNNER="$HERE/run-hook-with-bash.js"
RULES="$HERE/CLAUDE.md"

command -v node >/dev/null 2>&1 || { echo "FAIL fixture: node not found"; exit 1; }

FAILED=0
pass() { echo "PASS $1"; }
fail() { echo "FAIL $1"; FAILED=$((FAILED + 1)); }

SANDBOX=$(mktemp -d "${TMPDIR:-/tmp}/chain-exit-contract.XXXXXX") || { echo "FAIL fixture: mktemp"; exit 1; }
trap 'rm -rf "$SANDBOX"' EXIT
mkdir -p "$SANDBOX/home"

printf '#!/usr/bin/env bash\ncat >/dev/null\necho "guard broke" >&2\nexit 1\n' > "$SANDBOX/exit1.sh"
printf '#!/usr/bin/env bash\ncat >/dev/null\n: > "%s/after-ran"\n' "$SANDBOX" > "$SANDBOX/after.sh"
PAYLOAD='{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"echo hi"}}'

row="exit 1 from an ordinary PreToolUse member: the chain exits 1, not 2, the next member runs, and the rule says exit 1 does not block"
printf '%s' "$PAYLOAD" | HOME="$SANDBOX/home" node "$RUNNER" --chain "$SANDBOX/exit1.sh" "$SANDBOX/after.sh" \
    >"$SANDBOX/out" 2>"$SANDBOX/err"
rc=$?
why=""
[ "$rc" = 1 ] || why="${why}chain rc=$rc, want 1; "
[ -e "$SANDBOX/after-ran" ] || why="${why}the member after the exit 1 did not run; "
grep -q 'guard broke' "$SANDBOX/err" || why="${why}the member's stderr was not relayed; "
grep -q 'non-zero exit blocks the action' "$RULES" && why="${why}scripts/hooks/CLAUDE.md still says any non-zero exit blocks; "
grep -qE '^ *\| *PreToolUse *\|.*Claude Code.*\|.*exit 1[^|]*call runs' "$RULES" \
    || why="${why}scripts/hooks/CLAUDE.md has no PreToolUse Claude Code row saying exit 1 lets the call run; "
if [ -z "$why" ]; then pass "$row"; else fail "$row: $why"; fi

echo
if [ "$FAILED" -eq 0 ]; then echo "test-chain-exit-contract: all rows passed"; exit 0; fi
echo "test-chain-exit-contract: $FAILED row(s) failed"
exit 1
