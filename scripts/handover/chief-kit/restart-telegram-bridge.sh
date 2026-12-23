#!/usr/bin/env bash
# restart-telegram-bridge.sh: chief restart of telegram-bridge.service; waits for active, prints one OK/FAIL line.
# Usage: restart-telegram-bridge.sh [-h|--help]; any other argument is exit 2 and never reaches systemctl.
# Platform guard: Linux systemd station only, bash 3.2+.
set -uo pipefail

UNIT="telegram-bridge.service"
SYSTEMCTL="${SYSTEMCTL_BIN:-systemctl}"
WAIT="${RESTART_BRIDGE_WAIT:-10}"
POLL="${RESTART_BRIDGE_POLL:-1}"

case "$#:${1:-}" in
    0:) ;;
    1:-h|1:--help) echo "usage: restart-telegram-bridge.sh [-h]  (restarts telegram-bridge.service; exit 0 active, 1 failed, 2 usage, 3 no systemctl)"; exit 0 ;;
    *) echo "FAIL restart-telegram-bridge: takes no unit or arguments (usage: restart-telegram-bridge.sh [-h])" >&2; exit 2 ;;
esac

if ! command -v "$SYSTEMCTL" >/dev/null 2>&1; then
    echo "FAIL restart-telegram-bridge: systemctl not found (station-only, Linux systemd)" >&2
    exit 3
fi

start=$(date +%s)
bounded() {
    if command -v timeout >/dev/null 2>&1; then timeout "$WAIT" "$@"; else "$@"; fi
}

if ! bounded "$SYSTEMCTL" --user restart "$UNIT"; then
    echo "FAIL $UNIT restart command failed" >&2
    exit 1
fi

state=""
while :; do
    state=$(bounded "$SYSTEMCTL" --user is-active "$UNIT" 2>/dev/null || true) # swallow-ok: is-active exits non-zero for every non-active state; the printed state is judged
    elapsed=$(( $(date +%s) - start ))
    if [ "$state" = "active" ]; then
        echo "OK $UNIT active (elapsed=${elapsed}s)"
        exit 0
    fi
    [ "$elapsed" -ge "$WAIT" ] && break
    sleep "$POLL"
done
echo "FAIL $UNIT state=${state:-unknown} (timeout ${WAIT}s)"
exit 1
