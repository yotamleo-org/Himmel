#!/usr/bin/env bash
# stop-chief-telegram-reply.sh — Stop hook.
#
# WHY: on 2026-11-16 the operator asked chief AQ on Telegram for a status; the
# chief wrote it in its own session, its turn ended, and nothing reached the
# operator for ten minutes. A receipt cannot show the miss: the bridge acks
# every delivered line under the chief's name. The transcript can. At Stop this
# hook reads the turn, and blocks it once when a delivered `WAKE telegram`
# block held an operator line and no `chief-route.ts reply|send-file` call
# followed it.
#
# The turn starts after the last stop_hook_summary in the window. With none,
# it starts at the last user entry that has no tool_result part and is not an
# isMeta entry the harness writes mid-turn (an isMeta peer message,
# origin.kind "peer", does start a turn). With neither, the window is the turn.
#
# Delivered blocks come from two places: the waiter output file each
# <task-notification> names (a user prompt or a queued_command attachment),
# read only when it is a regular file and not a symlink, first 64 KiB; and a
# `WAKE telegram` block inside any user text of the turn.
#
# ROUTING: wired as its own Stop entry, never through stop-queue.mjs, because
# the block must reach Claude Code before the turn ends (as the idle guard).
#
# FAIL-OPEN (a workflow nudge, scripts/hooks/CLAUDE.md): every input it cannot
# read exits 0 with no stdout. It writes no file, makes no network or model
# call, and reads only the transcript and the output files the turn names.
# Every subprocess shares one 8-second deadline.
#
# The one jq pass prints tab-separated records for the turn only, <idx> being
# the entry's position in the window: `F <idx> <path>` an <output-file> named in
# a user or queued prompt; `T <idx> <line>` a line of a user text holding
# `WAKE telegram`, closed by `E <idx>`; `C <idx> <cmd>` an assistant Bash command
# naming chief-route.ts. An output file counts when its first line is
# `WAKE telegram` and the block under it holds an operator line.
set -u

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"

DEADLINE_EPOCH=$(( $(date +%s) + 8 ))
_bounded() {
    if command -v timeout >/dev/null 2>&1; then
        local remaining
        remaining=$(( DEADLINE_EPOCH - $(date +%s) ))
        [ "$remaining" -ge 1 ] || remaining=1
        timeout "$remaining" "$@"
    else
        "$@"
    fi
}

payload=""
IFS= read -r -t 5 -d '' payload
[ -n "$payload" ] || exit 0

case "$payload" in
    *'"stop_hook_active"'*)
        stop_active_match="$(printf '%s' "$payload" | grep -E '"stop_hook_active"[[:space:]]*:[[:space:]]*true')"
        [ -z "$stop_active_match" ] || exit 0
        ;;
esac

[ "${HIMMEL_CONSOLE_LEG:-}" = 1 ] && exit 0

command -v jq >/dev/null 2>&1 || exit 0

fields="$(printf '%s' "$payload" | _bounded jq -r '
    (if ((.last_assistant_message // "") | tostring | contains("Needs you:")) then "1" else "0" end),
    (.transcript_path // "" | tostring)' 2>/dev/null)" || exit 0  # swallow-ok: an unreadable payload is let through
needs_you="${fields%%$'\n'*}"
transcript="${fields#*$'\n'}"
[ "$needs_you" = 0 ] || exit 0
[ -n "$transcript" ] && [ "$transcript" != "$fields" ] || exit 0
[ -f "$transcript" ] && [ -r "$transcript" ] || exit 0

WINDOW=8388608
size="$(_bounded wc -c < "$transcript" 2>/dev/null | tr -d ' ')" || exit 0  # swallow-ok: an unreadable transcript is let through
case "$size" in ''|*[!0-9]*) exit 0 ;; esac

# shellcheck disable=SC2016  # $-names belong to jq
JQ_PASS='
  def parts: (.message.content // null) | if type == "array" then map(objects) else [] end;
  def ptext: if (.text | type) == "string" then .text else empty end;
  def rtext: if (.content | type) == "string" then .content
             elif (.content | type) == "array" then (.content[] | objects | ptext)
             else empty end;
  [ inputs | fromjson? | objects
    | if .type == "user" then
        (parts) as $p
        | { k: "user",
            meta: (.isMeta == true),
            peer: ((.origin | if type == "object" then .kind else null end) == "peer"),
            tr: ([$p[] | select(.type == "tool_result")] | length > 0),
            prompts: ( if (.message.content | type) == "string" then [.message.content]
                       else [$p[] | select(.type == "text") | ptext] end ),
            results: [$p[] | select(.type == "tool_result") | rtext] }
      elif .type == "assistant" then
        { k: "assistant",
          cmds: [parts[] | select(.type == "tool_use" and .name == "Bash")
                 | .input | objects | .command | strings] }
      elif .type == "system" and .subtype == "stop_hook_summary" then { k: "boundary" }
      elif .type == "attachment" and ((.attachment | if type == "object" then .type else null end) == "queued_command") then
        { k: "queued", meta: false, peer: false, tr: false,
          prompts: [.attachment.prompt | strings], results: [] }
      else empty end ]
  | . as $r
  | ([range(length) | select($r[.].k == "boundary")] | last) as $b
  | ( if $b != null then $b + 1
      else ([range(length) | select($r[.].k == "user" and ($r[.].tr | not)
                                     and (($r[.].meta | not) or $r[.].peer))] | last) // 0
      end ) as $s
  | range($s; length) as $i
  | $r[$i] as $e
  | if $e.k == "assistant" then
      $e.cmds[] | select(contains("chief-route.ts")) | "C\t\($i)\t\(gsub("[\n\r\t]"; " "))"
    elif $e.k == "user" or $e.k == "queued" then
      ( $e.prompts[] | scan("<output-file>([^<]*)</output-file>") | "F\t\($i)\t\(.[0])" ),
      ( ($e.prompts + $e.results)[] | select(contains("WAKE telegram"))
        | ((split("\n")[] | "T\t\($i)\t\(gsub("\r"; "") | gsub("\t"; " "))"), "E\t\($i)") )
    else empty end'

# swallow-ok: a window jq cannot read, or one past the deadline, is let through
records="$(
    if [ "$size" -gt "$WINDOW" ]; then
        tail -c "$WINDOW" "$transcript" 2>/dev/null | tail -n +2  # swallow-ok: a cut first line is dropped, a read error leaves the window short
    else
        cat "$transcript" 2>/dev/null  # swallow-ok: a read error leaves the window short
    fi | _bounded jq -nrR "$JQ_PASS" 2>/dev/null
)" || exit 0

OPERATOR_RE='\[telegram from=-?[0-9]+ chat=-?[0-9]+'
is_operator_line() {
    case "$1" in
        *'from=__chat__'*|*'[voice satellite='*) return 0 ;;
    esac
    [[ $1 =~ $OPERATOR_RE ]]
}
REPLY_RE='chief-route\.ts.*[[:space:]"'"'"'](reply|send-file)([[:space:]"'"'"']|$)'

first_block=""
note_block() {
    if [ -z "$first_block" ] || [ "$1" -lt "$first_block" ]; then first_block="$1"; fi
}

file_block_has_operator() {
    local line n=0
    while IFS= read -r line || [ -n "$line" ]; do
        line="${line%$'\r'}"
        n=$((n + 1))
        if [ "$n" -eq 1 ]; then
            [ "$line" = "WAKE telegram" ] || return 1
            continue
        fi
        case "$line" in ''|'WAKE '*) return 1 ;; esac
        is_operator_line "$line" && return 0
    done
    return 1
}

reply_idx=""
in_block=0
while IFS=$'\t' read -r kind idx rest; do
    case "$idx" in ''|*[!0-9]*) continue ;; esac
    case "$kind" in
        F)
            [ -f "$rest" ] && [ -r "$rest" ] && [ ! -L "$rest" ] || continue
            if _bounded head -c 65536 "$rest" 2>/dev/null | file_block_has_operator; then note_block "$idx"; fi
            ;;
        T)
            if [ "$rest" = "WAKE telegram" ]; then in_block=1; continue; fi
            case "$rest" in ''|'WAKE '*) in_block=0; continue ;; esac
            if [ "$in_block" -eq 1 ] && is_operator_line "$rest"; then note_block "$idx"; fi
            ;;
        E) in_block=0 ;;
        C)
            [[ $rest =~ $REPLY_RE ]] && reply_idx="$reply_idx $idx"
            ;;
    esac
done < <(printf '%s\n' "$records")

[ -n "$first_block" ] || exit 0
for r in $reply_idx; do
    [ "$r" -gt "$first_block" ] && exit 0
done

reason="A Telegram line reached you this turn (WAKE telegram) and no routed reply followed it. The operator sees nothing that stays in this session. Answer now: bun \"$REPO/scripts/telegram/chief-route.ts\" reply --kind chief-reply <chat_id|operator> \"<text>\" (the chat id is the line's chat=; a from=__chat__ line is answered to operator; a voice line: chief-sections/voice-lines.md). If no answer is owed, stop again."
# shellcheck disable=SC2016  # $r belongs to jq
block="$(_bounded jq -cn --arg r "$reason" '{decision:"block",reason:$r}' 2>/dev/null)" || exit 0  # swallow-ok: no block line is printed when jq fails
printf '%s\n' "$block"
exit 0
