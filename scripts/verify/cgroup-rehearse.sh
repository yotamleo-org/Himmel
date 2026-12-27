#!/usr/bin/env bash
# standalone-cli: operator — rehearse a cgroup stage and its rollback on a leased pool clone before any station step
# cgroup-rehearse.sh - leases a pool clone through t3-lifecycle-vm.sh (never picks a VM itself), runs one stage template forward, back, forward, back with the vm profile, compares every step with himmelctl cgroup check, and writes ~/.himmel/state/cgroup-rehearsal/stage-<n>.json only when every check held and no file was left behind.
# Usage: cgroup-rehearse.sh --stage <1a|1b|2|3|1a-suite> | --selftest [--vm NAME] [--fault leftover|value|template] | --pressure-guard | Exit: 0 record written (with --fault: the fault was caught and no record written); 1 a check failed or a refusal (a stage with no steps, stage 2 on a non-Arch member or a cronie.service that differs from the station's), no record; 2 usage or an unknown stage; 3 no pool member or a target that is not a leased pool member; 4 setup failed. Sudo runs only inside the clone, through vexec.
set -uo pipefail

rh_marker() { printf '%s' "${HIMMEL_REHEARSE_MARKER:-/var/lib/himmel-rehearsal/guest}"; }

pressure_guard() {
    local m
    m="$(rh_marker)"
    { [ -s "$m" ] && grep -q '^himmel-rehearsal guest' "$m"; } || { printf 'REFUSED: no guest marker %s: a pressure script allocates only on a leased rehearsal clone\n' "$m" >&2; return 1; }
}

if [ "${BASH_SOURCE[0]}" = "$0" ] && [ "${1:-}" = --pressure-guard ]; then pressure_guard; exit $?; fi

RH_HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=t3-lifecycle-vm.sh
. "$RH_HERE/t3-lifecycle-vm.sh"

RH_WORK=""
RH_DEFAULT_VALUES="$REPO_ROOT/scripts/station-ops/cgroup/values.json"

rh_say() { printf 'cgroup-rehearse: %s\n' "$*" >&2; }
rh_ctl() { node "$REPO_ROOT/scripts/himmelctl/bin.js" cgroup "$@"; }

rh_scan_script() {
    cat <<'EOF'
list="$(
    for d in "$HOME/.config/systemd/user" "$HOME/.config/systemd/user.control" /etc/systemd/system.control; do
        [ -d "$d" ] || continue
        find "$d" -type f || exit 1
    done
    find /etc/systemd/system -mindepth 2 -path '*.d/*' -type f || exit 1
)" || exit 1
printf '%s\n' "$list" | sed '/^$/d' | sort -u
EOF
}

rh_probe_script() {
    cat <<'EOF'
uid="$(id -u)"
echo "systemd_full=$(systemctl --version | head -n 1)"
echo "systemd_version=$(systemctl --version | sed -n '1s/^systemd \([0-9][0-9]*\).*/\1/p')"
echo "kernel=$(uname -r)"
echo "os_id=$(. /etc/os-release && echo "$ID")"
echo "cgroup2_options=$(findmnt -no OPTIONS /sys/fs/cgroup 2>/dev/null || echo unknown)"
echo "user_delegation=$(cat "/sys/fs/cgroup/user.slice/user-$uid.slice/user@$uid.service/cgroup.controllers" 2>/dev/null || echo unknown)"
echo "linger=$(loginctl show-user "$(id -un)" -p Linger --value 2>/dev/null || echo unknown)"
if [ -S "${XDG_RUNTIME_DIR:-/run/user/$uid}/bus" ]; then echo "user_bus=yes"; else echo "user_bus=no"; fi
systemd-run --user --quiet --scope --unit=himmel-rehearse-scope -p BindsTo=basic.target -p OOMPolicy=continue -p TimeoutStopSec=5s -p MemorySwapMax=64M sleep 30 >/dev/null 2>&1 &
sleep 2
for p in BindsTo OOMPolicy TimeoutStopSec MemorySwapMax; do
    echo "scope_$p=$(systemctl --user show himmel-rehearse-scope.scope -p "${p/TimeoutStopSec/TimeoutStopUSec}" --value 2>/dev/null)"
done
systemctl --user stop himmel-rehearse-scope.scope >/dev/null 2>&1
wait
if [ "$(systemctl show cronie.service -p LoadState --value 2>/dev/null)" = loaded ]; then
    for p in OOMPolicy Restart RestartUSec KillMode DropInPaths; do
        echo "cronie_$p=$(systemctl show cronie.service -p "$p" --value)"
    done
fi
true
EOF
}

rh_plan_field() { jq -r "$1" "$RH_WORK/plan.json"; }

rh_final_restore() {
    mux_reset
    vbox_py 'vbox.power_off(sys.argv[1], graceful=False)' "$VM" >/dev/null 2>&1
    vm_restore "$BASE_SNAPSHOT" >/dev/null 2>&1
}

rh_cleanup() {
    local rc=$?
    if [ -n "$VM" ] && [ "${RH_UP:-0}" = 1 ]; then
        if ! rh_final_restore; then
            rh_say "WARNING: restoring $VM to $BASE_SNAPSHOT failed: no record is kept for a run that could not reset its clone"
            rh_ctl record --stage "$RH_STAGE" --clear
            [ "$rc" -ne 0 ] || rc=4
        fi
    fi
    [ "${RH_ACQUIRED:-0}" != 1 ] || be_release
    [ -z "$RH_WORK" ] || rm -rf "$RH_WORK"
    exit "$rc"
}

rh_bring_up() {
    load_vm_clone || return 4
    CLONE_NAME="$VM"
    export CLONE_NAME
    vm_conn
    # shellcheck disable=SC2034
    LEASED=1
    RH_UP=1
    lx_up "$BASE_SNAPSHOT" || return 4
    lease take "$VM" >/dev/null || return 3
}

rh_in_pool() { grep -qx "$1" <<<"$(pool_names)"; }

rh_assert_pool_member() {
    rh_in_pool "$VM" && return 0
    rh_say "REFUSED: $VM is not a pool member (himmel-ar-N or a declared Arch pool VM): the harness runs only on a leased pool clone"
    return 3
}

rh_stage_tree() {
    local tree rc=0
    tree="$(extract_tree "$REPO_ROOT" HEAD)" || return 1
    { guest_tree_set && stage_tree_run "$tree"; } || rc=1
    rm -rf "$tree"
    [ "$rc" -eq 0 ] || return 1
    HIMMEL_CGROUP_VALUES="$RH_SNAP" rh_ctl plan --stage "$STAGE" --profile vm --uid "$GUEST_UID" --root "$GUEST_TREE" >"$RH_WORK/plan.json" || return 1
    # shellcheck disable=SC2016
    vexec "$(printf 'mkdir -p "$HOME/himmel_tmp" && cat >"$HOME/himmel_tmp/units-vm.json" <<%s\n%s\nRH_UNITS\n' "'RH_UNITS'" "$(jq -c .units_values "$RH_WORK/plan.json")")"
}

rh_show_to() {
    local out="$1" i="$2"
    vexec "$(jq -r ".steps[$i].show" "$RH_WORK/plan.json")" >"$out" 2>/dev/null
}

# shellcheck disable=SC2016  # the guest expands these, not this shell
rh_t3_script() {
    jq -r '.standins[] | select(.kind == "t3-scope") | "\(.unit) \(.home) \(.thread) \(.role)"' "$RH_WORK/plan.json" >"$RH_WORK/t3.txt" || return 1
    cat <<'EOF'
set -e
mkdir -p "$HOME/himmel_tmp" "$HOME/.himmel/state"
[ -e "$HOME/.himmel/state/ui-token" ] || (umask 077; printf '%064d\n' 0 >"$HOME/.himmel/state/ui-token")
nodes="" threads=""
EOF
    local unit home thread role parent
    while read -r unit home thread role; do
        parent=null
        [ "$role" = chief ] || parent='"rh-chief"'
        printf 'setsid nohup systemd-run --user --quiet --scope --slice=app-t3code-agents-%s.slice --unit=%s sleep infinity >/dev/null 2>&1 </dev/null &\n' "$home" "$unit"
        printf 'sleep 2\ncg="$(systemctl --user show -p ControlGroup --value %s)"\npids="$(tr "\\n" "," <"/sys/fs/cgroup$cg/cgroup.procs")"\n' "$unit"
        printf 'nodes="$nodes${nodes:+,}{\\"threadId\\":\\"%s\\",\\"parent\\":%s,\\"role\\":\\"%s\\"}"\n' "$thread" "${parent//\"/\\\"}" "$role"
        printf 'threads="$threads${threads:+,}{\\"threadId\\":\\"%s\\",\\"pids\\":[${pids%%,}]}"\n' "$thread"
    done <"$RH_WORK/t3.txt"
    cat <<'EOF'
printf '{"t3Tree":{"nodes":[%s]},"t3Threads":[%s]}\n' "$nodes" "$threads" >"$HOME/himmel_tmp/rh-fleet.json"
printf 'Bun.serve({hostname:"127.0.0.1",port:47391,fetch:()=>new Response(Bun.file(`${process.env.HOME}/himmel_tmp/rh-fleet.json`))});\n' >"$HOME/himmel_tmp/rh-fleet.ts"
systemd-run --user --quiet --unit=himmel-rehearse-fleet "$(command -v bun || echo "$HOME/.bun/bin/bun")" "$HOME/himmel_tmp/rh-fleet.ts"
EOF
}

rh_install_standins() {
    local n i unit scope body
    n="$(jq '.standins | length' "$RH_WORK/plan.json")"
    if [ "$(jq '[.standins[] | select(.kind == "t3-scope")] | length' "$RH_WORK/plan.json")" -gt 0 ]; then
        body="$(rh_t3_script)" || return 1
        RH_STANDINS+=("user:himmel-rehearse-fleet.service")
        for unit in $(rh_plan_field '.standins[] | select(.kind == "t3-scope") | .unit'); do RH_STANDINS+=("user:$unit"); done
        vexec "$body" || return 1
    fi
    for ((i = 0; i < n; i++)); do
        [ "$(rh_plan_field ".standins[$i].kind // empty")" != t3-scope ] || continue
        unit="$(rh_plan_field ".standins[$i].unit")"
        scope="$(rh_plan_field ".standins[$i].scope")"
        if [ "$scope" = user ]; then
            vexec "systemctl --user cat $unit >/dev/null 2>&1" && continue
            body="mkdir -p \"\$HOME/.config/systemd/user\" && printf '[Service]\\nExecStart=/bin/sleep infinity\\n' >\"\$HOME/.config/systemd/user/$unit\" && systemctl --user daemon-reload && systemctl --user start $unit"
        else
            vexec "systemctl cat $unit >/dev/null 2>&1" && continue
            body="printf '[Service]\\nExecStart=/bin/sleep infinity\\n' | sudo install -D -m 0644 /dev/stdin /etc/systemd/system/$unit && sudo systemctl daemon-reload && sudo systemctl start $unit"
        fi
        vexec "$body" || return 1
        RH_STANDINS+=("$scope:$unit")
    done
}

rh_remove_standins() {
    local e scope unit bad=0
    for e in ${RH_STANDINS[@]+"${RH_STANDINS[@]}"}; do
        scope="${e%%:*}"
        unit="${e#*:}"
        if [ "$scope" = user ]; then
            vexec "s=0; systemctl --user stop $unit || s=1; rm -f \"\$HOME/.config/systemd/user/$unit\" && systemctl --user daemon-reload && [ \"\$s\" = 0 ]" >/dev/null 2>&1 || bad=1
        else
            vexec "s=0; sudo systemctl stop $unit || s=1; sudo rm -f /etc/systemd/system/$unit && sudo systemctl daemon-reload && [ \"\$s\" = 0 ]" >/dev/null 2>&1 || bad=1
        fi
    done
    RH_STANDINS=()
    return "$bad"
}

rh_fault() {
    local kind="$1" unit prop scope
    case "$kind" in
        leftover)
            # shellcheck disable=SC2016
            vexec 'mkdir -p "$HOME/.config/systemd/user.control/himmel-rehearse-fault.d" && printf "[Service]\nMemoryHigh=1G\n" >"$HOME/.config/systemd/user.control/himmel-rehearse-fault.d/50-MemoryHigh.conf"' && RH_FAULT_APPLIED=1
            ;;
        value)
            unit="$(rh_plan_field '.steps[0].units[0]')"
            prop="$(rh_plan_field ".steps[0].props[\"$unit\"] | keys[0]")"
            scope="$(rh_plan_field '.steps[0].scope')"
            vexec "$(if [ "$scope" = user ]; then echo 'systemctl --user'; else echo 'sudo systemctl'; fi) set-property --runtime $unit $prop=7M" && RH_FAULT_APPLIED=1
            ;;
        template)
            jq --arg s "$STAGE" '.templates[$s].steps[0].units += ["himmel-edited.slice"]' "$RH_SRC" >"$RH_SRC.tmp" && mv "$RH_SRC.tmp" "$RH_SRC" && RH_FAULT_APPLIED=1
            ;;
    esac
}

rh_pass() {
    local pass="$1" nsteps i op rc=0 faulted=0
    local -a applied=()
    nsteps="$(jq '.steps | length' "$RH_WORK/plan.json")"
    for ((i = 0; i < nsteps; i++)); do
        op="$(rh_plan_field ".steps[$i].op")"
        rh_show_to "$RH_WORK/show.txt" "$i" || return 4
        HIMMEL_CGROUP_VALUES="$RH_SNAP" rh_ctl capture --stage "$STAGE" --step "$op" --profile vm --uid "$GUEST_UID" --show-from "$RH_WORK/show.txt" >/dev/null || return 4
        if ! vexec "$(rh_plan_field ".steps[$i].guard")"; then
            rh_say "FAIL pass $pass $op: an override file already exists on $VM; the step was not run and is not rolled back"
            FORWARD_OK=false
            rc=1
            continue
        fi
        applied[i]=1
        vexec "$(rh_plan_field ".steps[$i].forward | join(\" && \")")" || { rh_say "FAIL pass $pass $op: forward commands failed"; FORWARD_OK=false; rc=1; }
        rh_show_to "$RH_WORK/show.txt" "$i" || return 4
        if ! HIMMEL_CGROUP_VALUES="$RH_SNAP" rh_ctl check --stage "$STAGE" --step "$op" --profile vm --uid "$GUEST_UID" --show-from "$RH_WORK/show.txt"; then
            rh_say "FAIL pass $pass $op: forward check"
            FORWARD_OK=false
            rc=1
        fi
    done
    for ((i = nsteps - 1; i >= 0; i--)); do
        op="$(rh_plan_field ".steps[$i].op")"
        [ "${applied[$i]:-0}" = 1 ] || { rh_say "pass $pass $op: forward did not run, so its rollback is skipped"; continue; }
        vexec "$(rh_plan_field "(.steps[$i].rollback + (.steps[$i].abandon // [])) | join(\" && \")")" || { rh_say "FAIL pass $pass $op: rollback commands failed"; ROLLBACK_OK=false; rc=1; }
        if [ "$pass" = 1 ] && [ "$i" -eq 0 ] && [ "$faulted" = 0 ] && { [ "$FAULT" = value ]; }; then rh_fault value; faulted=1; fi
        rh_show_to "$RH_WORK/show.txt" "$i" || return 4
        if ! HIMMEL_CGROUP_VALUES="$RH_SNAP" rh_ctl check --stage "$STAGE" --step "$op" --rollback --profile vm --uid "$GUEST_UID" --show-from "$RH_WORK/show.txt"; then
            rh_say "FAIL pass $pass $op: rollback check"
            ROLLBACK_OK=false
            rc=1
        fi
    done
    if [ "$pass" = 1 ] && [ "$FAULT" = leftover ]; then rh_fault leftover; fi
    vexec "$(rh_scan_script)" >"$RH_WORK/after.txt" 2>/dev/null || return 4
    comm -13 "$RH_WORK/before.txt" "$RH_WORK/after.txt" >>"$RH_WORK/leftover.txt"
    return "$rc"
}

rh_stage2_gate() {
    local want got s os_id
    os_id="$(grep '^os_id=' "$RH_WORK/probe.txt" | cut -d= -f2-)"
    want="$(rh_plan_field '.requires.os_id // empty')"
    if [ -n "$want" ] && [ "$os_id" != "$want" ]; then
        rh_say "REFUSED: stage $STAGE needs an Arch member (the stage reads the station's systemd 262 behaviour); $VM is $os_id"
        return 1
    fi
    for s in $(rh_plan_field '.requires.cronie // {} | keys[]'); do
        want="$(rh_plan_field ".requires.cronie.$s")"
        got="$(grep "^cronie_$s=" "$RH_WORK/probe.txt" | cut -d= -f2-)"
        if ! grep -q '^cronie_OOMPolicy=' "$RH_WORK/probe.txt"; then
            rh_say "REFUSED: $VM has no cronie.service: stage $STAGE rehearses on a clone holding the station's cronie.service"
            return 1
        fi
        if [ "$got" != "$want" ]; then
            rh_say "REFUSED: cronie.service $s is '$got' on $VM, the station has '$want'"
            return 1
        fi
    done
}

rehearse_run() {
    local rc=0 start_sha end_rc pass
    FORWARD_OK=true ROLLBACK_OK=true
    RH_STANDINS=()
    RH_LEFTOVER_SEEN=0
    RH_RECORD_REFUSED=0
    RH_FAULT_APPLIED=0
    RH_STAGE="$STAGE"
    RH_ACQUIRED=0
    RH_UP=0
    trap rh_cleanup EXIT
    trap 'exit 143' HUP INT TERM
    mkdir -p "${TMPDIR:-$HOME/himmel_tmp}" || return 4
    RH_WORK="$(TMPDIR="${TMPDIR:-$HOME/himmel_tmp}" tmpdir)" || return 4
    export HIMMEL_CGROUP_CAPTURE_DIR="$RH_WORK/captures"
    RH_SRC="${HIMMEL_CGROUP_VALUES:-$RH_DEFAULT_VALUES}"
    if [ "$FAULT" = template ]; then
        cp "$RH_SRC" "$RH_WORK/values.src.json" && RH_SRC="$RH_WORK/values.src.json" || return 4
    fi
    export HIMMEL_CGROUP_VALUES="$RH_SRC"
    RH_SNAP="$RH_WORK/values.snapshot.json"
    cp "$RH_SRC" "$RH_SNAP" || return 4
    rh_ctl plan --stage "$STAGE" --profile vm --uid 0 >"$RH_WORK/plan.json" 2>"$RH_WORK/plan.err" || { cat "$RH_WORK/plan.err" >&2; rh_say "no rehearsal template for stage $STAGE"; return 2; }
    [ "$(jq '.steps | length' "$RH_WORK/plan.json")" -gt 0 ] || { rh_say "REFUSED: stage $STAGE has no steps: nothing to rehearse"; return 1; }
    rh_ctl record --stage "$STAGE" --clear || return 4
    if [ -n "$WANT" ]; then
        rh_in_pool "$WANT" || { rh_say "REFUSED: $WANT is not a pool member: the harness runs only on a leased pool clone"; return 3; }
    fi
    be_acquire linux-arch || return 3
    RH_ACQUIRED=1
    rh_assert_pool_member || return 3
    rh_bring_up || return $?
    rh_say "leased $VM, restored to $BASE_SNAPSHOT"
    # shellcheck disable=SC2016
    vexec 'sudo -n install -d -m 0755 /var/lib/himmel-rehearsal && printf "himmel-rehearsal guest %s\n" "$(date -u +%FT%TZ)" | sudo -n tee /var/lib/himmel-rehearsal/guest >/dev/null' || { rh_say "cannot write the guest marker on $VM"; return 4; }
    GUEST_UID="$(vexec 'id -u' 2>/dev/null)" || return 4
    case "$GUEST_UID" in '' | *[!0-9]*) rh_say "cannot read the guest uid"; return 4 ;; esac
    HIMMEL_CGROUP_VALUES="$RH_SNAP" rh_ctl plan --stage "$STAGE" --profile vm --uid "$GUEST_UID" >"$RH_WORK/plan.json" || return 4
    start_sha="$(rh_plan_field .shape_sha)"
    if [ "$(rh_plan_field .needs_tree)" = true ]; then
        rh_stage_tree || { rh_say "cannot stage the checkout on $VM"; return 4; }
    fi
    vexec "$(rh_probe_script)" >"$RH_WORK/probe.txt" 2>/dev/null || { rh_say "the probe failed on $VM"; return 4; }
    printf '== probe (%s) ==\n' "$VM"
    cat "$RH_WORK/probe.txt"
    rh_stage2_gate || return 1
    rh_install_standins || { rh_say "cannot install the stand-in units on $VM"; return 4; }
    vexec "$(rh_scan_script)" >"$RH_WORK/before.txt" 2>/dev/null || return 4
    : >"$RH_WORK/leftover.txt"
    for pass in 1 2; do
        rh_pass "$pass"
        end_rc=$?
        [ "$end_rc" -ne 4 ] || return 4
        [ "$end_rc" -eq 0 ] || rc=1
    done
    rh_remove_standins || { rh_say "cannot remove the stand-in units from $VM"; rc=1; }
    [ "$FAULT" != template ] || rh_fault template
    sort -u "$RH_WORK/leftover.txt" >"$RH_WORK/leftover.sorted"
    if [ -s "$RH_WORK/leftover.sorted" ]; then rh_say "leftover files after rollback: $(tr '\n' ' ' <"$RH_WORK/leftover.sorted")"; RH_LEFTOVER_SEEN=1; rc=1; fi
    if [ "$rc" -eq 0 ]; then
        if rh_final_restore; then RH_UP=0; else rh_say "restoring $VM to $BASE_SNAPSHOT failed: no record is written for a run that could not reset its clone"; return 4; fi
        rh_ctl record --stage "$STAGE" --vm "$VM" --shape-sha "$start_sha" --systemd-version "$(grep '^systemd_version=' "$RH_WORK/probe.txt" | cut -d= -f2-)" \
            --forward-ok "$FORWARD_OK" --rollback-ok "$ROLLBACK_OK" --leftover-file "$RH_WORK/leftover.sorted" --probe-file "$RH_WORK/probe.txt" 2>"$RH_WORK/record.err" || { cat "$RH_WORK/record.err" >&2; ! grep -q 'shape changed' "$RH_WORK/record.err" || RH_RECORD_REFUSED=1; rc=1; }
    fi
    return "$rc"
}

rehearse_main() {
    local STAGE="" FAULT="" WANT="" rc selftest=0
    FORWARD_OK=true ROLLBACK_OK=true
    while [ $# -gt 0 ]; do
        case "$1" in
            --stage | --vm | --fault)
                [ $# -ge 2 ] || { rh_say "$1 needs a value"; return 2; }
                case "$1" in --stage) STAGE="$2" ;; --vm) WANT="$2" ;; --fault) FAULT="$2" ;; esac
                shift
                ;;
            --selftest) selftest=1 ;;
            --pressure-guard) pressure_guard; return $? ;;
            *) rh_say "unknown argument: $1"; return 2 ;;
        esac
        shift
    done
    [ "$selftest" -eq 0 ] || STAGE=selftest
    [ -n "$STAGE" ] || { rh_say "usage: cgroup-rehearse.sh --stage <1a|1b|2|3|1a-suite> | --selftest [--vm NAME] [--fault leftover|value|template]"; return 2; }
    case "$FAULT" in '' | leftover | value | template) ;; *) rh_say "--fault must be leftover, value or template"; return 2 ;; esac
    # shellcheck disable=SC2034
    WANT_VM="$WANT"
    pool_require || return 2
    rehearse_run
    rc=$?
    if [ -n "$FAULT" ]; then
        if [ "$rc" -eq 1 ] && [ ! -s "$(rh_record_file)" ] && rh_fault_seen; then
            rh_say "FAULT DETECTED ($FAULT): the rehearsal refused and wrote no record"
            return 0
        fi
        rh_say "FAULT MISSED ($FAULT): rc=$rc"
        return 1
    fi
    return "$rc"
}

rh_fault_seen() {
    [ "$RH_FAULT_APPLIED" = 1 ] || return 1
    case "$FAULT" in
        leftover) [ "$RH_LEFTOVER_SEEN" = 1 ] ;;
        value) [ "$ROLLBACK_OK" = false ] ;;
        template) [ "$RH_RECORD_REFUSED" = 1 ] ;;
    esac
}

rh_record_file() { printf '%s/cgroup-rehearsal/stage-%s.json' "${HIMMEL_CGROUP_STATE_DIR:-$HOME/.himmel/state}" "$STAGE"; }

if [ "${BASH_SOURCE[0]}" = "$0" ]; then rehearse_main "$@"; fi
