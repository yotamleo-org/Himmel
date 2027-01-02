#!/usr/bin/env bash
# scripts/hooks/hook-integrity-lock.sh -- per-session record lock.
#
# It lives in scripts/hooks/, not scripts/lib/, because scripts/hooks/ is one
# of the two directories record-hook-integrity.sh pins: the recorder VERIFIES
# this file against the committed blob before sourcing it (see the "lock lib:
# VERIFY, then source" block there), and only a file in the pinned tree has a
# committed blob to be verified against. It is a LIBRARY, never a wired hook —
# the hook inventory is the hand-maintained EXPECTED_SCRIPT_ORDER list in
# wire-hook-bash.mjs, which no directory scan feeds, so living here does not
# make it look like an unwired hook.
#
# The hook-integrity record at <dir>/<session_id>.json (see
# scripts/hooks/record-hook-integrity.sh) is read-merge-written by whichever
# side gets there first each session: this bash SessionStart recorder, and
# the JS launcher's twin (hook-integrity.js) when it advances a pin past
# HEAD. Without a lock, two concurrent writers can interleave a
# read/merge/rename and one publication silently clobbers the other. This
# lib is the ONE place the lock's on-disk format and constants live; both
# writers implement the identical protocol against it, so keep any change
# here mirrored in the JS twin.
#
# LOCK: `mkdir "<record_path>.lock"`, then create the file `owner` in it, which must
# not exist yet: its creator holds the lock. It has exactly three `key=value` lines:
#   pid=<pid>
#   pid_namespace=posix
#   start_time=<opaque token, or empty>
# `pid_namespace` remains in the shared protocol; an unknown namespace is never
# reclaimed. `start_time` is a pid-reuse guard:
# a dead pid can be recycled by the OS to an unrelated live process before we
# get around to checking it; comparing the process's start time (not just its
# aliveness) tells a live original from a live impostor with the same number.
#
# A dead owner's lock is reclaimed by RENAMING it to a transient
# `<record_path>.lock.dead.<pid>.<random>`, RE-READING the owner file there to
# confirm it is still the incarnation that was judged dead, and only then
# deleting it -- never by removing `<record_path>.lock` in place, and never
# without that second read; see hil_lock_reclaim for both. Such a graveyard
# path is never read by anything else; one surviving a crash mid-reclaim is
# inert litter, not a lock.
#
# CALLER FAILURE POSTURE (decided by the caller, not this lib): the
# SessionStart recorder is ADVISORY — when it cannot acquire the lock it
# exits 0 and writes nothing, the same outcome as never having run. The JS
# launcher's write path DENIES when it cannot acquire the lock, since it is
# advancing a pin mid-session rather than doing a best-effort initial record.
#
# PLATFORM GUARD: this is a POSIX shell library; its counterpart is the JS
# implementation in scripts/hooks/hook-integrity.js, which the launcher runs
# and which speaks the identical on-disk protocol. Both record
# pid_namespace=posix and refuse to reclaim a foreign namespace. Liveness
# runs `kill -0` under `LC_ALL=C` and classifies the errno text into
# alive/dead, defaulting an unrecognised message to ALIVE (fail closed); and
# start_time, read from /proc, is unavailable on hosts with no /proc
# (macOS), where the code degrades to the pid alone.
#
# CONVENTIONS: bash 3.2-safe (no mapfile/associative arrays). No comment line
# may BEGIN with the linter's name.
# COVERAGE: scripts/hooks/test-record-hook-integrity.sh.

# Overridable for tests; defaults are the spec values. Total
# retry budget is bounded at 200ms so a jammed lock never turns an advisory
# SessionStart hook into a slow one.
#
# Validated + normalized to base 10 here, once, at definition (same treatment
# critic-panel.sh gives CRITIC_TIMEOUT_SECS): HIL_LOCK_POLL_MS feeds a
# `$(( ))` arithmetic context in hil_lock_acquire's `waited=$((waited +
# HIL_LOCK_POLL_MS))`, and `$(( ))` is an OCTAL context — an operator- or
# test-supplied value with a leading zero (HIL_LOCK_POLL_MS=010) would
# silently read as 8, not 10. Worse than wrong math: `${VAR:-default}` only
# substitutes on UNSET/EMPTY, so a garbage override (HIL_LOCK_POLL_MS=abc)
# survives that substitution unchanged and then blows up the `$(( ))` --
# under `set -uo pipefail` (no -e, inherited from every caller that sources
# this lib) that failure does not stop the script, but it also leaves
# `waited` un-incremented, so hil_lock_acquire's own exit test never trips
# and the loop spins forever. Both constants get the same guard so neither
# can wedge the loop: invalid input is reported and replaced with the
# default rather than trusted.
_hil_valid_ms() {
    expr "$1" : '^[0-9][0-9]*$' > /dev/null 2>&1 && [ "$1" -gt 0 ] 2>/dev/null
}
if _hil_valid_ms "${HIL_LOCK_WAIT_MS:-200}"; then
    HIL_LOCK_WAIT_MS=$((10#${HIL_LOCK_WAIT_MS:-200}))
else
    echo "hook-integrity-lock: HIL_LOCK_WAIT_MS=$HIL_LOCK_WAIT_MS invalid, using 200" >&2
    HIL_LOCK_WAIT_MS=200
fi
if _hil_valid_ms "${HIL_LOCK_POLL_MS:-10}"; then
    HIL_LOCK_POLL_MS=$((10#${HIL_LOCK_POLL_MS:-10}))
else
    echo "hook-integrity-lock: HIL_LOCK_POLL_MS=$HIL_LOCK_POLL_MS invalid, using 10" >&2
    HIL_LOCK_POLL_MS=10
fi

hil_pid_namespace() {
    printf 'posix\n'
}

hil_start_time() {
    local pid="$1" stat_file="/proc/$1/stat"
    [ -n "$pid" ] || { printf ''; return 0; }
    [ -r "$stat_file" ] || { printf ''; return 0; }
    sed 's/.*) //' "$stat_file" 2>/dev/null | awk '{print $20}'
}

hil_read_owner() {
    local lock="$1" f="$1/owner" k v
    HIL_OWNER_PID=""
    HIL_OWNER_NS=""
    HIL_OWNER_START=""
    [ -r "$f" ] || return 1
    while IFS='=' read -r k v; do
        case "$k" in
            pid) HIL_OWNER_PID="$v" ;;
            pid_namespace) HIL_OWNER_NS="$v" ;;
            start_time) HIL_OWNER_START="$v" ;;
        esac
    done < "$f"
    case "$HIL_OWNER_PID" in
        ''|*[!0-9]*) return 1 ;;
    esac
    [ -n "$HIL_OWNER_NS" ] || return 1
    return 0
}

_hil_write_owner() {
    local lock="$1"
    local rc=0
    ( set -C; { printf 'pid=%s\npid_namespace=%s\nstart_time=%s\n' "$2" "$3" "$4" || exit 3; } > "$lock/owner" ) 2>/dev/null || rc=$?
    case "$rc" in
        0) [ -s "$lock/owner" ] || return 1 ;;
        3) return 1 ;;
        *) return 2 ;;
    esac
}

hil_classify_kill_error() {
    case "$1" in
        *[Nn]o\ such\ process*) printf 'dead\n' ;;
        *[Oo]peration\ not\ permitted*|*[Nn]ot\ owner*|*[Pp]ermission\ denied*)
            printf 'alive\n' ;;
        *) printf 'alive\n' ;;
    esac
}

hil_pid_liveness() {
    local pid="$1" err rc=0
    err=$(LC_ALL=C; kill -0 "$pid" 2>&1) || rc=$?
    if [ "$rc" -eq 0 ]; then
        printf 'alive\n'
        return 0
    fi
    if [ "$(hil_classify_kill_error "$err")" = "dead" ] \
        && { [ ! -d /proc/self ] || [ ! -d "/proc/$pid" ]; }; then
        printf 'dead\n'
        return 0
    fi
    printf 'alive\n'
}

_hil_remove_left_over() {
    local changed
    changed=$(stat -c %Y "$1" || stat -f %m "$1") || return 1
    case "$changed" in
        ''|*[!0-9]*) return 1 ;;
    esac
    [ $(($(date +%s) - changed)) -gt 5 ] && rmdir "$1"
}

hil_lock_reclaim() {
    local record="$1" lock="${1}.lock" our_ns live_start graveyard
    local seen_pid seen_ns seen_start
    our_ns=$(hil_pid_namespace)
    if ! hil_read_owner "$lock"; then
        _hil_remove_left_over "$lock"
        return
    fi
    [ "$HIL_OWNER_NS" = "$our_ns" ] || return 1
    if [ "$(hil_pid_liveness "$HIL_OWNER_PID")" = "alive" ]; then
        [ -n "$HIL_OWNER_START" ] || return 1
        live_start=$(hil_start_time "$HIL_OWNER_PID")
        if [ -z "$live_start" ] || [ "$live_start" = "$HIL_OWNER_START" ]; then
            return 1
        fi
    fi
    seen_pid="$HIL_OWNER_PID"
    seen_ns="$HIL_OWNER_NS"
    seen_start="$HIL_OWNER_START"
    graveyard="${lock}.dead.$$.${RANDOM}${RANDOM}"
    if [ -e "$graveyard" ]; then
        return 1
    fi
    mv "$lock" "$graveyard" 2>/dev/null || return 1
    if ! hil_read_owner "$graveyard" \
        || [ "$HIL_OWNER_PID" != "$seen_pid" ] \
        || [ "$HIL_OWNER_NS" != "$seen_ns" ] \
        || [ "$HIL_OWNER_START" != "$seen_start" ]; then
        [ -e "$lock" ] || mv "$graveyard" "$lock" 2>/dev/null || true
        return 1
    fi
    rm -rf "$graveyard" 2>/dev/null || true
    return 0
}

hil_lock_acquire() {
    local record="$1" lock="${1}.lock" waited=0 ns pid start poll_secs rc
    ns=$(hil_pid_namespace)
    pid=$$
    start=$(hil_start_time "$pid")
    poll_secs=$(awk -v ms="$HIL_LOCK_POLL_MS" 'BEGIN { printf "%.3f", ms / 1000 }' 2>/dev/null)
    [ -n "$poll_secs" ] || poll_secs=0.01
    while :; do
        # prim-ok: a bounded-retry lock with pid-namespace owner records and dead-owner reclaim, which with_lock cannot express; the pin writer must not depend on sourcing prim.sh
        if mkdir "$lock" 2>/dev/null; then
            rc=0
            _hil_write_owner "$lock" "$pid" "$ns" "$start" || rc=$?
            case "$rc" in
                0) return 0 ;;
                2) rmdir "$lock" 2>/dev/null ;;
                *)
                    rm -rf "$lock" 2>/dev/null || true
                    echo "hook-integrity-lock: could not write owner for $lock" >&2
                    return 1 ;;
            esac
        else
            hil_lock_reclaim "$record" >/dev/null 2>&1
        fi
        waited=$((waited + 10#$HIL_LOCK_POLL_MS))
        if [ "$waited" -gt "$HIL_LOCK_WAIT_MS" ]; then
            echo "hook-integrity-lock: could not acquire $lock" >&2
            return 1
        fi
        sleep "$poll_secs" 2>/dev/null
    done
}

hil_lock_release() {
    local record="$1" lock="${1}.lock" ns
    [ -e "$lock" ] || return 0
    ns=$(hil_pid_namespace)
    if hil_read_owner "$lock" && [ "$HIL_OWNER_PID" = "$$" ] && [ "$HIL_OWNER_NS" = "$ns" ]; then
        rm -rf "$lock" 2>/dev/null || true
    fi
    return 0
}
