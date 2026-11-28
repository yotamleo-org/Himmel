#!/usr/bin/env bash
# scripts/hooks/record-subagent-state.sh - the one writer of the fleet's subagent
# record, ${HIMMEL_SUBAGENT_STATE_DIR:-$HOME/.himmel/state/subagent-state}/<session-id>.jsonl:
# one v1 JSON line per documented Claude Code hook event, which
# scripts/handover/chief-kit/live-subagents.sh folds to tell, from outside a
# session, whether it still runs an in-process subagent.
#
# Wired (.claude/settings.json) on SessionStart, PreToolUse/PostToolUse/
# PostToolUseFailure `Agent`, SubagentStart, SubagentStop and Stop. Lines:
#   SessionStart          session, src SessionStart:<source>, with cwd and rh
#   PreToolUse Agent      open call:<tool_use_id> (in = the containing child's id)
#   PostToolUse Agent     completed: close call:<id> returned; async_launched:
#                         open agent:<agentId>, then (only once that open is in)
#                         close call:<id> backgrounded
#   PostToolUseFailure    close call:<id> failed
#   SubagentStart / Stop  open / close agent:<agent_id>
#   Stop                  sweep * when every background task is a shell or monitor,
#                         else sweep call:* with the held labels; both name the
#                         recorded processes found not running (dead)
# Every line carries proc, <pid>@<start> of the Claude Code process that fired the
# hook: the nearest ancestor of $PPID whose command is `claude`, `claude.exe` (a
# background session, under its claude.exe supervisor and daemon) or a bare version.
#
# FAIL-OPEN, the documented exception to "hooks fail closed" in scripts/hooks/CLAUDE.md,
# beside auto-arm-on-cap.sh: every path exits 0 and nothing reaches stdout. An exit 2
# on SubagentStop or Stop would keep a subagent or the session running, so a broken
# recorder must never stop the agent. The reader keeps a missing or partial record
# safe instead: a lost `open` leaves a poison marker for the session (the answer is
# then unknown), and a lost `close` or `sweep` only holds a key open.
#
# A line is appended only inside a deadline measured from the hook's spawn (the 10 s
# entry timeout starts there): 3 s from the spawned command shell on Linux, 2 s of
# `ps etime` on macOS, else under 2 s of this script's own run (`SECONDS` counts whole
# wall-clock seconds, hence `-lt 2`). A hook that ran slow writes no late line, and a
# lost `open` marks the session in every poison directory. Sources no file: the reader
# hashes this one file (rh) to know the record still comes from the recorder its session
# pinned, and `poison_dirs` is kept byte-identical with live-subagents.sh's copy (it
# reads no environment variable but the suites' state-dir seam, so a writer and a
# reader in different environments agree).
#
# A sweep's `dead` list names the recorded processes found not running (pid gone, or
# alive with another start value), and stays [] unless this process's own probe first
# answers its own start value: a failed probe never marks a process dead.
#
# Seams (the suites only): RECORD_SUBAGENT_PS (the ps command), RECORD_SUBAGENT_PROC_ROOT
# (default /proc), RECORD_SUBAGENT_UPTIME (default /proc/uptime).
#
# Platform: bash 3.2+ and jq; Linux reads /proc, macOS reads ps.
T0=$SECONDS
exec 1>/dev/null
umask 077
set -f
PS_CMD="${RECORD_SUBAGENT_PS:-ps}"
PROC_ROOT="${RECORD_SUBAGENT_PROC_ROOT:-/proc}"
UPTIME_FILE="${RECORD_SUBAGENT_UPTIME:-/proc/uptime}"
STATE_DIR="${HIMMEL_SUBAGENT_STATE_DIR:-$HOME/.himmel/state/subagent-state}"
OS="$(uname -s)"

say() { printf 'record-subagent-state: %s\n' "$*" >&2; }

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
    if [ "$OS" = Linux ]; then mode="$(stat -c %a "$1")"; else mode="$(stat -f %Lp "$1")"; fi
    case "$mode" in *00) return 1 ;; *) return 0 ;; esac
}

poison() {
    local d
    while IFS= read -r d; do
        [ -n "$d" ] || continue
        [ -e "$d" ] || [ -L "$d" ] || mkdir -m 700 "$d" 2>/dev/null
        if dir_unsafe "$d"; then
            say "unsafe poison directory $d (a symlink, not ours, or wider than 0700) - not used"
            continue
        fi
        : 2>/dev/null > "$d/$SID" || say "cannot write the poison marker $d/$SID"
    done <<EOF
$(poison_dirs)
EOF
}

is_version() { grep -q -E '^[0-9]+\.[0-9]+\.[0-9]+$' <<< "$1"; }

start_of() {
    local stat rest
    case "$1" in ''|*[!0-9]*) return 1 ;; esac
    if [ "$OS" = Linux ]; then
        [ -r "$PROC_ROOT/$1/stat" ] || return 1
        stat="$(cat "$PROC_ROOT/$1/stat")" || return 1
        rest="${stat##*) }"
        # shellcheck disable=SC2086  # field split on purpose
        set -- $rest
        case "${20:-}" in ''|*[!0-9]*) return 1 ;; esac
        printf '%s' "${20}"
    else
        rest="$(LC_ALL=C TZ=UTC "$PS_CMD" -o lstart= -p "$1")" || return 1
        rest="$(printf '%s' "$rest" | sed -e 's/^ *//' -e 's/ *$//')"
        [ -n "$rest" ] || return 1
        printf '%s' "$rest"
    fi
}

PROC="" SPAWN=""
walk() {
    local pid="$PPID" prev="$$" i=0 out ppid comm st
    while [ "$i" -lt 12 ]; do
        i=$((i + 1))
        out="$(LC_ALL=C TZ=UTC "$PS_CMD" -o ppid=,comm= -p "$pid")" || return 1
        # shellcheck disable=SC2086  # field split on purpose
        set -- $out
        [ "$#" -ge 2 ] || return 1
        ppid="$1"; shift; comm="$*"; comm="${comm##*/}"
        case "$ppid" in *[!0-9]*) return 1 ;; esac
        if [ "$comm" = claude ] || [ "$comm" = claude.exe ] || is_version "$comm"; then
            st="$(start_of "$pid")" || return 1
            PROC="$pid@$st"; SPAWN="$prev"
            return 0
        fi
        [ "$ppid" -gt 1 ] || return 1
        prev="$pid"; pid="$ppid"
    done
    return 1
}

SPAWN_TICKS="" CLK=""
in_time() {
    local up et
    if [ -n "$SPAWN" ] && [ "$OS" = Linux ] && [ -n "$SPAWN_TICKS" ] && [ -n "$CLK" ]; then
        if read -r up _ 2>/dev/null < "$UPTIME_FILE"; then
            case "$up" in ''|*[!0-9.]*) ;; *)
                LC_ALL=C awk -v u="$up" -v s="$SPAWN_TICKS" -v c="$CLK" 'BEGIN { exit !(u - s / c < 3) }'
                return ;;
            esac
        fi
    elif [ -n "$SPAWN" ] && [ "$OS" != Linux ]; then
        et="$(LC_ALL=C "$PS_CMD" -o etime= -p "$SPAWN" | tr -d ' ')"
        case "$et" in ''|*[!0-9:-]*) ;; *)
            et="$(printf '%s' "$et" | LC_ALL=C awk -F'[-:]' '{ n = NF; s = $n; m = (n > 1) ? $(n - 1) : 0; h = (n > 2) ? $(n - 2) : 0; d = (n > 3) ? $(n - 3) : 0; print ((d * 24 + h) * 60 + m) * 60 + s }')"
            [ "$et" -lt 2 ] 2>/dev/null
            return ;;
        esac
    fi
    [ $((SECONDS - T0)) -lt 2 ]
}

payload="$(cat)"
unread_launch() {
    local re_sid='"session_id"[[:space:]]*:[[:space:]]*"([0-9a-f-]+)"' re_ev='"hook_event_name"[[:space:]]*:[[:space:]]*"([A-Za-z]+)"'
    local re_st='"status"[[:space:]]*:[[:space:]]*"async_launched"'
    say "$1 - nothing recorded"
    [[ $payload =~ $re_sid ]] || exit 0
    SID="${BASH_REMATCH[1]}"
    case "$SID" in
        [0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]-[0-9a-f][0-9a-f][0-9a-f][0-9a-f]-[0-9a-f][0-9a-f][0-9a-f][0-9a-f]-[0-9a-f][0-9a-f][0-9a-f][0-9a-f]-[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]) ;;
        *) exit 0 ;;
    esac
    [[ $payload =~ $re_ev ]] || exit 0
    case "${BASH_REMATCH[1]}" in
        PreToolUse|SubagentStart) poison ;;
        PostToolUse) [[ $payload =~ $re_st ]] && poison ;;
    esac
    exit 0
}
command -v jq >/dev/null 2>&1 || unread_launch "jq not found"
fields="$(printf '%s' "$payload" | jq -r '
    if type != "object" then error("not an object") else . end
    | (.tool_input | if type == "object" then . else {} end) as $ti
    | (.tool_response | if type == "object" then . else {} end) as $tr
    | (.background_tasks) as $bt
    | (if ($bt | type) != "array" then "none"
       elif all($bt[]; (.type? // null) == "shell" or (.type? // null) == "monitor") then "quiet"
       else "held" end) as $kind
    | (if ($bt | type) == "array"
       then [$bt[] | (.type? // "unknown") | tostring | select(. != "shell" and . != "monitor")] | unique
       else [] end) as $held
    | @sh "EV=\(.hook_event_name // "" | tostring) SID=\(.session_id // "" | tostring) TUID=\(.tool_use_id // "" | tostring) AID=\(.agent_id // "" | tostring) ATYPE=\(.agent_type // "" | tostring) TTYPE=\($ti.subagent_type // "" | tostring) DESC=\($ti.description // "" | tostring) SOURCE=\(.source // "" | tostring) STATUS=\($tr.status // "" | tostring) RAID=\($tr.agentId // "" | tostring) BT_KIND=\($kind) HELD=\($held | tojson)"
')"
[ -n "$fields" ] || unread_launch "unparsable hook payload"
EV="" SID="" TUID="" AID="" ATYPE="" TTYPE="" DESC="" SOURCE="" STATUS="" RAID="" BT_KIND="" HELD="[]"
eval "$fields"

case "$SID" in
    [0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]-[0-9a-f][0-9a-f][0-9a-f][0-9a-f]-[0-9a-f][0-9a-f][0-9a-f][0-9a-f]-[0-9a-f][0-9a-f][0-9a-f][0-9a-f]-[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]) ;;
    *) say "no usable session id - nothing recorded"; exit 0 ;;
esac
REC="$STATE_DIR/$SID.jsonl"
AID="${AID#agent-}"; RAID="${RAID#agent-}"

walk || { PROC=""; SPAWN=""; }
if [ -n "$SPAWN" ] && [ "$OS" = Linux ]; then
    SPAWN_TICKS="$(start_of "$SPAWN")" || SPAWN_TICKS=""
    CLK="$(getconf CLK_TCK)"
    case "$CLK" in ''|*[!0-9]*|0) CLK="" ;; esac
fi

line() {
    local ev="$1" key="$2" type="$3" desc="$4" src="$5" why="$6" x="$7" out
    while :; do
        out="$(jq -nc --arg ev "$ev" --arg key "$key" --arg type "$type" --arg desc "$desc" --arg src "$src" \
            --arg proc "$PROC" --arg why "$why" --argjson x "$x" '
            now as $n | ($n | floor) as $s | ((($n - $s) * 1000) | floor) as $ms
            | {v: 1, ts: (($s | strftime("%Y-%m-%dT%H:%M:%S")) + "." + ((1000 + $ms) | tostring | .[1:]) + "Z"),
               ev: $ev, key: $key, type: $type, desc: $desc, src: $src, proc: $proc}
            + (if $why == "" then {} else {why: $why} end) + $x')" || return 1
        [ "$(printf '%s\n' "$out" | wc -c | tr -d ' ')" -le 1024 ] && break
        if [ -n "$desc" ]; then desc="${desc:0:$((${#desc} / 2))}"
        elif [ -n "$type" ]; then type=""
        else break
        fi
    done
    printf '%s' "$out"
}

mkdir -p "$STATE_DIR" 2>/dev/null

emit() {
    local open="$1" l
    shift
    if ! l="$(line "$@")" || [ -z "$l" ]; then
        say "cannot build the $1 $2 line"
        [ "$open" = 1 ] && poison
        return 1
    fi
    if ! in_time; then
        say "past the hook deadline - the $1 $2 line is not recorded"
        [ "$open" = 1 ] && poison
        return 1
    fi
    if ! printf '%s\n' "$l" 2>/dev/null >> "$REC"; then
        say "cannot append to $REC"
        [ "$open" = 1 ] && poison
        return 1
    fi
    return 0
}

dead_procs() {
    local own p pid st now dead=""
    [ -n "$PROC" ] && [ -f "$REC" ] && [ -r "$REC" ] || { printf '[]'; return 0; }
    own="$(start_of "${PROC%%@*}")" || { printf '[]'; return 0; }
    [ "${PROC%%@*}@$own" = "$PROC" ] || { printf '[]'; return 0; }
    while IFS= read -r p; do
        [ -n "$p" ] && [ "$p" != "$PROC" ] || continue
        pid="${p%%@*}"; st="${p#*@}"
        case "$pid" in ''|*[!0-9]*) continue ;; esac
        if [ "$OS" = Linux ]; then
            if [ ! -e "$PROC_ROOT/$pid" ]; then dead="$dead$p
"
                continue
            fi
            now="$(start_of "$pid")" || continue
        else
            if ! now="$(start_of "$pid")"; then
                kill -0 "$pid" 2>/dev/null || dead="$dead$p
"
                continue
            fi
        fi
        [ "$now" = "$st" ] || dead="$dead$p
"
    done <<EOF
$(jq -rR 'fromjson? | .proc? // empty | strings | select(. != "")' "$REC" | sort -u)
EOF
    printf '%s' "$dead" | jq -R . | jq -sc .
}

case "$EV" in
    SessionStart)
        rh=""
        if command -v sha256sum >/dev/null 2>&1; then rh="$(sha256sum "${BASH_SOURCE[0]}" | awk '{print $1}')"
        elif command -v shasum >/dev/null 2>&1; then rh="$(shasum -a 256 "${BASH_SOURCE[0]}" | awk '{print $1}')"
        fi
        x="$(jq -nc --arg cwd "${CLAUDE_PROJECT_DIR:-}" --arg rh "$rh" '{cwd: $cwd, rh: $rh}')"
        emit 0 session "" "" "" "SessionStart:$SOURCE" "" "$x" ;;
    PreToolUse)
        if [ -z "$TUID" ]; then say "PreToolUse with no tool_use_id"; poison; exit 0; fi
        x='{}'
        [ -n "$AID" ] && x="$(jq -nc --arg in "$AID" '{in: $in}')"
        emit 1 open "call:$TUID" "$TTYPE" "$DESC" PreToolUse "" "$x" ;;
    PostToolUse)
        case "$STATUS" in
            completed) emit 0 close "call:$TUID" "$TTYPE" "$DESC" "PostToolUse:completed" returned '{}' ;;
            async_launched)
                if [ -z "$RAID" ]; then say "async launch with no agentId"; poison; exit 0; fi
                emit 1 open "agent:$RAID" "$TTYPE" "$DESC" "PostToolUse:async_launched" "" '{}' \
                    && emit 0 close "call:$TUID" "$TTYPE" "$DESC" "PostToolUse:async_launched" backgrounded '{}' ;;
        esac ;;
    PostToolUseFailure)
        emit 0 close "call:$TUID" "$TTYPE" "$DESC" PostToolUseFailure failed '{}' ;;
    SubagentStart)
        if [ -z "$AID" ]; then say "SubagentStart with no agent_id"; poison; exit 0; fi
        emit 1 open "agent:$AID" "$ATYPE" "" SubagentStart "" '{}' ;;
    SubagentStop)
        [ -n "$AID" ] && emit 0 close "agent:$AID" "$ATYPE" "" SubagentStop stopped '{}' ;;
    Stop)
        dead="$(dead_procs)"
        case "$dead" in '['*']') ;; *) dead='[]' ;; esac
        if [ "$BT_KIND" = quiet ]; then
            emit 0 sweep '*' "" "" Stop no-agent-task "$(jq -nc --argjson d "$dead" '{dead: $d}')"
        else
            emit 0 sweep 'call:*' "" "" Stop turn-ended "$(jq -nc --argjson d "$dead" --argjson h "$HELD" '{dead: $d, held: $h}')"
        fi ;;
esac
exit 0
