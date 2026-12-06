#!/usr/bin/env bash
# dry-run-restore.sh — prove a clone can be restored/booted/reached over ssh
# and then powered back off, WITHOUT touching its guest filesystem at all
# (written to verify himmel-ar-1's usability after it was
# interrupted mid-restore_snapshot during the after-report.sh incident this
# ticket's hardening responds to; the operator runs this, not this session).
#
# Platform guard (linux-only): drives VirtualBox via VBoxManage/vbox.py and
# ssh-probes the guest on the Linux station. Same sibling as after-report.sh.
#
# Does exactly four real VBoxManage-touching things, in order, all under the
# SAME vm-lock as after-report.sh (scripts/vm/vm-lock.sh) so it can never
# race a live after-report.sh run against the same clone:
#   1. restore_snapshot(<vm>, <snapshot>)
#   2. ensure_running(<vm>)
#   3. wait_for_ssh(127.0.0.1, <port>)   -- proves the guest actually boots
#      and its sshd answers; NEVER logs in, NEVER touches the guest checkout
#   4. power_off(<vm>)                   -- always, even on failure
#
# Usage: scripts/vm/dry-run-restore.sh <vm-name> [snapshot]
#   snapshot defaults to HIMMEL_VM_AR_SNAPSHOT or "suite-ready-v4" (the
#   current default) — NOT "suite-ready" (v1, kept
#   deliberately, never deleted: himmel-ar-1's disk chain still runs back
#   through it), which pinned netplan to the SOURCE VM's own MAC and so could
#   never answer ssh from any clone at all; NOT "suite-ready-v2" (fixed that,
#   but still exists on ubuntu_new, superseded); and NOT "suite-ready-v3"
#   (also kept, also superseded) — a linked clone also inherits the source's
#   /etc/machine-id and ssh host keys verbatim, an identity collision v2
#   predates and v3 fixed by shipping unpersonalised (machine-id zeroed, host
#   keys removed, a first-boot oneshot regenerating both). That is why a
#   clone's OWN baseline snapshot must be taken AFTER its first boot, not
#   before — a rule v4 inherits unchanged. v4 adds Guest
#   Additions, bidirectional clipboard AND drag-and-drop as machine config, a
#   tty1 auto-login console, and node 24.20.0 + npm 11.19.0 + bun 1.4.2 +
#   Claude Code 2.1.263 on top, closing the runtime-skew gap (v3
#   shipped node 18.19.1 against this repo's .nvmrc pin of 24). See
#   after-report.sh's own header for the full image-level explanation and
#   the migration record (himmel-ar-1 was deleted and re-cloned
#   from the golden v4 image, identity verified regenerated, not a rename of
#   the snapshot name). This script itself verifies the named snapshot
#   actually exists on <vm-name> before touching anything (see the
#   vbox.list_snapshots check below) rather than assuming.
#
# Same opt-in guard as after-report.sh: an
# unset VBOXMANAGE_PATH requires HIMMEL_VM_AR_LIVE=1 to fall through to the
# real default. Env otherwise mirrors after-report.sh's own knobs
# (VBOXMANAGE_PATH, HIMMEL_VM_PYTHON, HIMMEL_VM_AR_SSH_WAIT, the HIMMEL_VM_LOCK*
# family) — see that script's header for the full list and defaults.
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

VM_NAME="${1:-}"
SNAPSHOT="${2:-${HIMMEL_VM_AR_SNAPSHOT:-suite-ready-v4}}"
[ -n "$VM_NAME" ] || { echo "usage: scripts/vm/dry-run-restore.sh <vm-name> [snapshot]" >&2; exit 2; }

fail() {
    echo "ERROR: dry-run-restore for '$VM_NAME' did not complete: $1" >&2
    printf 'DRY-RUN FAILED: %s\n' "$1"
    exit 1
}

HIMMEL_VM_AR_VBOXMANAGE_DEFAULT="${HIMMEL_VM_AR_VBOXMANAGE_DEFAULT:-/usr/bin/VBoxManage}"
if [ -z "${VBOXMANAGE_PATH:-}" ] && [ "${HIMMEL_VM_AR_LIVE:-0}" != "1" ]; then
    fail "VBOXMANAGE_PATH is unset and HIMMEL_VM_AR_LIVE is not '1' — refusing to fall through to a real VBoxManage. Set VBOXMANAGE_PATH explicitly, or HIMMEL_VM_AR_LIVE=1 to run for real."
fi
VBOXMANAGE="${VBOXMANAGE_PATH:-$HIMMEL_VM_AR_VBOXMANAGE_DEFAULT}"
export VBOXMANAGE_PATH="$VBOXMANAGE"
command -v "$VBOXMANAGE" >/dev/null 2>&1 || [ -x "$VBOXMANAGE" ] \
    || fail "VBoxManage not found at '$VBOXMANAGE' (set VBOXMANAGE_PATH)"

HIMMEL_VM_PYTHON="${HIMMEL_VM_PYTHON:-$HOME/.himmel/vm-venv/bin/python}"
[ -x "$HIMMEL_VM_PYTHON" ] \
    || fail "venv python not found/executable at '$HIMMEL_VM_PYTHON' (set HIMMEL_VM_PYTHON)"

# shellcheck source=scripts/vm/vm-lock.sh
. "$REPO_ROOT/scripts/vm/vm-lock.sh"
# shellcheck source=scripts/vm/port-alloc.sh
. "$REPO_ROOT/scripts/vm/port-alloc.sh"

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

vm_ar_vm_exists "$VM_NAME" || fail "'$VM_NAME' is not a registered VBoxManage VM"

vm_lock_acquire_waiting "$VM_NAME"
_lock_rc=$?
case "$_lock_rc" in
    0) ;;
    5) fail "timed out waiting for the vm-lock on '$VM_NAME' (HIMMEL_VM_LOCK_WAIT=${HIMMEL_VM_LOCK_WAIT:-0}s)" ;;
    *) fail "could not acquire the vm-lock on '$VM_NAME' — see the REFUSED line above" ;;
esac

BOOTED=0

# shellcheck disable=SC2317,SC2329 # invoked indirectly via `trap cleanup EXIT`
cleanup() {
    local rc=$?
    if [ "$BOOTED" -eq 1 ]; then
        vbox_py '
try:
    vbox.power_off(sys.argv[1])
except Exception as e:
    print(f"WARN: power_off {sys.argv[1]} failed: {e}", file=sys.stderr)
' "$VM_NAME" 2>&1 >&2 || true
    fi
    vm_lock_release "$VM_NAME"
    exit "$rc"
}
trap cleanup EXIT
trap 'exit 143' TERM
trap 'exit 130' INT

vbox_py '
names = vbox.list_snapshots(sys.argv[1])
sys.exit(1) if sys.argv[2] not in names else None
' "$VM_NAME" "$SNAPSHOT" || fail "snapshot '$SNAPSHOT' does not exist on $VM_NAME — check the snapshot argument (or that this clone predates a base-snapshot rename)"

echo "1/4 restoring '$VM_NAME' to snapshot '$SNAPSHOT'..."
vbox_py 'vbox.restore_snapshot(sys.argv[1], sys.argv[2])' "$VM_NAME" "$SNAPSHOT" \
    || fail "restore_snapshot($VM_NAME, $SNAPSHOT) failed"
echo "    OK"

PORT=$(vbox_py '
fw = vbox.get_forwards(sys.argv[1])
ssh_fwds = [f for f in fw if f[1] == "tcp" and f[5] == "22" and f[2] == "127.0.0.1"]
sys.exit(1) if not ssh_fwds else print(ssh_fwds[0][3])
' "$VM_NAME") || fail "'$VM_NAME' has no loopback ssh (tcp/22) NAT forward on record"

echo "2/4 booting '$VM_NAME'..."
BOOTED=1
vbox_py 'vbox.ensure_running(sys.argv[1])' "$VM_NAME" \
    || fail "could not power on '$VM_NAME'"
echo "    OK"

SSH_WAIT="${HIMMEL_VM_AR_SSH_WAIT:-180}"
echo "3/4 waiting up to ${SSH_WAIT}s for ssh on 127.0.0.1:$PORT (banner only — no login, no guest filesystem touched)..."
banner=$(vbox_py 'print(vbox.wait_for_ssh("127.0.0.1", int(sys.argv[1]), timeout=int(sys.argv[2])))' "$PORT" "$SSH_WAIT") \
    || fail "'$VM_NAME' did not answer ssh on 127.0.0.1:$PORT within ${SSH_WAIT}s"
echo "    OK ($banner)"

echo "4/4 powering '$VM_NAME' back off..."
vbox_py 'vbox.power_off(sys.argv[1])' "$VM_NAME" \
    || fail "power_off($VM_NAME) failed — the guest may still be running; do NOT trust this as a clean dry-run"
echo "    OK"

echo "DRY-RUN OK: '$VM_NAME' restored to '$SNAPSHOT', booted, answered ssh, and powered back off cleanly."
