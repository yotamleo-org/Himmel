#!/usr/bin/env bash
# scripts/himmel/phase-entry.sh - answer one hook-table entry with the himmel runtime, and with today's command on any fault of the runtime.
# standalone-cli: operator — named by a hook table; run by hand to probe one entry.
# Usage: phase-entry.sh <event> <name> <limit-seconds> <today's command>, call on stdin. Platform guard: POSIX bash 3.2+, no sourced files; jq or node checks an answer.
set -u

event=${1:-} name=${2:-} limit=${3:-} today=${4:-}

give_up() {
    printf 'himmel phase entry: %s\n' "$1" >&2
    case "$event" in PreToolUse|PermissionRequest|UserPromptSubmit) exit 2 ;; esac
    exit 0
}
[ -n "$today" ] || give_up "usage: phase-entry.sh <event> <name> <limit-seconds> <command>"

bin=${HOME:-}/.himmel/phase/himmel
[ -e "$bin" ] || exec sh -c "$today"
work=$(mktemp -d "${HOME:-}/.himmel/phase/.call.XXXXXX" 2>/dev/null) || exec sh -c "$today" # prim-ok: the entry runs on machines with no shared lib loaded
pid='' dog=''
trap 'rm -rf "$work"' EXIT
trap '[ -z "$pid" ] || kill -9 "$pid" 2>/dev/null; [ -z "$dog" ] || kill "$dog" 2>/dev/null; give_up "interrupted"' HUP INT TERM
call=$(cat; printf x); call=${call%x}

one_object() {
    if command -v jq >/dev/null 2>&1; then jq -es 'length == 1 and (.[0] | type == "object")' < "$1" >/dev/null 2>&1 # read-sink-ok: $1 is this script's own scratch file
    elif command -v node >/dev/null 2>&1; then node -e 'const o = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")); process.exit(o && typeof o === "object" && !Array.isArray(o) ? 0 : 1)' "$1" >/dev/null 2>&1
    else
        return 1
    fi
}

log_fault() {
    local dir="${HOME:-}/.himmel/log" log session
    log="$dir/fallback.log"
    session=$(jq -r '.session_id // empty' < "$work/in" 2>/dev/null | tr -cd 'A-Za-z0-9._-' | cut -c 1-100)
    mkdir -p "$dir" || return 0
    [ "$1" != pin ] || [ -z "$session" ] || ! awk -v s="session=$session" '$4 == "cause=pin" && $6 == s { f = 1 } END { exit !f }' "$log" 2>/dev/null || return 0
    printf 'time=%s entry=%s event=%s cause=%s status=%s session=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$name" "$event" "$1" "$2" "${session:--}" >> "$log"
}

fall_back() {
    trap - HUP INT TERM
    log_fault "$1" "$2" 2>/dev/null
    sh -c "$today" < <(printf '%s' "$call" 2>/dev/null)
    exit $?
}

printf '%s' "$call" 2>/dev/null > "$work/in" || fall_back no-room -

case "$limit" in ''|*[!0-9]*) fall_back bad-limit - ;; esac
share=$((10#$limit / 3))
[ "$share" -ge 2 ] || share=2
[ "$share" -le 10 ] || share=10
[ "$name" != record-subagent-state ] || share=1
[ "$share" -lt "$((10#$limit))" ] || fall_back short-limit -

pinned_ok() {
    local session dir pin blob now want got note
    session=$(jq -r '.session_id // empty' < "$work/in")
    case "$session" in ''|*[!A-Za-z0-9_-]*) return 1 ;; esac
    dir=${HOME:-}/.claude/himmel/hook-integrity
    pin=${CLAUDE_PROJECT_DIR:-}/scripts/hooks/lib/phase-pin.sh
    blob=$(git hash-object --no-filters -- "$pin") || return 1
    [ "$(jq -r '.pins["scripts/hooks/lib/phase-pin.sh"] // empty' < "$dir/$session.json")" = "$blob" ] || return 1
    now=$(stat -L -c '%s %i %y %z' "$bin" 2>/dev/null || stat -L -f '%z %i %Fm %Fc' "$bin") || return 1
    note=$dir/$session.phase-pin
    if [ -e "$note" ]; then
        [ "$(cat "$note")" = "$blob $now" ] # read-sink-ok: this script's own note
        return
    fi
    want=$(sed -n 's/^PHASE_PIN_PROGRAM=\([0-9a-f]\{64\}\)$/\1/p' "$pin")
    if command -v sha256sum >/dev/null 2>&1; then got=$(sha256sum < "$bin"); else got=$(shasum -a 256 < "$bin"); fi
    [ -n "$want" ] && [ "${got%% *}" = "$want" ] || return 1
    printf '%s\n' "$blob $now" > "$work/note" && mv -f "$work/note" "$note" # prim-ok: the entry runs on machines with no shared lib loaded
}

pinned_events='PreToolUse PermissionRequest UserPromptSubmit'
case " $pinned_events " in
    *" $event "*)
        pinned_ok 2>/dev/null || fall_back pin - ;;
    *)
        placed=${HOME:-}/.himmel/phase/placed
        size=$(wc -c < "$bin" 2>/dev/null | tr -d ' ')
        mtime=$(stat -c %Y "$bin" 2>/dev/null || stat -f %m "$bin" 2>/dev/null)
        { grep -qx "size=$size" "$placed" && grep -qx "mtime=$mtime" "$placed"; } 2>/dev/null || fall_back changed - ;;
esac

count_answer() {
    mkdir -p "${HOME:-}/.himmel/log" && printf 'entry=%s\n' "$name" >> "${HOME:-}/.himmel/log/answered.log"
}

entry="${CLAUDE_PROJECT_DIR:-}/scripts/himmel/phase/$name"

report_fits() {
    local check ran
    : > "$work/want"
    while IFS= read -r check || [ -n "$check" ]; do printf 'ran %s\n' "$check" >> "$work/want"; done 2>/dev/null < "$entry.checks"
    [ -s "$work/want" ] && [ -f "$work/report" ] || return 1
    if [ "$1" = allow ]; then
        echo allow >> "$work/want"
    else
        ran=$(grep -c '^ran ' "$work/report")
        [ "$ran" -ge 1 ] || return 1
        head -n "$ran" "$work/want" > "$work/upto"
        check=$(tail -n 1 "$work/upto")
        printf 'deny %s\n' "${check#ran }" >> "$work/upto"
        mv -f "$work/upto" "$work/want"
    fi
    cmp -s "$work/want" "$work/report"
}

"$bin" hook --harness claude --event "$event" --index "$entry.json" --report "$work/report" < "$work/in" > "$work/out" 2> "$work/err" &
pid=$!
(
    sleep "$share" &
    nap=$!
    trap 'kill "$nap" 2>/dev/null; exit 0' TERM
    wait "$nap"
    : > "$work/late"
    kill -9 "$pid"
) < /dev/null > /dev/null 2>&1 &
dog=$!
wait "$pid" 2>/dev/null
rc=$?
kill "$dog" 2>/dev/null
pid='' dog=''

[ ! -e "$work/late" ] || fall_back time "$rc"
case "$rc" in
    0)
        [ ! -s "$work/out" ] || one_object "$work/out" || fall_back broken-answer "$rc"
        report_fits allow || fall_back report "$rc"
        count_answer 2>/dev/null
        cat "$work/out"; cat "$work/err" >&2
        exit 0 ;;
    42)
        one_object "$work/out" || fall_back broken-answer "$rc"
        report_fits deny || fall_back report "$rc"
        count_answer 2>/dev/null
        cat "$work/out"
        if [ -s "$work/err" ]; then cat "$work/err" >&2
        else
            reason=$(jq -r '.hookSpecificOutput.permissionDecisionReason // .reason // empty' < "$work/out" 2>/dev/null)
            printf '%s\n' "${reason:-refused by the himmel runtime}" >&2
        fi
        exit 2 ;;
    *) fall_back status "$rc" ;;
esac
