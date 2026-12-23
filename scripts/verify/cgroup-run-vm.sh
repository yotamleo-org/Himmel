#!/usr/bin/env bash
# standalone-cli: operator — prove the cgroup suite units and their rollback on a leased pool clone
# Promise: on a leased clone an armed suite runs in a capped, caller-bound unit, and disarm and the rollback leave nothing behind.
# Usage: cgroup-run-vm.sh [--vm NAME] | --guest <2|3|4|6|8|rollback> | Exit: 0 all passed; 1 a check failed; 2 usage; 3 no pool member; 4 setup failed. Needs a commit: the clone gets HEAD. --guest runs inside the leased clone and refuses without its marker.
set -uo pipefail

VT_HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VT_ROOT="$(cd "$VT_HERE/../.." && pwd)"

fails=0
ok() { printf 'ok - %s\n' "$1"; }
bad() { printf 'FAIL - %s\n' "$1"; fails=$((fails + 1)); }
chk() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1: expected [$2] got [$3]"; fi; }
# shellcheck disable=SC2254
match() { case "$3" in $2) ok "$1" ;; *) bad "$1: [$3] does not match [$2]" ;; esac; }
note() { printf 'note - %s\n' "$1"; }

g_init() {
    bash "$VT_HERE/cgroup-rehearse.sh" --pressure-guard || exit 1
    R="$VT_ROOT"
    W="$HOME/himmel_tmp/vmtest"
    mkdir -p "$W" "$HOME/.himmel/state"
    export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
    LEDGER="$HOME/.himmel/cgroup-events.jsonl"
    V_REAL="$R/scripts/station-ops/cgroup/values.json"
    V_VM="$W/values-vm.json"
    jq '.class_values.suite |= (.MemoryHigh = 629145600 | .MemoryMax = 838860800 | .MemorySwapMax = 104857600)
        | .class_values.batch_slice |= (.MemoryHigh = 1468006400 | .MemoryMax = 1677721600 | .MemorySwapMax = 419430400)' "$V_REAL" >"$V_VM"
    cd "$R" || exit 1
}

g_units() {
    local values="$1"
    shift
    CGROUP_UNITS_VALUES="$values" bash "$R/scripts/station-ops/cgroup-units.sh" "$@"
}

g_rows() { if [ -s "$LEDGER" ]; then jq -s --arg c "$1" '[.[] | select(.cause == $c)] | length' "$LEDGER"; else echo 0; fi; }
g_last() { jq -r --arg c "$1" --arg k "$2" 'select(.cause == $c) | .[$k] | tostring' "$LEDGER" 2>/dev/null | tail -n 1; }
g_suite_unit() { systemctl --user list-units 'himmel-batch-suite-*' --state=active,deactivating --no-legend --plain 2>/dev/null | awk '{print $1}' | head -n 1; }
g_wait_unit() {
    local i u
    for ((i = 0; i < 3000; i++)); do
        u="$(g_suite_unit)"
        [ -z "$u" ] || { printf '%s' "$u"; return 0; }
        kill -0 "$1" 2>/dev/null || return 1
        sleep 0.2
    done
    return 1
}
g_prop() { systemctl --user show "$1" -p "$2" --value 2>/dev/null; }

g_item2() {
    local u caller=himmel-vm-caller2 cg pid adjs="" rc before peak
    g_units "$V_REAL" arm --enforce || { bad "arm --enforce"; return; }
    before="$(g_rows scoped)"
    systemd-run --user --quiet --scope --unit="$caller" -- bash "$R/scripts/lib/cgroup-run.sh" --kind suite -- bash -c 'for _ in 1 2 3; do bash scripts/lib/test-cgroup-run.sh || exit 1; done' >"$W/suites.log" 2>&1 &
    local run=$!
    u="$(g_wait_unit "$run")" || { bad "no suite unit appeared"; wait "$run"; tail -n 20 "$W/suites.log"; return; }
    cg="$(g_prop "$u" ControlGroup)"
    match "item2 cgroup names a suite scope" '*/himmel-batch-suite-*.scope' "$cg"
    sleep 2
    while read -r pid; do adjs="$adjs$(cat "/proc/$pid/oom_score_adj" 2>/dev/null)"$'\n'; done <"/sys/fs/cgroup$cg/cgroup.procs"
    chk "item2 oom_score_adj of the scope's processes" 700 "$(printf '%s' "$adjs" | sed '/^$/d' | sort -u | tr '\n' ' ' | sed 's/ $//')"
    systemctl --user show "$u" -p BindsTo -p TimeoutStopUSec -p MemoryHigh -p MemoryMax -p MemorySwapMax -p OOMPolicy
    match "item2 BindsTo the caller" "*$caller.scope*" "$(g_prop "$u" BindsTo)"
    chk "item2 TimeoutStopUSec" 5s "$(g_prop "$u" TimeoutStopUSec)"
    chk "item2 MemoryMax" 8589934592 "$(g_prop "$u" MemoryMax)"
    wait "$run"
    rc=$?
    chk "item2 three runs of test-cgroup-run.sh pass" 0 "$rc"
    tail -n 25 "$W/suites.log"
    peak="$(g_last scoped peak_bytes)"
    case "$peak" in '' | *[!0-9]*) peak=0 ;; esac
    if [ "$(g_rows scoped)" -gt "$before" ] && [ "${peak:-0}" -gt 0 ]; then ok "item2 scoped row with peak_bytes"; else bad "item2 no scoped row with a peak"; fi
    note "item2 P=$peak bytes; slot rule 6*P=$((${peak:-0} * 6)) against 12884901888"
    g_units "$V_REAL" disarm || bad "disarm"
}

g_item3() {
    local u rc out
    g_units "$V_REAL" arm --enforce || { bad "arm --enforce"; return; }
    mkdir -p "$W/orphan"
    printf '#!/usr/bin/env bash\ntrap "" TERM\nwhile :; do sleep 1; done\n' >"$W/orphan/test-vm-trap.sh"
    systemd-run --user --quiet --scope --unit=t3code-claude-deadbeef -- bash "$R/scripts/quiet-run.sh" shell-unit -- bash "$R/scripts/ci/run-shell-tests.sh" "$W/orphan" >"$W/orphan.log" 2>&1 &
    local run=$!
    u="$(g_wait_unit "$run")" || { bad "item3 no suite unit appeared"; tail -n 20 "$W/orphan.log"; return; }
    for _ in $(seq 100); do pgrep -f test-vm-trap.sh >/dev/null && break; sleep 0.2; done
    if pgrep -f test-vm-trap.sh >/dev/null; then ok "item3 the trapping test runs in $u"; else bad "item3 the trapping test never started"; fi
    systemctl --user stop t3code-claude-deadbeef.scope
    sleep 7
    chk "item3 no suite unit 7 s after the caller stopped" "" "$(g_suite_unit)"
    chk "item3 no test process survives" "" "$(pgrep -f test-vm-trap.sh | tr '\n' ' ')"
    wait "$run" 2>/dev/null
    out="$(bash "$R/scripts/lib/cgroup-run.sh" --kind suite -- bash -c 'echo ssh-marker; cat /proc/self/cgroup; exit 7' 2>&1)"
    rc=$?
    printf '%s\n' "$out"
    note "item3 caller cgroup: $(cat /proc/self/cgroup)"
    chk "item3 ssh caller exit code" 7 "$rc"
    match "item3 ssh caller output" '*ssh-marker*' "$out"
    match "item3 ssh caller runs in a suite service" '*himmel-batch-suite-*.service*' "$out"
    chk "item3 ssh row is unbound" false "$(g_last scoped bound)"
    g_units "$V_REAL" disarm || bad "disarm"
}

g_item4() {
    local before rc pid
    g_units "$V_VM" arm --enforce || { bad "arm --enforce"; return; }
    # shellcheck disable=SC2016
    local hog='sleep 300 >/dev/null 2>&1 & echo $! >"$1"; python3 -c "import os; a=[os.urandom(1<<20) for _ in range(1400)]"'
    CGROUP_RUN_VALUES="$V_VM" systemd-run --user --quiet --scope --unit=himmel-vm-probe4 -- bash "$R/scripts/lib/cgroup-run.sh" --kind suite -- \
        bash -c "$hog" _ "$W/sleeper" >"$W/throttle.log" 2>&1 &
    local probe=$! u cg
    if u="$(g_wait_unit "$probe")"; then
        sleep 60
        cg="$(g_prop "$u" ControlGroup)"
        if [ -n "$cg" ] && [ -d "/sys/fs/cgroup$cg" ]; then
            note "item4 MemoryHigh below MemoryMax, after 60 s: current=$(cat "/sys/fs/cgroup$cg/memory.current") swap=$(cat "/sys/fs/cgroup$cg/memory.swap.current") events=$(tr '\n' ' ' <"/sys/fs/cgroup$cg/memory.events")"
        else
            note "item4 MemoryHigh below MemoryMax: the unit ended within 60 s"
        fi
    fi
    systemctl --user stop himmel-vm-probe4.scope >/dev/null 2>&1
    wait "$probe" 2>/dev/null
    jq '.class_values.suite.MemoryHigh = .class_values.suite.MemoryMax' "$V_VM" >"$W/values-kill.json"
    sleep 6
    before="$(g_rows cgroup-oom)"
    CGROUP_RUN_VALUES="$W/values-kill.json" timeout 300 systemd-run --user --quiet --scope --unit=himmel-vm-caller4 -- bash "$R/scripts/lib/cgroup-run.sh" --kind suite -- \
        bash -c "$hog" _ "$W/sleeper"
    rc=$?
    if [ "$rc" -ne 0 ]; then ok "item4 the run past the cap fails (rc=$rc)"; else bad "item4 the run past the cap passed"; fi
    chk "item4 one cgroup-oom row" "$((before + 1))" "$(g_rows cgroup-oom)"
    pid="$(cat "$W/sleeper" 2>/dev/null)"
    for _ in $(seq 50); do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
    if [ -n "$pid" ] && ! kill -0 "$pid" 2>/dev/null; then ok "item4 the whole group died"; else bad "item4 sibling $pid survived: $(cat "/proc/$pid/status" "/proc/$pid/cgroup" 2>/dev/null | grep -E '^(Name|State|0::)' | tr '\n' ' ')"; fi
    tail -n 2 "$LEDGER"
    g_units "$V_VM" disarm || bad "disarm"
    if [ -z "$(swapon --noheadings)" ]; then
        sudo -n bash -c '{ fallocate -l 2G /swapfile && chmod 600 /swapfile && mkswap /swapfile >/dev/null && swapon /swapfile; } || { rm -f /swapfile; btrfs filesystem mkswapfile --size 2G /swapfile && swapon /swapfile; }' || { bad "item4 no swap on the clone"; return; }
    fi
    local try protected=-1
    for try in 1 2 3; do
        g_chief 440M
        protected="$CHIEF_SWAP"
        [ "$protected" -lt 0 ] || break
        note "item4 attempt $try: the protected chief was gone before it was read"
    done
    for try in 1 2 3; do
        g_chief 0
        [ "$CHIEF_SWAP" -lt 0 ] || break
        note "item4 attempt $try: the unprotected chief was gone before it was read"
    done
    note "item4 chief swap: protected=$protected unprotected=$CHIEF_SWAP (bytes)"
    if [ "$protected" -ge 0 ] && [ "$protected" -lt 20971520 ]; then ok "item4 the protected chief keeps its pages"; else bad "item4 protected chief swapped $protected"; fi
    if [ "$CHIEF_SWAP" -gt "$protected" ] && [ "$CHIEF_SWAP" -gt 52428800 ]; then ok "item4 control: the unprotected chief swaps"; else bad "item4 control did not swap ($CHIEF_SWAP), the pressure is vacuous"; fi
}

g_chief() {
    local low="$1" cg
    local hold='import os,sys,time; a=[os.urandom(1<<20) for _ in range(int(sys.argv[1]))]; time.sleep(int(sys.argv[2]))'
    systemctl --user set-property --runtime himmel-vmtest.slice MemoryMax=600M "MemoryLow=$low" || { bad "item4 slice properties"; return; }
    systemd-run --user --quiet --scope --slice=himmel-vmtest.slice --unit=himmel-vmtest-chief -p "MemoryLow=$low" -- python3 -c "$hold" 400 40 &
    local a=$!
    sleep 8
    systemd-run --user --quiet --scope --slice=himmel-vmtest.slice --unit=himmel-vmtest-hog -- python3 -c "$hold" 330 15 &
    local b=$!
    sleep 10
    cg="$(g_prop himmel-vmtest-chief.scope ControlGroup)"
    CHIEF_SWAP="$(cat "/sys/fs/cgroup$cg/memory.swap.current" 2>/dev/null || echo -1)"
    systemctl --user stop himmel-vmtest-chief.scope himmel-vmtest-hog.scope >/dev/null 2>&1
    wait "$a" "$b" 2>/dev/null
}

g_item8() {
    local out rc peak adj
    g_units "$V_VM" arm || { bad "arm"; return; }
    adj="$(cat /proc/self/oom_score_adj)"
    # shellcheck disable=SC2016
    out="$(CGROUP_RUN_VALUES="$V_VM" systemd-run --user --quiet --scope --unit=himmel-vm-caller8 -- bash "$R/scripts/lib/cgroup-run.sh" --kind suite -- \
        bash -c 'u=$(sed "s#.*/##" /proc/self/cgroup); systemctl --user show "$u" -p BindsTo -p TimeoutStopUSec -p MemoryMax; echo "adj=$(cat /proc/self/oom_score_adj)"; python3 -c "import os,time; a=[os.urandom(1<<20) for _ in range(1024)]; time.sleep(2)"' 2>&1)"
    rc=$?
    printf '%s\n' "$out"
    chk "item8 the run past the scaled cap completes" 0 "$rc"
    match "item8 BindsTo" '*BindsTo=*himmel-vm-caller8.scope*' "$out"
    match "item8 TimeoutStopUSec" '*TimeoutStopUSec=5s*' "$out"
    match "item8 no MemoryMax" '*MemoryMax=infinity*' "$out"
    match "item8 the caller's oom_score_adj" "*adj=$adj" "$(printf '%s\n' "$out" | grep '^adj=')"
    peak="$(g_last scoped peak_bytes)"
    case "$peak" in '' | *[!0-9]*) peak=0 ;; esac
    if [ "$peak" -ge $((1073741824 * 95 / 100)) ] && [ "$peak" -le $((1073741824 * 105 / 100)) ]; then ok "item8 peak_bytes $peak within 5% of 1G"; else bad "item8 peak_bytes $peak is not within 5% of 1073741824"; fi
    if ! { g_units "$V_VM" arm --enforce && g_units "$V_VM" arm; }; then bad "item8 enforce then observe"; fi
    chk "item8 batch slice back at observe" infinity "$(g_prop himmel-batch.slice MemoryMax)"
    g_units "$V_VM" disarm || bad "disarm"
}

g_hog() {
    local unit="$1" slice="$2" weight="$3"
    shift 3
    systemd-run --user --quiet --scope --slice="$slice" --unit="$unit" -p "CPUWeight=$weight" -- taskset -c 0 timeout 30 python3 -c $'import time\nend = time.monotonic() + 30\nwhile time.monotonic() < end: pass' >/dev/null 2>&1 &
}

g_usage() {
    local cg
    cg="$(g_prop "$1" ControlGroup)"
    awk '$1 == "usage_usec" {print $2}' "/sys/fs/cgroup$cg/cpu.stat"
}

g_shares() {
    local u
    local -a before=() after=()
    sleep 3
    for u in "$@"; do before+=("$(g_usage "$u")"); done
    sleep 15
    for u in "$@"; do after+=("$(g_usage "$u")"); done
    SHARES=()
    local i total=0
    for i in "${!before[@]}"; do total=$((total + after[i] - before[i])); done
    for i in "${!before[@]}"; do SHARES+=("$(((after[i] - before[i]) * 1000 / total))"); done
    systemctl --user stop "$@" >/dev/null 2>&1
    wait 2>/dev/null
}

g_within() { if [ "$2" -ge $(($3 - 50)) ] && [ "$2" -le $(($3 + 50)) ]; then ok "$1: $2/1000 (want $3)"; else bad "$1: $2/1000, want $3 +-50"; fi; }

g_item6() {
    g_units "$V_REAL" arm --enforce || { bad "arm --enforce"; return; }
    g_hog himmel-batch-suite-cpu himmel-batch.slice 100
    g_hog himmel-vm-konsole himmel-fleet.slice 100
    g_hog himmel-vm-app app.slice 100
    g_shares himmel-batch-suite-cpu.scope himmel-vm-konsole.scope himmel-vm-app.scope
    g_within "item6 himmel.slice against app.slice" $((SHARES[0] + SHARES[1])) 231
    g_within "item6 batch inside himmel.slice" $((SHARES[0] * 1000 / (SHARES[0] + SHARES[1] + 1))) 91
    g_hog himmel-batch-suite-cpu himmel-batch.slice 100
    g_hog himmel-vm-app app.slice 100
    g_shares himmel-batch-suite-cpu.scope himmel-vm-app.scope
    g_within "item6 idle konsole: batch holds himmel.slice's share" "${SHARES[0]}" 231
    systemctl --user set-property --runtime app-t3code.slice CPUWeight=10
    g_hog himmel-batch-suite-cpu himmel-batch.slice 100
    g_hog himmel-vm-app app.slice 100
    g_hog himmel-vm-chief app-t3code-agents.slice 100
    g_hog himmel-vm-worker1 app-t3code-agents.slice 30
    g_hog himmel-vm-worker2 app-t3code-agents.slice 30
    g_shares himmel-batch-suite-cpu.scope himmel-vm-app.scope himmel-vm-chief.scope himmel-vm-worker1.scope himmel-vm-worker2.scope
    note "item6 per-mille with chief and two workers under app-t3code (weight 10): batch=${SHARES[0]} app=${SHARES[1]} chief=${SHARES[2]} worker=${SHARES[3]} worker=${SHARES[4]}"
    g_units "$V_REAL" disarm || bad "disarm"
}

g_files() { find "$HOME/.config/systemd" "$HOME/.himmel/state/cgroup-run.observe" -type f 2>/dev/null | sort; }

g_rollback() {
    local before rows u
    rm -f "$HOME/.himmel/state/cgroup-run.off"
    before="$(g_files)"
    if ! { g_units "$V_VM" arm && g_units "$V_VM" disarm; }; then bad "arm then disarm"; fi
    chk "arm then disarm leaves no file" "$before" "$(g_files)"
    g_units "$V_VM" arm || bad "arm"
    for u in app.slice session.slice app-t3code.slice app-t3code-agents.slice; do
        systemctl --user set-property "$u" MemoryLow=100M || bad "grant $u"
    done
    touch "$HOME/.himmel/state/cgroup-run.off"
    for u in app.slice session.slice app-t3code.slice app-t3code-agents.slice; do
        rm "$HOME/.config/systemd/user.control/$u.d/50-MemoryLow.conf" || bad "rm the $u grant"
    done
    systemctl --user daemon-reload
    for u in app.slice session.slice app-t3code.slice app-t3code-agents.slice; do
        chk "rollback $u MemoryLow" 0 "$(g_prop "$u" MemoryLow)"
    done
    rows="$(wc -l <"$LEDGER" 2>/dev/null || echo 0)"
    bash "$R/scripts/lib/cgroup-run.sh" --kind suite -- cat /proc/self/cgroup >"$W/killed.cg"
    match "kill switch: the run is plain" '*session-*.scope' "$(cat "$W/killed.cg")"
    chk "kill switch: no row" "$rows" "$(wc -l <"$LEDGER" 2>/dev/null || echo 0)"
    g_units "$V_VM" disarm || bad "disarm"
    rm -f "$HOME/.himmel/state/cgroup-run.off"
    chk "rollback block then disarm leaves no file" "$before" "$(g_files)"
    chk "batch slice has no unit file" "" "$(g_prop himmel-batch.slice FragmentPath)"
    chk "batch slice has no cap" infinity "$(g_prop himmel-batch.slice MemoryMax)"
}

guest_main() {
    g_init
    case "$1" in
        2) g_item2 ;;
        3) g_item3 ;;
        4) g_item4 ;;
        6) g_item6 ;;
        8) g_item8 ;;
        rollback) g_rollback ;;
        *) echo "unknown item: $1" >&2; exit 2 ;;
    esac
    [ "$fails" -eq 0 ]
}

host_cleanup() {
    local rc=$?
    if [ -n "${VM:-}" ] && [ "${RH_UP:-0}" = 1 ]; then
        rh_final_restore || { rh_say "WARNING: restoring $VM to $BASE_SNAPSHOT failed"; [ "$rc" -ne 0 ] || rc=4; }
    fi
    [ "${RH_ACQUIRED:-0}" != 1 ] || be_release
    [ -z "${RH_WORK:-}" ] || rm -rf "$RH_WORK"
    exit "$rc"
}

host_arm_proof() {
    local uid show step=OP-2e
    uid="$(vexec 'id -u')" || { bad "guest uid"; return; }
    export HIMMEL_CGROUP_CAPTURE_DIR="$RH_WORK/captures"
    show="$(rh_ctl plan --stage 1a-suite --profile vm --uid "$uid" | jq -r --arg op "$step" '.steps[] | select(.op == $op) | .show')"
    local v="$GUEST_TREE/scripts/station-ops/cgroup/values.json" u="bash $GUEST_TREE/scripts/station-ops/cgroup-units.sh"
    vexec "mkdir -p \$HOME/himmel_tmp && jq '.class_values.batch_slice |= (.MemoryHigh = 1468006400 | .MemoryMax = 1677721600 | .MemorySwapMax = 419430400)' $v >\$HOME/himmel_tmp/units-vm.json && CGROUP_UNITS_VALUES=\$HOME/himmel_tmp/units-vm.json $u arm" || { bad "guest arm"; return; }
    if ! { vexec "$show" >"$RH_WORK/show.txt" && rh_ctl capture --stage 1a-suite --step "$step" --profile vm --uid "$uid" --show-from "$RH_WORK/show.txt"; }; then bad "capture"; return; fi
    vexec "CGROUP_UNITS_VALUES=\$HOME/himmel_tmp/units-vm.json $u arm --enforce" || bad "guest arm --enforce"
    if ! { vexec "$show" >"$RH_WORK/show.txt" && cat "$RH_WORK/show.txt"; }; then bad "show after arm --enforce"
    elif rh_ctl check --stage 1a-suite --step "$step" --profile vm --uid "$uid" --show-from "$RH_WORK/show.txt"; then ok "arm --enforce sets the OP-2e values"; else bad "arm --enforce check"; fi
    vexec "CGROUP_UNITS_VALUES=\$HOME/himmel_tmp/units-vm.json $u arm" || bad "guest arm back"
    if ! { vexec "$show" >"$RH_WORK/show.txt" && cat "$RH_WORK/show.txt"; }; then bad "show after arm back"
    elif rh_ctl check --stage 1a-suite --step "$step" --rollback --profile vm --uid "$uid" --show-from "$RH_WORK/show.txt"; then ok "check --rollback after arm"; else bad "check --rollback after arm"; fi
    vexec "$u disarm" || bad "guest disarm"
}

host_main() {
    # shellcheck source=cgroup-rehearse.sh
    . "$VT_HERE/cgroup-rehearse.sh"
    local tree base item
    RH_ACQUIRED=0 RH_UP=0 RH_WORK=""
    # shellcheck disable=SC2034
    WANT_VM="${1:-}"
    trap host_cleanup EXIT
    trap 'exit 143' HUP INT TERM
    mkdir -p "$HOME/himmel_tmp" || return 4
    RH_WORK="$(TMPDIR="$HOME/himmel_tmp" tmpdir)" || return 4
    be_acquire linux-arch || return 3
    RH_ACQUIRED=1
    rh_assert_pool_member || return 3
    rh_bring_up || return 4
    # shellcheck disable=SC2016
    vexec 'sudo -n install -d -m 0755 /var/lib/himmel-rehearsal && printf "himmel-rehearsal guest %s\n" "$(date -u +%FT%TZ)" | sudo -n tee /var/lib/himmel-rehearsal/guest >/dev/null' || return 4
    base="$(git -C "$REPO_ROOT" merge-base HEAD origin/main)" || return 4
    tree="$(extract_tree "$REPO_ROOT" HEAD)" || return 4
    TMP_DIRS+=("$tree")
    guest_tree_set || return 4
    stage_tree_run "$tree" || return 4
    # shellcheck disable=SC2016
    git -C "$REPO_ROOT" diff --binary "$base" HEAD | vmux 'mkdir -p $HOME/himmel_tmp && cat >$HOME/himmel_tmp/head.patch' || return 4
    vexec "cd $GUEST_TREE && g='git -c user.email=t3@himmel.invalid -c user.name=t3 -c core.hooksPath=/dev/null' && if [ -s \$HOME/himmel_tmp/head.patch ]; then git apply -R \$HOME/himmel_tmp/head.patch && git add -A && \$g commit -qm base && git update-ref refs/remotes/origin/main HEAD && git apply \$HOME/himmel_tmp/head.patch && git add -A && \$g commit -qm head; else git update-ref refs/remotes/origin/main HEAD; fi" || return 4
    printf '== %s: head %s, ' "$VM" "$(git -C "$REPO_ROOT" rev-parse HEAD)"
    # shellcheck disable=SC2016
    vexec '. /etc/os-release; printf "%s, %s, " "$ID" "$(systemctl --version | head -n 1)"; uname -r; nproc; free -m | sed -n 2p'
    for item in 2 3 4 8 6 rollback; do
        printf '== item %s\n' "$item"
        vexec "cd $GUEST_TREE && bash scripts/verify/cgroup-run-vm.sh --guest $item" || bad "item $item"
    done
    printf '== arm proof against OP-2e\n'
    host_arm_proof
    if [ "$fails" -eq 0 ]; then echo PASS; else echo "FAILED: $fails"; return 1; fi
}

vt_usage() { echo "usage: cgroup-run-vm.sh [--vm NAME] | --guest <2|3|4|6|8|rollback>" >&2; exit 2; }

case "${1:-}" in
    --guest) [ "$#" -eq 2 ] || vt_usage
        case "$2" in 2 | 3 | 4 | 6 | 8 | rollback) guest_main "$2" ;; *) vt_usage ;; esac ;;
    --vm) { [ "$#" -eq 2 ] && [ -n "$2" ] && [ "${2#-}" = "$2" ]; } || vt_usage
        host_main "$2" ;;
    '') host_main ;;
    *) vt_usage ;;
esac
