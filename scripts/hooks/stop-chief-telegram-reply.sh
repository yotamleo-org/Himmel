#!/usr/bin/env bash
set -u

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"

DEADLINE_EPOCH=$(( $(date +%s) + 8 ))
_bounded() {
    if command -v timeout >/dev/null 2>&1; then
        local remaining
        remaining=$(( DEADLINE_EPOCH - $(date +%s) ))
        [ "$remaining" -ge 1 ] || return 124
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

reason=""
needs_reason=""
# shellcheck disable=SC2329  # run by the EXIT trap
finish() {
    local sid chief=1 home all
    case "$payload" in
        *[Nn][Ee][Ee][Dd][Ss]' '[Yy][Oo][Uu]*|*'?'*)
            sid="$(printf '%s' "$payload" | _bounded jq -r '.session_id // "" | tostring' 2>/dev/null)" || sid=""  # swallow-ok: no session id is no chief
            if [ -n "$sid" ] && command -v bun >/dev/null 2>&1; then
                if [ -n "${NEEDS_YOU_CHIEF_PROBE:-}" ]; then
                    "$NEEDS_YOU_CHIEF_PROBE" "$sid" && chief=0
                else
                    # shellcheck source=t3-maintainer-lib.sh
                    . "$HERE/t3-maintainer-lib.sh" 2>/dev/null && home="$(_t3m_account_home)" && [ -n "$home" ] \
                        && _t3m_ask chief "$home" "$REPO" "$sid" >/dev/null && chief=0
                fi
            fi
            if [ "$chief" = 0 ]; then
                # swallow-ok: an unreadable list or a late check lets the stop through
                needs_reason="$(printf '%s' "$payload" | _bounded jq -r '.last_assistant_message // ""' 2>/dev/null \
                    | _bounded bun "$REPO/scripts/telegram/needs-you.ts" check 2>/dev/null)" || needs_reason=""
            fi
            ;;
    esac
    all="$needs_reason${needs_reason:+${reason:+ ALSO: }}$reason"
    [ -n "$all" ] || return 0
    # shellcheck disable=SC2016  # $r belongs to jq
    jq -cn --arg r "$all" '{decision:"block",reason:$r}' 2>/dev/null  # swallow-ok: no block line is printed when jq fails
}
trap finish EXIT

# shellcheck disable=SC2329  # run by needs_check()
caller_is_chief() {
    if [ -n "${NEEDS_YOU_CHIEF_PROBE:-}" ]; then "$NEEDS_YOU_CHIEF_PROBE" "$1"; return $?; fi
    local home
    # shellcheck source=t3-maintainer-lib.sh
    . "$HERE/t3-maintainer-lib.sh" 2>/dev/null || return 1
    home="$(_t3m_account_home)" && [ -n "$home" ] || return 1
    _t3m_ask chief "$home" "$REPO" "$1" >/dev/null
}

fields="$(printf '%s' "$payload" | _bounded jq -r '
    (if ((.last_assistant_message // "") | tostring | contains("Needs you:")) then "1" else "0" end),
    (.transcript_path // "" | tostring)' 2>/dev/null)" || exit 0  # swallow-ok: an unreadable payload is let through
needs_you="${fields%%$'\n'*}"
transcript="${fields#*$'\n'}"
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
  def t3: capture("^\\[T3 Code: this message came through T3 Code.s tools, not from the user typing in this chat\\.\\]\\s*\\n\\s*\\[telegram from=-?[0-9]+ chat=(?<chat>-?[0-9]+)").chat;
  def sent($c): split("\n") | map(rtrimstr("\r"))[]
    | (capture("^acked (?<chat>-?[0-9]+) [0-9]+$").chat),
      (select(. == "escalate" or startswith("queued ")) | [$c | scan("-?[0-9]+")] | join(" "));
  [ inputs | fromjson? | objects
    | if .type == "user" then
        (parts) as $p
        | { k: "user",
            meta: (.isMeta == true),
            peer: ((.origin | if type == "object" then .kind else null end) == "peer"),
            tr: ([$p[] | select(.type == "tool_result")] | length > 0),
            prompts: ( if (.message.content | type) == "string" then [.message.content]
                       else [$p[] | select(.type == "text") | ptext] end ),
            results: [$p[] | select(.type == "tool_result") | rtext],
            done: [$p[] | select(.type == "tool_result" and .is_error != true)
                   | { id: (.tool_use_id // "" | tostring), t: ([rtext] | join("\n")) }] }
      elif .type == "assistant" then
        { k: "assistant",
          cmds: [parts[] | select(.type == "tool_use" and .name == "Bash")
                 | { id: (.id // "" | tostring), c: (.input | objects | .command | strings) }] }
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
  | ([ $r[] | select(.k == "assistant") | .cmds[] | select(.c | contains("chief-route.ts")) | {key: .id, value: .c} ] | from_entries) as $calls
  | range($s; length) as $i
  | $r[$i] as $e
  | if $e.k == "user" or $e.k == "queued" then
      ( $e.done // [] | .[] | $calls[.id] as $c | select($c != null) | .t | sent($c) | "sent\t\($i)\t\(.)" ),
      ( select(($e.meta | not) and ($e.tr | not)) | $e.prompts[] | t3 | "t3\t\($i)\t\(.)" ),
      ( $e.prompts[] | scan("<output-file>([^<]*)</output-file>") | "file\t\($i)\t\(.[0])" ),
      ( ($e.prompts + $e.results)[] | select(contains("WAKE telegram"))
        | ((split("\n")[] | "line\t\($i)\t\(gsub("\r"; "") | gsub("\t"; " "))"), "end\t\($i)") )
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

sends=()
t3_idx=""
t3_chat=""
in_block=0
while IFS=$'\t' read -r kind idx rest; do
    case "$idx" in ''|*[!0-9]*) continue ;; esac
    case "$kind" in
        file)
            [ -f "$rest" ] && [ -r "$rest" ] && [ ! -L "$rest" ] || continue
            if _bounded head -c 65536 "$rest" 2>/dev/null | file_block_has_operator; then note_block "$idx"; fi
            ;;
        line)
            if [ "$rest" = "WAKE telegram" ]; then in_block=1; continue; fi
            case "$rest" in ''|'WAKE '*) in_block=0; continue ;; esac
            if [ "$in_block" -eq 1 ] && is_operator_line "$rest"; then note_block "$idx"; fi
            ;;
        end) in_block=0 ;;
        t3) t3_idx="$idx"; t3_chat="$rest" ;;
        sent) sends+=("$idx $rest") ;;
    esac
done < <(printf '%s\n' "$records")

answered_after() {
    local r
    for r in ${sends[@]+"${sends[@]}"}; do
        [ "${r%% *}" -gt "$1" ] || continue
        [ -z "${2:-}" ] && return 0
        case "$r " in *" $2 "*) return 0 ;; esac
    done
    return 1
}

route="bun \"$REPO/scripts/telegram/chief-route.ts\""
if [ -n "$t3_idx" ] && ! answered_after "$t3_idx" "$t3_chat"; then
    reason="A Telegram line reached this thread and was neither answered nor acknowledged. The operator sees nothing that stays in this session. To answer: $route reply --kind chief-reply <chat_id> \"<text>\" (the chat id is the line's chat=). If there is nothing to add: $route ack"
elif [ -n "$first_block" ] && [ "$needs_you" = 0 ] && ! answered_after "$first_block"; then
    reason="A Telegram line reached you this turn (WAKE telegram) and no routed reply followed it. The operator sees nothing that stays in this session. Answer now: $route reply --kind chief-reply <chat_id|operator> \"<text>\" (the chat id is the line's chat=; a from=__chat__ line is answered to operator; a voice line: chief-sections/voice-lines.md). If no answer is owed, stop again."
fi
exit 0
