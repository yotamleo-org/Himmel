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
installed_hook() (
    fail() { echo "FAIL - $1"; exit 1; }
    cd "$root" || exit 1
    work="$tmp/installed"
    mkdir -p "$work" || exit 1
    work=$(cd "$work" && pwd -P) || exit 1
    unset GOOS GOARCH
    export GOTOOLCHAIN=local
    triple=$(go -C core env GOOS)-$(go -C core env GOARCH) || exit 1
    name=himmel-v1-$triple
    stage=$work/$name
    mkdir -p "$stage" || exit 1
    go -C core test -c -o "$stage/himmel" ./cmd/himmel || exit 1
    unset HIMMEL_RUNTIME_HOME HIMMEL_RUNTIME_TRIPLE HIMMEL_CONFIG_DIR
    base=$work/home/.himmel
    proj=$work/project
    guard=scripts/hooks/block-unbounded-tmp-walk.sh
    python3 scripts/himmel/runtime-release.py pack "$stage" || fail "build release"
    HOME="$work/home" git init -q "$proj" || exit 1
    mkdir -p "$proj/.git/himmel" "$base/projects/demo" "$base/bin" || exit 1
    printf 'demo\n' > "$proj/.git/himmel/project-id"
    jq -nc --arg path "$proj" '{schema:1,id:"demo",scope:"project-local",activated:true,paths:[$path]}' > "$base/projects/demo/policy.json" || exit 1
    cp "$stage/registry/guards.index.json" "$base/projects/demo/index.json" || exit 1
    cp "$stage/scripts/himmel/launcher.sh" "$base/bin/himmel-hook" || exit 1
    touch "$base/installed"
    sha() { if command -v sha256sum >/dev/null; then sha256sum "$1"; else shasum -a 256 "$1"; fi | awk '{print $1}'; }
    seal() {
        printf 'locked=1\nversion=v1\nsha256.%s=%s\nmanifest.%s=%s\n' "$triple" "$(sha "$stage/himmel")" "$triple" "$(sha "$stage/manifest.json")" > "$work/pointer"
    }
    archive_release() {
        tar -C "$work" -czf "$work/release.tar.gz" "$name" || fail "archive"
    }
    install_release() {
        HOME="$work/home" bash "$root/scripts/himmel/install-runtime.sh" --pointer "$work/pointer" --archive "$work/release.tar.gz" --home "$1"
    }
    call() {
        jq -nc --arg cwd "$proj" --arg cmd "$1" --arg sid "$2" '{session_id:$sid,cwd:$cwd,tool_name:"Bash",tool_input:{command:$cmd}}' > "$work/input"
        run_hook
    }
    run_hook() {
        (cd "$proj" && HOME="$work/home" CLAUDE_PROJECT_DIR="$proj" bash "$base/bin/himmel-hook" PreToolUse hook --harness claude --event PreToolUse < "$work/input") > "$work/out" 2>"$work/err"
        rc=$?
        cat "$work/err"
    }
    seal
    archive_release
    install_release "$base/runtime" || fail "fresh install"
    active=$(readlink "$base/runtime/active") || fail "no active release"
    call "pwd" one
    [ "$rc" = 0 ] || fail "allow"
    HOME="$work/home" bash "$guard" < "$work/input" || fail "today refused pwd"
    echo 'ok - installed hook allows pwd'
    call 'find ~/himmel_tmp' two
    HOME="$work/home" bash "$guard" < "$work/input" 2>"$work/today"
    today=$?
    [ "$today" = 2 ] || fail "today allowed a walk"
    [ "$rc" = 42 ] || fail "installed hook allowed a walk"
    grep -qF 'block-unbounded-tmp-walk: refused' "$work/today" || fail "unexpected refusal"
    jq -e --rawfile reason "$work/today" '.hookSpecificOutput | .permissionDecision == "deny" and (.permissionDecisionReason | contains($reason | rtrimstr("\n")))' "$work/out" >/dev/null || fail "same refusal reason"
    echo 'ok - installed hook denies with the same reason'
    agent=scripts/hooks/guard-agent-model.sh
    jq -nc --arg cwd "$proj" '{session_id:"judge",cwd:$cwd,tool_name:"Agent",tool_input:{subagent_type:"judge",model:"sonnet",prompt:"ROUTE: judge"}}' > "$work/input" || exit 1
    HOME="$work/home" bash "$agent" < "$work/input" > "$work/decision" 2>"$work/today"
    today=$?
    [ "$today" = 2 ] || fail "today allowed a judge on Sonnet"
    grep -qF 'agent-model-deny:' "$work/today" || fail "unexpected judge refusal"
    run_hook
    [ "$rc" = 42 ] || fail "installed hook allowed a judge on Sonnet"
    jq -e --rawfile reason "$work/today" '.hookSpecificOutput | .permissionDecision == "deny" and (.permissionDecisionReason | contains($reason | rtrimstr("\n")))' "$work/out" >/dev/null || fail "different agent-model-deny reason"
    echo 'ok - installed hook denies a judge on Sonnet with the same reason'
    for path in manifest.json scripts registry; do
        mv "$stage/$path" "$work/held" || exit 1
        archive_release
        if install_release "$work/empty" || [ -L "$work/empty/active" ]; then fail "published without $path"; fi
        if install_release "$base/runtime" || [ "$(readlink "$base/runtime/active")" != "$active" ]; then fail "replaced active without $path"; fi
        mv "$work/held" "$stage/$path" || exit 1
    done
    original=$(sha "$stage/registry/guards.index.json")
    printf '\n' >> "$stage/registry/guards.index.json"
    jq --arg hash "$(sha "$stage/registry/guards.index.json")" '.files["registry/guards.index.json"]=$hash' "$stage/manifest.json" > "$work/next" || exit 1
    mv "$stage/manifest.json" "$work/old-manifest" || exit 1
    mv "$work/next" "$stage/manifest.json" || exit 1
    seal
    archive_release
    if install_release "$base/runtime"; then fail "bound a different project index"; fi
    [ "$(sha "$base/projects/demo/index.json")" = "$original" ] || fail "rewrote project wiring"
    cp "$base/projects/demo/index.json" "$stage/registry/guards.index.json" || exit 1
    mv "$work/old-manifest" "$stage/manifest.json" || exit 1
    seal
    printf '\n' >> "$stage/$guard"
    archive_release
    if install_release "$base/runtime"; then fail "accepted different script bytes"; fi
    call pwd three
    [ "$rc" = 0 ] || fail "old runtime unusable"
    echo 'ok - incomplete or damaged release leaves the old hook usable'
    jq --arg guard "$guard" --arg digest "$(sha "$stage/$guard")" '.files[$guard]=$digest' "$stage/manifest.json" > "$work/manifest" || exit 1
    mv "$work/manifest" "$stage/manifest.json" || exit 1
    seal
    archive_release
    install_release "$base/runtime" || fail "same binary, new checks"
    [ "$(readlink "$base/runtime/previous")" = "$active" ] || fail "lost previous release"
    cmp "$stage/$guard" "$(dirname "$(readlink "$base/runtime/active")")/$guard" || fail "same binary overwrote its old checks"
    store=$(dirname "$(readlink "$base/runtime/active")")
    printf '\n' >> "$store/$guard"
    call pwd four
    [ "$rc" = 42 ] || fail "changed check ran"
    grep -qF "$guard" "$work/err" || fail "changed installed check"
    echo 'ok - a changed installed check denies'
    rm "$store/$agent" || exit 1
    install_release "$base/runtime" || fail "repair installed checks"
    cmp "$stage/$guard" "$store/$guard" || fail "changed check not restored"
    cmp "$stage/$agent" "$store/$agent" || fail "missing check not restored"
    call pwd five
    [ "$rc" = 0 ] || fail "repaired hook unusable"
    echo 'ok - reinstall repairs changed and missing checks'
)
if GOTOOLCHAIN=local go -C "$root/core" list -m >/dev/null 2>&1; then
    installed_hook || exit 1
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

mk_pointer "$tmp/wrong" v1.0.0 "$d1" "$key2"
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

mkdir -p "$tmp/large/himmel-v1.0.0-$triple"
dd if=/dev/zero of="$tmp/large/himmel-v1.0.0-$triple/manifest.json" bs=1048576 count=9 2>/dev/null || exit 1
tar -C "$tmp/large" -czf "$tmp/large.tar.gz" "himmel-v1.0.0-$triple" || exit 1
if bash "$INSTALL" --pointer "$tmp/p1" --archive "$tmp/large.tar.gz" --home "$tmp/empty" 2>"$tmp/error" ||
    ! grep -q 'payload limits' "$tmp/error" || [ -L "$tmp/empty/active" ]; then
    flunk "oversized control file was not stopped before extraction"
fi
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
for fault in corrupt missing; do
    if [ "$fault" = corrupt ]; then printf 'bad' > "$h4/store/$key1/himmel"; else rm "$h4/store/$key1/himmel"; fi
    bash "$INSTALL" --pointer "$tmp/p1" --archive-dir "$rel" --home "$h4" || flunk "repair $fault binary"
    check "$fault binary runs again" "$("$h4/active")" "runtime-one"
done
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
