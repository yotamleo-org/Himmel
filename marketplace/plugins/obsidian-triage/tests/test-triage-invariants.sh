#!/usr/bin/env bash
# Invariant tests for /triage-clips: the bash-checkable invariants the command
# must hold, without invoking the LLM agent.

set -u -o pipefail

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

pass=0
fail=0

assert() {
    local desc="$1"
    local expected="$2"
    local actual="$3"
    if [ "$expected" = "$actual" ]; then
        echo "  PASS  $desc"
        pass=$((pass+1))
    else
        echo "  FAIL  $desc"
        echo "         expected: $expected"
        echo "         actual:   $actual"
        fail=$((fail+1))
    fi
}

echo "Test 10: every triage-clips reference file is linked"
CMD="$TMP/triage-clips.all.md"
cat "$(cd "$(dirname "$0")/.." && pwd)/commands/triage-clips.md" "$(cd "$(dirname "$0")/.." && pwd)"/references/triage-clips/*.md > "$CMD"
unlinked=""
for ref in "$(cd "$(dirname "$0")/.." && pwd)"/references/triage-clips/*.md; do
    grep -qF "references/triage-clips/$(basename "$ref")" "$(cd "$(dirname "$0")/.." && pwd)/commands/triage-clips.md" || unlinked="$unlinked $(basename "$ref")"
done
assert "every references/triage-clips file is linked from the command body" "" "$unlinked"

echo "Test 11: Phase 7 stale-read guard compares against this run's own post-write hash, not the Phase 1 pre-mutation baseline"
grep -q "LAST_WRITE_SHA" "$CMD" && r=ok || r=missing
assert "runbook tracks a last-write hash across Phases 1-6" "ok" "$r"

guard_block="$(grep -A2 "Stale-read guard" "$CMD" | head -3)"
case "$guard_block" in
    *LAST_WRITE_SHA*) r=ok ;;
    *) r=missing ;;
esac
assert "Phase 7 guard names the tracked last-write hash" "ok" "$r"

case "$guard_block" in
    *"differs from the Phase 1"*) r=wrong_baseline ;;
    *) r=ok ;;
esac
assert "Phase 7 guard no longer cites the pre-mutation Phase 1 baseline as its comparison point" "ok" "$r"

echo "Test 12: every mark/move route goes through triage-mark-processed.py"
TOOL_NAME="triage-mark-processed.py"
REFS="$(cd "$(dirname "$0")/.." && pwd)/references/triage-clips"
for spec in "**Phase 7|phase-7-mark-processed.md" "**Phase 8|phase-8-evidence-move.md" "### Phase-8 debt drain|phase-8-debt-drain.md"; do
    s="${spec%%|*}"; f="${spec#*|}"
    out=$(awk -v s="$s" 'index($0,s)==1{p=1} p' "$REFS/$f" | grep -F "$TOOL_NAME"); if [ -n "$out" ]; then r=ok; else r=missing; fi
    assert "section '$s' routes through $TOOL_NAME" "ok" "$r"
done
# shellcheck disable=SC2016 # literal $LAST_WRITE_SHA text is the match target
if grep -qF -- '--expect-sha "$LAST_WRITE_SHA"' "$CMD"; then r=ok; else r=missing; fi
assert "runbook passes LAST_WRITE_SHA to the tool" "ok" "$r"
out=$(grep -iE "subagent|fan-out|fan out" "$CMD" | grep -F "$TOOL_NAME"); if [ -n "$out" ]; then r=ok; else r=missing; fi
assert "fan-out clause binds subagents to the tool" "ok" "$r"
# shellcheck disable=SC2016 # literal $clip/$dest text is the match target
if grep -qE '^[[:space:]]*(elif )?ln "\$clip" "\$dest"' "$CMD"; then r=present; else r=gone; fi
assert "runbook no longer carries a hand-runnable ln/rm move recipe" "gone" "$r"
if grep -qF "summary_basis: url-only" "$CMD"; then r=ok; else r=missing; fi
assert "runbook flags URL-only summaries (summary_basis: url-only)" "ok" "$r"

echo ""
echo "Results: $pass passed, $fail failed"
if [ "$fail" -gt 0 ]; then
    exit 1
fi
