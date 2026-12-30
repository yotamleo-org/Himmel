#!/usr/bin/env bash
# own-test-run.sh - start a test script in a box, so that the session that started it can end it with all it left behind.
# Usage: own-test-run.sh start <script> [args...] | end <number> | list. Gives nobody permission to run a test here.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=himmel-tmp.sh
# shellcheck disable=SC1091
. "$HERE/himmel-tmp.sh"
# shellcheck source=proc-tree.sh
# shellcheck disable=SC1091
. "$HERE/proc-tree.sh"

say() { printf 'own-test-run: %s\n' "$*" >&2; }
refuse() { say "refused: $*"; exit 2; }
usage() {
    cat <<'EOF'
own-test-run.sh start <script> [args...]
    Runs `bash -- <script> [args...]` in a box of its own. The run's number goes to
    stderr; output and end code are the script's.
own-test-run.sh end <number>
    Ends what is in that box, one process at a time: TERM, after 3 seconds KILL.
    Ends with 0 when nothing is left, 1 when something is left, 2 when refused.
own-test-run.sh list
    This session's runs that still have processes.

The box is a systemd scope, or else a process group. A group is trusted only while a
process known from it is still the same one; otherwise nothing is ended.
A scope limits memory and swap, each to HIMMEL_WORKER_SESSION_MEMORY_MAX (default 12G).
A T3, Claude or Codex program in the box is left and listed.
This gives nobody permission to run a test on a computer where none may run.
EOF
}

write_record() {
    printf 'session=%s\nbox=%s\npid=%s\nscript=%s\nidentity=%s\n' "$SESSION" "$BOX" "$1" "${SCRIPT//$'\n'/ }" "$2" > "$RECORD.new" \
        && mv -f "$RECORD.new" "$RECORD"
}

read_record() {
    local text
    RECORD="$DIR/$1"
    WHY="no run with this number"
    [ -f "$RECORD" ] && [ ! -L "$RECORD" ] && [ -O "$RECORD" ] || return 1
    WHY="its record is broken"
    text="$(cat "$RECORD")" || return 1
    case "$text" in session=*$'\n'box=*$'\n'pid=*$'\n'script=*$'\n'identity=*) ;; *) return 1 ;; esac
    if [ "${text%%$'\n'*}" != "session=$SESSION" ]; then
        WHY="another session started it"
        return 1
    fi
    BOX="${text#*$'\n'box=}"; BOX="${BOX%%$'\n'*}"
    PID="${text#*$'\n'pid=}"; PID="${PID%%$'\n'*}"
    SCRIPT="${text#*$'\n'script=}"; SCRIPT="${SCRIPT%%$'\n'*}"
    IDENTITY="${text#*$'\n'identity=}"
    KNOWN_PIDS=(); KNOWN_IDS=()
    case "$BOX" in
        scope) ;;
        group)
            case "$PID" in ''|0*|1|*[!0-9]*) return 1 ;; esac
            [ -n "$IDENTITY" ] || return 1
            KNOWN_PIDS=("$PID"); KNOWN_IDS=("$IDENTITY") ;;
        *) return 1 ;;
    esac
}

scope_path() {
    local cg
    cg="$(systemctl --user show -p ControlGroup --value "himmel-test-run-$1.scope" 2>/dev/null)" || return 1
    case "$cg" in
        */"himmel-test-run-$1.scope") printf '%s\n' "$cg" ;;
        '') ;;
        *) return 1 ;;
    esac
}

members() {
    if [ "$BOX" = scope ]; then
        [ -n "$CGROUP" ] || return 0
        find "/sys/fs/cgroup$CGROUP" -name cgroup.procs -exec cat {} + 2>/dev/null
        return 0
    fi
    proc_tree_group_members "$PID"
}

one_line() { printf ' %s ' "$(members | tr '\n' ' ')"; }

group_sure() {
    local i=0 now
    now="$(one_line)"
    while [ "$i" -lt "${#KNOWN_PIDS[@]}" ]; do
        case "$now" in
            *" ${KNOWN_PIDS[$i]} "*)
                if proc_tree_process_identity_matches "${KNOWN_PIDS[$i]}" "${KNOWN_IDS[$i]}"; then return 0; fi ;;
        esac
        i=$((i + 1))
    done
    return 1
}

remember_group() {
    local p id
    [ "$BOX" = group ] || return 0
    group_sure || return 1
    for p in $(members); do
        id="$(proc_tree_process_identity "$p")" || continue
        KNOWN_PIDS[${#KNOWN_PIDS[@]}]="$p"
        KNOWN_IDS[${#KNOWN_IDS[@]}]="$id"
    done
}

in_box() {
    local line
    if [ "$BOX" = scope ]; then
        line="$(cat "/proc/$1/cgroup" 2>/dev/null)" || return 1
        case "$line" in "0::$CGROUP"|"0::$CGROUP/"*) return 0 ;; esac
        return 1
    fi
    group_sure || return 1
    case "$(one_line)" in *" $1 "*) return 0 ;; esac
    return 1
}

program_name() {
    local name
    name="$(ps -p "$1" -o comm= 2>/dev/null)" || return 1
    printf '%s\n' "${name##*/}"
}

program_words() {
    program_name "$1" || return 1
    ps -ww -p "$1" -o command= 2>/dev/null | awk '{ print $1; first = 1
        for (i = 2; i <= NF; i++)
            if (first && $i !~ /^-/) { print $i; first = 0 }
            else if ($i ~ /\/(@anthropic-ai\/claude-code|@openai\/codex|t3\/dist)\//) print $i }'
}

is_agent_program() {
    local word name
    while IFS= read -r word; do
        case "$word" in */@anthropic-ai/claude-code/*|*/@openai/codex/*|*/t3/dist/*) return 0 ;; esac
        name="${word##*/}"
        case "$name" in *.sh) continue ;; esac
        case "${name%.*}" in
            t3|T3|t3code|t3-code|T3-Code|claude|Claude|codex|Codex|codex-*) return 0 ;;
        esac
    done <<EOF
$(program_words "$1")
EOF
    return 1
}

signal_all() {
    local p
    for p in $(members); do
        is_agent_program "$p" && continue
        in_box "$p" || continue
        kill "-$1" "$p" 2>/dev/null || :
    done
}

work_left() {
    local p
    for p in $(members); do
        is_agent_program "$p" || return 0
    done
    return 1
}

show() {
    local p
    for p in $(members); do
        printf '%s %s\n' "$p" "$(program_name "$p")"
    done
}

number_line() { printf 'own-test-run: run %s; end it with: bash scripts/lib/own-test-run.sh end %s\n' "$1" "$1"; }

new_record() {
    local i=0
    while [ "$i" -lt 5 ]; do
        NUMBER="$(od -An -N4 -tu4 /dev/urandom | tr -d ' \n')"
        case "$NUMBER" in ''|*[!0-9]*) return 1 ;; esac
        NUMBER=$((NUMBER % 900000000 + 100000000))
        RECORD="$DIR/$NUMBER"
        if (umask 077 && set -C && : > "$RECORD") 2>/dev/null; then return 0; fi
        i=$((i + 1))
    done
    return 1
}

first_identity() {
    local i=0 id
    while [ "$i" -lt 200 ]; do
        id="$(proc_tree_process_identity "$1")" || id=""
        case "$id" in *"bash -- $SCRIPT"*) printf '%s\n' "$id"; return 0 ;; esac
        case "$(ps -p "$1" -o stat= 2>/dev/null)" in ''|Z*) return 1 ;; esac
        sleep 0.05
        i=$((i + 1))
    done
    return 1
}

run_in_scope() {
    write_record "" "" || refuse "cannot write the record"
    "${SCOPE[@]}" "--unit=himmel-test-run-$NUMBER" -- \
        bash -c "printf '%s\n' \"\$1\" >&2; shift; exec bash -- \"\$@\"" _ "$(number_line "$NUMBER")" "$@"
}

run_in_group() {
    local pid id
    set -m
    bash -- "$@" &
    pid=$!
    set +m
    id="$(first_identity "$pid")" || id=""
    if write_record "$pid" "$id" && [ -n "$id" ]; then
        number_line "$NUMBER" >&2
    else
        say "run $NUMBER is not on record and cannot be ended by number"
    fi
    wait "$pid"
}

start_run() {
    local rc=0 cap="${HIMMEL_WORKER_SESSION_MEMORY_MAX:-12G}"
    SCRIPT="${1:-}"
    case "$SCRIPT" in
        '') refuse "start needs a script file" ;;
        -*) refuse "start takes no option; its first word is the script file" ;;
    esac
    [ -f "$SCRIPT" ] || refuse "no such script file: $SCRIPT"
    (umask 077 && mkdir -p "$DIR") || refuse "cannot make $DIR"
    [ -O "$DIR" ] && [ ! -L "$DIR" ] || refuse "$DIR is not this user's own folder"
    new_record || refuse "cannot write a record in $DIR"
    SCOPE=(systemd-run --user --scope --quiet --collect --slice-inherit -p "MemoryMax=$cap" -p "MemorySwapMax=$cap")
    BOX=group
    if [ -f /sys/fs/cgroup/cgroup.controllers ] && "${SCOPE[@]}" "--unit=himmel-test-probe-$NUMBER" -- true >/dev/null 2>&1; then
        BOX=scope
    fi
    "run_in_$BOX" "$@" || rc=$?
    if read_record "$NUMBER" && { [ "$BOX" = group ] || CGROUP="$(scope_path "$NUMBER")"; } && [ -n "$(members)" ]; then
        say "run $NUMBER is over but left processes behind:"
        show >&2
    else
        rm -f "$RECORD"
    fi
    exit "$rc"
}

end_run() {
    local before p name i=0 same=0
    case "${1:-}" in ''|*[!0-9]*) refuse "end needs the run's number" ;; esac
    read_record "$1" || refuse "$1: $WHY"
    if [ "$BOX" = scope ]; then
        CGROUP="$(scope_path "$1")" || refuse "$1: systemd does not answer for this run"
    else
        proc_tree_process_identity_matches "$PID" "$IDENTITY" || same=$?
        [ "$same" -ne 1 ] || [ -z "$(proc_tree_process_identity "$PID")" ] || refuse "$1: process number $PID belongs to another process by now"
        if [ -n "$(members)" ] && ! remember_group; then
            say "$1: its first process has ended, so nothing here is surely its own; nothing is ended"
            show | sed 's/^/left /'
            exit 1
        fi
    fi
    before="$(show)"
    signal_all TERM
    while [ "$i" -lt 30 ] && work_left; do
        remember_group || :
        sleep 0.1
        i=$((i + 1))
    done
    i=0
    while [ "$i" -lt 5 ] && work_left; do
        signal_all KILL
        sleep 0.2
        i=$((i + 1))
    done
    while read -r p name; do
        [ -n "$p" ] || continue
        case "$(one_line)" in *" $p "*) ;; *) printf 'ended %s %s\n' "$p" "$name" ;; esac
    done <<EOF
$before
EOF
    if [ -n "$(members)" ]; then
        show | sed 's/^/left /'
        exit 1
    fi
    rm -f "$RECORD"
    echo "run $1: nothing is left"
}

list_runs() {
    local f n
    for f in "$DIR"/*; do
        n="${f##*/}"
        case "$n" in *[!0-9]*) continue ;; esac
        read_record "$n" || continue
        CGROUP=""
        if [ "$BOX" = scope ]; then CGROUP="$(scope_path "$n")" || continue; fi
        [ -n "$(members)" ] || continue
        if [ "$BOX" = group ] && ! group_sure; then
            printf '%s %s (its first process has ended: end only lists what is left)\n' "$n" "$SCRIPT"
        else
            printf '%s %s\n' "$n" "$SCRIPT"
        fi
        show | sed 's/^/    /'
    done
}

command="${1:-}"
[ "$#" -eq 0 ] || shift
case "$command" in
    start|end|list) ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
esac
SESSION="${CLAUDE_CODE_SESSION_ID:-${CODEX_THREAD_ID:-}}"
case "$SESSION" in
    ''|*[!A-Za-z0-9_-]*) refuse "this session has no usable number (CLAUDE_CODE_SESSION_ID, in Codex CODEX_THREAD_ID)" ;;
esac
ROOT="$(himmel_tmp_root)" || refuse "no disk-backed temp root"
DIR="$ROOT/own-test-runs"
CGROUP=""
case "$command" in
    start) start_run "$@" ;;
    end) end_run "$@" ;;
    list) list_runs ;;
esac
