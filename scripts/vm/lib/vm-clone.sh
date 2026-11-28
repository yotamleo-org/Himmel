#!/usr/bin/env bash
# vm-clone.sh — SOURCED library: the VirtualBox linked-clone / restore / ssh
# primitives, extracted from scripts/vm/after-report.sh
# so a second consumer (the S9b install-provenance harness) shares ONE copy of
# the incident-hardened code instead of forking it. Behaviour is unchanged:
# after-report.sh and its tests are the proof (see scripts/vm/test-after-report.sh).
#
# Sets no shell options and installs no traps — those stay the caller's.
#
# Caller contract
#   - sources scripts/vm/port-alloc.sh and scripts/vm/vm-lock.sh BEFORE calling
#     vm_clone_ensure (vm_ar_* / vm_lock_* functions); the vm-lock around the
#     clone name, and the EXIT trap that powers the clone off and releases it,
#     are the caller's (after-report.sh owns them).
#   - may define fail() (one string arg, must exit): every refusal in this lib
#     goes through it, so the caller keeps its own message frame and host
#     fallback. Without one, a refusal prints `ERROR: vm-clone: <reason>` and
#     exits 1.
#
# Callers of vm_clone_ensure: after-report.sh, ci-runner.sh, provenance-roundtrip.sh,
# chief-kit/vm-runner.sh (all take the allocator's port) and claudex-guest.sh (the one
# caller that passes a fixed port: himmel-claudex on 2229).
#
# Globals (in / out)
#   in : SOURCE_VM  the base VM the clones link to          (vm_clone_ensure)
#        GUEST_USER the guest login                          (vm_ssh, vm_scp)
#   out: VBOXMANAGE, HIMMEL_VM_PYTHON                        (vm_env_init)
#        CLONE_IDX, CLONE_FD, CLONE_NAME                     (vm_slot_acquire)
#        PORT  the clone's loopback ssh forward              (vm_restore)
#   Every env knob keeps its existing name: HIMMEL_VM_AR_{MAX,SOURCE_VM,SNAPSHOT,
#   GUEST_USER,SSH_KEY,SSH_WAIT,SLOT_WAIT,LOCK_DIR,RAM_MB,LIVE,VBOXMANAGE_DEFAULT},
#   VBOXMANAGE_PATH, HIMMEL_VM_PYTHON.
#
# Functions
#   vm_env_init        VBoxManage guard + binary + venv-python checks
#   vbox_py <code> [argv...]   run a scripts/lib/vbox.py snippet through the venv python
#   vm_slot_acquire    claim a free clone slot 1..HIMMEL_VM_AR_MAX (flock; a cap, not a FIFO)
#   vm_slot_release    close the slot's fd
#   vm_clone_ensure <snapshot> [port]  create $CLONE_NAME (linked clone + forward + baseline) if absent; [port] pins the forward
#   vm_restore <snapshot>       verify the baseline exists, restore it, read $PORT
#   vm_boot            RAM budget check, start the clone, wait for ssh
#   vm_ssh <cmd...>    run a command on the guest (stdin passes through)
#   vm_scp <guest-path> <local-path>   copy one file guest -> host
#   vm_stage_tree <repo> <remote_dir> <runner> <rsync_e> <rsync_host> <path>...
#                      stage repo paths onto a guest, then assert it carries no host secret

REPO_ROOT="${REPO_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)}"

_vm_fail() {
    if declare -F fail >/dev/null 2>&1; then
        fail "$1"
    fi
    echo "ERROR: vm-clone: $1" >&2
    exit 1
}

vm_env_init() {
    HIMMEL_VM_AR_VBOXMANAGE_DEFAULT="${HIMMEL_VM_AR_VBOXMANAGE_DEFAULT:-/usr/bin/VBoxManage}"
    if [ -z "${VBOXMANAGE_PATH:-}" ] && [ "${HIMMEL_VM_AR_LIVE:-0}" != "1" ]; then
        _vm_fail "VBOXMANAGE_PATH is unset and HIMMEL_VM_AR_LIVE is not '1' — refusing to fall through to a real VBoxManage. Set VBOXMANAGE_PATH explicitly (a real path, or a stub for testing), or HIMMEL_VM_AR_LIVE=1 to run for real."
    fi
    VBOXMANAGE="${VBOXMANAGE_PATH:-$HIMMEL_VM_AR_VBOXMANAGE_DEFAULT}"
    case "$VBOXMANAGE" in
        /*|[A-Za-z]:*) ;;
        */*) VBOXMANAGE="$PWD/$VBOXMANAGE" ;;
    esac
    export VBOXMANAGE_PATH="$VBOXMANAGE"
    command -v "$VBOXMANAGE" >/dev/null 2>&1 || [ -x "$VBOXMANAGE" ] \
        || _vm_fail "VBoxManage not found at '$VBOXMANAGE' (set VBOXMANAGE_PATH)"

    HIMMEL_VM_PYTHON="${HIMMEL_VM_PYTHON:-$HOME/.himmel/vm-venv/bin/python}"
    [ -x "$HIMMEL_VM_PYTHON" ] \
        || _vm_fail "venv python not found/executable at '$HIMMEL_VM_PYTHON' (needed to drive scripts/lib/vbox.py; set HIMMEL_VM_PYTHON)"
}

vbox_py() {
    local code="$1"; shift
    "$HIMMEL_VM_PYTHON" -c "
import sys
_repo_root = sys.argv.pop(1)
sys.path.insert(0, _repo_root + '/scripts/lib')
import vbox
$code
" "$REPO_ROOT" "$@"
}

vm_slot_acquire() {
    local max="${HIMMEL_VM_AR_MAX:-2}" lock_dir slot_wait deadline i fd lockfile
    case "$max" in
        ''|*[!0-9]*|0) _vm_fail "HIMMEL_VM_AR_MAX must be a positive integer, got '$max'" ;;
    esac
    command -v flock >/dev/null 2>&1 || _vm_fail "'flock' not found on PATH — required to claim a clone slot (scripts/vm/after-report.sh's platform guard assumes it; install util-linux or equivalent)"
    lock_dir="${HIMMEL_VM_AR_LOCK_DIR:-/tmp}"
    mkdir -p "$lock_dir" || _vm_fail "cannot create lock directory $lock_dir"
    slot_wait="${HIMMEL_VM_AR_SLOT_WAIT:-7200}"
    CLONE_IDX=""
    CLONE_FD=""
    deadline=$(( $(date +%s) + slot_wait ))
    while [ -z "$CLONE_IDX" ]; do
        i=1
        while [ "$i" -le "$max" ]; do
            lockfile="$lock_dir/himmel-vm-ar-$i.lock"
            fd=$(( 200 + i ))
            eval "exec $fd>$(printf '%q' "$lockfile")" 2>/dev/null || _vm_fail "cannot open lock file $lockfile"
            # prim-ok: nonblocking multi-slot probe retains the winning fd in the caller; with_lock blocks inside a subshell.
            if flock -n "$fd"; then
                CLONE_IDX=$i
                CLONE_FD=$fd
                break
            fi
            eval "exec $fd>&-"
            i=$((i + 1))
        done
        if [ -n "$CLONE_IDX" ]; then
            break
        fi
        [ "$(date +%s)" -lt "$deadline" ] || _vm_fail "all $max clone slot(s) busy after ${slot_wait}s (HIMMEL_VM_AR_MAX=$max)"
        sleep 5
    done
    CLONE_NAME="himmel-ar-$CLONE_IDX"
}

vm_slot_release() {
    if [ -n "${CLONE_FD:-}" ]; then
        eval "exec $CLONE_FD>&-" 2>/dev/null || true
        CLONE_FD=""
    fi
}

_vm_registry_lock() {
    local _rc
    vm_lock_acquire_waiting "himmel-vm-registry"
    _rc=$?
    case "$_rc" in
        0) ;;
        5) _vm_fail "timed out waiting for the vm-lock on 'himmel-vm-registry' while $1" ;;
        *) _vm_fail "could not acquire the vm-lock on 'himmel-vm-registry' while $1" ;;
    esac
}

vm_clone_ensure() {
    local snapshot="$1" want_port="${2:-}" _port_rc _have _claimed
    case "$want_port" in
        *[!0-9]*) _vm_fail "vm_clone_ensure: port argument must be a number, got '$want_port'" ;;
    esac
    if [ "${#want_port}" -gt 5 ]; then
        _vm_fail "vm_clone_ensure: port argument must be at most 5 digits, got '$want_port'"
    fi
    if [ -n "$want_port" ]; then
        want_port=$((10#$want_port))
        if [ "$want_port" -lt 1 ] || [ "$want_port" -gt 65535 ]; then
            _vm_fail "vm_clone_ensure: port must be between 1 and 65535, got '$want_port'"
        fi
    fi
    if vm_ar_vm_exists "$CLONE_NAME"; then
        if [ -n "$want_port" ]; then
            _have=$(vbox_py '
fw = vbox.get_forwards(sys.argv[1])
ssh_fwds = [f for f in fw if f[1] == "tcp" and f[5] == "22" and f[2] == "127.0.0.1"]
sys.exit(1) if not ssh_fwds else print(ssh_fwds[0][3])
' "$CLONE_NAME") || _vm_fail "$CLONE_NAME exists but has no loopback ssh (tcp/22) NAT forward, cannot confirm port $want_port"
            [ "$_have" = "$want_port" ] \
                || _vm_fail "$CLONE_NAME already exists with ssh forward $_have, not the requested $want_port"
            _vm_registry_lock "checking port $want_port of the existing $CLONE_NAME"
            _claimed=$(vm_ar_claimed_ports)
            _port_rc=$?
            if [ "$_port_rc" -ne 0 ]; then
                vm_lock_release "himmel-vm-registry"
                _vm_fail "could not enumerate the registered NAT forwards to check port $want_port"
            fi
            if [ "$(grep -cx "$want_port" <<< "$_claimed")" -gt 1 ]; then
                vm_lock_release "himmel-vm-registry"
                _vm_fail "port $want_port of the existing $CLONE_NAME is also on another registered VM's NAT forward"
            fi
            vm_lock_release "himmel-vm-registry"
        fi
        return 0
    fi
    _vm_registry_lock "creating $CLONE_NAME"
    if [ -n "$want_port" ]; then
        _claimed=$(vm_ar_claimed_ports)
        _port_rc=$?
        if [ "$_port_rc" -ne 0 ]; then
            vm_lock_release "himmel-vm-registry"
            _vm_fail "could not enumerate the registered NAT forwards to check port $want_port"
        fi
        if grep -qx "$want_port" <<< "$_claimed"; then
            vm_lock_release "himmel-vm-registry"
            _vm_fail "port $want_port is already on a registered NAT forward — refusing to create $CLONE_NAME on it"
        fi
        PORT="$want_port"
    else
        PORT=$(vm_ar_next_ports 1)
        _port_rc=$?
        if [ "$_port_rc" -ne 0 ]; then
            vm_lock_release "himmel-vm-registry"
            _vm_fail "port allocation failed"
        fi
    fi
    if ! (cd "$HOME" && "$VBOXMANAGE" clonevm "$SOURCE_VM" --snapshot "$snapshot" --options link \
            --name "$CLONE_NAME" --register); then
        vm_lock_release "himmel-vm-registry"
        _vm_fail "clonevm $SOURCE_VM -> $CLONE_NAME failed"
    fi
    if ! vbox_py 'vbox.ensure_persistent_forward(sys.argv[1], "ssh", int(sys.argv[2]), 22)' "$CLONE_NAME" "$PORT"; then
        vm_lock_release "himmel-vm-registry"
        _vm_fail "could not set the persistent NAT forward on $CLONE_NAME (port $PORT)"
    fi
    if ! (cd "$HOME" && "$VBOXMANAGE" snapshot "$CLONE_NAME" take "$snapshot"); then
        vm_lock_release "himmel-vm-registry"
        _vm_fail "could not take the baseline '$snapshot' snapshot on the new clone $CLONE_NAME"
    fi
    vm_lock_release "himmel-vm-registry"
}

vm_restore() {
    local snapshot="$1"
    vbox_py '
names = vbox.list_snapshots(sys.argv[1])
sys.exit(1) if sys.argv[2] not in names else None
' "$CLONE_NAME" "$snapshot" || _vm_fail "snapshot '$snapshot' does not exist on $CLONE_NAME — check HIMMEL_VM_AR_SNAPSHOT (or that the clone predates a base-snapshot rename)"
    vbox_py 'vbox.restore_snapshot(sys.argv[1], sys.argv[2])' "$CLONE_NAME" "$snapshot" \
        || _vm_fail "restore_snapshot($CLONE_NAME, $snapshot) failed"

    PORT=$(vbox_py '
fw = vbox.get_forwards(sys.argv[1])
ssh_fwds = [f for f in fw if f[1] == "tcp" and f[5] == "22" and f[2] == "127.0.0.1"]
sys.exit(1) if not ssh_fwds else print(ssh_fwds[0][3])
' "$CLONE_NAME") || _vm_fail "$CLONE_NAME is registered but has no loopback ssh (tcp/22) NAT forward — remove it manually or fix scripts/vm/after-report.sh's port bookkeeping"
}

vm_boot() {
    local free_mb ssh_wait
    HIMMEL_VM_AR_RAM_MB="${HIMMEL_VM_AR_RAM_MB:-4096}"
    if [ -r /proc/meminfo ]; then
        free_mb=$(awk '/^MemAvailable:/ { print int($2 / 1024) }' /proc/meminfo)
        if [ -n "$free_mb" ] && [ "$free_mb" -lt "$HIMMEL_VM_AR_RAM_MB" ]; then
            _vm_fail "only ${free_mb}MB free host RAM, below the HIMMEL_VM_AR_RAM_MB=${HIMMEL_VM_AR_RAM_MB}MB per-clone budget — refusing to boot $CLONE_NAME"
        fi
    fi

    ssh_wait="${HIMMEL_VM_AR_SSH_WAIT:-180}"
    vbox_py '
vbox.ensure_running(sys.argv[1])
print(vbox.wait_for_ssh("127.0.0.1", int(sys.argv[2]), timeout=int(sys.argv[3])))
' "$CLONE_NAME" "$PORT" "$ssh_wait" >/dev/null || _vm_fail "$CLONE_NAME did not answer ssh on 127.0.0.1:$PORT after boot (waited ${ssh_wait}s)"
}

# shellcheck disable=SC2029 # deliberate: the remote command string is built
vm_ssh() {
    ssh -i "${HIMMEL_VM_AR_SSH_KEY:-$HOME/.ssh/id_ed25519}" -p "$PORT" \
        -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
        -o ConnectTimeout=15 -o ServerAliveInterval=30 -o ServerAliveCountMax=20 -o BatchMode=yes \
        "${GUEST_USER}@127.0.0.1" "$@"
}

vm_scp() {
    scp -i "${HIMMEL_VM_AR_SSH_KEY:-$HOME/.ssh/id_ed25519}" -P "$PORT" \
        -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
        -o ConnectTimeout=15 -o BatchMode=yes \
        "${GUEST_USER}@127.0.0.1:$1" "$2"
}

vm_stage_tree() {
    local repo="$1" remote_dir="$2" runner="$3" rsync_e="$4" rsync_host="$5" _x _p
    shift 5
    local -a rsync_excl=() tar_excl=() rsync_src=() _st=()
    declare -F vm_guest_rsync_excludes >/dev/null 2>&1 \
        || . "$repo/scripts/lib/vm-guest-excludes.sh" \
        || { echo "==> REFUSING: cannot load scripts/lib/vm-guest-excludes.sh; nothing was copied" >&2; return 1; }
    while IFS= read -r _x; do rsync_excl+=("$_x"); done < <(vm_guest_rsync_excludes)
    while IFS= read -r _x; do tar_excl+=("$_x"); done < <(vm_guest_tar_excludes)
    if [ "${#rsync_excl[@]}" -eq 0 ] || [ "${#tar_excl[@]}" -eq 0 ]; then
        echo "==> REFUSING: the secret-exclusion list is empty; nothing was copied" >&2; return 1
    fi

    echo "[stage] copying worktree to $remote_dir ..."
    "$runner" "rm -rf $remote_dir && mkdir -p $remote_dir"
    if command -v rsync >/dev/null 2>&1 && "$runner" 'command -v rsync >/dev/null 2>&1'; then
        for _p in "$@" .env.example; do rsync_src+=("$repo/./$_p"); done
        rsync -azR -e "$rsync_e" --exclude '.git' --exclude 'node_modules' --exclude 'dist' \
            "${rsync_excl[@]}" "${rsync_src[@]}" "$rsync_host:$remote_dir/" \
            || { echo "==> STAGE FAILED (rsync): the copy to the guest did not complete" >&2; return 1; }
    else
        tar -C "$repo" --exclude=.git --exclude=node_modules --exclude=dist \
            "${tar_excl[@]}" -cf - "$@" | "$runner" "tar -C $remote_dir -xf -"
        _st=("${PIPESTATUS[@]}")
        if [ "${_st[0]}" -ne 0 ] || [ "${_st[1]}" -ne 0 ]; then
            echo "==> STAGE FAILED (tar): the copy to the guest did not complete" >&2; return 1
        fi
        "$runner" "cat > $remote_dir/.env.example" 2>/dev/null < "$repo/.env.example" \
            || { echo "==> STAGE FAILED (tar): the copy to the guest did not complete" >&2; return 1; }
    fi
    vm_guest_assert_clean "$runner" "$remote_dir" full || return 1
}
