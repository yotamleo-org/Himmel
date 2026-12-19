#!/usr/bin/env bash
# test-vm-runner.sh — hermetic suite for vm-runner.sh:
# on / off / status / the tick token / the doctor rows. gh, systemctl,
# journalctl, VBoxManage and the VM lib are stubs; nothing touches a real VM,
# unit or repo variable.
#
# Platform guard (linux-only): the script drives systemd --user and VirtualBox.
# shellcheck disable=SC2015  # `check && ok || bad` is the suite's assertion idiom
set -u

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
SUT="$REPO_ROOT/scripts/handover/chief-kit/vm-runner.sh"

TMP=$(mktemp -d "${TMPDIR:-/tmp}/test-vm-runner.XXXXXX") || { echo "FAIL: mktemp"; exit 1; }
trap 'rm -rf "$TMP"' EXIT

pass=0; fail=0
ok()  { pass=$((pass + 1)); echo "  ok   $1"; }
bad() { fail=$((fail + 1)); echo "  FAIL $1"; }

mkdir -p "$TMP/bin"
cat > "$TMP/bin/gh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB/gh.argv"
case "$*" in
    *fork-pr-contributor-approval*) echo "${GH_APPROVAL-all_external_contributors}"; [ -n "${GH_APPROVAL-x}" ] ;;
    "variable set"*) [ -z "${GH_SET_FAIL:-}" ] || exit 1; a="$*"; echo "${a##* }" > "$STUB/var" ;;
    *actions/variables/HIMMEL_VM_RUNNER*) [ -e "$STUB/var" ] && cat "$STUB/var" || exit 1 ;;
    *actions/runners*)
        [ -z "${GH_RUNNERS_FAIL:-}" ] || exit 1
        if [ -n "${GH_RUNNERS_PAGES:-}" ]; then
            paginate=""; prev=""
            for a in "$@"; do
                [ "$a" = --paginate ] && paginate=1
                [ "$prev" = --jq ] && expr="$a"
                prev="$a"
            done
            jq -r "$expr" "$GH_RUNNERS_PAGES/1.json" || exit 1
            if [ -n "$paginate" ]; then
                [ -z "${GH_RUNNERS_PAGE2_FAIL:-}" ] || exit 1
                jq -r "$expr" "$GH_RUNNERS_PAGES/2.json"
            fi
        elif [ -n "${GH_RUNNERS_JSON:-}" ]; then
            for a in "$@"; do [ "$prev" = --jq ] && expr="$a"; prev="$a"; done
            printf '%s' "$GH_RUNNERS_JSON" | jq -r "$expr"
        else echo "${GH_BUSY:-0} ${GH_ONLINE:-1}"; fi ;;
esac
EOF
cat > "$TMP/bin/systemctl" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB/systemctl.argv"
case "$*" in
    *is-active*) a="$*"; n="${a##*@}"; n="${n%.service}"; [ -e "$STUB/active-$n" ]; exit ;;
    *"--user start"*) [ -z "${STUB_START_FAIL:-}" ] || exit 1; a="$*"; n="${a##*@}"; n="${n%.service}"; [ -n "${STUB_START_DIES:-}" ] || : > "$STUB/active-$n" ;;
    *"--user stop"*) [ -z "${STUB_STOP_FAIL:-}" ] || exit 1; a="$*"; n="${a##*@}"; n="${n%.service}"; rm -f "$STUB/active-$n" ;;
esac
exit 0
EOF
cat > "$TMP/bin/journalctl" <<'EOF'
#!/usr/bin/env bash
for a in "$@"; do case "$a" in himmel-ci-runner@*) n="${a##*@}"; n="${n%.service}" ;; esac; done
[ ! -e "$STUB/journal-fail-$n" ] || exit 1
cat "$STUB/journal-$n" 2>/dev/null
exit 0
EOF
cat > "$TMP/bin/VBoxManage" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB/vbox.argv"
case "$*" in
    "showvminfo himmel-ci-1 --machinereadable") echo 'VMState="poweroff"'; echo 'localhostReachable="0"' ;;
    "showvminfo himmel-ci-2 --machinereadable") echo 'VMState="running"'; echo "localhostReachable=\"${STUB_REACH:-0}\"" ;;
    "snapshot himmel-ci-1 list --machinereadable") [ -n "${STUB_NO_SNAP:-}" ] || echo 'SnapshotName="ci-runner-v3"' ;;
    *) exit 1 ;;
esac
EOF
chmod +x "$TMP/bin/gh" "$TMP/bin/systemctl" "$TMP/bin/journalctl" "$TMP/bin/VBoxManage"
cat > "$TMP/vmlib.sh" <<'EOF'
vm_env_init() { :; }
vm_lock_acquire_waiting() { echo "lock $1" >> "$STUB/vm.calls"; }
vm_lock_release() { echo "release $1" >> "$STUB/vm.calls"; }
vm_clone_ensure() { echo "clone $CLONE_NAME from $SOURCE_VM@$1" >> "$STUB/vm.calls"; [ -z "${STUB_CLONE_FAIL:-}" ]; }
EOF

reset() {
    rm -rf "$TMP/stub" "$TMP/units" "$TMP/state" "$TMP/stop" "$TMP/locks"
    mkdir -p "$TMP/stub" "$TMP/units" "$TMP/state" "$TMP/locks"
}
run() {
    STUB="$TMP/stub" PATH="$TMP/bin:$PATH" HOME="$TMP/home" \
        HIMMEL_CI_RUNNER_REPO=yotamleo/Himmel HIMMEL_CI_RUNNER_STOP_FILE="$TMP/stop" \
        HIMMEL_VM_RUNNER_UNIT_DIR="$TMP/units" HIMMEL_VM_RUNNER_STATE_DIR="$TMP/state" HIMMEL_VM_RUNNER_SETTLE=0 HIMMEL_VM_LOCK_DIR="$TMP/locks" \
        HIMMEL_VM_RUNNER_VM_LIB="$TMP/vmlib.sh" VBOXMANAGE_PATH="$TMP/bin/VBoxManage" \
        bash "$SUT" "$@"
}
journal() {
    printf '%s.000000 host himmel-ci-runner@%s[1]: %s\n' "$(( $(date +%s) - $2 ))" "$1" "$3" >> "$TMP/stub/journal-$1"
}

echo "T1 on refuses a weaker fork-approval policy"
reset
GH_APPROVAL=first_time_contributors run on >"$TMP/out" 2>&1; rc=$?
if [ "$rc" -eq 3 ] && [ ! -e "$TMP/stub/var" ] && [ ! -s "$TMP/stub/systemctl.argv" ]; then
    ok "weaker policy: rc=3, no variable set, no unit started"
else bad "weaker policy: rc=$rc"; fi

echo "T2 on: clones, variable, stop file, two units"
reset
: > "$TMP/stop"
run on >"$TMP/out" 2>&1; rc=$?
if [ "$rc" -eq 0 ]; then ok "on exits 0"; else bad "on rc=$rc: $(cat "$TMP/out")"; fi
[ "$(cat "$TMP/stub/var" 2>/dev/null)" = on ] && ok "variable set on" || bad "variable not on"
[ ! -e "$TMP/stop" ] && ok "stop file removed" || bad "stop file still present"
if [ -e "$TMP/stub/active-1" ] && [ -e "$TMP/stub/active-2" ]; then ok "units 1 and 2 started"; else bad "units not both started"; fi
if grep -q "clone himmel-ci-2 from himmel-ci-1@ci-runner-v3" "$TMP/stub/vm.calls"; then ok "VM 2 cloned from himmel-ci-1@ci-runner-v3"; else bad "clone call: $(cat "$TMP/stub/vm.calls" 2>/dev/null)"; fi
if grep -qF "ExecStart=/bin/bash \"$REPO_ROOT/scripts/vm/ci-runner.sh\" run" "$TMP/units/himmel-ci-runner@.service" 2>/dev/null; then ok "unit installed with the repo root filled in"; else bad "unit file missing or unsubstituted"; fi

echo "T3 --vms bounds"
reset
run on --vms 3 >"$TMP/out" 2>&1; rc=$?
[ "$rc" -eq 2 ] && [ ! -e "$TMP/stub/var" ] && ok "--vms 3 refused (rc=2)" || bad "--vms 3: rc=$rc"
run on --vms 1 >"$TMP/out" 2>&1; rc=$?
if [ "$rc" -eq 0 ] && [ -e "$TMP/stub/active-1" ] && [ ! -e "$TMP/stub/active-2" ]; then ok "--vms 1 starts one unit"; else bad "--vms 1: rc=$rc"; fi

echo "T4 a unit that will not start switches the runner off again"
reset
STUB_START_FAIL=1 run on >"$TMP/out" 2>&1; rc=$?
if [ "$rc" -ne 0 ] && [ "$(cat "$TMP/stub/var")" = off ] && [ -e "$TMP/stop" ]; then ok "failed start: variable off, stop file written"; else bad "failed start: rc=$rc var=$(cat "$TMP/stub/var" 2>/dev/null)"; fi

echo "T5 off"
reset
run on >/dev/null 2>&1
run off >"$TMP/out" 2>&1; rc=$?
if [ "$rc" -eq 0 ] && [ "$(cat "$TMP/stub/var")" = off ] && [ -e "$TMP/stop" ] && [ ! -e "$TMP/stub/active-1" ] && [ ! -e "$TMP/stub/active-2" ]; then
    ok "off: variable off, stop file written, both units stopped"
else bad "off: rc=$rc"; fi

echo "T6 the tick token"
reset
[ "$(run status --tick)" = off ] && ok "off with no unit installed (no gh call)" || bad "no unit -> $(run status --tick)"
: > "$TMP/units/himmel-ci-runner@.service"
echo off > "$TMP/stub/var"
[ "$(run status --tick)" = off ] && ok "off when the variable is explicitly off" || bad "off var -> $(run status --tick)"
rm -f "$TMP/stub/var"
[ "$(run status --tick)" = DEAD ] && ok "DEAD: variable unreadable, no unit up, no stop file (operator turned it on)" || bad "unreadable+no stop -> $(run status --tick)"
: > "$TMP/stop"
[ "$(run status --tick)" = unknown ] && ok "unknown: variable unreadable, no unit up, stop file present" || bad "unreadable+stop -> $(run status --tick)"
rm -f "$TMP/stop"
rm -f "$TMP/state/tick-vmrun-cache"
echo on > "$TMP/stub/var"
[ "$(run status --tick)" = DEAD ] && ok "DEAD: variable on, no unit up" || bad "dead -> $(run status --tick)"
: > "$TMP/stub/active-1"; printf '2\n' > "$TMP/state/vm-runner.vms"
[ "$(run status --tick)" = "ok:1/2,busy=0" ] && ok "ok:1/2,busy=0 with one unit up" || bad "one up -> $(run status --tick)"
rm -f "$TMP/state/tick-vmrun-cache"
GH_BUSY=1 run status --tick | grep -qx 'ok:1/2,busy=1' && ok "busy count from GitHub" || bad "busy -> $(GH_BUSY=1 run status --tick)"
journal 1 7000 "ci-runner: runner 4242 registered on yotamleo/Himmel (himmel-vm); waiting for one job (max 4500s)"
[ "$(run status --tick)" = STUCK ] && ok "STUCK: a job past JOB_MAX+600 with no done line" || bad "stuck -> $(run status --tick)"
journal 1 100 "ci-runner: runner 4242 done (rc=0)"
rm -f "$TMP/state/tick-vmrun-cache"
case "$(run status --tick)" in ok:*) ok "a done line clears STUCK" ;; *) bad "done -> $(run status --tick)" ;; esac
journal 1 50 "ci-runner: the egress allow-list could not be loaded in himmel-ci-1 — not minting a runner"
rm -f "$TMP/state/tick-vmrun-cache"
[ "$(run status --tick)" = FAILING ] && ok "FAILING: newest ci-runner line is an error" || bad "failing -> $(run status --tick)"
journal 1 10 "ci-runner: runner 4243 registered on yotamleo/Himmel (himmel-vm); waiting for one job (max 4500s)"
rm -f "$TMP/state/tick-vmrun-cache"
case "$(run status --tick)" in ok:*) ok "a later registered line clears FAILING" ;; *) bad "recovered -> $(run status --tick)" ;; esac

echo "T6b the tick token cross-checks GitHub's online runners and fails closed"
reset
: > "$TMP/units/himmel-ci-runner@.service"; echo on > "$TMP/stub/var"
: > "$TMP/stub/active-1"; : > "$TMP/stub/active-2"
journal 1 200 "ci-runner: runner 4242 registered on yotamleo/Himmel (himmel-vm); waiting for one job (max 4500s)"
[ "$(run status --tick)" = "ok:2/2,busy=0" ] && ok "2 units up, 1 runner online -> ok:2/2" || bad "agree -> $(run status --tick)"
rm -f "$TMP/state/tick-vmrun-cache"
[ "$(GH_ONLINE=0 run status --tick)" = "DISAGREE:2/2,online=0" ] && ok "2 units up, 0 runners online -> DISAGREE" || bad "disagree -> $(GH_ONLINE=0 run status --tick)"
rm -f "$TMP/state/tick-vmrun-cache"
[ "$(GH_RUNNERS_FAIL=1 run status --tick)" = FAILING ] && ok "runner count unreadable (gh error) -> FAILING, not ok" || bad "gh error -> $(GH_RUNNERS_FAIL=1 run status --tick)"
[ ! -e "$TMP/state/tick-vmrun-cache" ] && ok "an unreadable count is not cached" || bad "unreadable count was cached"
rm -f "$TMP/state/tick-vmrun-cache"
rm -f "$TMP/stub/gh.argv"
run status --tick >/dev/null; run status --tick >/dev/null
[ "$(grep -c 'actions/runners' "$TMP/stub/gh.argv")" = 1 ] && ok "one runners call per window (cached)" || bad "runners calls: $(grep -c 'actions/runners' "$TMP/stub/gh.argv")"
rm -f "$TMP/state/tick-vmrun-cache"
GH_ONLINE=0 run doctor 2>&1 | grep -q '^FAIL.*DISAGREE' && ok "doctor FAILs a DISAGREE" || bad "doctor DISAGREE not flagged"
rm -f "$TMP/state/tick-vmrun-cache"
GH_RUNNERS_FAIL=1 run doctor 2>&1 | grep -q '^FAIL.*runner FAILING' && ok "doctor FAILs an unreadable count" || bad "doctor unreadable count not flagged"

rm -f "$TMP/state/tick-vmrun-cache"
[ "$(GH_RUNNERS_JSON='{"runners":[{"name":"other-box","status":"online","busy":false},{"name":"himmel-vm-1","status":"offline","busy":false}]}' run status --tick)" = "DISAGREE:2/2,online=0" ] && ok "an unrelated online runner does not mask offline himmel-vm runners" || bad "masked -> $(GH_RUNNERS_JSON='{"runners":[{"name":"other-box","status":"online","busy":false},{"name":"himmel-vm-1","status":"offline","busy":false}]}' run status --tick)"
rm -f "$TMP/state/tick-vmrun-cache"
[ "$(GH_RUNNERS_JSON='{"runners":[{"name":"himmel-vm-1","status":"online","busy":true}]}' run status --tick)" = "ok:2/2,busy=1" ] && ok "real filter: one himmel-vm runner online and busy -> ok:2/2,busy=1" || bad "real filter -> $(GH_RUNNERS_JSON='{"runners":[{"name":"himmel-vm-1","status":"online","busy":true}]}' run status --tick)"
printf '%s 3\n' "$(date +%s)" > "$TMP/state/tick-vmrun-cache"
[ "$(GH_ONLINE=0 run status --tick)" = "DISAGREE:2/2,online=0" ] && ok "a two-field cache from before the upgrade is refetched" || bad "old cache -> $(GH_ONLINE=0 run status --tick)"
rm -f "$TMP/state/tick-vmrun-cache" "$TMP/stub/journal-1"
[ "$(GH_ONLINE=0 run status --tick)" = "ok:2/2,busy=0" ] && ok "units up, journal idle, 0 online -> not DISAGREE" || bad "idle between jobs -> $(GH_ONLINE=0 run status --tick)"
rm -f "$TMP/state/tick-vmrun-cache"
journal 1 100 "ci-runner: runner 4242 registered on yotamleo/Himmel (himmel-vm); waiting for one job (max 4500s)"
journal 1 50 "ci-runner: runner 4242 done (rc=0)"
[ "$(GH_ONLINE=0 run status --tick)" = "ok:2/2,busy=0" ] && ok "a finished runner with 0 online -> not DISAGREE" || bad "finished runner -> $(GH_ONLINE=0 run status --tick)"

echo "T6c registration grace and an unreadable journal"
reset
: > "$TMP/units/himmel-ci-runner@.service"; echo on > "$TMP/stub/var"
: > "$TMP/stub/active-1"; : > "$TMP/stub/active-2"
journal 1 20 "ci-runner: runner 4242 registered on yotamleo/Himmel (himmel-vm); waiting for one job (max 4500s)"
[ "$(GH_ONLINE=0 run status --tick)" = "ok:2/2,busy=0" ] && ok "a runner registered 20 s ago with 0 online -> ok (still connecting)" || bad "fresh registration -> $(GH_ONLINE=0 run status --tick)"
reset
: > "$TMP/units/himmel-ci-runner@.service"; echo on > "$TMP/stub/var"
: > "$TMP/stub/active-1"; : > "$TMP/stub/active-2"
journal 1 106 "ci-runner: runner 4242 registered on yotamleo/Himmel (himmel-vm); waiting for one job (max 4500s)"
[ "$(GH_ONLINE=0 run status --tick)" = "DISAGREE:2/2,online=0" ] && ok "registered past CACHE_TTL+60 s with 0 online -> DISAGREE" || bad "old registration -> $(GH_ONLINE=0 run status --tick)"
reset
: > "$TMP/units/himmel-ci-runner@.service"; echo on > "$TMP/stub/var"
: > "$TMP/stub/active-1"; : > "$TMP/stub/active-2"
: > "$TMP/stub/journal-fail-1"
[ "$(run status --tick)" = FAILING ] && ok "an active unit whose journalctl exits non-zero -> FAILING" || bad "unreadable journal -> $(run status --tick)"
reset
: > "$TMP/units/himmel-ci-runner@.service"; echo on > "$TMP/stub/var"
: > "$TMP/stub/active-1"; : > "$TMP/stub/active-2"
[ "$(run status --tick)" = "ok:2/2,busy=0" ] && ok "journalctl ok with no ci-runner lines yet -> not FAILING" || bad "empty journal -> $(run status --tick)"

echo "T6c2 partial outage: fewer runners online than units with a registered, unfinished runner"
reset
: > "$TMP/units/himmel-ci-runner@.service"; echo on > "$TMP/stub/var"
: > "$TMP/stub/active-1"; : > "$TMP/stub/active-2"
journal 1 106 "ci-runner: runner 4242 registered on yotamleo/Himmel (himmel-vm); waiting for one job (max 4500s)"
journal 2 106 "ci-runner: runner 4243 registered on yotamleo/Himmel (himmel-vm); waiting for one job (max 4500s)"
[ "$(GH_ONLINE=1 run status --tick)" = "DISAGREE:2/2,online=1" ] && ok "2 units past the connect window, 1 runner online -> DISAGREE:2/2,online=1" || bad "partial outage -> $(GH_ONLINE=1 run status --tick)"
rm -f "$TMP/state/tick-vmrun-cache"
[ "$(GH_ONLINE=2 run status --tick)" = "ok:2/2,busy=0" ] && ok "2 units past the connect window, 2 runners online -> ok" || bad "both online -> $(GH_ONLINE=2 run status --tick)"
rm -f "$TMP/state/tick-vmrun-cache"
journal 2 20 "ci-runner: runner 4243 registered on yotamleo/Himmel (himmel-vm); waiting for one job (max 4500s)"
[ "$(GH_ONLINE=1 run status --tick)" = "ok:2/2,busy=0" ] && ok "the second runner still inside the connect window is not counted" || bad "fresh second registration -> $(GH_ONLINE=1 run status --tick)"
rm -f "$TMP/state/tick-vmrun-cache"
journal 2 10 "ci-runner: runner 4243 done (rc=0)"
[ "$(GH_ONLINE=1 run status --tick)" = "ok:2/2,busy=0" ] && ok "a finished second runner is not counted" || bad "finished second runner -> $(GH_ONLINE=1 run status --tick)"

echo "T6d runner counts include every page and fail closed on a later-page error"
reset
: > "$TMP/units/himmel-ci-runner@.service"; echo on > "$TMP/stub/var"
: > "$TMP/stub/active-1"; : > "$TMP/stub/active-2"
journal 1 200 "ci-runner: runner 4242 registered on yotamleo/Himmel (himmel-vm); waiting for one job (max 4500s)"
mkdir -p "$TMP/pages"
jq -n '{total_count:102, runners:[range(100) | {name:("other-" + tostring), status:"online", busy:true}]}' > "$TMP/pages/1.json"
printf '%s\n' '{"total_count":102,"runners":[{"name":"himmel-vm-1","status":"online","busy":true},{"name":"himmel-vm-2","status":"online","busy":false}]}' > "$TMP/pages/2.json"
tok="$(GH_RUNNERS_PAGES="$TMP/pages" run status --tick)"
echo "two-page status --tick: $tok"
[ "$tok" = "ok:2/2,busy=1" ] && ok "himmel-vm runners after 100 unrelated runners are counted" || bad "two-page count -> $tok"
rm -f "$TMP/state/tick-vmrun-cache"
tok="$(GH_RUNNERS_PAGES="$TMP/pages" GH_RUNNERS_PAGE2_FAIL=1 run status --tick)"
[ "$tok" = FAILING ] && ok "unreadable second page -> FAILING, not a first-page count" || bad "unreadable second page -> $tok"
[ ! -e "$TMP/state/tick-vmrun-cache" ] && ok "a partially read runner list is not cached" || bad "partial runner list was cached"

printf '%s\n' '{"total_count":102,"runners":[{"name":"himmel-vm-1","status":"online","busy":true}]}' > "$TMP/pages/1.json"
printf '%s\n' '{"total_count":102,"runners":[{"name":"himmel-vm-2","status":"online","busy":true}]}' > "$TMP/pages/2.json"
tok="$(GH_RUNNERS_PAGES="$TMP/pages" run status --tick)"
[ "$tok" = "ok:2/2,busy=2" ] && ok "busy counts are summed across pages" || bad "summed pages -> $tok"

echo "T7 status prints the units and the last error"
reset
: > "$TMP/units/himmel-ci-runner@.service"
echo on > "$TMP/stub/var"; : > "$TMP/stub/active-1"
journal 2 50 "ci-runner: could not mint a JIT runner config for yotamleo/Himmel"
run status >"$TMP/out" 2>&1
if grep -q '^himmel-ci-1: up idle' "$TMP/out" && grep -q '^himmel-ci-2: down last-error: ci-runner: could not mint' "$TMP/out"; then ok "status: per-VM state and last error"; else bad "status: $(cat "$TMP/out")"; fi

echo "T8 doctor rows"
reset
mkdir "$TMP/locks/himmel-vm-lock-himmel-ci-1"
run doctor >"$TMP/out" 2>&1
if ! grep -q '^FAIL' "$TMP/out" && grep -q 'ci-runner-v3 present' "$TMP/out" && grep -q 'all_external_contributors' "$TMP/out"; then ok "healthy: snapshot present, policy ok, no FAIL"; else bad "healthy: $(cat "$TMP/out")"; fi
STUB_NO_SNAP=1 run doctor 2>&1 | grep -q '^FAIL.*no ci-runner-v3 snapshot' && ok "missing snapshot FAILs" || bad "missing snapshot not flagged"
GH_APPROVAL=first_time_contributors run doctor 2>&1 | grep -q '^FAIL.*first_time_contributors' && ok "weaker policy FAILs" || bad "weaker policy not flagged"
STUB_REACH=1 run doctor 2>&1 | grep -q '^FAIL.*loopback reachable' && ok "running VM that reaches the loopback FAILs" || bad "NAT assert not flagged"
echo on > "$TMP/stub/var"; : > "$TMP/units/himmel-ci-runner@.service"
run doctor 2>&1 | grep -q '^FAIL.*runner DEAD' && ok "variable on with no unit FAILs (DEAD)" || bad "DEAD not flagged"

echo "T8b default repo slug is the current origin"
reset
mkdir "$TMP/locks/himmel-vm-lock-himmel-ci-1"
STUB="$TMP/stub" PATH="$TMP/bin:$PATH" HOME="$TMP/home" HIMMEL_CI_RUNNER_STOP_FILE="$TMP/stop" \
    HIMMEL_VM_RUNNER_UNIT_DIR="$TMP/units" HIMMEL_VM_RUNNER_STATE_DIR="$TMP/state" HIMMEL_VM_RUNNER_SETTLE=0 HIMMEL_VM_LOCK_DIR="$TMP/locks" \
    HIMMEL_VM_RUNNER_VM_LIB="$TMP/vmlib.sh" VBOXMANAGE_PATH="$TMP/bin/VBoxManage" \
    env -u HIMMEL_CI_RUNNER_REPO bash "$SUT" doctor >"$TMP/out" 2>&1; rc=$?
if [ "$rc" -eq 0 ] && grep -q 'repos/yotamleo-org/Himmel/actions/permissions/fork-pr-contributor-approval' "$TMP/stub/gh.argv" && ! grep -q 'repos/yotamleo/Himmel/' "$TMP/stub/gh.argv"; then ok "default slug reads yotamleo-org/Himmel"; else bad "default slug: rc=$rc $(cat "$TMP/stub/gh.argv")"; fi

echo "T10 review fixes"
reset
STUB_CLONE_FAIL=1 run on >"$TMP/out" 2>&1; rc=$?
if [ "$rc" -ne 0 ] && [ ! -e "$TMP/stub/var" ] && [ ! -e "$TMP/stub/active-2" ] && grep -q '^release himmel-ci-2' "$TMP/stub/vm.calls"; then ok "clone failure: rc!=0, nothing started, lock released"; else bad "clone failure: rc=$rc"; fi
reset
run on >/dev/null 2>&1
run on --vms 1 >/dev/null 2>&1
if [ -e "$TMP/stub/active-1" ] && [ ! -e "$TMP/stub/active-2" ]; then ok "on --vms 1 after 2 stops unit 2"; else bad "unit 2 still up after --vms 1"; fi
U="$TMP/units/himmel-ci-runner@.service"
if grep -qxF 'Environment="HIMMEL_CI_RUNNER_REPO=yotamleo/Himmel"' "$U" && grep -qxF "Environment=\"HIMMEL_CI_RUNNER_STOP_FILE=$TMP/stop\"" "$U" && grep -qxF 'Environment="HIMMEL_CI_RUNNER_JOB_MAX=4500"' "$U"; then ok "unit carries the controller's repo, stop file and job budget"; else bad "unit env lines: $(grep Environment= "$TMP/units/himmel-ci-runner@.service")"; fi
reset
run on >/dev/null 2>&1
GH_SET_FAIL=1 run off >"$TMP/out" 2>&1; rc=$?
if [ "$rc" -ne 0 ] && [ -e "$TMP/stop" ] && [ ! -e "$TMP/stub/active-1" ] && ! grep -qx 'vm-runner: off' "$TMP/out"; then ok "off: variable write failed -> rc!=0, units still stopped"; else bad "off with failed variable: rc=$rc $(cat "$TMP/out")"; fi
reset
run on >/dev/null 2>&1
STUB_STOP_FAIL=1 run off >"$TMP/out" 2>&1; rc=$?
if [ "$rc" -ne 0 ] && grep -q 'still running' "$TMP/out"; then ok "off: unit that will not stop -> rc!=0"; else bad "off with failed stop: rc=$rc"; fi

echo "T11 review fixes"
reset
run on >/dev/null 2>&1
STUB_STOP_FAIL=1 run on --vms 1 >"$TMP/out" 2>&1; rc=$?
if [ "$rc" -ne 0 ] && [ -e "$TMP/stub/active-2" ]; then ok "on --vms 1: unit above the count that will not stop -> rc!=0"; else bad "on --vms 1 with a stuck unit: rc=$rc"; fi
reset
mkdir -p "$TMP/stop/keep"
run on >"$TMP/out" 2>&1; rc=$?
if [ "$rc" -ne 0 ] && [ ! -e "$TMP/stub/var" ] && [ ! -e "$TMP/stub/active-1" ]; then ok "on: stop file that will not go -> rc!=0, nothing enabled"; else bad "on with a stuck stop file: rc=$rc"; fi
rm -rf "$TMP/stop"
reset
: > "$TMP/units/himmel-ci-runner@.service"; : > "$TMP/stub/active-1"
case "$(run status --tick)" in ok:*) ok "unreadable variable with a unit up is not reported off" ;; *) bad "unreadable variable -> $(run status --tick)" ;; esac
echo off > "$TMP/stub/var"
[ "$(run status --tick)" = off ] && ok "variable off with a unit still up stays off (shutdown in progress)" || bad "off+unit -> $(run status --tick)"

echo "T13 an unreadable variable with no unit up is never off, and C64 does not say OK (round 6)"
reset
: > "$TMP/units/himmel-ci-runner@.service"
case "$(run status --tick)" in off) bad "gh failing, no unit, no stop file reported off" ;; DEAD) ok "gh failing, no unit, no stop file -> DEAD" ;; *) bad "gh failing -> $(run status --tick)" ;; esac
if run doctor 2>/dev/null | grep -q '^FAIL.*runner DEAD'; then ok "doctor FAILs the runner when it is DEAD"; else bad "doctor DEAD -> $(run doctor 2>&1 | grep runner)"; fi
: > "$TMP/stop"
run doctor 2>/dev/null | grep -q '^WARN.*runner state unknown' && ok "doctor WARNs on unknown" || bad "doctor unknown -> $(run doctor 2>&1 | grep runner)"
rm -f "$TMP/stop"

echo "T14 the vm-lock is released when the clone ensure fails (round 6)"
reset
STUB_CLONE_FAIL=1 run on >"$TMP/out" 2>&1; rc=$?
rel="$(grep -c '^release himmel-ci-2' "$TMP/stub/vm.calls" 2>/dev/null)"
if [ "$rc" -ne 0 ] && [ "$rel" -ge 1 ]; then ok "clone failure releases the lock (rc=$rc, releases=$rel)"; else bad "clone failure: rc=$rc releases=$rel"; fi

echo "T12 review fixes"
reset
STUB_START_DIES=1 run on >"$TMP/out" 2>&1; rc=$?
if [ "$rc" -ne 0 ] && [ "$(cat "$TMP/stub/var" 2>/dev/null)" = off ] && [ -e "$TMP/stop" ]; then ok "a unit that dies right after start: rc!=0, switched off again"; else bad "dead-after-start: rc=$rc var=$(cat "$TMP/stub/var" 2>/dev/null)"; fi

echo "T9 usage"
run bogus >/dev/null 2>&1; rc=$?
[ "$rc" -eq 2 ] && ok "unknown subcommand: rc=2" || bad "usage rc=$rc"

echo "T15 review notes"
reset
HIMMEL_CI_RUNNER_JOB_MAX='45&0#x' run on >"$TMP/out" 2>&1; rc=$?
if [ "$rc" -eq 0 ] && grep -qxF 'Environment="HIMMEL_CI_RUNNER_JOB_MAX=45&0#x"' "$TMP/units/himmel-ci-runner@.service"; then ok "install_unit writes sed-special characters literally"; else bad "install_unit escape: rc=$rc $(grep JOB_MAX "$TMP/units/himmel-ci-runner@.service" 2>/dev/null)"; fi
CHOKE="$REPO_ROOT/scripts/chokepoints.json"
for pair in "scripts/handover/chief-kit/vm-runner.sh HIMMEL_VM_RUNNER_VM_LIB" "scripts/handover/chief-kit/tick.sh HIMMEL_VMRUN_PROBE"; do
    key="${pair% *}"; seam="${pair#* }"
    if jq -e --arg k "$key" --arg v "$seam" '.[$k].seam_env_vars | index($v)' "$CHOKE" >/dev/null 2>&1; then ok "chokepoints registers $seam on ${key##*/}"; else bad "chokepoints lacks $seam on ${key##*/}"; fi
done

echo "T16 doctor never calls VBoxManage when no unit or lease is active"
reset
run doctor >"$TMP/out" 2>&1; rc=$?
if [ "$rc" -eq 0 ] && [ ! -e "$TMP/stub/vbox.argv" ] && grep -q '^OK.*no VM unit or lease active' "$TMP/out"; then ok "idle doctor: rc=0, zero VBoxManage calls"; else bad "idle doctor: rc=$rc $(cat "$TMP/out") $(cat "$TMP/stub/vbox.argv" 2>/dev/null)"; fi
[ ! -e "$TMP/stub/gh.argv" ] && ok "idle doctor on a host with no runner set up calls neither VBoxManage nor gh" || bad "unconfigured idle doctor called gh"
reset
: > "$TMP/units/himmel-ci-runner@.service"
run doctor >"$TMP/out" 2>&1; rc=$?
if [ "$rc" -eq 0 ] && [ ! -e "$TMP/stub/vbox.argv" ] && grep -q 'fork-pr-contributor-approval' "$TMP/stub/gh.argv"; then ok "idle doctor on a configured host skips VBoxManage but checks the fork-PR policy"; else bad "configured idle doctor: rc=$rc $(cat "$TMP/out")"; fi
reset
: > "$TMP/stub/active-1"
STUB_NO_SNAP=1 run doctor 2>&1 | grep -q '^FAIL.*no ci-runner-v3 snapshot' && [ -s "$TMP/stub/vbox.argv" ] && ok "active unit: VBoxManage runs, missing snapshot FAILs" || bad "active unit not checked"
reset
mkdir "$TMP/locks/himmel-vm-lock-himmel-ci-2"
STUB_REACH=1 run doctor 2>&1 | grep -q '^FAIL.*loopback reachable' && ok "active lease: VBoxManage runs, reachable loopback FAILs" || bad "active lease not checked"

echo
echo "vm-runner: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
