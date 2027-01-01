#!/usr/bin/env bash
# test-restart-telegram-bridge.sh: suite for restart-telegram-bridge.sh with a stubbed systemctl (SYSTEMCTL_BIN).
# Promise: the wrapper restarts only telegram-bridge.service, exits 2 on any argument without calling systemctl, and exits non-zero unless the unit is active within the cap.
# Platform guard: Linux bash 3.2+.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/../../.." && pwd)"
SCRIPT="$REPO/scripts/handover/restart-telegram-bridge.sh"
OLD_SCRIPT="$REPO/scripts/handover/chief-kit/restart-telegram-bridge.sh"
mkdir -p "$HOME/himmel_tmp"
W="$(mktemp -d "$HOME/himmel_tmp/rtb-test.XXXXXX")" || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$W"' EXIT
fails=0
check()    { if [ "$2" = "$3" ]; then echo "ok - $1"; else echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); fi; }
contains() { case "$2" in *"$3"*) echo "ok - $1" ;; *) echo "FAIL - $1: [$2] does not contain [$3]"; fails=$((fails+1)) ;; esac; }

cat > "$W/systemctl" <<'EOS'
#!/usr/bin/env bash
echo "$*" >> "$T_CALLS"
case "$2" in
    restart) sleep "${T_RESTART_SLEEP:-0}"; exit "${T_RESTART_RC:-0}" ;;
    is-active)
        # T_STATES: space-separated states, one per is-active call, the last repeats
        i=$(grep -c is-active "$T_CALLS")
        set -- $T_STATES
        [ "$i" -gt "$#" ] && i=$#
        eval "echo \${$i}"
        ;;
esac
EOS
chmod +x "$W/systemctl"

export T_CALLS="$W/calls"
export SYSTEMCTL_BIN="$W/systemctl"
export RESTART_BRIDGE_WAIT=2
export RESTART_BRIDGE_POLL=1

run() {
    local states="$1"; shift
    : > "$W/calls"
    OUT=$(T_STATES="$states" bash "$SCRIPT" "$@" 2>&1)
    RC=$?
    CALLS=$(cat "$W/calls")
}

run "activating active"
check "1 rc" "$RC" 0
contains "1 OK line" "$OUT" "OK telegram-bridge.service active (elapsed="
check "1 single line" "$(printf '%s\n' "$OUT" | wc -l | tr -d ' ')" 1
contains "1 restart called" "$CALLS" "--user restart telegram-bridge.service"
contains "1 polled" "$CALLS" "--user is-active telegram-bridge.service"

run "active" ssh
check "2 rc [ssh]" "$RC" 2
check "2 stub untouched [ssh]" "$CALLS" ""
run "active" telegram-bridge --root
check "2 rc [unit --root]" "$RC" 2
check "2 stub untouched [unit --root]" "$CALLS" ""
run "active" telegram-bridge.service extra
check "2 rc [unit extra]" "$RC" 2
check "2 stub untouched [unit extra]" "$CALLS" ""
run "active" --user
check "2 rc [--user]" "$RC" 2
check "2 stub untouched [--user]" "$CALLS" ""
run "active" ""
check "2 rc [empty]" "$RC" 2
check "2 stub untouched [empty]" "$CALLS" ""

for st in activating failed inactive; do
    run "$st"
    check "3 rc [$st]" "$RC" 1
    contains "3 line [$st]" "$OUT" "FAIL telegram-bridge.service state=$st (timeout 2s)"
done

: > "$W/calls"
OUT=$(T_STATES=active T_RESTART_RC=1 bash "$SCRIPT" 2>&1); RC=$?
check "4 rc" "$RC" 1
contains "4 line" "$OUT" "restart command failed"
check "4 no is-active" "$(grep -c is-active "$W/calls")" 0

: > "$W/calls"
OUT=$(T_STATES=active T_RESTART_SLEEP=5 RESTART_BRIDGE_WAIT=1 bash "$SCRIPT" 2>&1); RC=$?
check "4b hung restart rc" "$RC" 1
contains "4b hung restart line" "$OUT" "restart command failed"
check "4b hung restart never polled" "$(grep -c is-active "$W/calls")" 0

OUT=$(SYSTEMCTL_BIN="$W/no-such-systemctl" bash "$SCRIPT" 2>&1); RC=$?
check "5 rc" "$RC" 3
contains "5 message" "$OUT" "systemctl not found"

run "active" --help
check "6 rc" "$RC" 0
check "6 stub untouched" "$CALLS" ""

: > "$W/calls"
OUT=$(T_STATES="activating active" bash "$OLD_SCRIPT" 2>&1); RC=$?
check "7 old chief-kit path rc" "$RC" 0
contains "7 old chief-kit path OK line" "$OUT" "OK telegram-bridge.service active (elapsed="
mkdir -p "$W/fwd/chief-kit"
cp "$OLD_SCRIPT" "$W/fwd/chief-kit/restart-telegram-bridge.sh"
cat > "$W/fwd/restart-telegram-bridge.sh" <<'EOS'
#!/usr/bin/env bash
printf 'SENTINEL:%s\n' "$*"
exit 42
EOS
chmod +x "$W/fwd/restart-telegram-bridge.sh"
ln -s "$W/fwd/chief-kit" "$W/fwd-link"
FWD_OUT=$(bash "$W/fwd/chief-kit/restart-telegram-bridge.sh" --help 2>&1); FWD_RC=$?
check "7b old chief-kit path delegates to ../restart-telegram-bridge.sh" "42|SENTINEL:--help" "$FWD_RC|$FWD_OUT"
SYM_OUT=$(bash "$W/fwd-link/restart-telegram-bridge.sh" -h 2>&1); SYM_RC=$?
check "7c old chief-kit path delegates safely through a symlinked directory" "42|SENTINEL:-h" "$SYM_RC|$SYM_OUT"

if [ "$fails" -eq 0 ]; then echo "PASS"; exit 0; fi
echo "FAILED: $fails"; exit 1
