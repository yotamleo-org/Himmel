#!/usr/bin/env bash
# evidence: an rtk rewrite with no permissionDecision is allowed for a plain read-only ls and suppressed for a push or a secret-named read
# verify: fix
# mutate: scripts/hooks/rtk-hook-guard.sh:111
set -u
# not-shown: the auto-mode batch behaviour of a live model session (https://code.claude.com/docs/en/hooks); rtk is stubbed

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

unset CLAUDE_CONFIG_DIR HIMMEL_CONSOLE_LEG
root="${EVIDENCE_REPO:-$PWD}"
hook="$root/scripts/hooks/rtk-hook-guard.sh"
[ -f "$hook" ] || fail "the guard is absent"
command -v jq >/dev/null 2>&1 || fail "jq is absent"
w="$(mktemp -d "${TMPDIR:?}/ev-11996.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT

cat > "$w/rtk" <<'STUB'
#!/usr/bin/env bash
jq -c '{hookSpecificOutput:{hookEventName:"PreToolUse",updatedInput:{command:("rtk " + (.tool_input.command | sub("^head "; "read ")))}}}'
STUB
chmod +x "$w/rtk" || fail "fixture stub"

answer() {
    jq -nc --arg c "$1" '{tool_name:"Bash",tool_input:{command:$c}}' | PATH="$w:$PATH" bash "$hook"
}

out=$(answer 'ls')
echo "ls: ${out:-<no rewrite>}"
[ "$(printf '%s' "$out" | jq -r '.hookSpecificOutput.permissionDecision // empty')" = allow ] || fail "a plain ls rewrite carries no allow"
for cmd in 'git push' 'head secrets.txt'; do
    out=$(answer "$cmd")
    echo "$cmd: ${out:-<no rewrite>}"
    [ -z "$out" ] || fail "an undecided rewrite of '$cmd' was forwarded"
done
echo "EVIDENCE-CLAIM holds"
