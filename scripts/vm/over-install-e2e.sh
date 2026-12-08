#!/usr/bin/env bash
# over-install-e2e.sh -- host-driven over-install stage of the VM e2e: installs a base release, then the candidate over it.
# Usage: over-install-e2e.sh [--expect-red] [user@host] [port] [identity]; refs from OVERINSTALL_BASE_REF / OVERINSTALL_CAND_REF.
# Exit: 0 passed (--expect-red: failed as expected); 1 an assertion failed or the expected failure did not occur; 2 bad inputs; 3 VM unreachable / vm.mode none.
set -uo pipefail

HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd -- "$HERE/../.." && pwd)"

EXPECT_RED=0
if [ "${1:-}" = "--expect-red" ]; then EXPECT_RED=1; shift; fi

# shellcheck source=../lib/vm-mode.sh
. "$REPO/scripts/lib/vm-mode.sh"
vm_mode_e2e_guard "$(basename -- "$0")" || { vm_guard_rc=$?; [ "$vm_guard_rc" = 1 ] && exit 3; exit "$vm_guard_rc"; }
HOSTSPEC="${1:-$VM_MODE_HOST}"
PORT="${2:-$VM_MODE_PORT}"
IDENT="${3:-$VM_MODE_IDENT}"
read -r -a KNOWN_HOSTS_OPTS <<< "$(vm_ssh_opts "$PORT" "$HOSTSPEC")"
SSH_OPTS=(-p "$PORT" -i "$IDENT" -o BatchMode=yes -o ConnectTimeout=10 "${KNOWN_HOSTS_OPTS[@]}")
REMOTE_DIR="/tmp/himmel-over-install-vm"
BASE_REF="${OVERINSTALL_BASE_REF:-v1.1.2}"
CAND_REF="${OVERINSTALL_CAND_REF:-HEAD}"

for ref in "$BASE_REF" "$CAND_REF"; do
  if ! git -C "$REPO" rev-parse --verify --quiet "$ref^{commit}" >/dev/null; then
    echo "over-install-e2e: ref '$ref' does not resolve to a commit in $REPO" >&2; exit 2
  fi
done

# shellcheck disable=SC2029  # vars expand host-side on purpose
ssh_vm() { ssh "${SSH_OPTS[@]}" "$HOSTSPEC" "$@"; }

echo "==> over-install stage: $HOSTSPEC:$PORT (base $BASE_REF, candidate $CAND_REF)$([ "$EXPECT_RED" -eq 1 ] && echo ' [RED control: duplicated hook entry]')"
if ! PROBE_ERR="$(ssh_vm 'echo connected' 2>&1 >/dev/null)"; then
  vm_ssh_probe_report "$PROBE_ERR" "$HOSTSPEC" "$PORT" "$IDENT"
  exit 3
fi

ssh_vm "rm -rf $REMOTE_DIR && mkdir -p $REMOTE_DIR" || exit 1
git -C "$REPO" archive --format=tar.gz "$BASE_REF" | ssh_vm "cat > $REMOTE_DIR/base.tgz" || { echo "==> REFUSING: could not stage $BASE_REF" >&2; exit 1; }
git -C "$REPO" archive --format=tar.gz "$CAND_REF" | ssh_vm "cat > $REMOTE_DIR/cand.tgz" || { echo "==> REFUSING: could not stage $CAND_REF" >&2; exit 1; }
ssh_vm "cat > $REMOTE_DIR/over-install-guest.sh" < "$HERE/over-install-guest.sh" || exit 1

RED=""
[ "$EXPECT_RED" -eq 1 ] && RED="dup-hook"

OUT="$(mktemp "${TMPDIR:-/tmp}/over-install-e2e.XXXXXX")" || exit 1
trap 'rm -f "$OUT"' EXIT
ssh_vm "OVERINSTALL_DUMP_SETTINGS='${OVERINSTALL_DUMP_SETTINGS:-0}' OVERINSTALL_RED='$RED' OVERINSTALL_BASE_TGZ=$REMOTE_DIR/base.tgz OVERINSTALL_CAND_TGZ=$REMOTE_DIR/cand.tgz bash $REMOTE_DIR/over-install-guest.sh" 2>&1 | tee "$OUT"
rc="${PIPESTATUS[0]}"

if [ "$EXPECT_RED" -eq 1 ]; then
  if [ "$rc" -ne 0 ] && grep -q '^FAIL settings hooks appear once each' "$OUT"; then
    echo "==> RED control PASSED: the stage failed on the duplicated hook (rc=$rc)"
    exit 0
  fi
  echo "==> RED control FAILED: the duplicated hook did not fail the stage on 'hooks appear once each' (rc=$rc)" >&2
  exit 1
fi
if [ "$rc" -eq 0 ]; then echo "==> over-install stage PASSED"; else echo "==> over-install stage FAILED (rc=$rc)" >&2; fi
exit "$rc"
