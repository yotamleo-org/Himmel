#!/usr/bin/env bash
# shellcheck disable=SC2034
LOOKS_QUIET=4
LOOKS_WAKE=12
HANG_SEC=120
# shellcheck source=scripts/lib/canon-path.sh
# shellcheck disable=SC1091
. "$(dirname "${BASH_SOURCE[0]}")/../../lib/canon-path.sh"
LOOKS_ROOT="$(canon_path "$WORK")" || exit 1

watch_log() { WLOG="$1.wait.ticklog"; }

start() {
    local inbox="$1" out="$2"; shift 2
    watch_log "$inbox"
    bash "$WAIT" "$inbox" "$@" > "$out" 2>"$out.err" &
    WPID=$!
}

stop_waiter() {
    local to=${2:-$1} t0=$SECONDS
    kill -- "$to" 2>/dev/null
    while kill -0 "$1" 2>/dev/null && [ $((SECONDS - t0)) -lt 60 ]; do sleep 0.1; done
    kill -KILL -- "$to" 2>/dev/null
    wait "$1" 2>/dev/null
}

count_looks() {
    local dir file
    begun=0
    dir=$(canon_path "${1%/*}") || return 0
    file="$dir/${1##*/}"
    case "$file" in "$LOOKS_ROOT"/*) ;; *) return 0 ;; esac
    [ ! -f "$file" ] || while read -r _; do begun=$((begun + 1)); done < "$file"
}

await_looks() {
    local t0=$SECONDS before
    count_looks "$WLOG"; before=$begun
    while kill -0 "$1" 2>/dev/null; do
        count_looks "$WLOG"
        [ $((begun - before)) -lt "$2" ] || return 0
        [ $((SECONDS - t0)) -lt "$HANG_SEC" ] || return 1
        sleep 0.1
    done
}

wait_exit() {
    if ! await_looks "$1" "${2:-$LOOKS_WAKE}"; then
        rc=hung; stop_waiter "$1"; fail "a waiter neither ended nor looked for ${HANG_SEC}s"
    elif kill -0 "$1" 2>/dev/null; then rc=running
    else wait "$1"; rc=$?; fi
}
wait_quiet() { wait_exit "$1" "$LOOKS_QUIET"; }

alive_after_looks() {
    if ! await_looks "$1" "$LOOKS_QUIET"; then echo hung
    elif kill -0 "$1" 2>/dev/null; then echo running
    else echo exited; fi
}

wait_beat() {
    local t0=$SECONDS
    while ! grep -qE "pid=$WPID $2" "$1.wait" 2>/dev/null; do
        if ! kill -0 "$WPID" 2>/dev/null || [ $((SECONDS - t0)) -ge "$HANG_SEC" ]; then
            grep -qE "pid=$WPID $2" "$1.wait" 2>/dev/null
            return
        fi
        sleep 0.1
    done
}
wait_hb() { wait_beat "$1" 'key=[0-9a-f]'; }

wait_until() {
    local t0=$SECONDS
    until "$@"; do
        [ $((SECONDS - t0)) -lt "$HANG_SEC" ] || return 1
        sleep 0.1
    done
}

arm() {
    local least="$1" out="$2" t0=$SECONDS before pid got
    shift 2
    count_looks "$1.wait.ticklog"; before=$begun
    setsid bash "$WAIT" "$@" > "$out" 2>"${ARM_ERR:-/dev/null}" &
    pid=$!
    while kill -0 "$pid" 2>/dev/null; do
        count_looks "$1.wait.ticklog"
        if [ $((SECONDS - t0)) -gt "$least" ] && [ $((begun - before)) -ge "$LOOKS_QUIET" ]; then
            stop_waiter "$pid" "-$pid"; got=$?
            if [ "$got" -ge 128 ] && [ "$got" -ne 137 ]; then rc=124; else rc=$got; fi
            return
        fi
        if [ $((SECONDS - t0)) -ge "$HANG_SEC" ]; then
            stop_waiter "$pid" "-$pid"; rc=hung; fail "a waiter neither ended nor looked for ${HANG_SEC}s"; return
        fi
        sleep 0.1
    done
    wait "$pid"; rc=$?
}
SIDE_MAX=4
SIDE_N=0
SIDE_CASES=()
side() {
    if [ "$SIDE_N" -ge "$SIDE_MAX" ]; then wait -n; SIDE_N=$((SIDE_N - 1)); fi
    (
        before=$fails; WORK="$TOP/$1"; mkdir -p "$WORK" || exit 1
        trap 'kill $(jobs -p) 2>/dev/null' EXIT
        stand_ins
        "$1"
        echo "$((fails - before))" > "$TOP/$1.end"
    ) &
    SIDE_N=$((SIDE_N + 1)); SIDE_CASES+=("$1")
}
side_end() {
    local c n
    wait
    for c in "${SIDE_CASES[@]}"; do
        if [ -f "$TOP/$c.end" ] && read -r n < "$TOP/$c.end"; then
            fails=$((fails + n))
        else
            fail "case $c did not reach its end"
        fi
    done
}
