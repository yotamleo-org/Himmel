#!/usr/bin/env bash
# test-tarball-install-vm.sh: fresh-guest acceptance of the release tarball against a clone (--help).
# Exit: 0 converged, 1 a build, copy or assertion failed, 2 invalid VM configuration, 3 VM unreachable or skipped.
set -uo pipefail

case "${1:-}" in
  -h|--help)
    cat <<'EOF'
test-tarball-install-vm.sh: ship this worktree's HEAD to a fresh guest, install from
the release tarball and from a clone, and assert both end states converge.
Guest needs: bash, git, node+npm, jq, python3, sha256sum, tar.

Usage: bash scripts/test-tarball-install-vm.sh [user@host] [port] [identity]
  defaults: the vm.mode VM (scripts/lib/vm-mode.sh): localhost 2222 and
  $HOME/.ssh/id_ed25519, unless ~/.himmel/config.json sets vm.mode remote.
  vm.mode none exits 3 (SKIP) before any ssh.

Exit: 0 for help or convergence, 1 for a failed build, copy or assertion, 2 for an invalid VM
configuration, 3 for an unreachable or skipped VM.
EOF
    exit 0 ;;
esac

# shellcheck source=lib/vm-mode.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/lib/vm-mode.sh"
vm_mode_e2e_guard "$(basename -- "$0")" || { vm_guard_rc=$?; [ "$vm_guard_rc" = 1 ] && exit 3; exit "$vm_guard_rc"; }
HOSTSPEC="${1:-$VM_MODE_HOST}"
PORT="${2:-$VM_MODE_PORT}"
IDENT="${3:-$VM_MODE_IDENT}"
SSH_OPTS="-p $PORT -i $IDENT -o BatchMode=yes -o ConnectTimeout=10 $(vm_ssh_opts "$PORT" "$HOSTSPEC")"
REPO="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
REMOTE_DIR="/tmp/himmel-tarball-vm-$$-$RANDOM"
VERSION="0.0.0-acceptance"

# shellcheck disable=SC2086,SC2029
ssh_vm() { ssh $SSH_OPTS "$HOSTSPEC" "$@"; }

echo "==> tarball-install VM acceptance: $HOSTSPEC:$PORT (HEAD of $REPO)"

if ! PROBE_ERR="$(ssh_vm 'echo connected' 2>&1 >/dev/null)"; then
  vm_ssh_probe_report "$PROBE_ERR" "$HOSTSPEC" "$PORT" "$IDENT"
  exit 3
fi

stage="$(mktemp -d "${TMPDIR:-/tmp}/himmel-tarball-vm.XXXXXX")" || { echo "test-tarball-install-vm: cannot create a staging dir" >&2; exit 1; }
trap 'rm -rf "$stage"' EXIT
bash "$REPO/scripts/release/build-tarball.sh" --version "$VERSION" --src "$REPO" --out "$stage" >"$stage/build.log" 2>&1 \
  || { echo "==> BUILD FAILED:" >&2; cat "$stage/build.log" >&2; exit 1; }
git -C "$REPO" bundle create "$stage/himmel.bundle" HEAD >/dev/null 2>&1 \
  || { echo "==> git bundle failed" >&2; exit 1; }
cp "$REPO/scripts/release/converge-check.sh" "$REPO/scripts/release/tarball-vs-clone.sh" "$stage/"
rm -f "$stage/build.log"

# shellcheck source=lib/vm-guest-excludes.sh
. "$REPO/scripts/lib/vm-guest-excludes.sh" \
  || { echo "==> REFUSING: cannot load scripts/lib/vm-guest-excludes.sh; nothing was copied" >&2; exit 1; }
ssh_vm "mkdir $REMOTE_DIR" || { echo "==> STAGE FAILED (mkdir $REMOTE_DIR; it must not already exist)" >&2; exit 1; }
tar -C "$stage" -cf - . | ssh_vm "tar -C $REMOTE_DIR -xf -" \
  || { echo "==> STAGE FAILED: the copy to the guest did not complete" >&2; exit 1; }
vm_guest_assert_clean ssh_vm "$REMOTE_DIR" full || exit 1

ssh_vm "cd $REMOTE_DIR && bash tarball-vs-clone.sh --work $REMOTE_DIR/work --tarball $REMOTE_DIR/himmel-$VERSION-linux.tar.gz --bundle $REMOTE_DIR/himmel.bundle"
rc=$?
echo "==> guest run exit=$rc"
exit $((rc == 0 ? 0 : 1))
