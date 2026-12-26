#!/usr/bin/env bash
# evidence: a command refused twice in one folder is refused a third time there and passes this check in another folder.
# verify: fix
# mutate: scripts/hooks/guard-identical-denied-retry.sh::and ($pcwd == "" or $w == null or $w == $pcwd)
# not-shown: a real session of Claude Code, whose record is written by hand here, and macOS with its own shell (https://support.apple.com/102360)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

hook="$PWD/scripts/hooks/guard-identical-denied-retry.sh"
w="$(mktemp -d "${TMPDIR:?}/ev-folder.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
record="$w/record.jsonl"
cmd='bash scripts/foo.sh --flag'

for i in call-1 call-2; do
    jq -nc --arg i "$i" --arg c "$cmd" '{type: "assistant", cwd: "/work/a", message: {content: [{type: "tool_use", id: $i, name: "Bash", input: {command: $c}}]}}' >>"$record"
    jq -nc --arg i "$i" '{type: "user", cwd: "/work/a", message: {content: [{type: "tool_result", tool_use_id: $i, is_error: true, content: "This command requires approval"}]}}' >>"$record"
done

try() {
    jq -nc --arg t "$record" --arg c "$cmd" --arg d "$1" '{session_id: "s1", cwd: $d, transcript_path: $t, tool_name: "Bash", tool_input: {command: $c}}' | bash "$hook" >/dev/null 2>&1
    rc=$?
    echo "   third try of the same command in $1: exit $rc"
}

echo "the command was refused twice in /work/a"
try /work/a
[ "$rc" = 2 ] || fail "the third try in the same folder passes (exit $rc)"
try /work/b
[ "$rc" = 0 ] || fail "another folder is refused (exit $rc)"
echo "EVIDENCE-CLAIM holds"
