#!/usr/bin/env bash
# crontab-locked-rmw.sh — one locked read-modify-write of the user crontab.
#
# Usage: crontab_locked_rmw <crontab-bin> <edit-fn>; the edit function reads the table from $CRON_TAB, prints the new table on stdout, and a nonzero return writes nothing.

# shellcheck source=prim.sh
. "$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)/prim.sh" || return 1

_crmw_locked() {
    local bin="$1" edit="$2" err new rc=0
    CRON_TAB=""
    if command -v "$bin" >/dev/null 2>&1; then
        if ! CRON_TAB="$(LC_ALL=C "$bin" -l 2>&1)"; then
            err="$CRON_TAB"; CRON_TAB=""
            case "$err" in
                *"no crontab"*) ;;
                *) echo "ERR crontab-locked-rmw: cannot read the crontab: $err" >&2; return 4 ;;
            esac
        fi
    fi
    new="$(mktemp "${TMPDIR:-/tmp}/crontab-rmw.XXXXXX")" || return 4
    "$edit" > "$new" || rc=$?
    if [ "$rc" -eq 0 ] && ! "$bin" - < "$new"; then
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
