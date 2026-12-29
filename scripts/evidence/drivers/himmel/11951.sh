#!/usr/bin/env bash
# verify: fix
# mutate: scripts/hooks/guard-identical-denied-retry.sh::elif ($it | judged_nothing) then .
# evidence: A shell command refused twice because a check gave no answer can be sent again. In Codex a check before a tool call that ends with an error, is killed or calls a missing program refuses the call, and the refusal names the check; an ordinary call runs, and a check that refuses keeps its own text (https://github.com/yotamleo-org/Himmel).
# not-shown: a real Codex session; it runs by hand on a test machine (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
hook="$PWD/scripts/hooks/guard-identical-denied-retry.sh"
[ -f .codex/codex-hook-adapter.sh ] || fail "no Codex adapter at this ref"
. scripts/lib/prim.sh || fail "no prim.sh"
fx="$(tmpdir)" || fail "no scratch directory"
trap 'rm -rf "$fx"' EXIT
mkdir -p "$fx/.codex" "$fx/scripts/hooks" || fail "no scratch directory"
cp .codex/run-hook.sh .codex/codex-hook-adapter.sh "$fx/.codex/" || fail "no copy of the adapter"

record="$fx/record.jsonl"
cmd='bash scripts/foo.sh --flag'
text='PreToolUse:Bash hook error: [sh run-node.sh]: failed; blocking because onFailure is "block"'
for i in call-1 call-2; do
    jq -nc --arg i "$i" --arg c "$cmd" '{type: "assistant", message: {content: [{type: "tool_use", id: $i, name: "Bash", input: {command: $c}}]}}' >>"$record"
    jq -nc --arg i "$i" --arg t "$text" '{type: "user", message: {content: [{type: "tool_result", tool_use_id: $i, is_error: true, content: $t}]}}' >>"$record"
done
jq -nc --arg t "$record" --arg c "$cmd" '{session_id: "s1", transcript_path: $t, tool_name: "Bash", tool_input: {command: $c}}' | bash "$hook" >/dev/null 2>&1
rc=$?
echo "third try after two refusals with no answer: exit $rc"
[ "$rc" = 0 ] || fail "a command refused twice with no answer cannot be sent again"

call='{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"git status"}}'
answer() {
    printf 'cat >/dev/null\n%s\n' "$2" > "$fx/scripts/hooks/demo-check.sh"
    out="$(printf '%s' "$call" | bash "$fx/.codex/run-hook.sh" --sandbox demo-check.sh 2>/dev/null)"
    reason="$(printf '%s' "$out" | jq -r 'select(.hookSpecificOutput.permissionDecision == "deny") | .hookSpecificOutput.permissionDecisionReason' 2>/dev/null)"
    printf '%s\n' "$1: ${reason:-the call runs}" | head -n 1
}

answer "pass, the check ends with zero" 'exit 0'
[ -z "$out" ] || fail "an ordinary call is refused"

answer "refusal, the check says no" 'echo "demo refusal" >&2; exit 2'
[ "$reason" = "demo refusal" ] || fail "a refusal does not keep its text"

answer "error, the check ends with one" 'exit 1'
case "$reason" in "no verdict from demo-check.sh (exit 1)"*) ;; *) fail "a check that ends with an error does not refuse the call by name" ;; esac

answer "killed, the check gets a signal" 'kill -KILL $$'
case "$reason" in "no verdict from demo-check.sh (exit 137)"*) ;; *) fail "a killed check does not refuse the call by name" ;; esac

answer "missing, the check calls a program that is not there" 'no_such_program_here; exit $?'
case "$reason" in "no verdict from demo-check.sh (exit 127)"*) ;; *) fail "a check that calls a missing program does not refuse the call by name" ;; esac

echo "EVIDENCE-CLAIM holds"
