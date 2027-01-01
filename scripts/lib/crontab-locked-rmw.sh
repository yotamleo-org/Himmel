#!/usr/bin/env bash
# crontab-locked-rmw.sh — one locked read-modify-write of the user crontab.
#
# Usage: crontab_locked_rmw <crontab-bin> <edit-fn> [crontab-arg...]; the edit function reads the table from $CRON_TAB, prints the new table on stdout, and a nonzero return writes nothing.

# shellcheck source=prim.sh
. "$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)/prim.sh" || return 1

# crontab_is_empty <exit code of crontab -l> <its message>: true only when crontab says that this user has no table.
crontab_is_empty() {
    local says='^([^[:space:]]*crontab: )?no crontab for [^[:space:]]+$'
    [ "$1" -eq 1 ] && [[ "$2" =~ $says ]]
}

crontab_write() {
    local limit="${CRONTAB_WRITE_TIMEOUT:-60}" pid note ticks=0 rc=0
    if [ "${CRONTAB_WRITE_UNAME:-$(uname -s 2>/dev/null)}" = Darwin ]; then
        note="    macOS may now ask to let Terminal change a scheduled job. Without an answer the write stops after ${limit}s and the crontab stays as it was. To cancel, or if you press Ctrl-C while the question is open, choose Don't Allow."
        { echo "$note" >/dev/tty; } 2>/dev/null || echo "$note" >&2
    fi
    (trap - INT QUIT; exec "$@" -) <&0 &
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
    local bin="$1" edit="$2" new rc=0
    shift 2
    CRON_TAB=""
    if command -v "$bin" >/dev/null 2>&1; then
        CRON_TAB="$(export LC_ALL=C; "$bin" "$@" -l 2>&1)" || rc=$?
        if [ "$rc" -ne 0 ]; then
            crontab_is_empty "$rc" "$CRON_TAB" || { echo "ERR crontab-locked-rmw: cannot read the crontab: $CRON_TAB" >&2; return 4; }
            CRON_TAB="" rc=0
        fi
    fi
    new="$(mktemp "${TMPDIR:-/tmp}/crontab-rmw.XXXXXX")" || return 4
    "$edit" > "$new" || rc=$?
    if [ "$rc" -eq 0 ] && ! crontab_write "$bin" "$@" < "$new"; then
        echo "ERR crontab-locked-rmw: crontab install failed" >&2
        rc=4
    fi
    rm -f "$new"
    return "$rc"
}

crontab_locked_rmw() {
    local lock="${HIMMEL_CRONTAB_LOCK:-}"
    [ "$#" -ge 2 ] || { echo "usage: crontab_locked_rmw <crontab-bin> <edit-fn> [crontab-arg...]" >&2; return 2; }
    if [ -z "$lock" ]; then
        [ -n "${HOME:-}" ] || { echo "ERR crontab-locked-rmw: no HOME for the lock file" >&2; return 4; }
        lock="$HOME/.himmel/state/crontab.lock"
    fi
    mkdir -p "$(dirname "$lock")" || return 4
    with_lock "$lock" _crmw_locked "$@"
}
