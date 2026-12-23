#!/usr/bin/env bash
# upgrade-path-e2e.sh -- host-driven upgrade-path stage of the VM e2e: stages this worktree and runs upgrade-path-guest.sh.
# Usage: upgrade-path-e2e.sh [user@host] [port] [identity]; targets come from the UPGRADE_* env inputs.
# Exit: 0 passed; 1 an assertion failed; 2 bad inputs; 3 VM unreachable / vm.mode none.
set -uo pipefail

HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd -- "$HERE/../.." && pwd)"

# shellcheck source=../lib/vm-mode.sh
. "$REPO/scripts/lib/vm-mode.sh"
vm_mode_e2e_guard "$(basename -- "$0")" || { vm_guard_rc=$?; [ "$vm_guard_rc" = 1 ] && exit 3; exit "$vm_guard_rc"; }
HOSTSPEC="${1:-$VM_MODE_HOST}"
PORT="${2:-$VM_MODE_PORT}"
IDENT="${3:-$VM_MODE_IDENT}"
SSH_OPTS="-p $PORT -i $IDENT -o BatchMode=yes -o ConnectTimeout=10 $(vm_ssh_opts "$PORT" "$HOSTSPEC")"
REMOTE_DIR="/tmp/himmel-upgrade-vm"

for v in UPGRADE_AST_GREP_VERSION UPGRADE_GRAPHIFY_VERSION; do
  if [ -z "${!v:-}" ]; then echo "upgrade-path-e2e: $v is required (station targets are stage inputs)" >&2; exit 2; fi
done
for v in UPGRADE_AST_GREP_VERSION UPGRADE_GRAPHIFY_VERSION; do
  if ! [[ "${!v}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "upgrade-path-e2e: $v '${!v}' is not a plain x.y.z version" >&2; exit 2
  fi
done

# shellcheck disable=SC2086,SC2029  # $SSH_OPTS word-splits into flags; vars expand host-side on purpose
ssh_vm() { ssh $SSH_OPTS "$HOSTSPEC" "$@"; }

echo "==> upgrade-path stage: $HOSTSPEC:$PORT (worktree: $REPO)"
if ! PROBE_ERR="$(ssh_vm 'echo connected' 2>&1 >/dev/null)"; then
  vm_ssh_probe_report "$PROBE_ERR" "$HOSTSPEC" "$PORT" "$IDENT"
  exit 3
fi

# shellcheck source=../lib/vm-guest-excludes.sh
. "$REPO/scripts/lib/vm-guest-excludes.sh" \
  || { echo "==> REFUSING: cannot load scripts/lib/vm-guest-excludes.sh; nothing was copied" >&2; exit 1; }
# shellcheck source=lib/vm-clone.sh
. "$REPO/scripts/vm/lib/vm-clone.sh" \
  || { echo "==> REFUSING: cannot load scripts/vm/lib/vm-clone.sh; nothing was copied" >&2; exit 1; }
STAGE_PATHS=(scripts docs/setup marketplace/plugins/claude-hud/config/himmel-config.json marketplace/plugins/himmel-ops/scripts .nvmrc)
vm_stage_tree "$REPO" "$REMOTE_DIR" ssh_vm "ssh $SSH_OPTS" "$HOSTSPEC" "${STAGE_PATHS[@]}" || exit 1

OUT="$(mktemp "${TMPDIR:-/tmp}/upgrade-path-e2e.XXXXXX")" || exit 1
trap 'rm -f "$OUT"' EXIT
ssh_vm "UPGRADE_AST_GREP_VERSION='$UPGRADE_AST_GREP_VERSION' UPGRADE_GRAPHIFY_VERSION='$UPGRADE_GRAPHIFY_VERSION' bash $REMOTE_DIR/scripts/vm/upgrade-path-guest.sh $REMOTE_DIR" 2>&1 | tee "$OUT"
rc="${PIPESTATUS[0]}"

if [ "$rc" -eq 0 ]; then echo "==> upgrade-path stage PASSED"; else echo "==> upgrade-path stage FAILED (rc=$rc)" >&2; fi
exit "$rc"
