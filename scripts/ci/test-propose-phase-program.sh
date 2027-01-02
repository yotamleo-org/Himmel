#!/usr/bin/env bash
# scripts/ci/test-propose-phase-program.sh - a new program is proposed only when main needs one, and the pin file keeps its form.
# Promise: the robot would propose a program for changes no switched-on check reads, or miss one that they do.
# Platform guard: Linux/macOS bash 3.2+, git. The project is a made-up repository.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=../lib/prim.sh
. "$HERE/../lib/prim.sh"
tmp="$(tmpdir)" || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$tmp"' EXIT
fails=0
check() { if [ "$2" = "$3" ]; then echo "ok - $1"; else echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails + 1)); fi; }

P="$tmp/p"
PIN="$P/scripts/hooks/lib/phase-pin.sh"
SHEET="$P/core/internal/guards/ported.sha256"
mkdir -p "$P/scripts/ci" "$P/scripts/himmel/phase" "$P/scripts/hooks/lib" "$P/core/cmd/himmel" "$P/core/internal/dispatch/testdata" "$P/core/internal/guards/live"
cp "$HERE/propose-phase-program.sh" "$P/scripts/ci/"
git -C "$P" init -q -b main
git -C "$P" config user.name t
git -C "$P" config user.email t@invalid
commit() { git -C "$P" add -A && git -C "$P" commit -q --allow-empty -m "$1"; git -C "$P" rev-parse HEAD; }
ask() { bash "$P/scripts/ci/propose-phase-program.sh" "$@" > "$tmp/said" 2>&1; rc=$?; }
a=$(printf 'a%.0s' {1..64}) b=$(printf 'b%.0s' {1..64}) c=$(printf 'c%.0s' {1..64}) z=$(printf '0%.0s' {1..64})
sheet() { printf '# list\ncheck live.sh\n%s %s scripts/hooks/live.sh\ncheck other.sh\n%s %s scripts/hooks/other.sh\nshfmt %s\n' "$1" x "$2" y "$3" > "$SHEET"; }

echo live.sh > "$P/scripts/himmel/phase/shell-chain.checks"
sheet 1 1 3.15.0
echo 'package main' > "$P/core/cmd/himmel/main.go"
echo 'package live' > "$P/core/internal/guards/live/live.go"
printf 'module m\n' > "$P/core/go.mod"
rest="export PHASE_PIN_WRAPPER=$z
export PHASE_PIN_ENTRY='shell-chain $z $z'"
printf '%s\n' '# shellcheck shell=bash' "export PHASE_PIN_PROGRAM=$z" "$rest" > "$PIN"
first=$(commit first)
ask due "$first"
check "no line per system yet: due" "$rc" "0"

printf 'linux_arm64=%s\nlinux_amd64=%s\ndarwin_arm64=%s\n' "$c" "$b" "$a" > "$tmp/digests"
ask write "$tmp/digests" HEAD
check "the digests are written" "$rc" "0"
check "the pin file has its form: general line, systems in order, the rest as before" "$(cat "$PIN")" "# shellcheck shell=bash
export PHASE_PIN_PROGRAM=$b
export PHASE_PIN_PROGRAM_darwin_arm64=$a
export PHASE_PIN_PROGRAM_linux_amd64=$b
export PHASE_PIN_PROGRAM_linux_arm64=$c
$rest"
cp "$HERE/../himmel/phase-program.sh" "$P/scripts/himmel/"
case "$(uname -sm)" in
    'Linux x86_64') mine=linux_amd64 ;;
    'Linux aarch64') mine=linux_arm64 ;;
    *) mine=darwin_arm64 ;;
esac
echo built > "$tmp/built"
if command -v sha256sum > /dev/null 2>&1; then sum=$(sha256sum < "$tmp/built"); else sum=$(shasum -a 256 < "$tmp/built"); fi
cp "$PIN" "$tmp/pin"
sed "s/^$mine=.*/$mine=${sum%% *}/" "$tmp/digests" > "$tmp/real"
ask write "$tmp/real" HEAD
mkdir -p "$tmp/home"
HOME="$tmp/home" bash "$P/scripts/himmel/phase-program.sh" on "$tmp/built" "${sum%% *}" > /dev/null 2>&1
check "the command that places the program takes this pin file" "$(cat "$tmp/home/.himmel/phase/himmel" 2>/dev/null)" "built"
cp "$tmp/pin" "$PIN"
rm "$P/scripts/himmel/phase-program.sh"
check "the commit is named" "$(cat "$P/scripts/himmel/phase-program.commit")" "$first"
printf 'sha256:%s himmel-%s\n' "$a" "$a" "$b" "$b" "$c" "$c" > "$tmp/assets"
ask there "$PIN" "$tmp/assets"
check "every named file lies in the release: there" "$rc" "0"
printf 'sha256:%s himmel-%s\n' "$a" "$a" "$z" "$b" "$c" "$c" > "$tmp/assets"
ask there "$PIN" "$tmp/assets"
check "one file in the release holds other bytes: not there" "$rc" "1"
printf 'export PHASE_PIN_PROGRAM_%s\n' darwin_arm64 linux_amd64 linux_arm64 > "$tmp/bad"
ask there "$tmp/bad" "$tmp/assets"
check "a pin file whose lines have no digest: not there" "$rc" "1"
printf 'export PHASE_PIN_PROGRAM_"%s"='"$z"'\n' darwin_arm64 linux_amd64 linux_arm64 > "$tmp/bad"
ask there "$tmp/bad" "$tmp/assets"
check "a pin file with quoted names: not there" "$rc" "1"
grep -v linux_arm64 "$PIN" > "$tmp/bad"
printf 'sha256:%s himmel-%s\n' "$a" "$a" "$b" "$b" "$c" "$c" > "$tmp/assets"
ask there "$tmp/bad" "$tmp/assets"
check "a pin file that leaves out a system: not there" "$rc" "1"
before=$(cat "$PIN")
ask write "$tmp/digests" HEAD
check "written twice: the same pin file" "$(cat "$PIN")" "$before"
echo 'PreToolUse himmel-ops-x' > "$P/scripts/himmel/phase/plugin"
echo '{}' > "$P/scripts/himmel/phase/himmel-ops-x.json"
echo x.sh > "$P/scripts/himmel/phase/himmel-ops-x.checks"
sum_of() { if command -v sha256sum > /dev/null 2>&1; then sha256sum < "$1"; else shasum -a 256 < "$1"; fi | cut -d' ' -f1; }
echo 'PreToolUse agy-x 60 Bash x.sh' > "$P/scripts/himmel/phase/antigravity"
echo '{"agy":1}' > "$P/scripts/himmel/phase/agy-x.json"
echo y.sh > "$P/scripts/himmel/phase/agy-x.checks"
for turn in first second; do
    ask write "$tmp/digests" HEAD
    check "the entries of the plugin and of Antigravity are named with the new program, $turn time" "$(grep '^export PHASE_PIN_ENTRY=' "$PIN")" "export PHASE_PIN_ENTRY='agy-x $(sum_of "$P/scripts/himmel/phase/agy-x.json") $(sum_of "$P/scripts/himmel/phase/agy-x.checks")'
export PHASE_PIN_ENTRY='himmel-ops-x $(sum_of "$P/scripts/himmel/phase/himmel-ops-x.json") $(sum_of "$P/scripts/himmel/phase/himmel-ops-x.checks")'
export PHASE_PIN_ENTRY='shell-chain $z $z'"
done
rm "$P/scripts/himmel/phase/himmel-ops-x.json"
ask write "$tmp/digests" HEAD
check "a list of the plugin that is missing: refused" "$rc" "2"
rm "$P"/scripts/himmel/phase/plugin "$P"/scripts/himmel/phase/antigravity "$P"/scripts/himmel/phase/agy-x.* "$P"/scripts/himmel/phase/himmel-ops-x.checks
printf '%s\n' "$before" > "$PIN"
echo 'linux_amd64=short' > "$tmp/bad"
ask write "$tmp/bad" HEAD
check "a digest of another form: refused" "$rc" "2"
printf 'darwin_arm64=%s\nlinux_amd64=%s\n' "$a" "$b" > "$tmp/bad"
ask write "$tmp/bad" HEAD
check "a system is missing, as after a build that stopped half-way: refused" "$rc" "2"
check "a refused list leaves the pin file alone" "$(cat "$PIN")" "$before"

built=$(commit built)
ask due "$built"
check "nothing has changed: not due" "$rc" "1"
sheet 1 2 3.15.0
echo test > "$P/core/internal/dispatch/x_test.go"
echo data > "$P/core/internal/dispatch/testdata/x"
echo page > "$P/page.md"
commit unrelated > /dev/null
ask due "$built"
check "a check that is not switched on, tests and pages have changed: not due" "$rc" "1"
sheet 2 2 3.15.0
commit live > /dev/null
ask due "$built"
check "a file of a switched-on check has changed: due" "$rc" "0"
built=$(git -C "$P" rev-parse HEAD)
sheet 2 2 3.16.0
commit shfmt > /dev/null
ask due "$built"
check "the shell parser has changed: due" "$rc" "0"
built=$(git -C "$P" rev-parse HEAD)
echo '// faster' >> "$P/core/internal/guards/live/live.go"
commit code > /dev/null
ask due "$built"
check "the code of a check has changed: due" "$rc" "0"
built=$(git -C "$P" rev-parse HEAD)
mkdir -p "$P/core/internal/shell"
echo 'package shell' > "$P/core/internal/shell/ere.go"
commit shared > /dev/null
ask due "$built"
check "code that every check uses has changed: due" "$rc" "0"
built=$(git -C "$P" rev-parse HEAD)
echo 'go build -trimpath' > "$P/scripts/himmel/build-phase-program.sh"
commit flags > /dev/null
ask due "$built"
check "the way it is built has changed: due" "$rc" "0"
before=$(git -C "$P" rev-parse HEAD)
sheet 2 3 3.16.0
echo other.sh >> "$P/scripts/himmel/phase/shell-chain.checks"
newer=$(commit switched-on)
git -C "$P" checkout -q "$before"
ask due "$before" "$newer"
check "a newer commit switches a check on and changes its file: due" "$rc" "0"
git -C "$P" checkout -q main
echo third.sh > "$P/scripts/himmel/phase/after-calls.checks"
{ grep -v '^export PHASE_PIN_ENTRY=' "$PIN"; printf "export PHASE_PIN_ENTRY='%s $z $z'\n" after-calls shell-chain; } > "$tmp/two" && cat "$tmp/two" > "$PIN"
printf 'check third.sh\n1 x scripts/hooks/third.sh\n' >> "$SHEET"
second=$(commit second-entry)
ask due "$second"
check "a second entry is pinned and nothing changed: not due" "$rc" "1"
sed 's/^1 x scripts.hooks.third/2 y scripts\/hooks\/third/' "$SHEET" > "$tmp/two" && cat "$tmp/two" > "$SHEET"
commit third-changed > /dev/null
ask due "$second"
check "a file that only the second entry reads has changed: due" "$rc" "0"
ask due "$built" "$built"
check "compared with a commit of one's own choice: not due" "$rc" "1"
ask due 0123456789012345678901234567890123456789
check "a commit that is not here: an error, not an answer" "$rc" "2"

[ "$fails" = 0 ] || { echo "$fails failed"; exit 1; }
echo "all passed"
