#!/usr/bin/env bash
# guard-worker-context-handoff.sh — PreToolUse hook (matcher "*"): the restore
# gate. After a compaction, a chief-spawned worker launched with
# HIMMEL_WORKER_RESTORE_GATE=1 is denied every NON-hand-off tool call until it
# has read both restore files. Nothing here looks at the session's size: no call
# is denied and no compaction refused for how long a session is. Reference:
# docs/internals/worker-context-guard.md.
#
# Scope: a chief-spawned worker only — HIMMEL_CONSOLE_LEG=1 AND a non-empty
# HIMMEL_CONSOLE_NAME, both exported by headed-arm-worker.sh.
# Anything else returns at once with no output. The worker's
# in-process subagents (a non-empty string agent_id) are exempt.
#
# A hand-off call is always allowed: Write/Edit/MultiEdit of a *-RESUME.md,
# SendMessage, ListAgents (the preface's name check before a send),
# ToolSearch (SendMessage is a deferred tool), TaskStop (the wrap reaps
# background tasks), the four mail reads (mcp__himmel-bus__read, its
# plugin-prefixed form, ReadNotifications, FetchInboxMessage; exact names), and a bare `bash <...>/append-results.sh`,
# `queue-lock.sh release`, `wrap-subtree-check.sh` or `context-fill.sh`,
# a bare `git [-C <dir>] add|commit|push|status|rev-parse`, and a bare
# `cd [<dir>]`.
#
# Bypass: WORKER_RESTORE_GATE_OK=1 in the launching shell (session-sticky; a
# per-call prefix does not reach this hook process).
#
# Platform guard: env vars, jq, grep, tail, awk; bash 3.2-safe.
#
# Hook I/O: JSON on stdin. exit 0 = allow, exit 2 = deny (stderr plus a
# structured hookSpecificOutput.permissionDecision on stdout —
# same idiom as guard-worker-wakeup.sh).
set -uo pipefail
if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh"; } 2>/dev/null; then echo "guard-worker-context-handoff.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi

[ "${HIMMEL_CONSOLE_LEG:-0}" = "1" ] || exit 0
[ -n "${HIMMEL_CONSOLE_NAME:-}" ] || exit 0
[ "${HIMMEL_WORKER_RESTORE_GATE:-}" = "1" ] || exit 0
case "${WORKER_RESTORE_GATE_OK:-}" in
    ''|0|[Ff][Aa][Ll][Ss][Ee]|[Nn][Oo]|[Oo][Ff][Ff]) ;;
    *) exit 0 ;;
esac
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

warn_allow() {
    printf 'guard-worker-context-handoff: allowing - %s (fail-open)\n' "$1" >&2
    exit 0
}

is_bare_command() {
    local s=$1 n=${#1} i=0 c q=''
    case "$s" in *"
"*) return 1 ;; esac
    while [ "$i" -lt "$n" ]; do
        c=${s:$i:1}
        if [ "$q" = "'" ]; then
            [ "$c" = "'" ] && q=''
        elif [ "$c" = "\\" ]; then
            i=$((i + 1))
        elif [ "$c" = '`' ]; then
            return 1
        elif [ "$c" = '$' ] && [ "${s:$((i + 1)):1}" = '(' ]; then
            return 1
        elif [ -z "$q" ] && [ "$c" = '$' ] && [ "${s:$((i + 1)):1}" = "'" ]; then
            return 1
        elif [ "$q" = '"' ]; then
            [ "$c" = '"' ] && q=''
        else
            case "$c" in
                "'"|'"') q=$c ;;
                '&'|'|'|';'|'<'|'>'|'('|')') return 1 ;;
            esac
        fi
        i=$((i + 1))
    done
    [ -z "$q" ]
}

is_handoff_script_call() {
    local re rest word
    re='^[[:space:]]*bash[[:space:]]+("([^"$\\`]*)"|'"'([^']*)'"'|([^][:space:]"'"'"'$\\`;&|<>()]+))(.*)$'
    [[ $1 =~ $re ]] || return 1
    word="${BASH_REMATCH[2]}${BASH_REMATCH[3]}${BASH_REMATCH[4]}"
    rest="${BASH_REMATCH[5]}"
    case "$rest" in ''|[[:space:]]*) ;; *) return 1 ;; esac
    case "$word" in
        scripts/handover/chief-kit/append-results.sh|*/scripts/handover/chief-kit/append-results.sh) ;;
        scripts/handover/wrap-subtree-check.sh|*/scripts/handover/wrap-subtree-check.sh) ;;
        scripts/context-fill.sh|*/scripts/context-fill.sh) ;;
        scripts/handover/queue-lock.sh|*/scripts/handover/queue-lock.sh)
            [[ $rest =~ ^[[:space:]]+release([[:space:]]|$) ]] || return 1
            ;;
        *) return 1 ;;
    esac
}

is_handoff_call() {
    local path cmd
    HANDOFF_CALL=no
    case "$tool" in
        SendMessage|ListAgents|ToolSearch|TaskStop) HANDOFF_CALL=allow ;;
        mcp__himmel-bus__read|mcp__plugin_himmel-bus_himmel-bus__read|ReadNotifications|FetchInboxMessage) HANDOFF_CALL=allow ;;
        Write|Edit|MultiEdit)
            path=$(printf '%s' "$input" | jq -r '.tool_input.file_path // empty' 2>/dev/null)
            case "$path" in *-RESUME.md) HANDOFF_CALL=allow ;; esac
            ;;
        Bash)
            cmd=$(printf '%s' "$input" | jq -r '.tool_input.command // empty' 2>/dev/null)
            if is_bare_command "$cmd"; then
                if is_handoff_script_call "$cmd"; then
                    HANDOFF_CALL=allow
                elif grep -qE '^[[:space:]]*git[[:space:]]+(-C[[:space:]]+[^[:space:]]+[[:space:]]+)?(add|commit|push|status|rev-parse)([[:space:]]|$)' <<< "$cmd"; then
                    HANDOFF_CALL=allow
                elif grep -qE "^[[:space:]]*cd([[:space:]]+([^][:space:];&|<>\$\"'\\\\]+|\"[^\"\$\\\\]*\"|'[^']*'))?[[:space:]]*\$" <<< "$cmd"; then
                    HANDOFF_CALL=allow
                fi
            fi
            ;;
    esac
}

allowed="SendMessage, ListAgents, ToolSearch, TaskStop, the mail reads (mcp__himmel-bus__read, ReadNotifications, FetchInboxMessage), append-results.sh, queue-lock.sh release, wrap-subtree-check.sh, context-fill.sh, git add/commit/push/status/rev-parse, a bare cd"
RESTORE_UNRESOLVED=0

gate_log() {
    local rd="${HIMMEL_WORKER_RESTORE_DIR:-}"
    [ -n "$rd" ] && [ -d "$rd" ] || return 0
    printf '%s fail-open: %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" >> "$rd/gate.log" || return 0
}

find_doc() {
    local first="" first_text="" spaced
    doc=""
    [ -r "$transcript" ] || return 0
    first=$(head -n 400 "$transcript" 2>/dev/null | jq -rc '
        select(.type == "user" and (.isMeta | not))
        | [.timestamp // "", (.message.content
            | if type == "string" then . else ([.[]? | .text? // empty] | join(" ")) end)]
        | @tsv' 2>/dev/null | head -n 1)
    first_text=${first#*	}
    doc=$(printf '%s' "$first_text" | grep -oE '/[^[:space:]"'"'"'`]+\.md' | head -n 1)
    if [ -z "$doc" ] || [ ! -f "$doc" ] || [ ! -r "$doc" ]; then
        spaced=$(printf '%s' "$first_text" | sed -nE 's/^load (\/.*\.md) and continue.*$/\1/p' | head -n 1)
        [ -z "$spaced" ] || doc=$spaced
    fi
}

# shellcheck disable=SC2016  # a jq program: its $names are jq's
GATE_JQ='
def covered($p; $uses; $res):
  [$res[] | . as $r | select(any($uses[]; .id == $r.id and .p == $p)) | $r.f
   | select(type == "object" and (.startLine | type) == "number" and (.numLines | type) == "number" and (.totalLines | type) == "number")] as $fs
  | ($fs | length) > 0
    and ([$fs[].totalLines] | unique | length) == 1
    and $fs[0].totalLines >= 1
    and (([$fs[] | {s: .startLine, e: (.startLine + .numLines - (if .truncatedByTokenCap == true then 2 else 1 end))}]
          | sort_by(.s)
          | reduce .[] as $x (1; if $x.s <= . and $x.e >= . then $x.e + 1 else . end)) > $fs[0].totalLines);
[inputs | (fromjson? // empty) | select(type == "object" and .isSidechain != true)] as $rows
| ([$rows[] | select(.type == "attachment" and (.attachment | type) == "object" and .attachment.type == "hook_success"
      and ((.attachment.hookEvent // "") | tostring | startswith("SessionStart"))
      and (.attachment.content | type) == "string" and (.attachment.content | startswith("HIMMEL-RESTORE v1 n=")))
   | .attachment.content] | last) as $hdr
| if $hdr == null then "none"
  else ($hdr | split("\n")) as $hl
  | ([$hl[] | select(startswith("contract: ")) | .[10:]] | first // "") as $c
  | ([$hl[] | select(startswith("pack: ")) | .[6:]] | first // "") as $k
  | [$rows[] | select(.type == "assistant") | (.message.content // [])[]?
     | select(type == "object" and .type == "tool_use" and .name == "Read") | {id, p: (.input.file_path // "")}] as $uses
  | [$rows[] | select(.type == "user" and (.toolUseResult | type) == "object" and .toolUseResult.type == "text") | . as $r
     | (.message.content // [])[]? | select(type == "object" and .type == "tool_result" and .is_error != true)
     | {id: .tool_use_id, f: $r.toolUseResult.file}] as $res
  | (if ($hl[0] | test(" refused=")) then "refused"
     elif $c != "" and $k != "" and covered($c; $uses; $res) and covered($k; $uses; $res) then "open"
     else "shut" end) as $st
  | [$st, $hl[0], $c, $k] | join("\u001f")
  end'

gate_deny() {
    local reason
    reason=$(printf '%s' "$1" | jq -Rs . 2>/dev/null) || reason='"worker restore gate: read both restore files first"' # swallow-ok: the deny still lands, with a fixed reason
    printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":%s}}\n' "$reason"
    printf '%s\n' "$1" >&2
    exit 2
}

restore_gate() {
    local tr offs o off row filter filter2 gate_out state l1 c k p n why append_abs bypass head_note
    tr=$(printf '%s' "$input" | jq -r '.transcript_path // empty' 2>/dev/null) # swallow-ok: no path is the logged fail-open just below
    if [ -z "$tr" ] || [ ! -f "$tr" ] || [ ! -r "$tr" ]; then
        printf 'guard-worker-context-handoff: restore gate passing - no readable transcript_path (fail-open)\n' >&2
        gate_log "no readable transcript_path"
        return 0
    fi
    offs=$(grep -b -F '"subtype":"compact_boundary"' "$tr" | cut -d: -f1 | awk '{ a[NR] = $0 } END { for (i = NR; i > 0; i--) print a[i] }')
    off=""
    for o in $offs; do
        row=$(tail -c +"$((o + 1))" "$tr" | head -n 1)
        if printf '%s' "$row" | jq -e 'type == "object" and .type == "system" and .subtype == "compact_boundary" and .isSidechain == false' >/dev/null 2>&1; then
            off=$o
            break
        fi
    done
    [ -n "$off" ] || return 0
    filter='"file_path":' filter2='"filePath":'
    case "${HIMMEL_WORKER_RESTORE_DIR:-}" in
        ''|*'"'*|*\\*|*[[:cntrl:]]*) ;;
        *) filter="${HIMMEL_WORKER_RESTORE_DIR}/" filter2="${HIMMEL_WORKER_RESTORE_DIR}/" ;;
    esac
    gate_out=$(tail -c +"$((off + 1))" "$tr" | tail -n +2 | grep -F -e 'HIMMEL-RESTORE v1 n=' -e "$filter" -e "$filter2" | jq -nRr "$GATE_JQ" 2>/dev/null) # swallow-ok: an empty answer is read as shut
    IFS=$'\037' read -r state l1 c k <<EOF
$gate_out
EOF
    [ -n "$state" ] || state=shut
    case "$l1" in *" unresolved"*) RESTORE_UNRESOLVED=1 ;; esac
    [ "$state" = open ] && return 0
    is_handoff_call
    [ "$HANDOFF_CALL" = allow ] && exit 0
    if [ "$state" = shut ] && [ "$tool" = Read ]; then
        p=$(printf '%s' "$input" | jq -r '.tool_input.file_path // empty' 2>/dev/null) # swallow-ok: no path matches neither file, so the Read stays denied
        if [ -n "$p" ] && { [ "$p" = "$c" ] || [ "$p" = "$k" ]; }; then exit 0; fi
    fi
    bypass="Bypass: WORKER_RESTORE_GATE_OK=1 in the launching shell."
    head_note=""
    [ "$RESTORE_UNRESOLVED" = 1 ] && head_note=" Your chief is unresolved: do what the HIMMEL-RESTORE header after your last compaction says, and name no chief from memory."
    case "$state" in
        none)
            transcript=$tr; find_doc
            append_abs="$(cd "$HERE/../handover/chief-kit" 2>/dev/null && pwd)/append-results.sh" # swallow-ok: only the deny text's path is affected, the deny still lands
            gate_deny "worker restore gate: this session was compacted, and no HIMMEL-RESTORE header follows the compaction (the restore hook did not run, or it timed out), so your brief and your rulings were not restored. Every call but the hand-off calls stays denied. Do exactly this: 1) bash '${append_abs}' '${doc:-<your handover doc>}' 'BLOCKED — restore after compaction did not run' 2) SendMessage your chief that your restore did not run, and stop. Still allowed meanwhile: ${allowed}. ${bypass}"
            ;;
        refused)
            why=${l1##* refused=}; n=${l1#HIMMEL-RESTORE v1 n=}; n=${n%% *}
            gate_deny "worker restore gate: the restore after this compaction was refused (${why}), so your brief and your rulings were not restored; the restore appended your BLOCKED bullet. Every call but the hand-off calls stays denied: SendMessage your chief that restore ${n} was refused, and stop.${head_note} Still allowed meanwhile: ${allowed}. ${bypass}"
            ;;
        *)
            gate_deny "worker restore gate: after this compaction, read both restore files whole with the Read tool before anything else: ${c:-<the contract copy>} and ${k:-<the pack>}. If a read stops before the last line, read on with offset set to the last line number it returned, until every line is read; a read that errored does not count. Every other call stays denied until both are read.${head_note} Still allowed meanwhile: a Read of either file, ${allowed}. ${bypass}"
            ;;
    esac
}

if ! command -v jq >/dev/null 2>&1; then
    gate_log "jq not on PATH"
    warn_allow "jq not on PATH"
fi

input=$(cat)
if printf '%s' "$input" | jq -e '(.agent_id | type) == "string" and .agent_id != ""' >/dev/null 2>&1; then
    exit 0
fi
event=$(printf '%s' "$input" | jq -r '.hook_event_name // empty' 2>/dev/null) || warn_allow "unparseable hook input"
case "$event" in
    PreCompact|PostToolUse|PostToolUseFailure) exit 0 ;;
esac
tool=$(printf '%s' "$input" | jq -r '.tool_name // empty' 2>/dev/null) || warn_allow "unparseable hook input"
[ -n "$tool" ] || warn_allow "no tool_name in hook input"
restore_gate
exit 0
