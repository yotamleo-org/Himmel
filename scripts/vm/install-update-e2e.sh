#!/usr/bin/env bash
# install-update-e2e.sh - try a fresh install and an update for real on a throwaway Linux machine or Mac VM.
# standalone-cli: operator — run before a change to install or update reaches a real computer
# Usage: install-update-e2e.sh [--from <old ref>] [<commit>]
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLACES="${INSTALL_UPDATE_E2E_PLACES:-$HERE/../lib/vm-places.sh}"
. "$HERE/../lib/prim.sh" || exit 3
USAGE="usage: install-update-e2e.sh [--from <old ref>] [<commit>]
  The machine is the ssh entry of vm.places. It must be empty of Himmel and Claude settings.
  Default commit: HEAD. Default old ref: the last release tag before it.
  Exit: 0 green; 1 a stage is red; 2 usage, no place set or a refused machine; 3 no verdict."

die() { echo "install-update-e2e: $1" >&2; exit "$2"; }

old=""
[ "${1:-}" != --from ] || { [ $# -ge 2 ] || die "$USAGE" 2; old="$2"; shift 2; }
[ $# -le 1 ] || die "$USAGE" 2
case "${1:-}" in -*) die "$USAGE" 2 ;; esac

top="$(git rev-parse --show-toplevel 2>/dev/null)" || die "not in a git checkout" 2
commit="$(git -C "$top" rev-parse --verify -q "${1:-HEAD}^{commit}")" || die "no such commit: ${1:-HEAD}" 2
if [ -z "$old" ]; then
    old="$(git -C "$top" describe --tags --abbrev=0 --match 'v*' "$commit^" 2>/dev/null)" || die "no release tag before $commit; name one with --from" 2
fi
old="$(git -C "$top" rev-parse --verify -q "$old^{commit}")" || die "no such old ref" 2
[ "$old" != "$commit" ] || die "the old ref is the commit itself: that is not an update" 2
git -C "$top" merge-base --is-ancestor "$old" "$commit" || die "$old is not an ancestor of $commit: that is not an update" 2
url="${INSTALL_UPDATE_E2E_REPO:-$(git -C "$top" remote get-url origin | sed 's|^git@github\.com:|https://github.com/|')}"
[ -n "$url" ] || die "this checkout has no origin to clone from" 2

entry="$(bash "$PLACES" entry ssh)"
case $? in
    0) ;;
    1|3) die 'vm.places names no ssh machine; nothing was started. Add {"kind":"ssh","ssh":"user@host"} for a throwaway machine (docs/setup/vms.md)' 2 ;;
    *) die "vm.places cannot be read; nothing was started" 2 ;;
esac
dest="$(jq -r .ssh <<<"$entry")" || die "cannot read the ssh entry" 2
opts=(-o BatchMode=yes -o ConnectTimeout=20 -o ServerAliveInterval=30)
port="$(jq -r '.port // empty' <<<"$entry")"
[ -z "$port" ] || opts+=(-p "$port")
identity="$(jq -r '.identity // empty' <<<"$entry")"
[ -z "$identity" ] || opts+=(-i "$identity")

scratch="$(tmpdir)" || die "no scratch directory" 3
ref="refs/e2e/$commit"
trap 'rm -rf "$scratch"; git -C "$top" update-ref -d "$ref" 2>/dev/null' EXIT
cp "$HERE/install-update-e2e-guest.sh" "$scratch/guest.sh" || die "cannot read the guest script" 3
if ! git -C "$top" merge-base --is-ancestor "$commit" origin/main 2>/dev/null; then
    git -C "$top" update-ref "$ref" "$commit" || die "cannot name $commit for the bundle" 3
    git -C "$top" bundle create -q "$scratch/new.bundle" "$ref" --not origin/main || die "cannot bundle $commit" 3
fi

dir="himmel-e2e.${scratch##*.}"
# shellcheck disable=SC2029
tar -cf - -C "$scratch" . | ssh "${opts[@]}" "$dest" "mkdir $dir && tar -xf - -C $dir" ||
    die "cannot reach the machine or send the files" 3
# shellcheck disable=SC2029
ssh "${opts[@]}" "$dest" "bash $dir/guest.sh $commit $old '$url'" </dev/null
rc=$?
case $rc in
    0) echo "install-update-e2e: GREEN at $commit from $old" ;;
    1) echo "install-update-e2e: RED at $commit from $old" ;;
    2) die "the machine was refused" 2 ;;
    *) die "NO VERDICT (exit $rc)" 3 ;;
esac
exit "$rc"
