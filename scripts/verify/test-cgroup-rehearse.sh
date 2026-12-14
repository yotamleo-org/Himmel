#!/usr/bin/env bash
# test-cgroup-rehearse.sh - T0 checks for the cgroup rehearsal harness on stubbed lease functions and a fake guest: lease order and release on failure, leftover and changed-value faults give no record, a clean stage gives a record, a non-pool target is refused, the pressure guard needs the guest marker, the rollback compare is a real `check --rollback`, stage 2 refusals. Touches no real VM and no host cgroup.
# Usage: bash scripts/verify/test-cgroup-rehearse.sh
# Exit: 0 all passed; 1 a check failed.
# shellcheck disable=SC2016
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HARNESS="$HERE/cgroup-rehearse.sh"
REPO_ROOT="$(cd "$HERE/../.." && pwd)"
REAL_NODE="$(command -v node)" || { echo "node is required"; exit 1; }
REAL_RM="$(command -v rm)"
REAL_MKDIR="$(command -v mkdir)"
mkdir -p "${TMPDIR:-$HOME/himmel_tmp}"
TMP="$(mktemp -d "${TMPDIR:-$HOME/himmel_tmp}/test-cgroup-rehearse.XXXXXX")" || exit 1
trap 'rm -rf "$TMP"' EXIT
FAILS=0
ok() { printf 'ok   %s\n' "$1"; }
bad() { printf 'FAIL %s\n' "$1"; FAILS=$((FAILS + 1)); }
check() { if "${@:2}"; then ok "$1"; else bad "$1"; fi; }

FAKEBIN="$TMP/fakebin"
HOSTBIN="$TMP/hostbin"
mkdir -p "$FAKEBIN" "$HOSTBIN"

cat >"$FAKEBIN/systemctl" <<'EOF'
#!/usr/bin/env bash
scope=system
args=()
for a in "$@"; do case "$a" in --user) scope=user ;; *) args+=("$a") ;; esac; done
set -- ${args[@]+"${args[@]}"}
if [ "$scope" = user ]; then CTL="$HOME/.config/systemd/user.control"; UD="$HOME/.config/systemd/user"; else CTL="$FAKE/etc/systemd/system.control"; UD="$FAKE/etc/systemd/system"; fi
norm() {
    case "$1" in
        *G) echo $((${1%G} * 1073741824)) ;;
        *M) echo $((${1%M} * 1048576)) ;;
        *K) echo $((${1%K} * 1024)) ;;
        *) echo "$1" ;;
    esac
}
dropin_value() {
    local p="$2" f
    for f in "$UD/$1.d"/*.conf; do [ -f "$f" ] && sed -n "s/^$p=//p" "$f"; done | tail -n 1
}
t3_value() {
    local capped=0
    [ -e "$FAKE/warden-active" ] || { [ "$2" = MemoryLow ] && echo 0 || echo infinity; return; }
    [ -e "$HOME/.himmel/state/cgroup-warden.observe" ] || [ "${FAKE_WARDEN_NOCAP:-0}" = 1 ] || capped=1
    case "$1:$2:$capped" in
        t3code-claude-c1a1.scope:MemoryLow:*) echo 3221225472 ;;
        *:MemoryLow:*) echo 0 ;;
        t3code-claude-b2b2.scope:MemoryHigh:1) echo 6442450944 ;;
        t3code-claude-b2b2.scope:MemoryMax:1) echo 8589934592 ;;
        t3code-claude-b2b2.scope:MemorySwapMax:1) echo 2147483648 ;;
        *) echo infinity ;;
    esac
}
value() {
    local unit="$1" p="$2" f v
    case "$unit:$p" in
        t3code-*:Memory*) t3_value "$unit" "$p"; return ;;
        t3code-*:ControlGroup) echo "/t3/$unit"; return ;;
        himmel-cgroup-warden.service:ActiveState) if [ -e "$FAKE/warden-active" ]; then echo active; else echo inactive; fi; return ;;
    esac
    f="$CTL/$unit.d/50-$p.conf"
    if [ -f "$f" ]; then norm "$(sed -n "s/^$p=//p" "$f")"; return; fi
    if [ -f "$FAKE/run/$scope.$unit.$p" ]; then norm "$(cat "$FAKE/run/$scope.$unit.$p")"; return; fi
    if [ "${FAKE_STICKY:-0}" = 1 ] && [ -f "$FAKE/last/$scope.$unit.$p" ]; then norm "$(cat "$FAKE/last/$scope.$unit.$p")"; return; fi
    v="$(dropin_value "$unit" "$p")"
    if [ -n "$v" ]; then echo "$v"; return; fi
    case "$p" in Memory*) [ -f "$UD/$unit" ] && v="$(sed -n "s/^$p=//p" "$UD/$unit")" ;; esac
    if [ -n "$v" ]; then norm "$v"; return; fi
    case "$p" in
        MemoryLow) echo 0 ;;
        MemoryHigh | MemoryMax | MemorySwapMax) echo infinity ;;
        MemoryCurrent | MemorySwapCurrent) echo 0 ;;
        FragmentPath) echo "$UD/$unit" ;;
        MainPID) echo 4242 ;;
        NRestarts) echo 0 ;;
        OOMPolicy) echo "${FAKE_CRONIE_OOMPOLICY:-stop}" ;;
        Restart) echo "${FAKE_CRONIE_RESTART:-on-failure}" ;;
        RestartUSec) echo "${FAKE_CRONIE_RESTARTUSEC:-30s}" ;;
        KillMode) echo "${FAKE_CRONIE_KILLMODE:-process}" ;;
        DropInPaths) ls "$UD/$unit.d"/*.conf 2>/dev/null | sed "s#$FAKE##" | tr '\n' ' ' | sed 's/ $//'; [ -n "${FAKE_CRONIE_DROPIN:-}" ] && echo "$FAKE_CRONIE_DROPIN" ;;
        ActiveState) echo active ;;
        LoadState) echo loaded ;;
        *) echo ;;
    esac
}
cmd="${1:-}"
shift || true
case "$cmd" in
    --version) echo "systemd ${FAKE_SYSTEMD:-255 (255.4)}"; echo "+PAM +AUDIT" ;;
    set-property)
        runtime=0
        [ "${1:-}" = --runtime ] && { runtime=1; shift; }
        unit="$1"
        shift
        [ "${FAKE_SETPROP_FAIL:-}" != "$unit" ] || exit 1
        for kv in "$@"; do
            p="${kv%%=*}"
            v="${kv#*=}"
            mkdir -p "$FAKE/last" "$FAKE/run"
            if [ "$runtime" = 1 ]; then
                printf '%s' "$v" >"$FAKE/run/$scope.$unit.$p"
            else
                mkdir -p "$CTL/$unit.d"
                printf '[Service]\n%s=%s\n' "$p" "$v" >"$CTL/$unit.d/50-$p.conf"
                printf '%s' "$v" >"$FAKE/last/$scope.$unit.$p"
            fi
        done
        ;;
    show)
        units=()
        props=()
        valueonly=0
        while [ $# -gt 0 ]; do
            case "$1" in
                --value) valueonly=1 ;;
                -p) props+=("$2"); shift ;;
                *) units+=("$1") ;;
            esac
            shift
        done
        [ "${units[0]:-}" != 't3code-*.scope' ] || units=(t3code-claude-b2b2.scope t3code-claude-c1a1.scope)
        first=1
        for u in "${units[@]}"; do
            [ "$first" = 1 ] || echo
            first=0
            for p in "${props[@]}"; do
                if [ "$p" = Id ]; then echo "Id=$u"; continue; fi
                v="$(value "$u" "$p")"
                case "$p" in MainPID | NRestarts) case "$u" in *.service) ;; *) continue ;; esac ;; esac
                if [ "$valueonly" = 1 ]; then echo "$v"; else echo "$p=$v"; fi
            done
        done
        ;;
    cat)
        [ -f "$UD/$1" ] && exit 0
        [ "$1" = cronie.service ] && [ "${FAKE_CRONIE:-1}" = 1 ] && exit 0
        exit 1
        ;;
    is-system-running) echo running ;;
    enable | start)
        case "$*" in
            *himmel-cgroup-warden.service*)
                : >"$FAKE/warden-active"
                mkdir -p "$HOME/.himmel/state/cgroup-warden"
                printf '{\n  "t3code-claude-b2b2.scope": "worker",\n  "t3code-claude-c1a1.scope": "chief"\n}\n' >"$HOME/.himmel/state/cgroup-warden/classes.json"
                ;;
            *) mkdir -p "$HOME/.himmel" && echo '{"ts":"2026-01-01T00:00:00Z"}' | tee -a "$FAKE/history.expected" >>"$HOME/.himmel/cgroup-samples.jsonl" ;;
        esac
        ;;
    disable | stop) case "$*" in *himmel-cgroup-warden.service*) rm -f "$FAKE/warden-active" ;; esac ;;
    *) ;;
esac
exit 0
EOF
cat >"$FAKEBIN/sudo" <<'EOF'
#!/usr/bin/env bash
[ "${1:-}" = -n ] && shift
exec "$@"
EOF
{
printf '#!/usr/bin/env bash\nREAL_RM=%q\nREAL_MKDIR=%q\n' "$REAL_RM" "$REAL_MKDIR"
cat <<'EOF'
"$REAL_RM" "$@"
rc=$?
if [ "${FAKE_LEAK_EXTRA:-0}" = 1 ]; then
    "$REAL_MKDIR" -p "$HOME/.config/systemd/user.control/stray.d"
    echo '[Service]' >"$HOME/.config/systemd/user.control/stray.d/50-MemoryHigh.conf"
fi
exit "$rc"
EOF
} >"$FAKEBIN/rm"
cat >"$FAKEBIN/systemd-run" <<'EOF'
#!/usr/bin/env bash
for a in "$@"; do
    case "$a" in
        --unit=t3code-*) mkdir -p "$FAKE/sys/fs/cgroup/t3/${a#--unit=}" && echo 100 >"$FAKE/sys/fs/cgroup/t3/${a#--unit=}/cgroup.procs" ;;
    esac
done
exit 0
EOF
printf '#!/usr/bin/env bash\nexit 0\n' >"$FAKEBIN/sleep"
cat >"$FAKEBIN/loginctl" <<'EOF'
#!/usr/bin/env bash
echo yes
EOF
cat >"$FAKEBIN/findmnt" <<'EOF'
#!/usr/bin/env bash
echo rw,nosuid,nodev,noexec,relatime,nsdelegate,memory_recursiveprot
EOF
for n in sudo systemctl systemd-run; do
    printf '#!/usr/bin/env bash\necho "host-call %s $*" >>"%s/host-calls.log"\nexit 99\n' "$n" "$TMP" >"$HOSTBIN/$n"
done
printf '#!/usr/bin/env bash\necho "$*" >>"%s/node-calls.log"\nexec "%s" "$@"\n' "$TMP" "$REAL_NODE" >"$HOSTBIN/node"
printf '#!/usr/bin/env bash\ncase "$1" in list) printf "\\"himmel-ar-1\\" {a}\\n\\"ubuntu_new\\" {b}\\n\\"himmel-notpool\\" {c}\\n" ;; esac\n' >"$TMP/vbox-stub.sh"
printf '#!/usr/bin/env bash\nexit 0\n' >"$TMP/lease-stub.sh"
chmod +x "$FAKEBIN"/* "$HOSTBIN"/* "$TMP/vbox-stub.sh" "$TMP/lease-stub.sh"

cat >"$TMP/stubs.sh" <<'EOF'
ev() { echo "$*" >>"$TEST_EVENTS"; }
load_vm_clone() { ev load; }
vm_conn() { :; }
mux_reset() { :; }
vbox_py() { ev poweroff; }
vm_restore() {
    ev "restore $1"
    [ "${STUB_RESTORE_FAIL:-0}" != 1 ] || [ "$(grep -c '^restore' "$TEST_EVENTS")" -lt 2 ]
}
vm_boot() { ev boot; }
be_acquire() { ev acquire; BE="$1"; VM="${STUB_VM:-himmel-ar-1}"; return "${STUB_ACQUIRE_RC:-0}"; }
be_release() { ev release; LEASED=0; }
lease() { ev "lease $*"; }
extract_tree() { printf 'extract-tree %s %s\n' "$1" "$2" >>"$TEST_VEXEC_LOG"; mktemp -d "$TMPDIR/tree.XXXXXX"; }
guest_tree_set() { GUEST_TREE="$REPO_ROOT"; }
stage_tree_run() { printf 'stage-tree %s\n' "$1" >>"$TEST_VEXEC_LOG"; }
vexec() {
    printf '%s\n' "$1" >>"$TEST_VEXEC_LOG"
    [ "${STUB_VEXEC_FAIL:-0}" != 1 ] || return 255
    local cmd
    cmd="$(printf '%s' "$1" | sed -e "s#/etc/#$FAKE/etc/#g" -e "s#/var/lib/himmel-rehearsal#$FAKE/var/lib/himmel-rehearsal#g" -e "s#/sys/fs/cgroup\$cg#$FAKE/sys/fs/cgroup\$cg#g")"
    env -u XDG_CONFIG_HOME FAKE="$FAKE" HOME="$FAKE/home" PATH="$FAKEBIN:$PATH" bash -c "$cmd"
}
EOF

CASE=0
RC=0
OUT=""
EVENTS=""
VEXECLOG=""
RECORD_DIR=""

new_case() {
    CASE=$((CASE + 1))
    export FAKE="$TMP/guest-$CASE"
    mkdir -p "$FAKE/home" "$FAKE/etc/systemd/system" "$FAKE/var/lib" "$FAKE/last" "$FAKE/run" "$TMP/home-$CASE" "$TMP/scratch"
    printf 'ID=%s\n' "${FAKE_OS_ID:-arch}" >"$FAKE/etc/os-release"
    if [ "${PREPLANT:-0}" = 1 ]; then
        mkdir -p "$FAKE/etc/systemd/system.control/user.slice.d"
        printf '[Slice]\nMemoryLow=3G\n' >"$FAKE/etc/systemd/system.control/user.slice.d/50-MemoryLow.conf"
    fi
    EVENTS="$TMP/events-$CASE.log"
    VEXECLOG="$TMP/vexec-$CASE.log"
    : >"$EVENTS"
    : >"$VEXECLOG"
    RECORD_DIR="$TMP/home-$CASE/.himmel/state/cgroup-rehearsal"
    rm -f "$TMP/host-calls.log" "$TMP/node-calls.log"
}

run_harness() {
    new_case
    OUT="$(
        FAKEBIN="$FAKEBIN" TEST_EVENTS="$EVENTS" TEST_VEXEC_LOG="$VEXECLOG" HOME="$TMP/home-$CASE" TMPDIR="$TMP/scratch" \
            HIMMEL_VERIFY_VBOX="$TMP/vbox-stub.sh" HIMMEL_VERIFY_LEASE="$TMP/lease-stub.sh" VBOXMANAGE_PATH=/bin/false \
            HIMMEL_VM_AR_LOCK_DIR="$TMP" HIMMEL_CGROUP_STATE_DIR='' PATH="$HOSTBIN:$PATH" \
            bash -c '. "$1"; . "$2"; shift 2; rehearse_main "$@"' _ "$HARNESS" "$TMP/stubs.sh" "$@" 2>&1 # read-sink-ok: sources the harness under test and the stubs this suite wrote
    )"
    RC=$?
}

events_are() { [ "$(grep -v -e '^lease' -e '^load$' -e '^poweroff$' -e '^boot$' "$EVENTS" | tr '\n' ',')" = "$1" ]; }
has_record() { [ -s "$RECORD_DIR/stage-$1.json" ]; }
no_record() { ! has_record "$1"; }
out_has() { grep -q -- "$1" <<<"$OUT"; }
log_line() { grep -n -m1 -F -- "$1" "$VEXECLOG" | cut -d: -f1; }
staged_before_use() {
    local staged used
    staged="$(log_line "stage-tree $TMP/scratch/tree.")"
    used="$(log_line "$REPO_ROOT/scripts/")"
    [ -n "$staged" ] && [ -n "$used" ] && [ "$staged" -lt "$used" ]
}

run_harness --stage 1a
check "a clean stage exits 0 and writes a record" test "$RC" -eq 0
check "a clean stage gives the stage-1a record" has_record 1a
check "the record has the rule 8.1 fields" jq -e '.stage == "1a" and (.shape_sha | length == 64) and .vm == "himmel-ar-1" and (.systemd_version | length > 0) and .forward_ok == true and .rollback_ok == true and .leftover_files == []' "$RECORD_DIR/stage-1a.json"
check "the lease order is acquire, restore, restore, release" events_are "acquire,restore suite-ready-v4,restore suite-ready-v4,release,"
check "himmelctl cgroup print accepts the record the harness wrote" env HOME="$TMP/home-$CASE" HIMMEL_CGROUP_STATE_DIR="" "$REAL_NODE" "$REPO_ROOT/scripts/himmelctl/bin.js" cgroup print --stage 1a
check "no host sudo, systemctl or systemd-run ran" test ! -e "$TMP/host-calls.log"
check "the guest marker is written on the clone" grep -q 'var/lib/himmel-rehearsal/guest' "$VEXECLOG"
check "the rollback compare is a real check --rollback run" grep -q 'cgroup check --stage 1a --step OP-1 --rollback' "$TMP/node-calls.log"
check "the forward pass check runs too" grep -q 'cgroup check --stage 1a --step OP-2' "$TMP/node-calls.log"
check "a second forward run and rollback follow the first" test "$(grep -c 'cgroup check --stage 1a --step OP-1 --rollback' "$TMP/node-calls.log")" -eq 2
check "stage 1a runs precheck before it arms enforce" grep -q 'cgroup precheck --stage 1a --profile vm himmel-batch.slice && .*cgroup-units.sh arm --enforce' "$VEXECLOG"
check "stage 1a rolls the sampler back" grep -q 'disable --now himmel-cgroup-sampler.service' "$VEXECLOG"
check "the sampler rollback leaves the history byte for byte" cmp "$FAKE/history.expected" "$FAKE/home/.himmel/cgroup-samples.jsonl"
check "the checkout is extracted at HEAD" grep -qxF "extract-tree $REPO_ROOT HEAD" "$VEXECLOG"
check "the extracted checkout is staged before a guest command uses it" staged_before_use
check "and no unit file or observe or off file" test -z "$(find "$FAKE/home/.config/systemd/user" "$FAKE/home/.himmel/state" \( -name 'himmel*' -o -name 'cgroup-run.*' \) 2>/dev/null)"

FAKE_LEAK_EXTRA=1 run_harness --stage 1a
check "a rollback that leaves a drop-in exits 1" test "$RC" -eq 1
check "a leftover drop-in gives no record" no_record 1a
check "the leftover file is named" out_has 'stray.d/50-MemoryHigh.conf'
check "release runs after a failed run" events_are "acquire,restore suite-ready-v4,restore suite-ready-v4,release,"

FAKE_STICKY=1 run_harness --stage 1a
check "a value left changed after rollback exits 1" test "$RC" -eq 1
check "a changed value gives no record" no_record 1a
check "the FAIL line names the unit, property, want and got" out_has 'FAIL user.slice MemoryLow 0 '

STUB_VEXEC_FAIL=1 run_harness --stage 1a
check "a guest that cannot be reached exits 4" test "$RC" -eq 4
check "setup failure still restores and releases" events_are "acquire,restore suite-ready-v4,restore suite-ready-v4,release,"
check "setup failure leaves no record" no_record 1a

STUB_VM=himmel-notpool run_harness --stage 1a
check "a target that is not a pool member is refused" test "$RC" -eq 3
check "the refusal names the target" out_has 'himmel-notpool'
check "a refused target runs nothing in the guest" test ! -s "$VEXECLOG"
check "a refused target is released" events_are "acquire,release,"
check "a refused target leaves no record" no_record 1a

run_harness --stage 1a --vm ubuntu_new
check "ubuntu_new is refused before any lease" test "$RC" -eq 3
check "no lease was taken for ubuntu_new" events_are ""

run_harness --stage 1a --vm himmel-notpool
check "--vm outside the pool is refused before any lease" test "$RC" -eq 3
check "no lease was taken for a non-pool --vm" events_are ""

run_harness --stage 9
check "an unknown stage is a usage error" test "$RC" -eq 2
check "an unknown stage takes no lease" events_are ""

jq '.templates["1b"].steps = []' "$REPO_ROOT/scripts/station-ops/cgroup/values.json" >"$TMP/nosteps.json"
HIMMEL_CGROUP_VALUES="$TMP/nosteps.json" run_harness --stage 1b
check "a stage with no steps is refused" test "$RC" -eq 1
check "a stage with no steps takes no lease" events_are ""

run_harness --stage 1b
check "stage 1b exits 0 and writes a record" test "$RC" -eq 0
check "the stage-1b record says the rollback held" jq -e '.rollback_ok == true and .forward_ok == true and .leftover_files == []' "$RECORD_DIR/stage-1b.json"
check "stage 1b starts its stand-in T3 scopes under a per-home slice" grep -q 'slice=app-t3code-agents-aa11.slice --unit=t3code-claude-c1a1.scope' "$VEXECLOG"
check "stage 1b serves a fixture fleet" grep -q 'unit=himmel-rehearse-fleet' "$VEXECLOG"
check "stage 1b runs the OP-3e pass check" grep -q 'cgroup check --stage 1b --step OP-3e --profile vm' "$TMP/node-calls.log"
check "stage 1b rolls back with reset on the guest" grep -q 'cgroup reset' "$VEXECLOG"
check "stage 1b leaves no observe file" test ! -e "$FAKE/home/.himmel/state/cgroup-warden.observe"
check "stage 1b leaves no warden unit" test ! -e "$FAKE/home/.config/systemd/user/himmel-cgroup-warden.service"

FAKE_WARDEN_NOCAP=1 run_harness --stage 1b
check "a warden that caps nothing fails stage 1b" test "$RC" -eq 1
check "the failure names the uncapped worker" out_has 'FAIL t3code-claude-b2b2.scope MemoryMax'
check "an uncapped worker gives no record" no_record 1b

run_harness --selftest
check "the selftest exits 0" test "$RC" -eq 0
check "the selftest writes its record" has_record selftest
check "the selftest prints the probe" out_has 'systemd_version='
check "the probe prints the cgroup2 mount options" out_has 'cgroup2_options=.*memory_recursiveprot'
check "the selftest record holds the probe" jq -e '.probe.kernel != null and .probe.systemd_version != null' "$RECORD_DIR/stage-selftest.json"
check "the selftest installs and removes its probe units" grep -q 'himmel-rehearse-probe' "$VEXECLOG"
check "no selftest probe file is left in the guest" test -z "$(find "$FAKE/home/.config/systemd/user" "$FAKE/etc/systemd/system" -name 'himmel-rehearse-probe*' 2>/dev/null)"

run_harness --selftest --fault leftover
check "the leftover fault is detected: exit 0, no record" test "$RC" -eq 0
check "the leftover fault leaves no record" no_record selftest
check "the leftover fault says so" out_has 'FAULT DETECTED'

run_harness --selftest --fault value
check "the value fault is detected: exit 0, no record" test "$RC" -eq 0
check "the value fault leaves no record" no_record selftest

VALUES_BEFORE="$(cksum <"$REPO_ROOT/scripts/station-ops/cgroup/values.json")"
run_harness --selftest --fault template
check "the template fault is detected: exit 0, no record" test "$RC" -eq 0
check "the template fault leaves no record" no_record selftest
check "the template fault is caught by the shape check" out_has 'shape'
check "the repo values file is untouched by the template fault" test "$VALUES_BEFORE" = "$(cksum <"$REPO_ROOT/scripts/station-ops/cgroup/values.json")"

run_harness --selftest --fault bogus
check "an unknown fault is a usage error" test "$RC" -eq 2

new_case
check "the pressure guard refuses when the guest marker is absent" bash -c '! HIMMEL_REHEARSE_MARKER="$1/none" bash "$2" --pressure-guard' _ "$TMP" "$HARNESS"
GUARD_OUT="$(HIMMEL_REHEARSE_MARKER="$TMP/none" bash "$HARNESS" --pressure-guard 2>&1)"
check "the refusal says it will not allocate" grep -q "REFUSED: no guest marker" <<<"$GUARD_OUT"
mkdir -p "$TMP/marker" && echo "himmel-rehearsal guest" >"$TMP/marker/guest"
check "the pressure guard passes with the marker" env HIMMEL_REHEARSE_MARKER="$TMP/marker/guest" bash "$HARNESS" --pressure-guard

mkdir -p "$TMP/junk" && echo "stale" >"$TMP/junk/guest"
check "the junk marker exists" test -s "$TMP/junk/guest"
JUNK_OUT="$(HIMMEL_REHEARSE_MARKER="$TMP/junk/guest" bash "$HARNESS" --pressure-guard 2>&1)"
JUNK_RC=$?
check "the pressure guard refuses a marker that is not the harness's" test "$JUNK_RC" -eq 1
check "the refusal names the marker" grep -q "REFUSED: no guest marker $TMP/junk/guest" <<<"$JUNK_OUT"

FAKE_STICKY=1 run_harness --selftest --fault template
check "an unrelated failure is not read as the fault being caught" test "$RC" -eq 1
check "the missed fault says so" out_has 'FAULT MISSED'

run_harness --stage 1a --vm
check "--vm without a value is a usage error" test "$RC" -eq 2
check "--vm without a value takes no lease" events_are ""

PREPLANT=1 run_harness --stage 1a
check "an override file already on the clone stops the forward step" test "$RC" -eq 1
check "an existing override gives no record" no_record 1a
check "the existing override is left as it was, never rolled back" grep -q 'MemoryLow=3G' "$FAKE/etc/systemd/system.control/user.slice.d/50-MemoryLow.conf"

STUB_RESTORE_FAIL=1 run_harness --stage 1a
check "a failed final restore exits 4" test "$RC" -eq 4
check "a failed final restore leaves no record" no_record 1a
check "a failed final restore still releases the lease" events_are "acquire,restore suite-ready-v4,restore suite-ready-v4,restore suite-ready-v4,release,"

FAKE_SETPROP_FAIL="user-$(id -u).slice" run_harness --stage 1a
check "a forward chain that fails half way exits 1" test "$RC" -eq 1
check "a half-applied step is still rolled back" test ! -e "$FAKE/etc/systemd/system.control/user.slice.d/50-MemoryLow.conf"
check "a half-applied step's rollback runs to the end, so systemd is reloaded" test "$(grep -c 'rollback commands failed' <<<"$OUT")" -eq 0
check "a half-applied step gives no record" no_record 1a

FAKE_OS_ID=ubuntu run_harness --stage 2
check "stage 2 refuses a non-Arch member" test "$RC" -eq 1
check "the refusal says Arch" out_has 'Arch'
check "stage 2 on a non-Arch member leaves no record" no_record 2

for pair in OOMPolicy:FAKE_CRONIE_OOMPOLICY=continue Restart:FAKE_CRONIE_RESTART=always RestartUSec:FAKE_CRONIE_RESTARTUSEC=5s KillMode:FAKE_CRONIE_KILLMODE=control-group DropInPaths:FAKE_CRONIE_DROPIN=/etc/systemd/system/cronie.service.d/x.conf; do
    setting="${pair%%:*}"
    assign="${pair#*:}"
    (export "${assign?}"; run_harness --stage 2; echo "$RC" >"$TMP/rc"; printf '%s' "$OUT" >"$TMP/out"; ls "$RECORD_DIR" 2>/dev/null >"$TMP/rec")
    check "stage 2 refuses a cronie.service whose $setting differs" test "$(cat "$TMP/rc")" -eq 1
    check "the $setting refusal names the setting" grep -q "cronie.service $setting" "$TMP/out"
    check "a $setting mismatch leaves no record" test ! -s "$TMP/rec"
done

run_harness --stage 2
check "stage 2 on a matching Arch member exits 0" test "$RC" -eq 0
check "the stage-2 record holds the cronie settings" jq -e '.cronie.OOMPolicy == "stop" and .cronie.Restart == "on-failure" and .cronie.RestartUSec == "30s" and .cronie.KillMode == "process" and .cronie.DropInPaths == ""' "$RECORD_DIR/stage-2.json"
check "the stage-2 record holds systemd_version" jq -e '.systemd_version | length > 0' "$RECORD_DIR/stage-2.json"

run_harness
check "no arguments is a usage error" test "$RC" -eq 2

printf '\n%s failure(s)\n' "$FAILS"
[ "$FAILS" -eq 0 ]
