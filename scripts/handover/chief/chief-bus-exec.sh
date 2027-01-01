#!/usr/bin/env bash
# chief-bus-exec.sh <session> [--predecessor <old session>] -- <command...>
set -u

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
session="$1"; shift
predecessor=""
if [ "${1:-}" = --predecessor ]; then predecessor="$2"; shift 2; fi
[ "${1:-}" = -- ] && shift

for bus_var in $(compgen -v HIMMEL_BUS_); do unset "$bus_var"; done
bus_cli="${CHIEF_BUS_CLI:-$HERE/../../../marketplace/plugins/himmel-bus/bin/bus}"
bus_secs="${BUS_EXEC_SECS:-15}"
case "$bus_secs" in
    ''|*[!0-9]*) bus_secs=15 ;;
esac

bus_bounded() {
    local tmp pid n=0 rc=0
    tmp="$(mktemp "${TMPDIR:-/tmp}/chief-bus-exec.XXXXXX" 2>/dev/null)" || tmp=/dev/null  # swallow-ok: the output only feeds the WARN text
    "$bus_cli" "$@" >"$tmp" 2>&1 &
    pid=$!
    while kill -0 "$pid" 2>/dev/null; do
        if [ "$n" -ge "$bus_secs" ]; then
            kill "$pid" 2>/dev/null
            sleep 1
            kill -0 "$pid" 2>/dev/null && kill -9 "$pid" 2>/dev/null
            rc=124
            break
        fi
        sleep 1
        n=$((n + 1))
    done
    if [ "$rc" -eq 124 ]; then
        wait "$pid" 2>/dev/null
        bus_out="timed out after ${bus_secs}s: $(cat "$tmp" 2>/dev/null)"  # swallow-ok: WARN detail only
    else
        wait "$pid" 2>/dev/null || rc=$?
        bus_out="$(cat "$tmp" 2>/dev/null)"  # swallow-ok: WARN detail only
    fi
    [ "$tmp" = /dev/null ] || rm -f "$tmp"
    return "$rc"
}

bus_args=(register "$session" --role console)
[ -n "$predecessor" ] && bus_args+=(--predecessor "$predecessor")
if bus_bounded "${bus_args[@]}" && bus_bounded bind "$session" "$$"; then
    export HIMMEL_BUS_NAME="$session"
else
    echo "chief-bus-exec: WARN bus registration failed for $session - launching unbound: $bus_out" >&2
fi
exec "$@"
