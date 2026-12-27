#!/usr/bin/env bash
# scripts/himmel/test-runtime-install.sh - the runtime installer, station record and maintainer pointer keep their contracts.
# Promise: a runtime installed from a wrong digest, a half-written store, a racing install or an unapproved off-anchor revision would go unnoticed.
# Platform guard: Linux/macOS bash 3.2+ (git, tar, python3, jq, sha256sum or shasum). The hook proof also needs the Go version in core/go.mod.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=../lib/prim.sh
. "$HERE/../lib/prim.sh"
# shellcheck source=fixtures/runtime.sh
. "$HERE/fixtures/runtime.sh"
tmp="$(tmpdir)" || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$tmp"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
root="$(cd "$HERE/../.." && pwd -P)"
if GOTOOLCHAIN=local go -C "$root/core" list -m >/dev/null 2>&1; then
    EVIDENCE_REPO="$root" bash "$root/scripts/evidence/drivers/himmel/13805.sh" || exit 1
else
    echo "SKIP: the installed hook proof needs the Go version in core/go.mod"
fi
export HOME="$tmp/home"; mkdir -p "$HOME"
unset HIMMEL_RUNTIME_HOME HIMMEL_RUNTIME_ARCHIVE_DIR HIMMEL_RUNTIME_TRIPLE
fails=0; passes=0
pass()  { echo "ok - $1"; passes=$((passes+1)); }
flunk() { echo "FAIL - $1"; fails=$((fails+1)); }
check() { if [ "$2" = "$3" ]; then pass "$1"; else flunk "$1: [$2]!=[$3]"; fi; }
entries() { find "$1" -mindepth 1 -maxdepth 1 2>/dev/null | wc -l | tr -d ' '; }

sha_of() { if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | awk '{ print $1 }'; else shasum -a 256 "$1" | awk '{ print $1 }'; fi; }
case "$(uname -s)" in Linux) os=linux ;; Darwin) os=darwin ;; *) echo "SKIP: unsupported os"; exit 0 ;; esac
case "$(uname -m)" in x86_64|amd64) arch=amd64 ;; aarch64|arm64) arch=arm64 ;; *) echo "SKIP: unsupported arch"; exit 0 ;; esac
triple="$os-$arch"

mk_release() {
    local dir=$1 ver=$2 marker=$3
    mkdir -p "$dir/stage/himmel-$ver-$triple"
    printf '#!/bin/sh\n# build %s\necho runtime-%s\n' "$marker" "$marker" > "$dir/stage/himmel-$ver-$triple/himmel"
    chmod 755 "$dir/stage/himmel-$ver-$triple/himmel"
    stub_manifest "$dir/stage/himmel-$ver-$triple" > "$dir/$ver.manifest" || exit 1
    tar -C "$dir/stage" -czf "$dir/himmel-$ver-$triple.tar.gz" "himmel-$ver-$triple"
    sha_of "$dir/stage/himmel-$ver-$triple/himmel"
    rm -rf "$dir/stage"
}
mk_pointer() {
    printf 'locked=1\nversion=%s\nsha256.%s=%s\nmanifest.%s=%s\n' "$2" "$triple" "$3" "$triple" "${4:-$key1}" > "$1"
}
INSTALL="$HERE/install-runtime.sh"
rel="$tmp/rel"; mkdir -p "$rel"

d1=$(mk_release "$rel" v1.0.0 one)
d2=$(mk_release "$rel" v1.1.0 two)
key1=$(cat "$rel/v1.0.0.manifest")
key2=$(cat "$rel/v1.1.0.manifest")

bundle="$tmp/himmel-v4-$triple"
mkdir -p "$bundle" || exit 1
cp "$HERE/launcher.sh" "$bundle/himmel" || exit 1
(cd "$root" && python3 scripts/himmel/runtime-release.py pack "$bundle") || exit 1
tar -C "$tmp" -czf "$rel/himmel-v4-$triple.tar.gz" "himmel-v4-$triple" || exit 1
mk_pointer "$tmp/full" v4 "$(sha_of "$bundle/himmel")" "$(sha_of "$bundle/manifest.json")"
bash "$INSTALL" --pointer "$tmp/full" --archive-dir "$rel" --home "$tmp/full-home" || exit 1
stored=$(dirname "$(readlink "$tmp/full-home/active")")
cmp "$stored/scripts/hooks/lib/hook-jq.sh" "$root/scripts/hooks/lib/hook-jq.sh" || flunk "release lost a guard helper"
jq -e 'any(.groups[]; .id == "claude:PreToolUse:0" and any(.members[]; .guard == "block-git-stash"))' "$stored/registry/guards.index.json" >/dev/null || flunk "release index lost a guard"
mk_pointer "$tmp/wrong" v4 "$(sha_of "$bundle/himmel")" "$key1"
if bash "$INSTALL" --pointer "$tmp/wrong" --archive-dir "$rel" --home "$tmp/empty" || [ -L "$tmp/empty/active" ]; then
    flunk "accepted the wrong manifest for a matching binary"
fi

h1="$tmp/h1"
mk_pointer "$tmp/p-bad" v1.0.0 "$(printf '%064d' 7)"
bash "$INSTALL" --pointer "$tmp/p-bad" --archive-dir "$rel" --home "$h1" >/dev/null 2>&1; rc=$?
check "bad digest: refused" "$rc" "1"
check "bad digest: no active link published" "$([ -e "$h1/active" ] || [ -L "$h1/active" ] && echo yes || echo no)" "no"
check "bad digest: nothing stored" "$(entries "$h1/store")" "0"

mk_pointer "$tmp/p1" v1.0.0 "$d1"
bash "$INSTALL" --pointer "$tmp/p1" --archive-dir "$rel" --home "$h1" >/dev/null 2>&1; rc=$?
check "corrected release: installs" "$rc" "0"
home1=$(cd -P "$h1" && pwd)
check "active is the content-addressed store file" "$(readlink "$h1/active")" "$home1/store/$key1/himmel"
check "stored binary matches the pointer" "$(sha_of "$h1/store/$key1/himmel")" "$d1"
check "the directory names the manifest digest" "$(sha_of "$h1/store/$key1/manifest.json")" "$key1"
check "provenance names the digest" "$(grep -cx "sha256=$d1" "$h1/provenance/$key1")" "1"
check "no previous link on a first install" "$([ -L "$h1/previous" ] && echo yes || echo no)" "no"

bash "$INSTALL" --pointer "$tmp/p1" --archive "$rel/himmel-v1.0.0-$triple.tar.gz" --home "$h1" >/dev/null 2>&1; rc=$?
check "reinstall of the active digest: ok" "$rc" "0"
check "reinstall keeps one store entry" "$(entries "$h1/store")" "1"

mk_pointer "$tmp/p2" v1.1.0 "$d2" "$key2"
bash "$INSTALL" --pointer "$tmp/p2" --archive-dir "$rel" --home "$h1" >/dev/null 2>&1; rc=$?
check "upgrade: installs" "$rc" "0"
check "upgrade: active is the new digest" "$(readlink "$h1/active")" "$home1/store/$key2/himmel"
check "upgrade: previous is the old digest" "$(readlink "$h1/previous")" "$home1/store/$key1/himmel"
check "upgrade: previous binary still runs" "$("$h1/previous")" "runtime-one"

mk_pointer "$tmp/p-gone" v9.9.9 "$d2"
bash "$INSTALL" --pointer "$tmp/p-gone" --archive-dir "$rel" --home "$h1" >/dev/null 2>&1; rc=$?
check "missing archive: refused" "$rc" "1"
check "missing archive: active untouched" "$(readlink "$h1/active")" "$home1/store/$key2/himmel"

printf 'locked=1\nversion=v1.1.0\nsha256.linux-amd64=%s\n' "$d2" > "$tmp/p-nodigest"
HIMMEL_RUNTIME_TRIPLE=darwin-arm64 bash "$INSTALL" --pointer "$tmp/p-nodigest" --archive-dir "$rel" --home "$h1" >/dev/null 2>&1; rc=$?
check "pointer without this platform's digest: refused" "$rc" "1"

mkdir -p "$tmp/odd/himmel-v2.0.0-$triple"; printf 'x' > "$tmp/odd/himmel-v2.0.0-$triple/other"
tar -C "$tmp/odd" -czf "$rel/himmel-v2.0.0-$triple.tar.gz" "himmel-v2.0.0-$triple"
mk_pointer "$tmp/p-odd" v2.0.0 "$d2"
bash "$INSTALL" --pointer "$tmp/p-odd" --archive-dir "$rel" --home "$h1" >/dev/null 2>&1; rc=$?
check "archive without the himmel member: refused" "$rc" "1"

h2="$tmp/h2"; n=0; pids=""
while [ "$n" -lt 8 ]; do
    bash "$INSTALL" --pointer "$tmp/p1" --archive-dir "$rel" --home "$h2" >/dev/null 2>&1 &
    pids="$pids $!"; n=$((n+1))
done
bad=0; for p in $pids; do wait "$p" || bad=$((bad+1)); done
check "8 concurrent installs all succeed" "$bad" "0"
home2=$(cd -P "$h2" && pwd)
check "concurrent: active is the digest" "$(readlink "$h2/active")" "$home2/store/$key1/himmel"
check "concurrent: one store entry" "$(entries "$h2/store")" "1"
check "concurrent: binary intact" "$(sha_of "$h2/active")" "$d1"
check "concurrent: no temp leftovers" "$(find "$h2" -name '.active.*' -o -name '.previous.*' -o -name 'himmel.new.*' -o -name '.prim-write.*' | wc -l | tr -d ' ')" "0"

h3="$tmp/h3"; pids=""
for p in p1 p2 p1 p2 p1 p2; do
    bash "$INSTALL" --pointer "$tmp/$p" --archive-dir "$rel" --home "$h3" >/dev/null 2>&1 &
    pids="$pids $!"
done
bad=0; for p in $pids; do wait "$p" || bad=$((bad+1)); done
check "racing two releases: all succeed" "$bad" "0"
final=$(sha_of "$h3/active")
case "$final" in "$d1"|"$d2") pass "racing two releases: active is one whole release" ;; *) flunk "racing two releases: active hash $final" ;; esac
check "racing two releases: both binaries retained" "$(entries "$h3/store")" "2"

POINTER="$HERE/pointer.sh"
printf '%s  himmel-linux-amd64\n%s  himmel-linux-arm64\n%s  himmel-darwin-arm64\n' "$(printf 'a%.0s' $(seq 64))" "$(printf 'b%.0s' $(seq 64))" "$(printf 'c%.0s' $(seq 64))" > "$tmp/SHA256SUMS.bin"
bash "$POINTER" lock v3.0.0 "$tmp/SHA256SUMS.bin" --out "$tmp/locked.pointer" >/dev/null 2>&1; rc=$?
check "pointer lock: a missing manifest digest is refused" "$rc" "1"
for platform in linux-amd64 linux-arm64 darwin-arm64; do
    printf '%s  manifest-%s\n' "$key1" "$platform" >> "$tmp/SHA256SUMS.bin"
done
bash "$POINTER" lock v3.0.0 "$tmp/SHA256SUMS.bin" --out "$tmp/locked.pointer" >/dev/null 2>&1; rc=$?
check "pointer lock: ok" "$rc" "0"
check "pointer lock: names the version" "$(grep -cx 'version=v3.0.0' "$tmp/locked.pointer")" "1"
check "pointer lock: locked flag" "$(grep -cx 'locked=1' "$tmp/locked.pointer")" "1"
check "pointer lock: manifest digest" "$(grep -cx "manifest.darwin-arm64=$key1" "$tmp/locked.pointer")" "1"
check "pointer lock: three digests" "$(grep -c '^sha256\.' "$tmp/locked.pointer")" "3"
check "pointer lock: darwin digest" "$(grep -cx "sha256.darwin-arm64=$(printf 'c%.0s' $(seq 64))" "$tmp/locked.pointer")" "1"
printf '%s  himmel-linux-amd64\n' "$(printf 'a%.0s' $(seq 64))" > "$tmp/short.sums"
bash "$POINTER" lock v3.0.0 "$tmp/short.sums" --out "$tmp/short.pointer" >/dev/null 2>&1; rc=$?
check "pointer lock: a missing platform is refused" "$rc" "1"
check "pointer lock: nothing written on refusal" "$([ -e "$tmp/short.pointer" ] && echo yes || echo no)" "no"
bash "$POINTER" unlock --out "$tmp/locked.pointer" >/dev/null 2>&1
check "pointer unlock: removes the pin" "$([ -e "$tmp/locked.pointer" ] && echo yes || echo no)" "no"
check "pointer show: unlocked is said" "$(bash "$POINTER" show "$tmp/locked.pointer" | grep -c unlocked)" "1"

REC="$HERE/station-record.sh"
origin="$tmp/origin.git"; primary="$tmp/primary"
git init -q --bare -b main "$origin"
git clone -q "$origin" "$primary" 2>/dev/null
git -C "$primary" checkout -q -b main 2>/dev/null
git -C "$primary" -c core.hooksPath=/dev/null commit -q --allow-empty -m one
git -C "$primary" push -q origin main 2>/dev/null
git -C "$primary" fetch -q origin
export HIMMEL_RUNTIME_HOME="$tmp/station"
bash "$REC" check-rev HEAD >/dev/null 2>&1; rc=$?
check "check-rev without a record: usage error" "$rc" "2"
bash "$REC" set --primary "$primary" >/dev/null 2>&1; rc=$?
check "record set: ok" "$rc" "0"
check "record names the primary" "$(bash "$REC" show | grep -c '^primary=')" "1"
check "record names the origin" "$(bash "$REC" show | grep -cx "origin=$origin")" "1"
bash "$REC" set --primary "$primary" --origin "git@example.invalid:x/y.git" >/dev/null 2>&1; rc=$?
check "record set: an origin the checkout lacks is refused" "$rc" "2"
bash "$REC" check-rev origin/main >/dev/null 2>&1; rc=$?
check "origin/main revision passes" "$rc" "0"
git -C "$primary" checkout -q -b side
git -C "$primary" -c core.hooksPath=/dev/null commit -q --allow-empty -m off-anchor
off=$(git -C "$primary" rev-parse HEAD)
bash "$REC" check-rev "$off" >/dev/null 2>&1; rc=$?
check "off-anchor revision: refused" "$rc" "3"
bash "$REC" check-rev "$off" --approve-off-anchor "$(git -C "$primary" rev-parse HEAD~1)" >/dev/null 2>&1; rc=$?
check "off-anchor revision: another sha does not approve it" "$rc" "3"
bash "$REC" check-rev "$off" --approve-off-anchor "${off%?}" >/dev/null 2>&1; rc=$?
check "off-anchor revision: a short sha does not approve it" "$rc" "3"
HIMMEL_OFF_ANCHOR_APPROVED="$off" bash "$REC" check-rev "$off" >/dev/null 2>&1; rc=$?
check "off-anchor revision: an environment variable does not approve it" "$rc" "3"
bash "$REC" check-rev "$off" --approve-off-anchor "$off" >/dev/null 2>&1; rc=$?
check "off-anchor revision: the operator naming its sha approves it" "$rc" "0"
git -C "$primary" remote set-url origin "$tmp/other.git"
bash "$REC" check-rev origin/main >/dev/null 2>&1; rc=$?
check "origin that drifted from the record: refused" "$rc" "4"

h3="$tmp/h3"
bash "$INSTALL" --pointer "$tmp/p1" --archive-dir "$rel" --home "$h3" >/dev/null 2>&1
bash "$INSTALL" --pointer "$tmp/p2" --archive-dir "$rel" --home "$h3" >/dev/null 2>&1
prev_before=$(readlink "$h3/previous")
rm -f "$h3/active"; mkdir "$h3/active"
bash "$INSTALL" --pointer "$tmp/p1" --archive-dir "$rel" --home "$h3" >/dev/null 2>&1; rc=$?
check "a directory at active: refused" "$rc" "1"
check "a directory at active: previous is not rewritten" "$(readlink "$h3/previous")" "$prev_before"

h4="$tmp/h4"
bash "$INSTALL" --pointer "$tmp/p1" --archive-dir "$rel" --home "$h4" >/dev/null 2>&1
rm -f "$h4/store/$key1/himmel"; mkdir "$h4/store/$key1/himmel"
bash "$INSTALL" --pointer "$tmp/p1" --archive-dir "$rel" --home "$h4" >/dev/null 2>&1; rc=$?
check "a directory at the stored binary: refused" "$rc" "1"
rmdir "$h4/store/$key1/himmel"
printf 'outside\n' > "$tmp/outside"; chmod 600 "$tmp/outside"
ln -s "$tmp/outside" "$h4/store/$key1/himmel"
bash "$INSTALL" --pointer "$tmp/p1" --archive-dir "$rel" --home "$h4" >/dev/null 2>&1; rc=$?
check "a symlink at the stored binary: replaced by a real file" "$rc$([ -L "$h4/store/$key1/himmel" ] && echo L || echo F)" "0F"
check "a symlink at the stored binary: its target keeps its mode" "$(find "$tmp/outside" -perm 600 | wc -l | tr -d ' ')" "1"

echo "passes=$passes fails=$fails"
[ "$fails" -eq 0 ]
