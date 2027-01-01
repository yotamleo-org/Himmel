#!/usr/bin/env bash
# vm-clone.sh — SOURCED library: the VirtualBox linked-clone / restore / ssh primitives shared by after-report.sh and its siblings.
# Sets no shell options and installs no traps; the caller sources port-alloc.sh and vm-lock.sh first and may define fail().
# A clone slot is held on fd 201 (state folder) and fd 202 (old place, vm_ar_old_lock_file); llm-slim-vm.sh closes both for its child.

REPO_ROOT="${REPO_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)}"
# shellcheck source=scripts/lib/vm-mode.sh
. "$(dirname "${BASH_SOURCE[0]}")/../../lib/vm-mode.sh"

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
    "$HIMMEL_VM_PYTHON" -I -c "
import sys
_repo_root = sys.argv.pop(1)
sys.path.insert(0, _repo_root + '/scripts/lib')
import vbox
$code
" "$REPO_ROOT" "$@"
}

vm_legacy_tmp() {
    printf '/tmp\n'
}

vm_private_dir() {
    [ ! -L "$1" ] || return 1
    [ -d "$1" ] || { mkdir -p "${1%/*}" && mkdir -m 700 "$1"; } 2>/dev/null
    [ -d "$1" ] && [ ! -L "$1" ] && [ -O "$1" ] && chmod 700 "$1" 2>/dev/null
}

_vm_lock_file_ok() {
    if [ -L "$1" ] || { [ -e "$1" ] && [ ! -O "$1" ]; }; then
        echo "ERROR: vm-clone: refusing lock file $1: a symbolic link or not owned by this user" >&2
        return 1
    fi
}

vm_ar_lock_file() {
    local dir
    if [ -n "${HIMMEL_VM_AR_LOCK_DIR:-}" ]; then
        mkdir -p "$HIMMEL_VM_AR_LOCK_DIR" || { echo "ERROR: vm-clone: cannot create lock directory $HIMMEL_VM_AR_LOCK_DIR" >&2; return 1; }
        printf '%s/%s\n' "$HIMMEL_VM_AR_LOCK_DIR" "$1"
        return 0
    fi
    if [ -z "${HOME:-}" ]; then
        dir="$(vm_legacy_tmp)"
    else
        dir="$HOME/.himmel/state/vm-locks"
        vm_private_dir "$dir" || { echo "ERROR: vm-clone: refusing lock directory $dir: a symbolic link, not owned by this user, or not creatable with mode 700" >&2; return 1; }
    fi
    _vm_lock_file_ok "$dir/$1" || return 1
    printf '%s/%s\n' "$dir" "$1"
}

vm_ar_old_lock_file() {
    local old
    [ -z "${HIMMEL_VM_AR_LOCK_DIR:-}" ] && [ -n "${HOME:-}" ] || return 0
    old="$(vm_legacy_tmp)/$1"
    _vm_lock_file_ok "$old" || return 1
    printf '%s\n' "$old"
}

vm_slot_acquire() {
    local max="" slot_wait deadline i lockfile old rc held
    vm_pool_load
    [ -z "$VM_POOL_ERROR" ] || _vm_fail "vm.pool config error: $VM_POOL_NOTE (fix ~/.himmel/config.json, docs/setup/vms.md)"
    max="$VM_POOL_MAX"
    case "$max" in
        ''|*[!0-9]*|0) _vm_fail "HIMMEL_VM_AR_MAX must be a positive integer, got '$max'" ;;
    esac
    command -v flock >/dev/null 2>&1 || _vm_fail "'flock' not found on PATH — required to claim a clone slot (scripts/vm/after-report.sh's platform guard assumes it; install util-linux or equivalent)"
    slot_wait="${HIMMEL_VM_AR_SLOT_WAIT:-7200}"
    CLONE_IDX=""
    CLONE_FD=""
    CLONE_OLD_FD=""
    deadline=$(( $(date +%s) + slot_wait ))
    while [ -z "$CLONE_IDX" ]; do
        i=1
        while [ "$i" -le "$max" ]; do
            lockfile=$(vm_ar_lock_file "himmel-vm-ar-$i.lock") || _vm_fail "cannot use the lock file of clone slot $i"
            old=$(vm_ar_old_lock_file "himmel-vm-ar-$i.lock") || _vm_fail "cannot use the old lock file of clone slot $i"
            { exec 201>"$lockfile"; } 2>/dev/null || _vm_fail "cannot open lock file $lockfile"
            [ -z "$old" ] || { exec 202>"$old"; } 2>/dev/null || _vm_fail "cannot open lock file $old"
            held="$lockfile"
            # prim-ok: nonblocking multi-slot probe retains the winning fds in the caller; with_lock blocks inside a subshell.
            if flock -n 201 && { [ -z "$old" ] || { held="$old"; flock -n 202; }; }; then
                CLONE_IDX=$i
                CLONE_FD=201
                [ -z "$old" ] || CLONE_OLD_FD=202
                break
            else
                rc=$?
            fi
            [ "$rc" -eq 1 ] || _vm_fail "cannot lock $held (lock call exit $rc)"
            [ -z "$old" ] || exec 202>&-
            exec 201>&-
            i=$((i + 1))
        done
        if [ -n "$CLONE_IDX" ]; then
            break
        fi
        [ "$(date +%s)" -lt "$deadline" ] || _vm_fail "all $max clone slot(s) busy after ${slot_wait}s (HIMMEL_VM_AR_MAX=$max)"
        sleep 5
    done
    CLONE_NAME="$VM_POOL_PREFIX$CLONE_IDX"
}

vm_slot_release() {
    if [ -n "${CLONE_FD:-}" ]; then
        [ -z "${CLONE_OLD_FD:-}" ] || exec 202>&-
        exec 201>&-
        CLONE_FD=""
        CLONE_OLD_FD=""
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

# shellcheck disable=SC2029,SC2153 # deliberate: the remote command string is built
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
    "$runner" "rm -rf $remote_dir && mkdir -p $remote_dir" || return 1
    if [ -n "$rsync_e" ] && command -v rsync >/dev/null 2>&1 && "$runner" 'command -v rsync >/dev/null 2>&1'; then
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
