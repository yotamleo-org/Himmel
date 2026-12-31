#!/usr/bin/env bash
# Platform guard (linux-only): vm-lease.sh reads /proc and the process table.
set -uo pipefail
if [ "$(uname -s)" = Darwin ]; then
    echo "SKIP: test-vm-lease.sh: vm-lease.sh is Linux-only (VirtualBox station, /proc, GNU date and find) and exits 5 on macOS"
    exit 0
fi

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
W=$(mktemp -d "${TMPDIR:-$HOME}/test-vm-lease.XXXXXX") || exit 1
PIDS=()
cleanup() {
    local p
    for p in "${PIDS[@]}"; do pkill -P "$p" 2>/dev/null; kill "$p" 2>/dev/null; done
    chmod -R u+rwx "$W" 2>/dev/null
    rm -rf "$W"
}
trap cleanup EXIT

FAILED=0 PASSED=0
pass() { echo "PASS $1"; PASSED=$((PASSED + 1)); }
fail_case() { echo "FAIL $1"; FAILED=$((FAILED + 1)); }
check() {
    if [ "$2" = "$3" ]; then pass "$1"; else fail_case "$1 (want '$2' got '$3')"; fi
}

T="$W/repo"
mkdir -p "$T/scripts/vm" "$T/scripts/lib/flock-fallback" "$W/bin" "$W/bin-realss"
for f in scripts/vm/vm-lease.sh scripts/vm/vm-lock.sh scripts/lib/prim.sh scripts/lib/proc-tree.sh scripts/lib/session-name.sh scripts/lib/vm-mode.sh scripts/lib/vm-ssh-opts.sh scripts/lib/vms.json scripts/lib/flock.sh scripts/lib/flock-fallback/flock; do
    [ -f "$REPO_ROOT/$f" ] && cp "$REPO_ROOT/$f" "$T/$f"
done
LEASE="$T/scripts/vm/vm-lease.sh"
REAL_PS=$(command -v ps)
ST="$W/st"
H="$W/home"
L="$W/lock"
HOST=$(hostname)

cat >"$W/bin/VBoxManage" <<EOF
#!/usr/bin/env bash
st="$ST"
printf '%s\n' "\$1" >>"\$st/vbox.log"
case "\$1" in
    list)
        [ -e "\$st/list.fail" ] && exit 1
        while IFS= read -r vm; do [ -n "\$vm" ] && printf '"%s" {00000000-0000-0000-0000-000000000000}\n' "\$vm"; done <"\$st/running"
        exit 0 ;;
    showvminfo)
        vm="\$2"
        [ -e "\$st/sleep.\$vm" ] && sleep "\$(cat "\$st/sleep.\$vm")" >/dev/null 2>&1
        [ -e "\$st/sleep.all" ] && sleep "\$(cat "\$st/sleep.all")" >/dev/null 2>&1
        printf 'name="%s"\nVMState="running"\nLogFldr="%s"\n' "\$vm" "\$st/vb/\$vm/Logs"
        [ -e "\$st/fwd.\$vm" ] && cat "\$st/fwd.\$vm"
        exit 0 ;;
esac
exit 1
EOF
cat >"$W/bin/systemctl" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >>"$ST/systemctl.args"
cat "$ST/systemctl.out" 2>/dev/null || echo inactive
exit 0
EOF
cat >"$W/bin/ps" <<EOF
#!/usr/bin/env bash
[ -e "$ST/ps.fail" ] && exit 1
pid="" prev="" lst=0
for a in "\$@"; do [ "\$prev" = -p ] && pid="\$a"; case "\$a" in lstart=) lst=1 ;; esac; prev="\$a"; done
if [ "\$lst" = 1 ] && [ -n "\$pid" ] && [ -f "$ST/lstart.\$pid" ]; then
    cmd=\$("$REAL_PS" -ww -p "\$pid" -o command=) || exit 1
    printf '%s %s\n' "\$(cat "$ST/lstart.\$pid")" "\$cmd"
    exit 0
fi
exec "$REAL_PS" "\$@"
EOF
cat >"$W/bin/ss" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >>"$ST/ss.args"
[ -e "$ST/ss.fail" ] && exit 1
if [ -e "$ST/ss.port" ]; then
    case " \$* " in *":\$(cat "$ST/ss.port") "*) cat "$ST/ss.out" ;; esac
fi
exit 0
EOF
chmod +x "$W/bin/"*
for f in VBoxManage systemctl ps; do cp "$W/bin/$f" "$W/bin-realss/$f"; done

new_case() {
    chmod -R u+rwx "$H" "$L" "$ST" "$T/scripts/lib/vms.json" 2>/dev/null
    rm -rf "$H" "$L" "$ST"
    mkdir -p "$H" "$L" "$ST/vb"
    : >"$ST/running"
    : >"$ST/vbox.log"
}

lstart_of() { LC_ALL=C TZ=UTC date -u -d "@$1" '+%a %b %e %H:%M:%S %Y'; }

vm_up() {
    local vm="$1" age="$2"
    sleep 3000 >/dev/null 2>&1 &
    VM_PID=$!; PIDS+=("$VM_PID")
    lstart_of $(($(date +%s) - age * 60)) >"$ST/lstart.$VM_PID"
    mkdir -p "$ST/vb/$vm/Logs"
    printf '00:00:00.000100 Log opened 2026-12-02T00:00:00.000000000Z\n00:00:00.016987 Process ID: %s\n' "$VM_PID" >"$ST/vb/$vm/Logs/VBox.log"
    grep -qx "$vm" "$ST/running" || printf '%s\n' "$vm" >>"$ST/running"
}

holder_proc() {
    if [ -n "${1:-}" ]; then
        bash -c 'sleep 3000; :' -n "$1" >/dev/null 2>&1 &
    else
        sleep 3000 >/dev/null 2>&1 &
    fi
    HOLDER_PID=$!; PIDS+=("$HOLDER_PID")
    sleep 0.2
}

lease() {
    env -i PATH="$W/bin:$PATH" HOME="$H" HIMMEL_VM_LOCK_DIR="$L" TMPDIR="$W" ${CP:+CLAUDE_PID="$CP"} ${VBP:+VBOXMANAGE_PATH="$VBP"} \
        bash "$LEASE" "$@"
}
lease_realss() {
    env -i PATH="$W/bin-realss:$PATH" HOME="$H" HIMMEL_VM_LOCK_DIR="$L" TMPDIR="$W" bash "$LEASE" "$@"
}
take_as() {
    CP="$1" lease take "$2" >/dev/null 2>&1
}
set_key() {
    sed -i "s/^$2=.*/$2=$3/" "$1"  # gnu-ok: Linux-only suite, as vm-lease.sh reads /proc
}
listdir() { find "$1" -mindepth 1 -maxdepth 1 -printf '%f ' 2>/dev/null; }  # gnu-ok: Linux-only suite, as vm-lease.sh reads /proc
cache_line() { sed -n "${1}p" "$H/.himmel/vm/leases/.tick.last" 2>/dev/null; }
LD="$H/.himmel/vm/leases"
now() { date +%s; }
GUI=himmel-gui-1

new_case; vm_up "$GUI" 90
check "T1 status: orphan nolease 90m" "$GUI orphan nolease 90m" "$(lease status 2>&1)"
lease tick >/dev/null 2>&1
check "T1 tick: vmorphan names it" "vmorphan=$GUI:nolease:90m" "$(cache_line 3)"

new_case; vm_up "$GUI" 90; holder_proc; take_as "$HOLDER_PID" "$GUI"
set_key "$LD/$GUI/h-$HOLDER_PID" renewed $(($(now) - 1200))
kill "$HOLDER_PID"; wait "$HOLDER_PID" 2>/dev/null
check "T2 a dead holder: orphan dead 20m" "$GUI orphan dead 20m" "$(lease status 2>&1)"

new_case; vm_up "$GUI" 90; holder_proc N3-worker; take_as "$HOLDER_PID" "$GUI"
check "T3 status: owned lease N3-worker 90m" "$GUI owned lease N3-worker 90m" "$(lease status 2>&1)"
lease tick >/dev/null 2>&1
check "T3 tick: vms= lists it" "vms=$GUI:N3-worker:90m" "$(cache_line 2)"
check "T3 tick: no vmorphan entry" "vmorphan=" "$(cache_line 3)"

new_case; vm_up "$GUI" 90; holder_proc; take_as "$HOLDER_PID" "$GUI"
set_key "$LD/$GUI/h-$HOLDER_PID" expires $(($(now) - 900))
check "T4 an expired holder: orphan expired 15m" "$GUI orphan expired 15m" "$(lease status 2>&1)"

new_case; vm_up "$GUI" 90; holder_proc; a=$HOLDER_PID; take_as "$a" "$GUI"
holder_proc N5-second; take_as "$HOLDER_PID" "$GUI"
kill "$a"; wait "$a" 2>/dev/null
check "T5 a dead first holder never hides a live second one" "$GUI owned lease N5-second 90m" "$(lease status 2>&1)"

new_case; vm_up "$GUI" 90; holder_proc; take_as "$HOLDER_PID" "$GUI"
check "T6 an unnamed holder: owned lease pid<n>" "$GUI owned lease pid$HOLDER_PID 90m" "$(lease status 2>&1)"
new_case; vm_up "$GUI" 90; lease take "$GUI" >/dev/null 2>&1
pf=""; for f in "$LD/$GUI"/h-*; do [ -e "$f" ] && pf="${f##*/}"; done
check "T6 a take with no CLAUDE_PID writes a kind=process holder" "kind=process" "$(grep '^kind=' "$LD/$GUI/$pf" 2>/dev/null)"
case "$(lease status 2>&1)" in "$GUI owned lease "*) pass "T6 a process holder owns the VM" ;; *) fail_case "T6 process holder: $(lease status 2>&1)" ;; esac

new_case; vm_up "$GUI" 90; lease take "$GUI" --operator --ttl 60 >/dev/null 2>&1
check "T7 an operator hold: owned lease operator" "$GUI owned lease operator 90m" "$(lease status 2>&1)"
exp1=$(sed -n 's/^expires=//p' "$LD/$GUI/h-operator" 2>/dev/null)
holder_proc; take_as "$HOLDER_PID" "$GUI"
exp2=$(sed -n 's/^expires=//p' "$LD/$GUI/h-operator" 2>/dev/null)
if [ -n "$exp1" ] && [ "$exp1" = "$exp2" ]; then pass "T7 a session take leaves the operator's expires"; else fail_case "T7 operator expires '$exp1' then '$exp2'"; fi

UNIT_PREFIX=$(sed -n 's/^UNIT_PREFIX=//p' "$REPO_ROOT/scripts/handover/chief-kit/vm-runner.sh" | head -n 1)
new_case; vm_up himmel-ci-1 90; echo active >"$ST/systemctl.out"
printf 'Forwarding(0)="ssh,tcp,127.0.0.1,2501,,22"\n' >"$ST/fwd.himmel-ci-1"
check "T8 an active runner unit: owned ci" "himmel-ci-1 owned ci ci 90m" "$(lease status 2>&1)"
check "T8 the unit asked for is <UNIT_PREFIX>@1.service" "--user is-active $UNIT_PREFIX@1.service" "$(head -n 1 "$ST/systemctl.args" 2>/dev/null)"
echo inactive >"$ST/systemctl.out"
check "T8 an inactive unit: orphan nolease" "himmel-ci-1 orphan nolease 90m" "$(lease status 2>&1)"

new_case; vm_up himmel-ci-1 90; echo 'Failed to connect to bus: No medium found' >"$ST/systemctl.out"
check "T9 a bus error: unknown" "himmel-ci-1 unknown ci-unit" "$(lease status 2>&1)"

new_case; vm_up "$GUI" 90; holder_proc
mkdir -p "$L/himmel-vm-lock-$GUI"
printf 'pid=%s\nhost=%s\nstarted=%s\n' "$HOLDER_PID" "$HOST" "$(now)" >"$L/himmel-vm-lock-$GUI/owner"
check "T10 a live vm-lock holder: owned vmlock" "$GUI owned vmlock vmlock 90m" "$(lease status 2>&1)"
chmod 000 "$L/himmel-vm-lock-$GUI/owner"
check "T10 an unreadable vm-lock owner: unknown" "$GUI unknown vmlock" "$(lease status 2>&1)"

new_case; vm_up "$GUI" 90; holder_proc; take_as "$HOLDER_PID" "$GUI"
printf 'kind=session\npid=abc\n' >"$LD/$GUI/h-1"
kill "$HOLDER_PID"; wait "$HOLDER_PID" 2>/dev/null
check "T11 a malformed holder file: unknown" "$GUI unknown holder" "$(lease status 2>&1)"
new_case; vm_up "$GUI" 90; holder_proc; take_as "$HOLDER_PID" "$GUI"; : >"$ST/ps.fail"
check "T11 a failed identity read: unknown" "$GUI unknown identity" "$(lease status 2>&1)"
new_case; vm_up "$GUI" 90; chmod 000 "$ST/vb/$GUI/Logs/VBox.log"
check "T11 an unreadable VBox.log: unknown" "$GUI unknown vboxlog" "$(lease status 2>&1)"
new_case; vm_up "$GUI" 90; printf '00:00:00.000100 Log opened\n' >"$ST/vb/$GUI/Logs/VBox.log"
check "T11 a VBox.log with no Process ID line: unknown" "$GUI unknown no-process-id" "$(lease status 2>&1)"

new_case; vm_up "$GUI" 90; chmod 000 "$T/scripts/lib/vms.json"
lease status >/dev/null 2>&1; check "T12 vms.json unreadable: status exits 4" 4 "$?"
lease tick >/dev/null 2>&1; check "T12 vms.json unreadable: tick exits 4" 4 "$?"
check "T12 vms.json unreadable: the cache reads unreadable" unreadable "$(cache_line 2)"
chmod 644 "$T/scripts/lib/vms.json"
new_case; vm_up "$GUI" 90; : >"$ST/list.fail"
lease status >/dev/null 2>&1; check "T12 list runningvms fails: status exits 4" 4 "$?"
lease tick >/dev/null 2>&1
check "T12 list runningvms fails: the cache reads unreadable" unreadable "$(cache_line 2)"

cp "$T/scripts/lib/vms.json" "$W/vms.json.orig"
awk '{ print } NR == 1 { print "  \"teststation\": { \"os\": \"windows\", \"kind\": \"station\", \"host\": \"teststation\" }," }' "$W/vms.json.orig" >"$T/scripts/lib/vms.json"
if grep -q '"teststation"' "$T/scripts/lib/vms.json"; then pass "T13 the station fixture row is registered"; else fail_case "T13 the station fixture row was not injected"; fi

new_case; vm_up personal-vm 90; vm_up himmel-peerjob-7 90; vm_up teststation 90
check "T13 personal-vm, a peer job and a station: none listed" "" "$(lease status 2>&1)"
mkdir -p "$H/.himmel"
printf '{"vm":{"registry":{"teststation":{"os":"windows","ssh_port":2240}}}}' >"$H/.himmel/config.json"
check "T13 a vm.registry row over a station keeps it a station" "out" "$(lease scope teststation 2>&1)"
rm -f "$H/.himmel/config.json"
lease take teststation >/dev/null 2>&1
if [ ! -e "$LD/teststation" ]; then pass "T13 take teststation writes nothing"; else fail_case "T13 take teststation wrote $LD/teststation"; fi

new_case; vm_up "$GUI" 90; holder_proc; old=$HOLDER_PID; take_as "$old" "$GUI"
vm_up "$GUI" 30
check "T14 a holder from an earlier boot is ignored" "$GUI orphan nolease 30m" "$(lease status 2>&1)"
holder_proc N14-new; take_as "$HOLDER_PID" "$GUI"
if [ ! -e "$LD/$GUI/h-$old" ] && [ -e "$LD/$GUI/h-$HOLDER_PID" ]; then pass "T14 the next take clears the old boot's holder"; else fail_case "T14 old holder kept: $(listdir "$LD/$GUI")"; fi
printf '00:00:00.000100 Log opened 2026-12-02T05:00:00.000000000Z\n00:00:00.016987 Process ID: %s\n' "$VM_PID" >"$ST/vb/$GUI/Logs/VBox.log"
check "T14 a rotated log in the same process keeps the holder" "$GUI owned lease N14-new 30m" "$(lease status 2>&1)"

new_case; vm_up "$GUI" 90; holder_proc; mkdir -p "$H/.himmel"; chmod 555 "$H/.himmel"
err=$(CP="$HOLDER_PID" lease take "$GUI" 2>&1 >/dev/null); rc=$?
check "T15 an unwritable lease dir: take exits 1" 1 "$rc"
if [ "$(printf '%s\n' "$err" | grep -c .)" = 1 ] && [ "${err#vm-lease: }" != "$err" ]; then pass "T15 one vm-lease: stderr line"; else fail_case "T15 stderr: $err"; fi
chmod 755 "$H/.himmel"

new_case; vm_up "$GUI" 90; holder_proc; take_as "$HOLDER_PID" "$GUI"; chmod 555 "$LD/$GUI"
holder_proc; err=$(CP="$HOLDER_PID" lease take "$GUI" 2>&1 >/dev/null); rc=$?
check "T15 a holder write that fails under the lock: take exits 1" 1 "$rc"
case "$err" in *"cannot write $LD/$GUI/h-$HOLDER_PID"*) pass "T15 a failure under the lock still prints its vm-lease: line" ;; *) fail_case "T15 stderr under the lock: '$err'" ;; esac
chmod 755 "$LD/$GUI"

new_case; vm_up "$GUI" 90; holder_proc; take_as "$HOLDER_PID" "$GUI"; printf 'pid=1\n' >"$LD/$GUI/boot"
check "T15 a boot file with no identity: unknown, never orphan" "$GUI unknown holder" "$(lease status 2>&1)"

new_case; vm_up "$GUI" 90
out=$(VBP="$W/no-such-vboxmanage" lease status 2>&1); rc=$?
check "T16 no VBoxManage: status exits 5" 5 "$rc"
case "$out" in "# skipped "*) pass "T16 prints # skipped" ;; *) fail_case "T16 output: $out" ;; esac
VBP="$W/no-such-vboxmanage" CP=$$ lease take "$GUI" >/dev/null 2>&1; check "T16 no VBoxManage: take exits 5" 5 "$?"

tree_sum() {
    (cd "$1" && find . -printf '%p %y %m %s %T@\n' | sort | sha256sum) 2>/dev/null
}
new_case; vm_up "$GUI" 90; vm_up himmel-x 90
printf 'Forwarding(0)="ssh,tcp,127.0.0.1,2299,,22"\n' >"$ST/fwd.himmel-x"
lease tick >/dev/null 2>&1
mkdir -p "$L/himmel-vm-lock-other"; printf 'pid=999999\nhost=%s\nstarted=1\n' "$HOST" >"$L/himmel-vm-lock-other/owner"
: >"$ST/vbox.log"
h1=$(tree_sum "$H"); l1=$(tree_sum "$L")
out=$(lease status 2>&1)
h2=$(tree_sum "$H"); l2=$(tree_sum "$L")
case "$out" in *"$GUI orphan nolease"*) ;; *) fail_case "T17 no orphan in status: $out" ;; esac
if [ -n "$h1" ] && [ "$h1" = "$h2" ] && [ "$l1" = "$l2" ] && [ -e "$LD/.tick.last" ] && [ -e "$LD/.tick.lock" ]; then pass "T17 status leaves HOME and the lock dir unchanged"; else fail_case "T17 a tree changed"; fi
check "T17 the stub log holds only list and showvminfo" "list showvminfo" "$(sort -u "$ST/vbox.log" | tr '\n' ' ' | sed 's/ $//')"

new_case; vm_up "$GUI" 90; mkdir -p "$LD"
flock "$LD/.tick.lock" sleep 30 &
lk=$!; PIDS+=("$lk"); sleep 0.3
: >"$ST/vbox.log"
lease tick >/dev/null 2>&1; rc=$?
check "T18 a busy tick lock: exit 0" 0 "$rc"
if [ ! -e "$LD/.tick.last" ] && [ ! -s "$ST/vbox.log" ]; then pass "T18 the second run did nothing"; else fail_case "T18 the run acted"; fi
kill "$lk" 2>/dev/null; wait "$lk" 2>/dev/null
printf '#!/bin/sh\nexit 65\n' > "$W/bin/flock"; chmod +x "$W/bin/flock"
out=$(lease tick 2>&1); rc=$?
rm -f "$W/bin/flock"
check "T18 a tick lock call that fails: exit 1" 1 "$rc"
case "$out" in *"cannot take the tick lock (lock call exit 65)"*) pass "T18 the failed lock call is reported" ;; *) fail_case "T18 failed lock call: $out" ;; esac
if [ ! -e "$LD/.tick.last" ] && [ ! -s "$ST/vbox.log" ]; then pass "T18 the failed run did nothing"; else fail_case "T18 the failed run acted"; fi

new_case; vm_up "$GUI" 90
t0=$(now); lease tick >/dev/null 2>&1; rc=$?
check "T19 tick exits 0" 0 "$rc"
st="$LD/$GUI.stamp"
fs=$(sed -n 's/^first_seen=//p' "$st" 2>/dev/null)
bt=$(sed -n 's/^boot=//p' "$st" 2>/dev/null)
if [ -n "$fs" ] && [ "$fs" -ge "$t0" ] && [ "${bt#posix:}" != "$bt" ] && grep -qx "vm=$GUI" "$st" && grep -qx 'save_failed_at=' "$st"; then pass "T19 a stamp with the boot and first_seen"; else fail_case "T19 stamp: $(cat "$st" 2>/dev/null)"; fi
c1=$(cache_line 1)
if [ "$(wc -l <"$LD/.tick.last")" = 3 ] && [ "$c1" -ge "$t0" ] 2>/dev/null && [ "$(cache_line 2)" = "vms=" ] && [ "$(cache_line 3)" = "vmorphan=$GUI:nolease:90m" ]; then pass "T19 the cache's three lines"; else fail_case "T19 cache: $(tr '\n' '|' <"$LD/.tick.last" 2>/dev/null)"; fi
if ! grep -qE '^(controlvm|startvm|savestate)' "$ST/vbox.log"; then pass "T19 no save"; else fail_case "T19 a VM verb ran"; fi

PEER_PREFIX=$(sed -n 's/^ *PREFIX = "\(.*\)"$/\1/p' "$REPO_ROOT/scripts/lib/vmsdk-job.py" | head -n 1)
PEER_GOLDEN=$(sed -n 's/^ *GOLDEN = "\(.*\)"$/\1/p' "$REPO_ROOT/scripts/lib/vmsdk-job.py" | head -n 1)
CI_CLONE=$(sed -n 's/^ *name="\(himmel-ci-\)\$i"$/\1/p' "$REPO_ROOT/scripts/handover/chief-kit/vm-runner.sh" | head -n 1)
new_case
got=""
for n in ubuntu_new himmel-gui-1 himmel-matrix-cred himmel-ar-1 himmel-ar-3 "${CI_CLONE}1" himmel-x personal-vm "${PEER_PREFIX}7" "$PEER_GOLDEN" teststation; do
    got="$got $n=$(lease scope "$n" 2>&1)"
done
check "T20 scope for every fixture name" \
    " ubuntu_new=save himmel-gui-1=save himmel-matrix-cred=save himmel-ar-1=save himmel-ar-3=show ${CI_CLONE}1=show himmel-x=show personal-vm=out ${PEER_PREFIX}7=out $PEER_GOLDEN=out teststation=out" "$got"
cp "$W/vms.json.orig" "$T/scripts/lib/vms.json"

new_case
check "T20b bvl clone in range is save" "save" "$(lease scope himmel-bvl-2 2>&1)"
check "T20c bvl clone out of range is show" "show" "$(lease scope himmel-bvl-3 2>&1)"
lease_max() {
    env -i PATH="$W/bin:$PATH" HOME="$H" HIMMEL_VM_LOCK_DIR="$L" TMPDIR="$W" "$@" 2>&1
}
d_bvl=$(lease_max HIMMEL_VM_BVL_MAX=3 bash "$LEASE" scope himmel-bvl-3)
d_ar=$(lease_max HIMMEL_VM_BVL_MAX=3 bash "$LEASE" scope himmel-ar-3)
check "T20d a raised HIMMEL_VM_BVL_MAX widens only the bvl range" "save show" "$d_bvl $d_ar"
check "T20e bvl names that are zero, padded or not a number are show" "show show show" "$(lease scope himmel-bvl-0 2>&1) $(lease scope himmel-bvl-02 2>&1) $(lease scope himmel-bvl-x 2>&1)"
check "T20f the after-report max does not widen the bvl range" "show" "$(lease_max HIMMEL_VM_AR_MAX=9 bash "$LEASE" scope himmel-bvl-3)"

new_case
mkdir -p "$H/.himmel"
got=""
for cfgbody in '{not json' '{"vm":[]}' '{"vm":{"registry":[]}}' '[]' '{"vm":{"registry":{"x":5}}}'; do
    printf '%s' "$cfgbody" >"$H/.himmel/config.json"
    got="$got $(lease scope ubuntu_new 2>/dev/null)"
done
rm -f "$H/.himmel/config.json"
check "T20g a malformed config.json keeps the shipped vms.json rows" " save save save save save" "$got"

new_case
mkdir -p "$H/.himmel"
got=""
for entry in '{"os":"ubuntu","ssh_port":2240}' '{"ssh_port":2240}' '{"os":" ","ssh_port":2240}' '{"os":"ubuntu","ssh_port":0}' \
             '{"os":"ubuntu","ssh_port":70000}' '{"os":"ubuntu","ssh_port":true}' '{"os":"ubuntu","ssh_port":"2240"}'; do
    printf '{"vm":{"registry":{"himmel-x":%s}}}' "$entry" >"$H/.himmel/config.json"
    got="$got $(lease scope himmel-x 2>/dev/null)"
done
rm -f "$H/.himmel/config.json"
check "T20h an invalid vm.registry entry is ignored, a valid one registers" " save show show show show show show" "$got"
printf '{"vm":{"pool":{"prefix":"lab-","max":2}}}' >"$H/.himmel/config.json"
check "T20i a clone above max of another prefix is still seen" "show" "$(lease scope lab-3 2>/dev/null)"
rm -f "$H/.himmel/config.json"

new_case; vm_up himmel-x 90
python3 -I -c '
import socket, sys, time
s = socket.socket(); s.bind(("127.0.0.1", 0)); s.listen(1)
open(sys.argv[1], "w").write(str(s.getsockname()[1]))
c, _ = s.accept(); time.sleep(120)' "$W/port" &
PIDS+=("$!")
for _ in $(seq 1 50); do [ -s "$W/port" ] && break; sleep 0.1; done
P21=$(cat "$W/port" 2>/dev/null)
python3 -I -c '
import socket, sys, time
c = socket.create_connection(("127.0.0.1", int(sys.argv[1]))); time.sleep(120)' "$P21" &
PIDS+=("$!"); sleep 0.5
printf 'Forwarding(0)="ssh,tcp,127.0.0.1,%s,,22"\n' "$P21" >"$ST/fwd.himmel-x"
check "T21 an established connection alone: orphan ssh-only" "himmel-x orphan ssh-only 90m" "$(lease_realss status 2>&1)"
lease_realss tick >/dev/null 2>&1
check "T21 vmorphan names it" "vmorphan=himmel-x:ssh-only:90m" "$(cache_line 3)"

new_case; vm_up "$GUI" 90; : >"$ST/ss.fail"
check "T22 a failed ss read: unknown" "$GUI unknown ss" "$(lease status 2>&1)"

new_case
VBP="$W/no-such-vboxmanage" lease tick >/dev/null 2>&1; rc=$?
check "T23 tick with no VBoxManage exits 5" 5 "$rc"
check "T23 the cache reads skipped" skipped "$(cache_line 2)"

new_case; vm_up "$GUI" 90; holder_proc N24; take_as "$HOLDER_PID" "$GUI"
check "T24 boot holds the VM process's pid" "pid=$VM_PID" "$(sed -n 1p "$LD/$GUI/boot" 2>/dev/null)"
case "$(sed -n 2p "$LD/$GUI/boot" 2>/dev/null)" in "identity=posix:$(cat "$ST/lstart.$VM_PID") sleep 3000") pass "T24 boot holds the VM process's identity" ;; *) fail_case "T24 boot: $(cat "$LD/$GUI/boot" 2>/dev/null)" ;; esac
check "T24 the holder file holds the pinned keys" "kind pid identity name taken renewed expires" "$(cut -d= -f1 "$LD/$GUI/h-$HOLDER_PID" 2>/dev/null | tr '\n' ' ' | sed 's/ $//')"
check "T24 the holder is a named session" "kind=session pid=$HOLDER_PID name=N24" "$(grep -E '^(kind|pid|name)=' "$LD/$GUI/h-$HOLDER_PID" 2>/dev/null | tr '\n' ' ' | sed 's/ $//')"

new_case; vm_up "$GUI" 90; holder_proc; a=$HOLDER_PID; take_as "$a" "$GUI"; holder_proc; b=$HOLDER_PID; take_as "$b" "$GUI"
CP="$a" lease drop "$GUI" >/dev/null 2>&1; rc=$?
check "T25 drop exits 0" 0 "$rc"
if [ ! -e "$LD/$GUI/h-$a" ] && [ -e "$LD/$GUI/h-$b" ]; then pass "T25 only the caller's file is gone"; else fail_case "T25 holders: $(listdir "$LD/$GUI")"; fi

new_case; vm_up "$GUI" 90; holder_proc; a=$HOLDER_PID; take_as "$a" "$GUI"
vm_up "$GUI" 10; holder_proc; take_as "$HOLDER_PID" "$GUI"
if [ ! -e "$LD/$GUI/h-$a" ] && [ "$(sed -n 1p "$LD/$GUI/boot" 2>/dev/null)" = "pid=$VM_PID" ] && [ -e "$LD/$GUI/.lock" ]; then pass "T26 the old holders and boot are replaced, .lock stays"; else fail_case "T26 dir: $(listdir "$LD/$GUI")"; fi

new_case
for i in 1 2 3 4 5 6 7; do vm_up "himmel-t27-$i" 90; printf 'Forwarding(0)="ssh,tcp,127.0.0.1,%s,,22"\n' "$((2400 + i))" >"$ST/fwd.himmel-t27-$i"; done
echo 9 >"$ST/sleep.all"
s0=$SECONDS; lease status >/dev/null 2>&1; rc=$?; took=$((SECONDS - s0))
check "T27 reads past 60 s: status exits 4" 4 "$rc"
if [ "$took" -le 70 ]; then pass "T27 within 70 s (${took}s)"; else fail_case "T27 took ${took}s"; fi

new_case; vm_up "$GUI" 90; echo 12 >"$ST/sleep.$GUI"
out=$(lease status 2>&1); rc=$?
check "T27b a slow read: unknown" "$GUI unknown showvminfo" "$out"
check "T27b a slow read: exit 0" 0 "$rc"

new_case; vm_up himmel-x 90
printf 'Forwarding(0)="ssh,tcp,127.0.0.1,2401,,22"\nForwarding(1)="web,tcp,127.0.0.1,2402,,80"\n' >"$ST/fwd.himmel-x"
echo 2402 >"$ST/ss.port"; echo 'ESTAB 0 0 127.0.0.1:2402 127.0.0.1:50000' >"$ST/ss.out"
check "T28 a connection only on the port-80 forward: not ssh-only" "himmel-x orphan nolease 90m" "$(lease status 2>&1)"
echo 2401 >"$ST/ss.port"; echo 'ESTAB 0 0 127.0.0.1:2401 127.0.0.1:50000' >"$ST/ss.out"
check "T28 control: the same connection on the guest-22 forward is ssh-only" "himmel-x orphan ssh-only 90m" "$(lease status 2>&1)"

new_case; vm_up himmel-x 90
printf 'Forwarding(0)="web,tcp,127.0.0.1,2402,,80"\nForwarding(1)="ssh,tcp,0.0.0.0,2403,,22"\n' >"$ST/fwd.himmel-x"
check "T29 a forward that cannot be found: unknown" "himmel-x unknown no-forward" "$(lease status 2>&1)"
printf 'Forwarding(0)="ssh,tcp,,2404,,22"\n' >"$ST/fwd.himmel-x"
echo 2404 >"$ST/ss.port"; echo 'ESTAB 0 0 127.0.0.1:2404 127.0.0.1:50000' >"$ST/ss.out"
check "T29 an empty host IP forward is the SSH forward" "himmel-x orphan ssh-only 90m" "$(lease status 2>&1)"

new_case; vm_up "$GUI" 3
check "T30 a fresh VM: owned booting" "$GUI owned booting booting 3m" "$(lease status 2>&1)"
lease tick >/dev/null 2>&1
check "T30 tick: vms= shows it booting, no orphan" "vms=$GUI:booting:3m|vmorphan=" "$(cache_line 2)|$(cache_line 3)"

new_case; vm_up himmel-x 90
printf 'Forwarding(0)="web,tcp,127.0.0.1,2402,,80"\nForwarding(1)="ssh,tcp,127.0.0.1,2405,,22"\n' >"$ST/fwd.himmel-x"
check "port: an unregistered VM reads its guest-22 forward" 2405 "$(lease port himmel-x 2>&1)"
check "port: a registered VM reads its ssh_port" 2230 "$(lease port "$GUI" 2>&1)"

echo "--- $PASSED passed, $FAILED failed"
[ "$FAILED" -eq 0 ]
