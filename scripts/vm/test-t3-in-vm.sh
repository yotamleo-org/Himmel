#!/usr/bin/env bash
# test-t3-in-vm.sh - hermetic coverage for scripts/vm/t3-in-vm.sh: the exec seam runs the real guest program locally under a scratch HOME against a fake t3 (no VM, network or ssh). Usage: bash scripts/vm/test-t3-in-vm.sh
# Promise: a T3-in-VM run that uses a non-isolated userdata dir, drops the worker markers, or leaves a guest T3 process or scratch dir behind fails.
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SCRIPT="$REPO_ROOT/scripts/vm/t3-in-vm.sh"
WORK=$(mktemp -d "${TMPDIR:?}/test-t3-in-vm.XXXXXX") || exit 1
trap 'pkill -f -- "--base-dir $WORK" 2>/dev/null; rm -rf "$WORK"' EXIT
mkdir -p "$WORK/ghome" "$WORK/bin"

cat >"$WORK/exec-stub" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$STUB_LOG_DIR/exec.log"
[ "$2" = --timeout ] && [ "$4" = -- ] && [ "$5" = bash ] && [ "$6" = -c ] || exit 64
HOME="$STUB_HOME" exec bash -c "$7"
STUB
cat >"$WORK/lease-stub" <<'STUB'
#!/usr/bin/env bash
printf '%s %s\n' "$1" "$2" >>"$STUB_LOG_DIR/lease.log"
[ "$1" != take ] || exit "${LEASE_TAKE_RC:-0}"
STUB
cat >"$WORK/bin/t3" <<'STUB'
#!/usr/bin/env bash
case "${1:-}" in
    --version) echo "0.0.0-fake"; exit "${FAKE_T3_VERSION_RC:-0}" ;;
    serve)
        [ -z "${FAKE_T3_NOLISTEN:-}" ] || { echo "boom"; exit 1; }
        printf 'export HIMMEL_CONSOLE_LEG=%q HIMMEL_WORKER=%q\n' "${HIMMEL_CONSOLE_LEG:-}" "${HIMMEL_WORKER:-}" >"$3/stub-server.env"
        echo "Listening on 127.0.0.1:$5"
        while :; do sleep 1; done
        ;;
    project) echo "Added project stub" ;;
    thread)
        # thread start PROJECT PROMPT ... --base-dir DIR: the "thread" gets the server's env, minus what the instance blanks, and runs the prompted command.
        [ -z "${FAKE_T3_THREAD_RC:-}" ] || { echo "thread boom"; exit "$FAKE_T3_THREAD_RC"; }
        [ -z "${FAKE_T3_NO_TOOL:-}" ] || exit 0
        tool="${4##*: bash }"
        . "${@: -1}/stub-server.env"
        [ -z "${FAKE_T3_BLANK:-}" ] || export "$FAKE_T3_BLANK="
        bash "$tool" >/dev/null
        ;;
esac
STUB
cat >"$WORK/registry.json" <<'JSON'
{ "vm-a": { "os": "ubuntu", "ssh_port": 2299 }, "ubuntu_new": { "os": "ubuntu", "ssh_port": 2222 } }
JSON
chmod +x "$WORK/exec-stub" "$WORK/lease-stub" "$WORK/bin/t3"
: >"$WORK/exec.log"
: >"$WORK/lease.log"

FAILED=0
CASES=0
check() {
    local label="$1"; shift
    CASES=$((CASES + 1))
    if "$@"; then echo "PASS $label"; else echo "FAIL $label"; FAILED=$((FAILED + 1)); fi
}
run() {
    STUB_LOG_DIR="$WORK" STUB_HOME="$WORK/ghome" HOME="$WORK/ghome" \
        HIMMEL_T3_VM_EXEC="$WORK/exec-stub" HIMMEL_T3_VM_LEASE="$WORK/lease-stub" \
        HIMMEL_T3_VM_REGISTRY="$WORK/registry.json" bash "$SCRIPT" "$@" >"$WORK/out" 2>"$WORK/err"
}
reset_logs() { : >"$WORK/exec.log"; : >"$WORK/lease.log"; }
# shellcheck disable=SC2329
rc_is() { [ "$rc" -eq "$1" ]; }
# shellcheck disable=SC2329
out_has() { grep -q -- "$1" "$WORK/out"; }
# shellcheck disable=SC2329
err_has() { grep -q -- "$1" "$WORK/err"; }
# shellcheck disable=SC2329
lease_is() { [ "$(tr '\n' ',' <"$WORK/lease.log")" = "$1" ]; }
# shellcheck disable=SC2329
no_exec() { [ ! -s "$WORK/exec.log" ]; }
# shellcheck disable=SC2329
gone() { [ ! -e "$1" ]; }
# shellcheck disable=SC2329
no_t3() { ! pgrep -f -- "--base-dir $WORK" >/dev/null; }
# shellcheck disable=SC2329
host_t3_untouched() { [ ! -e "$WORK/ghome/.t3" ]; }
# shellcheck disable=SC2329
no_minted_dir() { local d; for d in "$WORK"/ghome/t3vm-*; do [ ! -e "$d" ] || return 1; done; }
# shellcheck disable=SC2329
vmsdk_args_are() { [ "$(tr '\n' ' ' <"$WORK/vmsdk.log")" = "$1 " ]; }

[ -f "$SCRIPT" ] || { echo "FAIL $SCRIPT not found"; exit 1; }
export PATH="$WORK/bin:$PATH"
UD="$WORK/guest/t3vm-one"
mkdir -p "$WORK/guest"

reset_logs
run provision --vm vm-a --userdata-dir "$UD"; rc=$?
check "provision exits 0" rc_is 0
check "provision reports the isolated dir and the version" out_has "PROVISION-OK userdata=$UD version=0.0.0-fake"
check "provision takes the lease and keeps it" lease_is "take vm-a,"
check "provision creates the isolated dir" test -d "$UD"
check "the exec seam gets vm, timeout and bash -c" grep -q '^vm-a --timeout 300 -- bash -c ' "$WORK/exec.log"

reset_logs
run probe --vm vm-a --userdata-dir "$UD" --port 3799; rc=$?
check "probe exits 0" rc_is 0
check "probe sees t3 start" out_has "PROBE-START ok version=0.0.0-fake"
check "probe sees the worker markers" out_has "PROBE-MARKERS ok"
check "probe sees a clean stop" out_has "PROBE-STOP ok"
check "probe removes the scratch dir" gone "$UD"
check "probe leaves no guest t3 process" no_t3
check "probe does not touch the lease" lease_is ""

mkdir -p "$UD"
run teardown --vm vm-a --userdata-dir "$UD"; rc=$?
check "teardown exits 0" rc_is 0
check "teardown removes the scratch dir" gone "$UD"
check "teardown drops the lease" lease_is "drop vm-a,"

reset_logs
run run --vm vm-a; rc=$?
check "run happy path exits 0" rc_is 0
check "run reports markers" out_has "PROBE-MARKERS ok"
check "run takes then drops the lease" lease_is "take vm-a,drop vm-a,"
check "run leaves no minted scratch dir" no_minted_dir
check "run leaves no guest t3 process" no_t3
check "run never touches the host t3 home" host_t3_untouched

reset_logs
run run --vm vm-a --userdata-dir "$UD" --worker-cmd 'echo HIMMEL_CONSOLE_LEG= HIMMEL_WORKER=1'; rc=$?
check "a lost HIMMEL_CONSOLE_LEG marker exits 1" rc_is 1
check "the lost leg marker is named" out_has "worker lost HIMMEL_CONSOLE_LEG=1"
check "failure still removes the scratch dir" gone "$UD"
check "failure still drops the lease" lease_is "take vm-a,drop vm-a,"
check "failure leaves no guest t3 process" no_t3

reset_logs
run run --vm vm-a --userdata-dir "$UD" --worker-cmd 'echo HIMMEL_CONSOLE_LEG=1 HIMMEL_WORKER='; rc=$?
check "a lost HIMMEL_WORKER marker exits 1" rc_is 1
check "the lost worker marker is named" out_has "worker lost HIMMEL_WORKER=1"
check "worker-marker failure still tears down" gone "$UD"

reset_logs
run run --vm vm-a --userdata-dir "$UD" --worker-cmd 'echo HIMMEL_CONSOLE_LEG=1 HIMMEL_WORKER=10'; rc=$?
check "HIMMEL_WORKER=10 is not HIMMEL_WORKER=1" rc_is 1
check "the prefix-match failure still tears down" gone "$UD"

reset_logs
run run --vm vm-a --userdata-dir "$UD" --worker-cmd 'echo HIMMEL_CONSOLE_LEG=1 HIMMEL_WORKER=1; exit 7'; rc=$?
check "a worker command that exits nonzero exits 1" rc_is 1
check "the worker exit status is named" out_has "worker command exited 7"

for m in HIMMEL_WORKER HIMMEL_CONSOLE_LEG; do
    reset_logs
    FAKE_T3_BLANK="$m" run run --vm vm-a --userdata-dir "$UD"; rc=$?
    check "default worker: an instance that blanks $m exits 1" rc_is 1
    check "default worker: the lost $m is named" out_has "worker lost $m=1"
    check "default worker: blanked $m still tears down" gone "$UD"
done

reset_logs
run run --vm vm-a --userdata-dir "$UD"; rc=$?
check "a passing run prints what the thread saw" out_has "PROBE-SAW HIMMEL_CONSOLE_LEG=1 HIMMEL_WORKER=1"

mkdir -p "$UD.probe" && : >"$UD.probe/theirs"
run run --vm vm-a --userdata-dir "$UD"; rc=$?
check "a run beside a same-named sibling passes" rc_is 0
check "a run leaves a sibling of the userdata dir alone" test -f "$UD.probe/theirs"
rm -f "$UD.probe/theirs" && rmdir "$UD.probe"

reset_logs
mkdir -p "$UD/probe" && echo 'HIMMEL_CONSOLE_LEG=1 HIMMEL_WORKER=1' >"$UD/probe/markers.txt"
FAKE_T3_NO_TOOL=1 run run --vm vm-a --userdata-dir "$UD"; rc=$?
check "a stale marker file cannot pass the run" rc_is 1

reset_logs
mkdir -p "$WORK/linked/probe" && : >"$WORK/linked/probe/theirs" && ln -s "$WORK/linked" "$UD"
run run --vm vm-a --userdata-dir "$UD"; rc=$?
check "a symlinked userdata dir keeps the target's own probe dir" test -f "$WORK/linked/probe/theirs"
rm -rf "$WORK/linked" "$UD"

reset_logs
FAKE_T3_THREAD_RC=5 run run --vm vm-a --userdata-dir "$UD"; rc=$?
check "a failed thread start exits 1" rc_is 1
check "the thread start failure is reported" out_has "thread start failed"

reset_logs
FAKE_T3_NO_TOOL=1 run run --vm vm-a --userdata-dir "$UD"; rc=$?
check "a thread that never runs the marker command exits 1" rc_is 1
check "the missing marker file is reported" out_has "never ran the marker command"

reset_logs
# shellcheck disable=SC2016
HIMMEL_WORKER=1 HIMMEL_CONSOLE_LEG=1 run run --vm vm-a --userdata-dir "$UD" --port 3797 \
    --worker-cmd 'echo "HIMMEL_CONSOLE_LEG=1 HIMMEL_WORKER=1 PARENT=[${HIMMEL_CONSOLE_LEG:-}${HIMMEL_WORKER:-}] ud=$T3_VM_USERDATA_DIR port=$T3_VM_PORT t3=$T3_VM_T3_BIN SECRET=hunter2" >"$HOME/seen"; cat "$HOME/seen"'; rc=$?
check "a custom worker passes" rc_is 0
check "the worker starts with the markers unset" grep -q 'PARENT=\[\]' "$WORK/ghome/seen"
check "the worker gets the userdata dir, port and t3 bin" grep -q "ud=$UD port=3797 t3=t3 " "$WORK/ghome/seen"
# shellcheck disable=SC2016
check "a passing run prints only the marker values" bash -c '! grep -q hunter2 "$1"' _ "$WORK/out"

reset_logs
run provision --vm vm-a --userdata-dir "$WORK/guest/t3vm-up/data"; rc=$?
check "a userdata dir inside a t3vm-* parent is refused with exit 2" rc_is 2

reset_logs
FAKE_T3_NOLISTEN=1 run run --vm vm-a --userdata-dir "$UD"; rc=$?
check "a t3 that never listens exits 1" rc_is 1
check "the listen failure is reported" out_has "t3 serve did not listen"
check "a listen failure still tears down and drops the lease" lease_is "take vm-a,drop vm-a,"
check "a listen failure removes the scratch dir" gone "$UD"

reset_logs
FAKE_T3_VERSION_RC=1 run run --vm vm-a --userdata-dir "$UD"; rc=$?
check "a missing t3 exits 4 from provision" rc_is 4
check "a provision failure drops the lease" lease_is "take vm-a,drop vm-a,"
check "a provision failure removes the scratch dir" gone "$UD"

reset_logs
LEASE_TAKE_RC=1 run run --vm vm-a --userdata-dir "$UD"; rc=$?
check "an unavailable lease exits 3" rc_is 3
check "an unavailable lease never reaches the guest" no_exec

for bad in "$WORK/ghome/.t3/t3vm-x" "$WORK/ghome/.t3" "$WORK/ghome/" "$WORK/ghome/.t3/userdata/t3vm-x" "$WORK/other/.t3/t3vm-x"; do
    reset_logs
    run provision --vm vm-a --userdata-dir "$bad"; rc=$?
    check "refuses $bad with exit 2" rc_is 2
    check "refusal of $bad never reaches the guest or the lease" no_exec
done
reset_logs
T3CODE_HOME="$WORK/t3home" run provision --vm vm-a --userdata-dir "$WORK/t3home/t3vm-x"; rc=$?
check "refuses a path under T3CODE_HOME with exit 2" rc_is 2
check "the host refusal names the state path" err_has "refusing host T3 state path"
check "no host t3 home appears" host_t3_untouched

expect_usage() {
    local label="$1"; shift
    reset_logs
    run "$@"; rc=$?
    check "$label exits 2" rc_is 2
    check "$label never reaches the guest" no_exec
    check "$label takes no lease" lease_is ""
}
expect_usage "no arguments"
expect_usage "an unknown subcommand" bogus --vm vm-a
expect_usage "a missing --vm" provision --userdata-dir "$UD"
expect_usage "an unregistered vm" provision --vm vm-zzz --userdata-dir "$UD"
expect_usage "the golden image" provision --vm ubuntu_new --userdata-dir "$UD"
expect_usage "a vm name with metacharacters" provision --vm 'vm-a;id' --userdata-dir "$UD"
expect_usage "an unknown flag" provision --vm vm-a --bogus 1
expect_usage "a flag without a value" provision --vm vm-a --userdata-dir
expect_usage "a non-numeric port" provision --vm vm-a --userdata-dir "$UD" --port abc
expect_usage "a relative userdata dir" provision --vm vm-a --userdata-dir t3vm-rel
expect_usage "a dotdot userdata dir" provision --vm vm-a --userdata-dir "$WORK/guest/../t3vm-up"
expect_usage "a userdata dir not named t3vm-*" provision --vm vm-a --userdata-dir "$WORK/guest/plain"
expect_usage "a userdata dir with shell metacharacters" provision --vm vm-a --userdata-dir "$WORK/guest/t3vm-\$(id)"
expect_usage "a t3 bin with metacharacters" provision --vm vm-a --userdata-dir "$UD" --t3-bin 't3;id'
expect_usage "teardown with no userdata dir" teardown --vm vm-a
expect_usage "probe with no userdata dir" probe --vm vm-a
expect_usage "an unknown platform" provision --vm vm-a --userdata-dir "$UD" --platform plan9

reset_logs
HOME="$WORK/ghome" HIMMEL_T3_VM_LEASE="$WORK/lease-stub" HIMMEL_T3_VM_REGISTRY="$WORK/registry.json" STUB_LOG_DIR="$WORK" \
    bash "$SCRIPT" provision --vm vm-a --userdata-dir "$UD" --platform macos-tart >"$WORK/out" 2>"$WORK/err"; rc=$?
check "macos-tart without an exec seam exits 2" rc_is 2

mkdir -p "$WORK/uvbin"
cat >"$WORK/uvbin/uv" <<'STUB'
#!/usr/bin/env bash
exec python3 "$2" "${@:3}"
STUB
cat >"$WORK/vmsdk-stub.py" <<'STUB'
import os, sys
with open(os.path.join(os.environ["STUB_LOG_DIR"], "vmsdk.log"), "w") as f:
    f.write("\n".join(sys.argv[1:5]) + "\n")
print("PROVISION-OK stub")
STUB
chmod +x "$WORK/uvbin/uv"
reset_logs
HOME="$WORK/ghome" PATH="$WORK/uvbin:$PATH" STUB_LOG_DIR="$WORK" HIMMEL_T3_VM_LEASE="$WORK/lease-stub" HIMMEL_T3_VM_REGISTRY="$WORK/registry.json" HIMMEL_T3_VM_VMSDK="$WORK/vmsdk-stub.py" \
    bash "$SCRIPT" provision --vm vm-a --userdata-dir "$UD" >"$WORK/out" 2>"$WORK/err"; rc=$?
check "the default exec goes through guest-exec and the vmsdk seam" rc_is 0
check "vmsdk receives vm, exec, --timeout and its value" vmsdk_args_are "vm-a exec --timeout 300"

echo "$CASES cases, $FAILED failed"
[ "$FAILED" -eq 0 ]
