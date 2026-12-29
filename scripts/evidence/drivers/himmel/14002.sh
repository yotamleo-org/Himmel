#!/usr/bin/env bash
# evidence: the guard plugin refuses when a check cannot answer
# verify: fix
# not-shown: a live Claude Code session (https://code.claude.com/docs/en/hooks), a Mac, the 8 second limit
# mutate: marketplace/plugins/himmel-guard/hooks/translate-tool-call.sh::wait "$group"
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
command -v jq >/dev/null 2>&1 || fail "jq is missing"
w="$(mktemp -d "${HOME:?}/ev-14002.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
cp -R "$PWD/marketplace/plugins/himmel-guard" "$w/plugin" || fail "fixture plugin"
mkdir -p "$w/project" "$w/home" || fail "fixture folders"
made_up="$w/check.sh"
wrapper="$w/plugin/hooks/translate-tool-call.sh"
payload='{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"ls"}}'

bad=""
for end in "exit 0" "exit 2" "exit 1" "exit 127" 'kill -s SEGV $$'; do
    printf '#!/usr/bin/env bash\n%s\n' "$end" > "$made_up" || fail "fixture check"
    rc=0
    printf '%s' "$payload" | env HOME="$w/home" CLAUDE_PROJECT_DIR="$w/project" bash "$wrapper" "$made_up" >/dev/null 2>&1 || rc=$?
    echo "check ends with '$end': the plugin ends with $rc"
    case "$end" in
        "exit 0") [ "$rc" = 0 ] || bad="$bad allow" ;;
        *) [ "$rc" = 2 ] || bad="$bad [$end]" ;;
    esac
done

rows="$(jq -r '[.hooks.PreToolUse[].hooks[] | .onFailure // "unset"] | join(" ")' "$w/plugin/hooks/hooks.json")"
[ "$rows" = "block block block block block" ] || fail "a hook row does not refuse when it fails: $rows"

[ -z "$bad" ] || fail "wrong code for:$bad"
echo "EVIDENCE-CLAIM holds"
exit 0
