#!/usr/bin/env bash
# t3-in-vm.sh - provision, probe and tear down T3 Code inside a leased test VM with an isolated guest userdata dir; the host's ~/.t3 is never read or written. Seams: HIMMEL_T3_VM_EXEC, HIMMEL_T3_VM_LEASE, HIMMEL_T3_VM_VMSDK, HIMMEL_T3_VM_REGISTRY.
# Usage: t3-in-vm.sh <provision|probe|teardown|run> --vm NAME [--platform linux|macos-tart] [--userdata-dir GUEST_DIR] [--t3-bin PATH] [--port N] [--worker-cmd CMD] [--timeout SEC]. The worker runs with both markers unset and T3_VM_USERDATA_DIR, T3_VM_PORT, T3_VM_T3_BIN set; the default one is a real claudeAgent T3 thread, so the guest claude must be signed in.
# Exit: 0 ok; 1 a probe assertion failed; 2 usage or refused target; 3 VM lease unavailable; 4 guest step failed. `run` always tears down and drops the lease, even on failure.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
EXEC="${HIMMEL_T3_VM_EXEC:-$HERE/guest-exec.sh}"
LEASE="${HIMMEL_T3_VM_LEASE:-$HERE/vm-lease.sh}"
REGISTRY="${HIMMEL_T3_VM_REGISTRY:-$HERE/../lib/vms.json}"
[ -z "${HIMMEL_T3_VM_VMSDK:-}" ] || export HIMMEL_VMSDK="$HIMMEL_T3_VM_VMSDK"

say() { printf 't3-in-vm: %s\n' "$*" >&2; }
die() { local rc="$1"; shift; say "$*"; exit "$rc"; }

CMD="${1:-}"
[ "$#" -eq 0 ] || shift
VM="" PLATFORM=linux UD="" T3BIN="t3" PORT=3791 TIMEOUT=300 WORKER=""
while [ "$#" -gt 0 ]; do
    [ "$#" -ge 2 ] || die 2 "flag $1 needs a value"
    case "$1" in
        --vm) VM="$2" ;;
        --platform) PLATFORM="$2" ;;
        --userdata-dir) UD="$2" ;;
        --t3-bin) T3BIN="$2" ;;
        --port) PORT="$2" ;;
        --worker-cmd) WORKER="$2" ;;
        --timeout) TIMEOUT="$2" ;;
        *) die 2 "unknown flag $1" ;;
    esac
    shift 2
done

case "$CMD" in provision | probe | teardown | run) ;; *) die 2 "usage: t3-in-vm.sh <provision|probe|teardown|run> --vm NAME [flags]" ;; esac
case "$PLATFORM" in linux) ;; macos-tart) [ -n "${HIMMEL_T3_VM_EXEC:-}" ] || die 2 "macos-tart needs HIMMEL_T3_VM_EXEC: slice 1 has no built-in Tart exec" ;; *) die 2 "unknown platform $PLATFORM" ;; esac
[ -n "$VM" ] || die 2 "--vm is required"
case "$VM" in *[!A-Za-z0-9_-]*) die 2 "invalid vm name '$VM'" ;; esac
[ "$VM" != ubuntu_new ] || die 2 "refusing ubuntu_new: the golden image is never a probe target"
case "$PORT" in '' | *[!0-9]*) die 2 "--port must be a number" ;; esac
case "$TIMEOUT" in '' | *[!0-9]*) die 2 "--timeout must be a number" ;; esac
case "$T3BIN" in '' | *[!A-Za-z0-9_./-]*) die 2 "--t3-bin may hold only letters, digits and _ . / -" ;; esac

registered() {
    python3 -I -c '
import json, sys
try:
    reg = json.load(open(sys.argv[1]))
except (OSError, ValueError):
    sys.exit(1)
sys.exit(0 if isinstance(reg, dict) and sys.argv[2] in reg else 1)
' "$REGISTRY" "$VM"
}
[ "$PLATFORM" = macos-tart ] || registered || die 2 "vm '$VM' is not in the registry $REGISTRY"

if [ -n "$UD" ]; then
    case "$UD" in /*) ;; *) die 2 "--userdata-dir must be an absolute guest path" ;; esac
    case "$UD" in *[!A-Za-z0-9_./-]*) die 2 "--userdata-dir may hold only letters, digits and _ . / -" ;; esac
    case "$UD/" in */../* | */./* | *//*) die 2 "--userdata-dir may hold no .. or . segment" ;; esac
    case "${UD##*/}" in t3vm-*) ;; *) die 2 "--userdata-dir must end in a t3vm-* directory so teardown only removes what it made" ;; esac
    case "$UD/" in */.t3/*) die 2 "refusing a .t3 path: --userdata-dir must be isolated, never a default T3 home" ;; esac
    for h in "${HOME:-}" "${T3CODE_HOME:-}"; do
        [ -n "$h" ] || continue
        case "$UD/" in "${h%/}/.t3/"* | "${h%/}/") die 2 "refusing host T3 state path $UD" ;; esac
    done
    t="${T3CODE_HOME:-/nonexistent-t3-home}"; case "$UD" in "${t%/}" | "${t%/}"/*) die 2 "refusing host T3 state path $UD" ;; esac
fi

UDREL=""
if [ -z "$UD" ]; then
    [ "$CMD" = run ] || die 2 "$CMD needs --userdata-dir: only run mints its own scratch dir"
    UDREL="t3vm-$(date +%s)-$$"
fi

LEASED=0
guest() {
    local script="$1"
    "$EXEC" "$VM" --timeout "$TIMEOUT" -- bash -c "$script"
}

guest_prog() {
    printf 'PHASE=%q UD=%q UDREL=%q T3=%q PORT=%q WORKER=%q\n' "$1" "$UD" "$UDREL" "$T3BIN" "$PORT" "$WORKER"
    cat <<'GUEST'
set -u
[ -n "$UD" ] || UD="$HOME/$UDREL"
case "${UD##*/}" in t3vm-*) ;; *) echo "PROBE-FAIL: unsafe userdata dir"; exit 1 ;; esac
pids() { pgrep -f -- "--base-dir $UD( |\$)" 2>/dev/null || true; }
stop_all() {
    [ ! -f "$UD/t3.pid" ] || kill "$(cat "$UD/t3.pid")" 2>/dev/null || true
    local i
    for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
        [ -z "$(pids)" ] && break
        pkill -f -- "--base-dir $UD( |\$)" 2>/dev/null || true
        sleep 0.5
    done
    [ -z "$(pids)" ] || { echo "PROBE-FAIL: T3 processes survive the stop"; return 1; }
    if [ -f "$UD/made-probe" ]; then
        rm -rf "$UD.probe"
        [ ! -e "$UD.probe" ] || { echo "PROBE-FAIL: probe project survives the stop"; return 1; }
    fi
    rm -rf "$UD"
    [ ! -e "$UD" ] || { echo "PROBE-FAIL: scratch dir survives the stop"; return 1; }
    echo "PROBE-STOP ok"
}
thread_worker() {
    local r="$T3_VM_USERDATA_DIR.probe"
    [ ! -e "$r" ] || { echo "$r already exists and is not this run's to remove"; return 1; }
    : >"$T3_VM_USERDATA_DIR/made-probe" && mkdir -p "$r/proj" && git -C "$r/proj" init -q &&
        git -C "$r/proj" -c user.name=probe -c user.email=probe@example.invalid commit -q --allow-empty -m init ||
        { echo "cannot create the probe project in $r"; return 1; }
    printf '%s\n' 'echo "HIMMEL_CONSOLE_LEG=${HIMMEL_CONSOLE_LEG:-} HIMMEL_WORKER=${HIMMEL_WORKER:-}" | tee "${0%/*}/markers.txt"' >"$r/env-tool.sh"
    "$T3_VM_T3_BIN" project add "$r/proj" --title probe --base-dir "$T3_VM_USERDATA_DIR" >"$r/project.log" 2>&1 ||
        { echo "project add failed: $(tail -n 3 "$r/project.log")"; return 1; }
    "$T3_VM_T3_BIN" thread start "$r/proj" "Use your Bash tool to run exactly this one command, then reply with its output and nothing else: bash $r/env-tool.sh" \
        --title marker-probe --provider claudeAgent --model claude-haiku-5-5 --wait --json --base-dir "$T3_VM_USERDATA_DIR" >"$r/thread.log" 2>&1 ||
        { echo "thread start failed: $(tail -n 3 "$r/thread.log")"; return 1; }
    [ -s "$r/markers.txt" ] || { echo "the thread never ran the marker command"; return 1; }
    cat "$r/markers.txt"
}
case "$PHASE" in
provision)
    mkdir -p "$UD" && chmod 700 "$UD" || { echo "PROBE-FAIL: cannot create $UD"; exit 1; }
    v="$("$T3" --version 2>&1)" && [ -n "$v" ] || { echo "PROBE-FAIL: no t3 at $T3"; exit 1; }
    echo "PROVISION-OK userdata=$UD version=$v"
    ;;
probe)
    mkdir -p "$UD" && chmod 700 "$UD" || { echo "PROBE-FAIL: cannot create $UD"; exit 1; }
    v="$("$T3" --version 2>&1)" && [ -n "$v" ] || { echo "PROBE-FAIL: no t3 version"; exit 1; }
    HIMMEL_CONSOLE_LEG=1 HIMMEL_WORKER=1 "$T3" serve --base-dir "$UD" --port "$PORT" --no-browser >"$UD/serve.log" 2>&1 </dev/null &
    echo $! >"$UD/t3.pid"
    up=""
    for i in $(seq 1 120); do
        grep -q "Listening on" "$UD/serve.log" 2>/dev/null && { up=1; break; }
        sleep 0.5
    done
    [ -n "$up" ] || { echo "PROBE-FAIL: t3 serve did not listen: $(tail -n 3 "$UD/serve.log" 2>/dev/null)"; stop_all; exit 1; }
    echo "PROBE-START ok version=$v"
    w="$(unset HIMMEL_CONSOLE_LEG HIMMEL_WORKER
        export T3_VM_USERDATA_DIR="$UD" T3_VM_PORT="$PORT" T3_VM_T3_BIN="$T3"
        if [ -n "$WORKER" ]; then bash -c "$WORKER" 2>&1; else thread_worker 2>&1; fi)"; wrc=$?
    [ "$wrc" -eq 0 ] || { echo "PROBE-FAIL: worker command exited $wrc: $w"; stop_all; exit 1; }
    echo "PROBE-SAW $(grep -oE 'HIMMEL_(CONSOLE_LEG|WORKER)=[A-Za-z0-9_]*' <<<"$w" | tr '\n' ' ')"
    case " $w " in *[[:space:]]HIMMEL_CONSOLE_LEG=1[[:space:]]*) ;; *) echo "PROBE-FAIL: worker lost HIMMEL_CONSOLE_LEG=1: $w"; stop_all; exit 1 ;; esac
    case " $w " in *[[:space:]]HIMMEL_WORKER=1[[:space:]]*) ;; *) echo "PROBE-FAIL: worker lost HIMMEL_WORKER=1: $w"; stop_all; exit 1 ;; esac
    echo "PROBE-MARKERS ok"
    stop_all || exit 1
    ;;
teardown)
    stop_all || exit 1
    ;;
esac
GUEST
}

phase() { guest "$(guest_prog "$1")"; }

lease_take() {
    bash "$LEASE" take "$VM" || return 3
    LEASED=1
}
lease_drop() {
    [ "$LEASED" -eq 1 ] || return 0
    bash "$LEASE" drop "$VM" || say "lease drop failed for $VM"
    LEASED=0
}

run_cleanup() {
    phase teardown >/dev/null 2>&1 || say "guest cleanup failed on $VM"
    lease_drop
}

case "$CMD" in
provision)
    lease_take || die 3 "no lease on $VM"
    phase provision || { rc=$?; lease_drop; die 4 "provision failed on $VM (exit $rc)"; }
    ;;
probe)
    phase probe || exit 1
    ;;
teardown)
    LEASED=1
    rc=0
    phase teardown || rc=4
    lease_drop
    exit "$rc"
    ;;
run)
    lease_take || die 3 "no lease on $VM"
    trap run_cleanup EXIT
    trap 'exit 130' INT TERM
    phase provision || die 4 "provision failed on $VM"
    phase probe || { say "probe failed on $VM"; exit 1; }
    ;;
esac
