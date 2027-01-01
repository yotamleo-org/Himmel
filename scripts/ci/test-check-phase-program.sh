#!/usr/bin/env bash
# scripts/ci/test-check-phase-program.sh - a digest in the pin file passes only when the named commit, which is on main, builds to it.
# Promise: a program from other code than main's could be named in the pin file without a red check.
# Platform guard: Linux/macOS bash 3.2+, git. The project is a made-up repository and go is a stand-in, so nothing is compiled.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=../lib/prim.sh
. "$HERE/../lib/prim.sh"
tmp="$(tmpdir)" || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$tmp"' EXIT
fails=0
check() { if [ "$2" = "$3" ]; then echo "ok - $1"; else echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails + 1)); fi; }
sha() { if command -v sha256sum >/dev/null 2>&1; then sha256sum; else shasum -a 256; fi | cut -d' ' -f1; }

P="$tmp/p"
mkdir -p "$P/scripts/ci" "$P/scripts/himmel" "$P/scripts/hooks/lib" "$P/scripts/lib" "$P/core" "$tmp/bin"
cp "$HERE/check-phase-program.sh" "$P/scripts/ci/"
cp "$HERE/../himmel/build-phase-program.sh" "$P/scripts/himmel/"
cp "$HERE/../lib/prim.sh" "$P/scripts/lib/"
printf 'module m\n\ngo 1.27.5\n' > "$P/core/go.mod"
cat > "$tmp/bin/go" <<'GO'
#!/bin/sh
case "$1" in
    version) echo "build vcs.revision=$(git rev-parse HEAD)"; echo "build vcs.modified=${MODIFIED:-false}" ;;
    build)
        while [ $# -gt 1 ]; do [ "$1" != -o ] || out=$2; shift; done
        printf '%s %s %s\n' "$GOOS" "$GOARCH" "$(git rev-parse HEAD)" > "$out" ;;
esac
GO
chmod 755 "$tmp/bin/go"
git -C "$P" init -q -b main
git -C "$P" config user.name t
git -C "$P" config user.email t@invalid
PIN="$P/scripts/hooks/lib/phase-pin.sh"
NAMED="$P/scripts/himmel/phase-program.commit"
zeros=$(printf '%064d' 0)
commit() { git -C "$P" add -A && git -C "$P" commit -q --allow-empty -m "$1"; git -C "$P" rev-parse HEAD; }
pin() { printf '%s\n' '# shellcheck shell=bash' "$@" "export PHASE_PIN_WRAPPER=$wrapper" > "$PIN"; }
digest() { printf '%s %s %s\n' "$1" "$2" "$3" | sha; }
ask() { out=$(PATH="$tmp/bin:$PATH" bash "$P/scripts/ci/check-phase-program.sh" "$1" "$base" 2>&1); rc=$?; }

wrapper=$zeros
pin "export PHASE_PIN_PROGRAM=$zeros"
code=$(commit code)
echo "$code" > "$NAMED"
base=$(commit base)

ask needed
check "nothing changed: no build is needed" "$rc" "1"
wrapper=${zeros%?}1
pin "export PHASE_PIN_PROGRAM=$zeros"
commit wrapper >/dev/null
ask needed
check "only the sum of the entry changed: no build is needed" "$rc" "1"
general="export PHASE_PIN_PROGRAM=$(digest linux amd64 "$code")"
pin "$general"
commit program >/dev/null
ask needed
check "the program line changed: a build is needed" "$rc" "0"
ask build
check "the named commit builds to the digest: green" "$rc" "0"

every=("export PHASE_PIN_PROGRAM_darwin_arm64=$(digest darwin arm64 "$code")"
    "export PHASE_PIN_PROGRAM_linux_amd64=$(digest linux amd64 "$code")"
    "export PHASE_PIN_PROGRAM_linux_arm64=$(digest linux arm64 "$code")")
pin "$general" "${every[@]}"
ask build
check "a line for every system, all from the named commit: green" "$rc" "0"
pin "$general" "${every[0]}" "${every[1]}" "export PHASE_PIN_PROGRAM_linux_arm64=$zeros"
ask build
check "one system has another digest: red" "$rc" "1"
pin "$general" "${every[0]}" "${every[1]}"
ask build
check "a system is missing: red" "$rc" "1"
pin "export PHASE_PIN_PROGRAM=$zeros" "${every[@]}"
ask build
check "the general line has another digest: red" "$rc" "1"

pin "$general"
MODIFIED=true ask build
check "the build does not come from a clean commit: red" "$rc" "1"
aside=$(git -C "$P" commit-tree -m aside "$code^{tree}")
echo "$aside" > "$NAMED"
pin "export PHASE_PIN_PROGRAM=$(digest linux amd64 "$aside")"
ask build
check "the digest fits, but its commit is not on main: red" "$rc" "1"
case "$out" in *"is not on main"*) said=yes ;; *) said=$out ;; esac
check "the commit is not on main: it says so" "$said" "yes"
echo main > "$NAMED"
ask build
check "a name instead of a commit: red" "$rc" "1"
git -C "$P" checkout -q -- "$PIN" "$NAMED"
base=$(git -C "$P" rev-parse HEAD)
ask needed
check "the digests are those of the base: no build is needed" "$rc" "1"
echo "$base" > "$NAMED"
commit name >/dev/null
ask needed
check "the named commit changed: a build is needed" "$rc" "0"
head=$(git -C "$P" rev-parse HEAD)
ask_same() { out=$(bash "$P/scripts/ci/check-phase-program.sh" same "$head" 2>&1); rc=$?; }
echo more > "$P/scripts/lib/more.sh"
commit more >/dev/null
ask_same
check "the merge leaves the branch's program as it is: fine" "$rc" "0"
pin "export PHASE_PIN_PROGRAM=$zeros"
commit corrected >/dev/null
ask_same
check "the target branch corrects the branch's digest: red, the branch itself still has the wrong one" "$rc" "1"
git -C "$P" checkout -q "$head" -- "$PIN"
echo "$code" > "$NAMED"
commit renamed >/dev/null
ask_same
check "the target branch changes only the named commit: red" "$rc" "1"
check "no build folder is left behind" "$(git -C "$P" worktree list | wc -l | tr -d ' ')" "1"

[ "$fails" = 0 ] || { echo "$fails failed"; exit 1; }
echo "all passed"
