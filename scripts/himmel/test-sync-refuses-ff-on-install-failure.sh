#!/usr/bin/env bash
# scripts/himmel/test-sync-refuses-ff-on-install-failure.sh - sync-primary installs the locked runtime before HEAD moves, and a failed install moves nothing.
# Promise: a primary checkout that advances past a runtime it could not install, or onto an unapproved off-anchor revision, would go unnoticed.
# Platform guard: Linux/macOS bash 3.2+ (git, tar, sha256sum or shasum). Local bare origin and stub binaries, no network.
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
export HOME="$tmp/home"; mkdir -p "$HOME"
unset HIMMEL_RUNTIME_ARCHIVE_DIR HIMMEL_RUNTIME_TRIPLE
export HIMMEL_RUNTIME_RELEASE_BASE=https://127.0.0.1:1/none
fails=0; passes=0
pass()  { echo "ok - $1"; passes=$((passes+1)); }
flunk() { echo "FAIL - $1"; fails=$((fails+1)); }
check() { if [ "$2" = "$3" ]; then pass "$1"; else flunk "$1: [$2]!=[$3]"; fi; }

sha_of() { if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | awk '{ print $1 }'; else shasum -a 256 "$1" | awk '{ print $1 }'; fi; }
case "$(uname -s)" in Linux) os=linux ;; Darwin) os=darwin ;; *) echo "SKIP: unsupported os"; exit 0 ;; esac
case "$(uname -m)" in x86_64|amd64) arch=amd64 ;; aarch64|arm64) arch=arm64 ;; *) echo "SKIP: unsupported arch"; exit 0 ;; esac
triple="$os-$arch"
SYNC="$HERE/sync-primary.sh"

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
g() { git -C "$primary" -c core.hooksPath=/dev/null "$@"; }
commit_pointer() {
    mkdir -p "$primary/scripts/himmel"
    printf 'locked=1\nversion=%s\nsha256.%s=%s\n' "$1" "$triple" "$2" > "$primary/scripts/himmel/runtime.pointer"
    if [ -f "$rel/$1.manifest" ]; then
        printf 'manifest.%s=%s\n' "$triple" "$(cat "$rel/$1.manifest")" >> "$primary/scripts/himmel/runtime.pointer"
    fi
    g add scripts/himmel/runtime.pointer && g commit -q -m "pin $1" && g push -q origin main 2>/dev/null
    g rev-parse HEAD
}
head_of() { git -C "$primary" rev-parse HEAD; }
active_hash() { [ -L "$HIMMEL_RUNTIME_HOME/active" ] && sha_of "$HIMMEL_RUNTIME_HOME/active" || echo none; }

origin="$tmp/origin.git"; primary="$tmp/primary"; rel="$tmp/rel"; mkdir -p "$rel"
export HIMMEL_RUNTIME_HOME="$tmp/station"
git init -q --bare -b main "$origin"
git clone -q "$origin" "$primary" 2>/dev/null
g checkout -q -b main 2>/dev/null
g commit -q --allow-empty -m base
g push -q origin main 2>/dev/null
base=$(head_of)
bash "$HERE/station-record.sh" set --primary "$primary" >/dev/null 2>&1 || { echo "FAIL: record set" >&2; exit 1; }

d1=$(mk_release "$rel" v1.0.0 one)
d2=$(mk_release "$rel" v2.0.0 two)

c_bad=$(commit_pointer v1.0.0 "$(printf '%064d' 7)")
c_good=$(commit_pointer v1.0.0 "$d1")

g checkout -q "$base" 2>/dev/null
bash "$SYNC" --rev "$c_bad" --archive-dir "$rel" >/dev/null 2>&1; rc=$?
check "bad digest: sync fails" "$([ "$rc" -ne 0 ] && echo failed || echo ok)" "failed"
check "bad digest: HEAD did not move" "$(head_of)" "$base"
check "bad digest: no runtime installed" "$(active_hash)" "none"

bash "$SYNC" --rev "$c_good" >/dev/null 2>&1; rc=$?
check "no archive source and no network: sync fails" "$([ "$rc" -ne 0 ] && echo failed || echo ok)" "failed"
check "no archive source: HEAD did not move" "$(head_of)" "$base"

bash "$SYNC" --rev "$c_good" --archive-dir "$rel" >/dev/null 2>&1; rc=$?
check "corrected release: sync succeeds" "$rc" "0"
check "corrected release: HEAD is the pinned commit" "$(head_of)" "$c_good"
check "corrected release: runtime is active" "$(active_hash)" "$d1"

g checkout -q main 2>/dev/null; g reset -q --hard "$c_good"
c_next=$(commit_pointer v2.0.0 "$d2")
g reset -q --hard "$c_good"
mv "$rel/himmel-v2.0.0-$triple.tar.gz" "$rel/hold"
bash "$SYNC" --rev "$c_next" --archive-dir "$rel" >/dev/null 2>&1; rc=$?
check "upgrade with the archive missing: sync fails" "$([ "$rc" -ne 0 ] && echo failed || echo ok)" "failed"
check "upgrade failure: HEAD did not move" "$(head_of)" "$c_good"
check "upgrade failure: the previous runtime is untouched" "$(active_hash)" "$d1"
mv "$rel/hold" "$rel/himmel-v2.0.0-$triple.tar.gz"
bash "$SYNC" --rev "$c_next" --archive-dir "$rel" >/dev/null 2>&1; rc=$?
check "upgrade with the archive back: sync succeeds" "$rc" "0"
check "upgrade: HEAD advanced" "$(head_of)" "$c_next"
check "upgrade: new runtime active" "$(active_hash)" "$d2"
check "upgrade: previous runtime kept" "$(sha_of "$HIMMEL_RUNTIME_HOME/previous")" "$d1"

rm -f "$primary/scripts/himmel/runtime.pointer"
g add -A && g commit -q -m unlock && g push -q origin main 2>/dev/null
c_unlocked=$(head_of)
g reset -q --hard "$c_next"
out=$(bash "$SYNC" --archive-dir "$tmp/nowhere" 2>&1); rc=$?
check "unlocked tip: sync succeeds with no archive" "$rc" "0"
check "unlocked tip: HEAD advanced to origin/main" "$(head_of)" "$c_unlocked"
check "unlocked tip: install said to be skipped" "$(printf '%s' "$out" | grep -c 'install skipped')" "1"
check "unlocked tip: the runtime is untouched" "$(active_hash)" "$d2"

bash "$SYNC" --rev "$base" >/dev/null 2>&1; rc=$?
check "an older ancestor: sync refused" "$rc" "1"
check "an older ancestor: HEAD did not move" "$(head_of)" "$c_unlocked"
check "an older ancestor: the runtime is untouched" "$(active_hash)" "$d2"

noflock="$tmp/noflock"; mkdir -p "$noflock"
for t in git bash sh awk sed grep cat tr head tail mkdir rm mv cp ln chmod readlink uname dirname basename mktemp sleep kill tar jq shasum sha256sum wc date env cut sort find ls printf pwd cmp touch id true false; do
    src=$(command -v "$t" 2>/dev/null) && case "$src" in /*) ln -sf "$src" "$noflock/$t" ;; esac
done
lockfile="$primary/.git/himmel-sync.lock"
rm -f "$lockfile"
PATH="$noflock" bash "$SYNC" >/dev/null 2>&1; rc=$?
check "without flock: first sync succeeds" "$rc" "0"
check "without flock: no lock file is left behind" "$([ -e "$lockfile" ] && echo left || echo gone)" "gone"
PATH="$noflock" bash "$SYNC" >/dev/null 2>&1; rc=$?
check "without flock: the second sync succeeds" "$rc" "0"

commit_pointer v3.0.0 "$(printf '%064d' 9)" >/dev/null
g reset -q --hard "$c_unlocked"
mkdir -p "$primary/scripts/himmel"
bash "$HERE/station-record.sh" set --primary "$primary/scripts/himmel" >/dev/null 2>&1
bash "$SYNC" --archive-dir "$rel" >/dev/null 2>&1; rc=$?
check "subdirectory primary: a bad locked pointer still refuses" "$([ "$rc" -ne 0 ] && echo failed || echo ok)" "failed"
check "subdirectory primary: HEAD did not move" "$(head_of)" "$c_unlocked"
bash "$HERE/station-record.sh" set --primary "$primary" >/dev/null 2>&1

g checkout -q -b side
g commit -q --allow-empty -m off-anchor
g push -q origin side 2>/dev/null
off=$(head_of)
g checkout -q main 2>/dev/null; g reset -q --hard "$c_unlocked"
bash "$SYNC" --rev "$off" >/dev/null 2>&1; rc=$?
check "off-anchor revision: sync refused with 3" "$rc" "3"
check "off-anchor refusal: HEAD did not move" "$(head_of)" "$c_unlocked"
bash "$SYNC" --rev "$off" --approve-off-anchor "$c_unlocked" >/dev/null 2>&1; rc=$?
check "off-anchor with the wrong sha approved: refused" "$rc" "3"
check "off-anchor wrong approval: HEAD did not move" "$(head_of)" "$c_unlocked"
bash "$SYNC" --rev "$off" --approve-off-anchor "$off" >/dev/null 2>&1; rc=$?
check "off-anchor approved by the operator: sync succeeds" "$rc" "0"
check "off-anchor approved: HEAD is that revision" "$(head_of)" "$off"

upd_origin="$tmp/upd-origin.git"; co="$tmp/upd-checkout"; pub="$tmp/upd-publisher"
export HIMMELCTL_CACHE_DIR="$tmp/himmelctl" HIMMEL_UPDATE_LOG_DIR="$tmp/upd-logs" HIMMEL_UPDATE_CLAUDE_BIN="$tmp/no-claude" HERMES_HOME="$tmp/no-hermes"
unset HIMMEL_UPDATE_CHANNEL HIMMEL_UPDATE_AUTOSTASH LUNA_VAULT_PATH
cg() { git -C "$co" "$@"; }
pg() { git -C "$pub" "$@"; }
publish() {
    mkdir -p "$pub/scripts/himmel"
    if [ -n "$1" ]; then
        printf 'locked=1\nversion=%s\nsha256.%s=%s\n' "$1" "$triple" "$2" > "$pub/scripts/himmel/runtime.pointer"
        if [ -f "$rel/$1.manifest" ]; then
            printf 'manifest.%s=%s\n' "$triple" "$(cat "$rel/$1.manifest")" >> "$pub/scripts/himmel/runtime.pointer"
        fi
    else
        echo "$2" >> "$pub/note.txt"
    fi
    pg add -A && pg commit -q -m "publish ${1:-unlocked}" && pg push -q origin main 2>/dev/null
    pg rev-parse HEAD
}
upd() {
    HIMMEL_RUNTIME_HOME="$tmp/$1" HIMMEL_RUNTIME_ARCHIVE_DIR="$rel" bash "$co/scripts/himmel-update.sh" --only pull > "$tmp/upd.log" 2>&1
}
record() { HIMMEL_RUNTIME_HOME="$tmp/$1" bash "$HERE/station-record.sh" set --primary "$2" >/dev/null 2>&1 || flunk "record set for $2"; }
co_head() { cg rev-parse HEAD; }
co_active() { HIMMEL_RUNTIME_HOME="$tmp/$1" active_hash; }
refused() { [ "$1" -ne 0 ] && echo failed || echo ok; }

git init -q --bare -b main "$upd_origin"
git clone -q "$upd_origin" "$pub" 2>/dev/null
pg checkout -q -b main 2>/dev/null
printf '%s\n' top a b c d e bottom > "$pub/local.txt"
pg add -A && pg commit -q -m base && pg push -q origin main 2>/dev/null
git clone -q "$upd_origin" "$co" 2>/dev/null
for f in himmel-update.sh guardrails/lib.sh lib/cadence-format.sh lib/resolve-hermes-py.sh lib/load-dotenv.sh \
    lib/resolve-bun.sh lib/claude-version.sh lib/update-channel.sh lib/prim.sh \
    himmel/sync-primary.sh himmel/station-record.sh himmel/install-runtime.sh himmel/runtime-release.py; do
    mkdir -p "$co/scripts/$(dirname "$f")"
    cp "$HERE/../$f" "$co/scripts/$f"
done

u1=$(publish "" one)
upd st-unlocked; rc=$?
check "update, unlocked, no station record: succeeds" "$rc" "0"
check "update, unlocked: HEAD advanced" "$(co_head)" "$u1"
check "update, unlocked: nothing installed" "$(co_active st-unlocked)" "none"

publish v1.0.0 "$(printf '%064d' 7)" >/dev/null
record st-upd "$co"
upd st-upd; rc=$?
check "update, bad digest: fails" "$(refused "$rc")" "failed"
check "update, bad digest: HEAD did not move" "$(co_head)" "$u1"
check "update, bad digest: no runtime installed" "$(co_active st-upd)" "none"

good=$(publish v1.0.0 "$d1")
upd st-none; rc=$?
check "update, locked, no station record: fails" "$(refused "$rc")" "failed"
check "update, no record: HEAD did not move" "$(co_head)" "$u1"
check "update, no record: says how to record" "$(grep -q 'set --primary' "$tmp/upd.log" && echo said || echo silent)" "said"

record st-other "$primary"
upd st-other; rc=$?
check "update, record names another checkout: fails" "$(refused "$rc")" "failed"
check "update, other checkout recorded: HEAD did not move" "$(co_head)" "$u1"

mkdir -p "$tmp/badgrep"
printf '#!/bin/sh\n[ "$*" != "-qx locked=1" ] || exit 2\nexec %s "$@"\n' "$(command -v grep)" > "$tmp/badgrep/grep"
chmod 755 "$tmp/badgrep/grep"
PATH="$tmp/badgrep:$PATH" upd st-upd; rc=$?
check "update, the lock cannot be read: fails" "$(refused "$rc")" "failed"
check "update, the lock cannot be read: HEAD did not move" "$(co_head)" "$u1"
cg reset -q --hard "$u1"

upd st-upd; rc=$?
check "update, good digest: succeeds" "$rc" "0"
check "update, good digest: HEAD is the pinned commit" "$(co_head)" "$good"
check "update, good digest: runtime is active" "$(co_active st-upd)" "$d1"

printf '%s\n' TOP a b c d e bottom > "$pub/local.txt"
next=$(publish v2.0.0 "$d2")
printf '%s\n' top a b c d e mine > "$co/local.txt"
HIMMEL_UPDATE_AUTOSTASH=1 upd st-upd; rc=$?
check "update, locked with autostash: succeeds" "$rc" "0"
check "update, autostash: HEAD advanced" "$(co_head)" "$next"
check "update, autostash: local change kept" "$(cat "$co/local.txt")" "$(printf '%s\n' TOP a b c d e mine)"
check "update, autostash: new runtime active" "$(co_active st-upd)" "$d2"
cg checkout -q -- local.txt

cg commit -q --allow-empty -m ahead
ahead=$(co_head)
check "update, ahead: the commit was made" "$([ "$ahead" != "$next" ] && echo made || echo missing)" "made"
upd st-none; rc=$?
check "update, checkout ahead of a locked tip: succeeds" "$rc" "0"
check "update, ahead: HEAD unchanged" "$(co_head)" "$ahead"
cg reset -q --hard "$next"

tag_bad=$(publish v3.0.0 "$(printf '%064d' 9)")
pg tag v9.0.0 "$tag_bad" && pg push -q origin v9.0.0 2>/dev/null
HIMMEL_UPDATE_CHANNEL=stable upd st-upd; rc=$?
check "channel, bad digest: fails" "$(refused "$rc")" "failed"
check "channel, bad digest: HEAD did not move" "$(co_head)" "$next"
check "channel, bad digest: still on the branch" "$(cg symbolic-ref --short HEAD 2>/dev/null)" "main"
check "channel, bad digest: previous runtime active" "$(co_active st-upd)" "$d2"

hook="$co/.git/hooks/post-checkout"
mkdir -p "$co/.git/hooks"
printf '#!/bin/sh\nexit 1\n' > "$hook"
chmod 755 "$hook"
HIMMEL_UPDATE_CHANNEL=stable upd st-upd; rc=$?
check "channel, checkout hook fails the detach: fails" "$(refused "$rc")" "failed"
check "channel, checkout hook fails the detach: back on the branch" "$(cg symbolic-ref --short HEAD 2>/dev/null)" "main"
cg checkout -q main

tag_good=$(publish v1.0.0 "$d1")
pg tag v9.0.1 "$tag_good" && pg push -q origin v9.0.1 2>/dev/null
# shellcheck disable=SC2016
printf '#!/bin/sh\n[ "$2" != %s ] || exit 1\n' "$tag_good" > "$hook"
HIMMEL_UPDATE_CHANNEL=stable upd st-upd; rc=$?
rm -f "$hook"
check "channel, good digest: succeeds" "$rc" "0"
check "channel, good digest: HEAD is the tag" "$(co_head)" "$tag_good"
check "channel, good digest: detached" "$(cg symbolic-ref -q HEAD || echo detached)" "detached"
check "channel, good digest: runtime is active" "$(co_active st-upd)" "$d1"

echo "passes=$passes fails=$fails"
[ "$fails" -eq 0 ]
