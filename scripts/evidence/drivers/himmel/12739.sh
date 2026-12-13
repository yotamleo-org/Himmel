#!/usr/bin/env bash
# billed-exempt: hermetic Check 25 hook-probe driver; feeds literal codex exec text to block-rogue-codex-exec.sh stdin and never invokes codex
# evidence: Optional workflow guards are off by default and re-enableable from config: native orchestration tools and plain codex exec are allowed, while patient-data egress and codex bypass flags stay refused.
# not-shown: A live Antigravity or Codex session, the Claude Code schedule and subagent hooks, and the worktree ceiling consumers.
set -uo pipefail
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup_error() { echo 'Workflow-guard fixture setup failed' >&2; exit 2; }

guards=scripts/lib/workflow-guards.sh
hooks=scripts/hooks
adapter=$hooks/antigravity-hook-adapter.sh
rogue=$hooks/block-rogue-codex-exec.sh
[[ -f $adapter && -f $rogue ]] || setup_error
[[ -f $guards ]] || fail "workflow-guard switches absent"
command -v jq >/dev/null 2>&1 || setup_error
command -v node >/dev/null 2>&1 || setup_error

repo=$(pwd -P)
work=$(mktemp -d "${TMPDIR:?}/guards.XXXXXX") || setup_error # prim-ok: isolated evidence sandbox
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/home" "$work/off" "$work/on" || setup_error

keys='antigravity_orchestration chief_dispatch worktree_ceiling'
printf '{"policy":{"workflowGuards":{"antigravity_orchestration":true,"chief_dispatch":true,"worktree_ceiling":true}}}\n' \
    > "$work/on/config.json" || setup_error

clean() {
    local cfg="$1"
    shift
    env -i HOME="$work/home" PATH="$PATH" TMPDIR="$work" HIMMEL_CONFIG_DIR="$cfg" "$@"
}

for key in $keys; do
    rc=0; clean "$work/off" bash "$guards" enabled "$key" || rc=$?
    [[ $rc == 1 ]] || fail "$key is not off by default (exit $rc)"
    rc=0; clean "$work/on" bash "$guards" enabled "$key" || rc=$?
    [[ $rc == 0 ]] || fail "$key cannot be turned on (exit $rc)"
    echo "$key: off by default (exit 1), on from config.json (exit 0)"
done

agy() {
    local cfg="$1" tool="$2" args="$3" cwd="${4:-$repo}"
    jq -cn --arg t "$tool" --argjson a "$args" --arg cwd "$cwd" \
        '{hookEventName:"PreToolUse",conversationId:"conv-1",cwd:$cwd,toolCall:{id:"call_1",name:$t,args:$a}}' \
        | clean "$cfg" bash "$adapter" 2>/dev/null
}

for tool in swarm run_workflow; do
    out=$(agy "$work/off" "$tool" '{}') || setup_error
    [[ -z $out ]] || fail "$tool denied in the default config"
    out=$(agy "$work/on" "$tool" '{}') || setup_error
    [[ $(jq -r '.decision // empty' <<<"$out") == deny ]] || fail "$tool not denied with the guard on"
    echo "$tool: allowed by default, denied with the guard on"
done

vault="$work/vault"
mkdir -p "$vault" || setup_error
git -C "$vault" init -q -b main || setup_error
git -C "$vault" -c user.email=ev -c user.name=ev commit -q --allow-empty -m init || setup_error
touch "$vault/.salus" || setup_error
out=$(agy "$work/off" search_web '{"query":"x"}' "$vault") || setup_error
[[ $(jq -r '.decision // empty' <<<"$out") == deny && $(jq -r '.reason' <<<"$out") == *salus* ]] \
    || fail "patient-data egress allowed in the default config"
echo 'search_web in a salus vault: still denied by the egress fence'

codex_rc() {
    local rc=0
    jq -cn --arg c "$1" '{tool_name:"Bash",tool_input:{command:$c}}' \
        | clean "$work/off" bash "$rogue" >/dev/null 2>&1 || rc=$?
    printf '%s' "$rc"
}

rc=$(codex_rc 'codex exec hi')
[[ $rc == 0 ]] || fail "plain codex exec refused by default (exit $rc)"
echo 'codex exec: allowed by default (exit 0)'
for flag in --yolo --dangerously-bypass-approvals-and-sandbox; do
    rc=$(codex_rc "codex exec $flag hi")
    [[ $rc == 2 ]] || fail "codex exec $flag not refused (exit $rc)"
    echo "codex exec $flag: still refused (exit 2)"
done
echo 'EVIDENCE-CLAIM holds'
