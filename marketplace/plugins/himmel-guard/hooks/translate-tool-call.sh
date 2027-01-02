#!/usr/bin/env bash
# translate-tool-call.sh <guard.sh>: runs <guard.sh> on the hook payload in Claude's shape.
SECONDS=0
set -u

verdict=2 limit=8 group='' watcher=''
trap 'exit "$verdict"' EXIT
[ -n "${LC_ALL:-}${LANG:-}" ] || export LANG=C
check=''
[ "$#" -eq 0 ] || check=${!#}
[ "$check" != --himmel-skip ] || check=''
check=${check##*/}
check=${check%.sh}
[[ ${BASH_VERSINFO[5]} != *darwin* || $check = block-token-shaped-web-query ]] || export LC_ALL=C

refuse() {
    echo "himmel-guard: ${check:-a check (none was named)} could not answer ($1), so this call was not run. Try it once more. If it keeps happening, the user can turn the plugin off: type /plugin disable himmel-guard@himmel in Claude Code and then /reload-plugins, or run claude plugin disable himmel-guard@himmel in a terminal in the project's folder and start Claude Code again." >&2
    exit 2
}

end_groups() {
    [ -z "$group" ] || kill -KILL -- "-$group" 2>/dev/null
    [ -z "$watcher" ] || kill -KILL -- "-$watcher" 2>/dev/null
}
trap 'end_groups; refuse "its wrapper was interrupted"' HUP INT TERM
case "${BASH_SOURCE[0]}" in */*) hook_dir=${BASH_SOURCE[0]%/*} ;; *) hook_dir=. ;; esac
if ! { [ -r "$hook_dir/lib/hook-jq.sh" ] && . "$hook_dir/lib/hook-jq.sh"; } 2>/dev/null; then echo "translate-tool-call.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi

run_check() {
    local rc=0 left=$((limit - SECONDS))
    [ "$left" -gt 0 ] || refuse "stopped after $limit seconds"
    set -m
    { printf '%s' "$1" | bash "$guard"; } &
    group=$!
    (sleep "$left"; kill -KILL -- "-$group") </dev/null >/dev/null 2>&1 &
    watcher=$!
    set +m
    wait "$group" 2>/dev/null || rc=$?
    { end_groups; wait "$watcher"; } 2>/dev/null
    case "$rc" in
        0 | 2)
            verdict=$rc
            exit "$rc" ;;
        137) [ "$SECONDS" -lt "$limit" ] || refuse "stopped after $limit seconds" ;;
    esac
    refuse "it ended with code $rc"
}

wired_by_project() {
    local tool text settings="$CLAUDE_PROJECT_DIR/.claude/settings.json"
    [ -f "$settings" ] && [ -r "$settings" ] || return 1
    text=$(<"$settings")
    case "$text" in *"$1"*|*'\u'*) ;; *) return 1 ;; esac
    tool=$(printf '%s' "$2" | jq -r '.tool_name | strings' 2>/dev/null) || return 1
    # shellcheck disable=SC2016
    local dir='"([^"`(\s]*/)?' name=${1//./[.]} any file shim rest launch chain entry started path found=1 body='b=$(p=$CLAUDE_PROJECT_DIR; cd -P -- "$p" 2>/dev/null && p=$PWD; case $p in ("") p=/ ;; (//*) p=${p#/} ;; esac; case "$HOME/" in ("$p"/*) p=/ ;; esac; IFS=:; set -f; for d in $PATH /bin /usr/bin; do case $d in (/*) cd -P -- "$d" 2>/dev/null || continue ;; (*) continue ;; esac; d=$PWD; case $d in (//*) d=${d#/} ;; esac; case $d/ in ("$p"/*) continue ;; esac; [ -f "$d/bash" ] && [ -x "$d/bash" ] && { printf %s "$d/bash"; exit; }; done); [ -n "$b" ] || { echo "himmel: found no bash outside the project, so the checks were not run" >&2; exit 127; }; exec "$b" -p "$0" "$@"'
    any="${dir}[^\"/\\s]*[.]sh\""
    file="($dir$name\"|([A-Za-z0-9_./-]*/)?$name)"
    shim="command -p sh ${dir}run-node[.]sh\""
    rest=" ${dir}run-hook-with-bash[.]js\"( --chain( --each| --entry-timeout-s=[0-9]+)*( $any)*)? $file( $any)*"
    launch="($shim|node)$rest"
    chain="($launch|if \\[ -f ${dir}run-node[.]sh\" \\]; then $shim$rest; else $launch; fi)"
    entry="\\[ -f ${dir}phase-entry[.]sh\" \\] \\|\\| \\{ echo \"[^\"\$\`\\\\]*\" >&2; exit 2; \\}; HIMMEL_ENTRY_VERDICT=1 command -p sh -c 'BODY' ${dir}phase-entry[.]sh\""
    entry="$entry PreToolUse [a-z-]+ [0-9]+ '$chain'; c=[$][?]; case [$]c in 90\\) exit 0 ;; 2\\) ;; (127\\) echo \"[^\"\$\`\\\\]*\" >&2 ;; )?\\*\\) echo \"([^\"\$\`\\\\]|[$]c(?![A-Za-z0-9_]))*\" >&2 ;; esac; exit 2"
    guarded="if \\[ -f $file \\]; then bash $file; fi"
    started="\\A((command -p )?bash $file|$guarded|$chain|$entry)\\s*\\z"
    while IFS= read -r path; do
        if [ "$path" = node ]; then command -v node >/dev/null || return 1; continue; fi
        path=${path//\$\{CLAUDE_PROJECT_DIR\}/$CLAUDE_PROJECT_DIR}
        path=${path//\$CLAUDE_PROJECT_DIR/$CLAUDE_PROJECT_DIR}
        [ -f "$path" ] && [ -r "$path" ] || return 1
        found=0
    done < <(jq -r --arg started "$started" --arg t "$tool" --arg body "$body" --arg path "\\Anode(?= )|[^\\s\"]*(?:$name|run-node[.]sh|run-hook-with-bash[.]js)" '.hooks.PreToolUse[]?
        | select((.matcher // "") as $m | $m == "" or $m == "*" or ($t | test("^(" + $m + ")$")))
        | .hooks[]? | select(has("if") | not) | select(.async != true) | .command | strings
        | select(contains("BODY") | not) | split($body) | join("BODY")
        | sub("; else echo \"himmel: hook script missing [^\"`\\\\]*\" >&2; exit 0; fi\\z"; "; fi")
        | sub("if \\[ -f (?<s>\"[$]CLAUDE_PROJECT_DIR/scripts/hooks/lib/project-check[.]sh\") \\]; then bash \\k<s> (?<f>\"[^\"]*\"); else echo \"himmel: [$]CLAUDE_PROJECT_DIR/scripts/hooks/lib/project-check[.]sh is missing, so the call was refused[^\"$`\\\\]*\" >&2; exit 2; fi"; "bash \(.f)")
        | select(test($started)) | scan($path)' "$settings" 2>/dev/null)
    return "$found"
}

wired_for_user() {
    local tool file path found named=false
    case "$(cat "$CLAUDE_PROJECT_DIR/.claude/settings.json" 2>/dev/null)" in *"$1"*) named=true ;; esac
    tool=$(printf '%s' "$2" | jq -r '.tool_name | strings' 2>/dev/null) || return 1
    for file in "$CLAUDE_PROJECT_DIR/.claude/settings.local.json" "${CLAUDE_CONFIG_DIR:-${HOME:-}/.claude}/settings.json"; do
        [ -f "$file" ] && [ -r "$file" ] || continue
        found=1
        while IFS= read -r path; do
            found=1
            [ -f "${path:1}" ] && [ -r "${path:1}" ] || break
            [ "${path:0:1}" = r ] || [ -x "${path:1}" ] || break
            found=0
        done < <(jq -r --arg t "$tool" --arg name "${1//./[.]}" --argjson named "$named" '[.hooks.PreToolUse[]?
            | select((.matcher // "") as $m | $m == "" or $m == "*" or ($t | test("^(" + $m + ")$")))
            | .hooks[]? | select(has("if") | not) | select(.async != true) | .command | strings
            | (capture("\\AGUARDRAIL_BASH=\"(?<bash>([A-Za-z]:)?/([^\"$`\\\\\r\n]*/)?bash([.]exe)?)\" \"(?<node>([A-Za-z]:)?/([^\"$`\\\\\r\n]*/)?node(js)?([.]exe)?)\" \"(?<skip>([A-Za-z]:)?/[^\"$`\\\\\r\n]*/scripts/hooks/guardrail-skip-in-himmel[.]js)\" \"(?<check>([A-Za-z]:)?/[^\"$`\\\\\r\n]*/scripts/hooks/" + $name + ")\"\\z") | select($named | not) | ["x" + .bash, "x" + .node, "r" + .skip, "r" + .check]),
              (capture("\\Aif \\[ -f \"(?<check>([A-Za-z]:)?/[^\"$`\\\\\r\n]*/scripts/hooks/" + $name + ")\" \\]; then bash \"\\k<check>\"; else echo \"himmel: hook script missing [^\"$`\\\\]*\" >&2; exit 0; fi\\z") | ["r" + .check])]
            | last // empty | .[]' "$file" 2>/dev/null)
        [ "$found" = 1 ] || return 0
    done
    return 1
}

himmel_ops_active() {
    local f files=() config="${CLAUDE_CONFIG_DIR:-${HOME:-}/.claude}"
    for f in "$config/settings.json" \
        "$CLAUDE_PROJECT_DIR/.claude/settings.json" "$CLAUDE_PROJECT_DIR/.claude/settings.local.json"; do
        [ ! -f "$f" ] || files+=("$f")
    done
    [ "${#files[@]}" -gt 0 ] || return 1
    jq -ne --arg p "$CLAUDE_PROJECT_DIR" --slurpfile i "$config/plugins/installed_plugins.json" '
        ([$i | last | .plugins["himmel-ops@himmel"][]? | select(.scope == "user" or .scope == "managed" or .projectPath == $p)] != [])
        and ([inputs | .enabledPlugins // {} | select(has("himmel-ops@himmel")) | .["himmel-ops@himmel"]] | last == true)' \
        "${files[@]}" >/dev/null 2>&1
}

input=$(cat && printf x) || refuse "the hook payload could not be read"
input=${input%x}

if [ "${1:-}" = --himmel-skip ]; then
    shift
    name=${1##*/}
    if [ -n "${CLAUDE_PROJECT_DIR:-}" ]; then
        if wired_by_project "$name" "$input" || wired_for_user "$name" "$input"; then verdict=0; exit 0; fi
        scope=out
        if himmel_ops_active; then scope=$(sh "${0%/*}/lib/himmel-scope.sh" scope "$CLAUDE_PROJECT_DIR"); fi
        case "$scope" in
            himmel | adopted)
                case "$name" in
                    block-destructive-commands.sh) ;;
                    block-docker-privesc.sh | block-infra-destroy.sh)
                        if [ -f "$CLAUDE_PROJECT_DIR/scripts/hooks/$name" ]; then verdict=0; exit 0; fi ;;
                    *) verdict=0; exit 0 ;;
                esac ;;
        esac
    fi
fi

guard=${1:-}
[ -n "$guard" ] || refuse "no check was named"
if [ "${guard##*/}" = block-busy-loop.sh ] && [ ! -e "$guard" ]; then verdict=0; exit 0; fi
table="$(cd "$(dirname "$0")" && pwd)/lib/harness-tool-map.json"

command -v jq >/dev/null 2>&1 || refuse "jq is not installed. Install it, or turn the plugin off"

kind=$(printf '%s' "$input" | jq -rs 'if length == 1 and (.[0] | type) == "object" and (.[0].tool_name | type) == "string" then "tool" else "other" end' 2>/dev/null) || kind=other
[ "$kind" = tool ] || run_check "$input"
if [ "$(printf '%s' "$input" | jq -r '.toolInputTruncated == true and .hook_event_name != "PostToolUse" and .hook_event_name != "PostToolUseFailure"')" != false ]; then
    refuse "the harness cut the tool input short, so no check can judge all of it"
fi

shape='type == "object"
    and (.tools | type) == "object"
    and (.mcp_servers | type) == "array"
    and all(.mcp_servers[]; type == "string")
    and (.events | type) == "object"
    and all(.events[]; type == "string")
    and all(.tools[]; type == "object" and (.claude | type) == "string"
        and (.allow | type) == "array" and all(.allow[]; type == "string")
        and ((has("empty") | not) or ((.empty | type) == "array" and all(.empty[]; type == "string")))
        and ((has("keys") | not) or ((.keys | type) == "object" and all(.keys[]; type == "string"))))'
if ! { tbl=$(cat "$table" 2>/dev/null) && printf '%s' "$tbl" | jq -se "length == 1 and (.[0] | $shape)" >/dev/null 2>&1; }; then
    refuse "its tool table $table is missing, unreadable or malformed"
fi

out=$(printf '%s' "$input" | jq -c --argjson t "$tbl" '
    def obj: type == "object";
    def mapevent: .hook_event_name as $ev
        | if ($ev | type) == "string" and ($t.events | has($ev)) then .hook_event_name = $t.events[$ev] else . end;
    .tool_name as $n
    | if ($t.tools | has($n)) then
        $t.tools[$n] as $e
        | (if .hook_event_name == "PostToolUse" or .hook_event_name == "PostToolUseFailure" then .
           elif (.tool_input | obj) | not then error("\($n): tool input is not an object")
           else . as $p
             | (($p.tool_input | keys_unsorted) - $e.allow) as $extra
             | [($e.empty // [])[] | . as $k | select(($p.tool_input | has($k)) and $p.tool_input[$k] != "") | $k] as $filled
             | if $extra != [] then error("\($n): tool input key \($extra[0] | tojson) is not allowed")
               elif $filled != [] then error("\($n): tool input key \($filled[0] | tojson) must be empty")
               elif any(.. | numbers; isinfinite or isnan or fabs > 9007199254740991) then error("\($n): payload holds an out-of-range number")
               else . end
           end)
        | .tool_name = $e.claude
        | if (.tool_input | obj) then
            reduce (($e.keys // {}) | to_entries[]) as $k (.;
                if (.tool_input | has($k.key)) | not then .
                elif .tool_input | has($k.value) then
                    (if .tool_input[$k.key] == .tool_input[$k.value] then . else error("two different values under \($k.key) and \($k.value)") end)
                else .tool_input |= with_entries(if .key == $k.key then .key = $k.value else . end) end)
          else . end
        | mapevent
    elif ($n | startswith("mcp__") | not)
        and (($n | index("__")) as $i | $i != null and $i > 0 and ($n | length) > $i + 2
            and ($n[:$i] as $s | any($t.mcp_servers[]; . == $s))) then
        (if (.tool_input | obj) and .tool_input.tool_name == $n and (.tool_input.tool_input | obj)
         then .tool_input = .tool_input.tool_input else . end)
        | .tool_name = "mcp__" + $n
        | mapevent
    else null end') || refuse "the tool call could not be translated, see jq's error above"

[ "$out" != null ] || run_check "$input"
run_check "$out"$'\n'
