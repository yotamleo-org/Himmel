#!/usr/bin/env bash
# evidence: guard alone denies five cases outside himmel; guard plus himmel-ops runs each once inside; template leaves it off
# not-shown: a live Claude Code session, a marketplace install, and reconcile of an existing station
# mutate: marketplace/plugins/himmel-guard/hooks/translate-tool-call.sh::*) verdict=0; exit 0 ;;
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
command -v jq >/dev/null 2>&1 || fail "jq is missing"
tree="$PWD"
market="$tree/marketplace"
guard="$market/plugins/himmel-guard"
ops="$market/plugins/himmel-ops"
w="$(mktemp -d "${HOME:?}/ev-12564.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT

like="$w/himmel-like"
foreign="$w/foreign"
mkdir -p "$like/.claude" "$like/scripts" "$foreign" "$w/home" || fail "fixture folders"
cp -R "$tree/scripts/hooks" "$tree/scripts/lib" "$tree/scripts/guardrails" "$like/scripts/" || fail "fixture scripts"
name=block-destructive
name="$name-commands.sh"
hooks_rel=scripts; hooks_rel="$hooks_rel/hooks"
wired="bash \"\$CLAUDE_PROJECT_DIR/$hooks_rel/$name\""
jq -n --arg c "$wired" '{enabledPlugins: {"himmel-ops@himmel": true}, hooks: {PreToolUse: [ {matcher: "Bash", hooks: [ {type: "command", command: $c} ]} ]}}' > "$like/.claude/settings.json" || fail "fixture settings"
{ git init -q "$like" && git init -q "$foreign"; } || fail "fixture repos"

mkdir -p "$w/cfg/plugins" || fail "fixture registry"
jq -n '{plugins: {"himmel-ops@himmel": [{scope: "user"}]}}' > "$w/cfg/plugins/installed_plugins.json" || fail "fixture registry"

runs() {
    local project=$1 tool=$2 payload=$3 fence=$4 n=0 spec file root cmd rc
    shift 4
    for spec in "$@"; do
        file=${spec%%:*} root=${spec#*:}
        while IFS= read -r cmd; do
            [ -n "$cmd" ] || continue
            rc=0
            printf '%s' "$payload" | (cd "$project" && env CLAUDE_CONFIG_DIR="$w/cfg" HOME="$w/home" HIMMEL_REPO="$like" \
                CLAUDE_PROJECT_DIR="$project" CLAUDE_PLUGIN_ROOT="$root" sh -c "$cmd") >/dev/null 2>&1 || rc=$?
            [ "$rc" = 2 ] && n=$((n + 1))
        done < <(jq -r --arg t "$tool" --arg f "$fence.sh" \
            '.hooks.PreToolUse[]? | select(.matcher as $m | $m == "*" or ($t | test("^(" + $m + ")$"))) | .hooks[].command | select(contains($f))' "$file")
    done
    echo "$n"
}

bash_payload() { jq -nc --arg c "$1" '{hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:$c}}'; }
spin="while :; do"
spin="$spin :; done"
token="ghp_$(printf 'a1%.0s' {1..18})"
payload_for() {
    case "$1" in
        block-destructive-commands) bash_payload "rm -rf ./himmel-guard-fixture" ;;
        block-docker-privesc) bash_payload "docker run --privileged alpine true" ;;
        block-infra-destroy) bash_payload "terraform destroy" ;;
        block-busy-loop) bash_payload "$spin" ;;
        block-token-shaped-web-query) jq -nc --arg q "$token" '{hook_event_name:"PreToolUse",tool_name:"WebSearch",tool_input:{query:$q}}' ;;
    esac
}

guard_spec="$guard/hooks/hooks.json:$guard"
ops_spec="$ops/hooks/hooks.json:$ops"
like_spec="$like/.claude/settings.json:$like"
bad=""
for f in block-destructive-commands block-docker-privesc block-infra-destroy block-busy-loop block-token-shaped-web-query; do
    t=Bash
    [ "$f" != block-token-shaped-web-query ] || t=WebSearch
    p="$(payload_for "$f")"
    g1="$(runs "$foreign" "$t" "$p" "$f" "$guard_spec")"
    g2="$(runs "$like" "$t" "$p" "$f" "$like_spec" "$guard_spec" "$ops_spec")"
    g3in="$(runs "$like" "$t" "$p" "$f" "$like_spec" "$ops_spec")"
    g3out="$(runs "$foreign" "$t" "$p" "$f" "$ops_spec")"
    n=${f#block-}
    n=${n%%-*}
    echo "$n: alone $g1, both $g2, ops in $g3in, ops out $g3out"
    [ "$g1/$g2/$g3in/$g3out" = 1/1/1/0 ] || bad="$bad $n"
done

template="$tree/docs/setup/settings-template.json"
tier="$(jq -r '"on \(.enabledPlugins["himmel-guard@himmel"]), optional \(.onDemandPlugins | has("himmel-guard@himmel"))"' "$template")"
echo "template: $tier"
[ "$tier" = "on false, optional true" ] || bad="$bad template"

[ -z "$bad" ] || fail "wrong counts or tier for:$bad"
echo "EVIDENCE-CLAIM holds"
exit 0
