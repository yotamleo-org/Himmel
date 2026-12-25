#!/usr/bin/env bash
# billed-exempt: feeds literal codex exec text to a hook's stdin and never invokes codex
# evidence: Three optional checks look at the command first and ask whether they are switched on only when they would act: a plain ls starts no node, and what they refuse or let pass is unchanged, switched on and off (https://github.com/yotamleo-org/Himmel).
# verify: fix
# mutate: scripts/hooks/block-subagent-park.sh::[ "$deny" = "1" ] || exit 0::+1
# not-shown: the time saved inside a live session, and the checks on macOS and Windows (https://man7.org)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
. scripts/lib/prim.sh || fail "no scripts/lib/prim.sh"
w="$(tmpdir)" || fail "no scratch folder"
trap 'rm -rf "$w"' EXIT

mkdir -p "$w/bin" "$w/home" "$w/on" "$w/off" || fail "cannot build the fixture"
node="$(command -v node)" || fail "no node"
printf '#!/bin/sh\necho started >> "%s/node.log"\nexec "%s" "$@"\n' "$w" "$node" > "$w/bin/node"
chmod +x "$w/bin/node" || fail "cannot write the node counter"
echo '{}' > "$w/off/config.json"
echo '{"policy":{"workflowGuards":{"rogue_claude_schedule":true,"rogue_codex_exec":true,"subagent_park":true}}}' > "$w/on/config.json"

run() {
    local mode="$1" hook="$2" input="$3"
    rm -f "$w/node.log"
    rc=0
    printf '%s' "$input" | env HOME="$w/home" HIMMEL_CONFIG_DIR="$w/$mode" PATH="$w/bin:$PATH" bash "scripts/hooks/$hook.sh" >/dev/null 2>&1 || rc=$?
    starts=0
    [ ! -e "$w/node.log" ] || starts=$(grep -c . "$w/node.log")
}

ls_call='{"tool_name":"Bash","tool_input":{"command":"ls -la"}}'
slow=0
for row in \
    'block-rogue-claude-schedule|{"tool_name":"Bash","tool_input":{"command":"echo x | crontab - ; /usr/bin/claude x"}}' \
    'block-rogue-codex-exec|{"tool_name":"Bash","tool_input":{"command":"codex exec hi"}}' \
    'block-subagent-park|{"agent_id":"a","tool_name":"Bash","tool_input":{"command":"sleep 9","run_in_background":true}}'; do
    hook="${row%%|*}" hit="${row#*|}"
    for mode in on off; do
        run "$mode" "$hook" "$ls_call"
        echo "$hook, switched $mode, ls: exit $rc, node started $starts times"
        [ "$rc" -eq 0 ] || fail "$hook refused ls"
        slow=$((slow + starts))
        run "$mode" "$hook" "$hit"
        echo "$hook, switched $mode, a call it is made for: exit $rc"
        case "$mode" in on) want=2 ;; *) want=0 ;; esac
        [ "$rc" -eq "$want" ] || fail "$hook, switched $mode: exit $rc instead of $want"
    done
done
[ "$slow" -eq 0 ] || fail "node started $slow times for ls"
echo "EVIDENCE-CLAIM holds"
