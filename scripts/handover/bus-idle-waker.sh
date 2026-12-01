#!/usr/bin/env bash
# bus-idle-waker.sh — wake an idle headed session that has unread himmel mail.
#
#   bus-idle-waker.sh --name <session> --service <konsole dbus service>
#       --session </Sessions/n> [--pid <konsole pid>] [--poll 5] [--grace 20] [--rewake 120] [--max-wakes 5] [--max-polls 0]
#
# Bus and inbox delivery ride hooks, so a session with no tool call and no prompt
# never sees a message. This watches the session's unread count (bus log via
# `bus unread`, inbox file vs its byte cursor) and, once mail has sat unread for
# --grace seconds (a busy session's hook consumes it first), types ONE fixed
# sentence plus Enter into its konsole through
# org.kde.konsole.Session.sendText. The only submitted lines are the fixed
# read-mail sentence and a locally rendered, validated /compact instruction
# for an accepted checkpoint. Mail content never supplies any terminal text.
# --compact-dir, --compact-doc and --compact-worktree bind the optional
# checkpoint route to a single worker launch. After its compaction, the fixed
# sentence starts a turn if no background task will notify the worker.
# A refused checkpoint directory or a lock error is logged and mail polling continues.
# One wake per streak, again every --rewake seconds while mail stays unread, at most
# --max-wakes (default 5) per unread set: a worker that cannot read its mail (over
# the context fill line, finished) would otherwise be re-woken every --rewake seconds
# for hours at full context cost. At the cap the waker stops typing,
# keeps polling, and says so once on stderr and in <state dir>/<name> as `capped`
# (the chief tick reads it). A set ends when the unread count changes (an inbox line
# raises it, a read lowers it), falls to 0, or, once capped, the newest bus record
# number (`bus tip`) advances (a broken log reads 0 and never resets it), because `bus unread` is a 0/1 flag and cannot show a
# second bus message: the count restarts and `capped` clears.
# Before every wake the screen (getAllDisplayedText) must show the idle input
# box: a `❯` line between two `─` rules. A permission dialog or any menu
# replaces that box, and Enter there would confirm its highlighted option, so
# such a screen (or one that cannot be read) gets no keystroke. A running turn
# keeps the box but shows a spinner line (`✶ Smooshing… (16s · thinking)`) above
# it (anywhere above, however many todo lines sit under it), and that screen gets
# no keystroke either; nor does a box holding a draft, which Enter would submit.
# The screen is read again right before sendText, so a dialog that opens after the
# first read gets no keystroke.
# The target must be the named session: at startup and again before every wake
# the konsole session's process, or exactly one process up to 3 levels below it
# (a claudex worker runs konsole, script, then claude), must run claude (argv0) with
# `-n <name>`, or the waker refuses with rc=4; a process below the session's own
# counts only while it and every process between it and the session hold their
# terminal's foreground group (stat pgrp = tpgid), so a backgrounded claude, or
# one under a backgrounded script wrapper, never receives a keystroke meant for
# the program in front. Two such processes are ambiguous.
# A failed sendText ends the waker: rc=1 session gone, rc=3 AccessDenied (the
# EnableSecuritySensitiveDBusAPI setting is off, or konsole read it before it was
# enabled: konsole reads it only at startup, so an older window refuses). qdbus6
# prints that error on stdout, so both streams are matched.
# --pid ends it with rc=0 once that konsole process is gone, so an armed waker
# never outlives its window.
# An rc=3 or rc=4 end also leaves `rc3` / `rc4` in <state dir>/<name> (the tick
# reads it); a start clears the file. State dir: BUS_WAKER_STATE_DIR, default
# ${XDG_STATE_HOME:-~/.local/state}/himmel/bus-waker.
#
# Seams: BUS_WAKER_QDBUS (default qdbus6), BUS_WAKER_BUS (default the himmel-bus CLI),
# BUS_WAKER_PROC (default /proc; <pid>/cmdline and <pid>/task/*/children are read),
# BUS_WAKER_BUS_ROOT (default ${XDG_STATE_HOME:-~/.local/state}/himmel/bus, the CLI's root).
# Node starts per poll cost 0.15 CPU-s each, so `bus unread` runs only when a shell
# stat (size, mtime, names) of the live log, the cursor, the read-by-hand marks (seen/<name>) and the closed segments differs from
# the stamp of the last numeric answer; that answer is reused while the stamp holds. A
# missing root or a failed stat means changed: node runs every poll, as before.
set -uo pipefail
export LC_NUMERIC=C
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
if . "$HERE/../lib/load-dotenv.sh" 2>/dev/null; then load_dotenv HANDOVER_DIR 2>/dev/null || true; fi
# shellcheck source=../lib/handover-path.sh
. "$HERE/../lib/handover-path.sh"

QDBUS="${BUS_WAKER_QDBUS:-qdbus6}"
BUS="${BUS_WAKER_BUS:-$HERE/../../marketplace/plugins/himmel-bus/bin/bus}"
PROC="${BUS_WAKER_PROC:-/proc}"
BUS_ROOT="${BUS_WAKER_BUS_ROOT:-${XDG_STATE_HOME:-${HOME:-/nonexistent}/.local/state}/himmel/bus}"
NAME="" SERVICE="" SESSION="" PID="" POLL=5 GRACE=20 REWAKE=120 MAX=0 MAX_WAKES=5
COMPACT_DIR="" COMPACT_DOC="" COMPACT_WORKTREE=""
while [ $# -gt 0 ]; do
    [ $# -ge 2 ] || { echo "bus-idle-waker: $1 needs a value" >&2; exit 64; }
    case "$1" in
        --name) NAME="${2:-}"; shift 2 ;;
        --service) SERVICE="${2:-}"; shift 2 ;;
        --session) SESSION="${2:-}"; shift 2 ;;
        --pid) PID="${2:-}"; shift 2 ;;
        --poll) POLL="${2:-}"; shift 2 ;;
        --grace) GRACE="${2:-}"; shift 2 ;;
        --rewake) REWAKE="${2:-}"; shift 2 ;;
        --max-polls) MAX="${2:-}"; shift 2 ;;
        --max-wakes) MAX_WAKES="${2:-}"; shift 2 ;;
        --compact-dir) COMPACT_DIR="$2"; shift 2 ;;
        --compact-doc) COMPACT_DOC="$2"; shift 2 ;;
        --compact-worktree) COMPACT_WORKTREE="$2"; shift 2 ;;
        *) echo "bus-idle-waker: unknown argument: $1" >&2; exit 64 ;;
    esac
done
if [ -z "$NAME" ] || [ -z "$SERVICE" ] || [ -z "$SESSION" ]; then echo "bus-idle-waker: --name, --service and --session are required" >&2; exit 64; fi
case "$NAME" in *[!A-Za-z0-9._-]*|'') echo "bus-idle-waker: invalid --name" >&2; exit 64 ;; esac
for v in "$POLL" "$GRACE" "$REWAKE" "$MAX"; do
    case "$v" in ''|*[!0-9.]*|*.*.*|.) echo "bus-idle-waker: --poll, --grace, --rewake and --max-polls take a number" >&2; exit 64 ;; esac
done
case "$MAX" in *.*) echo "bus-idle-waker: --max-polls takes an integer" >&2; exit 64 ;; esac
case "$MAX_WAKES" in ''|*[!0-9]*) MAX_WAKES=0 ;; esac
[ "$((10#$MAX_WAKES))" -gt 0 ] || { echo "bus-idle-waker: --max-wakes takes a positive integer" >&2; exit 64; }
MAX_WAKES=$((10#$MAX_WAKES))
[ "$(awk -v p="$POLL" 'BEGIN{print (p > 0)}')" = 1 ] || { echo "bus-idle-waker: --poll must be above 0" >&2; exit 64; }

STATE_DIR="${BUS_WAKER_STATE_DIR:-${XDG_STATE_HOME:-${HOME:-/nonexistent}/.local/state}/himmel/bus-waker}"
rm -f "$STATE_DIR/$NAME" 2>/dev/null # swallow-ok: a state file that cannot be cleared only leaves a stale tick flag
end_state() { # end_state <rc3|rc4>: leave the reason for the chief tick; the waker's log is not read by it
    { mkdir -p "$STATE_DIR" && printf '%s\n' "$1" > "$STATE_DIR/$NAME"; } 2>/dev/null || true # swallow-ok: the state file is advisory, the exit code still ends the waker
}

clear_capped() { # a read or a new message ends the capped set; an rc3/rc4 end state is left alone
    [ -f "$STATE_DIR/$NAME" ] || return 0
    slurp "$STATE_DIR/$NAME"
    [ "$READ_OUT" = capped ] && rm -f "$STATE_DIR/$NAME" 2>/dev/null # swallow-ok: a stale advisory flag at worst
    return 0
}

num() { case "$1" in ''|*[!0-9]*) return 1 ;; esac; }
[ -z "$PID" ] || { num "$PID" && [ "$PID" -gt 0 ]; } || { echo "bus-idle-waker: --pid takes a process id" >&2; exit 64; }

slurp() {
    READ_OUT=""
    IFS= read -r -d '' READ_OUT 2>/dev/null < "$1" # read-sink-ok: callers pass only the waker's own state and cursor paths, never argv
    READ_OUT="${READ_OUT%"${READ_OUT##*[!$'\n']}"}"
}

HANDOVER_ROOT_ONCE="$(handover_root 2>/dev/null)" || HANDOVER_ROOT_ONCE="" # swallow-ok: no handover root = no inbox to count

scan() {
    local f line rest inbox="" files=() bus_ok=0 nbus=0
    BUS_STAMP="" INBOX_SIZE=""
    if [ -d "$BUS_ROOT/log" ] && [ -d "$BUS_ROOT/cur" ]; then
        bus_ok=1
        for f in "$BUS_ROOT/log/$NAME.jsonl" "$BUS_ROOT/log/$NAME".*.jsonl* "$BUS_ROOT/cur/$NAME" "$BUS_ROOT/seen/$NAME"; do
            [ -e "$f" ] && files+=("$f")
        done
        nbus="${#files[@]}"
        [ "$nbus" -gt 0 ] || BUS_STAMP="none"
    fi
    if [ -n "$HANDOVER_ROOT_ONCE" ] && [ -f "$HANDOVER_ROOT_ONCE/inbox/$NAME.md" ]; then
        inbox="$HANDOVER_ROOT_ONCE/inbox/$NAME.md"
        files+=("$inbox")
    fi
    [ "${#files[@]}" -gt 0 ] || return 0
    while IFS= read -r line; do
        if [ -n "$inbox" ] && [ "${line#"$inbox "}" != "$line" ]; then
            rest="${line#"$inbox "}"
            INBOX_SIZE="${rest%% *}"
        elif [ "$line" = "$STAT_FAILED" ]; then
            bus_ok=0
        elif [ -z "$BUS_STAMP" ]; then BUS_STAMP="$line"
        else BUS_STAMP="$BUS_STAMP"$'\n'"$line"
        fi
    done < <(stat -L -c '%n %s %y' -- "${files[@]}" 2>/dev/null || stat -L -f '%N %z %Fm' -- "${files[@]}" 2>/dev/null || printf '%s\n' "$STAT_FAILED")
    [ "$bus_ok" -eq 1 ] || BUS_STAMP=""
}
STAT_FAILED="bus-idle-waker: stat failed"

unread() {
    local b i=0 off
    scan
    BUS_STALE=0
    # An unreadable count means no wake: sending nothing is the safe side.
    if [ -n "$BUS_STAMP" ] && [ "$BUS_STAMP" = "$last_stamp" ] && [ -n "$last_b" ]; then
        b="$last_b"
    else
        b="$("$BUS" unread "$NAME" 2>/dev/null)" || b="" # swallow-ok: an unreadable count keeps the last one read, never wakes on a guess
        if num "$b" && [ -n "$BUS_STAMP" ]; then last_stamp="$BUS_STAMP" last_b="$b"; else last_stamp="" last_b=""; fi
        num "$b" || { b="$bus_seen"; [ "$b" -gt 0 ] && BUS_STALE=1; }
    fi
    bus_seen="$b"
    if num "$INBOX_SIZE"; then
        off=""
        [ -f "$HANDOVER_ROOT_ONCE/inbox/.cursor/$NAME" ] && { slurp "$HANDOVER_ROOT_ONCE/inbox/.cursor/$NAME"; off="$READ_OUT"; }
        num "$off" || off=0
        [ "$INBOX_SIZE" -gt "$((10#$off))" ] && i="$(tail -c +"$((10#$off + 1))" "$HANDOVER_ROOT_ONCE/inbox/$NAME.md" | wc -l | tr -d ' ')"
    fi
    [ "$i" -gt 0 ] && BUS_STALE=0
    UNREAD_N=$((b + i))
}
last_stamp="" last_b="" UNREAD_N=0 bus_seen=0 BUS_STALE=0

konsole() { # konsole <method> [args]: one Session call into $out; a failure ends the waker
    if ! out="$("$QDBUS" "$SERVICE" "$SESSION" "org.kde.konsole.Session.$1" "${@:2}" 2>&1)"; then
        case "$out" in *org.freedesktop.DBus.Error.AccessDenied*)
            echo "bus-idle-waker: sendText denied (konsole security-sensitive D-Bus API is disabled, or this window predates enabling it; enable it, then relaunch the window): $NAME" >&2
            end_state rc3
            exit 3 ;;
        esac
        echo "bus-idle-waker: konsole $1 failed, session gone: $NAME" >&2
        exit 1
    fi
}

is_named_claude() { # is_named_claude <pid>: argv0 basename is claude and it was launched with -n/--name <name>
    local arg prev="" first=1 claude=0 named=0
    while IFS= read -r -d '' arg; do # NUL-separated, so a newline inside an argument stays inside it
        if [ "$first" -eq 1 ]; then first=0; [ "${arg##*/}" = claude ] && claude=1; fi
        if [ "$prev" = -n ] || [ "$prev" = --name ]; then [ "$arg" = "$NAME" ] && named=1; fi
        prev="$arg"
    done 2>/dev/null < "$PROC/$1/cmdline"
    [ "$claude" -eq 1 ] && [ "$named" -eq 1 ]
}

in_foreground() { # in_foreground <pid>: its process group is the terminal's foreground group (stat fields pgrp and tpgid, read after the comm's closing paren)
    local rest pgrp tpgid
    rest="$(cat "$PROC/$1/stat" 2>/dev/null)" || return 1 # swallow-ok: an unreadable stat means not provably foreground, the caller refuses
    rest="${rest##*) }"
    read -r _ _ pgrp _ _ tpgid _ <<< "$rest"
    num "$pgrp" && num "$tpgid" && [ "$pgrp" -gt 0 ] && [ "$pgrp" = "$tpgid" ]
}

named_target() { # exactly one process, the session's or up to 3 levels below it through foreground processes only (each below the session holds its own terminal's foreground), must be the claude launched as `-n <name>`; checked before every wake
    local level=0 layer next p matches=0
    konsole processId
    layer="$out"
    num "$layer" || layer=""
    while [[ $layer =~ [0-9] ]] && [ "$level" -le 3 ]; do
        next=""
        for p in $layer; do
            num "$p" || continue
            [ "$level" -eq 0 ] || in_foreground "$p" || continue
            if is_named_claude "$p"; then matches=$((matches + 1)); named_pid="$p"; fi
            next="$next $(cat "$PROC/$p"/task/*/children 2>/dev/null)" # swallow-ok: no children file = a leaf, nothing below it to match
        done
        layer="$next"
        level=$((level + 1))
    done
    if [ "$matches" -ne 1 ]; then
        echo "bus-idle-waker: konsole session $SERVICE $SESSION does not run exactly one claude named $NAME, refusing" >&2
        end_state rc4
        exit 4
    fi
}
named_target

at_prompt() { # the screen shows the idle, empty input box (a bare ❯ line between two ─ rules) and no running turn's spinner above it
    # The top rule is a line starting with ─ (it carries the session name); a name wider than the window truncates it to ` <name>… ─`.
    konsole getAllDisplayedText true
    printf '%s\n' "$out" | awk '
        { line[NR] = $0 }
        /^❯/ { at = NR }
        END {
            if (!(at > 1 && (line[at - 1] ~ /^─/ || line[at - 1] ~ /^[ \t]*[^ \t]+…[ \t]+─+[ \t]*$/) && line[at + 1] ~ /^─/)) exit 1
            draft = line[at]; sub(/^❯/, "", draft); gsub(/\302\240|[ \t]/, "", draft)
            if (draft != "") exit 1
            for (i = at - 2; i > 0; i--) if (line[i] ~ /^[^ ]+ [A-Z][a-z]+…/) exit 1
        }'
}

WAKE_TEXT='You have unread himmel messages: call mcp__himmel-bus__read now.'
type_line() {
    konsole sendText "$1"
    sleep 0.3
    konsole sendText $'\r'
}

compact_named_target() {
    local sid="$1" arg
    named_target
    in_foreground "$named_pid" || return 1
    while IFS= read -r -d '' arg; do
        if [ "$arg" = --session-id ]; then
            IFS= read -r -d '' arg && [ "$arg" = "$sid" ]
            return
        fi
    done 2>/dev/null < "$PROC/$named_pid/cmdline"
    return 1
}

if [ -n "$COMPACT_DIR" ]; then
    . "$HERE/../lanes/lib/context-defaults.sh"
    . "$HERE/../lib/git-clean.sh"
    . "$HERE/../lib/prim.sh"
    . "$HERE/../lib/result.sh"
fi

compact_has_wake() {
    jq -nRr --argjson boundary "$2" '
        reduce inputs as $input ({offset:0, tasks:{}, waking:false};
            .offset as $offset | .offset += ($input | utf8bytelength + 1) |
            ($input | fromjson? // {}) as $row |
            reduce [($row.toolUseResult | objects | (.backgroundTaskId // .taskId) | strings)][] as $id
                (. ; .tasks[$id] = true) |
            reduce ([($row.toolUseResult | objects | .task_id | strings)]
                + [(if $row.type == "user" then $row.message.content
                    elif $row.type == "queue-operation" then $row.content
                    elif $row.type == "attachment" then $row.attachment.prompt else empty end)
                    | strings | split("<task-notification>")[1:][] | select(contains("<status>"))
                    | capture("<task-id>(?<id>[^<]+)</task-id>").id])[] as $id
                (. ; del(.tasks[$id]) | if $offset > $boundary then .waking = true else . end) |
            if $offset > $boundary and $row.type == "assistant" and $row.isSidechain != true
                then .waking = true else . end)
        | if .waking or (.tasks | length > 0) then "yes" else "no" end
    ' "$1"
}

compact_git_matches() {
    run_or_unknown git_clean -C "$COMPACT_WORKTREE" rev-parse --show-toplevel 2>/dev/null &&
        [ "$RESULT_OUT" = "$COMPACT_WORKTREE" ] &&
        run_or_unknown git_clean -C "$COMPACT_WORKTREE" rev-parse HEAD 2>/dev/null &&
        [ "$RESULT_OUT" = "$1" ] &&
        run_or_unknown git_clean -C "$COMPACT_WORKTREE" symbolic-ref --short HEAD 2>/dev/null &&
        [ "$RESULT_OUT" = "$2" ]
}

read_compact_request() {
    jq -er --arg doc "$COMPACT_DOC" --argjson now "$1" '
        select(.doc == $doc
            and (.session | strings | test("^[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}$"))
            and (.head | strings | test("^[a-f0-9]{40}$"))
            and (.branch | strings | length > 0)
            and (.boundary | type == "number" and . >= -1 and floor == .)
            and (.written_at | type == "number" and floor == . and . >= 0 and . <= $now))
        | [.session, .doc, .branch, .head, .boundary, .written_at] | @tsv
    ' "$2"
}

compact_step() {
    local request="$COMPACT_DIR/request.json" fields sid doc branch head boundary request_at
    local file transcript="" now latest ticket state prior checkpoint claim line status
    local doc_pattern='^/[-A-Za-z0-9._/ ]{1,249}$'
    if ! context_defaults_enabled || [ -L "$request" ]; then
        rm -f -- "$request"
        return 5
    fi
    now="$(date +%s)" || return 5
    if ! run_or_unknown read_compact_request "$now" "$request" 2>/dev/null; then
        rm -f -- "$request"
        return 5
    fi
    fields="$RESULT_OUT"
    IFS=$'\t' read -r sid doc branch head boundary request_at <<< "$fields"
    claim="$COMPACT_DIR/claim.$head"
    if [ -f "$claim/sent" ]; then
        request_at="$(cat -- "$claim/sent")" || return 5
    fi
    if ! [[ $request_at =~ ^[0-9]{1,12}$ ]] ||
        [ "$request_at" -le "$((now - 3600))" ] || [ "$request_at" -gt "$now" ]; then
        rm -f -- "$request"
        return 5
    fi
    if ! compact_git_matches "$head" "$branch" ||
        { [ -d "$claim" ] && [ ! -f "$claim/sent" ]; }; then
        rm -f -- "$request"
        return 5
    fi
    [ -d "$claim" ] || at_prompt || return 5
    for file in "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects"/*/"$sid.jsonl"; do
        [ -f "$file" ] || continue
        [ -z "$transcript" ] || return 5
        transcript="$file"
    done
    [ -n "$transcript" ] && [ -r "$transcript" ] || return 5
    latest="$({ grep -bF 'compact_boundary' "$transcript" || [ "$?" -eq 1 ]; } |
        jq -Rr 'capture("^(?<offset>[0-9]+):(?<row>.*)$") |
            select(.row | fromjson? | .type == "system" and .subtype == "compact_boundary" and .isSidechain == false) | .offset' |
        tail -n 1)" || return 5
    latest="${latest:--1}"
    if [ "$latest" != "$boundary" ]; then
        if [ -f "$claim/sent" ] && [ "$latest" -gt "$boundary" ]; then
            status="$(compact_has_wake "$transcript" "$latest")" || return 5
            if [ "$status" = no ]; then
                at_prompt || return 5
                compact_named_target "$sid" || return 5
                at_prompt && context_defaults_enabled || return 5
                rm -f -- "$request" || return 5
                type_line "$WAKE_TEXT"
                return 0
            fi
        fi
        rm -f -- "$request"
        return 5
    fi
    [ ! -d "$claim" ] || return 5
    [[ $branch =~ ^[A-Za-z0-9][A-Za-z0-9._/-]{0,149}$ &&
        $doc =~ $doc_pattern &&
        $COMPACT_WORKTREE =~ ^/[A-Za-z0-9._/-]{1,249}$ ]] || return 5
    [[ ${doc##*/} =~ ^([A-Z][A-Z0-9]{0,15}-[0-9]{1,10})- ]] || return 5
    ticket=${BASH_REMATCH[1]}
    checkpoint="$(awk '/^## / { results = ($0 ~ /^## (Results|Chief Rulings|Console Rulings)([[:space:]]|$)/) }
        results && /^- [0-9][0-9]:[0-9][0-9] LIVE (— |– |- )?CHECKPOINT / { line = $0 }
        END { print line }' "$doc")" || return 5
    case "$checkpoint" in
        *" CHECKPOINT $head pushed"|*" CHECKPOINT \`$head\` pushed") state=pushed ;;
        *" CHECKPOINT $head clean"|*" CHECKPOINT \`$head\` clean") state=clean ;;
        *) return 5 ;;
    esac
    run_or_unknown git_clean -C "$COMPACT_WORKTREE" for-each-ref --format='%(upstream)' --count=1 "refs/heads/$branch" || return 5
    prior="$RESULT_OUT"
    if [ -n "$prior" ]; then
        run_or_unknown git_clean -C "$COMPACT_WORKTREE" rev-parse --verify "$prior" || return 5
        prior="$RESULT_OUT"
    fi
    if [ "$prior" != "$head" ]; then
        [ "$state" = clean ] && git_clean -C "$COMPACT_WORKTREE" merge-base --is-ancestor HEAD refs/remotes/origin/main || return 5
    fi
    status="$(git_clean -C "$COMPACT_WORKTREE" status --porcelain --untracked-files=all)" || return 5
    [ -z "$status" ] || return 5
    line="/compact Keep worker role, $ticket, branch $branch, worktree $COMPACT_WORKTREE, HEAD $head $state. Keep review-owed marker, open findings and remaining steps in order. Nonce location: Token and console in $doc. Honor the restored chief and generation."
    [ "${#line}" -le 600 ] || return 5
    status=0
    bash "$HERE/chief-kit/live-subagents.sh" --session "$sid" >/dev/null 2>&1 || status=$?
    if [ "$status" -ne 0 ]; then
        if [ "$status" -ne 1 ] && mkdir "$COMPACT_DIR/unknown.$head" 2>/dev/null; then
            echo "bus-idle-waker: subagent liveness unknown for checkpoint $head, no compact sent" >&2
        fi
        return 5
    fi
    compact_named_target "$sid" || return 5
    compact_git_matches "$head" "$branch" || return 5
    status="$(git_clean -C "$COMPACT_WORKTREE" status --porcelain --untracked-files=all)" || return 5
    [ -z "$status" ] || return 5
    at_prompt && context_defaults_enabled || return 5
    mkdir -- "$claim" || return 5
    now="$(date +%s)" || return 5
    type_line "$line"
    printf '%s\n' "$now" | atomic_write "$claim/sent" || return 5
}

compact_step_result() {
    local step_rc=0
    (compact_step) >&2 || step_rc=$?
    printf '%s\n' "$step_rc"
}

since=0 last=0 polls=0 wakes=0 prev_n=-1 cap_tip="" compact_warning=""
while :; do
    polls=$((polls + 1))
    if [ -n "$PID" ] && ! kill -0 "$PID" 2>/dev/null; then
        echo "bus-idle-waker: konsole pid $PID gone, stopping: $NAME" >&2
        exit 0
    fi
    compact_error=""
    if [ -n "$COMPACT_DIR" ] && { [ -f "$COMPACT_DIR/request.json" ] || [ -L "$COMPACT_DIR/request.json" ]; }; then
        if ! context_compact_dir_ok "$COMPACT_DIR"; then
            compact_error="checkpoint runtime directory refused"
        elif compact_rc="$(with_lock "$COMPACT_DIR/lock" compact_step_result)"; then
            case "$compact_rc" in
                0)
                    compact_warning=""
                    [ "$MAX" -gt 0 ] && [ "$polls" -ge "$MAX" ] && exit 0
                    sleep "$POLL"
                    continue ;;
                1|3|4) exit "$compact_rc" ;;
                5) ;;
                *) compact_error="unexpected checkpoint step status" ;;
            esac
        else
            compact_error="checkpoint lock failed (status $?)"
        fi
    fi
    if [ -n "$compact_error" ] && [ "$compact_error" != "$compact_warning" ]; then
        printf 'bus-idle-waker: %s for %s; continuing ordinary mail polling\n' "$compact_error" "$NAME" >&2
    fi
    compact_warning="$compact_error"
    unread
    n="$UNREAD_N"
    now="${EPOCHREALTIME:-}"
    [ -n "$now" ] || now="$(date +%s.%N)"
    now="${now/,/.}"
    if [ "${n:-0}" -gt 0 ]; then
        if [ "$n" != "$prev_n" ]; then wakes=0; clear_capped; fi
        prev_n="$n"
        # `bus unread` is a 0/1 presence flag, so a second bus message leaves n at 1: once capped, the newest bus record number tells a new message from the old set.
        if [ "$wakes" -ge "$MAX_WAKES" ]; then
            tip_now="$("$BUS" tip "$NAME" 2>/dev/null)" # swallow-ok: an unreadable tip keeps the set capped, never wakes on a guess
            if ! num "$tip_now" || [ "$tip_now" -eq 0 ]; then :
            elif [ -z "$cap_tip" ]; then cap_tip="$tip_now"
            elif [ "$tip_now" -gt "$cap_tip" ]; then wakes=0; clear_capped; fi
        fi
        [ "$since" = 0 ] && since="$now"
        waited="$(awk -v a="$now" -v b="$since" 'BEGIN{printf "%d", (a-b)*1000}')"
        gap="$(awk -v a="$now" -v b="$last" 'BEGIN{printf "%d", (a-b)*1000}')"
        if [ "$waited" -ge "$(awk -v g="$GRACE" 'BEGIN{printf "%d", g*1000}')" ] \
            && { [ "$last" = 0 ] || [ "$gap" -ge "$(awk -v g="$REWAKE" 'BEGIN{printf "%d", g*1000}')" ]; } \
            && [ "$wakes" -lt "$MAX_WAKES" ] && [ "$BUS_STALE" -eq 0 ] && at_prompt; then
            named_target
            tip_pre=""
            if [ "$((wakes + 1))" -ge "$MAX_WAKES" ]; then
                tip_pre="$("$BUS" tip "$NAME" 2>/dev/null)" # swallow-ok: an unreadable tip leaves no baseline, the next good read becomes it
                { num "$tip_pre" && [ "$tip_pre" -gt 0 ]; } || tip_pre=""
            fi
            # a dialog can open between the first read and the keystroke: read the screen again right before sending
            if at_prompt; then
                # the TUI treats a \r glued to pasted text as part of the paste, so the Enter is its own call
                type_line "$WAKE_TEXT"
                last="$now"
                wakes=$((wakes + 1))
                if [ "$wakes" -ge "$MAX_WAKES" ]; then
                    cap_tip="$tip_pre"
                    echo "bus-idle-waker: rewake cap reached ($MAX_WAKES wakes for the same unread mail), no more wakes until a new message arrives or the unread count changes: $NAME" >&2
                    { mkdir -p "$STATE_DIR" && printf '%s\n' capped > "$STATE_DIR/$NAME"; } 2>/dev/null || true # swallow-ok: the state file is advisory, the stderr line above still reports
                fi
            fi
        fi
    else
        since=0 last=0 wakes=0 prev_n=0
        clear_capped
    fi
    [ "$MAX" -gt 0 ] && [ "$polls" -ge "$MAX" ] && exit 0
    sleep "$POLL"
done
