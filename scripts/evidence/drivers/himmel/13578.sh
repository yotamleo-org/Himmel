#!/usr/bin/env bash
# verify: fix
# mutate: .codex/codex-hook-adapter.sh::'{hookSpecificOutput:{hookEventName:"PermissionRequest",decision:{behavior:"deny",message:.}}}' 2>/dev/null ||
# evidence: A check that refuses a permission request in Codex gives an answer in the form Codex has for it: the event, the decision and the check's own text (https://github.com/yotamleo-org/Himmel).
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
printf 'cat >/dev/null\necho "demo refusal" >&2; exit 2\n' > "$fx/scripts/hooks/demo-check.sh"

ask='{"hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"git status"}}'
out="$(printf '%s' "$ask" | bash "$fx/.codex/run-hook.sh" --sandbox demo-check.sh 2>/dev/null)"
echo "the answer: $out"
is() { printf '%s' "$out" | jq -e "$1" >/dev/null 2>&1 || fail "$2"; }
is '.hookSpecificOutput.hookEventName == "PermissionRequest"' "the answer names another event"
is '.hookSpecificOutput.decision.behavior == "deny"' "the answer holds no decision to deny"
is '.hookSpecificOutput.decision.message | contains("demo refusal")' "the check's own text is missing"
is '.hookSpecificOutput | has("permissionDecision") | not' "the answer has the form for a tool call"

echo "EVIDENCE-CLAIM holds"
