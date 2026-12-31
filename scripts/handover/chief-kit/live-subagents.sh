#!/usr/bin/env bash
# scripts/handover/chief-kit/live-subagents.sh - list a Claude
# Code session's in-process subagents (Agent-tool children) that are still
# running, from OUTSIDE that session, so a chief never wraps, and a successor
set -u

SID="${CLAUDE_CODE_SESSION_ID:-}"
PROJECTS="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects"
while [ "$#" -gt 0 ]; do
    case "$1" in
        --session|--projects)
            [ "$#" -ge 2 ] || { echo "live-subagents: $1 needs a value" >&2; exit 2; }
            if [ "$1" = --session ]; then SID="$2"; else PROJECTS="$2"; fi
            shift 2 ;;
        *) echo "usage: live-subagents.sh [--session <session-id>] [--projects <dir>]" >&2; exit 2 ;;
    esac
done

case "$SID" in
    [0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]-[0-9a-f][0-9a-f][0-9a-f][0-9a-f]-[0-9a-f][0-9a-f][0-9a-f][0-9a-f]-[0-9a-f][0-9a-f][0-9a-f][0-9a-f]-[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]) ;;
    *) echo "live-subagents: no usable session id '${SID}' - cannot decide" >&2; exit 2 ;;
esac

poison_dirs() {
    if [ -n "${HIMMEL_SUBAGENT_STATE_DIR:-}" ]; then
        printf '%s\n' "${HIMMEL_SUBAGENT_STATE_DIR%/}.poison"
        return 0
    fi
    local uid
    uid="$(id -u)"
    if [ -d "/run/user/$uid" ] && [ -O "/run/user/$uid" ]; then
        printf '%s\n' "/run/user/$uid/himmel-subagent-poison"
    fi
    printf '%s\n' "/tmp/himmel-subagent-poison-$uid"
}

dir_unsafe() {
    local mode
    [ -L "$1" ] && return 0
    [ -d "$1" ] || return 0
    [ -O "$1" ] || return 0
    if [ "$(uname -s)" = Linux ]; then mode="$(stat -c %a "$1")"; else mode="$(stat -f %Lp "$1")"; fi
    case "$mode" in *00) return 1 ;; *) return 0 ;; esac
}

hash_of() {
    if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | awk '{print $1}'
    elif command -v shasum >/dev/null 2>&1; then shasum -a 256 "$1" | awk '{print $1}'
    fi
}

check_poison() {
    local pdir
    while IFS= read -r pdir; do
        [ -n "$pdir" ] || continue
        [ -e "$pdir" ] || [ -L "$pdir" ] || continue
        if dir_unsafe "$pdir" || [ -e "$pdir/$SID" ]; then
            echo "live-subagents: unknown - an append to the subagent record of session $SID failed ($pdir/$SID) - cannot decide" >&2
            exit 2
        fi
    done <<EOF
$(poison_dirs)
EOF
}
check_poison

record_complete() {
    local cwd="$1" rh="$2" s="$1/.claude/settings.json" l="$1/.claude/settings.local.json"
    [ -n "$cwd" ] && [ -n "$rh" ] && [ -f "$s" ] || return 1
    jq -e '
        def records: any(.hooks[]?; (.command // "") | tostring | contains("/scripts/hooks/record-subagent-state.sh"));
        def every: (.matcher // "" | tostring) | IN("", "*", ".*", "^.*$");
        def agent: every or ((.matcher | tostring) as $m | try ("Agent" | test("^(" + $m + ")$")) catch false);
        (.disableAllHooks != true) and (. as $s
            | all(("SessionStart", "SubagentStart", "SubagentStop", "Stop"); . as $e | any($s.hooks[$e][]?; records and every))
            and all(("PreToolUse", "PostToolUse", "PostToolUseFailure"); . as $e | any($s.hooks[$e][]?; records and agent)))' "$s" >/dev/null 2>&1 || return 1
    if [ -e "$l" ]; then
        jq -e '.disableAllHooks != true' "$l" >/dev/null 2>&1 || return 1
    fi
    [ "$(hash_of "$cwd/scripts/hooks/record-subagent-state.sh")" = "$rh" ]
}

REC="${HIMMEL_SUBAGENT_STATE_DIR:-$HOME/.himmel/state/subagent-state}/$SID.jsonl"
if [ -e "$REC" ]; then
    if ! [ -f "$REC" ] || ! [ -r "$REC" ]; then
        echo "live-subagents: unknown - subagent record $REC is unreadable - cannot decide" >&2
        exit 2
    fi
    if ! folded="$(jq -R -s -r '
        (split("\n") | .[:-1]) as $raw
        | [$raw | to_entries[] | {n: (.key + 1), o: (.value | try fromjson catch null)}] as $rows
        | ([$rows[] | select((.o | type) != "object" or .o.v != 1
                or ((.o.ev // null) | IN("session", "open", "close", "sweep") | not)) | .n] | first) as $bad
        | if $bad != null then "bad\t\($bad)" else
            [$rows[].o] as $L
            | [$L[] | select(.ev == "session")] as $S
            | (($L[0].ev // "") == "session" and ($L[0].src // "") == "SessionStart:startup") as $first
            | ($L[0].rh // "") as $rh
            | (($rh != "") and all($S[]; (.rh // "") == $rh)) as $rhok
            | ($S | last | .cwd // "") as $cwd
            | (reduce $L[] as $o ({k: {}, held: []};
                if $o.ev == "open" then
                    (.k[$o.key] // {}) as $was
                    | .k[$o.key] = {proc: ($o.proc // ""),
                        type: (if ($o.type // "") == "" then ($was.type // "") else $o.type end),
                        desc: (if ($o.desc // "") == "" then ($was.desc // "") else $o.desc end),
                        in: ($o.in // $was.in // null)}
                elif $o.ev == "close" then
                    del(.k[$o.key])
                    | if ($o.key | startswith("agent:")) then ($o.key[6:]) as $id
                        | .k |= with_entries(select(((.key | startswith("call:")) and .value.in == $id) | not))
                      else . end
                elif $o.ev == "sweep" then
                    ($o.proc // "") as $p | ($o.dead // []) as $dead
                    | def swept: .value.proc as $vp | $vp == $p or ($vp != "" and any($dead[]; . == $vp));
                    .held = ($o.held // [])
                    | .k |= with_entries(select((($o.key == "*" and $p != "" and (.key | startswith("call:") | not)) and swept) | not))
                    | .k as $left
                    | .k |= with_entries(
                        .value.in as $in
                        | (($in != null) and ($left["agent:" + ($in | tostring)] != null)) as $nested
                        | select(((.key | startswith("call:")) and swept and ($nested | not)) | not))
                else . end)) as $f
            | "head\t\($first)\t\($rhok)\t\($rh)\t\($cwd)\t\($f.held | join(" or "))",
              ($f.k | to_entries[] | "LIVE-SUBAGENT \(.key | sub("^(agent|call):"; "")) \(.value.type) \(.value.desc)")
          end' "$REC")"; then
        echo "live-subagents: unknown - subagent record $REC cannot be read - cannot decide" >&2
        exit 2
    fi
    case "$folded" in
        bad$'\t'*)
            echo "live-subagents: unknown - subagent record $REC line ${folded#bad$'\t'} is not a v1 record - cannot decide" >&2
            exit 2 ;;
    esac
    IFS=$'\t' read -r _ first rhok rh cwd held <<EOF
$(printf '%s\n' "$folded" | head -n 1)
EOF
    if [ "$first" = true ] && [ "$rhok" = true ] && record_complete "$cwd" "$rh"; then
        check_poison
        live="$(printf '%s\n' "$folded" | sed -n '2,$p' | grep -c '^LIVE-SUBAGENT ')"
        printf '%s\n' "$folded" | sed -n '2,$p'
        echo "live-subagents-source=record"
        if [ "$live" -gt 0 ]; then
            if [ -n "$held" ]; then
                echo "live-subagents: a child that ended without a stop record clears when this session's turn ends while no $held task is listed"
            else
                echo "live-subagents: a child that ended without a stop record clears when this session's turn ends"
            fi
        fi
        echo "live-subagents=$live"
        [ "$live" -eq 0 ]
        exit
    fi
fi

parent=""
for f in "$PROJECTS"/*/"$SID".jsonl; do
    [ -f "$f" ] || continue
    if [ -n "$parent" ]; then
        echo "live-subagents: more than one transcript for session $SID - cannot decide" >&2
        exit 2
    fi
    parent="$f"
done
if [ -z "$parent" ]; then
    echo "live-subagents: no transcript for session $SID under $PROJECTS - cannot decide" >&2
    exit 2
fi
if ! [ -r "$parent" ]; then
    echo "live-subagents: unreadable transcript $parent - cannot decide" >&2
    exit 2
fi

if ! launches="$(jq -n -r '
    reduce inputs as $o ({turns: 0, open: {}, task: {}, ended: {}};
        if ($o | type) != "object" or ($o.type | type) != "string" then error("not a record")
        elif ($o.type | IN("user", "assistant") | not) then
            if $o.type == "queue-operation" and $o.operation == "enqueue" then
                reduce ($o.content | strings | select(test("<status>(completed|failed|killed|stopped)</status>") and test("</task-notification>\\s*$"))
                        | capture("^\\s*<task-notification>\\s*<task-id>(?<task>[^<]+)</task-id>\\s*<tool-use-id>(?<id>[^<]+)</tool-use-id>")) as $n (.;
                    .ended[$n.id + " " + $n.task] = true)
            else . end
        elif ($o.message | type) != "object" or ($o.message.content | type | IN("array", "string") | not) then error("a turn of another form")
        elif $o.type == "assistant" and ($o.message.content | type) != "array" then error("a turn of another form")
        else
            .turns += 1
            | if $o.forkedFrom != null then .
              else
                reduce ($o.message.content | arrays | .[]) as $c (.;
                    if $o.type == "assistant" and $c.type == "tool_use" and ($c.name | IN("Agent", "Task", "Workflow")) then
                        .open[$c.id] = $c.name
                    elif $o.type == "user" and $c.type == "tool_result" then
                        if $c.is_error == true then .ended[$c.tool_use_id] = true
                        elif (($o.toolUseResult | objects | .agentId) // null) != null then .open[$c.tool_use_id] //= "Agent"
                        elif (($o.toolUseResult | objects | .resumedAgentId) // null) != null then .open[$o.toolUseResult.resumedAgentId] = "SendMessage"
                        elif .open[$c.tool_use_id] == "Workflow" then .task[$c.tool_use_id] = (($o.toolUseResult | objects | .taskId) // null)
                        else . end
                    else . end)
              end
        end)
    | if .turns == 0 then error("no turn") else . end
    | .ended as $ended | .task as $task
    | .open | to_entries[] | select($ended[.key] or (.value == "Workflow" and $ended[.key + " " + ($task[.key] // "")]) | not) | "\(.key)\t\(.value)"' "$parent" 2>/dev/null)"; then
    echo "live-subagents: transcript $parent holds no turn or a line of an unknown form - cannot decide" >&2
    exit 2
fi

subdir="${parent%.jsonl}/subagents"
if [ -e "$subdir" ] && ! { [ -d "$subdir" ] && [ -r "$subdir" ] && [ -x "$subdir" ]; }; then
    echo "live-subagents: unreadable registry $subdir - cannot decide" >&2
    exit 2
fi
entries="$(cat "$subdir"/agent-*.meta.json 2>/dev/null | jq -r '.toolUseId? // empty' 2>/dev/null
    for meta in "$subdir"/agent-*.meta.json; do meta="${meta##*/agent-}"; printf '%s\n' "${meta%.meta.json}"; done)"
while IFS=$'\t' read -r tuid name; do
    [ -n "$tuid" ] || continue
    if ! grep -q -x -F -e "$tuid" <<< "$entries"; then
        echo "live-subagents: the $name call $tuid of session $SID has no entry in $subdir - cannot decide" >&2
        exit 2
    fi
done <<EOF
$launches
EOF
for child in "$subdir"/agent-*.jsonl; do
    [ -f "$child" ] || continue
    if ! [ -f "${child%.jsonl}.meta.json" ]; then
        echo "live-subagents: child transcript $child has no registry entry - cannot decide" >&2
        exit 2
    fi
done
live=0
for meta in "$subdir"/agent-*.meta.json; do
    [ -f "$meta" ] || continue
    if ! fields=$(jq -r 'def f($else): (strings | select(. != "")) // $else;
        [(.toolUseId | f("-")), (.requestShape | f("-")), (.agentType | f("?")), (.description | f(""))] | @tsv' "$meta" 2>/dev/null); then
        echo "live-subagents: unreadable registry entry $meta - cannot decide" >&2
        exit 2
    fi
    IFS=$'\t' read -r tuid shape atype desc <<EOF
$fields
EOF
    if [ "$tuid" = - ]; then
        echo "live-subagents: registry entry $meta names no toolUseId - cannot decide" >&2
        exit 2
    fi
    case "$shape" in
        foreground|background) ;;
        *)
            echo "live-subagents: registry entry $meta has the unknown request shape '$shape' - cannot decide" >&2
            exit 2 ;;
    esac
    aid="$(basename "$meta" .meta.json)"
    aid="${aid#agent-}"
    sm_ids=$(grep -F -e "$aid" "$parent" | jq -r --arg a "$aid" '
        select(.type == "assistant")
        | .message.content[]? | select(.type == "tool_use" and .name == "SendMessage" and .input.to == $a) | .id' 2>/dev/null)
    sm_json=$(printf '%s\n' "$sm_ids" | jq -R . | jq -sc 'map(select(. != ""))')
    grep_args=(-e "$aid" -e "$tuid")
    while IFS= read -r smid; do
        [ -n "$smid" ] && grep_args+=(-e "$smid")
    done <<EOF
$sm_ids
EOF
    done_at=$(grep -F "${grep_args[@]}" "$parent" | jq -r --arg a "$aid" --arg t "$tuid" --arg s "$shape" --argjson sm "$sm_json" '
        select(
            (.type == "queue-operation" and .operation == "enqueue"
                and ((.content // "") | tostring
                    | (contains("<task-id>" + $a + "</task-id>")
                        or (contains("<agent-message from=\"" + $a + "\">") and contains("[Subagent hand-back]")))))
            or ($s == "foreground" and .type == "user"
                and any(.message.content[]?; .type == "tool_result" and .tool_use_id == $t))
            or ($s == "foreground" and .type == "user"
                and any(.message.content[]?; .type == "tool_result" and (.tool_use_id as $u | $sm | index($u))
                    and ((.content // "") | if type == "array" then ([.[] | .text? // empty] | join("\n")) else tostring end
                        | test("^\\s*\\{\"success\":true,\"message\":\"Resumed agent\\. Its final report follows"))))
        ) | .timestamp // empty' 2>/dev/null | sort | tail -n 1)
    if ! [ -f "${meta%.meta.json}.jsonl" ]; then
        echo "live-subagents: registry entry $meta has no child transcript - cannot decide" >&2
        exit 2
    fi
    if ! child_ts=$(jq -r '.timestamp // empty' "${meta%.meta.json}.jsonl" 2>/dev/null); then
        echo "live-subagents: unreadable child transcript ${meta%.meta.json}.jsonl - cannot decide" >&2
        exit 2
    fi
    child_at=$(printf '%s\n' "$child_ts" | sort | tail -n 1)
    if [ -z "$child_at" ]; then
        echo "live-subagents: child transcript ${meta%.meta.json}.jsonl names no time - cannot decide" >&2
        exit 2
    fi
    resumed_at=$(grep -F -e "$aid" "$parent" | jq -r --arg a "$aid" '
        select(.type == "user" and (.toolUseResult | objects | .resumedAgentId) == $a
            and (.toolUseResult.message | tostring | startswith("Resumed agent. Its final report follows") | not))
        | .timestamp // empty' 2>/dev/null | sort | tail -n 1)
    if [ -n "$done_at" ] && ! [[ "$child_at" > "$done_at" ]] && ! [[ "$resumed_at" > "$done_at" ]]; then
        continue
    fi
    echo "LIVE-SUBAGENT $aid $atype $desc"
    live=$((live + 1))
done

echo "live-subagents-source=fallback"
echo "live-subagents=$live"
[ "$live" -eq 0 ]
