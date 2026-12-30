#!/usr/bin/env bash
# test-vm-pool.sh — hermetic tests for vm_pool_load and the pool callers; a fixture config.json, never the live one.
# Promise: a configured vm.pool drives every pool caller, an invalid one is refused, and no config keeps today's defaults.
# Platform guard (linux-only): flock + a bash harness.
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
LIB="$REPO_ROOT/scripts/lib/vm-mode.sh"
CLONE_LIB="$REPO_ROOT/scripts/vm/lib/vm-clone.sh"
LEASE="$REPO_ROOT/scripts/vm/vm-lease.sh"
VMSDK="$REPO_ROOT/scripts/lib/vmsdk.py"
failures=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; failures=$((failures + 1)); }

T="$(. "$REPO_ROOT/scripts/lib/himmel-tmp.sh" && himmel_tmp_mkdir test-vm-pool)" || { echo "test-vm-pool: no scratch dir" >&2; exit 1; }
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home"
CFG="$T/config.json"
export HIMMEL_VM_MODE_CONFIG="$CFG"
unset HIMMEL_VM_AR_MAX HIMMEL_VM_AR_SOURCE_VM HIMMEL_VM_AR_SNAPSHOT

cfg() { printf '%s\n' "$1" > "$CFG"; }
pool() { bash -c '. "$1"; vm_pool_load; echo "$VM_POOL_SOURCE $VM_POOL_SNAPSHOT $VM_POOL_PREFIX $VM_POOL_MAX ${VM_POOL_ERROR:-0}"' _ "$LIB"; }
eq() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1: got '$2', want '$3'"; fi; }

echo "== defaults"
rm -f "$CFG"
eq "P1 no config: today's defaults" "$(pool)" "ubuntu_new suite-ready-v4 himmel-ar- 2 0"
cfg '{"vm":{"mode":"local"}}'
eq "P1b config without vm.pool: defaults" "$(pool)" "ubuntu_new suite-ready-v4 himmel-ar- 2 0"

echo "== config values"
cfg '{"vm":{"pool":{"max":3}}}'
eq "P2 vm.pool.max=3" "$(pool)" "ubuntu_new suite-ready-v4 himmel-ar- 3 0"
cfg '{"vm":{"pool":{"source":"base_vm","snapshot":"suite-ready-v5","prefix":"lab-","max":4}}}'
eq "P2b custom source, snapshot, prefix, max" "$(pool)" "base_vm suite-ready-v5 lab- 4 0"

echo "== env wins over config"
out="$(HIMMEL_VM_AR_MAX=5 HIMMEL_VM_AR_SOURCE_VM=envvm HIMMEL_VM_AR_SNAPSHOT=envsnap bash -c '. "$1"; vm_pool_load; echo "$VM_POOL_SOURCE $VM_POOL_SNAPSHOT $VM_POOL_PREFIX $VM_POOL_MAX"' _ "$LIB")"
eq "P3 env overrides source, snapshot, max; prefix stays from config" "$out" "envvm envsnap lab- 5"

echo "== a config it cannot trust fails closed"
for bad in '{"vm":{"pool":{"max":0}}}' '{"vm":{"pool":{"max":"3"}}}' '{"vm":{"pool":{"max":true}}}' \
           '{"vm":{"pool":{"prefix":"a b"}}}' '{"vm":{"pool":{"snapshot":"-x"}}}' '{"vm":{"pool":[]}}' \
           '{"vm":{"registry":{"x":{"ssh_port":"2240"}}}}' '{"vm":{"registry":[]}}' '{not json'; do
    cfg "$bad"
    out="$(pool)"
    case "$out" in *" 1") pass "P4 error flagged: $bad" ;; *) fail "P4 not flagged: $bad -> $out" ;; esac
done

cfg '{"vm":{"pool":{"source":"lab-1","prefix":"lab-"}}}'
out="$(pool)"
eq "P4b a source that is also a clone name is refused" "${out##* }" 1

echo "== vm_slot_acquire reads the pool"
LD="$T/locks"; mkdir -p "$LD"
hold_pids=()
cleanup() { [ "${#hold_pids[@]}" -gt 0 ] && { kill "${hold_pids[@]}" 2>/dev/null; wait "${hold_pids[@]}" 2>/dev/null; }; rm -rf "$T"; }
trap cleanup EXIT
acquire() { HIMMEL_VM_AR_LOCK_DIR="$LD" HIMMEL_VM_AR_SLOT_WAIT=0 bash -c '. "$1"; vm_slot_acquire && echo "$CLONE_IDX $CLONE_NAME"' _ "$CLONE_LIB" 2>&1; }
holder() {
    local f="$T/held.$1"
    # shellcheck disable=SC2016  # the body expands inside the child shell
    ( exec env HIMMEL_VM_AR_LOCK_DIR="$LD" bash -c '. "$1"; vm_slot_acquire && echo "$CLONE_NAME" > "$2"; exec sleep 120' _ "$CLONE_LIB" "$f" ) &
    hold_pids+=($!)
    local n=0; until [ -s "$f" ] || [ "$n" -ge 100 ]; do sleep 0.1; n=$((n + 1)); done
}
cfg '{"vm":{"pool":{"max":3}}}'
holder 1; holder 2
eq "P5 vm.pool.max=3 exposes slot 3 (himmel-ar-3)" "$(acquire)" "3 himmel-ar-3"
out="$(HIMMEL_VM_AR_MAX=2 acquire)"
case "$out" in *"all 2 clone slot(s) busy"*) pass "P5b env HIMMEL_VM_AR_MAX=2 beats config max=3" ;; *) fail "P5b: $out" ;; esac
kill "${hold_pids[@]}" 2>/dev/null; wait "${hold_pids[@]}" 2>/dev/null; hold_pids=()
cfg '{"vm":{"pool":{"max":2,"prefix":"lab-"}}}'
eq "P5c custom prefix names the clone" "$(acquire)" "1 lab-1"
cfg '{"vm":{"pool":{"max":0}}}'
out="$(acquire)"
case "$out" in *"vm.pool"*) pass "P5d bad config fails closed in vm_slot_acquire" ;; *) fail "P5d: $out" ;; esac

echo "== vm-lease scope reads the pool"
scope() { HOME="$T/home" VBOXMANAGE_PATH=/bin/true bash "$LEASE" scope "$1" 2>/dev/null; }
cfg '{"vm":{"pool":{"max":3}}}'
eq "P6 ar-3 is save under max=3" "$(scope himmel-ar-3)" "save"
eq "P6b ar-4 is show (outside the pool)" "$(scope himmel-ar-4)" "show"
cfg '{"vm":{"pool":{"max":2,"prefix":"lab-"}}}'
eq "P6c lab-2 is save under prefix lab-" "$(scope lab-2)" "save"
eq "P6d himmel-ar-1 is no longer a pool member under prefix lab-" "$(scope himmel-ar-1)" "show"

echo "== a bad key after good keys leaves no partial override"
cfg '{"vm":{"pool":{"source":"lab_src","snapshot":"lab-snap","prefix":"lab-","max":0}}}'
eq "P4b malformed max: error flagged, source/snapshot/prefix stay at defaults" "$(pool)" "ubuntu_new suite-ready-v4 himmel-ar- 2 1"
cfg '{"vm":{"pool":{"snapshot":"lab-snap"},"registry":{"x":{"ssh_port":"2240"}}}}'
eq "P4c malformed registry after a good snapshot: no partial override" "$(pool)" "ubuntu_new suite-ready-v4 himmel-ar- 2 1"

echo "== pool callers refuse a malformed config with exit 2"
cfg '{"vm":{"pool":{"snapshot":"lab-snap","max":0}}}'
for c in "scripts/verify/t3-lifecycle-vm.sh --pick-vm" "scripts/vm/dry-run-restore.sh himmel-ar-1" "scripts/vm/llm-slim-vm.sh" \
         "scripts/vm/adopt-plugins-e2e.sh --billed himmel-ar-1" "scripts/vm/adopted-features-e2e.sh himmel-ar-1" "scripts/vm/graph-choices-e2e.sh himmel-ar-1"; do
    # shellcheck disable=SC2086
    out="$(cd "$REPO_ROOT" && bash $c 2>&1)"; rc=$?
    if [ "$rc" -eq 2 ] && grep -q "vm.pool config error" <<<"$out"; then pass "P8 exit 2 on malformed vm.pool: $c"; else fail "P8 $c: rc=$rc out=$out"; fi
done

echo "== sourcing the T3 harness never reads the pool; its commands still refuse a malformed ~/.himmel/config.json"
mkdir -p "$T/home/.himmel"
printf '{not json\n' > "$T/home/.himmel/config.json"
badhome() { (cd "$REPO_ROOT" && env -u HIMMEL_VM_MODE_CONFIG HOME="$T/home" HIMMEL_VERIFY_HOME="$T/verify" \
    HIMMEL_VERIFY_VBOX=/bin/false HIMMEL_VERIFY_LEASE=/dev/null VBOXMANAGE_PATH=/bin/false "$@" 2>&1); }
for s in t3-lifecycle-vm t2 t3-batch cgroup-rehearse t3code-on-vm; do
    # shellcheck disable=SC2016  # the body expands inside the child shell
    out="$(badhome bash -c '. "$1"; echo "alive $?"' _ "scripts/verify/$s.sh")"
    eq "P10 sourcing $s.sh leaves the shell alive and quiet" "$out" "alive 0"
done
# shellcheck disable=SC2016
out="$(badhome bash -c '. "$1"; free_candidates; echo "rc=$?"' _ scripts/verify/t3-lifecycle-vm.sh)"
case "$out" in *"vm.pool config error"*"rc=2") pass "P10b a sourced pool function returns 2" ;; *) fail "P10b: $out" ;; esac
for c in "t2.sh --ticket TEST-1 -- true" "t3-batch.sh flush --dry-run" "cgroup-rehearse.sh --selftest" "t3code-on-vm.sh"; do
    # shellcheck disable=SC2086
    out="$(badhome bash scripts/verify/$c)"; rc=$?
    if [ "$rc" -eq 2 ] && grep -q "vm.pool config error" <<<"$out"; then pass "P10c exit 2 on malformed vm.pool: $c"; else fail "P10c $c: rc=$rc out=$out"; fi
done

echo "== the golden-image guards refuse the configured source VM, and still ubuntu_new"
cat >"$T/vbox" <<'EOS'
#!/usr/bin/env bash
case "$1" in
    list) printf '"himmel-golden-1" {1}\n"ubuntu_new" {2}\n"himmel-ar-1" {3}\n' ;;
    showvminfo) echo 'ostype="Arch Linux (64-bit)"' ;;
    *) exit 1 ;;
esac
EOS
chmod +x "$T/vbox"
cfg '{"vm":{"pool":{"source":"himmel-golden-1"}}}'
golden() { (cd "$REPO_ROOT" && HIMMEL_VERIFY_HOME="$T/verify" HIMMEL_VERIFY_VBOX="$T/vbox" HIMMEL_VERIFY_LEASE=/dev/null \
    bash -c '. "$1"; guard_take() { echo "guard passed"; return 1; }; eval "$2"' _ "$1" "$2" 2>&1); }
eq "P11 pool_names drops the configured source" "$(golden scripts/verify/t3-lifecycle-vm.sh pool_names)" "himmel-ar-1"
for vm in himmel-golden-1 ubuntu_new; do
    for c in "t3-lifecycle-vm.sh pick_vm" "t2.sh t2_join"; do
        out="$(golden "scripts/verify/${c% *}" "SYSTEM=0; ${c#* } $vm")"; rc=$?
        if [ "$rc" -eq 3 ] && grep -q "refusing $vm: the golden image" <<<"$out"; then pass "P11b ${c#* } refuses $vm"; else fail "P11b ${c#* } $vm: rc=$rc out=$out"; fi
    done
done

echo "== vmsdk.py matches vm_pool_load"
pysdk() { HIMMEL_VMSDK_DIR="$(dirname "$VMSDK")" python3 -I -c '
import os, sys
sys.path.insert(0, os.environ["HIMMEL_VMSDK_DIR"])
import vmsdk
p = vmsdk._pool_config()
print(p["source"], p["snapshot"], p["prefix"], p["max"], 0)
'; }
for c in '{"vm":{"pool":{"max":3}}}' '{"vm":{"pool":{"source":"base_vm","snapshot":"s5","prefix":"lab-","max":4}}}' '{"vm":{"mode":"none"}}'; do
    cfg "$c"
    eq "P7 parity: $c" "$(pysdk 2>&1)" "$(pool)"
done
cfg '{"vm":{"pool":{"max":3}}}'
eq "P7b parity with env override" "$(HIMMEL_VM_AR_MAX=7 HIMMEL_VM_AR_SNAPSHOT=e pysdk 2>&1)" "$(HIMMEL_VM_AR_MAX=7 HIMMEL_VM_AR_SNAPSHOT=e pool)"

echo "== vm.registry entry rule: vm_pool_load, vmsdk and validateVm agree"
sdkreg() { HIMMEL_VMSDK_DIR="$(dirname "$VMSDK")" python3 -I -c '
import os, sys
sys.path.insert(0, os.environ["HIMMEL_VMSDK_DIR"])
import vmsdk
try:
    vmsdk._load_registry()
    print(0)
except vmsdk.VMError:
    print(1)
'; }
jsreg() { node -e 'const l = require(process.argv[1]); const d = JSON.parse(require("fs").readFileSync(process.argv[2], "utf8")); console.log(l.validateVm(d.vm).length ? 1 : 0)' "$REPO_ROOT/scripts/himmelctl/lib/luna-config.js" "$CFG"; }
for c in '0 {"os":"ubuntu","ssh_port":1}' '0 {"os":"ubuntu","ssh_port":65535}' \
         '1 {"ssh_port":2240}' '1 {"os":"","ssh_port":2240}' '1 {"os":"  ","ssh_port":2240}' '1 {"os":5,"ssh_port":2240}' \
         '1 {"os":"ubuntu"}' '1 {"os":"ubuntu","ssh_port":0}' '1 {"os":"ubuntu","ssh_port":70000}' \
         '1 {"os":"ubuntu","ssh_port":true}' '1 {"os":"ubuntu","ssh_port":"2240"}' '1 5'; do
    want="${c%% *}" entry="${c#* }"
    cfg "{\"vm\":{\"registry\":{\"x\":$entry}}}"
    got="$(pool)"
    eq "P9 entry $entry: vm_pool_load, vmsdk, validateVm" "${got##* } $(sdkreg) $(jsreg)" "$want $want $want"
done

echo
if [ "$failures" -ne 0 ]; then echo "$failures FAILED"; exit 1; fi
echo "ALL PASS"
