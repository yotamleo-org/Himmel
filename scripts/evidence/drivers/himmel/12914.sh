#!/usr/bin/env bash
# evidence: a T3 launch of a build, spec, judge, audit or critic-plan thread on the bare or unnamed claudeAgent instance is refused, even with a REASON line, and the kind's own worker profile is allowed.
# not-shown: a live T3 launch (the PreToolUse payload is fed to the hook), the other kinds in claude_instances, macOS
# mutate: scripts/hooks/guard-t3-route.sh::case "$(printf '%s' "$named" | tr '[:upper:]' '[:lower:]')" in '' | claudeagent | claude | anthropic | native) bare=1 ;; esac
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
root="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-12914.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
export HOME="$w" HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_LANE_POLICY_PATH="$w/no-lane-policy.json"
export HIMMEL_USAGE_STORE="$w"
export HIMMEL_ROUTE_CLASS="himmel-code"
unset ROUTE_GUARD_OK T3CODE_HOME

launch() {
    local kind="$1" instance="$2" model="$3" effort="$4" reason="${5:-}"
    jq -cn --arg k "$kind" --arg i "$instance" --arg m "$model" --arg e "$effort" --arg why "$reason" '
        {tool_name:"mcp__t3-code__delegate_task",
         tool_input:{task:("ROUTE: " + $k + (if $why == "" then "" else "\nREASON: " + $why end) + "\nbody"),
             target:({providerInstanceId:$i,model:$m,options:[{id:"effort",value:$e}]} | with_entries(select(.value != "")))}}' \
        | bash "$root/scripts/hooks/guard-t3-route.sh" >/dev/null 2>"$w/err"
    rc=$?
}

why='the diff touches the CR scorer and needs the deeper model'
while read -r kind profile; do
    read -r model effort < <(node "$root/scripts/lanes/route.mjs" ask --kind "$kind" --no-lanes | jq -r 'select((.model // "") != "" and (.effort // "") != "") | "\(.model) \(.effort)"')
    [ -n "${effort:-}" ] || fail "the router names no model and effort for $kind"
    for inst in claudeAgent ''; do
        launch "$kind" "$inst" "$model" "$effort" "$why"
        [ "$rc" = 2 ] || fail "$kind on ${inst:-no instance} was not refused (exit $rc)"
        grep -qF "$profile" "$w/err" || fail "the $kind refusal does not name $profile"
        echo "$kind on ${inst:-no instance}, with a REASON: refused, naming $profile"
    done
    launch "$kind" '' '' '' "$why"
    [ "$rc" = 2 ] || fail "$kind with no instance and no model was not refused (exit $rc)"
    grep -qF "$profile" "$w/err" || fail "the $kind refusal does not name $profile"
    echo "$kind with no instance and no model, with a REASON: refused, naming $profile"
    launch "$kind" "$profile" "$model" "$effort"
    [ "$rc" = 0 ] || fail "$kind on $profile was refused (exit $rc)"
    echo "$kind on $profile: allowed"
done <<'EOF'
build claudeAgent_worker-impl
spec claudeAgent_worker-impl
judge claudeAgent_console-judge
audit claudeAgent_auditor
critic-plan claudeAgent_lane-review
EOF

echo "EVIDENCE-CLAIM holds"
