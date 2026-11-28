#!/usr/bin/env bash
# scripts/handover/chief-kit/live-subagents.sh - list a Claude
# Code session's in-process subagents (Agent-tool children) that are still
# running, from OUTSIDE that session, so a chief never wraps, and a successor
# never closes it, while a judge call's result is still in flight.
#
# Usage: live-subagents.sh [--session <session-id>] [--projects <dir>]
#   --session   defaults to $CLAUDE_CODE_SESSION_ID (the caller's own session:
#               the wrap gate a chief runs on itself)
#   --projects  defaults to ${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects (the
#               fallback's transcripts only)
#
# The signal:
#   - The record: scripts/hooks/record-subagent-state.sh, wired on Claude Code's
#     documented hook events, appends one v1 line per event to
#     ${HIMMEL_SUBAGENT_STATE_DIR:-$HOME/.himmel/state/subagent-state}/<sid>.jsonl.
#     A child opens on SubagentStart and the Agent tool's launch, closes on
#     SubagentStop and the tool's return or failure, and each Stop sweeps its own
#     process's calls, or everything of its process once its background tasks
#     hold nothing agent-like; a sweep also closes the keys of recorded processes
#     it found not running. No clock ever closes a key. With a complete record
#     (it starts at SessionStart:startup, its project still wires the recorder on
#     all seven events with hooks enabled, and the recorder still hashes to the
#     rh every session line pinned), this script reads nothing else.
#   - A poison marker (a failed or late `open`) in a poison directory, an unsafe
#     poison directory, or a record line that is not v1 answers unknown. The
#     `poison_dirs` function is kept byte-identical with the recorder's copy, and a
#     newline-less last line (a cut-short write) is ignored.
#   - The fallback, for a session with no complete record: the transcript reader
#     below, which reads records Claude Code calls internal ("the entry format is
#     internal to Claude Code and changes between versions"). It answers only when
#     every `version` in the parent transcript lies in [KNOWN_MIN, KNOWN_MAX],
#     compared numerically, and unknown otherwise. KNOWN_MAX is raised only by a
#     live probe of this reader on a newer Claude Code, never by a fixture run.
#   - No gate reads the supported session listing (`claude agents --json`): it
#     lists sessions, never subagents, and under another login it lists nothing.
#
# The fallback's transcript reader (chosen 2026-10-09):
#   - The registry: Claude Code writes <projects>/<proj>/<sid>/subagents/
#     agent-<id>.meta.json when it LAUNCHES a child (its toolUseId, its
#     requestShape) and appends the child's own transcript beside it.
#   - Completion: the instant a background child stops, the PARENT transcript
#     <projects>/<proj>/<sid>.jsonl gets a `queue-operation` enqueue of a
#     <task-notification> carrying <task-id><agent-id>, whether or not the
#     parent ever reads it (the CF case: j2212a finished, its notice never
#     reached CF). A foreground child completes with a tool_result for its
#     toolUseId instead.
#   - A resumed child (SendMessage to a stopped agent) runs again under the
#     same agent id. A background child's notice then names the SendMessage's
#     tool-use-id (why the match is on <task-id>). A FOREGROUND child resumed by
#     SendMessage gets no task-notification: the parent gets an enqueue of an
#     <agent-message from="<agent-id>"> hand-back (marked "[Subagent hand-back]")
#     and a tool_result for the SendMessage's own tool-use id, so both also
#     count. The tool_result counts only for a foreground child, a SendMessage
#     whose input.to is this agent id, and a result that says the resume ran to
#     its report ("Resumed agent. Its final report follows"): a send to a live
#     child returns "Message queued for delivery" at once, and a non-inline
#     resume returns "Resuming agent", and neither proves the child stopped. A
#     child counts as finished only when its newest completion record is no
#     older than the newest record in its own transcript.
# Rejected: the process tree (an in-process subagent is not a process; only the
# Bash tools it runs are, and wrap-subtree-check.sh already covers those), the
# tasks/<id>.output symlinks (they persist after the child finishes), and the
# child transcript's final record alone (its terminal shape varies: a
# SubagentHandback tool_result, an interrupt line, a plain end_turn).
#
# Output: one `LIVE-SUBAGENT <id> <agent-type> <description>` line per running
# child (a `call:` key prints its tool-use id), `live-subagents-source=record`
# or `=fallback`, on the record with a child open the turn-end line, then
# `live-subagents=<n>`.
# Exit codes: 0 none running; 1 at least one running; 2 cannot decide (no
# session id, a poison marker, an unreadable or non-v1 record, a transcript
# version outside the probed range, no parent transcript, or an unreadable
# registry entry). A gating caller treats 2 as "not proven idle", never as idle.
set -u

KNOWN_MIN=2.1.295
KNOWN_MAX=2.1.332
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
    # hex only: a `?` would admit '/' and walk the path out of <projects>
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
        def matches($names): (.matcher // "" | tostring) as $m | $m == "" or $m == "*" or (try all($names[]; test("^(" + $m + ")$")) catch false);
        def agent: matches(["Agent"]);
        def every: matches(["", "general-purpose", "judge-ro", "startup", "compact", "x"]);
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

ver_cmp() {
    awk -v a="$1" -v b="$2" 'BEGIN {
        na = split(a, x, "."); nb = split(b, y, "."); n = (na > nb) ? na : nb
        for (i = 1; i <= n; i++) { p = (i <= na) ? x[i] + 0 : 0; q = (i <= nb) ? y[i] + 0 : 0
            if (p < q) { print -1; exit } if (p > q) { print 1; exit } }
        print 0 }'
}
ver_in_range() {
    grep -q -E '^[0-9]+(\.[0-9]+)*$' <<< "$1" || return 1
    [ "$(ver_cmp "$1" "$KNOWN_MIN")" -ge 0 ] && [ "$(ver_cmp "$1" "$KNOWN_MAX")" -le 0 ]
}
versions="$(jq -R -r 'fromjson? | objects | .version? // empty | strings' "$parent" | sort -u)"
if [ -z "$versions" ]; then
    echo "live-subagents: unknown - session $SID has no subagent record and its transcript names no Claude Code version - cannot decide" >&2
    exit 2
fi
while IFS= read -r v; do
    if ! ver_in_range "$v"; then
        echo "live-subagents: unknown - session $SID has no subagent record and its transcript is Claude Code $v, not a version this check was probed on ($KNOWN_MIN to $KNOWN_MAX) - cannot decide" >&2
        exit 2
    fi
done <<EOF
$versions
EOF

subdir="${parent%.jsonl}/subagents"
# an absent registry is "no children"; one we cannot list is not
if [ -e "$subdir" ] && ! { [ -d "$subdir" ] && [ -r "$subdir" ] && [ -x "$subdir" ]; }; then
    echo "live-subagents: unreadable registry $subdir - cannot decide" >&2
    exit 2
fi
live=0
for meta in "$subdir"/agent-*.meta.json; do
    [ -f "$meta" ] || continue
    if ! fields=$(jq -r '[.toolUseId // "", .requestShape // "", .agentType // "?", .description // ""] | @tsv' "$meta" 2>/dev/null); then
        echo "live-subagents: unreadable registry entry $meta - cannot decide" >&2
        exit 2
    fi
    IFS=$'\t' read -r tuid shape atype desc <<EOF
$fields
EOF
    if [ -z "$tuid" ]; then
        echo "live-subagents: registry entry $meta names no toolUseId - cannot decide" >&2
        exit 2
    fi
    aid="$(basename "$meta" .meta.json)"
    aid="${aid#agent-}"
    # newest completion record for this child in the parent transcript
    # tool-use ids of the SendMessages that resumed this child (input.to == the aid)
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
                    and ((.content // "") | tostring | contains("Resumed agent. Its final report follows"))))
        ) | .timestamp // empty' 2>/dev/null | sort | tail -n 1)
    child_at=""
    if [ -f "${meta%.meta.json}.jsonl" ]; then
        # a parse failure could hide a resumed child's newest record: refuse
        if ! child_ts=$(jq -r '.timestamp // empty' "${meta%.meta.json}.jsonl" 2>/dev/null); then
            echo "live-subagents: unreadable child transcript ${meta%.meta.json}.jsonl - cannot decide" >&2
            exit 2
        fi
        child_at=$(printf '%s\n' "$child_ts" | sort | tail -n 1)
    fi
    # ISO-8601 UTC stamps from one writer compare correctly as strings
    if [ -n "$done_at" ] && { [ -z "$child_at" ] || ! [[ "$child_at" > "$done_at" ]]; }; then
        continue
    fi
    echo "LIVE-SUBAGENT $aid $atype $desc"
    live=$((live + 1))
done

echo "live-subagents-source=fallback"
echo "live-subagents=$live"
[ "$live" -eq 0 ]
