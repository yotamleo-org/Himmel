#!/usr/bin/env bash
# crontab-locked-rmw.sh — one locked read-modify-write of the user crontab.
#
# Usage: crontab_locked_rmw <crontab-bin> <edit-fn>; the edit function reads the table from $CRON_TAB, prints the new table on stdout, and a nonzero return writes nothing.

# shellcheck source=prim.sh
. "$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)/prim.sh" || return 1

crontab_write() {
    local bin="$1" limit="${CRONTAB_WRITE_TIMEOUT:-60}" pid note ticks=0 rc=0
    if [ "${CRONTAB_WRITE_UNAME:-$(uname -s 2>/dev/null)}" = Darwin ]; then
        note="    macOS may now ask to let Terminal change a scheduled job. Without an answer the write stops after ${limit}s and the crontab stays as it was. To cancel, or if you press Ctrl-C while the question is open, choose Don't Allow."
        { echo "$note" >/dev/tty; } 2>/dev/null || echo "$note" >&2
    fi
    (trap - INT QUIT; exec "$bin" -) <&0 &
    pid=$!
    while kill -0 "$pid" 2>/dev/null; do
        if [ "$ticks" -ge $((limit * 10)) ]; then
            kill "$pid" 2>/dev/null || true
            ticks=0
            while kill -0 "$pid" 2>/dev/null && [ "$ticks" -lt 10 ]; do
                sleep 0.1
                ticks=$((ticks + 1))
            done
            kill -9 "$pid" 2>/dev/null || true
            wait "$pid" 2>/dev/null || rc=$?
            [ "$rc" -ne 0 ] || return 0
            echo "ERR crontab write: no answer within ${limit}s, stopped (on macOS this is a permission question nobody answered)" >&2
            return 124
        fi
        sleep 0.1
        ticks=$((ticks + 1))
    done
    wait "$pid" || rc=$?
    return "$rc"
}

_crmw_locked() {
    local bin="$1" edit="$2" err new rc=0
    CRON_TAB=""
    if command -v "$bin" >/dev/null 2>&1; then
        if ! CRON_TAB="$(export LC_ALL=C; "$bin" -l 2>&1)"; then
            err="$CRON_TAB"; CRON_TAB=""
            case "$err" in
                *"no crontab"*) ;;
                *) echo "ERR crontab-locked-rmw: cannot read the crontab: $err" >&2; return 4 ;;
            esac
        fi
    fi
    new="$(mktemp "${TMPDIR:-/tmp}/crontab-rmw.XXXXXX")" || return 4
    "$edit" > "$new" || rc=$?
    if [ "$rc" -eq 0 ] && ! crontab_write "$bin" < "$new"; then
        echo "ERR crontab-locked-rmw: crontab install failed" >&2
        rc=4
    fi
    rm -f "$new"
    return "$rc"
}

crontab_locked_rmw() {
    local lock="${HIMMEL_CRONTAB_LOCK:-}"
    [ "$#" -eq 2 ] || { echo "usage: crontab_locked_rmw <crontab-bin> <edit-fn>" >&2; return 2; }
    if [ -z "$lock" ]; then
        [ -n "${HOME:-}" ] || { echo "ERR crontab-locked-rmw: no HOME for the lock file" >&2; return 4; }
        lock="$HOME/.himmel/state/crontab.lock"
    fi
    mkdir -p "$(dirname "$lock")" || return 4
    with_lock "$lock" _crmw_locked "$1" "$2"
}
