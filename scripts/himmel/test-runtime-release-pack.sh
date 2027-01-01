#!/usr/bin/env bash
# test-runtime-release-pack.sh - the files of this tree can be packed into a runtime release, and a link among them is refused.
# Usage: bash scripts/himmel/test-runtime-release-pack.sh
# Exit: 0 pass, 1 fail.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$HERE/../.." && pwd -P)"
# shellcheck source=../lib/prim.sh
. "$HERE/../lib/prim.sh"
tmp="$(tmpdir)" || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$tmp"' EXIT
bad=0
say() { if [ "$1" = 0 ]; then echo "ok - $2"; else echo "FAIL - $2"; tail -n 3 "$tmp/out"; bad=1; fi; }
pack() { mkdir "$tmp/$2" && echo binary > "$tmp/$2/himmel" && (cd "$1" && python3 "$root/scripts/himmel/runtime-release.py" pack "$tmp/$2") > "$tmp/out" 2>&1; }

pack "$root" stage && [ -s "$tmp/stage/manifest.json" ]
say $? "the release takes every file of this tree"

mkdir -p "$tmp/linked/scripts" && echo x > "$tmp/linked/scripts/real" && ln -s real "$tmp/linked/scripts/link" &&
    git -C "$tmp/linked" init -q && git -C "$tmp/linked" add -A || exit 1
! pack "$tmp/linked" refused && grep -q 'not a regular release file: scripts/link$' "$tmp/out"
say $? "a link is refused by name"
exit "$bad"
