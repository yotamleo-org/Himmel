#!/usr/bin/env bash
# evidence: the runner's ordinary denial contributes nothing, two crashes stay informational and a timeout brings the doctor's 24-hour count to three and warns
# verify: feature
# not-shown: a live agent session and delivery of a scheduled doctor report
# mutate: scripts/hooks/run-hook-with-bash.js::recordHookFault(ctx.hookInput, member, result);
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
w=$(mktemp -d "${TMPDIR:?}/ev-14401.XXXXXX") || fail "scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
export HOME="$w" CLAUDE_PROJECT_DIR="$w" HIMMEL_AGENT_FAULTS_FILE="$w/faults.jsonl"
unset RUN_HOOK_CHAIN_SKIP_LOG RUN_HOOK_CHAIN_RUN_LOG HIMMEL_FAULT_NOW
guard="$w/block-read-secrets.sh"
call() {
    local rc=0
    printf '%s\n' "$1" > "$guard" || fail "fixture"
    printf '%s' '{"tool_use_id":"call_probe","hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"true"}}' |
        RUN_HOOK_CHAIN_MEMBER_TIMEOUT_MS=500 node scripts/hooks/run-hook-with-bash.js --chain "$guard" >/dev/null 2>"$w/err" || rc=$?
    [ "$rc" = 2 ] || fail "expected refusal, got $rc"
}
doctor() { bash scripts/himmel-doctor.sh --root "$PWD" --only C128 --no-color | grep C128-agent-faults; }
call 'exit 2'
call 'exit 1'
call 'exit 1'
out=$(doctor) || fail "doctor did not answer"
echo "$out"
case "$out" in *'INFO C128-agent-faults'*'hook-crash=2'*) ;; *) fail "two crashes should be informational" ;; esac
call 'sleep 3'
out=$(doctor) || fail "doctor did not answer"
echo "$out"
case "$out" in *'WARN C128-agent-faults'*'hook-crash=2, hook-timeout=1'*) ;; *) fail "missing combined warning" ;; esac
echo "EVIDENCE-CLAIM holds"
