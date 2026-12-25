#!/usr/bin/env bash
# evidence: a command that was refused once passes this check at its second try although the session's record holds the refusal twice, and the third identical try is still refused.
# verify: fix
# mutate: scripts/hooks/guard-identical-denied-retry.sh::and (.seen[$it.tool_use_id] | not)
# not-shown: a real session of Claude Code, whose record is written by hand here, and macOS with its own shell (https://support.apple.com/102360)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

hook="$PWD/scripts/hooks/guard-identical-denied-retry.sh"
w="$(mktemp -d "${TMPDIR:?}/ev-once.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
record="$w/record.jsonl"
cmd='bash scripts/foo.sh --flag'

refused() {
    jq -nc --arg i "$1" --arg c "$cmd" '{type: "assistant", message: {content: [{type: "tool_use", id: $i, name: "Bash", input: {command: $c}}]}}' >"$w/rows"
    jq -nc --arg i "$1" '{type: "user", message: {content: [{type: "tool_result", tool_use_id: $i, is_error: true, content: "This command requires approval"}]}}' >>"$w/rows"
    cat "$w/rows" >>"$record"
    jq -c '.type = "api-request-blob"' "$w/rows" >>"$record"
}

try() {
    jq -nc --arg t "$record" --arg c "$cmd" '{session_id: "s1", transcript_path: $t, tool_name: "Bash", tool_input: {command: $c}}' | bash "$hook" >/dev/null 2>&1
    rc=$?
    echo "   try $1 of the same command: exit $rc"
}

echo "1. the command was refused once, and the record holds that twice"
refused call-1
try 2
second=$rc
echo "2. it was refused a second time, and the record holds that twice too"
refused call-2
try 3
[ "$rc" = 2 ] || fail "the third try passes (exit $rc)"
[ "$second" = 0 ] || fail "the second try is refused (exit $second)"
echo "EVIDENCE-CLAIM holds"
