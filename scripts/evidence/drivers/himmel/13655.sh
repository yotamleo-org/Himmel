#!/usr/bin/env bash
# verify: fix
# mutate: .codex/codex-hook-adapter.sh::refused this call and gave no reason
# evidence: In Codex every refusal by a check before a tool call carries a reason: a check that gives none is named, the older block answer is understood on one line and over several, and an ordinary call runs (https://github.com/yotamleo-org/Himmel).
# not-shown: a real Codex session; it runs by hand on a test machine (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f .codex/codex-hook-adapter.sh ] || fail "no Codex adapter at this ref"
. scripts/lib/prim.sh || fail "no prim.sh"
fx="$(tmpdir)" || fail "no scratch directory"
trap 'rm -rf "$fx"' EXIT
mkdir -p "$fx/.codex" "$fx/scripts/hooks" || fail "no scratch directory"
cp .codex/run-hook.sh .codex/codex-hook-adapter.sh "$fx/.codex/" || fail "no copy of the adapter"

call='{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"git status"}}'
answer() {
    printf 'cat >/dev/null\n%s\n' "$2" > "$fx/scripts/hooks/demo-check.sh"
    out="$(printf '%s' "$call" | bash "$fx/.codex/run-hook.sh" --sandbox demo-check.sh 2>/dev/null)"
    reason="$(printf '%s' "$out" | jq -r 'select(.hookSpecificOutput.permissionDecision == "deny") | .hookSpecificOutput.permissionDecisionReason' 2>/dev/null)"
    printf '%s: %s\n' "$1" "$(printf '%s' "${reason:-no reason sent}" | tr '\n' ' ')"
}

answer "pass, the check ends with zero" 'exit 0'
[ -z "$out" ] || fail "an ordinary call is refused"

answer "refusal with a text" 'echo "demo refusal" >&2; exit 2'
[ "$reason" = "demo refusal" ] || fail "a refusal does not keep its text"

answer "refusal without a text" 'exit 2'
[ "$reason" = "demo-check.sh refused this call and gave no reason. Tell the chief." ] || fail "a refusal without a text does not name the check"

answer "older block answer on one line" 'printf "%s\n" "{\"decision\":\"block\",\"reason\":\"demo block\"}"'
case "$reason" in *"demo block"*) ;; *) fail "the older block answer on one line does not arrive as a refusal" ;; esac

answer "older block answer over several lines" 'printf "%s\n" "{" "\"decision\": \"block\"," "\"reason\": \"demo lines\"" "}"'
case "$reason" in *"demo lines"*) ;; *) fail "the older block answer over several lines does not arrive as a refusal" ;; esac

echo "EVIDENCE-CLAIM holds"
