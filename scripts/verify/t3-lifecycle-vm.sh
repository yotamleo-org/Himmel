#!/usr/bin/env bash
# standalone-cli: operator — T3 lifecycle proof for a PR head touching a t3 path
# t3-lifecycle-vm.sh - T3 on a clean-room VM: fresh (vanilla -> install@head -> uninstall) and upgrade (install@base -> upgrade@head -> uninstall); adopter files seeded before install must survive and uninstalled must equal vanilla; writes the frozen v1 t3.json.
# Usage: t3-lifecycle-vm.sh [--platform linux-arch|macos-tart] [--vm NAME] [--head SHA] [--from REF] [--path fresh|upgrade|both] [--repo DIR] [--refresh-vanilla] [--dry-run] | --gen-canary-env PATH | --pick-vm | Exit: 0 chain passed; 1 a stage failed or uninstalled differs from vanilla; 2 usage; 3 no free clean room (VM leased, slot busy, Tart at its 2-VM cap); 4 setup failed. Never copies a real secret into a guest: only a generated CANARY .env.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$HERE/../.." && pwd)"
VM_DIR="$REPO_ROOT/scripts/vm"
REGISTRY="$REPO_ROOT/scripts/lib/vms.json"
VERIFY_HOME="${HIMMEL_VERIFY_HOME:-$HOME/.himmel/verify}"
. "$REPO_ROOT/scripts/lib/vm-mode.sh"
BASE_SNAPSHOT=""
pool_require() {
    [ -z "$BASE_SNAPSHOT" ] || return 0
    vm_pool_load
    if [ -n "$VM_POOL_ERROR" ]; then
        echo "t3-lifecycle-vm.sh: vm.pool config error: $VM_POOL_NOTE (see docs/setup/vms.md)" >&2
        return 2
    fi
    BASE_SNAPSHOT="$VM_POOL_SNAPSHOT"
}
VANILLA="${HIMMEL_VERIFY_VANILLA_SNAPSHOT:-vanilla}"
TART_CAP=2
CANARY_KEYS="JIRA_API_TOKEN ANTHROPIC_API_KEY OPENROUTER_API_KEY TELEGRAM_BOT_TOKEN GITHUB_TOKEN"
GUEST_TREE=""
STAGE_TIMEOUT="${HIMMEL_T3_STAGE_TIMEOUT:-1800}"
. "$REPO_ROOT/scripts/lib/prim.sh"
. "$REPO_ROOT/scripts/lib/flock.sh"

INSTALL_CMD="${HIMMEL_T3_INSTALL_CMD:-HIMMEL_USER_SCOPE_INSTALL=1 node scripts/himmelctl/bin.js install --scope user}"
UPGRADE_CMD="${HIMMEL_T3_UPGRADE_CMD:-$INSTALL_CMD}"
DOCTOR_CMD="${HIMMEL_T3_DOCTOR_CMD:-NODE_MAJOR_DRIFT_OK=1 bash scripts/himmel-doctor.sh --no-color}"
UNINSTALL_CMD="${HIMMEL_T3_UNINSTALL_CMD:-HIMMEL_UNINSTALL_REAL_HOME=1 bash scripts/uninstall.sh --yes --purge-state}"
INV_ALLOW_HOME=(
    'third-party caches other tools write while himmel runs (manifest row third-party-caches, class keep)::\.npm/_cacache(/|$)|\.cache/node-gyp(/|$)|\.cache/qmd/models(/|$)|\.bun/install/cache(/|$)|\.claude/plugins/cache(/|$)'
    'npm update-check stamp, npm writes it::\.npm/_update-notifier-last-checked$'
    'Claude Code config and lock, theirs::\.claude\.json[^/]*$'
    'Claude Code config backups, theirs::\.claude/backups(/|$)'
    'Claude Code plugin registry files, theirs::\.claude/plugins(/\.last_inuse_sweep|/installed_plugins\.json|/known_marketplaces\.json)$'
    'default qmd index and config, kept by default (manifest row qmd-fork, class state; --purge-state is not widened to it)::\.cache/qmd(/index\.sqlite(-shm|-wal)?)?$|\.config/qmd(/index\.yml|/index\.yml\.lock\.sqlite)?$'
    'runtime state under ~/.himmel that uninstall keeps, named file by file::\.himmel$|\.himmel/session-runs\.jsonl$|\.himmel/state(/cadence-alert-send-failed|/cadence-alert-sent|/cadence-alert-sent\.locks(/[A-Za-z0-9_-]+)?|/cadence-alerts\.log)?$|\.himmel/state/config-audit(/audit\.jsonl)?$|\.himmel/state/doctor-cadence(/counts|/last\.tsv)?$|\.himmel/stop-queue(/attempts|/entries|/queue\.jsonl|/running|/t[m]p)?$'
    'pre-commit writes its shared cache index on pre-commit install; other repositories use the same cache, so it stays::\.cache/pre-commit/(\.lock|README|db\.db)$'
    'uv keeps its download cache and the tools installed with it, pre-commit among them; other programs use them too (manifest rows uv-cache and uv-tools, class keep)::\.cache/uv(/|$)|\.local/share/uv(/|$)|\.local/bin/pre-commit$'
    'crontab keeps a copy of the last table when the update sets its job; cronie writes it, not himmel::\.cache/crontab(/crontab\.bak)?$'
    'codex CLI writes its own state when the doctor runs it (version check and hook-trust probe); config.toml, hooks.json and skills of ours would still fail::\.codex/(\.tmp(/|$)|tmp(/|$)|skills/\.system(/|$)|installation_id$|(goals|logs|memories|queue|state)_[0-9]+\.sqlite(-shm|-wal)?$)'
    'gh writes its device id when the doctor asks it about workflow runs; it is the gh id of this user, so it stays::\.local/state/gh/device-id$'
)
INV_ALLOW_HOME_DIRS=(
    'Claude Code plugin directory and marketplaces directory, theirs::\.claude/plugins(/marketplaces)?$'
    'bun global directories above the removed qmd link::\.bun(/install(/global(/node_modules(/@tobilu)?)?)?)?$'
    'parent directories of the removed unit and shims (a shim or the qmd boot unit inside still fails)::\.config(/systemd(/user(/default\.target\.wants)?)?)?$|\.local(/bin|/state(/himmel(/bus)?)?)?$'
    'codex CLI creates its home and skills directory when the doctor runs it; theirs::\.codex(/skills)?$'
    'gh creates its state directory when the doctor runs it; theirs::\.local/state/gh$'
    'npm creates its home when claude plugin install runs it; theirs::\.npm(/_logs)?$'
    'parent directories of the kept uv files::\.cache$|\.local/share$'
    'pre-commit creates its shared cache directory on pre-commit install; theirs::\.cache/pre-commit$'
)
INV_ALLOW_TMP_DIRS=(
    'claude plugin install makes an empty session folder for each call when the plugin is already there; theirs::claude-[0-9]+/-[A-Za-z0-9-]+(/[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}(/started)?)?$'
)
INV_ALLOW_TMP=(
    'bun, node-gyp and Claude Code scratch in the system temp dir::bunx-[0-9]+-node-gyp@latest(/bun\.lock$|/package\.json$|/node_modules(/|$)|$)|\.[0-9a-f]+-C4\.node-gyp(/node-gyp)?$|claude-[0-9]+$'
    'Claude Code writes its certificate and git settings scratch when himmel install runs claude plugin commands; theirs::claude-host-[0-9]+(/command-git-[0-9a-f]+\.gitconfig|/command-ca-[0-9a-f]+(\.pem|\.d(/[^/]+)?))?$'
)
INV_ALLOW_ETC=(
    'the print service (cupsd) rewrites its own subscription file while the machine runs; himmel neither installs nor starts it::/etc/cups/subscriptions\.conf(\.O)?$'
)
INV_ALLOW_PACKAGES=(
    'rtk, which himmel-update.sh upgrades through apt when dpkg owns it::rtk'
)
inv_allow_pkgs_default() {
    local e names=""
    for e in "${INV_ALLOW_PACKAGES[@]}"; do names="$names|${e#*::}"; done
    printf '^(%s)$' "${names#|}"
}
inv_allow_default() {
    local e home="" tmp="" etc=""
    for e in "${INV_ALLOW_HOME[@]}"; do home="$home|${e#*::}"; done
    for e in "${INV_ALLOW_TMP[@]}"; do tmp="$tmp|${e#*::}"; done
    for e in ${INV_ALLOW_ETC[@]+"${INV_ALLOW_ETC[@]}"}; do etc="$etc|${e#*::}"; done
    printf '^(/(home/[^/]+|root)/(%s)|/t[m]p/(%s)%s)' "${home#|}" "${tmp#|}" "$etc"
}
inv_allow_dirs_default() {
    local e home="" tmp=""
    for e in "${INV_ALLOW_HOME_DIRS[@]}"; do home="$home|${e#*::}"; done
    for e in "${INV_ALLOW_TMP_DIRS[@]}"; do tmp="$tmp|${e#*::}"; done
    printf '^(/(home/[^/]+|root)/(%s)|/t[m]p/(%s))' "${home#|}" "${tmp#|}"
}
INV_ALLOW="${HIMMEL_T3_INV_ALLOW-$(inv_allow_default)}"
INV_ALLOW_DIRS="${HIMMEL_T3_INV_ALLOW_DIRS-$([ -n "${HIMMEL_T3_INV_ALLOW+x}" ] || inv_allow_dirs_default)}"
INV_ALLOW_PKGS="${HIMMEL_T3_INV_ALLOW_PKGS-$([ -n "${HIMMEL_T3_INV_ALLOW+x}" ] || inv_allow_pkgs_default)}"

say() { printf 't3: %s\n' "$*" >&2; }
timed() {
    local label="$1" t0 rc
    shift
    t0="$(date +%s%N)"
    "$@"
    rc=$?
    say "timing $label $((($(date +%s%N) - t0) / 1000000))ms"
    return "$rc"
}
vbox() { "${HIMMEL_VERIFY_VBOX:-VBoxManage}" "$@"; }
lease() { bash "${HIMMEL_VERIFY_LEASE:-$VM_DIR/vm-lease.sh}" "$@"; }
lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }
now_iso() { date -u +%FT%TZ; }

canary_env_gen() {
    local k
    : >"$1" && chmod 600 "$1" || return 1
    for k in $CANARY_KEYS; do
        printf '%s=CANARY-T3-%s\n' "$k" "$(od -An -N12 -tx1 /dev/urandom | tr -d ' \n')" >>"$1"
    done
}

canary_env_check() {
    [ -s "$1" ] || return 1
    ! grep -q -v -E '^[A-Z][A-Z0-9_]*=CANARY-T3-[0-9a-f]{24}$' "$1"
}

vm_declared_arch() {
    local os
    os="$(vbox showvminfo "$1" --machinereadable 2>/dev/null | sed -n 's/^ostype="\(.*\)"$/\1/p')"
    case "$(lower "$os")" in *arch*) return 0 ;; esac
    [ -r "$REGISTRY" ] && jq -e --arg n "$1" '.[$n].distro == "arch"' "$REGISTRY" >/dev/null 2>&1
}

pool_names() {
    local n
    pool_require || return 2
    vbox list vms 2>/dev/null | sed -n 's/^"\(.*\)" {.*$/\1/p' | sort -u | while IFS= read -r n; do
        case "$n" in
            ubuntu_new | "${VM_POOL_SOURCE:-ubuntu_new}" | himmel-ci-* | himmel-peer* | *win*) continue ;;
            "$VM_POOL_PREFIX"[0-9]*) echo "$n" ;;
            himmel-*) vm_declared_arch "$n" && echo "$n" ;;
        esac
    done
}

free_candidates() {
    local status n tier
    pool_require || return 2
    status="$(lease status 2>/dev/null)" || { say "vm-lease status unreadable: refusing to guess a free VM"; return 3; }
    for tier in arch other; do
        while IFS= read -r n; do
            [ -n "$n" ] || continue
            if vm_declared_arch "$n"; then [ "$tier" = arch ] || continue; else [ "$tier" = other ] || continue; fi
            grep -q "^$n " <<<"$status" || echo "$n"
        done < <(pool_names)
    done
}

pick_vm() {
    local want="${1:-}" status first
    if [ -n "$want" ]; then pool_require || return 2
        case "$want" in ubuntu_new | "${VM_POOL_SOURCE:-ubuntu_new}") say "refusing $want: the golden image is never a verify target"; return 3 ;; esac
        status="$(lease status 2>/dev/null)" || { say "vm-lease status unreadable: refusing to guess a free VM"; return 3; }
        ! grep -q "^$want " <<<"$status" || { say "$want is leased by another session"; return 3; }
        echo "$want"
        return 0
    fi
    first="$(free_candidates | head -n 1)"
    [ -n "$first" ] || { say "no free VM in the pool (all leased)"; return 3; }
    echo "$first"
}

tart_bin() { "${HIMMEL_TART_BIN:-tart}" "$@"; }

tart_running_count() {
    local out
    out="$(tart_bin list --format json 2>/dev/null)" || return 1
    jq '[.[] | select(.State == "running")] | length' <<<"$out"
}

tart_guard() {
    local n cap="${HIMMEL_TART_MAX:-$TART_CAP}"
    [ "$cap" -le "$TART_CAP" ] 2>/dev/null || cap=$TART_CAP
    n="$(tart_running_count)" || { say "tart list unreadable: refusing to start a macOS VM blind"; return 3; }
    if [ "$n" -ge "$cap" ]; then
        say "$n macOS VMs running, Apple's cap is $TART_CAP per host: refusing to start another"
        return 3
    fi
}

TART_SLOT=""

tart_slot_claim() {
    local pid
    pid="$(cat "$1/pid" 2>/dev/null)"
    if [ -n "$pid" ] && ! kill -0 "$pid" 2>/dev/null; then rm -rf "$1"; fi
    mkdir "$1" 2>/dev/null && echo "$2" >"$1/pid"
}

tart_slot_take() {
    local i d
    mkdir -p "$VERIFY_HOME/locks" || return 3
    for i in 1 2; do
        d="$VERIFY_HOME/locks/tart-slot-$i.lock"
        if with_lock "$VERIFY_HOME/locks/tart-slots.guard" tart_slot_claim "$d" "$$"; then
            TART_SLOT="$d"
            return 0
        fi
    done
    say "both Tart slots are held (Apple's cap is $TART_CAP macOS VMs per host)"
    return 3
}

BE="" VM="" SLOT_FD="" SLOT_OLD_FD="" PORT="" GUEST_USER="" MUXO="" TART_RUN="" TART_IP="" LEASED=0 OS_ID="" OS_VER=""
TART_CLONES=()
TMP_DIRS=()
STAGE_ROWS=()

slot_lock_file() (
    . "$VM_DIR/lib/vm-clone.sh" && vm_ar_lock_file "$1"
)

slot_old_lock_file() (
    . "$VM_DIR/lib/vm-clone.sh" && vm_ar_old_lock_file "$1"
)

slot_close() {
    [ -z "$SLOT_OLD_FD" ] || exec {SLOT_OLD_FD}>&-
    [ -z "$SLOT_FD" ] || exec {SLOT_FD}>&-
    SLOT_FD="" SLOT_OLD_FD=""
}

slot_open() {
    local lockfile old name
    case "$1" in
        "${VM_POOL_PREFIX:-himmel-ar-}"[0-9]*) name="himmel-vm-ar-${1#"${VM_POOL_PREFIX:-himmel-ar-}"}.lock" ;;
        *) name="himmel-vm-$1.lock" ;;
    esac
    if ! lockfile="$(slot_lock_file "$name")" || ! old="$(slot_old_lock_file "$name")"; then
        say "cannot use the clone-slot lock file $name"
        return 1
    fi
    exec {SLOT_FD}>>"$lockfile" || { SLOT_FD=""; return 1; }
    [ -z "$old" ] || exec {SLOT_OLD_FD}>>"$old" || { SLOT_OLD_FD=""; slot_close; return 1; }
}

slot_flock() {
    # prim-ok: takes or converts both locks of a slot on fds held for the whole run; with_lock only blocks inside a subshell
    himmel_flock "$@" "$SLOT_FD" && { [ -z "$SLOT_OLD_FD" ] || himmel_flock "$@" "$SLOT_OLD_FD"; }
}

lx_slot_lock() {
    slot_open "$1" || return 1
    slot_flock -n || { slot_close; return 1; }
}

purge_checkpoints() {
    local c
    for c in $(vm_snapshots "$VM" | grep '^t3-run-' | tac); do vbox snapshot "$VM" delete "$c" >/dev/null 2>&1 || say "could not delete old checkpoint $c on $VM"; done
}

pid_alive() {
    local out rc
    kill -0 "$1" 2>/dev/null && return 0
    out="$(ps -p "$1" -o pid= 2>&1)"
    rc=$?
    [ "$rc" != 1 ] || [ -n "$out" ]
}

tart_prune_checkpoints() {
    local out names n pid re='^t3-run-[0-9a-f]{12}-(fresh|upgrade)-([0-9]+)-(installed|upgraded)$'
    out="$(tart_bin list --format json 2>/dev/null)" || return 0
    names="$(jq -r '.[] | select(.State == "stopped" and (.Name | type == "string") and (.Name | test("\\At3-run-[0-9a-f]{12}-(fresh|upgrade)-([0-9]+)-(installed|upgraded)\\z"))) | .Name' <<<"$out" 2>/dev/null)" || return 0
    while IFS= read -r n; do
        [[ $n =~ $re ]] || continue
        pid="${BASH_REMATCH[2]}"
        pid_alive "$pid" && continue
        tart_bin delete "$n" >/dev/null 2>&1 || say "could not delete stale checkpoint clone $n"
    done <<<"$names"
}

be_acquire() {
    local n list
    BE="$1"
    if [ "$BE" = macos-tart ]; then
        tart_slot_take || return 3
        tart_prune_checkpoints
        tart_guard
        return
    fi
    pool_require || return 2
    if [ -n "${WANT_VM:-}" ]; then list="$(pick_vm "$WANT_VM")" || return 3; else list="$(free_candidates)" || return 3; fi
    while IFS= read -r n; do
        [ -n "$n" ] || continue
        lx_slot_lock "$n" || continue
        VM="$n"
        purge_checkpoints
        return 0
    done <<<"$list"
    say "no free clean-room VM: every pool member is leased or its slot is busy"
    return 3
}

load_vm_clone() { . "$VM_DIR/lib/vm-clone.sh" && HIMMEL_VM_AR_LIVE=1 vm_env_init; }

vm_snapshots() { vbox snapshot "$1" list --machinereadable 2>/dev/null | sed -n 's/^SnapshotName[^=]*="\(.*\)"$/\1/p'; }

has_snapshot() {
    local list
    list="$(vm_snapshots "$1")"
    grep -qx "$2" <<<"$list"
}

vm_conn() {
    PORT="$(lease port "$VM")"
    GUEST_USER="${HIMMEL_VM_AR_GUEST_USER:-$(jq -r '.ubuntu_new.user // "himmel"' "$REGISTRY")}"
    mkdir -p "$VERIFY_HOME/mux"
    MUXO="-i ${HIMMEL_VM_AR_SSH_KEY:-$HOME/.ssh/id_ed25519} -p $PORT -o ControlMaster=auto -o ControlPersist=10m -o ControlPath=$VERIFY_HOME/mux/%C -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o BatchMode=yes -o LogLevel=ERROR -o ConnectTimeout=15 -o ServerAliveInterval=30 -o ServerAliveCountMax=4"
    export PORT GUEST_USER
}

# shellcheck disable=SC2086
mux_reset() { [ -z "$MUXO" ] || ssh $MUXO -O exit "$GUEST_USER@127.0.0.1" >/dev/null 2>&1 || true; }

# shellcheck disable=SC2086,SC2029
vmux() {
    if [ "$BE" = macos-tart ]; then
        ssh -i "${HIMMEL_TART_SSH_KEY:-$HOME/.ssh/id_ed25519}" -o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=15 "admin@$TART_IP" "$1"
    else
        ssh $MUXO "$GUEST_USER@127.0.0.1" "$1"
    fi
}

vexec() {
    if [ "$BE" = macos-tart ]; then
        # shellcheck disable=SC2029
        "$_TIMEOUT_BIN" -k 10 "$STAGE_TIMEOUT" ssh -i "${HIMMEL_TART_SSH_KEY:-$HOME/.ssh/id_ed25519}" -o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR "admin@$TART_IP" "bash -lc $(printf '%q' "$1")"
    elif [ "${HIMMEL_VERIFY_EXEC:-mux}" = guest-exec ]; then
        bash "$VM_DIR/guest-exec.sh" "$VM" --timeout "$STAGE_TIMEOUT" -- "$1"
    else
        vmux "setsid -w timeout -k 10 $STAGE_TIMEOUT bash -lc $(printf '%q' "$1")"
    fi
}

guest_tree_set() {
    local h
    # shellcheck disable=SC2016
    h="$(vmux 'printf %s "$HOME"')" || return 1
    case "$h" in /*) GUEST_TREE="$h/himmel-t3" ;; *) say "guest HOME is not absolute: '$h'"; return 1 ;; esac
}

lx_up() {
    mux_reset
    vbox_py 'vbox.power_off(sys.argv[1], graceful=False)' "$VM" || return 4
    ( vm_restore "$1" ) || return 4
    ( vm_boot ) || return 4
}

lx_bring_up() {
    pool_require || return 2
    case "$BASE_SNAPSHOT $VANILLA" in *auth*) say "refusing base snapshot '$BASE_SNAPSHOT' / vanilla '$VANILLA': an -auth- image is never a clean room"; return 4 ;; esac
    local cut=0
    load_vm_clone || return 4
    CLONE_NAME="$VM"
    export CLONE_NAME
    vm_conn
    [ "$LEASED" -eq 1 ] || pick_vm "$VM" >/dev/null || return 3
    if [ "${REFRESH_VANILLA:-0}" != 1 ] && has_snapshot "$VM" "$VANILLA"; then
        say "resuming $VM from snapshot '$VANILLA'"
        lx_up "$VANILLA" || return 4
    else
        say "cutting '$VANILLA' on $VM from '$BASE_SNAPSHOT' (once; later runs resume it)"
        mux_reset
        if has_snapshot "$VM" "$VANILLA"; then
            vbox_py 'vbox.power_off(sys.argv[1], graceful=False)' "$VM" || return 4
            vbox snapshot "$VM" delete "$VANILLA" >/dev/null || return 4
        fi
        lx_up "$BASE_SNAPSHOT" || return 4
        cut=1
    fi
    lease take "$VM" || return 3
    LEASED=1
    guest_tree_set || { say "ssh to $VM failed"; return 4; }
    vmux "sudo -n date -u -s @$(date +%s) >/dev/null" || say "guest clock resync failed on $VM"
    if [ "$cut" -eq 1 ]; then
        vmux "timeout 180 systemctl is-system-running --wait >/dev/null 2>&1; true"
        vbox snapshot "$VM" take "$VANILLA" --description "t3 clean-room vanilla: booted, nothing installed" >/dev/null || return 4
    fi
}

tt_up() {
    local ip
    tart_guard || return 3
    tart_bin run --no-graphics "$1" >/dev/null 2>&1 &
    TART_RUN=$!
    ip="$(tart_bin ip --wait 180 "$1")" || return 4
    TART_IP="$ip"
    tt_wait_login
}

tt_wait_login() {
    local end=$((SECONDS + ${HIMMEL_TART_BOOT_TIMEOUT:-300}))
    until vmux true </dev/null 2>/dev/null; do
        [ "$SECONDS" -lt "$end" ] || { say "$VM has an address but lets nobody log in"; return 4; }
        sleep 2
    done
}

tt_down() {
    tart_bin stop "$1" >/dev/null 2>&1
    [ -z "$TART_RUN" ] || wait "$TART_RUN" 2>/dev/null
    TART_RUN=""
}

tt_shut_down() {
    local end=$((SECONDS + ${HIMMEL_TART_HALT_TIMEOUT:-120}))
    vmux 'sync; sudo -n shutdown -h now' </dev/null >/dev/null 2>&1
    while kill -0 "$TART_RUN" 2>/dev/null; do
        [ "$SECONDS" -lt "$end" ] || { say "$1 did not shut down, and a stop from outside loses what it wrote last"; return 1; }
        sleep 1
    done
    tt_down "$1"
}

tt_bring_up() {
    [ -n "${HIMMEL_TART_VANILLA:-}" ] || { say "HIMMEL_TART_VANILLA (the stopped vanilla Tart image) is required"; return 4; }
    # shellcheck source=../lib/timeout-bin.sh
    . "$HERE/../lib/timeout-bin.sh"
    [ -n "$_TIMEOUT_BIN" ] || { say "macOS stages need GNU timeout or gtimeout (brew install coreutils)"; return 4; }
    [ -z "$VM" ] || { tt_down "$VM"; tart_bin delete "$VM" >/dev/null 2>&1; }
    VM="himmel-t3-$$"
    tart_bin clone "$HIMMEL_TART_VANILLA" "$VM" || return 4
    TART_CLONES+=("$VM")
    tt_up "$VM" || return 4
    guest_tree_set || return 4
}

checkpoint() {
    local name="$1-$2"
    [ "$BE" != macos-tart ] || name="$1-$$-$2"
    if [ "$BE" = macos-tart ]; then
        tt_shut_down "$VM" || return 1
        tart_bin clone "$VM" "$name" || return 1
        TART_CLONES+=("$name")
        tt_up "$VM"
    else
        vbox snapshot "$VM" take "$name" >/dev/null
    fi
}

drop_checkpoints() {
    local c
    if [ "$BE" = macos-tart ]; then
        for c in ${TART_CLONES[@]+"${TART_CLONES[@]}"}; do [ "$c" = "$VM" ] || tart_bin delete "$c" >/dev/null 2>&1; done
    else
        mux_reset
        vbox controlvm "$VM" poweroff >/dev/null 2>&1
        for c in $(vm_snapshots "$VM" | grep "^$1-" | tac); do vbox snapshot "$VM" delete "$c" >/dev/null 2>&1; done
    fi
}

be_release() {
    local c
    if [ "$BE" = macos-tart ]; then
        [ -z "$VM" ] || tt_down "$VM"
        for c in ${TART_CLONES[@]+"${TART_CLONES[@]}"}; do tart_bin delete "$c" >/dev/null 2>&1; done
        TART_CLONES=()
        [ -z "$TART_SLOT" ] || rm -rf "$TART_SLOT"
        TART_SLOT=""
    elif [ "$LEASED" -eq 1 ]; then
        mux_reset
        vbox controlvm "$VM" poweroff >/dev/null 2>&1
        lease drop "$VM" >/dev/null 2>&1
        LEASED=0
    fi
    slot_close
    for c in ${TMP_DIRS[@]+"${TMP_DIRS[@]}"}; do rm -rf "$c"; done
    TMP_DIRS=()
}

extract_tree() {
    local dir
    mkdir -p "$HOME/himmel_tmp" && dir="$(TMPDIR="$HOME/himmel_tmp" tmpdir)" || return 1
    git -C "$1" archive "$2" | tar -x -C "$dir" || return 1
    printf '%s' "$dir"
}

stage_tree() { timed stage-tree stage_tree_run "$@"; }

stage_tree_run() {
    local top
    local -a paths=()
    while IFS= read -r top; do paths+=("$top"); done < <(cd "$1" && ls -A)
    if [ "$BE" = macos-tart ]; then
        local x
        local -a excl=()
        # shellcheck source=../lib/vm-guest-excludes.sh
        . "$HERE/../lib/vm-guest-excludes.sh" || return 1
        while IFS= read -r x; do excl+=("$x"); done < <(vm_guest_rsync_excludes)
        rsync -a --delete "${excl[@]}" -e "ssh -i ${HIMMEL_TART_SSH_KEY:-$HOME/.ssh/id_ed25519} -o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null" "$1/" "admin@$TART_IP:$GUEST_TREE/"
    else
        vm_stage_tree "$1" "$GUEST_TREE" vmux "ssh $MUXO" "$GUEST_USER@127.0.0.1" "${paths[@]}" >&2
    fi || return 1
    vexec "cd $GUEST_TREE && git init -q && git add -A && git -c user.email=t3@himmel.invalid -c user.name=t3 -c core.hooksPath=/dev/null commit -qm staged"
}

put_canary() {
    local f rc
    f="$(mktemp "$HOME/himmel_tmp/t3-canary.XXXXXX")" || return 1
    if ! { canary_env_gen "$f" && canary_env_check "$f"; }; then rm -f "$f"; say "canary .env failed its own check: refusing to send it"; return 1; fi
    vmux "cat > $GUEST_TREE/.env && chmod 600 $GUEST_TREE/.env" <"$f"
    rc=$?
    rm -f "$f"
    return "$rc"
}

seed_script() {
    cat <<'EOF'
set -e
mkdir -p "$HOME/.claude" "$HOME/.t3-harness"
echo "adopter file: install and uninstall must not touch it" >"$HOME/t3-adopter-keep.txt"
[ -e "$HOME/.claude.json" ] || echo '{}' >"$HOME/.claude.json"
f="$HOME/.claude/settings.json"
[ -f "$f" ] || echo '{}' >"$f"
jq '.env.T3_ADOPTER_CANARY = "keep" | .permissions.allow = (((.permissions.allow // []) + ["Bash(t3-adopter-canary:*)"]) | unique)' "$f" >"$f.t3"
mv "$f.t3" "$f"
jq -S . "$f" >"$HOME/.t3-harness/seed-settings.json"
EOF
}

seed_adopter() { vexec "$(seed_script)"; }

KEPT='{cleanupPeriodDays: 180}'
kept_after() { jq -er 'if any(.items[]; .id == "session-history-period") then "{cleanupPeriodDays: 180}" else "{}" end' "$1/scripts/install/manifest.json"; }

# shellcheck disable=SC2016
seed_settings_kept() { vexec 'q="del(.enabledPlugins | select(. == {})) | del(.extraKnownMarketplaces | select(. == {}))"; a=$(jq -S "$q" "$HOME/.claude/settings.json") && b=$(jq -S "'"$KEPT"' + . | $q" "$HOME/.t3-harness/seed-settings.json") && [ -n "$a" ] && diff <(echo "$a") <(echo "$b")'; }

# shellcheck disable=SC2016
seed_file_kept() { vexec 'grep -q "^adopter file:" "$HOME/t3-adopter-keep.txt"'; }

upgrade_base() {
    local mb
    mb="$(git -C "$1" merge-base "$2" origin/main 2>/dev/null)" || mb="$2"
    [ "$mb" != "$2" ] || mb="$(git -C "$1" rev-parse --verify "$2^1" 2>/dev/null)" || mb="$2"
    printf '%s' "$mb"
}

row() { STAGE_ROWS+=("$1:$2"); }

LAST_OUT="" LOG_DIR=""

run_stage() {
    local name="$1" cmd="$2" out rc t0
    t0="$(date +%s)"
    out="$(vexec "cd $GUEST_TREE && $cmd" 2>&1)"
    rc=$?
    if [ -n "$LOG_DIR" ]; then printf '%s\n' "$out" >"$LOG_DIR/$name.log"; fi
    printf '%s\n' "$out" | tail -n 4 >&2
    say "stage $name rc=$rc $(($(date +%s) - t0))s"
    row "$name" "$rc"
    LAST_OUT="$(printf '%s\n' "$out" | tail -n 3 | tr '\n' ' ' | cut -c1-300)"
    return "$rc"
}

inventory() { timed "inventory-$1" inventory_run "$@"; }

inventory_run() {
    local label="$1" dest="$2" out
    mkdir -p "$dest"
    # shellcheck disable=SC2016
    out="$(sed -n 's/^out=\(.*\)\$label$/\1/p' "$VM_DIR/lib/inventory.sh")"
    [ -n "$out" ] || { say "cannot read the inventory output path from inventory.sh"; return 1; }
    vmux "mkdir -p .t3-harness && cat >.t3-harness/inventory.sh" <"$VM_DIR/lib/inventory.sh" || return 1
    vexec "bash \$HOME/.t3-harness/inventory.sh $label >/dev/null" || return 1
    vmux "tar -C ${out%/*} -cf - ${out##*/}$label" | tar -x -C "$dest"
}

inv_offenders() {
    local out rows log="${2:-}" p left=""
    out="$(INVDIFF_BASE="$1" python3 -I "$VM_DIR/lib/invdiff.py" vanilla uninstalled 40 2>&1)" || { say "invdiff failed"; return 4; }
    rows="$(python3 -I "$HERE/t3-inv-offenders.py" "$1" "$INV_ALLOW" "$INV_ALLOW_DIRS" "$INV_ALLOW_PKGS" <<<"$out")" || { say "inventory row filter failed"; return 4; }
    while IFS= read -r p; do
        if [[ "$p" =~ ^(/(home/[^/]+|root))/(\.himmel/qmd-fork(/|$)|\.bun/install/global/node_modules/@tobilu/qmd$) ]] && [ -n "$log" ] \
            && grep -q -F -- "kept: ${BASH_REMATCH[1]}/.himmel/qmd-fork (" "$log" \
            && { [[ "$p" == */.himmel/qmd-fork* ]] || awk -F'\t' -v p="$p" -v t="${BASH_REMATCH[1]}/.himmel/qmd-fork" \
                '$1 == "l" && $4 == p && ($5 == t || $5 == t "/") { found = 1 } END { exit !found }' "$1/inv-uninstalled/home.meta"; }; then continue; fi
        left="$left$p"$'\n'
    done <<<"$rows"
    rows="$left"
    local _rc=0
    grep . <<<"$rows" || _rc=$?
    [ "$_rc" -le 1 ] || { say "inventory offender listing failed"; return 4; }
}

mac_leftovers() {
    local scan
    # shellcheck disable=SC2016
    scan='for p in "$HOME/.claude/himmel" "$HOME"/Library/LaunchAgents/*himmel* "$HOME"/.local/bin/himmel*; do [ -e "$p" ] && echo "$p"; done; command -v himmelctl; true'
    vmux "bash -c $(printf '%q' "$scan")"
}

os_release() {
    # shellcheck disable=SC2016
    OS_ID="$(vmux '. /etc/os-release && echo "$ID"' 2>/dev/null | head -n 1)"
    # shellcheck disable=SC2016
    OS_VER="$(vmux '. /etc/os-release && echo "$VERSION_ID"' 2>/dev/null | head -n 1)"
    [ -n "$OS_ID" ] || OS_ID=unknown
}

verdict() {
    local inv="$1" offenders=""
    if [ "$BE" = macos-tart ]; then
        offenders="$(mac_leftovers)" || return 4
    else
        inventory uninstalled "$inv" || { say "uninstalled inventory failed"; return 4; }
        offenders="$(inv_offenders "$inv" "${LOG_DIR:+$LOG_DIR/uninstall.log}")" || return 4
    fi
    if seed_settings_kept >&2; then
        offenders="$(grep -v -E '/\.claude/settings\.json$' <<<"$offenders" || true)"
    else
        offenders="$offenders"$'\n'"adopter settings not preserved by uninstall"
    fi
    seed_file_kept || offenders="$offenders"$'\n'"adopter file not preserved by uninstall"
    vexec 'test -f ~/.claude.json' || offenders="$offenders"$'\n'"adopter .claude.json not preserved by uninstall"
    grep . <<<"$offenders" || true
}

run_path() {
    local path="$1" from="$3" t_head="$4" t_from="$5" inv tag chain offenders="" fail=0 soft=0 setup=0 rc_base="" obs_base="" short="${2:0:12}"
    STAGE_ROWS=()
    LAST_OUT=""
    LOG_DIR="$VERIFY_HOME/$2/logs$(art_suffix)/$path"
    mkdir -p "$LOG_DIR" || return 4
    inv="$(TMPDIR="$HOME/himmel_tmp" tmpdir)" || return 4
    TMP_DIRS+=("$inv")
    tag="t3-run-$short-$path"
    chain="fresh: install@head -> uninstall"
    [ "$path" = upgrade ] && chain="upgrade: install@base -> upgrade@head -> uninstall"
    seed_adopter || { say "cannot seed the adopter files"; setup=1; }
    [ "$setup" -eq 1 ] || KEPT="$(kept_after "$t_head")" || { say "cannot read the install list of the head"; setup=1; }
    [ "$setup" -eq 1 ] || [ "$BE" = macos-tart ] || inventory vanilla "$inv" || { say "vanilla inventory failed"; setup=1; }
    if [ "$setup" -eq 0 ]; then
        if [ "$path" = upgrade ]; then
            rc_base=1
            if stage_tree "$t_from" && put_canary; then
                if run_stage install-base "$INSTALL_CMD"; then rc_base=0; else fail=1; fi
            else
                setup=1
            fi
            obs_base="install@$from: $LAST_OUT"
        elif stage_tree "$t_head" && put_canary; then
            run_stage install "$INSTALL_CMD" || fail=1
        else
            setup=1
        fi
    fi
    if [ "$fail$setup" = 00 ]; then run_stage doctor-installed "$DOCTOR_CMD" || soft=1; checkpoint "$tag" installed || setup=1; fi
    if [ "$fail$setup" = 00 ] && [ "$path" = upgrade ]; then
        if stage_tree "$t_head" && put_canary; then run_stage upgrade "$UPGRADE_CMD" || fail=1; else setup=1; fi
        if [ "$fail$setup" = 00 ]; then run_stage doctor-upgraded "$DOCTOR_CMD" || soft=1; checkpoint "$tag" upgraded || setup=1; fi
    fi
    if [ "$fail$setup" = 00 ]; then
        run_stage uninstall "$UNINSTALL_CMD" || fail=1
        vmux "rm -rf $GUEST_TREE" >/dev/null 2>&1
        offenders="$(verdict "$inv")" || setup=1
        if [ -n "$offenders" ]; then fail=1; say "uninstalled != vanilla: $(head -n 12 <<<"$offenders" | tr '\n' ' ')"; row inventory-diff 1; else row inventory-diff 0; fi
    fi
    if [ "$setup" -eq 1 ]; then rm -rf "$inv"; return 4; fi
    [ "$soft" -eq 0 ] || fail=1
    if [ "$fail" -eq 1 ]; then rm -rf "$LOG_DIR/inventory"; cp -R "$inv" "$LOG_DIR/inventory"; fi
    rm -rf "$inv"
    PATH_OBS_HEAD="$chain: ${STAGE_ROWS[*]-}" PATH_RC_BASE="$rc_base" PATH_OBS_BASE="$obs_base" PATH_OFFENDERS="$offenders"
    [ "$fail" -eq 1 ] || drop_checkpoints "$tag"
    return "$fail"
}

arch_note() {
    if [ "$BE" = linux-arch ] && [ "$OS_ID" != arch ]; then echo arch-unavailable; fi
}

art_suffix() { [ "$BE" = linux-arch ] || printf -- '-%s' "$BE"; }

write_artifact() {
    local repo="$1" head="$2" base_sha="$3" merge_base="$4" started="$5" rc="$6" obs_head="$7" rc_base="$8" obs_base="$9" dir
    dir="$VERIFY_HOME/$head"
    mkdir -p "$dir" || return 4
    jq -n --arg head "$head" --arg base "$base_sha" --arg mb "$merge_base" --argjson rc "$rc" --arg oh "$obs_head" --argjson rcb "${rc_base:-null}" --arg ob "$obs_base" \
        --arg cb "$(git -C "$repo" rev-parse "$head:scripts/himmelctl/bin.js" 2>/dev/null)" --arg hb "$(git hash-object "$HERE/t3-lifecycle-vm.sh")" \
        --arg distro "$OS_ID" --arg img "$VM@$VANILLA ($OS_ID $OS_VER)" --arg started "$started" --arg ended "$(now_iso)" \
        '{schema:1,tier:"T3",class:"lifecycle",check_path:"scripts/himmelctl/bin.js",check_blob:$cb,harness_blob:$hb,head:$head,base:$base,merge_base:$mb,rc_base:$rcb,rc_head:$rc,observable_base:$ob,observable_head:$oh,deterministic:false,creds:"canary",net:"nat",distro:$distro,image_or_snapshot_id:$img,started:$started,ended:$ended,cost_usd:0}' \
        >"$dir/t3$(art_suffix).json"
}

write_detail() {
    jq -n --arg plat "$BE" --arg vm "$VM" --arg os "$OS_ID" --arg note "$(arch_note)" --rawfile off <(printf '%s' "$2") --arg obs "$3" \
        '{platform:$plat,vm:$vm,guest_os:$os,note:$note,chains:($obs|split("; ")|map(select(length>0))),inventory_offenders:($off|split("\n")|map(select(length>0)))}' >"$VERIFY_HOME/$1/t3$(art_suffix)-detail.json"
}

t3_run_head() {
    local repo="$1" head="$2" from="$3" path="$4" t_head t_from mb started rc=0 p ooff="" obsh="" rcb="" obsb=""
    local -a paths
    local r
    if [ "$path" != fresh ] && [ "$from" = "$head" ]; then say "upgrade base equals the head $head: pass an earlier --from or --path fresh"; return 4; fi
    started="$(now_iso)"
    mb="$(git -C "$repo" merge-base "$head" origin/main 2>/dev/null || echo "$from")"
    t_head="$(extract_tree "$repo" "$head")" || return 4
    TMP_DIRS+=("$t_head")
    t_from="$(extract_tree "$repo" "$from")" || return 4
    TMP_DIRS+=("$t_from")
    if [ "$path" = both ]; then paths=(fresh upgrade); else paths=("$path"); fi
    for p in "${paths[@]}"; do
        if [ "$BE" = macos-tart ]; then timed bring-up tt_bring_up || { rc=4; break; }; else timed bring-up lx_bring_up || { rc=4; break; }; fi
        os_release
        [ -z "$(arch_note)" ] || say "ARCH-UNAVAILABLE: $VM runs $OS_ID $OS_VER, so this run is NOT Arch coverage"
        run_path "$p" "$head" "$from" "$t_head" "$t_from"
        r=$?
        [ "$r" -ne 4 ] || { rc=4; break; }
        [ "$r" -eq 0 ] || rc=1
        obsh="$obsh$PATH_OBS_HEAD; "
        if [ -n "$PATH_RC_BASE" ]; then rcb="$PATH_RC_BASE" obsb="$PATH_OBS_BASE"; fi
        ooff="$ooff$PATH_OFFENDERS"$'\n'
        [ "$BE" != macos-tart ] || { tt_down "$VM"; tart_bin delete "$VM" >/dev/null 2>&1; TART_CLONES=(); }
    done
    rm -rf "$t_head" "$t_from"
    [ "$rc" -eq 4 ] && return 4
    write_artifact "$repo" "$head" "$from" "$mb" "$started" "$rc" "$obsh" "$rcb" "$obsb" || return 4
    write_detail "$head" "$ooff" "$obsh"
    say "wrote $VERIFY_HOME/$head/t3$(art_suffix).json (rc_head=$rc, $VM $OS_ID $OS_VER)"
    return "$rc"
}

t3_main() {
    local platform=linux-arch repo="$REPO_ROOT" head="" from="" path=both dry=0 pickonly=0 tmp
    WANT_VM="" REFRESH_VANILLA=0
    while [ $# -gt 0 ]; do
        case "$1" in
            --platform) platform="${2:-}"; shift ;;
            --vm) WANT_VM="${2:-}"; shift ;;
            --head) head="${2:-}"; shift ;;
            --from) from="${2:-}"; shift ;;
            --path) path="${2:-}"; shift ;;
            --repo) repo="${2:-}"; shift ;;
            --refresh-vanilla) REFRESH_VANILLA=1 ;;
            --dry-run) dry=1 ;;
            --pick-vm) pickonly=1 ;;
            --gen-canary-env) canary_env_gen "${2:?--gen-canary-env needs a path}" && canary_env_check "$2"; return $? ;;
            *) say "unknown argument: $1"; return 2 ;;
        esac
        shift
    done
    pool_require || return 2
    if [ "$pickonly" -eq 1 ]; then pick_vm "$WANT_VM"; return; fi
    case "$platform" in linux-arch | macos-tart) ;; *) say "--platform must be linux-arch or macos-tart"; return 2 ;; esac
    case "$path" in fresh | upgrade | both) ;; *) say "--path must be fresh, upgrade or both"; return 2 ;; esac
    head="$(git -C "$repo" rev-parse "${head:-HEAD}" 2>/dev/null)" || { say "cannot resolve the head in $repo"; return 2; }
    [ -n "$from" ] || from="$(upgrade_base "$repo" "$head")"
    from="$(git -C "$repo" rev-parse "$from" 2>/dev/null)" || { say "cannot resolve --from"; return 2; }
    if [ "$dry" -eq 1 ]; then
        tmp="$(mktemp "${TMPDIR:-$HOME/himmel_tmp}/t3-canary.XXXXXX")" || return 4
        { canary_env_gen "$tmp" && canary_env_check "$tmp"; } || { rm -f "$tmp"; return 4; }
        rm -f "$tmp"
        printf 'platform=%s path=%s head=%s base=%s\n' "$platform" "$path" "$head" "$from"
        [ "$path" = upgrade ] || printf 'fresh: vanilla -> seed adopter files -> install[%s] -> doctor -> uninstall[%s] -> inventory diff (uninstalled == vanilla)\n' "$INSTALL_CMD" "$UNINSTALL_CMD"
        [ "$path" = fresh ] || printf 'upgrade: vanilla -> seed adopter files -> install@base -> doctor -> upgrade@head[%s] -> doctor -> uninstall -> inventory diff (uninstalled == vanilla)\n' "$UPGRADE_CMD"
        if [ "$platform" = macos-tart ]; then tart_guard || return 3; else free_candidates | head -n 1 | sed 's/^/next free clean room: /'; fi
        return 0
    fi
    trap be_release EXIT
    trap 'exit 143' HUP INT TERM
    be_acquire "$platform" || return 3
    t3_run_head "$repo" "$head" "$from" "$path"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then t3_main "$@"; fi
